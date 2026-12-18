import Foundation
import Testing
@testable import RelayCore

@Suite("Chat Completions <-> Responses Translation")
struct RelayChatToResponsesTranslationTests {
    // MARK: - Unit tests for request translation

    @Test("Request translator maps messages, multimodal images, tool calls, tools, response_format, reasoning_effort, drops unsupported params, and applies post-translation overrides")
    func requestTranslationFullSurfaceAndPostOverrides() throws {
        let chatBody = Data("""
        {
          "model": "codex-alias",
          "stream": false,
          "temperature": 0.7,
          "top_p": 0.9,
          "max_tokens": 2048,
          "max_completion_tokens": 1024,
          "presence_penalty": 0.2,
          "frequency_penalty": 0.1,
          "stop": ["END"],
          "seed": 42,
          "logprobs": true,
          "user": "user-123",
          "reasoning_effort": "medium",
          "parallel_tool_calls": true,
          "response_format": {
            "type": "json_schema",
            "json_schema": {
              "name": "weather_report",
              "description": "Structured weather response",
              "strict": true,
              "schema": {
                "type": "object",
                "properties": { "city": { "type": "string" } },
                "required": ["city"]
              }
            }
          },
          "tools": [
            {
              "type": "function",
              "function": {
                "name": "get_weather",
                "description": "Fetch weather",
                "parameters": {
                  "type": "object",
                  "properties": { "city": { "type": "string" } },
                  "required": ["city"]
                },
                "strict": true
              }
            }
          ],
          "tool_choice": {
            "type": "function",
            "function": { "name": "get_weather" }
          },
          "messages": [
            { "role": "system", "content": "You are precise." },
            { "role": "developer", "content": [{ "type": "text", "text": "Always cite units." }] },
            {
              "role": "user",
              "content": [
                { "type": "text", "text": "What is in this photo?" },
                { "type": "image_url", "image_url": { "url": "data:image/png;base64,iVBORw0KGgo=", "detail": "high" } }
              ]
            },
            {
              "role": "assistant",
              "content": "Let me check.",
              "tool_calls": [
                {
                  "id": "call_weather_1",
                  "type": "function",
                  "function": { "name": "get_weather", "arguments": "{\\"city\\":\\"Tokyo\\"}" }
                }
              ]
            },
            {
              "role": "tool",
              "tool_call_id": "call_weather_1",
              "content": "{\\"temp_c\\":22}"
            }
          ]
        }
        """.utf8)

        let overrideRules: [ParameterOverrideRule] = [
            ParameterOverrideRule(
                name: "ChatGPT Responses summary + effort",
                pattern: "gpt-5.3*",
                matchTarget: .effectiveModel,
                upstreamType: .chatGPT,
                protocolKind: .openAIResponses,
                bodyOperations: [
                    ParameterOverrideOperation(path: "reasoning.effort", kind: .set, value: .string("high")),
                    ParameterOverrideOperation(path: "reasoning.summary", kind: .set, value: .string("auto")),
                ]
            ),
            ParameterOverrideRule(
                name: "Chat-only rule must NOT run post-translation",
                pattern: "*",
                matchTarget: .effectiveModel,
                upstreamType: .chatGPT,
                protocolKind: .openAIChatCompletions,
                bodyOperations: [
                    ParameterOverrideOperation(path: "should_not_exist", kind: .set, value: .bool(true)),
                ]
            ),
        ]

        let translated = try ChatCompletionsToResponsesRequestTranslator.translate(
            body: chatBody,
            requestedModel: "codex-alias",
            rewrittenModel: "gpt-5.3-codex",
            parameterOverrideRules: overrideRules
        )

        #expect(translated.clientRequestedStreaming == false)
        #expect(translated.includeUsageInStream == false)
        #expect(translated.effectiveModel == "gpt-5.3-codex")
        #expect(translated.parameterOverrideSummary?.contains("reasoning.effort=\"high\"") == true)
        #expect(translated.parameterOverrideSummary?.contains("reasoning.summary=\"auto\"") == true)

        let json = try #require(JSONSerialization.jsonObject(with: translated.responsesBody) as? [String: Any])
        #expect(json["model"] as? String == "gpt-5.3-codex")
        #expect(json["stream"] as? Bool == true)
        #expect(json["store"] as? Bool == false)
        #expect(json["instructions"] as? String == "You are precise.\n\nAlways cite units.")
        #expect(json["parallel_tool_calls"] as? Bool == true)

        // Unsupported sampling / penalty / limit fields must be dropped
        for dropped in ["temperature", "top_p", "max_tokens", "max_completion_tokens", "max_output_tokens", "presence_penalty", "frequency_penalty", "stop", "seed", "logprobs", "user", "should_not_exist"] {
            #expect(json[dropped] == nil)
        }

        // Reasoning overridden by post-translation Responses rule
        let reasoning = try #require(json["reasoning"] as? [String: Any])
        #expect(reasoning["effort"] as? String == "high")
        #expect(reasoning["summary"] as? String == "auto")

        // Tools flattened to Responses schema
        let tools = try #require(json["tools"] as? [[String: Any]])
        #expect(tools.count == 1)
        #expect(tools[0]["type"] as? String == "function")
        #expect(tools[0]["name"] as? String == "get_weather")
        #expect(tools[0]["description"] as? String == "Fetch weather")
        #expect(tools[0]["strict"] as? Bool == true)

        let toolChoice = try #require(json["tool_choice"] as? [String: Any])
        #expect(toolChoice["type"] as? String == "function")
        #expect(toolChoice["name"] as? String == "get_weather")

        // response_format -> text.format
        let textConfig = try #require(json["text"] as? [String: Any])
        let format = try #require(textConfig["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect(format["name"] as? String == "weather_report")
        #expect(format["strict"] as? Bool == true)

        // Input items: user (text+image), assistant (output_text), function_call, function_call_output
        let input = try #require(json["input"] as? [[String: Any]])
        #expect(input.count == 4)

        #expect(input[0]["type"] as? String == "message")
        #expect(input[0]["role"] as? String == "user")
        let userContent = try #require(input[0]["content"] as? [[String: Any]])
        #expect(userContent.count == 2)
        #expect(userContent[0]["type"] as? String == "input_text")
        #expect(userContent[0]["text"] as? String == "What is in this photo?")
        #expect(userContent[1]["type"] as? String == "input_image")
        #expect(userContent[1]["image_url"] as? String == "data:image/png;base64,iVBORw0KGgo=")
        #expect(userContent[1]["detail"] as? String == "high")

        #expect(input[1]["type"] as? String == "message")
        #expect(input[1]["role"] as? String == "assistant")
        let assistantContent = try #require(input[1]["content"] as? [[String: Any]])
        #expect(assistantContent[0]["type"] as? String == "output_text")
        #expect(assistantContent[0]["text"] as? String == "Let me check.")

        #expect(input[2]["type"] as? String == "function_call")
        #expect(input[2]["call_id"] as? String == "call_weather_1")
        #expect(input[2]["name"] as? String == "get_weather")
        #expect(input[2]["arguments"] as? String == "{\"city\":\"Tokyo\"}")

        #expect(input[3]["type"] as? String == "function_call_output")
        #expect(input[3]["call_id"] as? String == "call_weather_1")
        #expect(input[3]["output"] as? String == "{\"temp_c\":22}")
    }

    @Test("Request translator injects fallback instructions when system/developer messages are absent and validates n > 1 and missing messages")
    func requestTranslationFallbackInstructionsAndValidation() throws {
        let minimalBody = Data("""
        {"model":"gpt-5.3-codex","reasoning_effort":"low","messages":[{"role":"user","content":"hi"}]}
        """.utf8)
        let translated = try ChatCompletionsToResponsesRequestTranslator.translate(
            body: minimalBody,
            requestedModel: "gpt-5.3-codex",
            rewrittenModel: nil
        )
        let json = try #require(JSONSerialization.jsonObject(with: translated.responsesBody) as? [String: Any])
        #expect(json["instructions"] as? String == ChatCompletionsToResponsesRequestTranslator.defaultInstructions)
        let reasoning = try #require(json["reasoning"] as? [String: Any])
        #expect(reasoning["effort"] as? String == "low")
        // Must NOT force reasoning.summary when client did not pass it
        #expect(reasoning["summary"] == nil)

        // n > 1 must throw unsupportedChoiceCount
        let multiNBody = Data("""
        {"model":"gpt-5.3-codex","n":2,"messages":[{"role":"user","content":"hi"}]}
        """.utf8)
        #expect(throws: ChatToResponsesTranslationError.unsupportedChoiceCount(2)) {
            _ = try ChatCompletionsToResponsesRequestTranslator.translate(
                body: multiNBody,
                requestedModel: "gpt-5.3-codex",
                rewrittenModel: nil
            )
        }

        // Missing messages must throw missingMessages
        let missingMessagesBody = Data("""
        {"model":"gpt-5.3-codex"}
        """.utf8)
        #expect(throws: ChatToResponsesTranslationError.missingMessages) {
            _ = try ChatCompletionsToResponsesRequestTranslator.translate(
                body: missingMessagesBody,
                requestedModel: "gpt-5.3-codex",
                rewrittenModel: nil
            )
        }
    }

    // MARK: - Gateway End-to-End Integration Tests

    @Test("Streaming /v1/chat/completions to ChatGPT translates text, reasoning_content, tool_calls, respects stream_options.include_usage, and records metrics")
    func streamingTranslationTextReasoningToolCallsAndUsage() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_500_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chat-translate-stream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let callCounter = LockedCounter()
        let codexStub = StubHTTPServer { recorded, writer in
            let index = callCounter.increment()
            if index == 1 {
                // Streaming text + reasoning response
                try await writer.writeHead(status: .ok, headers: [("Content-Type", "text/event-stream")])
                try await writer.writeChunk(Data("""
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_stream_1","model":"gpt-5.3-codex-2026","created_at":1760500001}}

                event: response.reasoning_summary_text.delta
                data: {"type":"response.reasoning_summary_text.delta","delta":"Thinking... "}

                """.utf8))
                clock.advance(by: 0.25)
                try await writer.writeChunk(Data("""
                event: response.output_text.delta
                data: {"type":"response.output_text.delta","delta":"Hello "}

                event: response.output_text.delta
                data: {"type":"response.output_text.delta","delta":"world!"}

                """.utf8))
                clock.advance(by: 0.75)
                try await writer.writeChunk(Data("""
                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_stream_1","model":"gpt-5.3-codex-2026","created_at":1760500001,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello world!"}]}],"usage":{"input_tokens":120,"output_tokens":30,"total_tokens":150,"input_tokens_details":{"cached_tokens":40},"output_tokens_details":{"reasoning_tokens":12}}}}

                """.utf8))
                try await writer.finish()
            } else {
                // Streaming tool call response
                try await writer.writeHead(status: .ok, headers: [("Content-Type", "text/event-stream")])
                try await writer.writeChunk(Data("""
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_stream_2","model":"gpt-5.3-codex","created_at":1760500010}}

                event: response.output_item.added
                data: {"type":"response.output_item.added","output_index":0,"item":{"id":"fc_item_1","type":"function_call","call_id":"call_abc_123","name":"get_weather","arguments":""}}

                event: response.function_call_arguments.delta
                data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_item_1","delta":"{\\"city\\":"}

                event: response.function_call_arguments.delta
                data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_item_1","delta":"\\"Paris\\"}"}

                event: response.function_call_arguments.done
                data: {"type":"response.function_call_arguments.done","output_index":0,"item_id":"fc_item_1","arguments":"{\\"city\\":\\"Paris\\"}"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_stream_2","model":"gpt-5.3-codex","created_at":1760500010,"status":"completed","output":[{"id":"fc_item_1","type":"function_call","call_id":"call_abc_123","name":"get_weather","arguments":"{\\"city\\":\\"Paris\\"}"}],"usage":{"input_tokens":80,"output_tokens":20,"total_tokens":100}}}

                """.utf8))
                try await writer.finish()
            }
        }
        try await codexStub.start()
        defer { Task { try? await codexStub.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-main",
                    displayName: "Main",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [.chatGPT: "cg-main"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .chatGPT,
                responses: .chatGPT,
                anthropicMessages: .bailian
            )
        )
        let creds = RelayCredentials(
            chatGPTTokens: [
                "cg-main": ChatGPTOAuthCredential(
                    accessToken: "cg_valid_token",
                    accountID: "acct-codex-1",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )
        let config = RelayGatewayConfig(persisted: persisted, credentials: creds, dataDirectory: tempDir)

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            // 1. Default upstream = ChatGPT, streaming WITHOUT include_usage:
            //    client must NOT get a trailing choices:[] usage chunk, yet gateway metrics MUST capture usage!
            var req1 = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":true,"messages":[{"role":"user","content":"say hello"}]}
            """.utf8)

            let (data1, resp1) = try await client.data(for: req1)
            let http1 = try #require(resp1 as? HTTPURLResponse)
            #expect(http1.statusCode == 200)
            #expect(http1.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true)

            let events1 = parseSSEPayloads(from: data1)
            #expect(events1.last == "[DONE]")
            let jsonChunks1 = events1.dropLast().compactMap { decodeJSONDict($0) }
            #expect(!jsonChunks1.isEmpty)

            // Verify reasoning_content + content reconstructed cleanly and NO usage-only chunk was sent
            var combinedReasoning = ""
            var combinedContent = ""
            var sawRole = false
            var sawStopFinish = false
            var sawUsageChunk = false
            for chunk in jsonChunks1 {
                #expect(chunk["object"] as? String == "chat.completion.chunk")
                #expect(chunk["id"] as? String == "chatcmpl-resp_stream_1")
                if chunk["usage"] != nil {
                    sawUsageChunk = true
                }
                if let choices = chunk["choices"] as? [[String: Any]], let first = choices.first {
                    if let delta = first["delta"] as? [String: Any] {
                        if delta["role"] as? String == "assistant" { sawRole = true }
                        if let r = delta["reasoning_content"] as? String { combinedReasoning += r }
                        if let c = delta["content"] as? String { combinedContent += c }
                    }
                    if first["finish_reason"] as? String == "stop" {
                        sawStopFinish = true
                    }
                }
            }
            #expect(sawRole)
            #expect(combinedReasoning == "Thinking... ")
            #expect(combinedContent == "Hello world!")
            #expect(sawStopFinish)
            #expect(sawUsageChunk == false)

            // Upstream request hit /backend-api/codex/responses with Codex headers
            let rec1 = try #require(codexStub.recordedRequests.first)
            #expect(rec1.uri == "/backend-api/codex/responses")
            #expect(rec1.headerValue("Authorization") == "Bearer cg_valid_token")
            #expect(rec1.headerValue("chatgpt-account-id") == "acct-codex-1")
            #expect(rec1.headerValue("originator") == "codex_cli_rs")
            #expect(rec1.headerValue("Accept") == "text/event-stream")

            // 2. Explicit /chatgpt/v1/chat/completions WITH stream_options.include_usage = true + tool_calls
            var req2 = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/chat/completions"))
            req2.httpMethod = "POST"
            req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req2.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":true,"stream_options":{"include_usage":true},"messages":[{"role":"user","content":"weather in Paris?"}]}
            """.utf8)

            let (data2, resp2) = try await client.data(for: req2)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            let events2 = parseSSEPayloads(from: data2)
            #expect(events2.last == "[DONE]")
            let jsonChunks2 = events2.dropLast().compactMap { decodeJSONDict($0) }

            var callID = ""
            var fnName = ""
            var fnArgs = ""
            var sawToolCallsFinish = false
            var trailingUsage: [String: Any]?
            for chunk in jsonChunks2 {
                if let choices = chunk["choices"] as? [[String: Any]] {
                    if choices.isEmpty, let usage = chunk["usage"] as? [String: Any] {
                        trailingUsage = usage
                    } else if let first = choices.first {
                        if let delta = first["delta"] as? [String: Any],
                           let tcs = delta["tool_calls"] as? [[String: Any]],
                           let tc = tcs.first
                        {
                            #expect(tc["index"] as? Int == 0)
                            if let id = tc["id"] as? String { callID = id }
                            if let fn = tc["function"] as? [String: Any] {
                                if let n = fn["name"] as? String { fnName = n }
                                if let a = fn["arguments"] as? String { fnArgs += a }
                            }
                        }
                        if first["finish_reason"] as? String == "tool_calls" {
                            sawToolCallsFinish = true
                        }
                    }
                }
            }
            #expect(callID == "call_abc_123")
            #expect(fnName == "get_weather")
            #expect(fnArgs == "{\"city\":\"Paris\"}")
            #expect(sawToolCallsFinish)
            #expect(trailingUsage?["prompt_tokens"] as? Int == 80)
            #expect(trailingUsage?["completion_tokens"] as? Int == 20)
            #expect(trailingUsage?["total_tokens"] as? Int == 100)

            // Verify SQLite metrics recorded BOTH requests with protocol = openAIChatCompletions, upstream = chatGPT, and full tokens
            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)
            let metric1 = try #require(history.first(where: { $0.mappedModel == "gpt-5.3-codex-2026" }))
            #expect(metric1.protocolKind == .openAIChatCompletions)
            #expect(metric1.upstreamType == .chatGPT)
            #expect(metric1.isStreaming == true)
            #expect(metric1.inputTokens == 120)
            #expect(metric1.outputTokens == 30)
            #expect(metric1.cachedTokens == 40)
            #expect(metric1.ttftMs != nil)

            try await gateway.stop()
        } catch {
            try? await gateway.stop()
            throw error
        }
    }

    @Test("Non-streaming /v1/chat/completions forces upstream stream:true, aggregates SSE into chat.completion JSON, handles tool_calls and response.failed errors")
    func nonStreamingAggregationToolCallsAndFailure() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_600_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chat-translate-nonstream-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let callCounter = LockedCounter()
        let codexStub = StubHTTPServer { recorded, writer in
            let idx = callCounter.increment()
            // Every upstream request must have stream=true and store=false
            let bodyJSON = try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]
            let isStreamTrue = bodyJSON?["stream"] as? Bool == true
            let isStoreFalse = bodyJSON?["store"] as? Bool == false
            guard isStreamTrue && isStoreFalse else {
                try await writer.send(
                    status: .badRequest,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"Stream must be set to true and store must be false\"}}".utf8)
                )
                return
            }

            if idx == 1 {
                // Non-streaming tool call response (content should become null)
                let sse = """
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_ns_1","model":"gpt-5.3-codex","created_at":1760600001}}

                event: response.reasoning_summary_text.delta
                data: {"type":"response.reasoning_summary_text.delta","delta":"Need weather tool."}

                event: response.output_item.added
                data: {"type":"response.output_item.added","output_index":0,"item":{"id":"fc_1","type":"function_call","call_id":"call_tool_99","name":"lookup","arguments":""}}

                event: response.function_call_arguments.delta
                data: {"type":"response.function_call_arguments.delta","output_index":0,"item_id":"fc_1","delta":"{\\"q\\":\\"swift\\"}"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_ns_1","model":"gpt-5.3-codex","created_at":1760600001,"status":"completed","output":[{"id":"fc_1","type":"function_call","call_id":"call_tool_99","name":"lookup","arguments":"{\\"q\\":\\"swift\\"}"}],"usage":{"input_tokens":50,"output_tokens":15,"total_tokens":65,"input_tokens_details":{"cached_tokens":10}}}}

                """
                try await writer.send(status: .ok, headers: [("Content-Type", "text/event-stream")], body: Data(sse.utf8))
            } else if idx == 2 {
                // Mid-stream response.failed -> must return non-200 JSON error to non-streaming client
                let sse = """
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_ns_fail","model":"gpt-5.3-codex","created_at":1760600005}}

                event: response.failed
                data: {"type":"response.failed","response":{"id":"resp_ns_fail","status":"failed","error":{"code":"server_error","message":"Upstream Codex overloaded","status":503}}}

                """
                try await writer.send(status: .ok, headers: [("Content-Type", "text/event-stream")], body: Data(sse.utf8))
            } else {
                // Direct JSON fallback from an upstream returning application/json
                let directJSON = """
                {"id":"resp_direct_json","model":"gpt-5.3-codex","created_at":1760600010,"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"truncated reply"}]}],"usage":{"input_tokens":10,"output_tokens":5,"total_tokens":15}}
                """
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(directJSON.utf8))
            }
        }
        try await codexStub.start()
        defer { Task { try? await codexStub.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-main",
                    displayName: "Main",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [.chatGPT: "cg-main"]
        )
        let creds = RelayCredentials(
            chatGPTTokens: [
                "cg-main": ChatGPTOAuthCredential(
                    accessToken: "cg_valid_token",
                    accountID: "acct-codex-2",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )
        let config = RelayGatewayConfig(persisted: persisted, credentials: creds, dataDirectory: tempDir)

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            let chatURL = address.baseURL.appendingPathComponent("chatgpt/v1/chat/completions")

            // 1. Non-streaming tool call aggregation
            var req1 = URLRequest(url: chatURL)
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":false,"messages":[{"role":"user","content":"search swift"}]}
            """.utf8)
            let (data1, resp1) = try await client.data(for: req1)
            let http1 = try #require(resp1 as? HTTPURLResponse)
            #expect(http1.statusCode == 200)
            #expect(http1.value(forHTTPHeaderField: "Content-Type")?.contains("application/json") == true)

            let json1 = try #require(JSONSerialization.jsonObject(with: data1) as? [String: Any])
            #expect(json1["object"] as? String == "chat.completion")
            #expect(json1["id"] as? String == "chatcmpl-resp_ns_1")
            let choices1 = try #require(json1["choices"] as? [[String: Any]])
            #expect(choices1[0]["finish_reason"] as? String == "tool_calls")
            let msg1 = try #require(choices1[0]["message"] as? [String: Any])
            #expect(msg1["role"] as? String == "assistant")
            #expect(msg1["content"] is NSNull)
            #expect(msg1["reasoning_content"] as? String == "Need weather tool.")
            let tcs1 = try #require(msg1["tool_calls"] as? [[String: Any]])
            #expect(tcs1.count == 1)
            #expect(tcs1[0]["id"] as? String == "call_tool_99")
            let fn1 = try #require(tcs1[0]["function"] as? [String: Any])
            #expect(fn1["name"] as? String == "lookup")
            #expect(fn1["arguments"] as? String == "{\"q\":\"swift\"}")
            let usage1 = try #require(json1["usage"] as? [String: Any])
            #expect(usage1["prompt_tokens"] as? Int == 50)
            #expect(usage1["completion_tokens"] as? Int == 15)

            // 2. Non-streaming response.failed returns HTTP 503 JSON error (not 200)
            var req2 = URLRequest(url: chatURL)
            req2.httpMethod = "POST"
            req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req2.httpBody = Data("""
            {"model":"gpt-5.3-codex","messages":[{"role":"user","content":"trigger failure"}]}
            """.utf8)
            let (data2, resp2) = try await client.data(for: req2)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 503)
            let json2 = try #require(JSONSerialization.jsonObject(with: data2) as? [String: Any])
            let err2 = try #require(json2["error"] as? [String: Any])
            #expect(err2["message"] as? String == "Upstream Codex overloaded")

            // 3. Direct upstream JSON response with status=incomplete -> finish_reason=length
            var req3 = URLRequest(url: chatURL)
            req3.httpMethod = "POST"
            req3.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req3.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":false,"messages":[{"role":"user","content":"direct json"}]}
            """.utf8)
            let (data3, resp3) = try await client.data(for: req3)
            #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)
            let json3 = try #require(JSONSerialization.jsonObject(with: data3) as? [String: Any])
            let choices3 = try #require(json3["choices"] as? [[String: Any]])
            #expect(choices3[0]["finish_reason"] as? String == "length")
            let msg3 = try #require(choices3[0]["message"] as? [String: Any])
            #expect(msg3["content"] as? String == "truncated reply")

            // 4. Local validation error (n > 1) returns HTTP 400 without hitting upstream
            var req4 = URLRequest(url: chatURL)
            req4.httpMethod = "POST"
            req4.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req4.httpBody = Data("""
            {"model":"gpt-5.3-codex","n":2,"messages":[{"role":"user","content":"hi"}]}
            """.utf8)
            let (data4, resp4) = try await client.data(for: req4)
            #expect((resp4 as? HTTPURLResponse)?.statusCode == 400)
            let json4 = try #require(JSONSerialization.jsonObject(with: data4) as? [String: Any])
            let err4 = try #require(json4["error"] as? [String: Any])
            #expect(err4["type"] as? String == "invalid_request_error")
            #expect(codexStub.recordedRequests.count == 3)

            // Verify SQLite recorded client-perspective non-streaming metrics
            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 4)
            let successMetric = try #require(history.first(where: { $0.inputTokens == 50 }))
            #expect(successMetric.protocolKind == .openAIChatCompletions)
            #expect(successMetric.upstreamType == .chatGPT)
            #expect(successMetric.isStreaming == false)
            #expect(successMetric.ttftMs == nil)

            let failedMetric = try #require(history.first(where: { $0.statusCode == 503 }))
            #expect(failedMetric.errorSummary?.contains("Upstream Codex overloaded") == true)

            try await gateway.stop()
        } catch {
            try? await gateway.stop()
            throw error
        }
    }

    @Test("Streaming /v1/chat/completions handles mid-stream response.failed cleanly and records errorSummary")
    func streamingMidStreamResponseFailedEmitsErrorAndRecordsSummary() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_650_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chat-translate-stream-fail-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let codexStub = StubHTTPServer { _, writer in
            try await writer.writeHead(status: .ok, headers: [("Content-Type", "text/event-stream")])
            try await writer.writeChunk(Data("""
            event: response.created
            data: {"type":"response.created","response":{"id":"resp_stream_fail","model":"gpt-5.3-codex","created_at":1760650001}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"partial "}

            event: response.failed
            data: {"type":"response.failed","response":{"id":"resp_stream_fail","status":"failed","error":{"code":"server_error","message":"Stream aborted mid-generation"}}}

            """.utf8))
            try await writer.finish()
        }
        try await codexStub.start()
        defer { Task { try? await codexStub.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-main",
                    displayName: "Main",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [.chatGPT: "cg-main"]
        )
        let creds = RelayCredentials(
            chatGPTTokens: [
                "cg-main": ChatGPTOAuthCredential(
                    accessToken: "cg_valid_token",
                    accountID: "acct-codex-3",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )
        let config = RelayGatewayConfig(persisted: persisted, credentials: creds, dataDirectory: tempDir)

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            var req = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":true,"messages":[{"role":"user","content":"stream fail"}]}
            """.utf8)

            let (data, resp) = try await client.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
            let payloads = parseSSEPayloads(from: data)
            #expect(payloads.last == "[DONE]")
            let decoded = payloads.dropLast().compactMap { decodeJSONDict($0) }
            let errChunk = try #require(decoded.first(where: { $0["error"] != nil }))
            let errObj = try #require(errChunk["error"] as? [String: Any])
            #expect(errObj["message"] as? String == "Stream aborted mid-generation")

            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 1)
            #expect(history[0].errorSummary?.contains("Stream aborted mid-generation") == true)

            try await gateway.stop()
        } catch {
            try? await gateway.stop()
            throw error
        }
    }

    @Test("Translated /v1/chat/completions preserves ChatGPT 401 token refresh and multi-account failover")
    func translatedRequestSupportsTokenRefreshAndFailover() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_700_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chat-translate-failover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let oauthStub = StubHTTPServer { recorded, writer in
            guard recorded.uri == "/oauth/token" else {
                try await writer.send(status: .notFound, body: Data())
                return
            }
            let reply = """
            {"access_token":"acct1_refreshed_ok","refresh_token":"rt_acct1_rotated","token_type":"Bearer","expires_in":3600}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(reply.utf8)
            )
        }
        try await oauthStub.start()
        defer { Task { try? await oauthStub.stop() } }

        let codexStub = StubHTTPServer { recorded, writer in
            let auth = recorded.headerValue("Authorization") ?? ""
            if auth == "Bearer acct1_stale" {
                try await writer.send(
                    status: .unauthorized,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"Token expired\",\"type\":\"unauthorized\"}}".utf8)
                )
                return
            }
            if auth == "Bearer acct1_refreshed_ok" {
                let sse = """
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_refresh_ok","model":"gpt-5.3-codex","created_at":1760700000}}

                event: response.output_text.delta
                data: {"type":"response.output_text.delta","delta":"after-refresh"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_refresh_ok","model":"gpt-5.3-codex","created_at":1760700000,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"after-refresh"}]}],"usage":{"input_tokens":9,"output_tokens":2,"total_tokens":11}}}

                """
                try await writer.send(status: .ok, headers: [("Content-Type", "text/event-stream")], body: Data(sse.utf8))
                return
            }
            if auth == "Bearer acct2_rate_limited" {
                try await writer.send(
                    status: .tooManyRequests,
                    headers: [("Content-Type", "application/json"), ("Retry-After", "60")],
                    body: Data("{\"error\":{\"message\":\"Rate limit exceeded\",\"type\":\"rate_limit_error\"}}".utf8)
                )
                return
            }
            if auth == "Bearer acct3_ok" {
                let sse = """
                event: response.created
                data: {"type":"response.created","response":{"id":"resp_failover_ok","model":"gpt-5.3-codex","created_at":1760700001}}

                event: response.output_text.delta
                data: {"type":"response.output_text.delta","delta":"recovered"}

                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_failover_ok","model":"gpt-5.3-codex","created_at":1760700001,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"recovered"}]}],"usage":{"input_tokens":11,"output_tokens":3,"total_tokens":14}}}

                """
                try await writer.send(status: .ok, headers: [("Content-Type", "text/event-stream")], body: Data(sse.utf8))
                return
            }
            try await writer.send(status: .unauthorized, body: Data("{\"error\":{\"message\":\"bad token\"}}".utf8))
        }
        try await codexStub.start()
        defer { Task { try? await codexStub.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-2",
                    displayName: "RateLimited",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
                ChatGPTAccountConfig(
                    id: "cg-3",
                    displayName: "Backup",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
                ChatGPTAccountConfig(
                    id: "cg-1",
                    displayName: "Refreshable",
                    baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [.chatGPT: "cg-1"]
        )
        let creds = RelayCredentials(
            chatGPTTokens: [
                "cg-1": ChatGPTOAuthCredential(
                    accessToken: "acct1_stale",
                    refreshToken: "rt_acct1_initial",
                    accountID: "acct-1",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
                "cg-2": ChatGPTOAuthCredential(
                    accessToken: "acct2_rate_limited",
                    accountID: "acct-2",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
                "cg-3": ChatGPTOAuthCredential(
                    accessToken: "acct3_ok",
                    accountID: "acct-3",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )
        let oauthConfig = ChatGPTOAuthConfiguration(
            authorizeURLOverride: oauthStub.baseURL.appendingPathComponent("oauth/authorize"),
            tokenURLOverride: oauthStub.baseURL.appendingPathComponent("oauth/token")
        )
        let config = RelayGatewayConfig(
            persisted: persisted,
            credentials: creds,
            chatGPTOAuth: oauthConfig,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            // 1. cg-1 returns 401 -> single-flight OAuth refresh -> retry succeeds on cg-1 with refreshed token
            var req1 = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/chat/completions"))
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":false,"messages":[{"role":"user","content":"refresh test"}]}
            """.utf8)

            let (data1, resp1) = try await client.data(for: req1)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)
            let json1 = try #require(JSONSerialization.jsonObject(with: data1) as? [String: Any])
            let choices1 = try #require(json1["choices"] as? [[String: Any]])
            let message1 = try #require(choices1[0]["message"] as? [String: Any])
            #expect(message1["content"] as? String == "after-refresh")
            #expect(oauthStub.recordedRequests.count == 1)
            #expect(codexStub.recordedRequests.count == 2)
            #expect(codexStub.recordedRequests[0].headerValue("Authorization") == "Bearer acct1_stale")
            #expect(codexStub.recordedRequests[1].headerValue("Authorization") == "Bearer acct1_refreshed_ok")

            // 2. Switch primary to cg-2 (429) -> fails over to cg-3 (200)
            await gateway.setPrimaryAccount("cg-2", for: .chatGPT)
            var req2 = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/chat/completions"))
            req2.httpMethod = "POST"
            req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req2.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":false,"messages":[{"role":"user","content":"failover test"}]}
            """.utf8)

            let (data2, resp2) = try await client.data(for: req2)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            let json2 = try #require(JSONSerialization.jsonObject(with: data2) as? [String: Any])
            let choices2 = try #require(json2["choices"] as? [[String: Any]])
            let message2 = try #require(choices2[0]["message"] as? [String: Any])
            #expect(message2["content"] as? String == "recovered")

            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)
            #expect(history.contains { record in record.accountID == "cg-1" && record.protocolKind == .openAIChatCompletions })
            #expect(history.contains { record in record.accountID == "cg-3" && record.protocolKind == .openAIChatCompletions })

            try await gateway.stop()
        } catch {
            try? await gateway.stop()
            throw error
        }
    }

    // MARK: - Helpers

    private func parseSSEPayloads(from data: Data) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        var payloads: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if !payload.isEmpty {
                payloads.append(payload)
            }
        }
        return payloads
    }

    private func decodeJSONDict(_ string: String) -> [String: Any]? {
        guard let data = string.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return obj
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
