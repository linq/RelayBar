import Foundation
import NIOWebSocket
import Testing
import os
import RelayCore

@Suite("RelayResponsesWebSocket Integration")
struct RelayResponsesWebSocketIntegrationTests {
    @Test("WebSocket /v1/responses and explicit prefixes enforce local auth, route with Codex/OpenAI headers, sync passive quota headers, and transparently proxy text and close frames")
    func webSocketUpgradeAuthRoutingAndTransparentForwarding() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_000_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-ws-slice1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let chatGPTUpstream = StubWebSocketServer(
            handshakeHandler: { _ in
                .accept(
                    responseHeaders: [
                        ("OpenAI-Beta", "responses_websockets=2026-02-06"),
                        ("x-codex-primary-used-percent", "24"),
                        ("x-codex-primary-window-minutes", "300"),
                        ("x-codex-secondary-used-percent", "15"),
                        ("x-codex-secondary-window-minutes", "10080"),
                    ],
                    handler: { conn in
                        while let text = await conn.receiveText() {
                            try await conn.sendText("echo-chatgpt:\(text)")
                        }
                    }
                )
            }
        )
        let openAIUpstream = StubWebSocketServer(
            handshakeHandler: { _ in
                .accept(
                    responseHeaders: [("X-Upstream-Provider", "openai")],
                    handler: { conn in
                        while let text = await conn.receiveText() {
                            try await conn.sendText("echo-openai:\(text)")
                            if text == "trigger-server-close" {
                                try await conn.sendClose(code: .goingAway, reason: "server-bye")
                                return
                            }
                        }
                    }
                )
            }
        )

        try await chatGPTUpstream.start()
        try await openAIUpstream.start()
        defer {
            Task {
                try? await chatGPTUpstream.stop()
                try? await openAIUpstream.stop()
            }
        }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: true,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-main",
                    displayName: "OpenAI Main",
                    baseURL: openAIUpstream.baseURL,
                    models: ["gpt-5.1"]
                ),
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "chatgpt-main",
                    displayName: "ChatGPT Main",
                    email: "ws@example.com",
                    baseURL: chatGPTUpstream.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "rule-codex",
                    pattern: "codex-*",
                    upstreamType: .chatGPT,
                    targetModel: "gpt-5.3-codex"
                ),
            ]
        )
        let credentials = RelayCredentials(
            localBearerToken: "local-ws-secret",
            openAIAPIKeys: ["openai-main": "sk-openai-ws-key"],
            chatGPTTokens: [
                "chatgpt-main": ChatGPTOAuthCredential(
                    accessToken: "chatgpt-ws-access-token",
                    refreshToken: "chatgpt-ws-refresh-token",
                    accountID: "acct-ws-001",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: persisted,
                credentials: credentials,
                dataDirectory: tempDir
            ),
            clock: clock
        )
        let address = try await gateway.start()
        defer {
            Task { try? await gateway.stop() }
        }

        let client = TestWebSocketClient()
        defer { client.invalidate() }

        // 1. Unauthorized WebSocket upgrade must be rejected with HTTP 401.
        let unauthResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/chatgpt/v1/responses")!,
            headers: [:]
        )
        switch unauthResult {
        case .connected(let conn):
            conn.cancel()
            Issue.record("Expected unauthorized WebSocket upgrade to fail with 401")
        case .rejected(let statusCode, _):
            #expect(statusCode == 401)
        }

        // 2. Non-Responses path must not upgrade.
        let wrongPathResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/v1/chat/completions")!,
            headers: ["Authorization": "Bearer local-ws-secret"]
        )
        switch wrongPathResult {
        case .connected(let conn):
            conn.cancel()
            Issue.record("Expected /v1/chat/completions WebSocket upgrade to be refused")
        case .rejected(let statusCode, _):
            #expect(statusCode == 404 || statusCode == 400 || statusCode == 405)
        }

        // 3. Explicit /chatgpt/v1/responses strips prefix & /v1, forwards Codex + beta/session headers,
        //    passively syncs quota headers from 101 handshake, and transparently proxies text + close.
        let chatGPTResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/chatgpt/v1/responses")!,
            headers: [
                "Authorization": "Bearer local-ws-secret",
                "OpenAI-Beta": "responses_websockets=2026-02-06",
                "session-id": "sess-123",
            ]
        )
        guard case .connected(let chatGPTConn) = chatGPTResult else {
            Issue.record("Expected /chatgpt/v1/responses WebSocket upgrade to succeed, got \(chatGPTResult)")
            return
        }
        try await chatGPTConn.sendText("ping-hello")
        let chatGPTEcho = try await chatGPTConn.receiveText()
        #expect(chatGPTEcho == "echo-chatgpt:ping-hello")
        chatGPTConn.close(code: .normalClosure, reason: "client-done")

        let recordedChatGPT = chatGPTUpstream.recordedUpgradeRequests
        #expect(recordedChatGPT.count == 1)
        #expect(recordedChatGPT[0].uri == "/backend-api/codex/responses")
        #expect(recordedChatGPT[0].headerValue("Authorization") == "Bearer chatgpt-ws-access-token")
        #expect(recordedChatGPT[0].headerValue("chatgpt-account-id") == "acct-ws-001")
        #expect(recordedChatGPT[0].headerValue("originator") == ChatGPTCodexAdapter.defaultOriginator)
        #expect(recordedChatGPT[0].headerValue("OpenAI-Beta") == "responses_websockets=2026-02-06")
        #expect(recordedChatGPT[0].headerValue("session-id") == "sess-123")

        // Passive quota sync from 101 handshake response headers
        let quotas = await gateway.chatGPTQuotaSnapshots()
        let mainQuota = quotas.first(where: { $0.accountID == "chatgpt-main" })
        #expect(mainQuota?.fiveHourRemainingPercent == 76)
        #expect(mainQuota?.sevenDayRemainingPercent == 85)

        // 4. Explicit /openai/v1/responses connects to OpenAI /v1/responses and forwards server close code/reason.
        let openAIResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/openai/v1/responses")!,
            headers: ["Authorization": "Bearer local-ws-secret"]
        )
        guard case .connected(let openAIConn) = openAIResult else {
            Issue.record("Expected /openai/v1/responses WebSocket upgrade to succeed, got \(openAIResult)")
            return
        }
        try await openAIConn.sendText("trigger-server-close")
        let openAIEcho = try await openAIConn.receiveText()
        #expect(openAIEcho == "echo-openai:trigger-server-close")
        let closeInfo = await openAIConn.waitForClose()
        #expect(closeInfo.code == .goingAway)
        #expect(closeInfo.reason == "server-bye")

        let recordedOpenAI = openAIUpstream.recordedUpgradeRequests
        #expect(recordedOpenAI.count == 1)
        #expect(recordedOpenAI[0].uri == "/v1/responses")
        #expect(recordedOpenAI[0].headerValue("Authorization") == "Bearer sk-openai-ws-key")

        // 5. Root /v1/responses?model=codex-mini matches routing rule -> routes to ChatGPT upstream!
        let ruleResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/v1/responses?model=codex-mini")!,
            headers: ["Authorization": "Bearer local-ws-secret"]
        )
        guard case .connected(let ruleConn) = ruleResult else {
            Issue.record("Expected root /v1/responses?model=codex-mini WebSocket upgrade to succeed, got \(ruleResult)")
            return
        }
        try await ruleConn.sendText("routed-via-rule")
        let ruleEcho = try await ruleConn.receiveText()
        #expect(ruleEcho == "echo-chatgpt:routed-via-rule")
        ruleConn.close(code: .normalClosure, reason: nil)
        #expect(chatGPTUpstream.recordedUpgradeRequests.count == 2)
    }

    @Test("Single WebSocket connection meters multiple turns independently with exact tokens, TTFT, tok/s, alias rewrite, live in-flight visibility, sanitized errors, and no body persistence")
    func singleConnectionMultiTurnMeteringAndInFlightVisibility() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_100_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-ws-slice2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let turn1Arrived = AsyncGate()
        let releaseTurn1FirstDelta = AsyncGate()
        let releaseTurn1Completion = AsyncGate()
        let capturedTurn1Model = OSAllocatedUnfairLock<String?>(initialState: nil)

        let upstream = StubWebSocketServer(
            handshakeHandler: { _ in
                .accept(handler: { conn in
                    // Turn 1
                    guard let msg1 = await conn.receiveText(),
                          let json1 = try? JSONSerialization.jsonObject(with: Data(msg1.utf8)) as? [String: Any]
                    else { return }
                    let model1 = json1["model"] as? String
                    capturedTurn1Model.withLock { $0 = model1 }
                    turn1Arrived.open()

                    await releaseTurn1FirstDelta.wait()
                    try await conn.sendText(#"{"type":"response.created","response":{"id":"resp_1","model":"gpt-5.3-codex-2026-02","status":"in_progress"}}"#)
                    try await conn.sendText(#"{"type":"response.reasoning_summary_text.delta","delta":"thinking..."}"#)

                    await releaseTurn1Completion.wait()
                    try await conn.sendText(#"{"type":"response.output_text.delta","delta":"SECRET_RESPONSE_BODY_NEVER_PERSISTED"}"#)
                    try await conn.sendText(#"{"type":"response.completed","response":{"id":"resp_1","model":"gpt-5.3-codex-2026-02","status":"completed","usage":{"input_tokens":150,"output_tokens":50,"input_tokens_details":{"cached_tokens":40}}}}"#)

                    // Turn 2: response.failed with secret leakage & long payload
                    guard await conn.receiveText() != nil else { return }
                    let padding = String(repeating: "x", count: 600)
                    let failEvent = """
                    {"type":"response.failed","response":{"id":"resp_2","model":"gpt-5.3-codex","status":"failed","error":{"code":"server_error","message":"Upstream error using Bearer chatgpt-meter-access-token and sk-live-secret999999 \(padding)"}}}
                    """
                    try await conn.sendText(failEvent)

                    // Turn 3: response.completed without usage
                    guard await conn.receiveText() != nil else { return }
                    try await conn.sendText(#"{"type":"response.output_text.delta","delta":"ok"}"#)
                    try await conn.sendText(#"{"type":"response.completed","response":{"id":"resp_3","model":"gpt-5.3-codex","status":"completed"}}"#)

                    _ = await conn.waitForClose()
                })
            }
        )
        try await upstream.start()
        defer { Task { try? await upstream.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: false,
            defaultProxyMode: .direct,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "chatgpt-meter",
                    displayName: "ChatGPT Meter",
                    email: "meter@example.com",
                    baseURL: upstream.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .chatGPT,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "rule-alias",
                    pattern: "codex-alias",
                    upstreamType: .chatGPT,
                    targetModel: "gpt-5.3-codex"
                ),
            ]
        )
        let credentials = RelayCredentials(
            chatGPTTokens: [
                "chatgpt-meter": ChatGPTOAuthCredential(
                    accessToken: "chatgpt-meter-access-token",
                    refreshToken: "rt_meter",
                    accountID: "acct-meter-1",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(persisted: persisted, credentials: credentials, dataDirectory: tempDir),
            clock: clock
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let client = TestWebSocketClient()
        defer { client.invalidate() }

        let connectResult = await client.connect(
            url: URL(string: "ws://127.0.0.1:\(address.port)/v1/responses")!,
            headers: [:]
        )
        guard case .connected(let conn) = connectResult else {
            Issue.record("Expected WebSocket connect to succeed, got \(connectResult)")
            return
        }

        // --- Turn 1 ---
        try await conn.sendText(#"{"type":"response.create","model":"codex-alias","input":"SUPER_SECRET_PROMPT_BODY_SHOULD_NOT_BE_STORED"}"#)
        await turn1Arrived.wait()
        #expect(capturedTurn1Model.withLock { $0 } == "gpt-5.3-codex")

        // Verify in-flight visibility while Turn 1 is active
        let midTurnSnapshot = await gateway.statusSnapshot()
        #expect(midTurnSnapshot.inFlightRequests.count == 1)
        let activeTurn = midTurnSnapshot.inFlightRequests[0]
        #expect(activeTurn.transport == .websocket)
        #expect(activeTurn.protocolKind == .openAIResponses)
        #expect(activeTurn.isStreaming == true)
        #expect(activeTurn.upstreamType == .chatGPT)
        #expect(activeTurn.accountID == "chatgpt-meter")
        #expect(activeTurn.requestedModel == "codex-alias")

        clock.advance(by: 0.25) // TTFT = 250ms
        releaseTurn1FirstDelta.open()
        let createdFrame = try await conn.receiveText()
        #expect(createdFrame.contains("response.created"))
        let reasoningFrame = try await conn.receiveText()
        #expect(reasoningFrame.contains("response.reasoning_summary_text.delta"))

        clock.advance(by: 1.0) // Generation window = 1.0s, total = 1.25s
        releaseTurn1Completion.open()
        let outputFrame = try await conn.receiveText()
        #expect(outputFrame.contains("SECRET_RESPONSE_BODY_NEVER_PERSISTED"))
        let completedFrame = try await conn.receiveText()
        #expect(completedFrame.contains("response.completed"))

        let afterTurn1Snapshot = await gateway.statusSnapshot()
        #expect(afterTurn1Snapshot.inFlightRequests.isEmpty)
        let historyAfterTurn1 = try await gateway.queryRequestHistory(limit: 10)
        #expect(historyAfterTurn1.count == 1)
        let turn1Record = historyAfterTurn1[0]
        #expect(turn1Record.transport == .websocket)
        #expect(turn1Record.protocolKind == .openAIResponses)
        #expect(turn1Record.isStreaming == true)
        #expect(turn1Record.upstreamType == .chatGPT)
        #expect(turn1Record.accountID == "chatgpt-meter")
        #expect(turn1Record.requestedModel == "codex-alias")
        #expect(turn1Record.mappedModel == "gpt-5.3-codex-2026-02")
        #expect(turn1Record.statusCode == 200)
        #expect(turn1Record.isSuccess == true)
        #expect(turn1Record.inputTokens == 150)
        #expect(turn1Record.outputTokens == 50)
        #expect(turn1Record.cachedTokens == 40)
        #expect(turn1Record.cacheReadTokens == 40)
        #expect(abs((turn1Record.ttftMs ?? 0) - 250.0) < 1.0)
        #expect(abs(turn1Record.durationMs - 1250.0) < 1.0)
        #expect(abs((turn1Record.tokensPerSecond ?? 0) - 50.0) < 0.1)
        #expect(turn1Record.tokensPerSecondBasis == .generationWindow)

        // --- Turn 2 (failed turn on same connection) ---
        clock.advance(by: 2.0)
        try await conn.sendText(#"{"type":"response.create","model":"gpt-5.3-codex","input":"turn 2"}"#)
        let failedFrame = try await conn.receiveText()
        #expect(failedFrame.contains("response.failed"))

        let historyAfterTurn2 = try await gateway.queryRequestHistory(limit: 10)
        #expect(historyAfterTurn2.count == 2)
        let turn2Record = historyAfterTurn2[0]
        #expect(turn2Record.transport == .websocket)
        #expect(turn2Record.isSuccess == false)
        #expect(turn2Record.errorSummary != nil)
        #expect((turn2Record.errorSummary?.count ?? 999) <= 512)
        #expect(turn2Record.errorSummary?.contains("chatgpt-meter-access-token") == false)
        #expect(turn2Record.errorSummary?.contains("sk-live-secret999999") == false)

        // --- Turn 3 (missing usage -> nil tokens, no estimation) ---
        clock.advance(by: 1.0)
        try await conn.sendText(#"{"type":"response.create","model":"gpt-5.3-codex","input":"turn 3"}"#)
        let turn3Delta = try await conn.receiveText()
        #expect(turn3Delta.contains("response.output_text.delta"))
        let turn3Completed = try await conn.receiveText()
        #expect(turn3Completed.contains("response.completed"))

        // Close cleanly; should NOT create a 4th error record.
        conn.close(code: .normalClosure, reason: "done")
        try await Task.sleep(for: .milliseconds(80))

        let finalHistory = try await gateway.queryRequestHistory(limit: 10)
        #expect(finalHistory.count == 3)
        let turn3Record = finalHistory[0]
        #expect(turn3Record.transport == .websocket)
        #expect(turn3Record.statusCode == 200)
        #expect(turn3Record.isSuccess == true)
        #expect(turn3Record.inputTokens == nil)
        #expect(turn3Record.outputTokens == nil)
        #expect(turn3Record.cachedTokens == nil)
        #expect(turn3Record.tokensPerSecond == nil)
        #expect(await gateway.statusSnapshot().inFlightRequests.isEmpty)

        // Verify neither prompt nor response body nor credentials leaked into SQLite files on disk.
        let dbFiles = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("metrics.sqlite") }
        #expect(!dbFiles.isEmpty)
        for fileURL in dbFiles {
            let rawBytes = try Data(contentsOf: fileURL)
            let rawString = String(decoding: rawBytes, as: UTF8.self)
            #expect(!rawString.contains("SUPER_SECRET_PROMPT_BODY_SHOULD_NOT_BE_STORED"))
            #expect(!rawString.contains("SECRET_RESPONSE_BODY_NEVER_PERSISTED"))
            #expect(!rawString.contains("chatgpt-meter-access-token"))
            #expect(!rawString.contains("sk-live-secret999999"))
        }
    }

    @Test("Pre-handshake 429, quota exhaustion, and unrecoverable 401 refresh/cooldown fail over seamlessly before 101 and recover after cooldown")
    func preHandshakeFailoverTokenRefreshCooldownAndRecovery() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_200_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-ws-slice3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        enum AccountAMode: Sendable {
            case reject401OnceThenAcceptFresh
            case reject429WithRetryAfter
            case reject401Unrecoverable
            case acceptHealthy
        }
        let accountAMode = OSAllocatedUnfairLock<AccountAMode>(initialState: .reject401OnceThenAcceptFresh)
        let accountBShouldReject429 = OSAllocatedUnfairLock<Bool>(initialState: false)
        let oauthShouldFail = OSAllocatedUnfairLock<Bool>(initialState: false)

        let oauthServer = StubHTTPServer(handler: { req, writer in
            guard req.uri == "/oauth/token" else {
                try await writer.send(status: .notFound)
                return
            }
            if oauthShouldFail.withLock({ $0 }) {
                try await writer.send(
                    status: .badRequest,
                    headers: [("Content-Type", "application/json")],
                    body: Data(#"{"error":"invalid_grant","error_description":"refresh token revoked"}"#.utf8)
                )
                return
            }
            let payload = """
            {"access_token":"chatgpt-a-refreshed-token","refresh_token":"rt-a-rotated","expires_in":3600}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(payload.utf8)
            )
        })

        let upstreamA = StubWebSocketServer(
            handshakeHandler: { req in
                let mode = accountAMode.withLock { $0 }
                switch mode {
                case .reject401OnceThenAcceptFresh:
                    if req.headerValue("Authorization") == "Bearer chatgpt-a-refreshed-token" {
                        return .accept(handler: { conn in
                            while await conn.receiveText() != nil {
                                try await conn.sendText(#"{"type":"response.output_text.delta","delta":"from-A-refreshed"}"#)
                                try await conn.sendText(#"{"type":"response.completed","response":{"model":"gpt-5.3-codex","status":"completed","usage":{"input_tokens":10,"output_tokens":5}}}"#)
                            }
                        })
                    }
                    return .reject(
                        status: .unauthorized,
                        headers: [("Content-Type", "application/json")],
                        body: Data(#"{"error":{"message":"expired token"}}"#.utf8)
                    )

                case .reject429WithRetryAfter:
                    return .reject(
                        status: .tooManyRequests,
                        headers: [
                            ("Content-Type", "application/json"),
                            ("Retry-After", "45"),
                            ("x-codex-primary-used-percent", "100"),
                            ("x-codex-rate-limit-reached-type", "primary"),
                        ],
                        body: Data(#"{"error":{"code":"rate_limit_exceeded","message":"rate limited"}}"#.utf8)
                    )

                case .reject401Unrecoverable:
                    return .reject(
                        status: .unauthorized,
                        headers: [("Content-Type", "application/json")],
                        body: Data(#"{"error":{"message":"revoked"}}"#.utf8)
                    )

                case .acceptHealthy:
                    return .accept(handler: { conn in
                        while await conn.receiveText() != nil {
                            try await conn.sendText(#"{"type":"response.output_text.delta","delta":"from-A-recovered"}"#)
                            try await conn.sendText(#"{"type":"response.completed","response":{"model":"gpt-5.3-codex","status":"completed","usage":{"input_tokens":12,"output_tokens":6}}}"#)
                        }
                    })
                }
            }
        )

        let upstreamB = StubWebSocketServer(
            handshakeHandler: { _ in
                if accountBShouldReject429.withLock({ $0 }) {
                    return .reject(
                        status: .tooManyRequests,
                        headers: [
                            ("Content-Type", "application/json"),
                            ("Retry-After", "30"),
                        ],
                        body: Data(#"{"error":{"code":"rate_limit_exceeded","message":"backup rate limited"}}"#.utf8)
                    )
                }
                return .accept(handler: { conn in
                    while await conn.receiveText() != nil {
                        try await conn.sendText(#"{"type":"response.output_text.delta","delta":"from-B-backup"}"#)
                        try await conn.sendText(#"{"type":"response.completed","response":{"model":"gpt-5.3-codex","status":"completed","usage":{"input_tokens":20,"output_tokens":8}}}"#)
                    }
                })
            }
        )

        try await oauthServer.start()
        try await upstreamA.start()
        try await upstreamB.start()
        defer {
            Task {
                try? await oauthServer.stop()
                try? await upstreamA.stop()
                try? await upstreamB.stop()
            }
        }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: false,
            defaultProxyMode: .direct,
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "acct-a",
                    displayName: "Account A",
                    email: "a@example.com",
                    baseURL: upstreamA.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
                ChatGPTAccountConfig(
                    id: "acct-b",
                    displayName: "Account B",
                    email: "b@example.com",
                    baseURL: upstreamB.baseURL.appendingPathComponent("backend-api/codex"),
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [.chatGPT: "acct-a"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .chatGPT,
                anthropicMessages: .bailian
            )
        )
        let credentials = RelayCredentials(
            chatGPTTokens: [
                "acct-a": ChatGPTOAuthCredential(
                    accessToken: "chatgpt-a-stale-token",
                    refreshToken: "rt-a-initial",
                    accountID: "org-a",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
                "acct-b": ChatGPTOAuthCredential(
                    accessToken: "chatgpt-b-token",
                    refreshToken: "rt-b-initial",
                    accountID: "org-b",
                    expiresAt: clock.now.addingTimeInterval(3600)
                ),
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: persisted,
                credentials: credentials,
                chatGPTOAuth: ChatGPTOAuthConfiguration(
                    issuerURL: oauthServer.baseURL
                ),
                dataDirectory: tempDir
            ),
            clock: clock
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let client = TestWebSocketClient()
        defer { client.invalidate() }
        let wsURL = URL(string: "ws://127.0.0.1:\(address.port)/chatgpt/v1/responses")!

        // 1. Reactive 401 on Account A -> OAuth refresh succeeds -> retries Account A and succeeds without touching Account B.
        guard case .connected(let conn1) = await client.connect(url: wsURL, headers: [:]) else {
            Issue.record("Expected reactive 401 token refresh to succeed on Account A")
            return
        }
        try await conn1.sendText(#"{"type":"response.create","model":"gpt-5.3-codex"}"#)
        let delta1 = try await conn1.receiveText()
        #expect(delta1.contains("from-A-refreshed"))
        _ = try await conn1.receiveText()
        conn1.close()

        #expect(upstreamA.recordedUpgradeRequests.count == 2)
        #expect(upstreamB.recordedUpgradeRequests.isEmpty)
        #expect(oauthServer.recordedRequests.count == 1)

        // 2. Account A returns 429 with Retry-After: 45 + passive 100% quota -> cools down Account A & fails over to Account B before 101.
        accountAMode.withLock { $0 = .reject429WithRetryAfter }
        guard case .connected(let conn2) = await client.connect(url: wsURL, headers: [:]) else {
            Issue.record("Expected pre-handshake 429 to fail over seamlessly to Account B")
            return
        }
        try await conn2.sendText(#"{"type":"response.create","model":"gpt-5.3-codex"}"#)
        let delta2 = try await conn2.receiveText()
        #expect(delta2.contains("from-B-backup"))
        _ = try await conn2.receiveText()
        conn2.close()

        let healthAfter429 = await gateway.accountHealthSnapshots()
        let acctAHealth = healthAfter429.first(where: { $0.accountID == "acct-a" })
        #expect(acctAHealth?.status == AccountHealthStatus.coolingDown)
        #expect(acctAHealth?.cooldownUntil == clock.now.addingTimeInterval(45))
        let quotasAfter429 = await gateway.chatGPTQuotaSnapshots()
        #expect(quotasAfter429.first(where: { $0.accountID == "acct-a" })?.fiveHourRemainingPercent == 0)

        let historyAfterFailover = try await gateway.queryRequestHistory(limit: 10)
        #expect(historyAfterFailover.first?.accountID == "acct-b")

        // 3. While Account A is cooled down, next connect skips Account A completely.
        let aCountBeforeSkip = upstreamA.recordedUpgradeRequests.count
        guard case .connected(let conn3) = await client.connect(url: wsURL, headers: [:]) else {
            Issue.record("Expected connect while Account A is cooled down to go directly to Account B")
            return
        }
        try await conn3.sendText(#"{"type":"response.create","model":"gpt-5.3-codex"}"#)
        _ = try await conn3.receiveText()
        _ = try await conn3.receiveText()
        conn3.close()
        #expect(upstreamA.recordedUpgradeRequests.count == aCountBeforeSkip)

        // 4. Advance past 45s cooldown -> Account A recovers and serves again.
        clock.advance(by: 46)
        accountAMode.withLock { $0 = .acceptHealthy }
        guard case .connected(let conn4) = await client.connect(url: wsURL, headers: [:]) else {
            Issue.record("Expected Account A to recover after cooldown expires")
            return
        }
        try await conn4.sendText(#"{"type":"response.create","model":"gpt-5.3-codex"}"#)
        let delta4 = try await conn4.receiveText()
        #expect(delta4.contains("from-A-recovered"))
        _ = try await conn4.receiveText()
        conn4.close()
        #expect(upstreamA.recordedUpgradeRequests.count == aCountBeforeSkip + 1)

        // 5. Unrecoverable 401 (refresh fails) on Account A + 429 on Account B -> all accounts cooling down -> returns HTTP 429 with Retry-After, and subsequent attempt skips both upstreams.
        accountAMode.withLock { $0 = .reject401Unrecoverable }
        oauthShouldFail.withLock { $0 = true }
        accountBShouldReject429.withLock { $0 = true }

        let allExhaustedResult = await client.connect(url: wsURL, headers: [:])
        switch allExhaustedResult {
        case .connected(let c):
            c.cancel()
            Issue.record("Expected upgrade to fail when all accounts fail handshake")
        case .rejected(let statusCode, let headers):
            #expect(statusCode == 429)
            let retryAfter = headers.first { (name, _) in name.caseInsensitiveCompare("Retry-After") == .orderedSame }?.1
            #expect(retryAfter != nil)
        }

        let aCountAfterAllFailed = upstreamA.recordedUpgradeRequests.count
        let bCountAfterAllFailed = upstreamB.recordedUpgradeRequests.count
        let cooledShortCircuit = await client.connect(url: wsURL, headers: [:])
        switch cooledShortCircuit {
        case .connected(let c):
            c.cancel()
            Issue.record("Expected upgrade to short-circuit when all accounts are cooling down")
        case .rejected(let statusCode, let headers):
            #expect(statusCode == 429)
            let retryAfter = headers.first { (name, _) in name.caseInsensitiveCompare("Retry-After") == .orderedSame }?.1
            #expect(retryAfter != nil)
        }
        // Neither upstream should be contacted while all accounts are cooling down.
        #expect(upstreamA.recordedUpgradeRequests.count == aCountAfterAllFailed)
        #expect(upstreamB.recordedUpgradeRequests.count == bCountAfterAllFailed)
    }

    @Test("Mid-turn abrupt WebSocket disconnect never fails over to backup account, records error metric, and per-upstream proxy overrides apply to WebSocket")
    func midTurnAbruptDisconnectNeverFailsOverAndProxyOverrideApplies() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_300_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-ws-slice4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let primaryReject400 = OSAllocatedUnfairLock<Bool>(initialState: false)
        let releaseAbruptClose = AsyncGate()

        let primaryUpstream = StubWebSocketServer(
            handshakeHandler: { _ in
                if primaryReject400.withLock({ $0 }) {
                    return .reject(
                        status: .badRequest,
                        headers: [("Content-Type", "application/json")],
                        body: Data(#"{"error":{"message":"invalid beta header"}}"#.utf8)
                    )
                }
                return .accept(handler: { conn in
                    guard await conn.receiveText() != nil else { return }
                    try await conn.sendText(#"{"type":"response.output_text.delta","delta":"partial-chunk"}"#)
                    await releaseAbruptClose.wait()
                    try await conn.closeAbruptly()
                })
            }
        )

        let backupUpstream = StubWebSocketServer(
            handshakeHandler: { _ in
                .accept(handler: { conn in
                    while await conn.receiveText() != nil {
                        try await conn.sendText(#"{"type":"response.completed","response":{"status":"completed"}}"#)
                    }
                })
            }
        )

        try await primaryUpstream.start()
        try await backupUpstream.start()
        defer {
            Task {
                try? await primaryUpstream.stop()
                try? await backupUpstream.stop()
            }
        }

        // Configure a broken base HTTP proxy to prove `.direct` upstream proxy override
        // is honored by UpstreamWebSocketClientPool.
        let brokenProxyBaseConfig = URLSessionConfiguration.ephemeral
        brokenProxyBaseConfig.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 1,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 1,
        ]

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: false,
            defaultProxyMode: .systemDefault,
            upstreamProxyOverrides: [.openAI: .direct],
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-primary",
                    displayName: "OpenAI Primary",
                    baseURL: primaryUpstream.baseURL,
                    models: ["gpt-5.1"]
                ),
                OpenAIAccountConfig(
                    id: "openai-backup",
                    displayName: "OpenAI Backup",
                    baseURL: backupUpstream.baseURL,
                    models: ["gpt-5.1"]
                ),
            ],
            primaryAccountIDs: [.openAI: "openai-primary"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            )
        )
        let credentials = RelayCredentials(
            openAIAPIKeys: [
                "openai-primary": "sk-primary-ws",
                "openai-backup": "sk-backup-ws",
            ]
        )

        let gateway = RelayGateway(
            config: RelayGatewayConfig(persisted: persisted, credentials: credentials, dataDirectory: tempDir),
            clock: clock,
            urlSessionConfiguration: brokenProxyBaseConfig
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let client = TestWebSocketClient()
        defer { client.invalidate() }
        let wsURL = URL(string: "ws://127.0.0.1:\(address.port)/openai/v1/responses")!

        // 1. Mid-turn abrupt disconnect after pushing first delta must NEVER fail over to backup.
        guard case .connected(let conn) = await client.connect(url: wsURL, headers: [:]) else {
            Issue.record("Expected /openai/v1/responses WebSocket connect (with .direct proxy override) to succeed")
            return
        }

        try await conn.sendText(#"{"type":"response.create","model":"gpt-5.1","input":"hello"}"#)
        clock.advance(by: 0.15)
        let firstDelta = try await conn.receiveText()
        #expect(firstDelta.contains("partial-chunk"))

        clock.advance(by: 0.35)
        releaseAbruptClose.open()

        var clientSawDisconnect = false
        do {
            _ = try await conn.receiveText()
        } catch {
            clientSawDisconnect = true
        }
        #expect(clientSawDisconnect)

        // Backup account must NEVER have been contacted.
        #expect(backupUpstream.recordedUpgradeRequests.isEmpty)
        #expect(primaryUpstream.recordedUpgradeRequests.count == 1)

        // Primary account stays healthy (not put into cooldown on mid-stream drop) and in-flight clears.
        let health = await gateway.accountHealthSnapshots()
        #expect(health.first(where: { $0.accountID == "openai-primary" })?.status == AccountHealthStatus.healthy)
        #expect(await gateway.statusSnapshot().inFlightRequests.isEmpty)

        // Failed mid-turn record persisted in SQLite with 502 error summary.
        let history = try await gateway.queryRequestHistory(limit: 10)
        #expect(history.count == 1)
        let failedTurn = history[0]
        #expect(failedTurn.transport == .websocket)
        #expect(failedTurn.accountID == "openai-primary")
        #expect(failedTurn.statusCode == 502)
        #expect(failedTurn.isSuccess == false)
        #expect(failedTurn.errorSummary != nil)
        #expect(failedTurn.ttftMs != nil)

        // 2. Non-retryable 400 handshake error must NOT fail over or cool down primary.
        primaryReject400.withLock { $0 = true }
        let badRequestResult = await client.connect(url: wsURL, headers: [:])
        switch badRequestResult {
        case .connected(let c):
            c.cancel()
            Issue.record("Expected 400 handshake rejection not to upgrade")
        case .rejected(let statusCode, _):
            #expect(statusCode == 400)
        }
        #expect(backupUpstream.recordedUpgradeRequests.isEmpty)
        let healthAfter400 = await gateway.accountHealthSnapshots()
        #expect(healthAfter400.first(where: { $0.accountID == "openai-primary" })?.status == AccountHealthStatus.healthy)
    }

    @Test("Concurrent upstream-initiated WebSocket close frames reliably preserve close code and reason without racing delegate delivery")
    func concurrentUpstreamCloseFramesPreserveCodeAndReason() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_762_400_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-ws-close-race-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let upstream = StubWebSocketServer(
            handshakeHandler: { _ in
                .accept(handler: { conn in
                    if let text = await conn.receiveText() {
                        try await conn.sendText("ack:\(text)")
                        try await conn.sendClose(code: .goingAway, reason: "bye:\(text)")
                    }
                })
            }
        )
        try await upstream.start()
        defer { Task { try? await upstream.stop() } }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: false,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-close-test",
                    displayName: "OpenAI Close Test",
                    baseURL: upstream.baseURL,
                    models: ["gpt-5.1"]
                ),
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            )
        )
        let credentials = RelayCredentials(openAIAPIKeys: ["openai-close-test": "sk-close-test"])
        let gateway = RelayGateway(
            config: RelayGatewayConfig(persisted: persisted, credentials: credentials, dataDirectory: tempDir),
            clock: clock
        )
        let address = try await gateway.start()
        defer { Task { try? await gateway.stop() } }

        let wsURL = URL(string: "ws://127.0.0.1:\(address.port)/openai/v1/responses")!

        try await withThrowingTaskGroup(of: (Int, URLSessionWebSocketTask.CloseCode, String?).self) { group in
            for idx in 0..<12 {
                group.addTask {
                    let client = TestWebSocketClient()
                    defer { client.invalidate() }
                    let result = await client.connect(url: wsURL, headers: [:])
                    guard case .connected(let conn) = result else {
                        Issue.record("Expected connect \(idx) to succeed, got \(result)")
                        return (idx, .abnormalClosure, nil)
                    }
                    try await conn.sendText("req-\(idx)")
                    let ack = try await conn.receiveText()
                    #expect(ack == "ack:req-\(idx)")
                    let closeInfo = await conn.waitForClose()
                    return (idx, closeInfo.code, closeInfo.reason)
                }
            }

            for try await (idx, code, reason) in group {
                #expect(code == .goingAway, "Connection \(idx) expected .goingAway (1001), got \(code.rawValue)")
                #expect(reason == "bye:req-\(idx)", "Connection \(idx) expected reason bye:req-\(idx), got \(String(describing: reason))")
            }
        }
    }
}

final class AsyncGate: @unchecked Sendable {
    private let box = OSAllocatedUnfairLock<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>(
        initialState: (false, [])
    )

    func open() {
        let waiters = box.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard !state.opened else { return [] }
            state.opened = true
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadyOpen = box.withLock { state -> Bool in
                if state.opened { return true }
                state.waiters.append(continuation)
                return false
            }
            if alreadyOpen {
                continuation.resume()
            }
        }
    }
}

// MARK: - Test WebSocket Client Helper

enum TestWebSocketConnectResult: Sendable {
    case connected(TestWebSocketConnection)
    case rejected(statusCode: Int?, headers: [(String, String)])
}

final class TestWebSocketConnection: @unchecked Sendable {
    struct CloseInfo: Sendable {
        let code: URLSessionWebSocketTask.CloseCode
        let reason: String?
    }

    let task: URLSessionWebSocketTask
    let responseHeaders: [(String, String)]
    private let closeBox = OSAllocatedUnfairLock<(info: CloseInfo?, waiters: [CheckedContinuation<CloseInfo, Never>])>(
        initialState: (nil, [])
    )

    init(task: URLSessionWebSocketTask, responseHeaders: [(String, String)]) {
        self.task = task
        self.responseHeaders = responseHeaders
    }

    func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receiveText() async throws -> String {
        let message = try await task.receive()
        switch message {
        case .string(let text):
            return text
        case .data(let data):
            return String(decoding: data, as: UTF8.self)
        @unknown default:
            return ""
        }
    }

    func close(code: URLSessionWebSocketTask.CloseCode = .normalClosure, reason: String? = nil) {
        task.cancel(with: code, reason: reason.map { Data($0.utf8) })
    }

    func cancel() {
        task.cancel(with: .goingAway, reason: nil)
    }

    func waitForClose() async -> CloseInfo {
        // Trigger a receive so URLSession processes incoming close frame if idle.
        Task {
            _ = try? await task.receive()
        }
        return await withCheckedContinuation { continuation in
            let existing = closeBox.withLock { state -> CloseInfo? in
                if let info = state.info {
                    return info
                }
                state.waiters.append(continuation)
                return nil
            }
            if let existing {
                continuation.resume(returning: existing)
            }
        }
    }

    fileprivate func markClosed(code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let decodedReason = reason.flatMap { $0.isEmpty ? nil : String(decoding: $0, as: UTF8.self) }
        let info = CloseInfo(code: code, reason: decodedReason)
        let waiters = closeBox.withLock { state -> [CheckedContinuation<CloseInfo, Never>] in
            guard state.info == nil else { return [] }
            state.info = info
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        for waiter in waiters {
            waiter.resume(returning: info)
        }
    }
}

final class TestWebSocketClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private struct PendingConnect {
        let continuation: CheckedContinuation<TestWebSocketConnectResult, Never>
        var openedConnection: TestWebSocketConnection?
    }

    private var session: URLSession!
    private let stateBox = OSAllocatedUnfairLock<(
        pending: [Int: CheckedContinuation<TestWebSocketConnectResult, Never>],
        connections: [Int: TestWebSocketConnection]
    )>(initialState: ([:], [:]))

    override init() {
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
    }

    func connect(url: URL, headers: [String: String]) async -> TestWebSocketConnectResult {
        var request = URLRequest(url: url)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024

        return await withCheckedContinuation { continuation in
            stateBox.withLock { $0.pending[task.taskIdentifier] = continuation }
            task.resume()
        }
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let headers: [(String, String)] = (webSocketTask.response as? HTTPURLResponse)?.allHeaderFields.map {
            (String(describing: $0.key), String(describing: $0.value))
        } ?? []
        let connection = TestWebSocketConnection(task: webSocketTask, responseHeaders: headers)
        let continuation = stateBox.withLock { state -> CheckedContinuation<TestWebSocketConnectResult, Never>? in
            state.connections[webSocketTask.taskIdentifier] = connection
            return state.pending.removeValue(forKey: webSocketTask.taskIdentifier)
        }
        continuation?.resume(returning: .connected(connection))
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let connection = stateBox.withLock { $0.connections[webSocketTask.taskIdentifier] }
        connection?.markClosed(code: closeCode, reason: reason)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (pending, connection) = stateBox.withLock { state -> (CheckedContinuation<TestWebSocketConnectResult, Never>?, TestWebSocketConnection?) in
            (
                state.pending.removeValue(forKey: task.taskIdentifier),
                state.connections.removeValue(forKey: task.taskIdentifier)
            )
        }
        if let pending {
            let httpResp = task.response as? HTTPURLResponse
            let headers = httpResp?.allHeaderFields.map {
                (String(describing: $0.key), String(describing: $0.value))
            } ?? []
            pending.resume(returning: .rejected(statusCode: httpResp?.statusCode, headers: headers))
        }
        if let connection {
            connection.markClosed(code: .abnormalClosure, reason: nil)
        }
    }
}
