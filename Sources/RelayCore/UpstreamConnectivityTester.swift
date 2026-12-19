import Foundation

public enum ConnectivityTestTarget: Sendable, Equatable {
    case openAI(account: OpenAIAccountConfig, apiKey: String)
    case bailian(account: BailianAccountConfig, apiKey: String)
    case chatGPT(account: ChatGPTAccountConfig, credential: ChatGPTOAuthCredential)

    public var upstreamType: UpstreamType {
        switch self {
        case .openAI: return .openAI
        case .bailian: return .bailian
        case .chatGPT: return .chatGPT
        }
    }

    public var accountID: String {
        switch self {
        case .openAI(let account, _): return account.id
        case .bailian(let account, _): return account.id
        case .chatGPT(let account, _): return account.id
        }
    }
}

public struct EndpointProbeResult: Sendable, Equatable, Identifiable {
    public var id: String { "\(label):\(url.absoluteString)" }
    public let label: String
    public let url: URL
    public let isReachable: Bool
    public let statusCode: Int?
    public let latencyMs: Double
    public let detail: String

    public init(
        label: String,
        url: URL,
        isReachable: Bool,
        statusCode: Int?,
        latencyMs: Double,
        detail: String
    ) {
        self.label = label
        self.url = url
        self.isReachable = isReachable
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.detail = detail
    }
}

public struct UpstreamConnectivityResult: Sendable, Equatable {
    public let upstreamType: UpstreamType
    public let accountID: String
    public let isReachable: Bool
    public let statusCode: Int?
    public let latencyMs: Double
    public let detail: String
    public let probes: [EndpointProbeResult]
    public let discoveredModels: [String]

    public init(
        upstreamType: UpstreamType,
        accountID: String,
        isReachable: Bool,
        statusCode: Int?,
        latencyMs: Double,
        detail: String,
        probes: [EndpointProbeResult] = [],
        discoveredModels: [String] = []
    ) {
        self.upstreamType = upstreamType
        self.accountID = accountID
        self.isReachable = isReachable
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.detail = detail
        self.probes = probes
        self.discoveredModels = discoveredModels
    }
}

public struct UpstreamModelsFetchResult: Sendable, Equatable {
    public let upstreamType: UpstreamType
    public let accountID: String
    public let isSuccess: Bool
    public let statusCode: Int?
    public let latencyMs: Double
    public let models: [String]
    public let detail: String

    public init(
        upstreamType: UpstreamType,
        accountID: String,
        isSuccess: Bool,
        statusCode: Int?,
        latencyMs: Double,
        models: [String] = [],
        detail: String
    ) {
        self.upstreamType = upstreamType
        self.accountID = accountID
        self.isSuccess = isSuccess
        self.statusCode = statusCode
        self.latencyMs = latencyMs
        self.models = models
        self.detail = detail
    }
}

enum UpstreamConnectivityTester {
    private static let defaultTimeoutSeconds: TimeInterval = 12

    static func test(
        target: ConnectivityTestTarget,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration,
        tokenManager: ChatGPTTokenManager?,
        quotaRegistry: ChatGPTQuotaRegistry?,
        clock: any RelayClock,
        isRegisteredAccount: Bool
    ) async -> UpstreamConnectivityResult {
        switch target {
        case .openAI(let account, let apiKey):
            return await testOpenAI(
                account: account,
                apiKey: apiKey,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration
            )
        case .bailian(let account, let apiKey):
            return await testBailian(
                account: account,
                apiKey: apiKey,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration
            )
        case .chatGPT(let account, let credential):
            return await testChatGPT(
                account: account,
                credential: credential,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration,
                tokenManager: isRegisteredAccount ? tokenManager : nil,
                quotaRegistry: isRegisteredAccount ? quotaRegistry : nil,
                clock: clock
            )
        }
    }

    static func fetchModels(
        target: ConnectivityTestTarget,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration,
        tokenManager: ChatGPTTokenManager? = nil,
        isRegisteredAccount: Bool = false
    ) async -> UpstreamModelsFetchResult {
        switch target {
        case .openAI(let account, let apiKey):
            return await fetchOpenAICompatibleModels(
                upstreamType: .openAI,
                accountID: account.id,
                baseURL: account.baseURL,
                invalidURLLabel: "Invalid OpenAI base URL",
                apiKey: apiKey,
                proxyOverride: account.proxyOverride,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration
            )
        case .bailian(let account, let apiKey):
            return await fetchOpenAICompatibleModels(
                upstreamType: .bailian,
                accountID: account.id,
                baseURL: account.effectiveOpenAIBaseURL,
                invalidURLLabel: "Invalid OpenAI base URL",
                apiKey: apiKey,
                proxyOverride: account.proxyOverride,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration
            )
        case .chatGPT(let account, let credential):
            return await fetchChatGPTModels(
                account: account,
                credential: credential,
                config: config,
                baseSessionConfiguration: baseSessionConfiguration,
                tokenManager: isRegisteredAccount ? tokenManager : nil
            )
        }
    }

    private static func fetchChatGPTModels(
        account: ChatGPTAccountConfig,
        credential: ChatGPTOAuthCredential,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration,
        tokenManager: ChatGPTTokenManager?
    ) async -> UpstreamModelsFetchResult {
        guard let modelsURL = ChatGPTCodexAdapter.resolveModelsURL(baseURL: account.baseURL) else {
            return UpstreamModelsFetchResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                models: [],
                detail: "Invalid ChatGPT Codex base URL"
            )
        }

        let proxyMode = account.proxyOverride
            ?? config.upstreamProxyOverrides[.chatGPT]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )

        var secrets = config.credentials.allSecrets
        if !credential.accessToken.isEmpty {
            secrets.append(credential.accessToken)
        }
        if let refresh = credential.refreshToken, !refresh.isEmpty {
            secrets.append(refresh)
        }

        let start = Date()
        var activeCredential: ChatGPTOAuthCredential
        if let tokenManager {
            do {
                activeCredential = try await tokenManager.validCredential(
                    for: account.id,
                    sessionConfiguration: sessionConfig
                )
            } catch {
                let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
                let sanitized = ErrorSummarySanitizer.sanitize(error.localizedDescription, knownSecrets: secrets)
                return UpstreamModelsFetchResult(
                    upstreamType: .chatGPT,
                    accountID: account.id,
                    isSuccess: false,
                    statusCode: nil,
                    latencyMs: latencyMs,
                    models: [],
                    detail: sanitized
                )
            }
        } else {
            activeCredential = credential
        }

        guard !activeCredential.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return UpstreamModelsFetchResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                models: [],
                detail: "Missing OAuth access token"
            )
        }
        secrets.append(activeCredential.accessToken)

        func makeCodexRequest(using cred: ChatGPTOAuthCredential) -> URLRequest {
            var request = URLRequest(url: modelsURL)
            request.httpMethod = "GET"
            request.timeoutInterval = defaultTimeoutSeconds
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            ChatGPTCodexAdapter.applyCodexHeaders(
                to: &request,
                accessToken: cred.accessToken,
                accountID: cred.accountID
            )
            return request
        }

        var (probe, responseData) = await runProbeWithData(
            label: "ChatGPT Codex",
            request: makeCodexRequest(using: activeCredential),
            sessionConfiguration: sessionConfig,
            knownSecrets: secrets,
            successDetail: { statusCode, data in
                if let ids = extractCodexModelSlugs(from: data) {
                    let noun = ids.count == 1 ? "model" : "models"
                    return "Fetched \(ids.count) \(noun) (HTTP \(statusCode))"
                }
                return "HTTP \(statusCode)"
            }
        )

        if probe.statusCode == 401, let tokenManager {
            do {
                activeCredential = try await tokenManager.refreshAfterUnauthorized(
                    for: account.id,
                    failedAccessToken: activeCredential.accessToken,
                    sessionConfiguration: sessionConfig
                )
                secrets.append(activeCredential.accessToken)
                if let refresh = activeCredential.refreshToken, !refresh.isEmpty {
                    secrets.append(refresh)
                }
                (probe, responseData) = await runProbeWithData(
                    label: "ChatGPT Codex",
                    request: makeCodexRequest(using: activeCredential),
                    sessionConfiguration: sessionConfig,
                    knownSecrets: secrets,
                    successDetail: { statusCode, data in
                        if let ids = extractCodexModelSlugs(from: data) {
                            let noun = ids.count == 1 ? "model" : "models"
                            return "Fetched \(ids.count) \(noun) (HTTP \(statusCode))"
                        }
                        return "HTTP \(statusCode)"
                    }
                )
            } catch {
                let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
                let sanitized = ErrorSummarySanitizer.sanitize(error.localizedDescription, knownSecrets: secrets)
                return UpstreamModelsFetchResult(
                    upstreamType: .chatGPT,
                    accountID: account.id,
                    isSuccess: false,
                    statusCode: 401,
                    latencyMs: latencyMs,
                    models: [],
                    detail: sanitized
                )
            }
        }

        let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
        guard probe.isReachable else {
            return UpstreamModelsFetchResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isSuccess: false,
                statusCode: probe.statusCode,
                latencyMs: latencyMs,
                models: [],
                detail: probe.detail
            )
        }

        guard let responseData, let slugs = extractCodexModelSlugs(from: responseData) else {
            let statusText = probe.statusCode.map { " (HTTP \($0))" } ?? ""
            return UpstreamModelsFetchResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isSuccess: false,
                statusCode: probe.statusCode,
                latencyMs: latencyMs,
                models: [],
                detail: "Unexpected Codex /models response format\(statusText)"
            )
        }

        return UpstreamModelsFetchResult(
            upstreamType: .chatGPT,
            accountID: account.id,
            isSuccess: true,
            statusCode: probe.statusCode,
            latencyMs: latencyMs,
            models: slugs,
            detail: probe.detail
        )
    }

    private static func fetchOpenAICompatibleModels(
        upstreamType: UpstreamType,
        accountID: String,
        baseURL: URL,
        invalidURLLabel: String,
        apiKey: String,
        proxyOverride: UpstreamProxyMode?,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration
    ) async -> UpstreamModelsFetchResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return UpstreamModelsFetchResult(
                upstreamType: upstreamType,
                accountID: accountID,
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                models: [],
                detail: "API key is empty"
            )
        }
        guard let modelsURL = resolveEndpointURL(baseURL: baseURL, path: "/v1/models") else {
            return UpstreamModelsFetchResult(
                upstreamType: upstreamType,
                accountID: accountID,
                isSuccess: false,
                statusCode: nil,
                latencyMs: 0,
                models: [],
                detail: invalidURLLabel
            )
        }

        let proxyMode = proxyOverride
            ?? config.upstreamProxyOverrides[upstreamType]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )

        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = defaultTimeoutSeconds
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let secrets = config.credentials.allSecrets + [trimmedKey]
        let (probe, responseData) = await runProbeWithData(
            label: upstreamType.rawValue,
            request: request,
            sessionConfiguration: sessionConfig,
            knownSecrets: secrets,
            successDetail: { statusCode, data in
                if let ids = extractModelIDs(from: data) {
                    let noun = ids.count == 1 ? "model" : "models"
                    return "Fetched \(ids.count) \(noun) (HTTP \(statusCode))"
                }
                return "HTTP \(statusCode)"
            }
        )

        guard probe.isReachable else {
            return UpstreamModelsFetchResult(
                upstreamType: upstreamType,
                accountID: accountID,
                isSuccess: false,
                statusCode: probe.statusCode,
                latencyMs: probe.latencyMs,
                models: [],
                detail: probe.detail
            )
        }

        guard let responseData, let ids = extractModelIDs(from: responseData) else {
            let statusText = probe.statusCode.map { " (HTTP \($0))" } ?? ""
            return UpstreamModelsFetchResult(
                upstreamType: upstreamType,
                accountID: accountID,
                isSuccess: false,
                statusCode: probe.statusCode,
                latencyMs: probe.latencyMs,
                models: [],
                detail: "Unexpected /v1/models response format\(statusText)"
            )
        }

        return UpstreamModelsFetchResult(
            upstreamType: upstreamType,
            accountID: accountID,
            isSuccess: true,
            statusCode: probe.statusCode,
            latencyMs: probe.latencyMs,
            models: ids,
            detail: probe.detail
        )
    }

    private static func testOpenAI(
        account: OpenAIAccountConfig,
        apiKey: String,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration
    ) async -> UpstreamConnectivityResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return UpstreamConnectivityResult(
                upstreamType: .openAI,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "API key is empty"
            )
        }
        guard let modelsURL = resolveEndpointURL(baseURL: account.baseURL, path: "/v1/models") else {
            return UpstreamConnectivityResult(
                upstreamType: .openAI,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "Invalid OpenAI base URL"
            )
        }

        let proxyMode = account.proxyOverride
            ?? config.upstreamProxyOverrides[.openAI]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )

        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = defaultTimeoutSeconds
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let secrets = config.credentials.allSecrets + [trimmedKey]
        let (probe, responseData) = await runProbeWithData(
            label: "OpenAI",
            request: request,
            sessionConfiguration: sessionConfig,
            knownSecrets: secrets,
            successDetail: { statusCode, data in
                if let modelCount = extractModelCount(from: data) {
                    return "Connected (HTTP \(statusCode) · \(modelCount) models)"
                }
                return "Connected (HTTP \(statusCode))"
            }
        )
        let discoveredModels = probe.isReachable
            ? (responseData.flatMap(extractModelIDs(from:)) ?? [])
            : []

        return UpstreamConnectivityResult(
            upstreamType: .openAI,
            accountID: account.id,
            isReachable: probe.isReachable,
            statusCode: probe.statusCode,
            latencyMs: probe.latencyMs,
            detail: probe.detail,
            probes: [probe],
            discoveredModels: discoveredModels
        )
    }

    private static func testBailian(
        account: BailianAccountConfig,
        apiKey: String,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration
    ) async -> UpstreamConnectivityResult {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            return UpstreamConnectivityResult(
                upstreamType: .bailian,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "API key is empty"
            )
        }

        let proxyMode = account.proxyOverride
            ?? config.upstreamProxyOverrides[.bailian]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )
        let secrets = config.credentials.allSecrets + [trimmedKey]

        // 1. OpenAI-compatible endpoint probe: GET .../v1/models
        let openAIProbe: EndpointProbeResult
        let discoveredModels: [String]
        if let openAIURL = resolveEndpointURL(baseURL: account.effectiveOpenAIBaseURL, path: "/v1/models") {
            var req = URLRequest(url: openAIURL)
            req.httpMethod = "GET"
            req.timeoutInterval = defaultTimeoutSeconds
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            let (probe, responseData) = await runProbeWithData(
                label: "OpenAI",
                request: req,
                sessionConfiguration: sessionConfig,
                knownSecrets: secrets,
                successDetail: { statusCode, data in
                    if let count = extractModelCount(from: data) {
                        return "HTTP \(statusCode) (\(count) models)"
                    }
                    return "HTTP \(statusCode)"
                }
            )
            openAIProbe = probe
            discoveredModels = probe.isReachable
                ? (responseData.flatMap(extractModelIDs(from:)) ?? [])
                : []
        } else {
            openAIProbe = EndpointProbeResult(
                label: "OpenAI",
                url: account.effectiveOpenAIBaseURL,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "Invalid OpenAI base URL"
            )
            discoveredModels = []
        }

        // 2. Anthropic-compatible endpoint probe: POST .../v1/messages/count_tokens
        let anthropicProbe: EndpointProbeResult
        if let anthropicURL = resolveEndpointURL(
            baseURL: account.effectiveAnthropicBaseURL,
            path: "/v1/messages/count_tokens"
        ) {
            var req = URLRequest(url: anthropicURL)
            req.httpMethod = "POST"
            req.timeoutInterval = defaultTimeoutSeconds
            req.setValue(trimmedKey, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let probeModel = account.models.first(where: { !$0.isEmpty }) ?? "qwen3-coder-plus"
            let payload: [String: Any] = [
                "model": probeModel,
                "messages": [["role": "user", "content": "ping"]],
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

            anthropicProbe = await runProbe(
                label: "Anthropic",
                request: req,
                sessionConfiguration: sessionConfig,
                knownSecrets: secrets,
                successDetail: { statusCode, _ in
                    "HTTP \(statusCode)"
                }
            )
        } else {
            anthropicProbe = EndpointProbeResult(
                label: "Anthropic",
                url: account.effectiveAnthropicBaseURL,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "Invalid Anthropic base URL"
            )
        }

        let probes = [openAIProbe, anthropicProbe]
        let allReachable = openAIProbe.isReachable && anthropicProbe.isReachable
        let totalLatency = openAIProbe.latencyMs + anthropicProbe.latencyMs
        let firstFailureStatus = probes.first(where: { !$0.isReachable })?.statusCode
        let statusCode = allReachable ? (openAIProbe.statusCode ?? anthropicProbe.statusCode) : firstFailureStatus
        let detail = "OpenAI: \(openAIProbe.detail) · Anthropic: \(anthropicProbe.detail)"

        return UpstreamConnectivityResult(
            upstreamType: .bailian,
            accountID: account.id,
            isReachable: allReachable,
            statusCode: statusCode,
            latencyMs: totalLatency,
            detail: detail,
            probes: probes,
            discoveredModels: discoveredModels
        )
    }

    private static func testChatGPT(
        account: ChatGPTAccountConfig,
        credential: ChatGPTOAuthCredential,
        config: RelayGatewayConfig,
        baseSessionConfiguration: URLSessionConfiguration,
        tokenManager: ChatGPTTokenManager?,
        quotaRegistry: ChatGPTQuotaRegistry?,
        clock: any RelayClock
    ) async -> UpstreamConnectivityResult {
        guard let usageURL = ChatGPTCodexAdapter.resolveUsageURL(for: account) else {
            return UpstreamConnectivityResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "Invalid ChatGPT usage URL"
            )
        }

        let proxyMode = account.proxyOverride
            ?? config.upstreamProxyOverrides[.chatGPT]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )

        let start = Date()
        var secrets = config.credentials.allSecrets
        if !credential.accessToken.isEmpty {
            secrets.append(credential.accessToken)
        }
        if let refresh = credential.refreshToken, !refresh.isEmpty {
            secrets.append(refresh)
        }

        if tokenManager == nil,
           credential.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return UpstreamConnectivityResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: 0,
                detail: "Missing OAuth access token"
            )
        }

        do {
            let result = try await ChatGPTUsageClient.fetchUsage(
                accountID: account.id,
                usageURL: usageURL,
                initialCredential: credential,
                tokenManager: tokenManager,
                sessionConfiguration: sessionConfig,
                timeoutInterval: defaultTimeoutSeconds,
                clock: clock
            )
            if !result.effectiveAccessToken.isEmpty {
                secrets.append(result.effectiveAccessToken)
            }

            let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)

            if (200..<300).contains(result.statusCode) {
                if result.mergedUpdate.hasAnyWindowData
                    || result.mergedUpdate.planType != nil
                    || result.mergedUpdate.email != nil
                {
                    quotaRegistry?.applyUpdate(
                        accountID: account.id,
                        update: result.mergedUpdate,
                        source: .usageAPI,
                        refreshedAt: result.fetchedAt
                    )
                }

                let detail: String
                if let primary = result.mergedUpdate.primaryWindow,
                   let rem = primary.remainingPercent
                {
                    let label = primary.durationLabel ?? "5h"
                    detail = "Connected (HTTP \(result.statusCode) · \(label) \(Int(rem.rounded()))%)"
                } else if let secondary = result.mergedUpdate.secondaryWindow,
                          let rem = secondary.remainingPercent
                {
                    let label = secondary.durationLabel ?? "7d"
                    detail = "Connected (HTTP \(result.statusCode) · \(label) \(Int(rem.rounded()))%)"
                } else {
                    detail = "Connected (HTTP \(result.statusCode))"
                }
                let probe = EndpointProbeResult(
                    label: "ChatGPT Usage",
                    url: usageURL,
                    isReachable: true,
                    statusCode: result.statusCode,
                    latencyMs: latencyMs,
                    detail: detail
                )
                return UpstreamConnectivityResult(
                    upstreamType: .chatGPT,
                    accountID: account.id,
                    isReachable: true,
                    statusCode: result.statusCode,
                    latencyMs: latencyMs,
                    detail: detail,
                    probes: [probe]
                )
            }

            let summary = ErrorSummarySanitizer.buildSummary(
                statusCode: result.statusCode,
                errorBody: result.data,
                transportError: nil,
                knownSecrets: secrets
            ) ?? "HTTP \(result.statusCode)"
            let probe = EndpointProbeResult(
                label: "ChatGPT Usage",
                url: usageURL,
                isReachable: false,
                statusCode: result.statusCode,
                latencyMs: latencyMs,
                detail: summary
            )
            return UpstreamConnectivityResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isReachable: false,
                statusCode: result.statusCode,
                latencyMs: latencyMs,
                detail: summary,
                probes: [probe]
            )
        } catch {
            let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
            let sanitized = ErrorSummarySanitizer.sanitize(error.localizedDescription, knownSecrets: secrets)
            let probe = EndpointProbeResult(
                label: "ChatGPT Usage",
                url: usageURL,
                isReachable: false,
                statusCode: nil,
                latencyMs: latencyMs,
                detail: sanitized
            )
            return UpstreamConnectivityResult(
                upstreamType: .chatGPT,
                accountID: account.id,
                isReachable: false,
                statusCode: nil,
                latencyMs: latencyMs,
                detail: sanitized,
                probes: [probe]
            )
        }
    }

    private static func runProbe(
        label: String,
        request: URLRequest,
        sessionConfiguration: URLSessionConfiguration,
        knownSecrets: [String],
        successDetail: (Int, Data) -> String
    ) async -> EndpointProbeResult {
        await runProbeWithData(
            label: label,
            request: request,
            sessionConfiguration: sessionConfiguration,
            knownSecrets: knownSecrets,
            successDetail: successDetail
        ).0
    }

    private static func runProbeWithData(
        label: String,
        request: URLRequest,
        sessionConfiguration: URLSessionConfiguration,
        knownSecrets: [String],
        successDetail: (Int, Data) -> String
    ) async -> (EndpointProbeResult, Data?) {
        let targetURL = request.url ?? URL(string: "about:blank")!
        let start = Date()
        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
            guard let httpResponse = response as? HTTPURLResponse else {
                return (
                    EndpointProbeResult(
                        label: label,
                        url: targetURL,
                        isReachable: false,
                        statusCode: nil,
                        latencyMs: latencyMs,
                        detail: "Invalid HTTP response"
                    ),
                    nil
                )
            }
            if (200..<300).contains(httpResponse.statusCode) {
                return (
                    EndpointProbeResult(
                        label: label,
                        url: targetURL,
                        isReachable: true,
                        statusCode: httpResponse.statusCode,
                        latencyMs: latencyMs,
                        detail: successDetail(httpResponse.statusCode, data)
                    ),
                    data
                )
            }
            let summary = ErrorSummarySanitizer.buildSummary(
                statusCode: httpResponse.statusCode,
                errorBody: data,
                transportError: nil,
                knownSecrets: knownSecrets
            ) ?? "HTTP \(httpResponse.statusCode)"
            return (
                EndpointProbeResult(
                    label: label,
                    url: targetURL,
                    isReachable: false,
                    statusCode: httpResponse.statusCode,
                    latencyMs: latencyMs,
                    detail: summary
                ),
                data
            )
        } catch {
            let latencyMs = max(0, Date().timeIntervalSince(start) * 1000.0)
            let summary = ErrorSummarySanitizer.buildSummary(
                statusCode: nil,
                errorBody: Data(),
                transportError: error,
                knownSecrets: knownSecrets
            ) ?? ErrorSummarySanitizer.sanitize(error.localizedDescription, knownSecrets: knownSecrets)
            return (
                EndpointProbeResult(
                    label: label,
                    url: targetURL,
                    isReachable: false,
                    statusCode: nil,
                    latencyMs: latencyMs,
                    detail: summary
                ),
                nil
            )
        }
    }

    static func resolveEndpointURL(baseURL: URL, path: String) -> URL? {
        var baseString = baseURL.absoluteString
        while baseString.hasSuffix("/") {
            baseString.removeLast()
        }
        var normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        if baseString.hasSuffix("/v1") && normalizedPath.hasPrefix("/v1/") {
            normalizedPath = String(normalizedPath.dropFirst(3))
        }
        return URL(string: baseString + normalizedPath)
    }

    static func extractModelIDs(from data: Data) -> [String]? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let list = json["data"] as? [Any]
        else {
            return nil
        }
        var seen = Set<String>()
        var ids: [String] = []
        for item in list {
            let rawID: String?
            if let dict = item as? [String: Any] {
                rawID = dict["id"] as? String
            } else if let str = item as? String {
                rawID = str
            } else {
                rawID = nil
            }
            guard let rawID else { continue }
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            ids.append(trimmed)
        }
        return ids.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func extractCodexModelSlugs(from data: Data) -> [String]? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        if let list = json["models"] as? [Any] {
            struct ParsedCodexModel {
                let slug: String
                let visibility: String?
                let priority: Int?
                let index: Int
            }

            var parsed: [ParsedCodexModel] = []
            for (index, item) in list.enumerated() {
                if let dict = item as? [String: Any] {
                    let rawSlug = (dict["slug"] as? String) ?? (dict["id"] as? String)
                    guard let rawSlug else { continue }
                    let slug = rawSlug.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !slug.isEmpty else { continue }
                    let visibility = (dict["visibility"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased()
                    let priority = dict["priority"] as? Int
                    parsed.append(ParsedCodexModel(slug: slug, visibility: visibility, priority: priority, index: index))
                } else if let str = item as? String {
                    let slug = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !slug.isEmpty else { continue }
                    parsed.append(ParsedCodexModel(slug: slug, visibility: nil, priority: nil, index: index))
                }
            }

            let hasVisibleEntries = parsed.contains { $0.visibility == "list" }
            let filtered = hasVisibleEntries
                ? parsed.filter { $0.visibility == nil || $0.visibility == "list" }
                : parsed

            let sorted = filtered.sorted { lhs, rhs in
                switch (lhs.priority, rhs.priority) {
                case let (l?, r?) where l != r:
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    let cmp = lhs.slug.localizedStandardCompare(rhs.slug)
                    if cmp != .orderedSame {
                        return cmp == .orderedAscending
                    }
                    return lhs.index < rhs.index
                }
            }

            var seen = Set<String>()
            var result: [String] = []
            for item in sorted where seen.insert(item.slug).inserted {
                result.append(item.slug)
            }
            return result
        }

        return extractModelIDs(from: data)
    }

    private static func extractModelCount(from data: Data) -> Int? {
        extractModelIDs(from: data)?.count
    }
}
