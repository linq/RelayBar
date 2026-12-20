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

public struct NormalizedTokenUsage: Sendable, Codable, Equatable {
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let outputTokens: Int
    public let reasoningTokens: Int

    public init(
        uncachedInputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningTokens: Int = 0
    ) {
        self.uncachedInputTokens = max(0, uncachedInputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.cacheWriteTokens = max(0, cacheWriteTokens)
        self.outputTokens = max(0, outputTokens)
        self.reasoningTokens = max(0, reasoningTokens)
    }

    public var totalInputTokens: Int {
        uncachedInputTokens + cacheReadTokens + cacheWriteTokens
    }

    public var totalTokens: Int {
        totalInputTokens + outputTokens
    }

    public var cacheHitRate: Double? {
        guard totalInputTokens > 0 else { return nil }
        return min(1.0, max(0.0, Double(cacheReadTokens) / Double(totalInputTokens)))
    }

    public static func normalize(
        protocolKind: RelayProtocol,
        inputTokens: Int?,
        outputTokens: Int?,
        cachedTokens: Int?,
        cacheCreationTokens: Int?,
        cacheReadTokens: Int?,
        reasoningTokens: Int?
    ) -> NormalizedTokenUsage {
        let output = max(0, outputTokens ?? 0)
        let reasoning = max(0, reasoningTokens ?? 0)

        switch protocolKind {
        case .anthropicMessages:
            let uncachedInput = max(0, inputTokens ?? 0)
            let cacheWrite = max(0, cacheCreationTokens ?? 0)
            let cacheRead: Int
            if let explicitRead = cacheReadTokens {
                cacheRead = max(0, explicitRead)
            } else if cacheCreationTokens == nil, let legacyCached = cachedTokens {
                cacheRead = max(0, legacyCached)
            } else {
                cacheRead = 0
            }
            return NormalizedTokenUsage(
                uncachedInputTokens: uncachedInput,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: output,
                reasoningTokens: reasoning
            )

        case .openAIChatCompletions, .openAIResponses:
            let rawInput = max(0, inputTokens ?? 0)
            let rawCacheRead = max(0, cacheReadTokens ?? cachedTokens ?? 0)
            let cacheRead = min(rawInput, rawCacheRead)
            let uncachedInput = max(0, rawInput - cacheRead)
            let cacheWrite = max(0, cacheCreationTokens ?? 0)
            return NormalizedTokenUsage(
                uncachedInputTokens: uncachedInput,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: output,
                reasoningTokens: reasoning
            )
        }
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
    public let reasoningTokens: Int?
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
        case reasoningTokens = "reasoning_tokens"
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
        reasoningTokens: Int? = nil,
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
        self.reasoningTokens = reasoningTokens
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

    public var normalizedUsage: NormalizedTokenUsage {
        NormalizedTokenUsage.normalize(
            protocolKind: protocolKind,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens,
            cacheCreationTokens: cacheCreationTokens,
            cacheReadTokens: cacheReadTokens,
            reasoningTokens: reasoningTokens
        )
    }
}

public struct TodayMetricsSummary: Sendable, Codable, Equatable {
    public let requestCount: Int
    public let successCount: Int
    public let errorCount: Int
    public let inputTokens: Int
    public let outputTokens: Int
    public let cachedTokens: Int
    public let uncachedInputTokens: Int
    public let cacheReadTokens: Int
    public let cacheWriteTokens: Int
    public let reasoningTokens: Int
    public let estimatedCostUSD: Double?
    public let pricedRequestCount: Int
    public let unpricedRequestCount: Int
    public let averageTTFTMs: Double?
    public let medianTTFTMs: Double?
    public let ttftSampleCount: Int
    public let averageTokensPerSecond: Double?
    public let streamingAverageTokensPerSecond: Double?
    public let streamingSpeedSampleCount: Int

    public var totalInputTokens: Int {
        uncachedInputTokens + cacheReadTokens + cacheWriteTokens
    }

    public var totalTokens: Int {
        totalInputTokens + outputTokens
    }

    public var cacheHitRate: Double {
        let denominator = totalInputTokens
        guard denominator > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(cacheReadTokens) / Double(denominator)))
    }

    enum CodingKeys: String, CodingKey {
        case requestCount = "request_count"
        case successCount = "success_count"
        case errorCount = "error_count"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
        case cachedTokens = "cached_tokens"
        case uncachedInputTokens = "uncached_input_tokens"
        case cacheReadTokens = "cache_read_tokens"
        case cacheWriteTokens = "cache_write_tokens"
        case reasoningTokens = "reasoning_tokens"
        case estimatedCostUSD = "estimated_cost_usd"
        case pricedRequestCount = "priced_request_count"
        case unpricedRequestCount = "unpriced_request_count"
        case averageTTFTMs = "average_ttft_ms"
        case medianTTFTMs = "median_ttft_ms"
        case ttftSampleCount = "ttft_sample_count"
        case averageTokensPerSecond = "average_tokens_per_second"
        case streamingAverageTokensPerSecond = "streaming_average_tokens_per_second"
        case streamingSpeedSampleCount = "streaming_speed_sample_count"
    }

    public init(
        requestCount: Int = 0,
        successCount: Int = 0,
        errorCount: Int = 0,
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cachedTokens: Int = 0,
        uncachedInputTokens: Int? = nil,
        cacheReadTokens: Int? = nil,
        cacheWriteTokens: Int = 0,
        reasoningTokens: Int = 0,
        estimatedCostUSD: Double? = nil,
        pricedRequestCount: Int = 0,
        unpricedRequestCount: Int = 0,
        averageTTFTMs: Double? = nil,
        medianTTFTMs: Double? = nil,
        ttftSampleCount: Int = 0,
        averageTokensPerSecond: Double? = nil,
        streamingAverageTokensPerSecond: Double? = nil,
        streamingSpeedSampleCount: Int = 0
    ) {
        self.requestCount = requestCount
        self.successCount = successCount
        self.errorCount = errorCount
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedTokens = cachedTokens
        let resolvedCacheRead = max(0, cacheReadTokens ?? cachedTokens)
        let resolvedUncached = max(0, uncachedInputTokens ?? max(0, inputTokens - min(inputTokens, resolvedCacheRead)))
        self.uncachedInputTokens = resolvedUncached
        self.cacheReadTokens = resolvedCacheRead
        self.cacheWriteTokens = max(0, cacheWriteTokens)
        self.reasoningTokens = max(0, reasoningTokens)
        self.estimatedCostUSD = estimatedCostUSD ?? (requestCount == 0 ? 0.0 : nil)
        self.pricedRequestCount = max(0, pricedRequestCount)
        self.unpricedRequestCount = max(0, unpricedRequestCount)
        self.averageTTFTMs = averageTTFTMs
        self.medianTTFTMs = medianTTFTMs
        self.ttftSampleCount = max(0, ttftSampleCount)
        self.averageTokensPerSecond = averageTokensPerSecond
        self.streamingAverageTokensPerSecond = streamingAverageTokensPerSecond
        self.streamingSpeedSampleCount = max(0, streamingSpeedSampleCount)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let requestCount = try container.decode(Int.self, forKey: .requestCount)
        let successCount = try container.decode(Int.self, forKey: .successCount)
        let errorCount = try container.decode(Int.self, forKey: .errorCount)
        let inputTokens = try container.decode(Int.self, forKey: .inputTokens)
        let outputTokens = try container.decode(Int.self, forKey: .outputTokens)
        let cachedTokens = try container.decode(Int.self, forKey: .cachedTokens)
        let uncachedInputTokens = try container.decodeIfPresent(Int.self, forKey: .uncachedInputTokens)
        let cacheReadTokens = try container.decodeIfPresent(Int.self, forKey: .cacheReadTokens)
        let cacheWriteTokens = try container.decodeIfPresent(Int.self, forKey: .cacheWriteTokens) ?? 0
        let reasoningTokens = try container.decodeIfPresent(Int.self, forKey: .reasoningTokens) ?? 0
        let estimatedCostUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostUSD)
        let pricedRequestCount = try container.decodeIfPresent(Int.self, forKey: .pricedRequestCount) ?? 0
        let unpricedRequestCount = try container.decodeIfPresent(Int.self, forKey: .unpricedRequestCount) ?? 0
        let averageTTFTMs = try container.decodeIfPresent(Double.self, forKey: .averageTTFTMs)
        let medianTTFTMs = try container.decodeIfPresent(Double.self, forKey: .medianTTFTMs)
        let ttftSampleCount = try container.decodeIfPresent(Int.self, forKey: .ttftSampleCount) ?? 0
        let averageTokensPerSecond = try container.decodeIfPresent(Double.self, forKey: .averageTokensPerSecond)
        let streamingAverageTokensPerSecond = try container.decodeIfPresent(Double.self, forKey: .streamingAverageTokensPerSecond)
        let streamingSpeedSampleCount = try container.decodeIfPresent(Int.self, forKey: .streamingSpeedSampleCount) ?? 0

        self.init(
            requestCount: requestCount,
            successCount: successCount,
            errorCount: errorCount,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cachedTokens: cachedTokens,
            uncachedInputTokens: uncachedInputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheWriteTokens: cacheWriteTokens,
            reasoningTokens: reasoningTokens,
            estimatedCostUSD: estimatedCostUSD,
            pricedRequestCount: pricedRequestCount,
            unpricedRequestCount: unpricedRequestCount,
            averageTTFTMs: averageTTFTMs,
            medianTTFTMs: medianTTFTMs,
            ttftSampleCount: ttftSampleCount,
            averageTokensPerSecond: averageTokensPerSecond,
            streamingAverageTokensPerSecond: streamingAverageTokensPerSecond,
            streamingSpeedSampleCount: streamingSpeedSampleCount
        )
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
    public let todaySummaryByUpstream: [UpstreamType: TodayMetricsSummary]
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
        case todaySummaryByUpstream = "today_summary_by_upstream"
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
        todaySummaryByUpstream: [UpstreamType: TodayMetricsSummary] = [:],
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
        self.todaySummaryByUpstream = todaySummaryByUpstream
        self.accountHealth = accountHealth
        self.activeChatGPTAccountID = activeChatGPTAccountID
        self.chatGPTQuotas = chatGPTQuotas
    }

    public func todaySummary(for upstream: UpstreamType?) -> TodayMetricsSummary {
        guard let upstream else { return todaySummary }
        return todaySummaryByUpstream[upstream] ?? .empty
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
        self.todaySummaryByUpstream = try container.decodeIfPresent(
            [UpstreamType: TodayMetricsSummary].self,
            forKey: .todaySummaryByUpstream
        ) ?? [:]
        self.accountHealth = try container.decodeIfPresent([AccountHealthSnapshot].self, forKey: .accountHealth) ?? []
        self.activeChatGPTAccountID = try container.decodeIfPresent(String.self, forKey: .activeChatGPTAccountID)
        self.chatGPTQuotas = try container.decodeIfPresent([ChatGPTAccountQuotaSnapshot].self, forKey: .chatGPTQuotas) ?? []
    }
}
