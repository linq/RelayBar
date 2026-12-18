import Foundation

public enum RelayProtocol: String, Sendable, Codable, Equatable {
    case openAIChatCompletions = "openai_chat_completions"
    case openAIResponses = "openai_responses"
    case anthropicMessages = "anthropic_messages"
}

public enum RelayTransport: String, Sendable, Codable, Equatable {
    case http = "http"
    case websocket = "websocket"
}

public enum UpstreamType: String, Sendable, Codable, Equatable, Hashable, CaseIterable, CodingKeyRepresentable {
    case openAI = "openai"
    case chatGPT = "chatgpt"
    case bailian = "bailian"
}

public enum TokensPerSecondBasis: String, Sendable, Codable, Equatable {
    case generationWindow = "generation_window"
    case totalDurationFallback = "total_duration_fallback"
    case nonStreamingTotalDuration = "non_streaming_total_duration"
}

public struct InFlightRequestSnapshot: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let startedAt: Date
    public let protocolKind: RelayProtocol
    public let transport: RelayTransport
    public let isStreaming: Bool
    public let route: String
    public let upstreamType: UpstreamType
    public let accountID: String
    public let requestedModel: String?
    public let parameterOverrideSummary: String?

    enum CodingKeys: String, CodingKey {
        case id
        case startedAt = "started_at"
        case protocolKind = "protocol"
        case transport
        case isStreaming = "is_streaming"
        case route
        case upstreamType = "upstream_type"
        case accountID = "account_id"
        case requestedModel = "requested_model"
        case parameterOverrideSummary = "parameter_override_summary"
    }

    public init(
        id: String,
        startedAt: Date,
        protocolKind: RelayProtocol,
        transport: RelayTransport,
        isStreaming: Bool,
        route: String,
        upstreamType: UpstreamType,
        accountID: String,
        requestedModel: String?,
        parameterOverrideSummary: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.protocolKind = protocolKind
        self.transport = transport
        self.isStreaming = isStreaming
        self.route = route
        self.upstreamType = upstreamType
        self.accountID = accountID
        self.requestedModel = requestedModel
        self.parameterOverrideSummary = parameterOverrideSummary
    }
}

public struct RequestMetricRecord: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let createdAt: Date
    public let protocolKind: RelayProtocol
    public let transport: RelayTransport
    public let isStreaming: Bool
    public let route: String
    public let upstreamType: UpstreamType
    public let accountID: String
    public let requestedModel: String?
    public let mappedModel: String?
    public let statusCode: Int?
    public let inputTokens: Int?
    public let outputTokens: Int?
    public let cachedTokens: Int?
    public let cacheCreationTokens: Int?
    public let cacheReadTokens: Int?
    public let ttftMs: Double?
    public let durationMs: Double
    public let tokensPerSecond: Double?
    public let tokensPerSecondBasis: TokensPerSecondBasis?
    public let errorSummary: String?
    public let parameterOverrideSummary: String?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case protocolKind = "protocol"
        case transport
        case isStreaming = "is_streaming"
        case route
        case upstreamType = "upstream_type"
        case accountID = "account_id"
        case requestedModel = "requested_model"
        case mappedModel = "mapped_model"
        case statusCode = "status_code"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case cacheCreationTokens = "cache_creation_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case ttftMs = "ttft_ms"
        case durationMs = "duration_ms"
        case tokensPerSecond = "tokens_per_second"
        case tokensPerSecondBasis = "tokens_per_second_basis"
        case errorSummary = "error_summary"
        case parameterOverrideSummary = "parameter_override_summary"
    }

    public init(
        id: String,
        createdAt: Date,
        protocolKind: RelayProtocol,
        transport: RelayTransport,
        isStreaming: Bool,
        route: String,
        upstreamType: UpstreamType,
        accountID: String,
        requestedModel: String?,
        mappedModel: String?,
        statusCode: Int?,
        inputTokens: Int?,
        outputTokens: Int?,
        cachedTokens: Int?,
        cacheCreationTokens: Int? = nil,
        cacheReadTokens: Int? = nil,
        ttftMs: Double?,
        durationMs: Double,
        tokensPerSecond: Double?,
        tokensPerSecondBasis: TokensPerSecondBasis? = nil,
        errorSummary: String?,
        parameterOverrideSummary: String? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.protocolKind = protocolKind
        self.transport = transport
        self.isStreaming = isStreaming
        self.route = route
        self.upstreamType = upstreamType
        self.accountID = accountID
        self.requestedModel = requestedModel
        self.mappedModel = mappedModel
        self.statusCode = statusCode
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.cacheCreationTokens = cacheCreationTokens
        self.cacheReadTokens = cacheReadTokens
        self.ttftMs = ttftMs
        self.durationMs = durationMs
        self.tokensPerSecond = tokensPerSecond
        self.tokensPerSecondBasis = tokensPerSecondBasis
        self.errorSummary = errorSummary
        self.parameterOverrideSummary = parameterOverrideSummary
    }

    public var isSuccess: Bool {
        guard errorSummary == nil, let statusCode else { return false }
        return (200..<400).contains(statusCode)
    }
}

public struct TodayMetricsSummary: Sendable, Codable, Equatable {
    public let requestCount: Int
    public let successCount: Int
    public let errorCount: Int
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedTokens: Int
    public let averageTTFTMs: Double?
    public let averageTokensPerSecond: Double?

    enum CodingKeys: String, CodingKey {
        case requestCount = "request_count"
        case successCount = "success_count"
        case errorCount = "error_count"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case averageTTFTMs = "average_ttft_ms"
        case averageTokensPerSecond = "average_tokens_per_second"
    }

    public init(
        requestCount: Int = 0,
        successCount: Int = 0,
        errorCount: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedTokens: Int = 0,
        averageTTFTMs: Double? = nil,
        averageTokensPerSecond: Double? = nil
    ) {
        self.requestCount = requestCount
        self.successCount = successCount
        self.errorCount = errorCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        self.averageTTFTMs = averageTTFTMs
        self.averageTokensPerSecond = averageTokensPerSecond
    }

    public static let empty = TodayMetricsSummary()
}

public struct RelayStatusSnapshot: Sendable, Codable, Equatable {
    public let isRunning: Bool
    public let host: String
    public let port: Int?
    public let version: String
    public let generatedAt: Date
    public let inFlightRequests: [InFlightRequestSnapshot]
    public let recentRequests: [RequestMetricRecord]
    public let todaySummary: TodayMetricsSummary
    public let accountHealth: [AccountHealthSnapshot]
    public let activeChatGPTAccountID: String?
    public let chatGPTQuotas: [ChatGPTAccountQuotaSnapshot]

    enum CodingKeys: String, CodingKey {
        case isRunning = "is_running"
        case host
        case port
        case version
        case generatedAt = "generated_at"
        case inFlightRequests = "in_flight_requests"
        case recentRequests = "recent_requests"
        case todaySummary = "today_summary"
        case accountHealth = "account_health"
        case activeChatGPTAccountID = "active_chatgpt_account_id"
        case chatGPTQuotas = "chatgpt_quotas"
    }

    public init(
        isRunning: Bool,
        host: String,
        port: Int?,
        version: String,
        generatedAt: Date,
        inFlightRequests: [InFlightRequestSnapshot],
        recentRequests: [RequestMetricRecord],
        todaySummary: TodayMetricsSummary,
        accountHealth: [AccountHealthSnapshot] = [],
        activeChatGPTAccountID: String? = nil,
        chatGPTQuotas: [ChatGPTAccountQuotaSnapshot] = []
    ) {
        self.isRunning = isRunning
        self.host = host
        self.port = port
        self.version = version
        self.generatedAt = generatedAt
        self.inFlightRequests = inFlightRequests
        self.recentRequests = recentRequests
        self.todaySummary = todaySummary
        self.accountHealth = accountHealth
        self.activeChatGPTAccountID = activeChatGPTAccountID
        self.chatGPTQuotas = chatGPTQuotas
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isRunning = try container.decode(Bool.self, forKey: .isRunning)
        self.host = try container.decode(String.self, forKey: .host)
        self.port = try container.decodeIfPresent(Int.self, forKey: .port)
        self.version = try container.decode(String.self, forKey: .version)
        self.generatedAt = try container.decode(Date.self, forKey: .generatedAt)
        self.inFlightRequests = try container.decode([InFlightRequestSnapshot].self, forKey: .inFlightRequests)
        self.recentRequests = try container.decode([RequestMetricRecord].self, forKey: .recentRequests)
        self.todaySummary = try container.decode(TodayMetricsSummary.self, forKey: .todaySummary)
        self.accountHealth = try container.decodeIfPresent([AccountHealthSnapshot].self, forKey: .accountHealth) ?? []
        self.activeChatGPTAccountID = try container.decodeIfPresent(String.self, forKey: .activeChatGPTAccountID)
        self.chatGPTQuotas = try container.decodeIfPresent([ChatGPTAccountQuotaSnapshot].self, forKey: .chatGPTQuotas) ?? []
    }
}
