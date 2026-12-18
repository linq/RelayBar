import CoreFoundation
import Foundation
import Testing
import os
import RelayCore

@Suite("RelayParameterOverrides Tests")
struct RelayParameterOverridesTests {
    @Test("JSONValue parses fragments, preserves boolean types, and validates reserved/malformed paths")
    func jsonValueAndPathValidation() throws {
        #expect(try JSONValue.parseJSONFragment("false") == .bool(false))
        #expect(try JSONValue.parseJSONFragment("true") == .bool(true))
        #expect(try JSONValue.parseJSONFragment("null") == .null)
        #expect(try JSONValue.parseJSONFragment("1024") == .integer(1024))
        #expect(try JSONValue.parseJSONFragment("0.25") == .number(0.25))
        #expect(try JSONValue.parseJSONFragment("\"low\"") == .string("low"))
        #expect(
            try JSONValue.parseJSONFragment("{\"type\":\"disabled\"}")
                == .object(["type": .string("disabled")])
        )
        #expect(try JSONValue.parseJSONFragment("[1, true]") == .array([.integer(1), .bool(true)]))

        #expect(throws: ParameterOverrideValidationError.self) {
            _ = try JSONValue.parseJSONFragment("")
        }
        #expect(throws: ParameterOverrideValidationError.self) {
            _ = try JSONValue.parseJSONFragment("false, true")
        }
        #expect(throws: ParameterOverrideValidationError.self) {
            _ = try JSONValue.parseJSONFragment("not-json")
        }

        // Reserved root keys are blocked
        #expect(ParameterOverrideEngine.validatePath("model") == .failure(.reservedPath("model")))
        #expect(ParameterOverrideEngine.validatePath("MODEL") == .failure(.reservedPath("MODEL")))
        #expect(ParameterOverrideEngine.validatePath("stream") == .failure(.reservedPath("stream")))
        #expect(ParameterOverrideEngine.validatePath("type") == .failure(.reservedPath("type")))
        #expect(ParameterOverrideEngine.validatePath("model.sub") == .failure(.reservedPath("model")))

        // Malformed paths are rejected
        #expect(ParameterOverrideEngine.validatePath("") == .failure(.emptyPath))
        #expect(ParameterOverrideEngine.validatePath(".a") == .failure(.invalidPathSyntax(".a")))
        #expect(ParameterOverrideEngine.validatePath("a.") == .failure(.invalidPathSyntax("a.")))
        #expect(ParameterOverrideEngine.validatePath("a..b") == .failure(.invalidPathSyntax("a..b")))

        // Valid paths succeed
        #expect(ParameterOverrideEngine.validatePath("enable_thinking") == .success(["enable_thinking"]))
        #expect(ParameterOverrideEngine.validatePath("reasoning.effort") == .success(["reasoning", "effort"]))
    }

    @Test("Engine supports set, setIfAbsent, remove, dot-paths, ordered overlay, match targets, and protects reserved keys")
    func engineSemanticsAndOverlayOrdering() throws {
        let rules: [ParameterOverrideRule] = [
            // Broad rule matching effective/target model
            ParameterOverrideRule(
                id: "r1",
                pattern: "qwen3*",
                matchTarget: .effectiveModel,
                upstreamType: .bailian,
                protocolKind: .openAIChatCompletions,
                bodyOperations: [
                    ParameterOverrideOperation(path: "enable_thinking", kind: .set, value: .bool(false)),
                    ParameterOverrideOperation(path: "temperature", kind: .setIfAbsent, value: .number(0.3)),
                    ParameterOverrideOperation(path: "max_tokens", kind: .setIfAbsent, value: .integer(2048)),
                    ParameterOverrideOperation(path: "reasoning.effort", kind: .set, value: .string("low")),
                    ParameterOverrideOperation(path: "reasoning_effort", kind: .remove),
                    // Reserved key should be ignored defensively at runtime
                    ParameterOverrideOperation(path: "stream", kind: .set, value: .bool(false)),
                ]
            ),
            // Specific client-alias rule overlays on top of r1
            ParameterOverrideRule(
                id: "r2",
                pattern: "qwen-deep",
                matchTarget: .requestedModel,
                upstreamType: .bailian,
                protocolKind: .openAIChatCompletions,
                bodyOperations: [
                    ParameterOverrideOperation(path: "enable_thinking", kind: .set, value: .bool(true)),
                    ParameterOverrideOperation(path: "reasoning.extra", kind: .remove),
                ]
            ),
            // Disabled rule must not run
            ParameterOverrideRule(
                id: "r3-disabled",
                pattern: "*",
                bodyOperations: [
                    ParameterOverrideOperation(path: "should_not_exist", kind: .set, value: .bool(true)),
                ],
                isEnabled: false
            ),
            // Protocol mismatch must not run
            ParameterOverrideRule(
                id: "r4-anthropic",
                pattern: "qwen3*",
                protocolKind: .anthropicMessages,
                bodyOperations: [
                    ParameterOverrideOperation(path: "thinking", kind: .set, value: .object(["type": .string("disabled")])),
                ]
            ),
        ]

        var payload: [String: Any] = [
            "model": "qwen3.5-plus",
            "stream": true,
            "temperature": 0.9,
            "reasoning_effort": "high",
            "reasoning": [
                "summary": "auto",
                "extra": "drop-me",
            ],
        ]

        let result = ParameterOverrideEngine.apply(
            rules: rules,
            to: &payload,
            requestedModel: "qwen-deep",
            effectiveModel: "qwen3.5-plus",
            upstreamType: .bailian,
            protocolKind: .openAIChatCompletions
        )

        #expect(result.modified == true)
        #expect(payload["should_not_exist"] == nil)
        #expect(payload["thinking"] == nil)

        // Reserved key `stream` must remain true
        let streamNum = try #require(payload["stream"] as? NSNumber)
        #expect(CFGetTypeID(streamNum) == CFBooleanGetTypeID() && streamNum.boolValue == true)

        // Rule 2 overrode enable_thinking from false to true (as real JSON Bool)
        let thinkingNum = try #require(payload["enable_thinking"] as? NSNumber)
        #expect(CFGetTypeID(thinkingNum) == CFBooleanGetTypeID() && thinkingNum.boolValue == true)

        // temperature was already present -> setIfAbsent did NOT clobber 0.9
        #expect((payload["temperature"] as? Double) == 0.9)
        // max_tokens was absent -> setIfAbsent inserted 2048
        #expect((payload["max_tokens"] as? NSNumber)?.intValue == 2048)
        // reasoning_effort was removed
        #expect(payload["reasoning_effort"] == nil)

        // Dot-path reasoning.effort set while preserving reasoning.summary and removing reasoning.extra
        let reasoning = try #require(payload["reasoning"] as? [String: Any])
        #expect(reasoning["summary"] as? String == "auto")
        #expect(reasoning["effort"] as? String == "low")
        #expect(reasoning["extra"] == nil)

        // Summary reflects final effective changes without stale duplicate enable_thinking=false
        let summary = try #require(result.summary)
        #expect(summary.contains("enable_thinking=true"))
        #expect(!summary.contains("enable_thinking=false"))
        #expect(summary.contains("max_tokens?=2048"))
        #expect(summary.contains("-reasoning_effort"))
        #expect(summary.contains("reasoning.effort=\"low\""))
        #expect(!summary.contains("temperature"))
    }

    @Test("Legacy config.json without parameterOverrideRules decodes cleanly and new rules round-trip via RelayConfigStore")
    func configBackwardCompatibilityAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-param-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RelayConfigStore(dataDirectory: tempDir)

        // 1. Legacy JSON lacking `parameterOverrideRules`
        let legacyJSON = Data("""
        {
          "host": "127.0.0.1",
          "port": 8787,
          "localAuthEnabled": false,
          "retentionDays": 90,
          "defaultProxyMode": { "systemDefault": {} },
          "upstreamProxyOverrides": {},
          "openAIAccounts": [],
          "bailianAccounts": [],
          "chatGPTAccounts": [],
          "primaryAccountIDs": {},
          "defaultUpstreams": {
            "chatCompletions": "openai",
            "responses": "openai",
            "anthropicMessages": "bailian"
          },
          "routingRules": []
        }
        """.utf8)
        try legacyJSON.write(to: store.configFileURL)

        let decodedLegacy = try store.loadConfig()
        #expect(decodedLegacy.parameterOverrideRules.isEmpty)

        // 2. Round-trip with rules
        var updated = decodedLegacy
        updated.parameterOverrideRules = [
            ParameterOverrideRule(
                id: "param-qwen",
                pattern: "qwen3*",
                matchTarget: .effectiveModel,
                upstreamType: .bailian,
                protocolKind: .openAIChatCompletions,
                bodyOperations: [
                    ParameterOverrideOperation(id: "op-1", path: "enable_thinking", kind: .set, value: .bool(false)),
                    ParameterOverrideOperation(id: "op-2", path: "reasoning_effort", kind: .remove),
                ],
                isEnabled: true
            )
        ]
        try store.save(config: updated)

        let reloaded = try store.loadConfig()
        #expect(reloaded.parameterOverrideRules == updated.parameterOverrideRules)
    }

    @Test("HTTP inference applies overrides across explicit prefixes, routing aliases, and protocols while skipping count_tokens and logging override summary")
    func httpEndToEndParameterOverridesAndObservability() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_500_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-param-http-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let capturedBodies = OSAllocatedUnfairLock<[(uri: String, body: Data)]>(initialState: [])

        let bailianStub = StubHTTPServer { recorded, writer in
            capturedBodies.withLock { $0.append((uri: recorded.uri, body: recorded.body)) }
            if recorded.uri.contains("/count_tokens") {
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"input_tokens\":42}".utf8)
                )
                return
            }
            if recorded.uri.contains("/messages") {
                let resp = """
                {"id":"msg_1","type":"message","role":"assistant","model":"qwen3.5-plus","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":10,"output_tokens":5}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(resp.utf8)
                )
                return
            }
            let resp = """
            {"id":"chatcmpl_1","object":"chat.completion","model":"qwen3.5-plus","choices":[{"index":0,"message":{"role":"assistant","content":"hi"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":4}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(resp.utf8)
            )
        }
        try await bailianStub.start()
        defer { Task { try? await bailianStub.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            defaultProxyMode: .direct,
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bailian-main",
                    displayName: "Bailian Main",
                    baseURL: bailianStub.baseURL,
                    models: ["qwen3.5-plus"]
                )
            ],
            primaryAccountIDs: [.bailian: "bailian-main"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .bailian,
                responses: .bailian,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "alias-qwen",
                    pattern: "fast-coder",
                    upstreamType: .bailian,
                    targetModel: "qwen3.5-plus"
                )
            ],
            parameterOverrideRules: [
                ParameterOverrideRule(
                    id: "disable-bailian-thinking",
                    pattern: "qwen3*",
                    matchTarget: .effectiveModel,
                    upstreamType: .bailian,
                    protocolKind: .openAIChatCompletions,
                    bodyOperations: [
                        ParameterOverrideOperation(path: "enable_thinking", kind: .set, value: .bool(false)),
                        ParameterOverrideOperation(path: "reasoning_effort", kind: .remove),
                    ]
                ),
                ParameterOverrideRule(
                    id: "disable-anthropic-thinking",
                    pattern: "qwen3*",
                    matchTarget: .effectiveModel,
                    upstreamType: .bailian,
                    protocolKind: .anthropicMessages,
                    bodyOperations: [
                        ParameterOverrideOperation(
                            path: "thinking",
                            kind: .set,
                            value: .object(["type": .string("disabled")])
                        ),
                    ]
                ),
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: persisted,
                credentials: RelayCredentials(bailianAPIKeys: ["bailian-main": "sk-bailian-test"]),
                dataDirectory: tempDir
            ),
            clock: clock
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: sessionConfig)
        defer { client.invalidateAndCancel() }

        // 1. Routed alias request (`fast-coder` -> `qwen3.5-plus`) over Chat Completions
        var req1 = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
        req1.httpMethod = "POST"
        req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req1.httpBody = Data("""
        {"model":"fast-coder","messages":[{"role":"user","content":"hi"}],"enable_thinking":true,"reasoning_effort":"high"}
        """.utf8)
        let (_, resp1) = try await client.data(for: req1)
        #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)

        // 2. Explicit prefix request (`/bailian/v1/chat/completions`) must ALSO apply overrides
        var req2 = URLRequest(url: address.baseURL.appendingPathComponent("bailian/v1/chat/completions"))
        req2.httpMethod = "POST"
        req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req2.httpBody = Data("""
        {"model":"qwen3.5-plus","messages":[{"role":"user","content":"prefix test"}]}
        """.utf8)
        let (_, resp2) = try await client.data(for: req2)
        #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)

        // 3. Anthropic Messages gets `thinking: {"type":"disabled"}` and NOT `enable_thinking`
        var req3 = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages"))
        req3.httpMethod = "POST"
        req3.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req3.httpBody = Data("""
        {"model":"qwen3.5-plus","max_tokens":128,"messages":[{"role":"user","content":"hi"}]}
        """.utf8)
        let (_, resp3) = try await client.data(for: req3)
        #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)

        // 4. Anthropic count_tokens skips parameter overrides
        var req4 = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages/count_tokens"))
        req4.httpMethod = "POST"
        req4.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req4.httpBody = Data("""
        {"model":"qwen3.5-plus","messages":[{"role":"user","content":"hi"}]}
        """.utf8)
        let (_, resp4) = try await client.data(for: req4)
        #expect((resp4 as? HTTPURLResponse)?.statusCode == 200)

        let recorded = capturedBodies.withLock { $0 }
        #expect(recorded.count == 4)

        // Inspect Request 1 upstream body
        let body1 = try #require(try JSONSerialization.jsonObject(with: recorded[0].body) as? [String: Any])
        #expect(body1["model"] as? String == "qwen3.5-plus")
        let enableThinking1 = try #require(body1["enable_thinking"] as? NSNumber)
        #expect(CFGetTypeID(enableThinking1) == CFBooleanGetTypeID() && enableThinking1.boolValue == false)
        #expect(body1["reasoning_effort"] == nil)
        #expect(body1["thinking"] == nil)

        // Inspect Request 2 (explicit prefix) upstream body
        let body2 = try #require(try JSONSerialization.jsonObject(with: recorded[1].body) as? [String: Any])
        let enableThinking2 = try #require(body2["enable_thinking"] as? NSNumber)
        #expect(CFGetTypeID(enableThinking2) == CFBooleanGetTypeID() && enableThinking2.boolValue == false)

        // Inspect Request 3 (Anthropic Messages) upstream body
        let body3 = try #require(try JSONSerialization.jsonObject(with: recorded[2].body) as? [String: Any])
        #expect(body3["enable_thinking"] == nil)
        let thinking3 = try #require(body3["thinking"] as? [String: Any])
        #expect(thinking3["type"] as? String == "disabled")

        // Inspect Request 4 (count_tokens) upstream body -> untouched
        let body4 = try #require(try JSONSerialization.jsonObject(with: recorded[3].body) as? [String: Any])
        #expect(body4["thinking"] == nil)

        // Verify SQLite persistence and `/relay/status` surface `parameterOverrideSummary`
        let history = try await gateway.queryRequestHistory(filter: RequestLogFilter(limit: 10))
        #expect(history.records.count == 3) // count_tokens is not metered
        let summaries: [String] = history.records.compactMap { $0.parameterOverrideSummary }
        #expect(summaries.count == 3)
        #expect(summaries.contains(where: { $0.contains("enable_thinking=false") && $0.contains("-reasoning_effort") }))
        #expect(summaries.contains(where: { $0.contains("thinking={\"type\":\"disabled\"}") }))

        let (statusData, statusResp) = try await client.data(from: address.baseURL.appendingPathComponent("relay/status"))
        #expect((statusResp as? HTTPURLResponse)?.statusCode == 200)
        let statusText = String(decoding: statusData, as: UTF8.self)
        #expect(statusText.contains("parameter_override_summary"))
        #expect(statusText.contains("enable_thinking=false"))

        // 5. Hot-reload: update parameter rules without restarting gateway and verify immediate effect
        try await gateway.updateConfiguration { cfg, _ in
            cfg.parameterOverrideRules = [
                ParameterOverrideRule(
                    id: "hot-reload-rule",
                    pattern: "qwen3*",
                    protocolKind: .openAIChatCompletions,
                    bodyOperations: [
                        ParameterOverrideOperation(path: "enable_thinking", kind: .set, value: .bool(true)),
                        ParameterOverrideOperation(path: "thinking_budget", kind: .set, value: .integer(1024)),
                    ]
                )
            ]
        }
        var req5 = URLRequest(url: address.baseURL.appendingPathComponent("bailian/v1/chat/completions"))
        req5.httpMethod = "POST"
        req5.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req5.httpBody = Data("""
        {"model":"qwen3.5-plus","messages":[{"role":"user","content":"hot reload"}]}
        """.utf8)
        let (_, resp5) = try await client.data(for: req5)
        #expect((resp5 as? HTTPURLResponse)?.statusCode == 200)

        let updatedRecorded = capturedBodies.withLock { $0 }
        #expect(updatedRecorded.count == 5)
        let body5 = try #require(try JSONSerialization.jsonObject(with: updatedRecorded[4].body) as? [String: Any])
        let enableThinking5 = try #require(body5["enable_thinking"] as? NSNumber)
        #expect(CFGetTypeID(enableThinking5) == CFBooleanGetTypeID() && enableThinking5.boolValue == true)
        #expect((body5["thinking_budget"] as? NSNumber)?.intValue == 1024)
    }

    @Test("WebSocket /v1/responses applies parameter overrides to response.create frames and records override summary")
    func webSocketResponseCreateParameterOverrides() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_600_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-param-ws-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let receivedFrames = OSAllocatedUnfairLock<[String]>(initialState: [])

        let openAIWS = StubWebSocketServer { _ in
            .accept(handler: { conn in
                while let text = await conn.receiveText() {
                    receivedFrames.withLock { $0.append(text) }
                    let completed = """
                    {"type":"response.completed","response":{"id":"resp_ws_1","model":"gpt-5.2","status":"completed","usage":{"input_tokens":15,"output_tokens":7}}}
                    """
                    try await conn.sendText(completed)
                }
            })
        }
        try await openAIWS.start()
        defer { Task { try? await openAIWS.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-ws",
                    displayName: "OpenAI WS",
                    baseURL: openAIWS.baseURL,
                    models: ["gpt-5.2"]
                )
            ],
            primaryAccountIDs: [.openAI: "openai-ws"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            ),
            parameterOverrideRules: [
                ParameterOverrideRule(
                    id: "ws-reasoning-low",
                    pattern: "gpt-5*",
                    matchTarget: .effectiveModel,
                    upstreamType: .openAI,
                    protocolKind: .openAIResponses,
                    bodyOperations: [
                        ParameterOverrideOperation(path: "reasoning.effort", kind: .set, value: .string("low")),
                        ParameterOverrideOperation(path: "type", kind: .set, value: .string("tampered")),
                    ]
                )
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: persisted,
                credentials: RelayCredentials(openAIAPIKeys: ["openai-ws": "sk-ws-key"]),
                dataDirectory: tempDir
            ),
            clock: clock
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.connectionProxyDictionary = [:]
        let session = URLSession(configuration: sessionConfig)
        defer { session.invalidateAndCancel() }

        let wsURL = URL(string: "ws://\(address.host):\(address.port)/openai/v1/responses")!
        let wsTask = session.webSocketTask(with: wsURL)
        wsTask.resume()

        let createPayload = """
        {"type":"response.create","model":"gpt-5.2","input":"hello","reasoning":{"summary":"auto"}}
        """
        try await wsTask.send(.string(createPayload))
        let reply = try await wsTask.receive()
        if case .string(let text) = reply {
            #expect(text.contains("response.completed"))
        } else {
            Issue.record("Expected text response.completed frame")
        }
        wsTask.cancel(with: .normalClosure, reason: nil)

        let upstreamFrames = receivedFrames.withLock { $0 }
        #expect(upstreamFrames.count == 1)
        let frameJSON = try #require(
            try JSONSerialization.jsonObject(with: Data(upstreamFrames[0].utf8)) as? [String: Any]
        )
        #expect(frameJSON["type"] as? String == "response.create")
        let reasoning = try #require(frameJSON["reasoning"] as? [String: Any])
        #expect(reasoning["effort"] as? String == "low")
        #expect(reasoning["summary"] as? String == "auto")

        // Verify WS turn metric recorded parameterOverrideSummary
        let history = try await gateway.queryRequestHistory(filter: RequestLogFilter(limit: 10))
        let turnRecord = try #require(history.records.first)
        #expect(turnRecord.transport == .websocket)
        #expect(turnRecord.parameterOverrideSummary == "reasoning.effort=\"low\"")
    }
}
