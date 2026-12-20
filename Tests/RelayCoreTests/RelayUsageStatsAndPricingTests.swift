import Foundation
import SQLite3
import Testing
@testable import RelayCore

@Suite("Relay Usage Stats, Reasoning Tokens, and Pricing")
struct RelayUsageStatsAndPricingTests {
    @Test("ModelPricingCatalog normalizes model names, matches prefixes, and calculates API-equivalent USD cost")
    func pricingCatalogMatchingAndCostCalculation() throws {
        let gpt53Rate = try #require(ModelPricingCatalog.rate(forModel: "gpt-5.3-codex"))
        #expect(gpt53Rate.inputPerMillionUSD == 1.75)
        #expect(gpt53Rate.cacheReadPerMillionUSD == 0.175)
        #expect(gpt53Rate.outputPerMillionUSD == 14.0)

        // Provider namespace prefix and version suffix normalization
        let claudeRate = try #require(ModelPricingCatalog.rate(forModel: "anthropic/claude-sonnet-4-5-20250929"))
        #expect(claudeRate.inputPerMillionUSD == 3.0)
        #expect(claudeRate.cacheReadPerMillionUSD == 0.30)
        #expect(claudeRate.cacheWritePerMillionUSD == 3.75)
        #expect(claudeRate.outputPerMillionUSD == 15.0)

        let qwenRate = try #require(ModelPricingCatalog.rate(forModel: "dashscope/qwen3-coder-plus:latest"))
        #expect(qwenRate.inputPerMillionUSD == 1.0)
        #expect(qwenRate.outputPerMillionUSD == 5.0)

        #expect(ModelPricingCatalog.rate(forModel: "totally-unknown-custom-model") == nil)

        // Exact cost math: 1M uncached input ($3) + 2M cache read ($0.60) + 1M cache write ($3.75) + 0.5M output ($7.50) = $14.85
        let usage = NormalizedTokenUsage(
            uncachedInputTokens: 1_000_000,
            cacheReadTokens: 2_000_000,
            cacheWriteTokens: 1_000_000,
            outputTokens: 500_000,
            reasoningTokens: 100_000
        )
        let cost = try #require(
            ModelPricingCatalog.estimateCostUSD(
                mappedModel: "claude-sonnet-4-5",
                requestedModel: nil,
                usage: usage
            )
        )
        #expect(abs(cost - 14.85) < 0.0001)
    }

    @Test("Cross-protocol token normalization splits OpenAI cached input and preserves Anthropic uncached input")
    func crossProtocolTokenNormalization() {
        // OpenAI input_tokens already includes cached_tokens; output_tokens includes reasoning_tokens
        let openAI = NormalizedTokenUsage.normalize(
            protocolKind: .openAIResponses,
            inputTokens: 10_000,
            outputTokens: 1_200,
            cachedTokens: 8_000,
            cacheCreationTokens: nil,
            cacheReadTokens: 8_000,
            reasoningTokens: 400
        )
        #expect(openAI.uncachedInputTokens == 2_000)
        #expect(openAI.cacheReadTokens == 8_000)
        #expect(openAI.cacheWriteTokens == 0)
        #expect(openAI.totalInputTokens == 10_000)
        #expect(openAI.outputTokens == 1_200)
        #expect(openAI.reasoningTokens == 400)
        #expect(openAI.totalTokens == 11_200)

        // Anthropic input_tokens excludes cache_read_tokens and cache_creation_tokens
        let anthropic = NormalizedTokenUsage.normalize(
            protocolKind: .anthropicMessages,
            inputTokens: 2_000,
            outputTokens: 1_000,
            cachedTokens: 8_500,
            cacheCreationTokens: 500,
            cacheReadTokens: 8_000,
            reasoningTokens: nil
        )
        #expect(anthropic.uncachedInputTokens == 2_000)
        #expect(anthropic.cacheReadTokens == 8_000)
        #expect(anthropic.cacheWriteTokens == 500)
        #expect(anthropic.totalInputTokens == 10_500)
        #expect(anthropic.outputTokens == 1_000)
        #expect(anthropic.totalTokens == 11_500)
    }

    @Test("SQLiteMetricsStore aggregates cross-protocol tokens, median TTFT, streaming-only speed, reasoning, and partial pricing")
    func sqliteMetricsSummaryAggregation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-usage-stats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("metrics.sqlite")
        let store = try SQLiteMetricsStore(databaseURL: dbURL)
        defer { store.close() }

        let calendar = Calendar(identifier: .gregorian)
        let dayStart = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_760_000_000))
        let dayEnd = dayStart.addingTimeInterval(86_400)

        // Empty day -> 0 tokens, $0.00 cost, 0% cache hit, nil speed/TTFT
        let empty = try store.todaySummary(startOfDay: dayStart, endOfDay: dayEnd)
        #expect(empty.requestCount == 0)
        #expect(empty.totalTokens == 0)
        #expect(empty.estimatedCostUSD == 0.0)
        #expect(empty.cacheHitRate == 0.0)
        #expect(empty.medianTTFTMs == nil)
        #expect(empty.streamingAverageTokensPerSecond == nil)

        // 1. OpenAI Responses streaming (generation_window), TTFT = 200ms, speed = 80 tok/s, reasoning = 300
        try store.insert(
            RequestMetricRecord(
                id: "r1",
                createdAt: dayStart.addingTimeInterval(60),
                protocolKind: .openAIResponses,
                transport: .http,
                isStreaming: true,
                route: "/v1/responses",
                upstreamType: .chatGPT,
                accountID: "acct-1",
                requestedModel: "gpt-5.3-codex",
                mappedModel: "gpt-5.3-codex",
                statusCode: 200,
                inputTokens: 10_000,
                outputTokens: 1_000,
                cachedTokens: 8_000,
                cacheReadTokens: 8_000,
                reasoningTokens: 300,
                ttftMs: 200,
                durationMs: 12_700,
                tokensPerSecond: 80.0,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            )
        )

        // 2. Anthropic streaming (generation_window), TTFT = 500ms, speed = 40 tok/s
        try store.insert(
            RequestMetricRecord(
                id: "r2",
                createdAt: dayStart.addingTimeInterval(120),
                protocolKind: .anthropicMessages,
                transport: .http,
                isStreaming: true,
                route: "/bailian/anthropic/v1/messages",
                upstreamType: .bailian,
                accountID: "bailian-1",
                requestedModel: "claude-sonnet-4-5",
                mappedModel: "qwen3-coder-plus",
                statusCode: 200,
                inputTokens: 2_000,
                outputTokens: 500,
                cachedTokens: 8_000,
                cacheCreationTokens: 0,
                cacheReadTokens: 8_000,
                reasoningTokens: nil,
                ttftMs: 500,
                durationMs: 13_000,
                tokensPerSecond: 40.0,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            )
        )

        // 3. OpenAI Chat streaming outlier TTFT = 5000ms (unknown model -> unpriced), non-streaming fallback speed
        try store.insert(
            RequestMetricRecord(
                id: "r3",
                createdAt: dayStart.addingTimeInterval(180),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: true,
                route: "/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "oa-1",
                requestedModel: "my-custom-local-llm",
                mappedModel: "my-custom-local-llm",
                statusCode: 200,
                inputTokens: 1_000,
                outputTokens: 200,
                cachedTokens: 0,
                reasoningTokens: 50,
                ttftMs: 5_000,
                durationMs: 20_000,
                tokensPerSecond: 10.0,
                tokensPerSecondBasis: .nonStreamingTotalDuration,
                errorSummary: nil
            )
        )

        let summary = try store.todaySummary(startOfDay: dayStart, endOfDay: dayEnd)
        #expect(summary.requestCount == 3)
        #expect(summary.successCount == 3)
        #expect(summary.uncachedInputTokens == 5_000) // 2000 + 2000 + 1000
        #expect(summary.cacheReadTokens == 16_000) // 8000 + 8000 + 0
        #expect(summary.totalInputTokens == 21_000)
        #expect(summary.outputTokens == 1_700)
        #expect(summary.reasoningTokens == 350)
        #expect(summary.totalTokens == 22_700)
        #expect(abs(summary.cacheHitRate - (16_000.0 / 21_000.0)) < 0.0001)

        // Median TTFT of [200, 500, 5000] = 500 (whereas average = 1900)
        #expect(abs((summary.medianTTFTMs ?? -1) - 500.0) < 0.01)
        #expect(summary.ttftSampleCount == 3)
        #expect(abs((summary.averageTTFTMs ?? -1) - 1900.0) < 0.01)

        // Streaming generation-window average speed of [80, 40] = 60 (excludes non-streaming 10)
        #expect(abs((summary.streamingAverageTokensPerSecond ?? -1) - 60.0) < 0.01)
        #expect(summary.streamingSpeedSampleCount == 2)

        // Pricing coverage: r1 + r2 priced, r3 unpriced
        #expect(summary.pricedRequestCount == 2)
        #expect(summary.unpricedRequestCount == 1)
        #expect((summary.estimatedCostUSD ?? 0) > 0)

        // Verify reasoning_tokens persisted on fetchRecent
        let fetched = try store.fetchRecent(limit: 10)
        let byID = Dictionary(uniqueKeysWithValues: fetched.map { ($0.id, $0) })
        #expect(byID["r1"]?.reasoningTokens == 300)
        #expect(byID["r2"]?.reasoningTokens == nil)
        #expect(byID["r3"]?.reasoningTokens == 50)

        // Verify per-upstream breakdown in todaySummaries
        let split = try store.todaySummaries(startOfDay: dayStart, endOfDay: dayEnd)
        #expect(split.overall == summary)
        let chatGPT = try #require(split.byUpstream[.chatGPT])
        #expect(chatGPT.requestCount == 1)
        #expect(chatGPT.uncachedInputTokens == 2_000)
        #expect(chatGPT.cacheReadTokens == 8_000)
        #expect(chatGPT.reasoningTokens == 300)
        #expect(abs((chatGPT.medianTTFTMs ?? -1) - 200.0) < 0.01)
        #expect(abs((chatGPT.streamingAverageTokensPerSecond ?? -1) - 80.0) < 0.01)

        let bailian = try #require(split.byUpstream[.bailian])
        #expect(bailian.requestCount == 1)
        #expect(bailian.uncachedInputTokens == 2_000)
        #expect(bailian.cacheReadTokens == 8_000)
        #expect(bailian.outputTokens == 500)
        #expect(abs((bailian.medianTTFTMs ?? -1) - 500.0) < 0.01)
        #expect(abs((bailian.streamingAverageTokensPerSecond ?? -1) - 40.0) < 0.01)

        let openAI = try #require(split.byUpstream[.openAI])
        #expect(openAI.requestCount == 1)
        #expect(openAI.estimatedCostUSD == nil)
        #expect(openAI.unpricedRequestCount == 1)
        #expect(openAI.streamingAverageTokensPerSecond == nil)
    }

    @Test("All-unpriced tokenized requests return nil estimatedCostUSD instead of $0.00")
    func allUnpricedModelsReturnNilCost() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-unpriced-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = try SQLiteMetricsStore(databaseURL: tempDir.appendingPathComponent("metrics.sqlite"))
        defer { store.close() }

        let dayStart = Date(timeIntervalSince1970: 1_760_000_000)
        try store.insert(
            RequestMetricRecord(
                id: "u1",
                createdAt: dayStart.addingTimeInterval(30),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: false,
                route: "/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "oa-1",
                requestedModel: "private-unlisted-model-v1",
                mappedModel: "private-unlisted-model-v1",
                statusCode: 200,
                inputTokens: 500,
                outputTokens: 100,
                cachedTokens: 0,
                ttftMs: nil,
                durationMs: 1_000,
                tokensPerSecond: 100,
                tokensPerSecondBasis: .nonStreamingTotalDuration,
                errorSummary: nil
            )
        )

        let summary = try store.todaySummary(startOfDay: dayStart, endOfDay: dayStart.addingTimeInterval(86_400))
        #expect(summary.estimatedCostUSD == nil)
        #expect(summary.pricedRequestCount == 0)
        #expect(summary.unpricedRequestCount == 1)
    }

    @Test("Gateway extracts reasoning_tokens from OpenAI Chat Completions and persists it in SQLite")
    func gatewayExtractsReasoningTokensFromChatCompletions() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        try await TestGatewayEnvironment.withEnvironment(
            clock: clock,
            upstreamHandler: { _, writer in
                try await writer.writeHead(
                    status: .ok,
                    headers: [("Content-Type", "text/event-stream")]
                )
                clock.advance(by: 0.20)
                try await writer.writeChunk("data: {\"id\":\"cmpl-r\",\"model\":\"o4-mini\",\"choices\":[{\"delta\":{\"reasoning_content\":\"Step 1\"}}]}\n\n")
                clock.advance(by: 1.00)
                try await writer.writeChunk("data: {\"id\":\"cmpl-r\",\"model\":\"o4-mini\",\"choices\":[{\"delta\":{\"content\":\"42\"}}]}\n\n")
                try await writer.writeChunk("data: {\"id\":\"cmpl-r\",\"model\":\"o4-mini\",\"choices\":[],\"usage\":{\"prompt_tokens\":1000,\"completion_tokens\":250,\"prompt_tokens_details\":{\"cached_tokens\":600},\"completion_tokens_details\":{\"reasoning_tokens\":180}}}\n\n")
                try await writer.writeChunk("data: [DONE]\n\n")
                try await writer.finish()
            }
        ) { env in
            var req = URLRequest(url: env.address.baseURL.appendingPathComponent("v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("""
            {"model":"o4-mini","stream":true,"messages":[{"role":"user","content":"compute"}]}
            """.utf8)
            let (_, resp) = try await env.clientSession.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)

            let snapshot = await env.gateway.statusSnapshot()
            let record = try #require(snapshot.recentRequests.first)
            #expect(record.reasoningTokens == 180)
            #expect(snapshot.todaySummary.reasoningTokens == 180)
            #expect(snapshot.todaySummary.uncachedInputTokens == 400)
            #expect(snapshot.todaySummary.cacheReadTokens == 600)
            #expect(snapshot.todaySummary.totalTokens == 1250)
            #expect(abs(snapshot.todaySummary.cacheHitRate - 0.6) < 0.0001)
            #expect((snapshot.todaySummary.estimatedCostUSD ?? 0) > 0)
        }
    }
}
