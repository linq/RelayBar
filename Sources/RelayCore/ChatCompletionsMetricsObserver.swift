import Foundation
import os

struct ExtractedTokenUsage: Sendable {
    var inputTokens: Int?
    var outputTokens: Int?
    var cachedTokens: Int?
    var cacheCreationTokens: Int?
    var cacheReadTokens: Int?
    var reasoningTokens: Int?
}

enum ResponsesWebSocketEventOutcome: Sendable {
    case ongoing
    case completed(statusCode: Int, explicitErrorMessage: String?)
}

final class RequestMetricsObserver: @unchecked Sendable {
    private static let maxNonStreamBodyBytes = 4 * 1024 * 1024
    private static let maxErrorBodyBytes = 4 * 1024

    private struct State {
        var accountID: String
        var statusCode: Int?
        var responseIsEventStream: Bool?
        var firstTokenAt: Date?
        var usage = ExtractedTokenUsage()
        var mappedModel: String?
        var sseLineBuffer = Data()
        var nonStreamBodyBuffer = Data()
        var errorBodyBuffer = Data()
        var streamErrorMessage: String?
        var finalized = false

        func effectiveIsStreaming(requestedStreaming: Bool) -> Bool {
            responseIsEventStream ?? requestedStreaming
        }
    }

    private let metadata: InFlightRequestSnapshot
    private let initialMappedModel: String?
    private let state: OSAllocatedUnfairLock<State>

    init(metadata: InFlightRequestSnapshot, initialMappedModel: String? = nil) {
        self.metadata = metadata
        self.initialMappedModel = initialMappedModel
        self.state = OSAllocatedUnfairLock(initialState: State(accountID: metadata.accountID))
    }

    func updateAccountID(_ accountID: String) {
        state.withLock { $0.accountID = accountID }
    }

    func recordHead(statusCode: Int, contentType: String?) {
        state.withLock { state in
            state.statusCode = statusCode
            if let lower = contentType?.lowercased() {
                if lower.contains("text/event-stream") {
                    state.responseIsEventStream = true
                } else if lower.contains("application/json") {
                    state.responseIsEventStream = false
                }
            }
        }
    }

    func consumeChunk(_ chunk: Data, at now: Date) {
        guard !chunk.isEmpty else { return }
        state.withLock { state in
            if let status = state.statusCode, status >= 400 {
                let remaining = Self.maxErrorBodyBytes - state.errorBodyBuffer.count
                if remaining > 0 {
                    state.errorBodyBuffer.append(chunk.prefix(remaining))
                }
                return
            }

            if state.effectiveIsStreaming(requestedStreaming: metadata.isStreaming) {
                state.sseLineBuffer.append(chunk)
                Self.drainSSELines(from: &state, protocolKind: metadata.protocolKind, at: now)
            } else {
                let remaining = Self.maxNonStreamBodyBytes - state.nonStreamBodyBuffer.count
                if remaining > 0 {
                    state.nonStreamBodyBuffer.append(chunk.prefix(remaining))
                }
            }
        }
    }

    func recordTranslatedProgress(_ update: TranslatedStreamMetricsUpdate, at now: Date) {
        state.withLock { state in
            if let mappedModel = update.mappedModel, !mappedModel.isEmpty {
                state.mappedModel = mappedModel
            }
            if let usage = update.usage {
                if let input = usage.inputTokens {
                    state.usage.inputTokens = input
                }
                if let output = usage.outputTokens {
                    state.usage.outputTokens = output
                }
                if let cached = usage.cachedTokens {
                    state.usage.cachedTokens = cached
                }
                if let cacheCreation = usage.cacheCreationTokens {
                    state.usage.cacheCreationTokens = cacheCreation
                }
                if let cacheRead = usage.cacheReadTokens {
                    state.usage.cacheReadTokens = cacheRead
                }
                if let reasoning = usage.reasoningTokens {
                    state.usage.reasoningTokens = reasoning
                }
            }
            if state.firstTokenAt == nil, update.hasEffectiveTokenDelta {
                state.firstTokenAt = now
            }
            if let streamErr = update.streamErrorMessage, !streamErr.isEmpty {
                state.streamErrorMessage = streamErr
            }
        }
    }

    func consumeResponsesWebSocketEvent(_ json: [String: Any], at now: Date) -> ResponsesWebSocketEventOutcome {
        let streamErr = Self.extractMidStreamErrorMessage(from: json)
        let responseDict = json["response"] as? [String: Any]
        let parsedModel: String? = {
            if let model = responseDict?["model"] as? String, !model.isEmpty {
                return model
            }
            if let model = json["model"] as? String, !model.isEmpty {
                return model
            }
            return nil
        }()

        var extractedUsage = ExtractedTokenUsage()
        if let responseDict {
            Self.extractResponsesUsage(from: responseDict, into: &extractedUsage)
        }
        Self.extractResponsesUsage(from: json, into: &extractedUsage)

        let isTextDelta = Self.hasEffectiveResponsesTextDelta(in: json)
        let eventType = (json["type"] as? String)?.lowercased()
        let responseFailed: Bool = {
            guard let responseDict else { return false }
            let status = (responseDict["status"] as? String)?.lowercased()
            return status == "failed" || responseDict["error"] != nil
        }()
        let eventErrCode = Self.extractEventErrorStatusCode(from: json)

        let usageSnapshot = extractedUsage
        return state.withLock { state in
            if let streamErr {
                state.streamErrorMessage = streamErr
            }
            if let parsedModel {
                state.mappedModel = parsedModel
            }
            if let input = usageSnapshot.inputTokens {
                state.usage.inputTokens = input
            }
            if let output = usageSnapshot.outputTokens {
                state.usage.outputTokens = output
            }
            if let cached = usageSnapshot.cachedTokens {
                state.usage.cachedTokens = cached
            }
            if let cacheCreation = usageSnapshot.cacheCreationTokens {
                state.usage.cacheCreationTokens = cacheCreation
            }
            if let cacheRead = usageSnapshot.cacheReadTokens {
                state.usage.cacheReadTokens = cacheRead
            }
            if let reasoning = usageSnapshot.reasoningTokens {
                state.usage.reasoningTokens = reasoning
            }

            if state.firstTokenAt == nil, isTextDelta {
                state.firstTokenAt = now
            }

            guard let eventType else {
                return .ongoing
            }

            switch eventType {
            case "response.completed":
                if responseFailed {
                    let errCode = eventErrCode ?? 500
                    let errMsg = state.streamErrorMessage ?? "Upstream response failed"
                    state.statusCode = errCode
                    return .completed(statusCode: errCode, explicitErrorMessage: errMsg)
                }
                state.statusCode = 200
                return .completed(statusCode: 200, explicitErrorMessage: nil)

            case "response.incomplete":
                state.statusCode = 200
                return .completed(statusCode: 200, explicitErrorMessage: nil)

            case "response.failed":
                let errCode = eventErrCode ?? 500
                let errMsg = state.streamErrorMessage ?? "Upstream response failed"
                state.statusCode = errCode
                return .completed(statusCode: errCode, explicitErrorMessage: errMsg)

            case "error":
                let errCode = eventErrCode ?? 500
                let errMsg = state.streamErrorMessage ?? "Upstream WebSocket error"
                state.statusCode = errCode
                return .completed(statusCode: errCode, explicitErrorMessage: errMsg)

            default:
                return .ongoing
            }
        }
    }

    func finalizeIfNeeded(
        completedAt: Date,
        fallbackStatusCode: Int? = nil,
        transportError: Error? = nil,
        explicitErrorMessage: String? = nil,
        knownSecrets: [String] = []
    ) -> RequestMetricRecord? {
        state.withLock { state in
            guard !state.finalized else { return nil }
            state.finalized = true

            let isStreaming = state.effectiveIsStreaming(requestedStreaming: metadata.isStreaming)

            if isStreaming {
                if !state.sseLineBuffer.isEmpty {
                    Self.processSSELine(state.sseLineBuffer, protocolKind: metadata.protocolKind, state: &state, at: completedAt)
                    state.sseLineBuffer.removeAll(keepingCapacity: false)
                }
            } else if !state.nonStreamBodyBuffer.isEmpty {
                Self.parseNonStreamingResponseBody(state.nonStreamBodyBuffer, protocolKind: metadata.protocolKind, state: &state)
                state.nonStreamBodyBuffer.removeAll(keepingCapacity: false)
            }

            let errorBodySnapshot = state.errorBodyBuffer
            state.errorBodyBuffer.removeAll(keepingCapacity: false)

            let finalStatusCode = state.statusCode ?? fallbackStatusCode
            let errorSummary = ErrorSummarySanitizer.buildSummary(
                statusCode: finalStatusCode,
                errorBody: errorBodySnapshot,
                transportError: transportError,
                explicitMessage: explicitErrorMessage ?? state.streamErrorMessage,
                knownSecrets: knownSecrets
            )
            let totalSeconds = max(0, completedAt.timeIntervalSince(metadata.startedAt))
            let durationMs = totalSeconds * 1000.0

            let ttftMs: Double?
            if isStreaming, let firstTokenAt = state.firstTokenAt {
                ttftMs = max(0, firstTokenAt.timeIntervalSince(metadata.startedAt)) * 1000.0
            } else {
                ttftMs = nil
            }

            let tokensPerSecond: Double?
            let tokensPerSecondBasis: TokensPerSecondBasis?
            if let outputTokens = state.usage.outputTokens, outputTokens > 0 {
                if isStreaming {
                    if let firstTokenAt = state.firstTokenAt {
                        let generationSeconds = completedAt.timeIntervalSince(firstTokenAt)
                        if generationSeconds > 0.000_001 {
                            tokensPerSecond = Double(outputTokens) / generationSeconds
                            tokensPerSecondBasis = .generationWindow
                        } else if totalSeconds > 0.000_001 {
                            tokensPerSecond = Double(outputTokens) / totalSeconds
                            tokensPerSecondBasis = .totalDurationFallback
                        } else {
                            tokensPerSecond = nil
                            tokensPerSecondBasis = nil
                        }
                    } else if totalSeconds > 0.000_001 {
                        tokensPerSecond = Double(outputTokens) / totalSeconds
                        tokensPerSecondBasis = .totalDurationFallback
                    } else {
                        tokensPerSecond = nil
                        tokensPerSecondBasis = nil
                    }
                } else if totalSeconds > 0.000_001 {
                    tokensPerSecond = Double(outputTokens) / totalSeconds
                    tokensPerSecondBasis = .nonStreamingTotalDuration
                } else {
                    tokensPerSecond = nil
                    tokensPerSecondBasis = nil
                }
            } else {
                tokensPerSecond = nil
                tokensPerSecondBasis = nil
            }

            return RequestMetricRecord(
                id: metadata.id,
                createdAt: metadata.startedAt,
                protocolKind: metadata.protocolKind,
                transport: metadata.transport,
                isStreaming: isStreaming,
                route: metadata.route,
                upstreamType: metadata.upstreamType,
                accountID: state.accountID,
                requestedModel: metadata.requestedModel,
                mappedModel: state.mappedModel ?? initialMappedModel ?? metadata.requestedModel,
                statusCode: finalStatusCode,
                inputTokens: state.usage.inputTokens,
                outputTokens: state.usage.outputTokens,
                cachedTokens: state.usage.cachedTokens,
                cacheCreationTokens: state.usage.cacheCreationTokens,
                cacheReadTokens: state.usage.cacheReadTokens,
                reasoningTokens: state.usage.reasoningTokens,
                ttftMs: ttftMs,
                durationMs: durationMs,
                tokensPerSecond: tokensPerSecond,
                tokensPerSecondBasis: tokensPerSecondBasis,
                errorSummary: errorSummary,
                parameterOverrideSummary: metadata.parameterOverrideSummary
            )
        }
    }

    private static func drainSSELines(from state: inout State, protocolKind: RelayProtocol, at now: Date) {
        while let newlineIndex = state.sseLineBuffer.firstIndex(of: 0x0A) {
            let lineData = Data(state.sseLineBuffer[..<newlineIndex])
            state.sseLineBuffer.removeSubrange(...newlineIndex)
            processSSELine(lineData, protocolKind: protocolKind, state: &state, at: now)
        }
    }

    private static func processSSELine(_ lineData: Data, protocolKind: RelayProtocol, state: inout State, at now: Date) {
        guard var line = String(data: lineData, encoding: .utf8) else { return }
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return }
        guard let jsonData = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        else {
            return
        }

        if let streamErr = extractMidStreamErrorMessage(from: json) {
            state.streamErrorMessage = streamErr
        }

        switch protocolKind {
        case .openAIChatCompletions:
            if let model = json["model"] as? String, !model.isEmpty {
                state.mappedModel = model
            }
            if state.firstTokenAt == nil, hasEffectiveChatCompletionsTextDelta(in: json) {
                state.firstTokenAt = now
            }
            extractChatCompletionsUsage(from: json, into: &state.usage)

        case .openAIResponses:
            if let responseDict = json["response"] as? [String: Any] {
                if let model = responseDict["model"] as? String, !model.isEmpty {
                    state.mappedModel = model
                }
                extractResponsesUsage(from: responseDict, into: &state.usage)
            } else if let model = json["model"] as? String, !model.isEmpty {
                state.mappedModel = model
            }
            extractResponsesUsage(from: json, into: &state.usage)

            if state.firstTokenAt == nil, hasEffectiveResponsesTextDelta(in: json) {
                state.firstTokenAt = now
            }

        case .anthropicMessages:
            let eventType = json["type"] as? String
            if eventType == "message_start", let messageDict = json["message"] as? [String: Any] {
                if let model = messageDict["model"] as? String, !model.isEmpty {
                    state.mappedModel = model
                }
                extractAnthropicUsage(from: messageDict, into: &state.usage)
            } else if eventType == "content_block_delta" {
                if state.firstTokenAt == nil, hasEffectiveAnthropicTextDelta(in: json) {
                    state.firstTokenAt = now
                }
            } else {
                extractAnthropicUsage(from: json, into: &state.usage)
            }
        }
    }

    private static func parseNonStreamingResponseBody(_ body: Data, protocolKind: RelayProtocol, state: inout State) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return
        }
        if let model = json["model"] as? String, !model.isEmpty {
            state.mappedModel = model
        }
        if let streamErr = extractMidStreamErrorMessage(from: json) {
            state.streamErrorMessage = streamErr
        }

        switch protocolKind {
        case .openAIChatCompletions:
            extractChatCompletionsUsage(from: json, into: &state.usage)
        case .openAIResponses:
            extractResponsesUsage(from: json, into: &state.usage)
        case .anthropicMessages:
            extractAnthropicUsage(from: json, into: &state.usage)
        }
    }

    private static let responsesTextDeltaTypes: Set<String> = [
        "response.output_text.delta",
        "response.reasoning_summary_text.delta",
        "response.reasoning_text.delta",
        "response.reasoning.delta",
        "response.refusal.delta",
    ]

    private static func hasEffectiveResponsesTextDelta(in json: [String: Any]) -> Bool {
        guard let eventType = json["type"] as? String,
              responsesTextDeltaTypes.contains(eventType),
              let delta = json["delta"] as? String,
              !delta.isEmpty
        else {
            return false
        }
        return true
    }

    private static func hasEffectiveAnthropicTextDelta(in json: [String: Any]) -> Bool {
        guard let delta = json["delta"] as? [String: Any],
              let deltaType = delta["type"] as? String
        else {
            return false
        }
        if deltaType == "text_delta", let text = delta["text"] as? String, !text.isEmpty {
            return true
        }
        if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
            return true
        }
        return false
    }

    private static func hasEffectiveChatCompletionsTextDelta(in json: [String: Any]) -> Bool {
        guard let choices = json["choices"] as? [[String: Any]] else { return false }
        for choice in choices {
            guard let delta = choice["delta"] as? [String: Any] else { continue }
            if let content = delta["content"] as? String, !content.isEmpty {
                return true
            }
            if let reasoningContent = delta["reasoning_content"] as? String, !reasoningContent.isEmpty {
                return true
            }
            if let reasoning = delta["reasoning"] as? String, !reasoning.isEmpty {
                return true
            }
        }
        return false
    }

    private static func extractChatCompletionsUsage(from json: [String: Any], into usage: inout ExtractedTokenUsage) {
        guard let usageDict = json["usage"] as? [String: Any] else { return }

        if let promptTokens = intValue(usageDict["prompt_tokens"]) {
            usage.inputTokens = promptTokens
        }
        if let completionTokens = intValue(usageDict["completion_tokens"]) {
            usage.outputTokens = completionTokens
        }
        extractOpenAICachedTokens(from: usageDict, detailsKey: "prompt_tokens_details", into: &usage)
        extractOpenAIReasoningTokens(from: usageDict, detailsKey: "completion_tokens_details", into: &usage)
    }

    private static func extractResponsesUsage(from json: [String: Any], into usage: inout ExtractedTokenUsage) {
        guard let usageDict = json["usage"] as? [String: Any] else { return }

        if let inputTokens = intValue(usageDict["input_tokens"]) {
            usage.inputTokens = inputTokens
        }
        if let outputTokens = intValue(usageDict["output_tokens"]) {
            usage.outputTokens = outputTokens
        }
        extractOpenAICachedTokens(from: usageDict, detailsKey: "input_tokens_details", into: &usage)
        extractOpenAIReasoningTokens(from: usageDict, detailsKey: "output_tokens_details", into: &usage)
    }

    private static func extractOpenAICachedTokens(
        from usageDict: [String: Any],
        detailsKey: String,
        into usage: inout ExtractedTokenUsage
    ) {
        if let details = usageDict[detailsKey] as? [String: Any],
           let cached = intValue(details["cached_tokens"])
        {
            usage.cachedTokens = cached
            usage.cacheReadTokens = cached
        } else if let cached = intValue(usageDict["cached_tokens"]) {
            usage.cachedTokens = cached
            usage.cacheReadTokens = cached
        }
    }

    private static func extractOpenAIReasoningTokens(
        from usageDict: [String: Any],
        detailsKey: String,
        into usage: inout ExtractedTokenUsage
    ) {
        if let details = usageDict[detailsKey] as? [String: Any],
           let reasoning = intValue(details["reasoning_tokens"])
        {
            usage.reasoningTokens = reasoning
        } else if let reasoning = intValue(usageDict["reasoning_tokens"]) {
            usage.reasoningTokens = reasoning
        }
    }

    private static func extractAnthropicUsage(from json: [String: Any], into usage: inout ExtractedTokenUsage) {
        guard let usageDict = json["usage"] as? [String: Any] else { return }

        if let inputTokens = intValue(usageDict["input_tokens"]) {
            usage.inputTokens = inputTokens
        }
        if let outputTokens = intValue(usageDict["output_tokens"]) {
            usage.outputTokens = outputTokens
        }
        if let cacheCreation = intValue(usageDict["cache_creation_input_tokens"]) {
            usage.cacheCreationTokens = cacheCreation
        }
        if let cacheRead = intValue(usageDict["cache_read_input_tokens"]) {
            usage.cacheReadTokens = cacheRead
        }
        if usage.cacheCreationTokens != nil || usage.cacheReadTokens != nil {
            usage.cachedTokens = (usage.cacheCreationTokens ?? 0) + (usage.cacheReadTokens ?? 0)
        }
    }

    private static func extractMidStreamErrorMessage(from json: [String: Any]) -> String? {
        let eventType = (json["type"] as? String)?.lowercased()
        if eventType == "error" {
            if let errDict = json["error"] as? [String: Any],
               let msg = errDict["message"] as? String, !msg.isEmpty
            {
                return msg
            }
            if let msg = json["message"] as? String, !msg.isEmpty {
                return msg
            }
            return "Upstream stream error"
        }
        if eventType == "response.failed" {
            if let respDict = json["response"] as? [String: Any],
               let errDict = respDict["error"] as? [String: Any],
               let msg = errDict["message"] as? String, !msg.isEmpty
            {
                return msg
            }
            if let errDict = json["error"] as? [String: Any],
               let msg = errDict["message"] as? String, !msg.isEmpty
            {
                return msg
            }
            return "Upstream response failed"
        }
        if let errDict = json["error"] as? [String: Any] {
            if let msg = errDict["message"] as? String, !msg.isEmpty {
                return msg
            }
            if let type = errDict["type"] as? String, !type.isEmpty {
                return type
            }
            return "Upstream stream error"
        }
        return nil
    }

    private static func extractEventErrorStatusCode(from json: [String: Any]) -> Int? {
        if let status = intValue(json["status"]), (400..<600).contains(status) {
            return status
        }
        if let errDict = json["error"] as? [String: Any],
           let status = intValue(errDict["status"]),
           (400..<600).contains(status)
        {
            return status
        }
        if let responseDict = json["response"] as? [String: Any],
           let errDict = responseDict["error"] as? [String: Any],
           let status = intValue(errDict["status"]),
           (400..<600).contains(status)
        {
            return status
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }
}
