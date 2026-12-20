import Foundation
import SQLite3
import Testing
import RelayCore

@Suite("RelayMetricsAndSQLite Integration")
struct RelayMetricsAndSQLiteIntegrationTests {
    @Test("Streaming Chat Completions auto-injects stream_options.include_usage without overwriting explicit client choice")
    func streamingChatCompletionsInjectsStreamOptionsIncludeUsage() async throws {
        try await TestGatewayEnvironment.withEnvironment(
            upstreamHandler: { _, writer in
                try await writer.writeHead(
                    status: .ok,
                    headers: [("Content-Type", "text/event-stream")]
                )
                try await writer.writeChunk("data: [DONE]\n\n")
                try await writer.finish()
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            // Case 1: stream=true with no stream_options -> auto-inject stream_options.include_usage = true
            var req1 = URLRequest(url: url)
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"messages":[{"role":"user","content":"hello"}]}
            """.utf8)
            let (_, resp1) = try await env.clientSession.data(for: req1)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)

            // Case 2: stream=true with stream_options lacking include_usage -> preserve existing keys and add include_usage = true
            var req2 = URLRequest(url: url)
            req2.httpMethod = "POST"
            req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req2.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"stream_options":{"custom_flag":true},"messages":[{"role":"user","content":"hi"}]}
            """.utf8)
            let (_, resp2) = try await env.clientSession.data(for: req2)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)

            // Case 3: stream=true with explicit include_usage=false -> preserve client choice
            var req3 = URLRequest(url: url)
            req3.httpMethod = "POST"
            req3.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req3.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"stream_options":{"include_usage":false},"messages":[{"role":"user","content":"yo"}]}
            """.utf8)
            let (_, resp3) = try await env.clientSession.data(for: req3)
            #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)

            let recorded = env.stubUpstream.recordedRequests
            #expect(recorded.count == 3)

            let body1 = try #require(JSONSerialization.jsonObject(with: recorded[0].body) as? [String: Any])
            let opts1 = try #require(body1["stream_options"] as? [String: Any])
            #expect(opts1["include_usage"] as? Bool == true)

            let body2 = try #require(JSONSerialization.jsonObject(with: recorded[1].body) as? [String: Any])
            let opts2 = try #require(body2["stream_options"] as? [String: Any])
            #expect(opts2["include_usage"] as? Bool == true)
            #expect(opts2["custom_flag"] as? Bool == true)

            let body3 = try #require(JSONSerialization.jsonObject(with: recorded[2].body) as? [String: Any])
            let opts3 = try #require(body3["stream_options"] as? [String: Any])
            #expect(opts3["include_usage"] as? Bool == false)
        }
    }

    @Test("Streaming request computes TTFT from first content/reasoning delta, tok/s, in-flight visibility, and status endpoint")
    func streamingMetricsAndStatusSnapshot() async throws {
        let (releaseSecondPhase, releaseContinuation) = AsyncStream<Void>.makeStream()
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        try await TestGatewayEnvironment.withEnvironment(
            localBearerToken: "status-secret",
            clock: clock,
            upstreamHandler: { _, writer in
                try await writer.writeHead(
                    status: .ok,
                    headers: [("Content-Type", "text/event-stream")]
                )
                // Role-only and empty-content chunks must not trigger TTFT.
                clock.advance(by: 0.10)
                try await writer.writeChunk("data: {\"id\":\"cmpl-1\",\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n")
                try await writer.writeChunk("data: {\"id\":\"cmpl-1\",\"choices\":[{\"delta\":{\"content\":\"\"}}]}\n\n")

                // Advance to t = +0.25s and emit first effective reasoning text delta -> triggers TTFT = 250ms.
                clock.advance(by: 0.15)
                try await writer.writeChunk("data: {\"id\":\"cmpl-1\",\"model\":\"gpt-4o-mini-2026\",\"choices\":[{\"delta\":{\"reasoning_content\":\"Thinking...\"}}]}\n\n")

                for await _ in releaseSecondPhase {
                    break
                }

                // Client advanced clock by 2.0s before releasing; now emit content + final usage chunk.
                try await writer.writeChunk("data: {\"id\":\"cmpl-1\",\"model\":\"gpt-4o-mini-2026\",\"choices\":[{\"delta\":{\"content\":\"Answer\"}}]}\n\n")
                try await writer.writeChunk("data: {\"id\":\"cmpl-1\",\"model\":\"gpt-4o-mini-2026\",\"choices\":[],\"usage\":{\"prompt_tokens\":120,\"completion_tokens\":100,\"prompt_tokens_details\":{\"cached_tokens\":40}}}\n\n")
                try await writer.writeChunk("data: [DONE]\n\n")
                try await writer.finish()
            }
        ) { env in
            // Verify GET /relay/status requires local Bearer token when enabled.
            let statusURL = env.address.baseURL.appendingPathComponent("relay/status")
            let (_, unauthResp) = try await env.clientSession.data(from: statusURL)
            #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

            let chatURL = env.address.baseURL.appendingPathComponent("v1/chat/completions")
            var request = URLRequest(url: chatURL)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer status-secret", forHTTPHeaderField: "Authorization")
            request.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"messages":[{"role":"user","content":"solve this"}]}
            """.utf8)

            let (bytes, response) = try await env.clientSession.bytes(for: request)
            #expect((response as? HTTPURLResponse)?.statusCode == 200)

            var observedInFlight = false
            for try await line in bytes.lines {
                if !observedInFlight && line.contains("Thinking...") {
                    observedInFlight = true
                    let midSnapshot = await env.gateway.statusSnapshot()
                    #expect(midSnapshot.isRunning == true)
                    #expect(midSnapshot.inFlightRequests.count == 1)
                    #expect(midSnapshot.inFlightRequests[0].requestedModel == "gpt-4o-mini")
                    #expect(midSnapshot.inFlightRequests[0].isStreaming == true)

                    // Advance clock by 2.0s for generation window (total 2.25s) and release stream completion.
                    env.clock.advance(by: 2.0)
                    releaseContinuation.yield()
                    releaseContinuation.finish()
                }
            }

            #expect(observedInFlight == true)

            let snapshot = await env.gateway.statusSnapshot()
            #expect(snapshot.inFlightRequests.isEmpty)
            #expect(snapshot.recentRequests.count == 1)

            let metric = try #require(snapshot.recentRequests.first)
            #expect(metric.protocolKind == .openAIChatCompletions)
            #expect(metric.transport == .http)
            #expect(metric.isStreaming == true)
            #expect(metric.upstreamType == .openAI)
            #expect(metric.requestedModel == "gpt-4o-mini")
            #expect(metric.mappedModel == "gpt-4o-mini-2026")
            #expect(metric.statusCode == 200)
            #expect(metric.inputTokens == 120)
            #expect(metric.outputTokens == 100)
            #expect(metric.cachedTokens == 40)
            #expect(abs((metric.ttftMs ?? -1) - 250.0) < 0.01)
            #expect(abs(metric.durationMs - 2250.0) < 0.01)
            #expect(abs((metric.tokensPerSecond ?? -1) - 50.0) < 0.01)
            #expect(metric.tokensPerSecondBasis == .generationWindow)
            #expect(metric.errorSummary == nil)

            #expect(snapshot.todaySummary.requestCount == 1)
            #expect(snapshot.todaySummary.successCount == 1)
            #expect(snapshot.todaySummary.errorCount == 0)
            #expect(snapshot.todaySummary.inputTokens == 120)
            #expect(snapshot.todaySummary.outputTokens == 100)
            #expect(snapshot.todaySummary.cachedTokens == 40)
            #expect(abs((snapshot.todaySummary.averageTTFTMs ?? -1) - 250.0) < 0.01)
            #expect(abs((snapshot.todaySummary.averageTokensPerSecond ?? -1) - 50.0) < 0.01)

            // Verify GET /relay/status exposes the same snapshot over HTTP JSON.
            var statusReq = URLRequest(url: statusURL)
            statusReq.setValue("Bearer status-secret", forHTTPHeaderField: "Authorization")
            let (statusData, statusResp) = try await env.clientSession.data(for: statusReq)
            #expect((statusResp as? HTTPURLResponse)?.statusCode == 200)

            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let httpSnapshot = try decoder.decode(RelayStatusSnapshot.self, from: statusData)
            #expect(httpSnapshot.isRunning == true)
            #expect(httpSnapshot.port == env.address.port)
            #expect(httpSnapshot.inFlightRequests.isEmpty)
            #expect(httpSnapshot.recentRequests.count == 1)
            #expect(httpSnapshot.recentRequests[0].inputTokens == 120)
            #expect(httpSnapshot.todaySummary.outputTokens == 100)
        }
    }

    @Test("Non-streaming request omits TTFT and streaming request without usage records nil tokens without estimation")
    func nonStreamingNoTTFTAndMissingUsageDegradesToNil() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        try await TestGatewayEnvironment.withEnvironment(
            clock: clock,
            upstreamHandler: { recorded, writer in
                let json = (try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]) ?? [:]
                let isStream = (json["stream"] as? Bool) ?? false

                if !isStream {
                    clock.advance(by: 0.50)
                    let reply = """
                    {"id":"cmpl-nonstream","model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"Done"},"finish_reason":"stop"}],"usage":{"prompt_tokens":30,"completion_tokens":15,"prompt_tokens_details":{"cached_tokens":10}}}
                    """
                    try await writer.send(
                        status: .ok,
                        headers: [("Content-Type", "application/json")],
                        body: Data(reply.utf8)
                    )
                } else {
                    try await writer.writeHead(
                        status: .ok,
                        headers: [("Content-Type", "text/event-stream")]
                    )
                    clock.advance(by: 0.30)
                    try await writer.writeChunk("data: {\"id\":\"cmpl-nousage\",\"choices\":[{\"delta\":{\"content\":\"This is long text that must never be estimated into token counts.\"}}]}\n\n")
                    clock.advance(by: 0.70)
                    try await writer.writeChunk("data: [DONE]\n\n")
                    try await writer.finish()
                }
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            // 1. Non-streaming request
            var nonStreamReq = URLRequest(url: url)
            nonStreamReq.httpMethod = "POST"
            nonStreamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            nonStreamReq.httpBody = Data("""
            {"model":"gpt-4o-mini","messages":[{"role":"user","content":"ping"}]}
            """.utf8)
            let (_, resp1) = try await env.clientSession.data(for: nonStreamReq)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)

            // 2. Streaming request with no usage in upstream SSE
            var streamReq = URLRequest(url: url)
            streamReq.httpMethod = "POST"
            streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            streamReq.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"messages":[{"role":"user","content":"stream no usage"}]}
            """.utf8)
            let (_, resp2) = try await env.clientSession.data(for: streamReq)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)

            let snapshot = await env.gateway.statusSnapshot()
            #expect(snapshot.recentRequests.count == 2)

            // Most recent first: streaming with no usage
            let noUsageMetric = snapshot.recentRequests[0]
            #expect(noUsageMetric.isStreaming == true)
            #expect(noUsageMetric.inputTokens == nil)
            #expect(noUsageMetric.outputTokens == nil)
            #expect(noUsageMetric.cachedTokens == nil)
            #expect(noUsageMetric.tokensPerSecond == nil)
            #expect(noUsageMetric.ttftMs != nil)

            // Second: non-streaming with usage but no TTFT
            let nonStreamMetric = snapshot.recentRequests[1]
            #expect(nonStreamMetric.isStreaming == false)
            #expect(nonStreamMetric.ttftMs == nil)
            #expect(nonStreamMetric.inputTokens == 30)
            #expect(nonStreamMetric.outputTokens == 15)
            #expect(nonStreamMetric.cachedTokens == 10)
            #expect(abs(nonStreamMetric.durationMs - 500.0) < 0.01)
            #expect(abs((nonStreamMetric.tokensPerSecond ?? -1) - 30.0) < 0.01)
            #expect(nonStreamMetric.tokensPerSecondBasis == .nonStreamingTotalDuration)
        }
    }

    @Test("Metrics persist across gateway restarts in SQLite WAL without storing prompts, responses, or credentials")
    func sqliteWALPersistenceAndPrivacyBoundary() async throws {
        let sharedDataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-sqlite-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sharedDataDir) }

        let secretPrompt = "TOP_SECRET_USER_PROMPT_987654321"
        let secretResponse = "TOP_SECRET_ASSISTANT_REPLY_123456789"
        let localToken = "local-bearer-secret-token-abc"
        let upstreamKey = "sk-upstream-super-secret-key-xyz"

        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        // First gateway lifecycle: process one request and shut down.
        try await TestGatewayEnvironment.withEnvironment(
            localBearerToken: localToken,
            openAIAPIKey: upstreamKey,
            clock: clock,
            dataDirectory: sharedDataDir,
            upstreamHandler: { _, writer in
                clock.advance(by: 0.40)
                let reply = """
                {"id":"cmpl-persist","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"\(secretResponse)"},"finish_reason":"stop"}],"usage":{"prompt_tokens":88,"completion_tokens":44,"prompt_tokens_details":{"cached_tokens":12}}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(reply.utf8)
                )
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(localToken)", forHTTPHeaderField: "Authorization")
            req.httpBody = Data("""
            {"model":"gpt-4o","messages":[{"role":"user","content":"\(secretPrompt)"}]}
            """.utf8)
            let (_, resp) = try await env.clientSession.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        }

        // Verify SQLite database file exists and is configured in WAL mode.
        let dbURL = sharedDataDir.appendingPathComponent("metrics.sqlite")
        #expect(FileManager.default.fileExists(atPath: dbURL.path))

        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { if let db { sqlite3_close(db) } }

        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "PRAGMA journal_mode;", -1, &stmt, nil) == SQLITE_OK)
        defer { if let stmt { sqlite3_finalize(stmt) } }
        #expect(sqlite3_step(stmt) == SQLITE_ROW)
        let journalMode = sqlite3_column_text(stmt, 0).map { String(cString: $0).lowercased() }
        #expect(journalMode == "wal")

        // Second gateway lifecycle on the same dataDirectory: persisted history must load automatically.
        try await TestGatewayEnvironment.withEnvironment(
            localBearerToken: localToken,
            openAIAPIKey: upstreamKey,
            clock: clock,
            dataDirectory: sharedDataDir
        ) { env in
            let history = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 1)
            let record = try #require(history.first)
            #expect(record.requestedModel == "gpt-4o")
            #expect(record.inputTokens == 88)
            #expect(record.outputTokens == 44)
            #expect(record.cachedTokens == 12)
            #expect(record.statusCode == 200)

            let snapshot = await env.gateway.statusSnapshot()
            #expect(snapshot.recentRequests.count == 1)
            #expect(snapshot.todaySummary.requestCount == 1)
            #expect(snapshot.todaySummary.inputTokens == 88)
            #expect(snapshot.todaySummary.outputTokens == 44)
        }

        // Verify none of the SQLite files contain prompt, response body, Authorization header, or keys.
        let candidateFiles = [
            dbURL,
            URL(fileURLWithPath: dbURL.path + "-wal"),
            URL(fileURLWithPath: dbURL.path + "-shm"),
        ]
        var combinedBlob = Data()
        for file in candidateFiles where FileManager.default.fileExists(atPath: file.path) {
            if let data = try? Data(contentsOf: file) {
                combinedBlob.append(data)
            }
        }
        for forbidden in [secretPrompt, secretResponse, localToken, upstreamKey, "Authorization"] {
            #expect(combinedBlob.range(of: Data(forbidden.utf8)) == nil)
        }
    }

    @Test("Failed requests (4xx, 5xx, timeout) record status code and sanitized error summary within 512 chars")
    func failedRequestsRecordSanitizedTruncatedErrorSummary() async throws {
        let leakedJWT = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.secretSignature999"
        let leakedOpenAIKey = "sk-proj-leakedSecretKey9876543210"
        let configuredUpstreamKey = "sk-configured-upstream-key-77777"
        let leakedAPIKeyParam = "super_secret_param_key_4567"
        let leakedBasicCreds = "dXNlcjpzZWNyZXRwYXNz"
        let padding = String(repeating: "x", count: 700)

        let sharedDataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-failed-req-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sharedDataDir) }

        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        // Phase 1: 429 and 500 under generous request timeout so parallel CPU load never causes spurious 504s.
        try await TestGatewayEnvironment.withEnvironment(
            openAIAPIKey: configuredUpstreamKey,
            clock: clock,
            dataDirectory: sharedDataDir,
            upstreamHandler: { recorded, writer in
                let json = (try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]) ?? [:]
                let model = json["model"] as? String ?? ""

                switch model {
                case "trigger-429":
                    let errorBody = """
                    {"error":{"message":"Rate limit hit for Authorization: Bearer \(leakedJWT) using \(leakedOpenAIKey) and \(configuredUpstreamKey) api_key=\(leakedAPIKeyParam) \(padding)"}}
                    """
                    try await writer.send(
                        status: .tooManyRequests,
                        headers: [("Content-Type", "application/json")],
                        body: Data(errorBody.utf8)
                    )
                case "trigger-500":
                    try await writer.send(
                        status: .internalServerError,
                        headers: [("Content-Type", "text/plain")],
                        body: Data("{\"api_key\":\"\(leakedAPIKeyParam)\",\"Authorization\":\"Basic \(leakedBasicCreds)\"} failed with Bearer \(leakedOpenAIKey)".utf8)
                    )
                default:
                    try await writer.send(status: .ok, body: Data("{}".utf8))
                }
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            // 1. 429 with credentials & >512 chars
            var req429 = URLRequest(url: url)
            req429.httpMethod = "POST"
            req429.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req429.httpBody = Data("{\"model\":\"trigger-429\",\"messages\":[]}".utf8)
            let (_, resp429) = try await env.clientSession.data(for: req429)
            #expect((resp429 as? HTTPURLResponse)?.statusCode == 429)

            // Advance past Ticket 04's default 60s 429 cooldown so subsequent requests reach upstream.
            env.clock.advance(by: 61)

            // 2. 500 with plain text body containing Bearer token
            var req500 = URLRequest(url: url)
            req500.httpMethod = "POST"
            req500.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req500.httpBody = Data("{\"model\":\"trigger-500\",\"messages\":[]}".utf8)
            let (_, resp500) = try await env.clientSession.data(for: req500)
            #expect((resp500 as? HTTPURLResponse)?.statusCode == 500)
        }

        // Phase 2: dedicated short-timeout environment for deterministic 504 timeout verification.
        let timeoutConfig = URLSessionConfiguration.ephemeral
        timeoutConfig.connectionProxyDictionary = [:]
        timeoutConfig.timeoutIntervalForRequest = 0.35

        try await TestGatewayEnvironment.withEnvironment(
            openAIAPIKey: configuredUpstreamKey,
            clock: clock,
            dataDirectory: sharedDataDir,
            upstreamSessionConfiguration: timeoutConfig,
            upstreamHandler: { _, _ in
                try? await Task.sleep(for: .seconds(2.0))
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            // 3. Upstream network timeout -> 504
            var reqTimeout = URLRequest(url: url)
            reqTimeout.httpMethod = "POST"
            reqTimeout.setValue("application/json", forHTTPHeaderField: "Content-Type")
            reqTimeout.httpBody = Data("{\"model\":\"trigger-timeout\",\"messages\":[]}".utf8)
            let (_, respTimeout) = try await env.clientSession.data(for: reqTimeout)
            #expect((respTimeout as? HTTPURLResponse)?.statusCode == 504)

            let history = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 3)

            let byModel = Dictionary(uniqueKeysWithValues: history.compactMap { record -> (String, RequestMetricRecord)? in
                guard let model = record.requestedModel else { return nil }
                return (model, record)
            })

            let rec429 = try #require(byModel["trigger-429"])
            #expect(rec429.statusCode == 429)
            #expect(rec429.isSuccess == false)
            let summary429 = try #require(rec429.errorSummary)
            #expect(!summary429.isEmpty)
            #expect(summary429.count <= 512)
            #expect(summary429.contains("[REDACTED]"))
            for secret in [leakedJWT, leakedOpenAIKey, configuredUpstreamKey, leakedAPIKeyParam] {
                #expect(!summary429.contains(secret))
            }

            let rec500 = try #require(byModel["trigger-500"])
            #expect(rec500.statusCode == 500)
            let summary500 = try #require(rec500.errorSummary)
            #expect(summary500.count <= 512)
            #expect(!summary500.contains(leakedOpenAIKey))
            #expect(!summary500.contains(leakedAPIKeyParam))
            #expect(!summary500.contains(leakedBasicCreds))
            #expect(summary500.contains("[REDACTED]"))

            let recTimeout = try #require(byModel["trigger-timeout"])
            #expect(recTimeout.statusCode == 504)
            let summaryTimeout = try #require(recTimeout.errorSummary)
            #expect(!summaryTimeout.isEmpty)
            #expect(summaryTimeout.count <= 512)

            let snapshot = await env.gateway.statusSnapshot()
            #expect(snapshot.todaySummary.requestCount == 3)
            #expect(snapshot.todaySummary.successCount == 0)
            #expect(snapshot.todaySummary.errorCount == 3)
        }
    }

    @Test("Expired records beyond retentionDays are automatically pruned on startup and daily clock advance, and clearHistory wipes all records")
    func retentionAutoPruneAndManualClearHistory() async throws {
        // Verify default retentionDays is 90.
        #expect(RelayGatewayConfig().retentionDays == 90)

        let sharedDataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-retention-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedDataDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sharedDataDir) }

        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))
        let oneDay: TimeInterval = 86_400

        // Phase 1: record one request on day 0 and one on day 50 (default 90-day retention).
        try await TestGatewayEnvironment.withEnvironment(
            clock: clock,
            dataDirectory: sharedDataDir,
            retentionDays: 90,
            upstreamHandler: { _, writer in
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"id\":\"ok\",\"usage\":{\"prompt_tokens\":10,\"completion_tokens\":5}}".utf8)
                )
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            var reqDay0 = URLRequest(url: url)
            reqDay0.httpMethod = "POST"
            reqDay0.setValue("application/json", forHTTPHeaderField: "Content-Type")
            reqDay0.httpBody = Data("{\"model\":\"model-day-0\",\"messages\":[]}".utf8)
            _ = try await env.clientSession.data(for: reqDay0)

            clock.advance(by: 50 * oneDay)

            var reqDay50 = URLRequest(url: url)
            reqDay50.httpMethod = "POST"
            reqDay50.setValue("application/json", forHTTPHeaderField: "Content-Type")
            reqDay50.httpBody = Data("{\"model\":\"model-day-50\",\"messages\":[]}".utf8)
            _ = try await env.clientSession.data(for: reqDay50)

            let history = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)
        }

        // Advance clock to day 91 (day-0 is 91 days old > 90; day-50 is 41 days old <= 90).
        clock.advance(by: 41 * oneDay)

        // Phase 2: restart gateway -> startup pruning removes day-0 automatically while keeping day-50.
        try await TestGatewayEnvironment.withEnvironment(
            clock: clock,
            dataDirectory: sharedDataDir,
            retentionDays: 90,
            upstreamHandler: { _, writer in
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"id\":\"ok\",\"usage\":{\"prompt_tokens\":20,\"completion_tokens\":10}}".utf8)
                )
            }
        ) { env in
            let afterStartup = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(afterStartup.count == 1)
            #expect(afterStartup[0].requestedModel == "model-day-50")

            // While running, advance another 55 days (day 146 -> day-50 is 96 days old > 90).
            clock.advance(by: 55 * oneDay)

            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")
            var reqDay146 = URLRequest(url: url)
            reqDay146.httpMethod = "POST"
            reqDay146.setValue("application/json", forHTTPHeaderField: "Content-Type")
            reqDay146.httpBody = Data("{\"model\":\"model-day-146\",\"messages\":[]}".utf8)
            _ = try await env.clientSession.data(for: reqDay146)

            let afterRuntimePrune = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(afterRuntimePrune.count == 1)
            #expect(afterRuntimePrune[0].requestedModel == "model-day-146")

            // Manual clear wipes all history and resets status snapshot.
            try await env.gateway.clearHistory()

            let afterClear = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(afterClear.isEmpty)

            let clearedSnapshot = await env.gateway.statusSnapshot()
            #expect(clearedSnapshot.recentRequests.isEmpty)
            #expect(clearedSnapshot.todaySummary == .empty)
        }

        // Phase 3: verify SQLite remains empty after restart.
        try await TestGatewayEnvironment.withEnvironment(
            clock: clock,
            dataDirectory: sharedDataDir,
            retentionDays: 90
        ) { env in
            let persisted = try await env.gateway.queryRequestHistory(limit: 10)
            #expect(persisted.isEmpty)
        }
    }

    @Test("Stopping the gateway preserves persisted recentRequests and todaySummary in statusSnapshot")
    func statusSnapshotPreservesRecentRequestsAndTodaySummaryAfterStop() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_900_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-stopped-snapshot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stub = StubHTTPServer { _, writer in
            clock.advance(by: 0.25)
            let reply = """
            {"id":"cmpl-stopped","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":64,"completion_tokens":32,"prompt_tokens_details":{"cached_tokens":16}}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(reply.utf8)
            )
        }
        try await stub.start()

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                host: "127.0.0.1",
                port: 0,
                openAIUpstream: OpenAIUpstreamConfig(
                    accountID: "default",
                    baseURL: stub.baseURL,
                    apiKey: "sk-test-stopped"
                ),
                dataDirectory: tempDir
            ),
            clock: clock,
            urlSessionConfiguration: directConfig
        )
        let address = try await gateway.start()

        do {
            var req = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{\"model\":\"gpt-4o\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}".utf8)
            let (_, resp) = try await client.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)

            let runningSnap = await gateway.statusSnapshot(recentLimit: 6)
            #expect(runningSnap.isRunning == true)
            #expect(runningSnap.recentRequests.count == 1)
            #expect(runningSnap.todaySummary.requestCount == 1)

            // Stop gateway and verify statusSnapshot still returns persisted recent requests & today summary.
            try await gateway.stop()

            let stoppedSnap = await gateway.statusSnapshot(recentLimit: 6)
            #expect(stoppedSnap.isRunning == false)
            #expect(stoppedSnap.port == nil)
            #expect(stoppedSnap.inFlightRequests.isEmpty)
            #expect(stoppedSnap.recentRequests.count == 1)
            #expect(stoppedSnap.recentRequests.first?.requestedModel == "gpt-4o")
            #expect(stoppedSnap.todaySummary.requestCount == 1)
            #expect(stoppedSnap.todaySummary.successCount == 1)
            #expect(stoppedSnap.todaySummary.inputTokens == 64)
            #expect(stoppedSnap.todaySummary.outputTokens == 32)
            #expect(stoppedSnap.todaySummary.cachedTokens == 16)

            let stoppedHistory = try await gateway.queryRequestHistory(limit: 10)
            #expect(stoppedHistory.count == 1)

            client.invalidateAndCancel()
            try await stub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            throw error
        }
    }
}
