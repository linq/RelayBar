import Foundation
import Testing
import RelayCore

@Suite("RelayMultiUpstreamRouting Integration")
struct RelayMultiUpstreamRoutingIntegrationTests {
    @Test("Config and credentials persist separately with atomic 0600 permissions, supporting multi-account OpenAI and Bailian presets")
    func separatedConfigAndCredentialsPersistenceWith0600Permissions() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-config-store-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RelayConfigStore(dataDirectory: tempDir)

        // Pre-seed a credentials file with overly permissive 0644 mode to verify atomic replacement enforces 0600.
        try Data("{\"stale\":true}".utf8).write(to: store.credentialsFileURL)
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o644))],
            ofItemAtPath: store.credentialsFileURL.path
        )

        let persistedConfig = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 8788,
            localAuthEnabled: true,
            retentionDays: 60,
            defaultProxyMode: .systemDefault,
            upstreamProxyOverrides: [
                .bailian: .direct,
                .openAI: .custom(host: "127.0.0.1", port: 7890, scheme: .http),
            ],
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-main",
                    displayName: "OpenAI Official",
                    baseURL: URL(string: "https://api.openai.com")!,
                    models: ["gpt-4o", "gpt-4o-mini"]
                ),
                OpenAIAccountConfig(
                    id: "openai-relay",
                    displayName: "Custom Relay",
                    baseURL: URL(string: "https://relay.example.com/v1")!,
                    models: ["gpt-5"],
                    proxyOverride: .direct
                ),
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bailian-cn",
                    displayName: "Bailian Domestic",
                    baseURL: BailianRegionPreset.domestic.baseURL,
                    models: ["qwen3-coder-plus", "glm-4.7"]
                ),
                BailianAccountConfig(
                    id: "bailian-intl",
                    displayName: "Bailian International",
                    baseURL: URL(string: "https://custom-bailian.example.com/")!,
                    models: ["qwen3-max"],
                    proxyOverride: .systemDefault
                ),
            ],
            primaryAccountIDs: [
                .openAI: "openai-relay",
                .bailian: "bailian-cn",
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "rule-qwen",
                    pattern: "qwen*",
                    upstreamType: .bailian,
                    targetAccountID: "bailian-cn",
                    targetModel: "qwen3-coder-plus"
                ),
            ]
        )

        let credentials = RelayCredentials(
            localBearerToken: "local-secret-bearer-token-999",
            openAIAPIKeys: [
                "openai-main": "sk-openai-main-secret-key",
                "openai-relay": "sk-openai-relay-secret-key",
            ],
            bailianAPIKeys: [
                "bailian-cn": "sk-sp-bailian-cn-secret-key",
                "bailian-intl": "sk-sp-bailian-intl-secret-key",
            ]
        )

        try store.save(config: persistedConfig, credentials: credentials)

        // 1. Verify config.json exists and contains NO secret tokens or API keys.
        #expect(FileManager.default.fileExists(atPath: store.configFileURL.path))
        let rawConfigText = try String(contentsOf: store.configFileURL, encoding: .utf8)
        for secret in [
            "local-secret-bearer-token-999",
            "sk-openai-main-secret-key",
            "sk-openai-relay-secret-key",
            "sk-sp-bailian-cn-secret-key",
            "sk-sp-bailian-intl-secret-key",
        ] {
            #expect(!rawConfigText.contains(secret))
        }

        // 2. Verify credentials.json exists and has strict 0600 POSIX permissions.
        #expect(FileManager.default.fileExists(atPath: store.credentialsFileURL.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: store.credentialsFileURL.path)
        let perms = try #require(attrs[.posixPermissions] as? NSNumber)
        #expect((perms.intValue & 0o777) == 0o600)

        // 3. Verify no stray temp files left behind in dataDirectory.
        let contents = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(contents.filter { $0.contains(".tmp") }.isEmpty)

        // 4. Reload through a fresh store instance and verify full fidelity + Bailian presets.
        let reloadedStore = RelayConfigStore(dataDirectory: tempDir)
        let reloadedConfig = try reloadedStore.loadConfig()
        let reloadedCreds = try reloadedStore.loadCredentials()
        #expect(reloadedConfig == persistedConfig)
        #expect(reloadedCreds == credentials)

        // Verify Bailian single base URL derivation (/compatible-mode/v1 & /apps/anthropic) and presets.
        #expect(BailianRegionPreset.domestic.openAIBaseURL.absoluteString == "https://dashscope.aliyuncs.com/compatible-mode/v1")
        #expect(BailianRegionPreset.domestic.anthropicBaseURL.absoluteString == "https://dashscope.aliyuncs.com/apps/anthropic")
        #expect(BailianRegionPreset.international.openAIBaseURL.absoluteString == "https://dashscope-intl.aliyuncs.com/compatible-mode/v1")
        #expect(BailianRegionPreset.international.anthropicBaseURL.absoluteString == "https://dashscope-intl.aliyuncs.com/apps/anthropic")

        let cnAccount = try #require(reloadedConfig.bailianAccounts.first { $0.id == "bailian-cn" })
        #expect(cnAccount.effectiveOpenAIBaseURL == BailianRegionPreset.domestic.openAIBaseURL)
        #expect(cnAccount.effectiveAnthropicBaseURL == BailianRegionPreset.domestic.anthropicBaseURL)

        let intlAccount = try #require(reloadedConfig.bailianAccounts.first { $0.id == "bailian-intl" })
        #expect(intlAccount.effectiveOpenAIBaseURL.absoluteString == "https://custom-bailian.example.com/compatible-mode/v1")
        #expect(intlAccount.effectiveAnthropicBaseURL.absoluteString == "https://custom-bailian.example.com/apps/anthropic")

        // Verify legacy persisted Bailian JSON (region + customOpenAIBaseURL/customAnthropicBaseURL) decodes cleanly.
        let legacyJSON = Data("""
        {"id":"legacy-bl","displayName":"Legacy","region":"international","customAnthropicBaseURL":"https://legacy.example.com/apps/anthropic","isEnabled":true,"models":[]}
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(BailianAccountConfig.self, from: legacyJSON)
        #expect(decodedLegacy.baseURL.absoluteString == "https://legacy.example.com")
        #expect(decodedLegacy.effectiveOpenAIBaseURL.absoluteString == "https://legacy.example.com/compatible-mode/v1")
        #expect(decodedLegacy.effectiveAnthropicBaseURL.absoluteString == "https://legacy.example.com/apps/anthropic")

        // Verify loading combined RelayGatewayConfig applies localAuthEnabled + credentials.
        let gatewayConfig = try reloadedStore.loadGatewayConfig()
        #expect(gatewayConfig.localBearerToken == "local-secret-bearer-token-999")
        #expect(gatewayConfig.openAIAccounts.count == 2)
        #expect(gatewayConfig.bailianAccounts.count == 2)
        #expect(gatewayConfig.credentials.bailianAPIKeys["bailian-cn"] == "sk-sp-bailian-cn-secret-key")
    }

    @Test("Explicit path prefixes override root rules, strip local prefixes, and root model rules support ordered prefix/wildcard matching, alias rewriting, protocol mismatch, and GET /v1/models")
    func explicitPrefixesRootRulesAliasRewriteProtocolMismatchAndModels() async throws {
        let openAIStub = StubHTTPServer { recorded, writer in
            let body = try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]
            let model = body?["model"] as? String ?? "unknown"
            let reply = """
            {"id":"chatcmpl-openai","object":"chat.completion","model":"\(model)","choices":[{"index":0,"message":{"role":"assistant","content":"from-openai"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}
            """
            try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(reply.utf8))
        }
        let bailianOpenAIStub = StubHTTPServer { recorded, writer in
            let body = try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]
            let model = body?["model"] as? String ?? "unknown"
            let reply = """
            {"id":"chatcmpl-bailian","object":"chat.completion","model":"\(model)","choices":[{"index":0,"message":{"role":"assistant","content":"from-bailian"},"finish_reason":"stop"}],"usage":{"prompt_tokens":20,"completion_tokens":8}}
            """
            try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(reply.utf8))
        }
        let chatGPTStub = StubHTTPServer { recorded, writer in
            let body = try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]
            let model = body?["model"] as? String ?? "gpt-5-codex"
            let sse = """
            event: response.created
            data: {"type":"response.created","response":{"id":"resp_routing_1","model":"\(model)","created_at":1760000000,"status":"in_progress"}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"from-chatgpt"}

            event: response.completed
            data: {"type":"response.completed","response":{"id":"resp_routing_1","model":"\(model)","created_at":1760000000,"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"from-chatgpt"}]}],"usage":{"input_tokens":12,"output_tokens":4,"total_tokens":16}}}

            """
            try await writer.send(status: .ok, headers: [("Content-Type", "text/event-stream")], body: Data(sse.utf8))
        }

        try await openAIStub.start()
        try await bailianOpenAIStub.start()
        try await chatGPTStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-routing-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: true,
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "oa-1",
                    displayName: "OpenAI Primary",
                    baseURL: openAIStub.baseURL,
                    models: ["gpt-4o", "gpt-4o-mini"]
                ),
                OpenAIAccountConfig(
                    id: "oa-2",
                    displayName: "OpenAI Secondary",
                    baseURL: openAIStub.baseURL,
                    models: ["gpt-4.1"]
                ),
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bl-cn",
                    displayName: "Bailian CN",
                    baseURL: bailianOpenAIStub.baseURL,
                    models: ["qwen3-coder-plus", "glm-4.7"]
                ),
                BailianAccountConfig(
                    id: "bl-disabled",
                    displayName: "Bailian Disabled",
                    baseURL: BailianRegionPreset.international.baseURL,
                    isEnabled: false,
                    models: ["hidden-model"]
                ),
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-1",
                    displayName: "ChatGPT Sub",
                    baseURL: chatGPTStub.baseURL,
                    models: ["gpt-5-codex"]
                ),
            ],
            primaryAccountIDs: [
                .openAI: "oa-1",
                .bailian: "bl-cn",
                .chatGPT: "cg-1",
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .openAI,
                anthropicMessages: .bailian
            ),
            routingRules: [
                // Ordered rule 1: exact/specific alias before general wildcard
                ModelRoutingRule(
                    id: "r-codex",
                    pattern: "*-codex",
                    upstreamType: .chatGPT
                ),
                ModelRoutingRule(
                    id: "r-fast-alias",
                    pattern: "fast-coder",
                    upstreamType: .bailian,
                    targetModel: "qwen3-coder-plus"
                ),
                ModelRoutingRule(
                    id: "r-qwen-prefix",
                    pattern: "qwen",
                    upstreamType: .bailian
                ),
                ModelRoutingRule(
                    id: "r-oa-secondary",
                    pattern: "gpt-4.1*",
                    upstreamType: .openAI,
                    targetAccountID: "oa-2"
                ),
            ]
        )

        let creds = RelayCredentials(
            localBearerToken: "routing-local-token",
            openAIAPIKeys: [
                "oa-1": "sk-oa-1-secret",
                "oa-2": "sk-oa-2-secret",
            ],
            bailianAPIKeys: [
                "bl-cn": "sk-sp-bl-cn-secret",
                "bl-disabled": "sk-sp-disabled",
            ],
            chatGPTTokens: [
                "cg-1": ChatGPTOAuthCredential(accessToken: "cg-access-token"),
            ]
        )

        let store = RelayConfigStore(dataDirectory: tempDir)
        try store.save(config: persisted, credentials: creds)
        let loadedConfig = try store.loadGatewayConfig()

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: loadedConfig, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            // 1. Explicit prefix /openai/v1/chat/completions overrides root "qwen" rule and strips /openai prefix.
            var explicitOpenAI = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/openai/v1/chat/completions?debug=1")!)
            explicitOpenAI.httpMethod = "POST"
            explicitOpenAI.setValue("application/json", forHTTPHeaderField: "Content-Type")
            explicitOpenAI.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            explicitOpenAI.httpBody = Data("""
            {"model":"qwen3-coder-plus","messages":[{"role":"user","content":"hi"}]}
            """.utf8)
            let (_, resp1) = try await client.data(for: explicitOpenAI)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)

            let oaReq1 = try #require(openAIStub.recordedRequests.last)
            #expect(oaReq1.uri == "/v1/chat/completions?debug=1")
            #expect(oaReq1.headerValue("Authorization") == "Bearer sk-oa-1-secret")
            #expect(bailianOpenAIStub.recordedRequests.isEmpty)

            // 2. Explicit prefix /bailian/v1/chat/completions strips /bailian and routes to Bailian OpenAI base URL (/compatible-mode/v1 + /v1/... deduplicated).
            var explicitBailian = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/bailian/v1/chat/completions")!)
            explicitBailian.httpMethod = "POST"
            explicitBailian.setValue("application/json", forHTTPHeaderField: "Content-Type")
            explicitBailian.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            explicitBailian.httpBody = Data("""
            {"model":"gpt-4o","messages":[{"role":"user","content":"hi"}]}
            """.utf8)
            let (_, resp2) = try await client.data(for: explicitBailian)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)

            let blReq1 = try #require(bailianOpenAIStub.recordedRequests.last)
            #expect(blReq1.uri == "/compatible-mode/v1/chat/completions")
            #expect(blReq1.headerValue("Authorization") == "Bearer sk-sp-bl-cn-secret")

            // 3. Root /v1/chat/completions with alias rule ("fast-coder" -> bailian + targetModel "qwen3-coder-plus").
            var aliasReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            aliasReq.httpMethod = "POST"
            aliasReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            aliasReq.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            aliasReq.httpBody = Data("""
            {"model":"fast-coder","messages":[{"role":"user","content":"alias test"}]}
            """.utf8)
            let (_, resp3) = try await client.data(for: aliasReq)
            #expect((resp3 as? HTTPURLResponse)?.statusCode == 200)

            let blReq2 = try #require(bailianOpenAIStub.recordedRequests.last)
            let blReq2JSON = try #require(JSONSerialization.jsonObject(with: blReq2.body) as? [String: Any])
            #expect(blReq2JSON["model"] as? String == "qwen3-coder-plus")

            // 4. Root /v1/chat/completions matching wildcard rule with explicit targetAccountID ("gpt-4.1-mini" -> oa-2).
            var secondaryReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            secondaryReq.httpMethod = "POST"
            secondaryReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            secondaryReq.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            secondaryReq.httpBody = Data("""
            {"model":"gpt-4.1-mini","messages":[{"role":"user","content":"secondary"}]}
            """.utf8)
            let (_, resp4) = try await client.data(for: secondaryReq)
            #expect((resp4 as? HTTPURLResponse)?.statusCode == 200)

            let oaReq2 = try #require(openAIStub.recordedRequests.last)
            #expect(oaReq2.headerValue("Authorization") == "Bearer sk-oa-2-secret")

            // 5. Explicit /chatgpt/v1/chat/completions translates to ChatGPT Responses (/responses) and returns Chat Completions JSON.
            var translatedExplicit = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/chatgpt/v1/chat/completions")!)
            translatedExplicit.httpMethod = "POST"
            translatedExplicit.setValue("application/json", forHTTPHeaderField: "Content-Type")
            translatedExplicit.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            translatedExplicit.httpBody = Data("""
            {"model":"gpt-5-codex","messages":[{"role":"user","content":"hello"}]}
            """.utf8)
            let (translatedData1, translatedResp1) = try await client.data(for: translatedExplicit)
            #expect((translatedResp1 as? HTTPURLResponse)?.statusCode == 200)
            let translatedJSON1 = try #require(JSONSerialization.jsonObject(with: translatedData1) as? [String: Any])
            #expect(translatedJSON1["object"] as? String == "chat.completion")
            #expect(chatGPTStub.recordedRequests.count == 1)
            #expect(chatGPTStub.recordedRequests[0].uri == "/responses")

            // 6. Root /v1/chat/completions matching "*-codex" -> chatGPT rule also translates to Responses.
            var translatedRule = URLRequest(url: address.baseURL.appendingPathComponent("v1/chat/completions"))
            translatedRule.httpMethod = "POST"
            translatedRule.setValue("application/json", forHTTPHeaderField: "Content-Type")
            translatedRule.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            translatedRule.httpBody = Data("""
            {"model":"gpt-5-codex","messages":[{"role":"user","content":"hello"}]}
            """.utf8)
            let (translatedData2, translatedResp2) = try await client.data(for: translatedRule)
            #expect((translatedResp2 as? HTTPURLResponse)?.statusCode == 200)
            let translatedJSON2 = try #require(JSONSerialization.jsonObject(with: translatedData2) as? [String: Any])
            #expect(translatedJSON2["object"] as? String == "chat.completion")
            #expect(chatGPTStub.recordedRequests.count == 2)

            // 6b. Anthropic Messages routed to ChatGPT still returns 400 protocol_mismatch without hitting upstream.
            var mismatchExplicit = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/chatgpt/v1/messages")!)
            mismatchExplicit.httpMethod = "POST"
            mismatchExplicit.setValue("application/json", forHTTPHeaderField: "Content-Type")
            mismatchExplicit.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            mismatchExplicit.httpBody = Data("""
            {"model":"gpt-5-codex","messages":[{"role":"user","content":"hello"}]}
            """.utf8)
            let (mismatchData1, mismatchResp1) = try await client.data(for: mismatchExplicit)
            #expect((mismatchResp1 as? HTTPURLResponse)?.statusCode == 400)
            let mismatchJSON1 = try #require(JSONSerialization.jsonObject(with: mismatchData1) as? [String: Any])
            let mismatchErr1 = try #require(mismatchJSON1["error"] as? [String: Any])
            #expect(mismatchErr1["type"] as? String == "protocol_mismatch")

            var mismatchRule = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages"))
            mismatchRule.httpMethod = "POST"
            mismatchRule.setValue("application/json", forHTTPHeaderField: "Content-Type")
            mismatchRule.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            mismatchRule.httpBody = Data("""
            {"model":"gpt-5-codex","messages":[{"role":"user","content":"hello"}]}
            """.utf8)
            let (mismatchData2, mismatchResp2) = try await client.data(for: mismatchRule)
            #expect((mismatchResp2 as? HTTPURLResponse)?.statusCode == 400)
            let mismatchJSON2 = try #require(JSONSerialization.jsonObject(with: mismatchData2) as? [String: Any])
            let mismatchErr2 = try #require(mismatchJSON2["error"] as? [String: Any])
            #expect(mismatchErr2["type"] as? String == "protocol_mismatch")
            #expect(chatGPTStub.recordedRequests.count == 2)

            // 7. GET /v1/models requires local auth and returns aggregated enabled+credentialed models and concrete aliases (excluding disabled accounts and bare prefix patterns like "qwen").
            let modelsURL = address.baseURL.appendingPathComponent("v1/models")
            let (_, unauthModelsResp) = try await client.data(from: modelsURL)
            #expect((unauthModelsResp as? HTTPURLResponse)?.statusCode == 401)

            var modelsReq = URLRequest(url: modelsURL)
            modelsReq.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            let (modelsData, modelsResp) = try await client.data(for: modelsReq)
            #expect((modelsResp as? HTTPURLResponse)?.statusCode == 200)
            let modelsJSON = try #require(JSONSerialization.jsonObject(with: modelsData) as? [String: Any])
            #expect(modelsJSON["object"] as? String == "list")
            let dataEntries = try #require(modelsJSON["data"] as? [[String: Any]])
            let modelIDs = Set(dataEntries.compactMap { $0["id"] as? String })
            #expect(modelIDs.contains("gpt-4o"))
            #expect(modelIDs.contains("gpt-4o-mini"))
            #expect(modelIDs.contains("gpt-4.1"))
            #expect(modelIDs.contains("qwen3-coder-plus"))
            #expect(modelIDs.contains("glm-4.7"))
            #expect(modelIDs.contains("fast-coder"))
            #expect(modelIDs.contains("gpt-5-codex"))
            #expect(!modelIDs.contains("hidden-model"))
            #expect(!modelIDs.contains("qwen"))

            // Explicit prefix GET /bailian/v1/models filters to Bailian models only.
            var bailianModelsReq = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/bailian/v1/models")!)
            bailianModelsReq.setValue("Bearer routing-local-token", forHTTPHeaderField: "Authorization")
            let (blModelsData, blModelsResp) = try await client.data(for: bailianModelsReq)
            #expect((blModelsResp as? HTTPURLResponse)?.statusCode == 200)
            let blModelsJSON = try #require(JSONSerialization.jsonObject(with: blModelsData) as? [String: Any])
            let blModelIDs = Set((blModelsJSON["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
            #expect(blModelIDs.contains("qwen3-coder-plus"))
            #expect(blModelIDs.contains("fast-coder"))
            #expect(!blModelIDs.contains("gpt-4o"))

            // Verify alias request was recorded with requestedModel="fast-coder", mappedModel="qwen3-coder-plus", upstream=.bailian.
            let history = try await gateway.queryRequestHistory(limit: 20)
            let aliasRecord = try #require(history.first { $0.requestedModel == "fast-coder" })
            #expect(aliasRecord.mappedModel == "qwen3-coder-plus")
            #expect(aliasRecord.upstreamType == .bailian)
            #expect(aliasRecord.accountID == "bl-cn")
            #expect(aliasRecord.route == "rule:fast-coder")

            let secondaryRecord = try #require(history.first { $0.requestedModel == "gpt-4.1-mini" })
            #expect(secondaryRecord.upstreamType == .openAI)
            #expect(secondaryRecord.accountID == "oa-2")

            let mismatchRecords = history.filter { $0.statusCode == 400 && $0.upstreamType == .chatGPT }
            #expect(mismatchRecords.count == 2)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await openAIStub.stop()
            try? await bailianOpenAIStub.stop()
            try? await chatGPTStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await openAIStub.stop()
            try? await bailianOpenAIStub.stop()
            try? await chatGPTStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("POST /v1/responses forwards HTTP SSE and non-streaming natively and records exact usage, TTFT, and tok/s")
    func openAIResponsesStreamingAndNonStreamingMetrics() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))
        let (releaseSecondPhase, releaseContinuation) = AsyncStream<Void>.makeStream()

        let stub = StubHTTPServer { recorded, writer in
            let body = (try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]) ?? [:]
            let isStream = (body["stream"] as? Bool) ?? false

            if isStream {
                try await writer.writeHead(
                    status: .ok,
                    headers: [("Content-Type", "text/event-stream")]
                )
                // Lifecycle events must NOT trigger TTFT.
                clock.advance(by: 0.10)
                try await writer.writeChunk("event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_stream_1\",\"model\":\"gpt-5-2026\"}}\n\n")
                try await writer.writeChunk("event: response.in_progress\ndata: {\"type\":\"response.in_progress\",\"response\":{\"id\":\"resp_stream_1\"}}\n\n")
                try await writer.writeChunk("event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"\"}\n\n")

                // First effective reasoning summary delta at t = +0.30s triggers TTFT = 300ms.
                clock.advance(by: 0.20)
                try await writer.writeChunk("event: response.reasoning_summary_text.delta\ndata: {\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"Planning...\"}\n\n")

                for await _ in releaseSecondPhase {
                    break
                }

                // Client advanced clock by +2.0s before releasing.
                try await writer.writeChunk("event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"Final answer\"}\n\n")
                try await writer.writeChunk("event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_stream_1\",\"model\":\"gpt-5-2026\",\"usage\":{\"input_tokens\":240,\"output_tokens\":120,\"input_tokens_details\":{\"cached_tokens\":60}}}}\n\n")
                try await writer.finish()
            } else {
                clock.advance(by: 0.50)
                let reply = """
                {"id":"resp_nonstream_1","object":"response","model":"gpt-5-2026","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":80,"output_tokens":40,"input_tokens_details":{"cached_tokens":20}}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(reply.utf8)
                )
            }
        }
        try await stub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-responses-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                openAIAccounts: [
                    OpenAIAccountConfig(id: "oa-resp", baseURL: stub.baseURL, models: ["gpt-5"])
                ],
                defaultUpstreams: ProtocolDefaultUpstreams(responses: .openAI)
            ),
            credentials: RelayCredentials(openAIAPIKeys: ["oa-resp": "sk-resp-key"]),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let responsesURL = address.baseURL.appendingPathComponent("v1/responses")

            // 1. Streaming SSE Responses request
            let streamPayload = Data("""
            {"model":"gpt-5","stream":true,"input":"explain routing"}
            """.utf8)
            var streamReq = URLRequest(url: responsesURL)
            streamReq.httpMethod = "POST"
            streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            streamReq.httpBody = streamPayload

            let (bytes, streamResp) = try await client.bytes(for: streamReq)
            #expect((streamResp as? HTTPURLResponse)?.statusCode == 200)

            var sawPlanning = false
            var sawFinal = false
            for try await line in bytes.lines {
                if !sawPlanning && line.contains("Planning...") {
                    sawPlanning = true
                    clock.advance(by: 2.0)
                    releaseContinuation.yield()
                    releaseContinuation.finish()
                }
                if line.contains("Final answer") {
                    sawFinal = true
                }
            }
            #expect(sawPlanning == true)
            #expect(sawFinal == true)

            // Verify raw body forwarded untouched (no stream_options injected into Responses API).
            let recordedStream = try #require(stub.recordedRequests.first)
            #expect(recordedStream.uri == "/v1/responses")
            #expect(recordedStream.body == streamPayload)

            // 2. Non-streaming Responses request
            var nonStreamReq = URLRequest(url: responsesURL)
            nonStreamReq.httpMethod = "POST"
            nonStreamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            nonStreamReq.httpBody = Data("""
            {"model":"gpt-5","input":"ping"}
            """.utf8)
            let (nonStreamData, nonStreamResp) = try await client.data(for: nonStreamReq)
            #expect((nonStreamResp as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: nonStreamData, encoding: .utf8)?.contains("resp_nonstream_1") == true)

            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)

            // Most recent first: non-streaming
            let nonStreamMetric = history[0]
            #expect(nonStreamMetric.protocolKind == .openAIResponses)
            #expect(nonStreamMetric.isStreaming == false)
            #expect(nonStreamMetric.ttftMs == nil)
            #expect(nonStreamMetric.inputTokens == 80)
            #expect(nonStreamMetric.outputTokens == 40)
            #expect(nonStreamMetric.cachedTokens == 20)
            #expect(abs(nonStreamMetric.durationMs - 500.0) < 0.01)
            #expect(abs((nonStreamMetric.tokensPerSecond ?? -1) - 80.0) < 0.01)
            #expect(nonStreamMetric.tokensPerSecondBasis == .nonStreamingTotalDuration)

            // Second: streaming
            let streamMetric = history[1]
            #expect(streamMetric.protocolKind == .openAIResponses)
            #expect(streamMetric.isStreaming == true)
            #expect(streamMetric.requestedModel == "gpt-5")
            #expect(streamMetric.mappedModel == "gpt-5-2026")
            #expect(streamMetric.inputTokens == 240)
            #expect(streamMetric.outputTokens == 120)
            #expect(streamMetric.cachedTokens == 60)
            #expect(abs((streamMetric.ttftMs ?? -1) - 300.0) < 0.01)
            #expect(abs(streamMetric.durationMs - 2300.0) < 0.01)
            #expect(abs((streamMetric.tokensPerSecond ?? -1) - 60.0) < 0.01)
            #expect(streamMetric.tokensPerSecondBasis == .generationWindow)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("POST /v1/messages (streaming & non-streaming) and POST /v1/messages/count_tokens forward natively and record Anthropic cache creation/read usage")
    func anthropicMessagesAndCountTokensPassthroughAndMetrics() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))
        let (releaseSecondPhase, releaseContinuation) = AsyncStream<Void>.makeStream()

        let bailianAnthropicStub = StubHTTPServer { recorded, writer in
            if recorded.uri.contains("/v1/messages/count_tokens") {
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"input_tokens\":321}".utf8)
                )
                return
            }

            let body = (try? JSONSerialization.jsonObject(with: recorded.body) as? [String: Any]) ?? [:]
            let isStream = (body["stream"] as? Bool) ?? false

            if isStream {
                try await writer.writeHead(
                    status: .ok,
                    headers: [("Content-Type", "text/event-stream")]
                )
                // message_start + content_block_start + ping must NOT trigger TTFT.
                clock.advance(by: 0.15)
                try await writer.writeChunk("event: message_start\ndata: {\"type\":\"message_start\",\"message\":{\"id\":\"msg_s1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"qwen3-coder-plus\",\"usage\":{\"input_tokens\":100,\"cache_creation_input_tokens\":40,\"cache_read_input_tokens\":60,\"output_tokens\":1}}}\n\n")
                try await writer.writeChunk("event: content_block_start\ndata: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"thinking\",\"thinking\":\"\"}}\n\n")
                try await writer.writeChunk("event: ping\ndata: {\"type\":\"ping\"}\n\n")

                // First effective thinking_delta at t = +0.40s triggers TTFT = 400ms.
                clock.advance(by: 0.25)
                try await writer.writeChunk("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"Analyzing...\"}}\n\n")

                for await _ in releaseSecondPhase {
                    break
                }

                // Client advanced clock by +1.0s before releasing.
                try await writer.writeChunk("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":1,\"delta\":{\"type\":\"text_delta\",\"text\":\"Here is the fix\"}}\n\n")
                try await writer.writeChunk("event: message_delta\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":50}}\n\n")
                try await writer.writeChunk("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")
                try await writer.finish()
            } else {
                clock.advance(by: 0.50)
                let reply = """
                {"id":"msg_ns1","type":"message","role":"assistant","model":"qwen3-coder-plus","content":[{"type":"text","text":"Done"}],"stop_reason":"end_turn","usage":{"input_tokens":25,"cache_creation_input_tokens":15,"cache_read_input_tokens":35,"output_tokens":20}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(reply.utf8)
                )
            }
        }
        try await bailianAnthropicStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-anthropic-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                localAuthEnabled: true,
                bailianAccounts: [
                    BailianAccountConfig(
                        id: "bl-anthro",
                        displayName: "Bailian Anthropic",
                        baseURL: bailianAnthropicStub.baseURL,
                        models: ["qwen3-coder-plus"]
                    ),
                ],
                routingRules: [
                    ModelRoutingRule(
                        id: "r-claude",
                        pattern: "claude-*",
                        upstreamType: .bailian,
                        targetModel: "qwen3-coder-plus"
                    ),
                ]
            ),
            credentials: RelayCredentials(
                localBearerToken: "anthro-local-token",
                bailianAPIKeys: ["bl-anthro": "sk-sp-bailian-anthro"]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            // 1. Streaming Anthropic Messages via explicit prefix /bailian/anthropic/v1/messages?beta=true
            var streamReq = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/bailian/anthropic/v1/messages?beta=true")!)
            streamReq.httpMethod = "POST"
            streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            streamReq.setValue("Bearer anthro-local-token", forHTTPHeaderField: "Authorization")
            streamReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            streamReq.setValue("prompt-caching-2024-07-31", forHTTPHeaderField: "anthropic-beta")
            streamReq.httpBody = Data("""
            {"model":"qwen3-coder-plus","max_tokens":256,"stream":true,"messages":[{"role":"user","content":"debug"}]}
            """.utf8)

            let (bytes, streamResp) = try await client.bytes(for: streamReq)
            #expect((streamResp as? HTTPURLResponse)?.statusCode == 200)

            var sawThinking = false
            var sawText = false
            for try await line in bytes.lines {
                if !sawThinking && line.contains("Analyzing...") {
                    sawThinking = true
                    clock.advance(by: 1.0)
                    releaseContinuation.yield()
                    releaseContinuation.finish()
                }
                if line.contains("Here is the fix") {
                    sawText = true
                }
            }
            #expect(sawThinking == true)
            #expect(sawText == true)

            let recordedStream = try #require(bailianAnthropicStub.recordedRequests.first)
            #expect(recordedStream.uri == "/apps/anthropic/v1/messages?beta=true")
            #expect(recordedStream.headerValue("x-api-key") == "sk-sp-bailian-anthro")
            #expect(recordedStream.headerValue("Authorization") == nil)
            #expect(recordedStream.headerValue("anthropic-version") == "2023-06-01")
            #expect(recordedStream.headerValue("anthropic-beta") == "prompt-caching-2024-07-31")

            // 2. Non-streaming root POST /v1/messages with x-api-key local auth and alias rule ("claude-sonnet-4" -> "qwen3-coder-plus")
            var nonStreamReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages"))
            nonStreamReq.httpMethod = "POST"
            nonStreamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            nonStreamReq.setValue("anthro-local-token", forHTTPHeaderField: "x-api-key")
            nonStreamReq.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            nonStreamReq.httpBody = Data("""
            {"model":"claude-sonnet-4","max_tokens":128,"messages":[{"role":"user","content":"hi"}]}
            """.utf8)

            let (nsData, nsResp) = try await client.data(for: nonStreamReq)
            #expect((nsResp as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: nsData, encoding: .utf8)?.contains("msg_ns1") == true)

            let recordedNS = bailianAnthropicStub.recordedRequests[1]
            #expect(recordedNS.uri == "/apps/anthropic/v1/messages")
            #expect(recordedNS.headerValue("x-api-key") == "sk-sp-bailian-anthro")
            let nsReqJSON = try #require(JSONSerialization.jsonObject(with: recordedNS.body) as? [String: Any])
            #expect(nsReqJSON["model"] as? String == "qwen3-coder-plus")

            // 3. POST /v1/messages/count_tokens passthrough with alias rewrite (and does not add inference metric row).
            var countReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages/count_tokens"))
            countReq.httpMethod = "POST"
            countReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            countReq.setValue("anthro-local-token", forHTTPHeaderField: "x-api-key")
            countReq.httpBody = Data("""
            {"model":"claude-sonnet-4","messages":[{"role":"user","content":"count me"}]}
            """.utf8)

            let (countData, countResp) = try await client.data(for: countReq)
            #expect((countResp as? HTTPURLResponse)?.statusCode == 200)
            let countJSON = try #require(JSONSerialization.jsonObject(with: countData) as? [String: Any])
            #expect(countJSON["input_tokens"] as? Int == 321)

            let recordedCount = bailianAnthropicStub.recordedRequests[2]
            #expect(recordedCount.uri == "/apps/anthropic/v1/messages/count_tokens")
            let countReqJSON = try #require(JSONSerialization.jsonObject(with: recordedCount.body) as? [String: Any])
            #expect(countReqJSON["model"] as? String == "qwen3-coder-plus")

            // 4. Explicit prefix POST /bailian/anthropic/v1/messages/count_tokens passthrough.
            var explicitCountReq = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/bailian/anthropic/v1/messages/count_tokens")!)
            explicitCountReq.httpMethod = "POST"
            explicitCountReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            explicitCountReq.setValue("anthro-local-token", forHTTPHeaderField: "x-api-key")
            explicitCountReq.httpBody = Data("{\"model\":\"qwen3-coder-plus\",\"messages\":[]}".utf8)
            let (_, explicitCountResp) = try await client.data(for: explicitCountReq)
            #expect((explicitCountResp as? HTTPURLResponse)?.statusCode == 200)

            // Verify SQLite persisted metrics (only the 2 inference requests, with cache creation & cache read tokens).
            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)

            let nsMetric = history[0]
            #expect(nsMetric.protocolKind == .anthropicMessages)
            #expect(nsMetric.upstreamType == .bailian)
            #expect(nsMetric.isStreaming == false)
            #expect(nsMetric.requestedModel == "claude-sonnet-4")
            #expect(nsMetric.mappedModel == "qwen3-coder-plus")
            #expect(nsMetric.route == "rule:claude-*")
            #expect(nsMetric.inputTokens == 25)
            #expect(nsMetric.outputTokens == 20)
            #expect(nsMetric.cacheCreationTokens == 15)
            #expect(nsMetric.cacheReadTokens == 35)
            #expect(nsMetric.cachedTokens == 50)
            #expect(nsMetric.ttftMs == nil)
            #expect(abs((nsMetric.tokensPerSecond ?? -1) - 40.0) < 0.01)
            #expect(nsMetric.tokensPerSecondBasis == .nonStreamingTotalDuration)

            let streamMetric = history[1]
            #expect(streamMetric.protocolKind == .anthropicMessages)
            #expect(streamMetric.upstreamType == .bailian)
            #expect(streamMetric.isStreaming == true)
            #expect(streamMetric.route == "prefix:/bailian/anthropic")
            #expect(streamMetric.inputTokens == 100)
            #expect(streamMetric.outputTokens == 50)
            #expect(streamMetric.cacheCreationTokens == 40)
            #expect(streamMetric.cacheReadTokens == 60)
            #expect(streamMetric.cachedTokens == 100)
            #expect(abs((streamMetric.ttftMs ?? -1) - 400.0) < 0.01)
            #expect(abs(streamMetric.durationMs - 1400.0) < 0.01)
            #expect(abs((streamMetric.tokensPerSecond ?? -1) - 50.0) < 0.01)
            #expect(streamMetric.tokensPerSecondBasis == .generationWindow)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await bailianAnthropicStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await bailianAnthropicStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("Per-upstream custom proxy and direct overrides route through configured HTTP proxy or bypass base proxy")
    func perUpstreamProxyAndDirectOverrides() async throws {
        // Stub HTTP proxy server: receives absolute-form HTTP proxy requests for non-resolvable target host.
        let stubProxy = StubHTTPServer { recorded, writer in
            let reply = """
            {"id":"chatcmpl-via-proxy","object":"chat.completion","model":"gpt-4o","choices":[{"index":0,"message":{"role":"assistant","content":"via-proxy"},"finish_reason":"stop"}],"usage":{"prompt_tokens":5,"completion_tokens":3}}
            """
            try await writer.send(
                status: .ok,
                headers: [
                    ("Content-Type", "application/json"),
                    ("x-proxy-received-uri", recorded.uri),
                ],
                body: Data(reply.utf8)
            )
        }

        // Stub direct upstream server: reached directly when proxyOverride == .direct.
        let directStub = StubHTTPServer { _, writer in
            let reply = """
            {"id":"chatcmpl-direct","object":"chat.completion","model":"qwen3-coder-plus","choices":[{"index":0,"message":{"role":"assistant","content":"direct-ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":6,"completion_tokens":4}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(reply.utf8)
            )
        }

        try await stubProxy.start()
        try await directStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-proxy-override-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        // Base session config simulates a system proxy pointing to stubProxy with no bypass list.
        let baseSessionConfig = URLSessionConfiguration.ephemeral
        baseSessionConfig.connectionProxyDictionary = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": stubProxy.port,
            "ExceptionsList": [] as [String],
        ]

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                upstreamProxyOverrides: [
                    .bailian: .direct,
                ],
                openAIAccounts: [
                    OpenAIAccountConfig(
                        id: "oa-proxied",
                        baseURL: URL(string: "http://upstream-proxy-target.invalid")!,
                        proxyOverride: .custom(host: "127.0.0.1", port: stubProxy.port, scheme: .http)
                    ),
                ],
                bailianAccounts: [
                    BailianAccountConfig(
                        id: "bl-direct",
                        baseURL: directStub.baseURL
                    ),
                ]
            ),
            credentials: RelayCredentials(
                openAIAPIKeys: ["oa-proxied": "sk-oa-proxy"],
                bailianAPIKeys: ["bl-direct": "sk-sp-bl-direct"]
            ),
            dataDirectory: tempDir
        )

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        let gateway = RelayGateway(config: config, urlSessionConfiguration: baseSessionConfig)
        let address = try await gateway.start()

        do {
            // 1. OpenAI account uses explicit custom HTTP proxy to reach unresolvable host via stubProxy.
            var proxiedReq = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/openai/v1/chat/completions")!)
            proxiedReq.httpMethod = "POST"
            proxiedReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            proxiedReq.httpBody = Data("{\"model\":\"gpt-4o\",\"messages\":[]}".utf8)

            let (proxiedData, proxiedResp) = try await client.data(for: proxiedReq)
            let proxiedHTTP = try #require(proxiedResp as? HTTPURLResponse)
            #expect(proxiedHTTP.statusCode == 200)
            #expect(String(data: proxiedData, encoding: .utf8)?.contains("via-proxy") == true)
            #expect(stubProxy.recordedRequests.count == 1)
            #expect(stubProxy.recordedRequests[0].uri.contains("upstream-proxy-target.invalid/v1/chat/completions"))

            // 2. Bailian account inherits upstream-level .direct override, bypassing the base proxy and hitting directStub.
            var directReq = URLRequest(url: URL(string: "\(address.baseURL.absoluteString)/bailian/v1/chat/completions")!)
            directReq.httpMethod = "POST"
            directReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            directReq.httpBody = Data("{\"model\":\"qwen3-coder-plus\",\"messages\":[]}".utf8)

            let (directData, directResp) = try await client.data(for: directReq)
            let directHTTP = try #require(directResp as? HTTPURLResponse)
            #expect(directHTTP.statusCode == 200)
            #expect(String(data: directData, encoding: .utf8)?.contains("direct-ok") == true)
            #expect(directStub.recordedRequests.count == 1)
            // Proxy must NOT have been hit for the direct request.
            #expect(stubProxy.recordedRequests.count == 1)

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stubProxy.stop()
            try? await directStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stubProxy.stop()
            try? await directStub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }

    @Test("Responses & Anthropic streaming without usage record nil tokens without estimation, and localAuthEnabled with missing token fails closed")
    func missingUsageDegradesToNilForResponsesAndAnthropicAndAuthFailsClosed() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))

        let stub = StubHTTPServer { recorded, writer in
            if recorded.uri.contains("/v1/responses") {
                try await writer.writeHead(status: .ok, headers: [("Content-Type", "text/event-stream")])
                clock.advance(by: 0.20)
                try await writer.writeChunk("event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"No usage text\"}\n\n")
                clock.advance(by: 0.30)
                try await writer.writeChunk("event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_no_usage\"}}\n\n")
                try await writer.finish()
            } else {
                try await writer.writeHead(status: .ok, headers: [("Content-Type", "text/event-stream")])
                clock.advance(by: 0.25)
                try await writer.writeChunk("event: content_block_delta\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"No usage anthropic\"}}\n\n")
                clock.advance(by: 0.25)
                try await writer.writeChunk("event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n")
                try await writer.finish()
            }
        }
        try await stub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-nullusage-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: clientConfig)

        // 1. Verify localAuthEnabled=true with missing token fails closed (401).
        let failClosedConfig = RelayGatewayConfig(
            persisted: RelayPersistedConfig(host: "127.0.0.1", port: 0, localAuthEnabled: true),
            credentials: RelayCredentials(localBearerToken: nil),
            dataDirectory: tempDir
        )
        let failClosedGateway = RelayGateway(config: failClosedConfig, clock: clock, urlSessionConfiguration: clientConfig)
        let failClosedAddr = try await failClosedGateway.start()
        let (_, failClosedResp) = try await client.data(from: failClosedAddr.baseURL.appendingPathComponent("v1/models"))
        #expect((failClosedResp as? HTTPURLResponse)?.statusCode == 401)
        try await failClosedGateway.stop()

        // 2. Verify Responses & Anthropic missing usage record nil tokens without estimation.
        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                openAIAccounts: [
                    OpenAIAccountConfig(id: "oa-1", baseURL: stub.baseURL, models: ["gpt-5"]),
                    // Enabled account WITHOUT credentials must not expose models in GET /v1/models.
                    OpenAIAccountConfig(id: "oa-nocreds", baseURL: stub.baseURL, models: ["uncredentialed-model"]),
                ],
                bailianAccounts: [
                    BailianAccountConfig(
                        id: "bl-1",
                        baseURL: stub.baseURL,
                        models: ["qwen3-coder-plus"]
                    ),
                ]
            ),
            credentials: RelayCredentials(
                openAIAPIKeys: ["oa-1": "sk-oa-1"],
                bailianAPIKeys: ["bl-1": "sk-sp-bl-1"]
            ),
            dataDirectory: tempDir
        )
        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: clientConfig)
        let address = try await gateway.start()

        do {
            let (modelsData, _) = try await client.data(from: address.baseURL.appendingPathComponent("v1/models"))
            let modelsJSON = try #require(JSONSerialization.jsonObject(with: modelsData) as? [String: Any])
            let modelIDs = Set((modelsJSON["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
            #expect(modelIDs.contains("gpt-5"))
            #expect(!modelIDs.contains("uncredentialed-model"))

            var respReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/responses"))
            respReq.httpMethod = "POST"
            respReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            respReq.httpBody = Data("{\"model\":\"gpt-5\",\"stream\":true,\"input\":\"hi\"}".utf8)
            let (_, r1) = try await client.data(for: respReq)
            #expect((r1 as? HTTPURLResponse)?.statusCode == 200)

            var msgReq = URLRequest(url: address.baseURL.appendingPathComponent("v1/messages"))
            msgReq.httpMethod = "POST"
            msgReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
            msgReq.httpBody = Data("{\"model\":\"qwen3-coder-plus\",\"stream\":true,\"max_tokens\":64,\"messages\":[]}".utf8)
            let (_, r2) = try await client.data(for: msgReq)
            #expect((r2 as? HTTPURLResponse)?.statusCode == 200)

            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 2)

            for record in history {
                #expect(record.isStreaming == true)
                #expect(record.inputTokens == nil)
                #expect(record.outputTokens == nil)
                #expect(record.cachedTokens == nil)
                #expect(record.cacheCreationTokens == nil)
                #expect(record.cacheReadTokens == nil)
                #expect(record.tokensPerSecond == nil)
                #expect(record.ttftMs != nil)
            }

            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            try? FileManager.default.removeItem(at: tempDir)
            throw error
        }
    }
}
