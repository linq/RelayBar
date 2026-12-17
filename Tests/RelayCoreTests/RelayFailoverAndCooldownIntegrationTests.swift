import Foundation
import Testing
import RelayCore

@Suite("RelayFailoverAndCooldown Integration")
struct RelayFailoverAndCooldownIntegrationTests {
    @Test("Pre-first-byte 429 puts primary account in Retry-After cooldown, fails over to next same-provider account, records actual serving account, and recovers after cooldown expires")
    func preFirstByte429FailoverCooldownAndRecovery() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))
        let primaryFailBox = LockedFlag(true)

        let primaryStub = StubHTTPServer { _, writer in
            if primaryFailBox.value {
                try await writer.send(
                    status: .tooManyRequests,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("Retry-After", "90"),
                    ],
                    body: Data("{\"error\":{\"message\":\"Primary account rate limited\"}}".utf8)
                )
            } else {
                clock.advance(by: 0.25)
                let reply = """
                {"id":"cmpl-primary-ok","object":"chat.completion","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"served-by-primary"},"finish_reason":"stop"}],"usage":{"prompt_tokens":15,"completion_tokens":7}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(reply.utf8)
                )
            }
        }

        let backupStub = StubHTTPServer { _, writer in
            clock.advance(by: 0.30)
            let reply = """
            {"id":"cmpl-backup-ok","object":"chat.completion","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"served-by-backup"},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":10}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(reply.utf8)
            )
        }

        try await primaryStub.start()
        try await backupStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-failover-s1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                openAIAccounts: [
                    OpenAIAccountConfig(id: "oa-backup", displayName: "Backup", baseURL: backupStub.baseURL, models: ["gpt-4o"]),
                    OpenAIAccountConfig(id: "oa-primary", displayName: "Primary", baseURL: primaryStub.baseURL, models: ["gpt-4o"]),
                ],
                primaryAccountIDs: [.openAI: "oa-primary"]
            ),
            credentials: RelayCredentials(
                openAIAPIKeys: [
                    "oa-primary": "sk-primary-key",
                    "oa-backup": "sk-backup-key",
                ]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let chatURL = address.baseURL.appendingPathComponent("v1/chat/completions")

            func makeChatRequest() -> URLRequest {
                var req = URLRequest(url: chatURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data("""
                {"model":"gpt-4o","messages":[{"role":"user","content":"hello"}]}
                """.utf8)
                return req
            }

            // 1. Primary returns 429 with Retry-After: 90 -> fails over seamlessly to backup.
            let t0 = clock.now
            let (data1, resp1) = try await client.data(for: makeChatRequest())
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data1, encoding: .utf8)?.contains("served-by-backup") == true)
            #expect(primaryStub.recordedRequests.count == 1)
            #expect(primaryStub.recordedRequests[0].headerValue("Authorization") == "Bearer sk-primary-key")
            #expect(backupStub.recordedRequests.count == 1)
            #expect(backupStub.recordedRequests[0].headerValue("Authorization") == "Bearer sk-backup-key")

            // Verify metric records ONLY the final serving account (oa-backup) and 200 status.
            let historyAfter1 = try await gateway.queryRequestHistory(limit: 10)
            #expect(historyAfter1.count == 1)
            #expect(historyAfter1[0].accountID == "oa-backup")
            #expect(historyAfter1[0].statusCode == 200)
            #expect(historyAfter1[0].inputTokens == 20)
            #expect(historyAfter1[0].outputTokens == 10)
            #expect(historyAfter1[0].errorSummary == nil)

            // Verify account health reflects oa-primary cooling down for 90s and oa-backup healthy.
            let status1 = await gateway.statusSnapshot()
            let primaryHealth1 = try #require(status1.accountHealth.first { $0.accountID == "oa-primary" })
            #expect(primaryHealth1.upstreamType == .openAI)
            #expect(primaryHealth1.isPrimary == true)
            #expect(primaryHealth1.status == .coolingDown)
            #expect(primaryHealth1.cooldownUntil == t0.addingTimeInterval(90))
            #expect(primaryHealth1.lastFailureStatusCode == 429)

            let backupHealth1 = try #require(status1.accountHealth.first { $0.accountID == "oa-backup" })
            #expect(backupHealth1.isPrimary == false)
            #expect(backupHealth1.status == .healthy)
            #expect(backupHealth1.cooldownUntil == nil)

            // 2. While oa-primary is still in cooldown (+30s), next request skips oa-primary entirely.
            clock.advance(by: 30)
            let (data2, resp2) = try await client.data(for: makeChatRequest())
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data2, encoding: .utf8)?.contains("served-by-backup") == true)
            #expect(primaryStub.recordedRequests.count == 1)
            #expect(backupStub.recordedRequests.count == 2)

            // 3. Advance clock past 90s cooldown -> oa-primary recovers and serves the next request.
            primaryFailBox.set(false)
            clock.advance(by: 60)

            let healthRecovered = await gateway.accountHealthSnapshots()
            let primaryHealth2 = try #require(healthRecovered.first { $0.accountID == "oa-primary" })
            #expect(primaryHealth2.status == .healthy)
            #expect(primaryHealth2.cooldownUntil == nil)

            let (data3, resp3) = try await client.data(for: makeChatRequest())
            #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data3, encoding: .utf8)?.contains("served-by-primary") == true)
            #expect(primaryStub.recordedRequests.count == 2)
            #expect(backupStub.recordedRequests.count == 2)

            let historyAfter3 = try await gateway.queryRequestHistory(limit: 10)
            #expect(historyAfter3.count == 3)
            #expect(historyAfter3[0].accountID == "oa-primary")
            #expect(historyAfter3[0].statusCode == 200)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await primaryStub.stop()
            try? await backupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await primaryStub.stop()
            try? await backupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("Pre-first-byte 401 defaults to 60s cooldown, explicit quota exhaustion honors reset header, and non-retryable 400 does not trigger failover or cooldown")
    func preFirstByte401DefaultCooldownQuotaExhaustionResetAndNonRetryable400() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_100_000))
        let modeBox = LockedString("invalid_400")

        let blPrimaryStub = StubHTTPServer { _, writer in
            switch modeBox.value {
            case "invalid_400":
                try await writer.send(
                    status: .badRequest,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"max_tokens must be positive\"}}".utf8)
                )
            case "quota_403":
                let resetAt = Int(clock.now.addingTimeInterval(180).timeIntervalSince1970)
                try await writer.send(
                    status: .forbidden,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("x-codex-primary-reset-at", "\(resetAt)"),
                    ],
                    body: Data("{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"You exceeded your current quota\"}}".utf8)
                )
            case "auth_401":
                try await writer.send(
                    status: .unauthorized,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"type\":\"authentication_error\",\"message\":\"Invalid API key\"}}".utf8)
                )
            default:
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"id\":\"msg_primary\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"qwen3-coder-plus\",\"content\":[{\"type\":\"text\",\"text\":\"from-bl-1\"}],\"usage\":{\"input_tokens\":10,\"output_tokens\":4}}".utf8)
                )
            }
        }

        let blBackupStub = StubHTTPServer { _, writer in
            try await writer.writeHead(
                status: .ok,
                headers: [("Content-Type", "text/event-stream")]
            )
            clock.advance(by: 0.10)
            try await writer.writeChunk("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_backup\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"qwen3-coder-plus\",\"usage\":{\"input_tokens\":50,\"output_tokens\":1}}}\n\n")
            try await writer.writeChunk("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"from-bl-2\"}}\n\n")
            clock.advance(by: 0.40)
            try await writer.writeChunk("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":20}}\n\n")
            try await writer.writeChunk("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")
            try await writer.finish()
        }

        try await blPrimaryStub.start()
        try await blBackupStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-failover-s2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                bailianAccounts: [
                    BailianAccountConfig(
                        id: "bl-1",
                        displayName: "Bailian 1",
                        customAnthropicBaseURL: blPrimaryStub.baseURL.appendingPathComponent("apps/anthropic"),
                        models: ["qwen3-coder-plus"]
                    ),
                    BailianAccountConfig(
                        id: "bl-2",
                        displayName: "Bailian 2",
                        customAnthropicBaseURL: blBackupStub.baseURL.appendingPathComponent("apps/anthropic"),
                        models: ["qwen3-coder-plus"]
                    ),
                ],
                primaryAccountIDs: [.bailian: "bl-1"]
            ),
            credentials: RelayCredentials(
                bailianAPIKeys: [
                    "bl-1": "sk-bl-1",
                    "bl-2": "sk-bl-2",
                ]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let messagesURL = address.baseURL.appendingPathComponent("v1/messages")

            func makeAnthropicRequest(stream: Bool = true) -> URLRequest {
                var req = URLRequest(url: messagesURL)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                req.httpBody = Data("""
                {"model":"qwen3-coder-plus","max_tokens":128,"stream":\(stream),"messages":[{"role":"user","content":"hi"}]}
                """.utf8)
                return req
            }

            // 1. Non-retryable 400 invalid_request_error -> returned directly, NO failover, NO cooldown.
            let (data400, resp400) = try await client.data(for: makeAnthropicRequest(stream: false))
            #expect((resp400 as? HTTPURLResponse)?.statusCode == 400)
            #expect(String(data: data400, encoding: .utf8)?.contains("max_tokens must be positive") == true)
            #expect(blPrimaryStub.recordedRequests.count == 1)
            #expect(blBackupStub.recordedRequests.isEmpty)

            let healthAfter400 = await gateway.accountHealthSnapshots()
            #expect(healthAfter400.first { $0.accountID == "bl-1" }?.status == .healthy)

            // 2. Explicit quota exhaustion (403 insufficient_quota + x-codex-primary-reset-at = +180s) -> fails over to bl-2 streaming SSE.
            modeBox.set("quota_403")
            let tQuota = clock.now
            let (dataQuota, respQuota) = try await client.data(for: makeAnthropicRequest(stream: true))
            #expect((respQuota as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: dataQuota, encoding: .utf8)?.contains("from-bl-2") == true)
            #expect(blPrimaryStub.recordedRequests.count == 2)
            #expect(blBackupStub.recordedRequests.count == 1)

            let healthAfterQuota = await gateway.accountHealthSnapshots()
            let bl1Quota = try #require(healthAfterQuota.first { $0.accountID == "bl-1" })
            #expect(bl1Quota.status == .coolingDown)
            #expect(bl1Quota.cooldownUntil == tQuota.addingTimeInterval(180))
            #expect(bl1Quota.cooldownReason == "quota_exhausted")

            // Advance 180s so bl-1 recovers, then test 401 without Retry-After -> default 60s cooldown.
            clock.advance(by: 180)
            modeBox.set("auth_401")
            let tAuth = clock.now
            let (data401, resp401) = try await client.data(for: makeAnthropicRequest(stream: true))
            #expect((resp401 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data401, encoding: .utf8)?.contains("from-bl-2") == true)
            #expect(blPrimaryStub.recordedRequests.count == 3)
            #expect(blBackupStub.recordedRequests.count == 2)

            let healthAfter401 = await gateway.accountHealthSnapshots()
            let bl1Auth = try #require(healthAfter401.first { $0.accountID == "bl-1" })
            #expect(bl1Auth.status == .coolingDown)
            #expect(bl1Auth.cooldownUntil == tAuth.addingTimeInterval(60))
            #expect(bl1Auth.cooldownReason == "unauthorized")
            #expect(bl1Auth.lastFailureStatusCode == 401)

            // Verify most recent metric recorded bl-2 as the serving account with streaming usage.
            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history[0].accountID == "bl-2")
            #expect(history[0].statusCode == 200)
            #expect(history[0].inputTokens == 50)
            #expect(history[0].outputTokens == 20)

            // Advance 60s -> bl-1 recovers automatically.
            clock.advance(by: 60)
            modeBox.set("ok")
            let (dataOk, respOk) = try await client.data(for: makeAnthropicRequest(stream: false))
            #expect((respOk as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: dataOk, encoding: .utf8)?.contains("from-bl-1") == true)
            #expect(blPrimaryStub.recordedRequests.count == 4)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await blPrimaryStub.stop()
            try? await blBackupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await blPrimaryStub.stop()
            try? await blBackupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("When all same-provider accounts fail or are cooling down, gateway returns last upstream error, skips cooled upstreams, records sanitized metrics, and recovers once earliest cooldown expires")
    func allAccountsExhaustedAndAllCoolingDownReturnsLastErrorAndRecovers() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_200_000))
        let oa1Failing = LockedFlag(true)
        let leakedKey = "sk-backup-leaked-secret-98765"

        let oa1Stub = StubHTTPServer { _, writer in
            if oa1Failing.value {
                try await writer.send(
                    status: .tooManyRequests,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("Retry-After", "45"),
                    ],
                    body: Data("{\"error\":{\"message\":\"oa-1 rate limited\"}}".utf8)
                )
            } else {
                let reply = """
                {"id":"cmpl-oa1-recovered","object":"chat.completion","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"oa-1-back-online"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":6}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(reply.utf8)
                )
            }
        }

        let oa2Stub = StubHTTPServer { _, writer in
            try await writer.send(
                status: .unauthorized,
                headers: [("Content-Type", "application/json")],
                body: Data("{\"error\":{\"message\":\"oa-2 invalid api key \(leakedKey)\"}}".utf8)
            )
        }

        try await oa1Stub.start()
        try await oa2Stub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-failover-s3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                openAIAccounts: [
                    OpenAIAccountConfig(id: "oa-1", baseURL: oa1Stub.baseURL, models: ["gpt-4o"]),
                    OpenAIAccountConfig(id: "oa-2", baseURL: oa2Stub.baseURL, models: ["gpt-4o"]),
                ],
                primaryAccountIDs: [.openAI: "oa-1"]
            ),
            credentials: RelayCredentials(
                openAIAPIKeys: [
                    "oa-1": "sk-oa-1",
                    "oa-2": leakedKey,
                ]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let url = address.baseURL.appendingPathComponent("v1/chat/completions")

            func makeRequest() -> URLRequest {
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data("""
                {"model":"gpt-4o","messages":[{"role":"user","content":"test"}]}
                """.utf8)
                return req
            }

            // 1. All candidates fail during request 1: oa-1 (429, 45s) -> oa-2 (401, default 60s).
            // Client receives oa-2's 401 response (the last upstream error).
            let (data1, resp1) = try await client.data(for: makeRequest())
            let http1 = try #require(resp1 as? HTTPURLResponse)
            #expect(http1.statusCode == 401)
            #expect(String(data: data1, encoding: .utf8)?.contains("oa-2 invalid api key") == true)
            #expect(oa1Stub.recordedRequests.count == 1)
            #expect(oa2Stub.recordedRequests.count == 1)

            let history1 = try await gateway.queryRequestHistory(limit: 10)
            #expect(history1.count == 1)
            #expect(history1[0].accountID == "oa-2")
            #expect(history1[0].statusCode == 401)
            #expect(history1[0].isSuccess == false)
            let summary1 = try #require(history1[0].errorSummary)
            #expect(!summary1.contains(leakedKey))
            #expect(summary1.contains("[REDACTED]"))

            // 2. At t + 10s, BOTH accounts are still in cooldown:
            // Gateway must NOT hit either upstream and must immediately return the last upstream error (401) + Retry-After: 35.
            clock.advance(by: 10)
            let (data2, resp2) = try await client.data(for: makeRequest())
            let http2 = try #require(resp2 as? HTTPURLResponse)
            #expect(http2.statusCode == 401)
            #expect(http2.value(forHTTPHeaderField: "Retry-After") == "35")
            #expect(String(data: data2, encoding: .utf8)?.contains("oa-2 invalid api key") == true)
            #expect(oa1Stub.recordedRequests.count == 1)
            #expect(oa2Stub.recordedRequests.count == 1)

            let history2 = try await gateway.queryRequestHistory(limit: 10)
            #expect(history2.count == 2)
            #expect(history2[0].statusCode == 401)
            #expect(history2[0].accountID == "oa-2")
            #expect(history2[0].errorSummary?.contains(leakedKey) == false)

            // 3. Advance +35s (total 45s): oa-1 cooldown expires while oa-2 still has 15s left -> oa-1 serves request 3!
            oa1Failing.set(false)
            clock.advance(by: 35)
            let (data3, resp3) = try await client.data(for: makeRequest())
            #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data3, encoding: .utf8)?.contains("oa-1-back-online") == true)
            #expect(oa1Stub.recordedRequests.count == 2)
            #expect(oa2Stub.recordedRequests.count == 1)

            let health3 = await gateway.accountHealthSnapshots()
            #expect(health3.first { $0.accountID == "oa-1" }?.status == .healthy)
            #expect(health3.first { $0.accountID == "oa-2" }?.status == .coolingDown)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await oa1Stub.stop()
            try? await oa2Stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await oa1Stub.stop()
            try? await oa2Stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("Mid-stream disconnect after first byte never fails over to backup account, and dynamic setPrimaryAccount updates dispatch order")
    func midStreamDisconnectNeverFailsOverAndDynamicPrimarySwitch() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_300_000))
        let (dropStreamSignal, dropContinuation) = AsyncStream<Void>.makeStream()

        let primaryMode = LockedString("drop")

        let primaryStub = StubHTTPServer { _, writer in
            try await writer.writeHead(
                status: .ok,
                headers: [
                    ("Content-Type", "text/event-stream"),
                    ("Transfer-Encoding", "chunked"),
                ]
            )
            clock.advance(by: 0.10)
            if primaryMode.value == "drop" {
                try await writer.writeChunk("data: {\"id\":\"cmpl-mid\",\"choices\":[{\"delta\":{\"content\":\"Partial-chunk\"}}]}\n\n")

                // Wait until client confirms receiving the first chunk, then drop TCP connection abruptly mid-stream.
                for await _ in dropStreamSignal {
                    break
                }
                try await writer.closeAbruptly()
            } else {
                try await writer.writeChunk("data: {\"id\":\"cmpl-sse-err\",\"choices\":[{\"delta\":{\"content\":\"First-token\"}}]}\n\n")
                clock.advance(by: 0.15)
                try await writer.writeChunk("event: error\ndata: {\"type\":\"error\",\"error\":{\"message\":\"Mid-stream upstream overloaded\"}}\n\n")
                try await writer.finish()
            }
        }

        let backupStub = StubHTTPServer { _, writer in
            let reply = """
            {"id":"cmpl-backup","object":"chat.completion","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"served-by-new-primary"},"finish_reason":"stop"}],"usage":{"prompt_tokens":11,"completion_tokens":5}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(reply.utf8)
            )
        }

        try await primaryStub.start()
        try await backupStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-failover-s4-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                openAIAccounts: [
                    OpenAIAccountConfig(id: "oa-primary", baseURL: primaryStub.baseURL, models: ["gpt-4o"]),
                    OpenAIAccountConfig(id: "oa-backup", baseURL: backupStub.baseURL, models: ["gpt-4o"]),
                ],
                primaryAccountIDs: [.openAI: "oa-primary"]
            ),
            credentials: RelayCredentials(
                openAIAPIKeys: [
                    "oa-primary": "sk-oa-primary",
                    "oa-backup": "sk-oa-backup",
                ]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let url = address.baseURL.appendingPathComponent("v1/chat/completions")

            // 1. Streaming request: receives first SSE chunk from oa-primary, then upstream drops connection abruptly.
            var streamReq = URLRequest(url: url)
            streamReq.httpMethod = "POST"
            streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            streamReq.httpBody = Data("""
            {"model":"gpt-4o","stream":true,"messages":[{"role":"user","content":"stream me"}]}
            """.utf8)

            let (bytes, response) = try await client.bytes(for: streamReq)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)

            var receivedLines: [String] = []
            var sawStreamError = false
            do {
                for try await line in bytes.lines {
                    receivedLines.append(line)
                    if line.contains("Partial-chunk") {
                        clock.advance(by: 0.20)
                        dropContinuation.yield()
                        dropContinuation.finish()
                    }
                }
            } catch {
                sawStreamError = true
            }

            #expect(receivedLines.contains { $0.contains("Partial-chunk") })
            #expect(!receivedLines.contains { $0.contains("served-by-new-primary") })
            // URLSession throws on abrupt mid-stream EOF for chunked HTTP/1.1 streams.
            #expect(sawStreamError == true)

            // STRICT: backup account must NEVER have been called!
            #expect(primaryStub.recordedRequests.count == 1)
            #expect(backupStub.recordedRequests.isEmpty)

            // Wait briefly if needed for gateway to finish recording the mid-stream failure.
            var midStreamRecord: RequestMetricRecord?
            for _ in 0..<20 {
                let history = try await gateway.queryRequestHistory(limit: 10)
                if let first = history.first {
                    midStreamRecord = first
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let failedMetric = try #require(midStreamRecord)
            #expect(failedMetric.accountID == "oa-primary")
            #expect(failedMetric.isSuccess == false)
            #expect(failedMetric.errorSummary != nil)

            // Mid-stream transport failure must NOT put oa-primary into cooldown.
            let healthAfterDrop = await gateway.accountHealthSnapshots()
            #expect(healthAfterDrop.first { $0.accountID == "oa-primary" }?.status == .healthy)

            // 1b. Mid-stream SSE error event after first chunk also NEVER fails over and records failure status.
            primaryMode.set("sse_error")
            let (sseErrData, sseErrResp) = try await client.data(for: streamReq)
            #expect((sseErrResp as? HTTPURLResponse)?.statusCode == 200)
            let sseErrBody = String(data: sseErrData, encoding: .utf8) ?? ""
            #expect(sseErrBody.contains("First-token"))
            #expect(sseErrBody.contains("Mid-stream upstream overloaded"))
            #expect(primaryStub.recordedRequests.count == 2)
            #expect(backupStub.recordedRequests.isEmpty)

            let historyAfterSSEErr = try await gateway.queryRequestHistory(limit: 10)
            #expect(historyAfterSSEErr.count == 2)
            #expect(historyAfterSSEErr[0].accountID == "oa-primary")
            #expect(historyAfterSSEErr[0].isSuccess == false)
            #expect(historyAfterSSEErr[0].errorSummary == "Mid-stream upstream overloaded")

            // 2. Dynamically switch primary account to oa-backup and verify both status JSON & routing order.
            await gateway.setPrimaryAccount("oa-backup", for: .openAI)

            let statusURL = address.baseURL.appendingPathComponent("relay/status")
            let (statusData, statusResp) = try await client.data(from: statusURL)
            #expect((statusResp as? HTTPURLResponse)?.statusCode == 200)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decodedStatus = try decoder.decode(RelayStatusSnapshot.self, from: statusData)
            #expect(decodedStatus.accountHealth.first { $0.accountID == "oa-backup" }?.isPrimary == true)
            #expect(decodedStatus.accountHealth.first { $0.accountID == "oa-primary" }?.isPrimary == false)

            var normalReq = URLRequest(url: url)
            normalReq.httpMethod = "POST"
            normalReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            normalReq.httpBody = Data("""
            {"model":"gpt-4o","messages":[{"role":"user","content":"who is primary"}]}
            """.utf8)
            let (data2, resp2) = try await client.data(for: normalReq)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: data2, encoding: .utf8)?.contains("served-by-new-primary") == true)
            #expect(primaryStub.recordedRequests.count == 2)
            #expect(backupStub.recordedRequests.count == 1)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await primaryStub.stop()
            try? await backupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await primaryStub.stop()
            try? await backupStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }
}

private final class LockedString: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String

    init(_ initial: String) {
        self._value = initial
    }

    var value: String {
        lock.withLock { _value }
    }

    func set(_ newValue: String) {
        lock.withLock { _value = newValue }
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool

    init(_ initial: Bool) {
        self._value = initial
    }

    var value: Bool {
        lock.withLock { _value }
    }

    func set(_ newValue: Bool) {
        lock.withLock { _value = newValue }
    }
}
