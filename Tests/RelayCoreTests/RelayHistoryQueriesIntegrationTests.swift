import Foundation
import os
import Testing
import RelayCore

@Suite("RelayHistoryQueries Integration")
struct RelayHistoryQueriesIntegrationTests {
    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    @Test("overviewMetrics aggregates totals across today, 7d, and 30d windows using ManualClock")
    func overviewMetricsTimeRanges() async throws {
        // 2026-10-01 12:00:00 UTC
        let baseDate = Date(timeIntervalSince1970: 1_790_856_000)
        let clock = ManualClock(initialDate: baseDate)
        let oneDay: TimeInterval = 86_400

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-history-q1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let releaseBox = OSAllocatedUnfairLock<AsyncStream<Void>.Continuation?>(initialState: nil)

        let stub = StubHTTPServer { request, writer in
            let body = String(data: request.body, encoding: .utf8) ?? ""
            if body.contains("fail-model") {
                clock.advance(by: 0.2)
                try await writer.send(
                    status: .tooManyRequests,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"rate limited\"}}".utf8)
                )
                return
            }

            let (gateStream, gateCont) = AsyncStream<Void>.makeStream()
            releaseBox.withLock { $0 = gateCont }

            try await writer.writeHead(
                status: .ok,
                headers: [("Content-Type", "text/event-stream")]
            )
            clock.advance(by: 0.20)
            try await writer.writeChunk("data: {\"id\":\"c1\",\"model\":\"gpt-4.1\",\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\n")
            for await _ in gateStream { break }
            try await writer.writeChunk("data: {\"id\":\"c1\",\"model\":\"gpt-4.1\",\"choices\":[],\"usage\":{\"prompt_tokens\":100,\"completion_tokens\":50,\"prompt_tokens_details\":{\"cached_tokens\":20}}}\n\n")
            try await writer.writeChunk("data: [DONE]\n\n")
            try await writer.finish()
        }
        try await stub.start()

        let config = RelayGatewayConfig(
            host: "127.0.0.1",
            port: 0,
            openAIUpstream: OpenAIUpstreamConfig(baseURL: stub.baseURL, apiKey: "sk-test"),
            dataDirectory: tempDir,
            retentionDays: 90
        )

        let gateway = RelayGateway(
            config: config,
            clock: clock,
            calendar: Self.utcCalendar()
        )
        let address = try await gateway.start()

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        defer {
            client.invalidateAndCancel()
        }

        func sendChat(model: String) async throws {
            var req = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("{\"model\":\"\(model)\",\"stream\":true,\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}".utf8)
            if model == "fail-model" {
                _ = try await client.data(for: req)
                return
            }
            let (bytes, _) = try await client.bytes(for: req)
            var released = false
            for try await line in bytes.lines {
                if !released && line.contains("\"Hi\"") {
                    released = true
                    clock.advance(by: 1.00)
                    let cont = releaseBox.withLock { box -> AsyncStream<Void>.Continuation? in
                        let current = box
                        box = nil
                        return current
                    }
                    cont?.yield()
                    cont?.finish()
                }
            }
        }

        // Day 0 (35 days before final "now"): outside 30d window
        try await sendChat(model: "gpt-4.1")

        // Day 20 (15 days before final "now"): inside 30d, outside 7d
        clock.set(baseDate.addingTimeInterval(20 * oneDay))
        try await sendChat(model: "gpt-4.1")

        // Day 32 (3 days before final "now"): inside 7d and 30d, outside today
        clock.set(baseDate.addingTimeInterval(32 * oneDay))
        try await sendChat(model: "gpt-4.1")

        // Day 35 (final "now"): inside today, 7d, 30d — 1 success + 1 error
        clock.set(baseDate.addingTimeInterval(35 * oneDay))
        try await sendChat(model: "gpt-4.1")
        try await sendChat(model: "fail-model")

        let today = try await gateway.overviewMetrics(range: .today)
        #expect(today.timeRange == .today)
        #expect(today.totals.requestCount == 2)
        #expect(today.totals.successCount == 1)
        #expect(today.totals.errorCount == 1)
        #expect(today.totals.inputTokens == 100)
        #expect(today.totals.outputTokens == 50)
        #expect(today.totals.cachedTokens == 20)
        #expect(abs((today.totals.averageTTFTMs ?? -1) - 200.0) < 0.1)
        #expect(abs((today.totals.averageTokensPerSecond ?? -1) - 50.0) < 0.1)

        let last7 = try await gateway.overviewMetrics(range: .last7Days)
        #expect(last7.totals.requestCount == 3)
        #expect(last7.totals.successCount == 2)
        #expect(last7.totals.errorCount == 1)
        #expect(last7.totals.inputTokens == 200)
        #expect(last7.totals.outputTokens == 100)
        #expect(last7.totals.cachedTokens == 40)

        let last30 = try await gateway.overviewMetrics(range: .last30Days)
        #expect(last30.totals.requestCount == 4)
        #expect(last30.totals.successCount == 3)
        #expect(last30.totals.errorCount == 1)
        #expect(last30.totals.inputTokens == 300)
        #expect(last30.totals.outputTokens == 150)
        #expect(last30.totals.cachedTokens == 60)

        try await gateway.stop()
        try await stub.stop()
    }

    @Test("overviewMetrics breaks down by upstream and model and queryRequestHistory filters SQLite records even after stop")
    func breakdownsAndFilteredHistoryQueries() async throws {
        // 2026-10-20 12:00:00 UTC
        let baseDate = Date(timeIntervalSince1970: 1_792_497_600)
        let clock = ManualClock(initialDate: baseDate)
        let oneDay: TimeInterval = 86_400

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-history-q2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stub = StubHTTPServer { request, writer in
            clock.advance(by: 0.5)
            if request.uri.contains("/messages") {
                if String(data: request.body, encoding: .utf8)?.contains("boom") == true {
                    try await writer.send(
                        status: .internalServerError,
                        headers: [("Content-Type", "application/json")],
                        body: Data("{\"error\":{\"message\":\"upstream boom bearer sk-secret-123\"}}".utf8)
                    )
                    return
                }
                let body = """
                {"id":"msg_1","type":"message","role":"assistant","model":"qwen3-coder-plus","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":400,"output_tokens":100,"cache_creation_input_tokens":50,"cache_read_input_tokens":150}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
                return
            }

            if request.uri.contains("/responses") {
                let body = """
                {"id":"resp_1","model":"gpt-5.3-codex","status":"completed","output":[],"usage":{"input_tokens":300,"output_tokens":120,"input_tokens_details":{"cached_tokens":80}}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
                return
            }

            let body = """
            {"id":"cmpl_1","model":"gpt-4.1","choices":[{"message":{"role":"assistant","content":"hi"}}],"usage":{"prompt_tokens":200,"completion_tokens":60,"prompt_tokens_details":{"cached_tokens":30}}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(body.utf8)
            )
        }
        try await stub.start()

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            retentionDays: 90,
            openAIAccounts: [
                OpenAIAccountConfig(id: "oa-1", displayName: "OpenAI Main", baseURL: stub.baseURL),
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bl-1",
                    displayName: "Bailian CN",
                    region: .domestic,
                    customOpenAIBaseURL: stub.baseURL,
                    customAnthropicBaseURL: stub.baseURL
                ),
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(id: "cg-1", displayName: "ChatGPT Pro", email: "dev@test.io", baseURL: stub.baseURL),
            ],
            routingRules: [
                ModelRoutingRule(
                    id: "rule-claude-alias",
                    pattern: "claude-*",
                    upstreamType: .bailian,
                    targetAccountID: "bl-1",
                    targetModel: "qwen3-coder-plus",
                    isEnabled: true
                ),
            ]
        )
        let credentials = RelayCredentials(
            openAIAPIKeys: ["oa-1": "sk-oa-secret"],
            bailianAPIKeys: ["bl-1": "sk-bl-secret"],
            chatGPTTokens: [
                "cg-1": ChatGPTOAuthCredential(
                    accessToken: "cg-access-token",
                    refreshToken: "cg-refresh-token",
                    accountID: "cg-acct-uuid",
                    expiresAt: baseDate.addingTimeInterval(3600 * 24 * 30)
                ),
            ]
        )
        let config = RelayGatewayConfig(
            persisted: persisted,
            credentials: credentials,
            dataDirectory: tempDir
        )

        let gateway = RelayGateway(config: config, clock: clock, calendar: Self.utcCalendar())
        let address = try await gateway.start()

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)
        defer { client.invalidateAndCancel() }

        func post(_ path: String, json: String) async throws {
            var req = URLRequest(url: address.baseURL.appendingPathComponent(path))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(json.utf8)
            _ = try await client.data(for: req)
        }

        // Day 0 (10 days ago): OpenAI request
        try await post("openai/v1/chat/completions", json: #"{"model":"gpt-4.1","stream":false,"messages":[]}"#)

        // Day 8 (2 days ago): ChatGPT Responses request
        clock.set(baseDate.addingTimeInterval(8 * oneDay))
        try await post("chatgpt/v1/responses", json: #"{"model":"gpt-5.3-codex","stream":false,"input":"hi"}"#)

        // Day 10 (today): 1 Bailian Anthropic success (aliased claude-sonnet -> qwen3-coder-plus) + 1 Bailian error
        clock.set(baseDate.addingTimeInterval(10 * oneDay))
        try await post("v1/messages", json: #"{"model":"claude-sonnet-4-5","max_tokens":64,"stream":false,"messages":[]}"#)
        try await post("bailian/anthropic/v1/messages", json: #"{"model":"boom-model","max_tokens":64,"stream":false,"messages":[]}"#)

        // Verify 30d breakdown by upstream and model
        let overview30d = try await gateway.overviewMetrics(range: .last30Days)
        #expect(overview30d.totals.requestCount == 4)
        #expect(overview30d.totals.successCount == 3)
        #expect(overview30d.totals.errorCount == 1)
        #expect(overview30d.totals.inputTokens == 900)
        #expect(overview30d.totals.outputTokens == 280)
        #expect(overview30d.totals.cachedTokens == 310) // 30 + 80 + (50 + 150)

        let bailianBreakdown = try #require(overview30d.byUpstream.first(where: { $0.upstreamType == .bailian }))
        #expect(bailianBreakdown.requestCount == 2)
        #expect(bailianBreakdown.successCount == 1)
        #expect(bailianBreakdown.errorCount == 1)
        #expect(bailianBreakdown.cachedTokens == 200)

        let chatGPTBreakdown = try #require(overview30d.byUpstream.first(where: { $0.upstreamType == .chatGPT }))
        #expect(chatGPTBreakdown.requestCount == 1)
        #expect(chatGPTBreakdown.inputTokens == 300)

        let claudeModelRow = try #require(overview30d.byModel.first(where: { $0.modelName == "claude-sonnet-4-5" }))
        #expect(claudeModelRow.upstreamType == .bailian)
        #expect(claudeModelRow.cachedTokens == 200)

        // Verify filtered queries
        let allRecords = try await gateway.queryRequestHistory(filter: RequestLogFilter())
        #expect(allRecords.totalCount == 4)
        #expect(allRecords.records.count == 4)
        #expect(allRecords.availableModels.contains("gpt-5.3-codex"))

        let onlyErrors = try await gateway.queryRequestHistory(filter: RequestLogFilter(status: .error))
        #expect(onlyErrors.totalCount == 1)
        #expect(onlyErrors.records.first?.requestedModel == "boom-model")
        #expect(onlyErrors.records.first?.errorSummary?.contains("sk-secret-123") == false)

        let onlyBailianSuccess = try await gateway.queryRequestHistory(
            filter: RequestLogFilter(upstreamType: .bailian, status: .success)
        )
        #expect(onlyBailianSuccess.totalCount == 1)
        #expect(onlyBailianSuccess.records.first?.mappedModel == "qwen3-coder-plus")

        // Model query matches mapped_model as well as requested_model (case-insensitive)
        let byMappedModel = try await gateway.queryRequestHistory(
            filter: RequestLogFilter(modelQuery: "QWEN3")
        )
        #expect(byMappedModel.totalCount == 1)
        #expect(byMappedModel.records.first?.requestedModel == "claude-sonnet-4-5")

        let last7DaysOnly = try await gateway.queryRequestHistory(
            filter: RequestLogFilter(timeRange: .last7Days)
        )
        #expect(last7DaysOnly.totalCount == 3)

        // Pagination
        let page2 = try await gateway.queryRequestHistory(
            filter: RequestLogFilter(limit: 2, offset: 2)
        )
        #expect(page2.totalCount == 4)
        #expect(page2.records.count == 2)

        // Stop gateway and verify read-only history & overview queries still work from persisted SQLite!
        try await gateway.stop()

        let stoppedOverview = try await gateway.overviewMetrics(range: .today)
        #expect(stoppedOverview.totals.requestCount == 2)

        let stoppedHistory = try await gateway.queryRequestHistory(
            filter: RequestLogFilter(upstreamType: .chatGPT)
        )
        #expect(stoppedHistory.totalCount == 1)
        #expect(stoppedHistory.records.first?.accountID == "cg-1")

        try await stub.stop()
    }
}
