import Foundation
import NIOHTTP1

enum UpstreamAuthHeader: Sendable, Equatable {
    case bearer(String)
    case anthropicAPIKey(String)
}

enum RelayEndpointKind: Sendable, Equatable {
    case health
    case status
    case models(upstreamFilter: UpstreamType?)
    case inference(protocolKind: RelayProtocol, isCountTokens: Bool)
    case notFound
}

struct ResolvedUpstreamTarget: Sendable, Equatable {
    let protocolKind: RelayProtocol
    let isCountTokens: Bool
    let upstreamType: UpstreamType
    let accountID: String
    let chatGPTAccountID: String?
    let baseURL: URL
    let forwardedURI: String
    let auth: UpstreamAuthHeader
    let proxyMode: UpstreamProxyMode
    let routeLabel: String
    let rewrittenModel: String?
    let requiresChatToResponsesTranslation: Bool
}

struct ResolvedUpstreamRoute: Sendable, Equatable {
    let protocolKind: RelayProtocol
    let isCountTokens: Bool
    let upstreamType: UpstreamType
    let forwardedURI: String
    let routeLabel: String
    let rewrittenModel: String?
    let requiresChatToResponsesTranslation: Bool
    let candidates: [ResolvedUpstreamTarget]
}

enum RouteResolution: Sendable, Equatable {
    case targets(ResolvedUpstreamRoute)
    case allCoolingDown(
        upstreamType: UpstreamType,
        protocolKind: RelayProtocol,
        isCountTokens: Bool,
        routeLabel: String,
        rewrittenModel: String?,
        earliestCooldownUntil: Date,
        lastFailure: UpstreamFailureSnapshot?
    )
    case protocolMismatch(message: String, upstreamType: UpstreamType, protocolKind: RelayProtocol, routeLabel: String)
    case unconfigured(message: String, upstreamType: UpstreamType, protocolKind: RelayProtocol, routeLabel: String)
}

struct RelayModelEntry: Codable, Sendable, Equatable {
    let id: String
    let object: String
    let created: Int
    let ownedBy: String

    enum CodingKeys: String, CodingKey {
        case id
        case object
        case created
        case ownedBy = "owned_by"
    }
}

struct RelayModelsListResponse: Codable, Sendable, Equatable {
    let object: String
    let data: [RelayModelEntry]
}

struct RelayRouter: Sendable {
    private enum ExplicitPrefix {
        case chatGPT
        case openAI
        case bailianOpenAI
        case bailianAnthropic

        var upstreamType: UpstreamType {
            switch self {
            case .chatGPT: return .chatGPT
            case .openAI: return .openAI
            case .bailianOpenAI, .bailianAnthropic: return .bailian
            }
        }

        var label: String {
            switch self {
            case .chatGPT: return "prefix:/chatgpt"
            case .openAI: return "prefix:/openai"
            case .bailianOpenAI: return "prefix:/bailian"
            case .bailianAnthropic: return "prefix:/bailian/anthropic"
            }
        }
    }

    private struct AccountCandidate: Sendable {
        let id: String
        let chatGPTAccountID: String?
        let upstreamType: UpstreamType
        let baseURL: URL
        let auth: UpstreamAuthHeader
        let proxyOverride: UpstreamProxyMode?
        let models: [String]
    }

    let config: RelayGatewayConfig
    let healthRegistry: AccountHealthRegistry

    init(config: RelayGatewayConfig, healthRegistry: AccountHealthRegistry) {
        self.config = config
        self.healthRegistry = healthRegistry
    }

    func classifyEndpoint(method: HTTPMethod, uri: String) -> RelayEndpointKind {
        let (path, _) = Self.splitPathAndQuery(uri)

        if method == .GET && path == "/health" {
            return .health
        }
        if method == .GET && path == "/relay/status" {
            return .status
        }

        let (explicitPrefix, strippedPath) = Self.stripExplicitPrefix(from: path)

        if method == .GET && strippedPath == "/v1/models" {
            return .models(upstreamFilter: explicitPrefix?.upstreamType)
        }

        if method == .POST {
            switch strippedPath {
            case "/v1/chat/completions":
                return .inference(protocolKind: .openAIChatCompletions, isCountTokens: false)
            case "/v1/responses":
                return .inference(protocolKind: .openAIResponses, isCountTokens: false)
            case "/v1/messages":
                return .inference(protocolKind: .anthropicMessages, isCountTokens: false)
            case "/v1/messages/count_tokens":
                return .inference(protocolKind: .anthropicMessages, isCountTokens: true)
            default:
                break
            }
        }

        return .notFound
    }

    func isResponsesWebSocketPath(uri: String) -> Bool {
        let (path, _) = Self.splitPathAndQuery(uri)
        let (_, strippedPath) = Self.stripExplicitPrefix(from: path)
        return strippedPath == "/v1/responses"
    }

    func hasExplicitPrefix(uri: String) -> Bool {
        let (path, _) = Self.splitPathAndQuery(uri)
        let (explicitPrefix, _) = Self.stripExplicitPrefix(from: path)
        return explicitPrefix != nil
    }

    static func queryParameter(_ name: String, in uri: String) -> String? {
        guard let components = URLComponents(string: "http://relay.local" + uri),
              let item = components.queryItems?.first(where: { $0.name == name }),
              let value = item.value,
              !value.isEmpty
        else {
            return nil
        }
        return value
    }

    func isAnthropicEndpoint(uri: String) -> Bool {
        let (path, _) = Self.splitPathAndQuery(uri)
        let (explicitPrefix, strippedPath) = Self.stripExplicitPrefix(from: path)
        if explicitPrefix == .bailianAnthropic {
            return true
        }
        return strippedPath == "/v1/messages" || strippedPath == "/v1/messages/count_tokens"
    }

    func resolveInference(
        uri: String,
        protocolKind: RelayProtocol,
        isCountTokens: Bool,
        requestedModel: String?,
        at now: Date? = nil
    ) -> RouteResolution {
        let (path, query) = Self.splitPathAndQuery(uri)
        let (explicitPrefix, strippedPath) = Self.stripExplicitPrefix(from: path)
        let forwardedURI = query.map { "\(strippedPath)?\($0)" } ?? strippedPath

        let upstreamType: UpstreamType
        let routeLabel: String
        var targetAccountID: String?
        var rewrittenModel: String?

        if let explicitPrefix {
            upstreamType = explicitPrefix.upstreamType
            routeLabel = explicitPrefix.label

            if let mismatch = Self.explicitPrefixMismatch(prefix: explicitPrefix, protocolKind: protocolKind) {
                return .protocolMismatch(
                    message: mismatch,
                    upstreamType: upstreamType,
                    protocolKind: protocolKind,
                    routeLabel: routeLabel
                )
            }
        } else if let matchedRule = matchModelRule(for: requestedModel) {
            upstreamType = matchedRule.upstreamType
            routeLabel = "rule:\(matchedRule.pattern)"
            targetAccountID = matchedRule.targetAccountID
            if let alias = matchedRule.targetModel, !alias.isEmpty {
                rewrittenModel = alias
            }
        } else {
            upstreamType = defaultUpstream(for: protocolKind)
            routeLabel = "default:\(strippedPath)"
        }

        if let mismatch = Self.upstreamProtocolMismatch(upstreamType: upstreamType, protocolKind: protocolKind) {
            return .protocolMismatch(
                message: mismatch,
                upstreamType: upstreamType,
                protocolKind: protocolKind,
                routeLabel: routeLabel
            )
        }

        let candidates = enabledCandidates(for: upstreamType, protocolKind: protocolKind)
        guard !candidates.isEmpty else {
            return .unconfigured(
                message: Self.unconfiguredMessage(for: upstreamType),
                upstreamType: upstreamType,
                protocolKind: protocolKind,
                routeLabel: routeLabel
            )
        }

        let partition = healthRegistry.partitionCandidates(
            candidates,
            id: \.id,
            upstreamType: upstreamType,
            preferredAccountID: targetAccountID,
            at: now
        )

        guard !partition.healthy.isEmpty else {
            return .allCoolingDown(
                upstreamType: upstreamType,
                protocolKind: protocolKind,
                isCountTokens: isCountTokens,
                routeLabel: routeLabel,
                rewrittenModel: rewrittenModel,
                earliestCooldownUntil: partition.earliestCooldownUntil ?? (now ?? Date()).addingTimeInterval(FailoverClassifier.defaultCooldownSeconds),
                lastFailure: partition.lastFailure
            )
        }

        let requiresTranslation = (upstreamType == .chatGPT && protocolKind == .openAIChatCompletions)
        let effectiveForwardedURI: String = {
            guard requiresTranslation else { return forwardedURI }
            let translatedPath = strippedPath == "/v1/chat/completions" ? "/v1/responses" : strippedPath
            return query.map { "\(translatedPath)?\($0)" } ?? translatedPath
        }()

        let resolvedTargets = partition.healthy.map { candidate in
            ResolvedUpstreamTarget(
                protocolKind: protocolKind,
                isCountTokens: isCountTokens,
                upstreamType: upstreamType,
                accountID: candidate.id,
                chatGPTAccountID: candidate.chatGPTAccountID,
                baseURL: candidate.baseURL,
                forwardedURI: effectiveForwardedURI,
                auth: candidate.auth,
                proxyMode: effectiveProxyMode(accountOverride: candidate.proxyOverride, upstreamType: upstreamType),
                routeLabel: routeLabel,
                rewrittenModel: rewrittenModel,
                requiresChatToResponsesTranslation: requiresTranslation
            )
        }

        return .targets(
            ResolvedUpstreamRoute(
                protocolKind: protocolKind,
                isCountTokens: isCountTokens,
                upstreamType: upstreamType,
                forwardedURI: effectiveForwardedURI,
                routeLabel: routeLabel,
                rewrittenModel: rewrittenModel,
                requiresChatToResponsesTranslation: requiresTranslation,
                candidates: resolvedTargets
            )
        )
    }

    func buildModelsList(upstreamFilter: UpstreamType?, createdTimestamp: Int) -> RelayModelsListResponse {
        var entries: [RelayModelEntry] = []
        var seenIDs = Set<String>()

        func appendModel(_ id: String, ownedBy: UpstreamType) {
            guard !id.isEmpty, seenIDs.insert(id).inserted else { return }
            entries.append(
                RelayModelEntry(
                    id: id,
                    object: "model",
                    created: createdTimestamp,
                    ownedBy: ownedBy.rawValue
                )
            )
        }

        let activeTypes = UpstreamType.allCases.filter { upstreamFilter == nil || $0 == upstreamFilter }
        var readyUpstreams = Set<UpstreamType>()

        for upstreamType in activeTypes {
            let candidates = enabledCandidates(for: upstreamType, protocolKind: .openAIChatCompletions)
            if !candidates.isEmpty {
                readyUpstreams.insert(upstreamType)
            }
            for candidate in candidates {
                for model in candidate.models {
                    appendModel(model, ownedBy: upstreamType)
                }
            }
        }

        for rule in config.routingRules where rule.isEnabled {
            if let upstreamFilter, rule.upstreamType != upstreamFilter {
                continue
            }
            guard readyUpstreams.contains(rule.upstreamType) else { continue }
            // Only expose concrete alias names (rules with a targetModel and no wildcards),
            // never bare prefix patterns such as "qwen" or "gpt-".
            if let targetModel = rule.targetModel, !targetModel.isEmpty {
                if !rule.pattern.contains("*") && !rule.pattern.contains("?") {
                    appendModel(rule.pattern, ownedBy: rule.upstreamType)
                }
                appendModel(targetModel, ownedBy: rule.upstreamType)
            }
        }

        return RelayModelsListResponse(object: "list", data: entries)
    }

    private func enabledCandidates(
        for upstreamType: UpstreamType,
        protocolKind: RelayProtocol
    ) -> [AccountCandidate] {
        switch upstreamType {
        case .openAI:
            return config.openAIAccounts.compactMap { account in
                guard account.isEnabled,
                      let apiKey = config.credentials.openAIAPIKeys[account.id],
                      !apiKey.isEmpty
                else {
                    return nil
                }
                return AccountCandidate(
                    id: account.id,
                    chatGPTAccountID: nil,
                    upstreamType: .openAI,
                    baseURL: account.baseURL,
                    auth: .bearer(apiKey),
                    proxyOverride: account.proxyOverride,
                    models: account.models
                )
            }

        case .bailian:
            return config.bailianAccounts.compactMap { account in
                guard account.isEnabled,
                      let apiKey = config.credentials.bailianAPIKeys[account.id],
                      !apiKey.isEmpty
                else {
                    return nil
                }
                let isAnthropic = (protocolKind == .anthropicMessages)
                return AccountCandidate(
                    id: account.id,
                    chatGPTAccountID: nil,
                    upstreamType: .bailian,
                    baseURL: isAnthropic ? account.effectiveAnthropicBaseURL : account.effectiveOpenAIBaseURL,
                    auth: isAnthropic ? .anthropicAPIKey(apiKey) : .bearer(apiKey),
                    proxyOverride: account.proxyOverride,
                    models: account.models
                )
            }

        case .chatGPT:
            return config.chatGPTAccounts.compactMap { account in
                guard account.isEnabled,
                      let cred = config.credentials.chatGPTTokens[account.id],
                      !cred.accessToken.isEmpty
                else {
                    return nil
                }
                return AccountCandidate(
                    id: account.id,
                    chatGPTAccountID: cred.accountID,
                    upstreamType: .chatGPT,
                    baseURL: account.baseURL,
                    auth: .bearer(cred.accessToken),
                    proxyOverride: account.proxyOverride,
                    models: account.models
                )
            }
        }
    }

    private func defaultUpstream(for protocolKind: RelayProtocol) -> UpstreamType {
        switch protocolKind {
        case .openAIChatCompletions:
            return config.defaultUpstreams.chatCompletions
        case .openAIResponses:
            return config.defaultUpstreams.responses
        case .anthropicMessages:
            return config.defaultUpstreams.anthropicMessages
        }
    }

    func matchModelRule(for requestedModel: String?) -> ModelRoutingRule? {
        guard let requestedModel, !requestedModel.isEmpty else { return nil }
        for rule in config.routingRules where rule.isEnabled {
            if Self.patternMatches(rule.pattern, model: requestedModel) {
                return rule
            }
        }
        return nil
    }

    private func effectiveProxyMode(
        accountOverride: UpstreamProxyMode?,
        upstreamType: UpstreamType
    ) -> UpstreamProxyMode {
        if let accountOverride {
            return accountOverride
        }
        if let upstreamOverride = config.upstreamProxyOverrides[upstreamType] {
            return upstreamOverride
        }
        return config.defaultProxyMode
    }

    private static func unconfiguredMessage(for upstreamType: UpstreamType) -> String {
        switch upstreamType {
        case .openAI: return "No OpenAI upstream configured"
        case .bailian: return "No Bailian upstream configured"
        case .chatGPT: return "No ChatGPT upstream configured"
        }
    }

    private static func explicitPrefixMismatch(
        prefix: ExplicitPrefix,
        protocolKind: RelayProtocol
    ) -> String? {
        switch (prefix, protocolKind) {
        case (.bailianOpenAI, .anthropicMessages):
            return "Protocol mismatch: /bailian/v1/... is OpenAI-compatible only; use /bailian/anthropic/... for Anthropic Messages."
        case (.bailianAnthropic, .openAIChatCompletions), (.bailianAnthropic, .openAIResponses):
            return "Protocol mismatch: /bailian/anthropic/... only supports Anthropic Messages; use /bailian/v1/... for OpenAI protocols."
        default:
            return nil
        }
    }

    private static func upstreamProtocolMismatch(
        upstreamType: UpstreamType,
        protocolKind: RelayProtocol
    ) -> String? {
        switch (upstreamType, protocolKind) {
        case (.chatGPT, .anthropicMessages):
            return "Protocol mismatch: ChatGPT subscription only supports OpenAI Responses (/v1/responses) and translated Chat Completions (/v1/chat/completions), not Anthropic Messages."
        case (.openAI, .anthropicMessages):
            return "Protocol mismatch: OpenAI API upstream does not support Anthropic Messages."
        default:
            return nil
        }
    }

    private static func splitPathAndQuery(_ uri: String) -> (path: String, query: String?) {
        guard let queryIndex = uri.firstIndex(of: "?") else {
            return (uri, nil)
        }
        let path = String(uri[..<queryIndex])
        let queryStart = uri.index(after: queryIndex)
        let query = String(uri[queryStart...])
        return (path, query)
    }

    private static func stripExplicitPrefix(from path: String) -> (ExplicitPrefix?, String) {
        if path.hasPrefix("/bailian/anthropic/") {
            let remainder = String(path.dropFirst("/bailian/anthropic".count))
            if remainder == "/messages" || remainder == "/messages/count_tokens" {
                return (.bailianAnthropic, "/v1" + remainder)
            }
            return (.bailianAnthropic, remainder)
        }
        if path.hasPrefix("/bailian/v1/") {
            let remainder = String(path.dropFirst("/bailian".count))
            return (.bailianOpenAI, remainder)
        }
        if path.hasPrefix("/openai/v1/") {
            let remainder = String(path.dropFirst("/openai".count))
            return (.openAI, remainder)
        }
        if path.hasPrefix("/chatgpt/v1/") {
            let remainder = String(path.dropFirst("/chatgpt".count))
            return (.chatGPT, remainder)
        }
        return (nil, path)
    }

    static func patternMatches(_ rawPattern: String, model rawModel: String) -> Bool {
        let pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let model = rawModel.lowercased()
        guard !pattern.isEmpty else { return false }

        if pattern.contains("*") || pattern.contains("?") {
            return wildcardMatch(pattern: Array(pattern), text: Array(model))
        }
        return model.hasPrefix(pattern)
    }

    private static func wildcardMatch(pattern: [Character], text: [Character]) -> Bool {
        var p = 0
        var t = 0
        var starIdx: Int?
        var matchIdx = 0

        while t < text.count {
            if p < pattern.count && (pattern[p] == "?" || pattern[p] == text[t]) {
                p += 1
                t += 1
            } else if p < pattern.count && pattern[p] == "*" {
                starIdx = p
                matchIdx = t
                p += 1
            } else if let s = starIdx {
                p = s + 1
                matchIdx += 1
                t = matchIdx
            } else {
                return false
            }
        }

        while p < pattern.count && pattern[p] == "*" {
            p += 1
        }
        return p == pattern.count
    }
}
