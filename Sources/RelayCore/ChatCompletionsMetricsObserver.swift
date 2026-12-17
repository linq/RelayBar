import Foundation
import os

struct ExtractedTokenUsage: Sendable {
    var inputTokens: Int?
    var outputTokens: Int?
    var cachedTokens: Int?
}

final class ChatCompletionsMetricsObserver: @unchecked Sendable {
    private static let maxNonStreamBodyBytes = 4 * 1024 * 1024
    private static let maxErrorBodyBytes = 4 * 1024

    private struct State {
        var statusCode: Int?
        var isEventStreamResponse: Bool = false
        var firstTokenAt: Date?
        var usage = ExtractedTokenUsage()
        var mappedModel: String?
        var sseLineBuffer = Data()
        var nonStreamBodyBuffer = Data()
        var errorBodyBuffer = Data()
        var finalized = false
    }

    private let metadata: InFlightRequestSnapshot
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(metadata: InFlightRequestSnapshot) {
        self.metadata = metadata
    }

    func recordHead(statusCode: Int, contentType: String?) {
        state.withLock { state in
            state.statusCode = statusCode
            if let contentType, contentType.lowercased().contains("text/event-stream") {
                state.isEventStreamResponse = true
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

            if metadata.isStreaming || state.isEventStreamResponse {
                state.sseLineBuffer.append(chunk)
                Self.drainSSELines(from: &state, at: now)
            } else {
                let remaining = Self.maxNonStreamBodyBytes - state.nonStreamBodyBuffer.count
                if remaining > 0 {
                    state.nonStreamBodyBuffer.append(chunk.prefix(remaining))
                }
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

            if metadata.isStreaming || state.isEventStreamResponse {
                if !state.sseLineBuffer.isEmpty {
                    Self.processSSELine(state.sseLineBuffer, state: &state, at: completedAt)
                    state.sseLineBuffer.removeAll(keepingCapacity: false)
                }
            } else if !state.nonStreamBodyBuffer.isEmpty {
                Self.parseNonStreamingResponseBody(state.nonStreamBodyBuffer, state: &state)
                state.nonStreamBodyBuffer.removeAll(keepingCapacity: false)
            }

            let errorBodySnapshot = state.errorBodyBuffer
            state.errorBodyBuffer.removeAll(keepingCapacity: false)

            let finalStatusCode = state.statusCode ?? fallbackStatusCode
            let errorSummary = ErrorSummarySanitizer.buildSummary(
                statusCode: finalStatusCode,
                errorBody: errorBodySnapshot,
                transportError: transportError,
                explicitMessage: explicitErrorMessage,
                knownSecrets: knownSecrets
            )
            let totalSeconds = max(0, completedAt.timeIntervalSince(metadata.startedAt))
            let durationMs = totalSeconds * 1000.0

            let ttftMs: Double?
            if metadata.isStreaming, let firstTokenAt = state.firstTokenAt {
                ttftMs = max(0, firstTokenAt.timeIntervalSince(metadata.startedAt)) * 1000.0
            } else {
                ttftMs = nil
            }

            let tokensPerSecond: Double?
            let tokensPerSecondBasis: TokensPerSecondBasis?
            if let outputTokens = state.usage.outputTokens, outputTokens > 0 {
                if metadata.isStreaming {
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
                isStreaming: metadata.isStreaming,
                route: metadata.route,
                upstreamType: metadata.upstreamType,
                accountID: metadata.accountID,
                requestedModel: metadata.requestedModel,
                mappedModel: state.mappedModel ?? metadata.requestedModel,
                statusCode: finalStatusCode,
                inputTokens: state.usage.inputTokens,
                outputTokens: state.usage.outputTokens,
                cachedTokens: state.usage.cachedTokens,
                ttftMs: ttftMs,
                durationMs: durationMs,
                tokensPerSecond: tokensPerSecond,
                tokensPerSecondBasis: tokensPerSecondBasis,
                errorSummary: errorSummary
            )
        }
    }

    private static func drainSSELines(from state: inout State, at now: Date) {
        while let newlineIndex = state.sseLineBuffer.firstIndex(of: 0x0A) {
            let lineData = Data(state.sseLineBuffer[..<newlineIndex])
            state.sseLineBuffer.removeSubrange(...newlineIndex)
            processSSELine(lineData, state: &state, at: now)
        }
    }

    private static func processSSELine(_ lineData: Data, state: inout State, at now: Date) {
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

        if let model = json["model"] as? String, !model.isEmpty {
            state.mappedModel = model
        }

        if state.firstTokenAt == nil, hasEffectiveTextDelta(in: json) {
            state.firstTokenAt = now
        }

        extractUsage(from: json, into: &state.usage)
    }

    private static func parseNonStreamingResponseBody(_ body: Data, state: inout State) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return
        }
        if let model = json["model"] as? String, !model.isEmpty {
            state.mappedModel = model
        }
        extractUsage(from: json, into: &state.usage)
    }

    private static func hasEffectiveTextDelta(in json: [String: Any]) -> Bool {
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

    private static func extractUsage(from json: [String: Any], into usage: inout ExtractedTokenUsage) {
        guard let usageDict = json["usage"] as? [String: Any] else { return }

        if let promptTokens = intValue(usageDict["prompt_tokens"]) {
            usage.inputTokens = promptTokens
        }
        if let completionTokens = intValue(usageDict["completion_tokens"]) {
            usage.outputTokens = completionTokens
        }
        if let details = usageDict["prompt_tokens_details"] as? [String: Any],
           let cached = intValue(details["cached_tokens"])
        {
            usage.cachedTokens = cached
        } else if let cached = intValue(usageDict["cached_tokens"]) {
            usage.cachedTokens = cached
        }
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
