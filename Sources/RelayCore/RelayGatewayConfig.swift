import Foundation
import os

public enum ProxyScheme: String, Sendable, Equatable, Hashable, Codable {
    case http
    case socks5
}

public enum UpstreamProxyMode: Sendable, Equatable, Hashable, Codable {
    case systemDefault
    case direct
    case custom(host: String, port: Int, scheme: ProxyScheme = .http)
}

public enum BailianRegionPreset: String, Sendable, Equatable, Hashable, Codable, CaseIterable {
    case domestic
    case international

    public var baseURL: URL {
        switch self {
        case .domestic:
            URL(string: "https://dashscope.aliyuncs.com")!
        case .international:
            URL(string: "https://dashscope-intl.aliyuncs.com")!
        }
    }

    public var openAIBaseURL: URL {
        BailianAccountConfig.derivedOpenAIBaseURL(from: baseURL)
    }

    public var anthropicBaseURL: URL {
        BailianAccountConfig.derivedAnthropicBaseURL(from: baseURL)
    }
}

public struct OpenAIAccountConfig: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var displayName: String
    public var baseURL: URL
    public var isEnabled: Bool
    public var models: [String]
    public var proxyOverride: UpstreamProxyMode?

    public init(
        id: String,
        displayName: String = "",
        baseURL: URL = URL(string: "https://api.openai.com")!,
        isEnabled: Bool = true,
        models: [String] = [],
        proxyOverride: UpstreamProxyMode? = nil
    ) {
        self.id = id
        self.displayName = displayName.isEmpty ? id : displayName
        self.baseURL = baseURL
        self.isEnabled = isEnabled
        self.models = models
        self.proxyOverride = proxyOverride
    }
}

public struct BailianAccountConfig: Sendable, Equatable, Codable, Identifiable {
    public static let defaultBaseURL = BailianRegionPreset.domestic.baseURL
    public static let openAIPathSuffix = "/compatible-mode/v1"
    public static let anthropicPathSuffix = "/apps/anthropic"

    public var id: String
    public var displayName: String
    public var baseURL: URL
    public var isEnabled: Bool
    public var models: [String]
    public var proxyOverride: UpstreamProxyMode?

    public init(
        id: String,
        displayName: String = "",
        baseURL: URL = BailianAccountConfig.defaultBaseURL,
        isEnabled: Bool = true,
        models: [String] = [],
        proxyOverride: UpstreamProxyMode? = nil
    ) {
        self.id = id
        self.displayName = displayName.isEmpty ? id : displayName
        self.baseURL = baseURL
        self.isEnabled = isEnabled
        self.models = models
        self.proxyOverride = proxyOverride
    }

    public var effectiveOpenAIBaseURL: URL {
        Self.derivedOpenAIBaseURL(from: baseURL)
    }

    public var effectiveAnthropicBaseURL: URL {
        Self.derivedAnthropicBaseURL(from: baseURL)
    }

    public static func derivedOpenAIBaseURL(from baseURL: URL) -> URL {
        appendSuffix(openAIPathSuffix, to: baseURL)
    }

    public static func derivedAnthropicBaseURL(from baseURL: URL) -> URL {
        appendSuffix(anthropicPathSuffix, to: baseURL)
    }

    private static func appendSuffix(_ suffix: String, to baseURL: URL) -> URL {
        var baseString = baseURL.absoluteString
        while baseString.hasSuffix("/") {
            baseString.removeLast()
        }
        if baseString.hasSuffix(suffix) {
            return URL(string: baseString) ?? baseURL
        }
        return URL(string: baseString + suffix) ?? baseURL
    }

    private static func stripKnownSuffix(from url: URL, suffixes: [String]) -> URL {
        var raw = url.absoluteString
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        for suffix in suffixes where raw.hasSuffix(suffix) {
            raw.removeLast(suffix.count)
            break
        }
        return URL(string: raw) ?? url
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case displayName
        case baseURL
        case isEnabled
        case models
        case proxyOverride
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case region
        case customOpenAIBaseURL
        case customAnthropicBaseURL
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? id
        let isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        let models = try container.decodeIfPresent([String].self, forKey: .models) ?? []
        let proxyOverride = try container.decodeIfPresent(UpstreamProxyMode.self, forKey: .proxyOverride)

        let resolvedBaseURL: URL
        if let decodedBaseURL = try container.decodeIfPresent(URL.self, forKey: .baseURL) {
            resolvedBaseURL = decodedBaseURL
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let customAnthropic = try legacy.decodeIfPresent(URL.self, forKey: .customAnthropicBaseURL) {
                resolvedBaseURL = Self.stripKnownSuffix(from: customAnthropic, suffixes: [Self.anthropicPathSuffix])
            } else if let customOpenAI = try legacy.decodeIfPresent(URL.self, forKey: .customOpenAIBaseURL) {
                resolvedBaseURL = Self.stripKnownSuffix(from: customOpenAI, suffixes: [Self.openAIPathSuffix, "/v1"])
            } else if let region = try legacy.decodeIfPresent(BailianRegionPreset.self, forKey: .region) {
                resolvedBaseURL = region.baseURL
            } else {
                resolvedBaseURL = Self.defaultBaseURL
            }
        }

        self.init(
            id: id,
            displayName: displayName,
            baseURL: resolvedBaseURL,
            isEnabled: isEnabled,
            models: models,
            proxyOverride: proxyOverride
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(baseURL, forKey: .baseURL)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(models, forKey: .models)
        try container.encodeIfPresent(proxyOverride, forKey: .proxyOverride)
    }
}

public struct ChatGPTAccountConfig: Sendable, Equatable, Codable, Identifiable {
    public static let defaultBaseURL = URL(string: "https://chatgpt.com/backend-api/codex")!

    public var id: String
    public var displayName: String
    public var email: String?
    public var planType: String?
    public var baseURL: URL
    public var usageURL: URL?
    public var isEnabled: Bool
    public var models: [String]
    public var proxyOverride: UpstreamProxyMode?

    public init(
        id: String,
        displayName: String = "",
        email: String? = nil,
        planType: String? = nil,
        baseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        usageURL: URL? = nil,
        isEnabled: Bool = true,
        models: [String] = [],
        proxyOverride: UpstreamProxyMode? = nil
    ) {
        self.id = id
        self.displayName = displayName.isEmpty ? id : displayName
        self.email = email
        self.planType = planType
        self.baseURL = baseURL
        self.usageURL = usageURL
        self.isEnabled = isEnabled
        self.models = models
        self.proxyOverride = proxyOverride
    }
}

public struct ChatGPTOAuthCredential: Sendable, Equatable, Codable {
    public var accessToken: String
    public var refreshToken: String?
    public var accountID: String?
    public var expiresAt: Date?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        accountID: String? = nil,
        expiresAt: Date? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.accountID = accountID
        self.expiresAt = expiresAt
    }
}

public struct ModelRoutingRule: Sendable, Equatable, Codable, Identifiable {
    public var id: String
    public var pattern: String
    public var upstreamType: UpstreamType
    public var targetAccountID: String?
    public var targetModel: String?
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        pattern: String,
        upstreamType: UpstreamType,
        targetAccountID: String? = nil,
        targetModel: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.pattern = pattern
        self.upstreamType = upstreamType
        self.targetAccountID = targetAccountID
        self.targetModel = targetModel
        self.isEnabled = isEnabled
    }
}

public struct ProtocolDefaultUpstreams: Sendable, Equatable, Codable {
    public var chatCompletions: UpstreamType
    public var responses: UpstreamType
    public var anthropicMessages: UpstreamType

    public init(
        chatCompletions: UpstreamType = .openAI,
        responses: UpstreamType = .openAI,
        anthropicMessages: UpstreamType = .bailian
    ) {
        self.chatCompletions = chatCompletions
        self.responses = responses
        self.anthropicMessages = anthropicMessages
    }
}

public struct RelayPersistedConfig: Sendable, Equatable, Codable {
    public var host: String
    public var port: Int
    public var localAuthEnabled: Bool
    public var retentionDays: Int
    public var defaultProxyMode: UpstreamProxyMode
    public var upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode]
    public var openAIAccounts: [OpenAIAccountConfig]
    public var bailianAccounts: [BailianAccountConfig]
    public var chatGPTAccounts: [ChatGPTAccountConfig]
    public var primaryAccountIDs: [UpstreamType: String]
    public var selectedChatGPTAccountID: String?
    public var defaultUpstreams: ProtocolDefaultUpstreams
    public var routingRules: [ModelRoutingRule]
    public var parameterOverrideRules: [ParameterOverrideRule]

    public init(
        host: String = "127.0.0.1",
        port: Int = 8787,
        localAuthEnabled: Bool = false,
        retentionDays: Int = 90,
        defaultProxyMode: UpstreamProxyMode = .systemDefault,
        upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode] = [:],
        openAIAccounts: [OpenAIAccountConfig] = [],
        bailianAccounts: [BailianAccountConfig] = [],
        chatGPTAccounts: [ChatGPTAccountConfig] = [],
        primaryAccountIDs: [UpstreamType: String] = [:],
        selectedChatGPTAccountID: String? = nil,
        defaultUpstreams: ProtocolDefaultUpstreams = ProtocolDefaultUpstreams(),
        routingRules: [ModelRoutingRule] = [],
        parameterOverrideRules: [ParameterOverrideRule] = []
    ) {
        self.host = host
        self.port = port
        self.localAuthEnabled = localAuthEnabled
        self.retentionDays = max(1, retentionDays)
        self.defaultProxyMode = defaultProxyMode
        self.upstreamProxyOverrides = upstreamProxyOverrides
        self.openAIAccounts = openAIAccounts
        self.bailianAccounts = bailianAccounts
        self.chatGPTAccounts = chatGPTAccounts
        self.primaryAccountIDs = primaryAccountIDs
        self.selectedChatGPTAccountID = selectedChatGPTAccountID
        self.defaultUpstreams = defaultUpstreams
        self.routingRules = routingRules
        self.parameterOverrideRules = parameterOverrideRules
    }

    private enum CodingKeys: String, CodingKey {
        case host
        case port
        case localAuthEnabled
        case retentionDays
        case defaultProxyMode
        case upstreamProxyOverrides
        case openAIAccounts
        case bailianAccounts
        case chatGPTAccounts
        case primaryAccountIDs
        case selectedChatGPTAccountID
        case defaultUpstreams
        case routingRules
        case parameterOverrideRules
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            host: try container.decodeIfPresent(String.self, forKey: .host) ?? "127.0.0.1",
            port: try container.decodeIfPresent(Int.self, forKey: .port) ?? 8787,
            localAuthEnabled: try container.decodeIfPresent(Bool.self, forKey: .localAuthEnabled) ?? false,
            retentionDays: try container.decodeIfPresent(Int.self, forKey: .retentionDays) ?? 90,
            defaultProxyMode: try container.decodeIfPresent(UpstreamProxyMode.self, forKey: .defaultProxyMode) ?? .systemDefault,
            upstreamProxyOverrides: try container.decodeIfPresent([UpstreamType: UpstreamProxyMode].self, forKey: .upstreamProxyOverrides) ?? [:],
            openAIAccounts: try container.decodeIfPresent([OpenAIAccountConfig].self, forKey: .openAIAccounts) ?? [],
            bailianAccounts: try container.decodeIfPresent([BailianAccountConfig].self, forKey: .bailianAccounts) ?? [],
            chatGPTAccounts: try container.decodeIfPresent([ChatGPTAccountConfig].self, forKey: .chatGPTAccounts) ?? [],
            primaryAccountIDs: try container.decodeIfPresent([UpstreamType: String].self, forKey: .primaryAccountIDs) ?? [:],
            selectedChatGPTAccountID: try container.decodeIfPresent(String.self, forKey: .selectedChatGPTAccountID),
            defaultUpstreams: try container.decodeIfPresent(ProtocolDefaultUpstreams.self, forKey: .defaultUpstreams) ?? ProtocolDefaultUpstreams(),
            routingRules: try container.decodeIfPresent([ModelRoutingRule].self, forKey: .routingRules) ?? [],
            parameterOverrideRules: try container.decodeIfPresent([ParameterOverrideRule].self, forKey: .parameterOverrideRules) ?? []
        )
    }
}

public struct RelayCredentials: Sendable, Equatable, Codable {
    public var localBearerToken: String?
    public var openAIAPIKeys: [String: String]
    public var bailianAPIKeys: [String: String]
    public var chatGPTTokens: [String: ChatGPTOAuthCredential]

    public init(
        localBearerToken: String? = nil,
        openAIAPIKeys: [String: String] = [:],
        bailianAPIKeys: [String: String] = [:],
        chatGPTTokens: [String: ChatGPTOAuthCredential] = [:]
    ) {
        self.localBearerToken = localBearerToken
        self.openAIAPIKeys = openAIAPIKeys
        self.bailianAPIKeys = bailianAPIKeys
        self.chatGPTTokens = chatGPTTokens
    }

    public var allSecrets: [String] {
        var secrets: [String] = []
        if let localBearerToken, !localBearerToken.isEmpty {
            secrets.append(localBearerToken)
        }
        secrets.append(contentsOf: openAIAPIKeys.values.filter { !$0.isEmpty })
        secrets.append(contentsOf: bailianAPIKeys.values.filter { !$0.isEmpty })
        for cred in chatGPTTokens.values {
            if !cred.accessToken.isEmpty {
                secrets.append(cred.accessToken)
            }
            if let refresh = cred.refreshToken, !refresh.isEmpty {
                secrets.append(refresh)
            }
        }
        return secrets
    }
}

public struct OpenAIUpstreamConfig: Sendable, Equatable, Codable {
    public var accountID: String
    public var baseURL: URL
    public var apiKey: String

    public init(
        accountID: String = "default",
        baseURL: URL = URL(string: "https://api.openai.com")!,
        apiKey: String
    ) {
        self.accountID = accountID
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public struct RelayGatewayConfig: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var localAuthEnabled: Bool
    public var localBearerToken: String?
    public var openAIAccounts: [OpenAIAccountConfig]
    public var bailianAccounts: [BailianAccountConfig]
    public var chatGPTAccounts: [ChatGPTAccountConfig]
    public var primaryAccountIDs: [UpstreamType: String]
    public var selectedChatGPTAccountID: String?
    public var defaultProxyMode: UpstreamProxyMode
    public var upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode]
    public var defaultUpstreams: ProtocolDefaultUpstreams
    public var routingRules: [ModelRoutingRule]
    public var parameterOverrideRules: [ParameterOverrideRule]
    public var credentials: RelayCredentials
    public var chatGPTOAuth: ChatGPTOAuthConfiguration
    public var chatGPTQuotaPollInterval: TimeInterval
    public var dataDirectory: URL
    public var retentionDays: Int
    public var version: String

    public init(
        host: String = "127.0.0.1",
        port: Int = 8787,
        localBearerToken: String? = nil,
        openAIUpstream: OpenAIUpstreamConfig? = nil,
        chatGPTOAuth: ChatGPTOAuthConfiguration = .default,
        chatGPTQuotaPollInterval: TimeInterval = 180,
        dataDirectory: URL = RelayGatewayConfig.defaultDataDirectory,
        retentionDays: Int = 90,
        version: String = RelayCoreVersion.current
    ) {
        self.host = host
        self.port = port
        self.localAuthEnabled = !(localBearerToken?.isEmpty ?? true)
        self.localBearerToken = localBearerToken
        if let openAIUpstream {
            self.openAIAccounts = [
                OpenAIAccountConfig(
                    id: openAIUpstream.accountID,
                    displayName: openAIUpstream.accountID,
                    baseURL: openAIUpstream.baseURL
                )
            ]
            self.credentials = RelayCredentials(
                localBearerToken: localBearerToken,
                openAIAPIKeys: [openAIUpstream.accountID: openAIUpstream.apiKey]
            )
            self.primaryAccountIDs = [.openAI: openAIUpstream.accountID]
        } else {
            self.openAIAccounts = []
            self.credentials = RelayCredentials(localBearerToken: localBearerToken)
            self.primaryAccountIDs = [:]
        }
        self.bailianAccounts = []
        self.chatGPTAccounts = []
        self.selectedChatGPTAccountID = nil
        self.defaultProxyMode = .systemDefault
        self.upstreamProxyOverrides = [:]
        self.defaultUpstreams = ProtocolDefaultUpstreams()
        self.routingRules = []
        self.parameterOverrideRules = []
        self.chatGPTOAuth = chatGPTOAuth
        self.chatGPTQuotaPollInterval = max(0.01, chatGPTQuotaPollInterval)
        self.dataDirectory = dataDirectory
        self.retentionDays = max(1, retentionDays)
        self.version = version
    }

    public init(
        persisted: RelayPersistedConfig,
        credentials: RelayCredentials = RelayCredentials(),
        chatGPTOAuth: ChatGPTOAuthConfiguration = .default,
        chatGPTQuotaPollInterval: TimeInterval = 180,
        dataDirectory: URL = RelayGatewayConfig.defaultDataDirectory,
        version: String = RelayCoreVersion.current
    ) {
        self.host = persisted.host
        self.port = persisted.port
        self.localAuthEnabled = persisted.localAuthEnabled
        self.localBearerToken = persisted.localAuthEnabled ? credentials.localBearerToken : nil
        self.openAIAccounts = persisted.openAIAccounts
        self.bailianAccounts = persisted.bailianAccounts
        self.chatGPTAccounts = persisted.chatGPTAccounts
        self.primaryAccountIDs = persisted.primaryAccountIDs
        self.selectedChatGPTAccountID = persisted.selectedChatGPTAccountID
        self.defaultProxyMode = persisted.defaultProxyMode
        self.upstreamProxyOverrides = persisted.upstreamProxyOverrides
        self.defaultUpstreams = persisted.defaultUpstreams
        self.routingRules = persisted.routingRules
        self.parameterOverrideRules = persisted.parameterOverrideRules
        self.credentials = credentials
        self.chatGPTOAuth = chatGPTOAuth
        self.chatGPTQuotaPollInterval = max(0.01, chatGPTQuotaPollInterval)
        self.dataDirectory = dataDirectory
        self.retentionDays = max(1, persisted.retentionDays)
        self.version = version
    }

    public var persistedConfig: RelayPersistedConfig {
        RelayPersistedConfig(
            host: host,
            port: port,
            localAuthEnabled: localAuthEnabled,
            retentionDays: retentionDays,
            defaultProxyMode: defaultProxyMode,
            upstreamProxyOverrides: upstreamProxyOverrides,
            openAIAccounts: openAIAccounts,
            bailianAccounts: bailianAccounts,
            chatGPTAccounts: chatGPTAccounts,
            primaryAccountIDs: primaryAccountIDs,
            selectedChatGPTAccountID: selectedChatGPTAccountID,
            defaultUpstreams: defaultUpstreams,
            routingRules: routingRules,
            parameterOverrideRules: parameterOverrideRules
        )
    }

    public static var defaultDataDirectory: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("RelayBar", isDirectory: true)
    }
}

public struct BoundAddress: Sendable, Equatable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    public var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }
}

final class LiveGatewayConfigBox: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<RelayGatewayConfig>

    init(_ config: RelayGatewayConfig) {
        self.lock = OSAllocatedUnfairLock(initialState: config)
    }

    var current: RelayGatewayConfig {
        lock.withLock { $0 }
    }

    @discardableResult
    func update<T: Sendable>(_ body: @Sendable (inout RelayGatewayConfig) -> T) -> T {
        lock.withLock { body(&$0) }
    }
}
