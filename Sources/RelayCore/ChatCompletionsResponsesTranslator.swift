import CoreFoundation
import Foundation
import os

public enum ChatToResponsesTranslationError: Error, Sendable, Equatable, LocalizedError {
    case invalidJSONBody
    case missingMessages
    case unsupportedChoiceCount(Int)
    case invalidMessage(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSONBody:
            return "Request body must be a valid JSON object"
        case .missingMessages:
            return "Missing required 'messages' array"
        case .unsupportedChoiceCount(let count):
            return "Parameter 'n' (\(count)) is not supported when translating to ChatGPT Responses; only n = 1 is supported"
        case .invalidMessage(let detail):
            return detail
        }
    }
}

struct TranslatedChatRequest: Sendable {
    let responsesBody: Data
    let clientRequestedStreaming: Bool
    let includeUsageInStream: Bool
    let effectiveModel: String
    let parameterOverrideSummary: String?
}

struct TranslatedStreamMetricsUpdate: Sendable {
    var mappedModel: String?
    var usage: ExtractedTokenUsage?
    var hasEffectiveTokenDelta: Bool = false
    var streamErrorMessage: String?
}

struct TranslatedStreamChunkOutput: Sendable {
    let emittedBytes: Data
    let metricsUpdate: TranslatedStreamMetricsUpdate
}

enum TranslatedNonStreamingOutcome: Sendable {
    case jsonBody(Data)
    case failure(statusCode: Int, errorType: String, message: String)
}

struct TranslatedStreamFinishOutput: Sendable {
    let trailingBytes: Data
    let nonStreamingOutcome: TranslatedNonStreamingOutcome?
    let metricsUpdate: TranslatedStreamMetricsUpdate
    let errorMessage: String?
}

/// Translates OpenAI Chat Completions JSON request payloads into ChatGPT Codex Responses API payloads.
enum ChatCompletionsToResponsesRequestTranslator {
    static let defaultInstructions = "You are a helpful assistant."

    static func translate(
        body: Data,
        requestedModel: String?,
        rewrittenModel: String?,
        parameterOverrideRules: [ParameterOverrideRule] = []
    ) throws -> TranslatedChatRequest {
        guard !body.isEmpty,
              let rawObject = try? JSONSerialization.jsonObject(with: body),
              let json = rawObject as? [String: Any]
        else {
            throw ChatToResponsesTranslationError.invalidJSONBody
        }

        if let rawN = json["n"], !(rawN is NSNull) {
            if let n = intValue(rawN) {
                if n != 1 {
                    throw ChatToResponsesTranslationError.unsupportedChoiceCount(n)
                }
            } else {
                throw ChatToResponsesTranslationError.invalidMessage("Parameter 'n' must be an integer")
            }
        }

        guard let messages = json["messages"] as? [[String: Any]] else {
            throw ChatToResponsesTranslationError.missingMessages
        }

        let bodyModel = (json["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedRequestedModel = requestedModel ?? bodyModel
        let effectiveModel: String = {
            if let rewrittenModel, !rewrittenModel.isEmpty {
                return rewrittenModel
            }
            return resolvedRequestedModel ?? ""
        }()

        let clientRequestedStreaming = isJSONBooleanTrue(json["stream"])
        let includeUsageInStream: Bool = {
            guard clientRequestedStreaming,
                  let streamOptions = json["stream_options"] as? [String: Any]
            else {
                return false
            }
            return isJSONBooleanTrue(streamOptions["include_usage"])
        }()

        var instructionParts: [String] = []
        var inputItems: [[String: Any]] = []

        for message in messages {
            guard let rawRole = message["role"] as? String else {
                throw ChatToResponsesTranslationError.invalidMessage("Each message must include a string 'role'")
            }
            let role = rawRole.lowercased()

            switch role {
            case "system", "developer":
                let text = extractPlainText(from: message["content"])
                if !text.isEmpty {
                    instructionParts.append(text)
                }

            case "user":
                let contentParts = convertUserContent(message["content"])
                inputItems.append([
                    "type": "message",
                    "role": "user",
                    "content": contentParts,
                ])

            case "assistant":
                let outputParts = convertAssistantContent(message["content"], refusal: message["refusal"] as? String)
                if !outputParts.isEmpty {
                    inputItems.append([
                        "type": "message",
                        "role": "assistant",
                        "content": outputParts,
                    ])
                }

                if let toolCalls = message["tool_calls"] as? [[String: Any]] {
                    for (idx, toolCall) in toolCalls.enumerated() {
                        let fn = toolCall["function"] as? [String: Any]
                        let name = (fn?["name"] as? String) ?? (toolCall["name"] as? String) ?? ""
                        let callID = (toolCall["id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                            ?? "call_\(idx)_\(name)"
                        let arguments = stringifyArguments(fn?["arguments"] ?? toolCall["arguments"])
                        inputItems.append([
                            "type": "function_call",
                            "call_id": callID,
                            "name": name,
                            "arguments": arguments,
                        ])
                    }
                } else if let legacyFunctionCall = message["function_call"] as? [String: Any] {
                    let name = (legacyFunctionCall["name"] as? String) ?? ""
                    let arguments = stringifyArguments(legacyFunctionCall["arguments"])
                    inputItems.append([
                        "type": "function_call",
                        "call_id": "call_\(name)",
                        "name": name,
                        "arguments": arguments,
                    ])
                }

            case "tool":
                let callID = (message["tool_call_id"] as? String) ?? ""
                let output = stringifyToolOutput(message["content"])
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": callID,
                    "output": output,
                ])

            case "function":
                let name = (message["name"] as? String) ?? ""
                let output = stringifyToolOutput(message["content"])
                inputItems.append([
                    "type": "function_call_output",
                    "call_id": "call_\(name)",
                    "output": output,
                ])

            default:
                let contentParts = convertUserContent(message["content"])
                inputItems.append([
                    "type": "message",
                    "role": role,
                    "content": contentParts,
                ])
            }
        }

        let joinedInstructions = instructionParts.joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedInstructions = joinedInstructions.isEmpty ? defaultInstructions : joinedInstructions

        // Build strictly whitelisted Codex Responses payload.
        var responsesJSON: [String: Any] = [
            "instructions": resolvedInstructions,
            "input": inputItems,
            "stream": true,
            "store": false,
        ]
        if !effectiveModel.isEmpty {
            responsesJSON["model"] = effectiveModel
        }

        if let tools = convertTools(from: json), !tools.isEmpty {
            responsesJSON["tools"] = tools
        }

        if let toolChoice = convertToolChoice(from: json) {
            responsesJSON["tool_choice"] = toolChoice
        }

        if let parallelToolCalls = json["parallel_tool_calls"], isJSONBoolean(parallelToolCalls) {
            responsesJSON["parallel_tool_calls"] = parallelToolCalls
        }

        if let reasoning = convertReasoning(from: json), !reasoning.isEmpty {
            responsesJSON["reasoning"] = reasoning
        }

        if let textConfig = convertTextConfig(from: json), !textConfig.isEmpty {
            responsesJSON["text"] = textConfig
        }

        if let include = json["include"] as? [String], !include.isEmpty {
            responsesJSON["include"] = include
        }

        var overrideSummary: String?
        if !parameterOverrideRules.isEmpty {
            let result = ParameterOverrideEngine.apply(
                rules: parameterOverrideRules,
                to: &responsesJSON,
                requestedModel: resolvedRequestedModel,
                effectiveModel: effectiveModel.isEmpty ? resolvedRequestedModel : effectiveModel,
                upstreamType: .chatGPT,
                protocolKind: .openAIResponses
            )
            if result.modified {
                overrideSummary = result.summary
            }
        }

        let encoded = try JSONSerialization.data(withJSONObject: responsesJSON)
        return TranslatedChatRequest(
            responsesBody: encoded,
            clientRequestedStreaming: clientRequestedStreaming,
            includeUsageInStream: includeUsageInStream,
            effectiveModel: effectiveModel,
            parameterOverrideSummary: overrideSummary
        )
    }

    private static func convertUserContent(_ content: Any?) -> [[String: Any]] {
        if let text = content as? String {
            return [["type": "input_text", "text": text]]
        }
        guard let parts = content as? [[String: Any]] else {
            return [["type": "input_text", "text": ""]]
        }

        var output: [[String: Any]] = []
        for part in parts {
            let type = (part["type"] as? String)?.lowercased() ?? ""
            switch type {
            case "text", "input_text":
                let text = (part["text"] as? String) ?? ""
                output.append(["type": "input_text", "text": text])

            case "image_url":
                if let urlString = part["image_url"] as? String, !urlString.isEmpty {
                    output.append([
                        "type": "input_image",
                        "image_url": urlString,
                    ])
                } else if let imageDict = part["image_url"] as? [String: Any],
                          let urlString = imageDict["url"] as? String,
                          !urlString.isEmpty
                {
                    var item: [String: Any] = [
                        "type": "input_image",
                        "image_url": urlString,
                    ]
                    if let detail = imageDict["detail"] as? String, !detail.isEmpty {
                        item["detail"] = detail
                    }
                    output.append(item)
                }

            case "input_image":
                if let urlString = part["image_url"] as? String, !urlString.isEmpty {
                    var item: [String: Any] = [
                        "type": "input_image",
                        "image_url": urlString,
                    ]
                    if let detail = part["detail"] as? String, !detail.isEmpty {
                        item["detail"] = detail
                    }
                    output.append(item)
                }

            default:
                if let text = part["text"] as? String {
                    output.append(["type": "input_text", "text": text])
                }
            }
        }

        if output.isEmpty {
            return [["type": "input_text", "text": ""]]
        }
        return output
    }

    private static func convertAssistantContent(_ content: Any?, refusal: String?) -> [[String: Any]] {
        var output: [[String: Any]] = []
        if let text = content as? String, !text.isEmpty {
            output.append(["type": "output_text", "text": text])
        } else if let parts = content as? [[String: Any]] {
            for part in parts {
                let type = (part["type"] as? String)?.lowercased() ?? ""
                if type == "refusal", let refusalText = part["refusal"] as? String, !refusalText.isEmpty {
                    output.append(["type": "refusal", "refusal": refusalText])
                } else if let text = part["text"] as? String, !text.isEmpty {
                    output.append(["type": "output_text", "text": text])
                }
            }
        }
        if let refusal, !refusal.isEmpty {
            output.append(["type": "refusal", "refusal": refusal])
        }
        return output
    }

    private static func extractPlainText(from content: Any?) -> String {
        if let text = content as? String {
            return text
        }
        if let parts = content as? [[String: Any]] {
            let texts = parts.compactMap { part -> String? in
                if let text = part["text"] as? String, !text.isEmpty {
                    return text
                }
                return nil
            }
            return texts.joined(separator: "\n")
        }
        return ""
    }

    private static func stringifyToolOutput(_ content: Any?) -> String {
        if let text = content as? String {
            return text
        }
        if let parts = content as? [[String: Any]] {
            let texts = parts.compactMap { $0["text"] as? String }
            if !texts.isEmpty && texts.count == parts.count {
                return texts.joined(separator: "\n")
            }
            if let data = try? JSONSerialization.data(withJSONObject: parts),
               let encoded = String(data: data, encoding: .utf8)
            {
                return encoded
            }
        }
        if let content, !(content is NSNull), JSONSerialization.isValidJSONObject(content),
           let data = try? JSONSerialization.data(withJSONObject: content),
           let encoded = String(data: data, encoding: .utf8)
        {
            return encoded
        }
        return ""
    }

    private static func stringifyArguments(_ value: Any?) -> String {
        if let str = value as? String {
            return str
        }
        if let value, !(value is NSNull), JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value),
           let encoded = String(data: data, encoding: .utf8)
        {
            return encoded
        }
        return "{}"
    }

    private static func convertTools(from json: [String: Any]) -> [[String: Any]]? {
        if let rawTools = json["tools"] as? [[String: Any]] {
            var converted: [[String: Any]] = []
            for tool in rawTools {
                guard (tool["type"] as? String)?.lowercased() == "function" else {
                    continue
                }
                if let fn = tool["function"] as? [String: Any],
                   let name = fn["name"] as? String,
                   !name.isEmpty
                {
                    var item: [String: Any] = [
                        "type": "function",
                        "name": name,
                    ]
                    if let description = fn["description"] as? String {
                        item["description"] = description
                    }
                    if let parameters = fn["parameters"], !(parameters is NSNull) {
                        item["parameters"] = parameters
                    }
                    if let strict = fn["strict"], isJSONBoolean(strict) {
                        item["strict"] = strict
                    }
                    converted.append(item)
                } else if let name = tool["name"] as? String, !name.isEmpty {
                    var item: [String: Any] = [
                        "type": "function",
                        "name": name,
                    ]
                    if let description = tool["description"] as? String {
                        item["description"] = description
                    }
                    if let parameters = tool["parameters"], !(parameters is NSNull) {
                        item["parameters"] = parameters
                    }
                    if let strict = tool["strict"], isJSONBoolean(strict) {
                        item["strict"] = strict
                    }
                    converted.append(item)
                }
            }
            return converted
        }

        if let legacyFunctions = json["functions"] as? [[String: Any]] {
            var converted: [[String: Any]] = []
            for fn in legacyFunctions {
                guard let name = fn["name"] as? String, !name.isEmpty else { continue }
                var item: [String: Any] = [
                    "type": "function",
                    "name": name,
                ]
                if let description = fn["description"] as? String {
                    item["description"] = description
                }
                if let parameters = fn["parameters"], !(parameters is NSNull) {
                    item["parameters"] = parameters
                }
                converted.append(item)
            }
            return converted
        }

        return nil
    }

    private static func convertToolChoice(from json: [String: Any]) -> Any? {
        if let toolChoice = json["tool_choice"], !(toolChoice is NSNull) {
            if let str = toolChoice as? String {
                let lower = str.lowercased()
                if lower == "auto" || lower == "none" || lower == "required" {
                    return lower
                }
                return nil
            }
            if let dict = toolChoice as? [String: Any] {
                let type = (dict["type"] as? String)?.lowercased()
                if type == "function" {
                    if let fn = dict["function"] as? [String: Any],
                       let name = fn["name"] as? String,
                       !name.isEmpty
                    {
                        return ["type": "function", "name": name]
                    }
                    if let name = dict["name"] as? String, !name.isEmpty {
                        return ["type": "function", "name": name]
                    }
                }
            }
            return nil
        }

        if let legacyChoice = json["function_call"], !(legacyChoice is NSNull) {
            if let str = legacyChoice as? String {
                let lower = str.lowercased()
                if lower == "auto" || lower == "none" {
                    return lower
                }
            } else if let dict = legacyChoice as? [String: Any],
                      let name = dict["name"] as? String,
                      !name.isEmpty
            {
                return ["type": "function", "name": name]
            }
        }

        return nil
    }

    private static func convertReasoning(from json: [String: Any]) -> [String: Any]? {
        var reasoning: [String: Any] = [:]
        if let existing = json["reasoning"] as? [String: Any] {
            if let effort = existing["effort"] as? String, !effort.isEmpty {
                reasoning["effort"] = effort
            }
            if let summary = existing["summary"] as? String, !summary.isEmpty {
                reasoning["summary"] = summary
            }
        }
        if reasoning["effort"] == nil,
           let effort = json["reasoning_effort"] as? String,
           !effort.isEmpty
        {
            reasoning["effort"] = effort
        }
        return reasoning.isEmpty ? nil : reasoning
    }

    private static func convertTextConfig(from json: [String: Any]) -> [String: Any]? {
        var textConfig: [String: Any] = [:]
        if let existingText = json["text"] as? [String: Any] {
            if let verbosity = existingText["verbosity"] as? String, !verbosity.isEmpty {
                textConfig["verbosity"] = verbosity
            }
            if let format = existingText["format"] as? [String: Any] {
                textConfig["format"] = format
            }
        }

        if let rf = json["response_format"] as? [String: Any],
           let rfType = (rf["type"] as? String)?.lowercased()
        {
            switch rfType {
            case "text":
                textConfig["format"] = ["type": "text"]

            case "json_object":
                textConfig["format"] = ["type": "json_object"]

            case "json_schema":
                if let schemaSpec = rf["json_schema"] as? [String: Any] {
                    var format: [String: Any] = ["type": "json_schema"]
                    if let name = schemaSpec["name"] as? String, !name.isEmpty {
                        format["name"] = name
                    }
                    if let schema = schemaSpec["schema"], !(schema is NSNull) {
                        format["schema"] = schema
                    }
                    if let description = schemaSpec["description"] as? String, !description.isEmpty {
                        format["description"] = description
                    }
                    if let strict = schemaSpec["strict"], isJSONBoolean(strict) {
                        format["strict"] = strict
                    }
                    textConfig["format"] = format
                }

            default:
                break
            }
        }

        return textConfig.isEmpty ? nil : textConfig
    }

    private static func isJSONBoolean(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func isJSONBooleanTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID() && number.boolValue
    }

    private static func intValue(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.rounded() == doubleValue else { return nil }
        return number.intValue
    }
}

/// Stateful per-attempt translator that converts upstream OpenAI Responses SSE events (or JSON)
/// into OpenAI Chat Completions SSE chunks or a single non-streaming `chat.completion` JSON body.
final class ResponsesToChatCompletionsTranslator: @unchecked Sendable {
    private struct ToolCallAccumulator {
        let index: Int
        var callID: String
        var itemID: String?
        var name: String
        var arguments: String
        var emittedHeader: Bool
    }

    private struct UsageSnapshot {
        var promptTokens: Int
        var completionTokens: Int
        var totalTokens: Int
        var cachedTokens: Int?
        var reasoningTokens: Int?

        func toChatCompletionsDict() -> [String: Any] {
            var dict: [String: Any] = [
                "prompt_tokens": promptTokens,
                "completion_tokens": completionTokens,
                "total_tokens": totalTokens,
            ]
            if let cachedTokens {
                dict["prompt_tokens_details"] = ["cached_tokens": cachedTokens]
            }
            if let reasoningTokens {
                dict["completion_tokens_details"] = ["reasoning_tokens": reasoningTokens]
            }
            return dict
        }

        func toExtractedUsage() -> ExtractedTokenUsage {
            ExtractedTokenUsage(
                inputTokens: promptTokens,
                outputTokens: completionTokens,
                cachedTokens: cachedTokens,
                cacheCreationTokens: nil,
                cacheReadTokens: cachedTokens,
                reasoningTokens: reasoningTokens
            )
        }
    }

    private struct StreamFailure {
        let statusCode: Int
        let errorType: String
        let message: String
    }

    private struct State {
        var upstreamIsJSON = false
        var rawJSONBuffer = Data()
        var sseLineBuffer = Data()

        var chatCompletionID: String
        var createdTimestamp: Int
        var model: String

        var didEmitRole = false
        var didEmitFinish = false
        var didEmitDone = false
        var didComplete = false

        var didStreamTextDelta = false
        var didStreamReasoningDelta = false
        var didStreamRefusalDelta = false

        var textContent = ""
        var reasoningContent = ""
        var refusalContent = ""

        var toolCalls: [ToolCallAccumulator] = []
        var toolCallIndexByItemID: [String: Int] = [:]
        var toolCallIndexByOutputIndex: [Int: Int] = [:]
        var seenCallIDs: Set<String> = []

        var finishReason: String = "stop"
        var usage: UsageSnapshot?
        var failure: StreamFailure?
    }

    private let clientRequestedStreaming: Bool
    private let includeUsageInStream: Bool
    private let state: OSAllocatedUnfairLock<State>

    init(
        clientRequestedStreaming: Bool,
        includeUsageInStream: Bool,
        fallbackModel: String,
        now: Date
    ) {
        self.clientRequestedStreaming = clientRequestedStreaming
        self.includeUsageInStream = includeUsageInStream
        let defaultID = "chatcmpl-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(24)
        self.state = OSAllocatedUnfairLock(
            initialState: State(
                chatCompletionID: defaultID,
                createdTimestamp: Int(now.timeIntervalSince1970),
                model: fallbackModel
            )
        )
    }

    func configureUpstreamContentType(_ contentType: String?) {
        guard let lower = contentType?.lowercased() else { return }
        if lower.contains("application/json") && !lower.contains("text/event-stream") {
            state.withLock { $0.upstreamIsJSON = true }
        }
    }

    func consumeChunk(_ chunk: Data, at now: Date) -> TranslatedStreamChunkOutput {
        guard !chunk.isEmpty else {
            return TranslatedStreamChunkOutput(emittedBytes: Data(), metricsUpdate: TranslatedStreamMetricsUpdate())
        }

        return state.withLock { state in
            if state.upstreamIsJSON {
                state.rawJSONBuffer.append(chunk)
                return TranslatedStreamChunkOutput(emittedBytes: Data(), metricsUpdate: TranslatedStreamMetricsUpdate())
            }

            state.sseLineBuffer.append(chunk)
            var emitted = Data()
            var metrics = TranslatedStreamMetricsUpdate()

            while let newlineIndex = state.sseLineBuffer.firstIndex(of: 0x0A) {
                let lineData = Data(state.sseLineBuffer[..<newlineIndex])
                state.sseLineBuffer.removeSubrange(...newlineIndex)
                processSSELine(lineData, state: &state, emitted: &emitted, metrics: &metrics, at: now)
            }

            return TranslatedStreamChunkOutput(emittedBytes: emitted, metricsUpdate: metrics)
        }
    }

    func finish(transportError: Error?, at now: Date) -> TranslatedStreamFinishOutput {
        state.withLock { state in
            var trailing = Data()
            var metrics = TranslatedStreamMetricsUpdate()

            if state.upstreamIsJSON {
                if !state.rawJSONBuffer.isEmpty,
                   let json = try? JSONSerialization.jsonObject(with: state.rawJSONBuffer) as? [String: Any]
                {
                    processCompletedResponseObject(
                        json,
                        eventType: (json["status"] as? String)?.lowercased() == "incomplete" ? "response.incomplete" : "response.completed",
                        state: &state,
                        emitted: &trailing,
                        metrics: &metrics,
                        at: now
                    )
                } else if transportError == nil {
                    state.failure = StreamFailure(
                        statusCode: 502,
                        errorType: "upstream_error",
                        message: "Upstream returned an invalid JSON response"
                    )
                }
            } else if !state.sseLineBuffer.isEmpty {
                let remaining = state.sseLineBuffer
                state.sseLineBuffer.removeAll(keepingCapacity: false)
                processSSELine(remaining, state: &state, emitted: &trailing, metrics: &metrics, at: now)
            }

            if clientRequestedStreaming {
                if transportError == nil && !state.didEmitDone {
                    if let failure = state.failure {
                        metrics.streamErrorMessage = failure.message
                    } else if state.didEmitRole || !state.textContent.isEmpty || !state.toolCalls.isEmpty || !state.reasoningContent.isEmpty {
                        let reason = !state.toolCalls.isEmpty ? "tool_calls" : state.finishReason
                        appendSSEChunk(
                            buildStreamChunk(
                                state: state,
                                delta: [:],
                                finishReason: reason
                            ),
                            to: &trailing
                        )
                        if includeUsageInStream, let usage = state.usage {
                            appendSSEChunk(
                                buildUsageOnlyChunk(state: state, usage: usage),
                                to: &trailing
                            )
                        }
                        trailing.append(Data("data: [DONE]\n\n".utf8))
                        state.didEmitDone = true
                    } else {
                        trailing.append(Data("data: [DONE]\n\n".utf8))
                        state.didEmitDone = true
                    }
                }
                return TranslatedStreamFinishOutput(
                    trailingBytes: trailing,
                    nonStreamingOutcome: nil,
                    metricsUpdate: metrics,
                    errorMessage: state.failure?.message
                )
            }

            // Non-streaming client response assembly.
            if let transportError {
                let statusCode: Int
                if let urlError = transportError as? URLError, urlError.code == .timedOut {
                    statusCode = 504
                } else {
                    statusCode = 502
                }
                let message = "Upstream request failed: \(transportError.localizedDescription)"
                return TranslatedStreamFinishOutput(
                    trailingBytes: Data(),
                    nonStreamingOutcome: .failure(statusCode: statusCode, errorType: "upstream_error", message: message),
                    metricsUpdate: metrics,
                    errorMessage: message
                )
            }

            if let failure = state.failure {
                metrics.streamErrorMessage = failure.message
                return TranslatedStreamFinishOutput(
                    trailingBytes: Data(),
                    nonStreamingOutcome: .failure(
                        statusCode: failure.statusCode,
                        errorType: failure.errorType,
                        message: failure.message
                    ),
                    metricsUpdate: metrics,
                    errorMessage: failure.message
                )
            }

            if !state.didComplete
                && state.textContent.isEmpty
                && state.reasoningContent.isEmpty
                && state.refusalContent.isEmpty
                && state.toolCalls.isEmpty
            {
                let message = "Upstream response stream ended before completion"
                return TranslatedStreamFinishOutput(
                    trailingBytes: Data(),
                    nonStreamingOutcome: .failure(statusCode: 502, errorType: "upstream_error", message: message),
                    metricsUpdate: metrics,
                    errorMessage: message
                )
            }

            let completionJSON = buildNonStreamingCompletionJSON(state: state)
            guard let bodyData = try? JSONSerialization.data(withJSONObject: completionJSON) else {
                let message = "Failed to encode translated Chat Completions response"
                return TranslatedStreamFinishOutput(
                    trailingBytes: Data(),
                    nonStreamingOutcome: .failure(statusCode: 502, errorType: "translation_error", message: message),
                    metricsUpdate: metrics,
                    errorMessage: message
                )
            }

            return TranslatedStreamFinishOutput(
                trailingBytes: Data(),
                nonStreamingOutcome: .jsonBody(bodyData),
                metricsUpdate: metrics,
                errorMessage: nil
            )
        }
    }

    private func processSSELine(
        _ lineData: Data,
        state: inout State,
        emitted: inout Data,
        metrics: inout TranslatedStreamMetricsUpdate,
        at now: Date
    ) {
        guard var line = String(data: lineData, encoding: .utf8) else { return }
        if line.hasSuffix("\r") {
            line.removeLast()
        }
        guard line.hasPrefix("data:") else { return }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard !payload.isEmpty, payload != "[DONE]" else { return }
        guard let jsonData = payload.data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any]
        else {
            return
        }

        let eventType = (event["type"] as? String)?.lowercased() ?? ""

        if let responseObj = event["response"] as? [String: Any] {
            updateResponseMetadata(from: responseObj, state: &state, metrics: &metrics)
        }

        switch eventType {
        case "response.created", "response.in_progress":
            break

        case "response.output_text.delta":
            if let delta = event["delta"] as? String, !delta.isEmpty {
                state.didStreamTextDelta = true
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    var deltaObj: [String: Any] = ["content": delta]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.textContent += delta
                }
            }

        case "response.refusal.delta":
            if let delta = event["delta"] as? String, !delta.isEmpty {
                state.didStreamRefusalDelta = true
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    var deltaObj: [String: Any] = ["refusal": delta]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.refusalContent += delta
                }
            }

        case "response.reasoning_summary_text.delta",
             "response.reasoning_text.delta",
             "response.reasoning.delta":
            if let delta = event["delta"] as? String, !delta.isEmpty {
                state.didStreamReasoningDelta = true
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    var deltaObj: [String: Any] = ["reasoning_content": delta]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.reasoningContent += delta
                }
            }

        case "response.output_item.added":
            guard let item = event["item"] as? [String: Any],
                  (item["type"] as? String)?.lowercased() == "function_call"
            else {
                break
            }
            let outputIndex = Self.intValue(event["output_index"])
            let itemID = item["id"] as? String
            let name = (item["name"] as? String) ?? ""
            let callID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? itemID
                ?? "call_\(state.toolCalls.count)"
            let initialArgs = (item["arguments"] as? String) ?? ""

            let tcIndex = registerOrFindToolCall(
                callID: callID,
                itemID: itemID,
                outputIndex: outputIndex,
                name: name,
                initialArguments: initialArgs,
                state: &state
            )

            if clientRequestedStreaming && !state.toolCalls[tcIndex].emittedHeader {
                state.toolCalls[tcIndex].emittedHeader = true
                let tc = state.toolCalls[tcIndex]
                var deltaObj: [String: Any] = [
                    "tool_calls": [
                        [
                            "index": tc.index,
                            "id": tc.callID,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.arguments,
                            ],
                        ] as [String: Any]
                    ]
                ]
                if !state.didEmitRole {
                    deltaObj["role"] = "assistant"
                    state.didEmitRole = true
                }
                appendSSEChunk(
                    buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                    to: &emitted
                )
            }

        case "response.function_call_arguments.delta":
            guard let delta = event["delta"] as? String, !delta.isEmpty else { break }
            let itemID = event["item_id"] as? String
            let outputIndex = Self.intValue(event["output_index"])
            let tcIndex: Int
            if let existing = findToolCallIndex(itemID: itemID, outputIndex: outputIndex, state: state) {
                tcIndex = existing
            } else {
                let fallbackCallID = itemID ?? "call_\(state.toolCalls.count)"
                tcIndex = registerOrFindToolCall(
                    callID: fallbackCallID,
                    itemID: itemID,
                    outputIndex: outputIndex,
                    name: "",
                    initialArguments: "",
                    state: &state
                )
            }

            state.toolCalls[tcIndex].arguments += delta
            if clientRequestedStreaming {
                var tcDelta: [String: Any] = [
                    "index": state.toolCalls[tcIndex].index,
                    "function": ["arguments": delta],
                ]
                if !state.toolCalls[tcIndex].emittedHeader {
                    state.toolCalls[tcIndex].emittedHeader = true
                    tcDelta["id"] = state.toolCalls[tcIndex].callID
                    tcDelta["type"] = "function"
                    tcDelta["function"] = [
                        "name": state.toolCalls[tcIndex].name,
                        "arguments": delta,
                    ]
                }
                var deltaObj: [String: Any] = ["tool_calls": [tcDelta]]
                if !state.didEmitRole {
                    deltaObj["role"] = "assistant"
                    state.didEmitRole = true
                }
                appendSSEChunk(
                    buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                    to: &emitted
                )
            }

        case "response.function_call_arguments.done":
            guard let fullArgs = event["arguments"] as? String else { break }
            let itemID = event["item_id"] as? String
            let outputIndex = Self.intValue(event["output_index"])
            guard let tcIndex = findToolCallIndex(itemID: itemID, outputIndex: outputIndex, state: state) else {
                break
            }
            let currentArgs = state.toolCalls[tcIndex].arguments
            if currentArgs.isEmpty && !fullArgs.isEmpty {
                state.toolCalls[tcIndex].arguments = fullArgs
                if clientRequestedStreaming {
                    let deltaObj: [String: Any] = [
                        "tool_calls": [
                            [
                                "index": state.toolCalls[tcIndex].index,
                                "function": ["arguments": fullArgs],
                            ] as [String: Any]
                        ]
                    ]
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                }
            } else if fullArgs.count > currentArgs.count && fullArgs.hasPrefix(currentArgs) {
                let suffix = String(fullArgs.dropFirst(currentArgs.count))
                state.toolCalls[tcIndex].arguments = fullArgs
                if clientRequestedStreaming && !suffix.isEmpty {
                    let deltaObj: [String: Any] = [
                        "tool_calls": [
                            [
                                "index": state.toolCalls[tcIndex].index,
                                "function": ["arguments": suffix],
                            ] as [String: Any]
                        ]
                    ]
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                }
            }

        case "response.output_item.done":
            if let item = event["item"] as? [String: Any] {
                backfillOutputItemIfNeeded(
                    item,
                    outputIndex: Self.intValue(event["output_index"]),
                    state: &state,
                    emitted: &emitted,
                    metrics: &metrics
                )
            }

        case "response.completed", "response.incomplete":
            let responseObj = (event["response"] as? [String: Any]) ?? event
            processCompletedResponseObject(
                responseObj,
                eventType: eventType,
                state: &state,
                emitted: &emitted,
                metrics: &metrics,
                at: now
            )

        case "response.failed", "error":
            let failure = extractFailure(from: event)
            state.failure = failure
            metrics.streamErrorMessage = failure.message
            if clientRequestedStreaming && !state.didEmitDone {
                let errEnvelope: [String: Any] = [
                    "error": [
                        "message": failure.message,
                        "type": failure.errorType,
                    ]
                ]
                appendSSEChunk(errEnvelope, to: &emitted)
                emitted.append(Data("data: [DONE]\n\n".utf8))
                state.didEmitDone = true
            }

        default:
            break
        }
    }

    private func processCompletedResponseObject(
        _ responseObj: [String: Any],
        eventType: String,
        state: inout State,
        emitted: inout Data,
        metrics: inout TranslatedStreamMetricsUpdate,
        at now: Date
    ) {
        updateResponseMetadata(from: responseObj, state: &state, metrics: &metrics)

        let status = (responseObj["status"] as? String)?.lowercased()
        if status == "failed" || (responseObj["error"] != nil && !(responseObj["error"] is NSNull)) {
            let failure = extractFailure(from: ["response": responseObj])
            state.failure = failure
            metrics.streamErrorMessage = failure.message
            if clientRequestedStreaming && !state.didEmitDone {
                let errEnvelope: [String: Any] = [
                    "error": [
                        "message": failure.message,
                        "type": failure.errorType,
                    ]
                ]
                appendSSEChunk(errEnvelope, to: &emitted)
                emitted.append(Data("data: [DONE]\n\n".utf8))
                state.didEmitDone = true
            }
            return
        }

        if let outputItems = responseObj["output"] as? [[String: Any]] {
            for (idx, item) in outputItems.enumerated() {
                backfillOutputItemIfNeeded(
                    item,
                    outputIndex: idx,
                    state: &state,
                    emitted: &emitted,
                    metrics: &metrics
                )
            }
        }

        if let usageDict = responseObj["usage"] as? [String: Any],
           let parsedUsage = Self.parseResponsesUsage(usageDict)
        {
            state.usage = parsedUsage
            metrics.usage = parsedUsage.toExtractedUsage()
        }

        if !state.toolCalls.isEmpty {
            state.finishReason = "tool_calls"
        } else if eventType == "response.incomplete" || status == "incomplete" {
            let reason = ((responseObj["incomplete_details"] as? [String: Any])?["reason"] as? String)?.lowercased()
            if reason == "content_filter" {
                state.finishReason = "content_filter"
            } else {
                state.finishReason = "length"
            }
        } else {
            state.finishReason = "stop"
        }

        state.didComplete = true

        if clientRequestedStreaming && !state.didEmitDone {
            if !state.didEmitFinish {
                state.didEmitFinish = true
                appendSSEChunk(
                    buildStreamChunk(state: state, delta: [:], finishReason: state.finishReason),
                    to: &emitted
                )
            }
            if includeUsageInStream, let usage = state.usage {
                appendSSEChunk(
                    buildUsageOnlyChunk(state: state, usage: usage),
                    to: &emitted
                )
            }
            emitted.append(Data("data: [DONE]\n\n".utf8))
            state.didEmitDone = true
        }
    }

    private func backfillOutputItemIfNeeded(
        _ item: [String: Any],
        outputIndex: Int?,
        state: inout State,
        emitted: inout Data,
        metrics: inout TranslatedStreamMetricsUpdate
    ) {
        let itemType = (item["type"] as? String)?.lowercased() ?? ""
        switch itemType {
        case "message":
            guard let contentParts = item["content"] as? [[String: Any]] else { return }
            let textParts = contentParts.compactMap { part -> String? in
                let partType = (part["type"] as? String)?.lowercased() ?? ""
                guard partType == "output_text" || partType == "text" else { return nil }
                guard let text = part["text"] as? String, !text.isEmpty else { return nil }
                return text
            }
            if !textParts.isEmpty, !state.didStreamTextDelta, state.textContent.isEmpty {
                let joinedText = textParts.joined()
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    state.didStreamTextDelta = true
                    var deltaObj: [String: Any] = ["content": joinedText]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.textContent = joinedText
                }
            }

            let refusalParts = contentParts.compactMap { part -> String? in
                let partType = (part["type"] as? String)?.lowercased() ?? ""
                guard partType == "refusal" else { return nil }
                guard let refusal = part["refusal"] as? String, !refusal.isEmpty else { return nil }
                return refusal
            }
            if !refusalParts.isEmpty, !state.didStreamRefusalDelta, state.refusalContent.isEmpty {
                let joinedRefusal = refusalParts.joined()
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    state.didStreamRefusalDelta = true
                    var deltaObj: [String: Any] = ["refusal": joinedRefusal]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.refusalContent = joinedRefusal
                }
            }

        case "reasoning":
            guard !state.didStreamReasoningDelta, state.reasoningContent.isEmpty else { return }
            var extracted = ""
            if let summaryParts = item["summary"] as? [[String: Any]] {
                let texts = summaryParts.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
                if !texts.isEmpty {
                    extracted = texts.joined(separator: "\n")
                }
            }
            if extracted.isEmpty, let contentParts = item["content"] as? [[String: Any]] {
                let texts = contentParts.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }
                if !texts.isEmpty {
                    extracted = texts.joined(separator: "\n")
                }
            }
            if !extracted.isEmpty {
                metrics.hasEffectiveTokenDelta = true
                if clientRequestedStreaming {
                    state.didStreamReasoningDelta = true
                    var deltaObj: [String: Any] = ["reasoning_content": extracted]
                    if !state.didEmitRole {
                        deltaObj["role"] = "assistant"
                        state.didEmitRole = true
                    }
                    appendSSEChunk(
                        buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                        to: &emitted
                    )
                } else {
                    state.reasoningContent = extracted
                }
            }

        case "function_call":
            let itemID = item["id"] as? String
            let name = (item["name"] as? String) ?? ""
            let callID = (item["call_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? itemID
                ?? "call_\(state.toolCalls.count)"
            let arguments = (item["arguments"] as? String) ?? ""

            if let existingIdx = findToolCallIndex(itemID: itemID, outputIndex: outputIndex, state: state)
                ?? state.toolCalls.firstIndex(where: { $0.callID == callID })
            {
                if state.toolCalls[existingIdx].name.isEmpty && !name.isEmpty {
                    state.toolCalls[existingIdx].name = name
                }
                if state.toolCalls[existingIdx].arguments.isEmpty && !arguments.isEmpty {
                    state.toolCalls[existingIdx].arguments = arguments
                    if clientRequestedStreaming {
                        let deltaObj: [String: Any] = [
                            "tool_calls": [
                                [
                                    "index": state.toolCalls[existingIdx].index,
                                    "function": ["arguments": arguments],
                                ] as [String: Any]
                            ]
                        ]
                        appendSSEChunk(
                            buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                            to: &emitted
                        )
                    }
                }
                return
            }

            let tcIndex = registerOrFindToolCall(
                callID: callID,
                itemID: itemID,
                outputIndex: outputIndex,
                name: name,
                initialArguments: arguments,
                state: &state
            )
            if clientRequestedStreaming && !state.toolCalls[tcIndex].emittedHeader {
                state.toolCalls[tcIndex].emittedHeader = true
                let tc = state.toolCalls[tcIndex]
                var deltaObj: [String: Any] = [
                    "tool_calls": [
                        [
                            "index": tc.index,
                            "id": tc.callID,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.arguments,
                            ],
                        ] as [String: Any]
                    ]
                ]
                if !state.didEmitRole {
                    deltaObj["role"] = "assistant"
                    state.didEmitRole = true
                }
                appendSSEChunk(
                    buildStreamChunk(state: state, delta: deltaObj, finishReason: nil),
                    to: &emitted
                )
            }

        default:
            break
        }
    }

    private func registerOrFindToolCall(
        callID: String,
        itemID: String?,
        outputIndex: Int?,
        name: String,
        initialArguments: String,
        state: inout State
    ) -> Int {
        if let existing = findToolCallIndex(itemID: itemID, outputIndex: outputIndex, state: state) {
            return existing
        }
        if let existing = state.toolCalls.firstIndex(where: { $0.callID == callID }) {
            if let itemID, !itemID.isEmpty {
                state.toolCallIndexByItemID[itemID] = existing
            }
            if let outputIndex {
                state.toolCallIndexByOutputIndex[outputIndex] = existing
            }
            return existing
        }

        let newIndex = state.toolCalls.count
        let entry = ToolCallAccumulator(
            index: newIndex,
            callID: callID,
            itemID: itemID,
            name: name,
            arguments: initialArguments,
            emittedHeader: false
        )
        state.toolCalls.append(entry)
        state.seenCallIDs.insert(callID)
        if let itemID, !itemID.isEmpty {
            state.toolCallIndexByItemID[itemID] = newIndex
        }
        if let outputIndex {
            state.toolCallIndexByOutputIndex[outputIndex] = newIndex
        }
        return newIndex
    }

    private func findToolCallIndex(
        itemID: String?,
        outputIndex: Int?,
        state: State
    ) -> Int? {
        if let itemID, let idx = state.toolCallIndexByItemID[itemID] {
            return idx
        }
        if let outputIndex, let idx = state.toolCallIndexByOutputIndex[outputIndex] {
            return idx
        }
        return nil
    }

    private func updateResponseMetadata(
        from responseObj: [String: Any],
        state: inout State,
        metrics: inout TranslatedStreamMetricsUpdate
    ) {
        if let rawID = responseObj["id"] as? String, !rawID.isEmpty {
            if rawID.hasPrefix("chatcmpl-") {
                state.chatCompletionID = rawID
            } else {
                state.chatCompletionID = "chatcmpl-\(rawID)"
            }
        }
        if let model = responseObj["model"] as? String, !model.isEmpty {
            state.model = model
            metrics.mappedModel = model
        }
        if let createdAt = Self.intValue(responseObj["created_at"]), createdAt > 0 {
            state.createdTimestamp = createdAt
        }
    }

    private func buildStreamChunk(
        state: State,
        delta: [String: Any],
        finishReason: String?
    ) -> [String: Any] {
        var choice: [String: Any] = [
            "index": 0,
            "delta": delta,
        ]
        if let finishReason {
            choice["finish_reason"] = finishReason
        } else {
            choice["finish_reason"] = NSNull()
        }

        return [
            "id": state.chatCompletionID,
            "object": "chat.completion.chunk",
            "created": state.createdTimestamp,
            "model": state.model,
            "choices": [choice],
        ]
    }

    private func buildUsageOnlyChunk(state: State, usage: UsageSnapshot) -> [String: Any] {
        [
            "id": state.chatCompletionID,
            "object": "chat.completion.chunk",
            "created": state.createdTimestamp,
            "model": state.model,
            "choices": [] as [[String: Any]],
            "usage": usage.toChatCompletionsDict(),
        ]
    }

    private func buildNonStreamingCompletionJSON(state: State) -> [String: Any] {
        var message: [String: Any] = [
            "role": "assistant",
        ]

        if !state.textContent.isEmpty {
            message["content"] = state.textContent
        } else if !state.toolCalls.isEmpty {
            message["content"] = NSNull()
        } else {
            message["content"] = ""
        }

        if !state.reasoningContent.isEmpty {
            message["reasoning_content"] = state.reasoningContent
        }

        if !state.refusalContent.isEmpty {
            message["refusal"] = state.refusalContent
        }

        if !state.toolCalls.isEmpty {
            message["tool_calls"] = state.toolCalls.map { tc -> [String: Any] in
                [
                    "id": tc.callID,
                    "type": "function",
                    "function": [
                        "name": tc.name,
                        "arguments": tc.arguments,
                    ],
                ]
            }
        }

        let finishReason = !state.toolCalls.isEmpty ? "tool_calls" : state.finishReason

        var completion: [String: Any] = [
            "id": state.chatCompletionID,
            "object": "chat.completion",
            "created": state.createdTimestamp,
            "model": state.model,
            "choices": [
                [
                    "index": 0,
                    "message": message,
                    "finish_reason": finishReason,
                ] as [String: Any]
            ],
        ]

        if let usage = state.usage {
            completion["usage"] = usage.toChatCompletionsDict()
        }

        return completion
    }

    private func appendSSEChunk(_ object: [String: Any], to buffer: inout Data) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        buffer.append(Data("data: ".utf8))
        buffer.append(data)
        buffer.append(Data("\n\n".utf8))
    }

    private func extractFailure(from event: [String: Any]) -> StreamFailure {
        let responseObj = event["response"] as? [String: Any]
        let errorObj = (responseObj?["error"] as? [String: Any]) ?? (event["error"] as? [String: Any])

        let statusCode: Int = {
            if let s = Self.intValue(errorObj?["status"]), (400..<600).contains(s) {
                return s
            }
            if let s = Self.intValue(event["status"]), (400..<600).contains(s) {
                return s
            }
            return 502
        }()

        let errorType = (errorObj?["type"] as? String)
            ?? (errorObj?["code"] as? String)
            ?? "upstream_error"

        let message = (errorObj?["message"] as? String)
            ?? (event["message"] as? String)
            ?? "Upstream response failed"

        return StreamFailure(
            statusCode: statusCode,
            errorType: errorType,
            message: message
        )
    }

    private static func parseResponsesUsage(_ usageDict: [String: Any]) -> UsageSnapshot? {
        let input = intValue(usageDict["input_tokens"])
        let output = intValue(usageDict["output_tokens"])
        guard input != nil || output != nil else { return nil }
        let promptTokens = input ?? 0
        let completionTokens = output ?? 0
        let totalTokens = intValue(usageDict["total_tokens"]) ?? (promptTokens + completionTokens)

        let cachedTokens: Int? = {
            if let details = usageDict["input_tokens_details"] as? [String: Any],
               let cached = intValue(details["cached_tokens"])
            {
                return cached
            }
            return intValue(usageDict["cached_tokens"])
        }()

        let reasoningTokens: Int? = {
            if let details = usageDict["output_tokens_details"] as? [String: Any],
               let reasoning = intValue(details["reasoning_tokens"])
            {
                return reasoning
            }
            return nil
        }()

        return UsageSnapshot(
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: totalTokens,
            cachedTokens: cachedTokens,
            reasoningTokens: reasoningTokens
        )
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.intValue
        }
        return nil
    }
}
