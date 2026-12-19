import Darwin
import Foundation
import RelayCore
import Testing

@Suite("RelayLiveConfigAndTools Integration")
struct RelayLiveConfigAndToolsIntegrationTests {
    private static func filePermissions(at url: URL) throws -> UInt16 {
        var statBuf = stat()
        guard stat(url.path, &statBuf) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return UInt16(statBuf.st_mode & 0o777)
    }

    private static func reserveEphemeralPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return Int(UInt16(bigEndian: boundAddr.sin_port))
    }

    private static func makeDirectSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        return URLSession(configuration: cfg)
    }

    @Test("Live config update smoothly rebinds port, hot-updates auth/routing/retention, preserves SQLite history, persists 0600 credentials, and rolls back on occupied port")
    func liveConfigUpdateRebindPersistenceAndRollback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-live-config-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseTime = Date(timeIntervalSince1970: 1_760_000_000)
        let clock = ManualClock(initialDate: baseTime)

        let openAIStub = StubHTTPServer { req, writer in
            let body = """
            {"id":"chatcmpl-oa","object":"chat.completion","model":"gpt-4.1","choices":[{"index":0,"message":{"role":"assistant","content":"from-openai"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":4,"total_tokens":14}}
            """
            try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
        }
        let bailianStub = StubHTTPServer { req, writer in
            let reqJSON = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any]
            let model = (reqJSON?["model"] as? String) ?? "unknown"
            let body = """
            {"id":"chatcmpl-bl","object":"chat.completion","model":"\(model)","choices":[{"index":0,"message":{"role":"assistant","content":"from-bailian"},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":6,"total_tokens":18}}
            """
            try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
        }
        let occupiedStub = StubHTTPServer()

        try await openAIStub.start()
        try await bailianStub.start()
        try await occupiedStub.start()
        defer {
            Task {
                try? await openAIStub.stop()
                try? await bailianStub.stop()
                try? await occupiedStub.stop()
            }
        }

        let initialPersisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            localAuthEnabled: false,
            retentionDays: 90,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "oa-1",
                    displayName: "OpenAI Primary",
                    baseURL: openAIStub.baseURL,
                    isEnabled: true
                )
            ],
            primaryAccountIDs: [.openAI: "oa-1"]
        )
        let initialCredentials = RelayCredentials(
            openAIAPIKeys: ["oa-1": "sk-openai-initial-secret"]
        )
        let initialConfig = RelayGatewayConfig(
            persisted: initialPersisted,
            credentials: initialCredentials,
            dataDirectory: tempDir
        )

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.connectionProxyDictionary = [:]

        let gateway = RelayGateway(
            config: initialConfig,
            clock: clock,
            urlSessionConfiguration: sessionConfig
        )
        let firstAddress = try await gateway.start()
        let client = Self.makeDirectSession()
        defer { client.invalidateAndCancel() }

        // 1. Send an initial request (day 0) and a second request 20 days later
        func sendChat(baseURL: URL, model: String, bearer: String?) async throws -> (Int, Data) {
            var req = URLRequest(url: baseURL.appendingPathComponent("v1/chat/completions"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let bearer {
                req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
            }
            req.httpBody = Data("{\"model\":\"\(model)\",\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}],\"stream\":false}".utf8)
            let (data, resp) = try await client.data(for: req)
            let http = try #require(resp as? HTTPURLResponse)
            return (http.statusCode, data)
        }

        let (s1, _) = try await sendChat(baseURL: firstAddress.baseURL, model: "gpt-4.1", bearer: nil)
        #expect(s1 == 200)

        clock.advance(by: 20 * 86_400)
        let (s2, _) = try await sendChat(baseURL: firstAddress.baseURL, model: "gpt-4.1", bearer: nil)
        #expect(s2 == 200)
        #expect(try await gateway.queryRequestHistory(limit: 10).count == 2)

        // 2. Apply live configuration update with new port, local auth enabled, Bailian + routing rule + alias, and retentionDays=7
        let newPort = try Self.reserveEphemeralPort()
        var updatedPersisted = initialPersisted
        updatedPersisted.port = newPort
        updatedPersisted.localAuthEnabled = true
        updatedPersisted.retentionDays = 7
        updatedPersisted.bailianAccounts = [
            BailianAccountConfig(
                id: "bl-1",
                displayName: "Bailian CN",
                baseURL: bailianStub.baseURL,
                isEnabled: true
            )
        ]
        updatedPersisted.primaryAccountIDs[.bailian] = "bl-1"
        updatedPersisted.routingRules = [
            ModelRoutingRule(
                id: "rule-qwen",
                pattern: "qwen*",
                upstreamType: .bailian,
                targetAccountID: "bl-1",
                targetModel: "qwen3-coder-plus",
                isEnabled: true
            )
        ]

        var updatedCredentials = initialCredentials
        updatedCredentials.localBearerToken = "rb_live_secret_token_999"
        updatedCredentials.bailianAPIKeys["bl-1"] = "sk-bailian-secret-xyz"

        let reboundAddress = try await gateway.applyConfiguration(
            persisted: updatedPersisted,
            credentials: updatedCredentials
        )
        #expect(reboundAddress?.port == newPort)
        #expect(await gateway.boundAddress?.port == newPort)
        let newBaseURL = try #require(reboundAddress?.baseURL)

        // Verify local auth is enforced immediately on new port
        let (unauthStatus, _) = try await sendChat(baseURL: newBaseURL, model: "qwen-fast", bearer: nil)
        #expect(unauthStatus == 401)

        // Verify authorized request hits new Bailian account via new routing rule & alias rewrite
        let (authStatus, authData) = try await sendChat(
            baseURL: newBaseURL,
            model: "qwen-fast",
            bearer: "rb_live_secret_token_999"
        )
        #expect(authStatus == 200)
        let respJSON = try #require((try? JSONSerialization.jsonObject(with: authData)) as? [String: Any])
        #expect(respJSON["model"] as? String == "qwen3-coder-plus")

        // Verify history from day 20 survived rebind while day 0 was pruned by retentionDays=7 (plus the new day 20 Bailian request = 2 records)
        let historyAfterUpdate = try await gateway.queryRequestHistory(limit: 10)
        #expect(historyAfterUpdate.count == 2)
        #expect(historyAfterUpdate.contains { $0.upstreamType == UpstreamType.bailian && $0.mappedModel == "qwen3-coder-plus" })
        #expect(historyAfterUpdate.contains { $0.upstreamType == UpstreamType.openAI })

        // Verify config.json (0644, no secrets) and credentials.json (0600) were persisted accurately
        let store = RelayConfigStore(dataDirectory: tempDir)
        #expect(try Self.filePermissions(at: store.configFileURL) == 0o644)
        #expect(try Self.filePermissions(at: store.credentialsFileURL) == 0o600)
        let configText = try String(contentsOf: store.configFileURL, encoding: .utf8)
        #expect(!configText.contains("rb_live_secret_token_999"))
        #expect(!configText.contains("sk-bailian-secret-xyz"))
        let reloaded = try store.loadGatewayConfig()
        #expect(reloaded.port == newPort)
        #expect(reloaded.localAuthEnabled == true)
        #expect(reloaded.localBearerToken == "rb_live_secret_token_999")
        #expect(reloaded.retentionDays == 7)
        #expect(reloaded.routingRules.count == 1)
        #expect(reloaded.bailianAccounts.count == 1)
        #expect(reloaded.credentials.bailianAPIKeys["bl-1"] == "sk-bailian-secret-xyz")

        // 3. Attempting to rebind to an already-occupied port fails cleanly and preserves existing running listener & config
        var conflictingPersisted = updatedPersisted
        conflictingPersisted.port = occupiedStub.port
        await #expect(throws: RelayGatewayError.failedToBindPort) {
            _ = try await gateway.applyConfiguration(
                persisted: conflictingPersisted,
                credentials: updatedCredentials
            )
        }
        #expect(await gateway.boundAddress?.port == newPort)
        #expect(await gateway.currentConfig().port == newPort)
        let (stillHealthyStatus, _) = try await sendChat(
            baseURL: newBaseURL,
            model: "qwen-fast",
            bearer: "rb_live_secret_token_999"
        )
        #expect(stillHealthyStatus == 200)

        // 4. Stopping gateway and calling clearHistory() wipes persisted SQLite history cleanly even while stopped
        try await gateway.stop()
        try await gateway.clearHistory()
        let emptyAfterClear = try await gateway.queryRequestHistory(filter: RequestLogFilter(timeRange: .all))
        #expect(emptyAfterClear.totalCount == 0)
    }

    @Test("Account connectivity tester probes OpenAI, Bailian OpenAI+Anthropic, and ChatGPT usage with auto-refresh, quota sync, and secret redaction")
    func accountConnectivityTestingAcrossAllUpstreams() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-connectivity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseTime = Date(timeIntervalSince1970: 1_760_100_000)
        let clock = ManualClock(initialDate: baseTime)

        let openAIStub = StubHTTPServer { req, writer in
            let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
            if req.uri == "/v1/models" && auth == "Bearer sk-openai-good-key" {
                let body = #"{"object":"list","data":[{"id":"gpt-4.1"},{"id":"o4-mini"}]}"#
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
            } else {
                let body = #"{"error":{"message":"Invalid API key sk-openai-bad-secret"}}"#
                try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
            }
        }

        let bailianStub = StubHTTPServer { req, writer in
            if req.uri == "/compatible-mode/v1/models" {
                let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
                if auth == "Bearer sk-bailian-good" || auth == "Bearer sk-bailian-half" {
                    let body = #"{"object":"list","data":[{"id":"qwen3-coder-plus"}]}"#
                    try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                } else {
                    try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(#"{"error":"unauthorized"}"#.utf8))
                }
                return
            }
            if req.uri == "/apps/anthropic/v1/messages/count_tokens" {
                let apiKey = req.headers.first { $0.0.lowercased() == "x-api-key" }?.1
                let version = req.headers.first { $0.0.lowercased() == "anthropic-version" }?.1
                if apiKey == "sk-bailian-good" && version != nil {
                    try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(#"{"input_tokens":7}"#.utf8))
                } else {
                    try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(#"{"error":{"message":"bad anthropic key sk-bailian-half"}}"#.utf8))
                }
                return
            }
            try await writer.send(status: .notFound, headers: [], body: Data())
        }

        let chatGPTStub = StubHTTPServer { req, writer in
            if req.uri == "/oauth/token" {
                let body = #"{"access_token":"cgpt-refreshed-token","refresh_token":"cgpt-refresh-2","expires_in":3600}"#
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                return
            }
            if req.uri == "/backend-api/wham/usage" {
                let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
                let acct = req.headers.first { $0.0.lowercased() == "chatgpt-account-id" }?.1
                if auth == "Bearer cgpt-refreshed-token" && acct == "org-cgpt-1" {
                    let body = """
                    {"plan_type":"pro","rate_limit":{"primary_window":{"used_percent":18,"limit_window_seconds":18000,"reset_after_seconds":7200},"secondary_window":{"used_percent":35,"limit_window_seconds":604800,"reset_after_seconds":200000}}}
                    """
                    try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                } else {
                    try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(#"{"detail":"token expired"}"#.utf8))
                }
                return
            }
            try await writer.send(status: .notFound, headers: [], body: Data())
        }

        try await openAIStub.start()
        try await bailianStub.start()
        try await chatGPTStub.start()
        defer {
            Task {
                try? await openAIStub.stop()
                try? await bailianStub.stop()
                try? await chatGPTStub.stop()
            }
        }

        let persisted = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(id: "oa-good", displayName: "OpenAI Good", baseURL: openAIStub.baseURL),
                OpenAIAccountConfig(id: "oa-bad", displayName: "OpenAI Bad", baseURL: openAIStub.baseURL),
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bl-good",
                    displayName: "Bailian Good",
                    baseURL: bailianStub.baseURL
                ),
                BailianAccountConfig(
                    id: "bl-half",
                    displayName: "Bailian Half",
                    baseURL: bailianStub.baseURL
                ),
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cgpt-1",
                    displayName: "ChatGPT Main",
                    email: "dev@example.com",
                    baseURL: chatGPTStub.baseURL.appendingPathComponent("backend-api/codex"),
                    usageURL: chatGPTStub.baseURL.appendingPathComponent("backend-api/wham/usage")
                )
            ],
            primaryAccountIDs: [.openAI: "oa-good", .bailian: "bl-good", .chatGPT: "cgpt-1"]
        )
        let credentials = RelayCredentials(
            openAIAPIKeys: ["oa-good": "sk-openai-good-key", "oa-bad": "sk-openai-bad-secret"],
            bailianAPIKeys: ["bl-good": "sk-bailian-good", "bl-half": "sk-bailian-half"],
            chatGPTTokens: [
                "cgpt-1": ChatGPTOAuthCredential(
                    accessToken: "cgpt-stale-token",
                    refreshToken: "cgpt-refresh-1",
                    accountID: "org-cgpt-1",
                    expiresAt: baseTime.addingTimeInterval(3600)
                )
            ]
        )

        let oauthConfig = ChatGPTOAuthConfiguration(
            issuerURL: chatGPTStub.baseURL,
            callbackPort: 0
        )
        let gatewayConfig = RelayGatewayConfig(
            persisted: persisted,
            credentials: credentials,
            chatGPTOAuth: oauthConfig,
            dataDirectory: tempDir
        )
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.connectionProxyDictionary = [:]

        let gateway = RelayGateway(
            config: gatewayConfig,
            clock: clock,
            urlSessionConfiguration: sessionConfig
        )

        // OpenAI reachable
        let oaGoodResult = await gateway.testAccountConnectivity(upstreamType: .openAI, accountID: "oa-good")
        #expect(oaGoodResult.isReachable == true)
        #expect(oaGoodResult.statusCode == 200)
        #expect(oaGoodResult.detail.contains("2"))
        #expect(oaGoodResult.discoveredModels == ["gpt-4.1", "o4-mini"])

        // OpenAI auth failure redacts API key
        let oaBadResult = await gateway.testAccountConnectivity(upstreamType: .openAI, accountID: "oa-bad")
        #expect(oaBadResult.isReachable == false)
        #expect(oaBadResult.statusCode == 401)
        #expect(!oaBadResult.detail.contains("sk-openai-bad-secret"))
        #expect(oaBadResult.discoveredModels.isEmpty)

        // Bailian full connectivity (OpenAI + Anthropic probes)
        let blGoodResult = await gateway.testAccountConnectivity(upstreamType: .bailian, accountID: "bl-good")
        #expect(blGoodResult.isReachable == true)
        #expect(blGoodResult.probes.count == 2)
        #expect(blGoodResult.probes.allSatisfy { $0.isReachable })
        #expect(blGoodResult.discoveredModels == ["qwen3-coder-plus"])

        // Bailian partial failure (Anthropic 401) reports failing probe, redacts secret, and still surfaces OpenAI discovered models
        let blHalfResult = await gateway.testAccountConnectivity(upstreamType: .bailian, accountID: "bl-half")
        #expect(blHalfResult.isReachable == false)
        #expect(blHalfResult.probes.count == 2)
        #expect(blHalfResult.probes.first(where: { $0.label == "OpenAI" })?.isReachable == true)
        #expect(blHalfResult.probes.first(where: { $0.label == "Anthropic" })?.statusCode == 401)
        #expect(!blHalfResult.detail.contains("sk-bailian-half"))
        #expect(blHalfResult.discoveredModels == ["qwen3-coder-plus"])

        // ChatGPT 401 triggers token refresh, succeeds on retry, and syncs quota snapshot
        let cgptResult = await gateway.testAccountConnectivity(upstreamType: .chatGPT, accountID: "cgpt-1")
        #expect(cgptResult.isReachable == true)
        #expect(cgptResult.statusCode == 200)
        #expect(cgptResult.discoveredModels.isEmpty)
        let quotas = await gateway.chatGPTQuotaSnapshots()
        let synced = try #require(quotas.first(where: { $0.accountID == "cgpt-1" }))
        #expect(synced.fiveHourRemainingPercent == 82)

        // Unsaved draft connectivity test
        let draftResult = await gateway.testAccountConnectivity(
            .openAI(
                account: OpenAIAccountConfig(id: "draft", displayName: "Draft", baseURL: openAIStub.baseURL),
                apiKey: "sk-openai-good-key"
            )
        )
        #expect(draftResult.isReachable == true)
        #expect(draftResult.statusCode == 200)
        #expect(draftResult.discoveredModels == ["gpt-4.1", "o4-mini"])
    }

    @Test("Upstream model fetcher retrieves sorted deduplicated models for OpenAI, Bailian, and ChatGPT Codex, handles errors and 401 refresh, and populates local /v1/models after saving")
    func upstreamModelFetcherAndLocalModelsIntegration() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-fetch-models-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseTime = Date(timeIntervalSince1970: 1_760_200_000)
        let clock = ManualClock(initialDate: baseTime)

        let openAIStub = StubHTTPServer { req, writer in
            let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
            switch (req.uri, auth) {
            case ("/v1/models", "Bearer sk-oa-models-ok"):
                let body = #"{"object":"list","data":[{"id":"o4-mini"},{"id":"gpt-4.1"},{"id":"gpt-4.1"},{"id":" gpt-5 "},{"id":""}]}"#
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
            case ("/v1/models", "Bearer sk-oa-models-empty"):
                let body = #"{"object":"list","data":[]}"#
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
            case ("/v1/models", "Bearer sk-oa-models-html"):
                let body = "<html><body>Not JSON</body></html>"
                try await writer.send(status: .ok, headers: [("Content-Type", "text/html")], body: Data(body.utf8))
            default:
                let body = #"{"error":{"message":"Unauthorized key sk-oa-secret-leak"}}"#
                try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
            }
        }

        let bailianStub = StubHTTPServer { req, writer in
            if req.uri == "/compatible-mode/v1/models" {
                let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
                if auth == "Bearer sk-bl-models-ok" {
                    let body = #"{"object":"list","data":[{"id":"qwen3-max"},{"id":"qwen3-coder-plus"},{"id":"glm-4.7"}]}"#
                    try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                    return
                }
            }
            try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(#"{"error":"unauthorized"}"#.utf8))
        }

        let chatGPTStub = StubHTTPServer { req, writer in
            if req.uri == "/oauth/token" {
                let body = #"{"access_token":"cgpt-models-fresh","refresh_token":"cgpt-models-refresh-2","expires_in":3600}"#
                try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                return
            }
            if req.uri.hasPrefix("/backend-api/codex/models?client_version=") {
                let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1
                let acct = req.headers.first { $0.0.lowercased() == "chatgpt-account-id" }?.1
                let orig = req.headers.first { $0.0.lowercased() == "originator" }?.1
                if auth == "Bearer cgpt-models-fresh" && acct == "org-codex-1" && orig == ChatGPTCodexAdapter.defaultOriginator {
                    let body = """
                    {"models":[
                      {"slug":"gpt-5.6-luna","visibility":"list","priority":12},
                      {"slug":"gpt-reserve","visibility":"hide","priority":4},
                      {"slug":"gpt-6.3-astra","visibility":"list","priority":1},
                      {"slug":"codex-auto-review","visibility":"hide","priority":13},
                      {"slug":"gpt-6.2-sol","visibility":"list","priority":3}
                    ]}
                    """
                    try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data(body.utf8))
                } else {
                    try await writer.send(status: .unauthorized, headers: [("Content-Type", "application/json")], body: Data(#"{"detail":"token expired"}"#.utf8))
                }
                return
            }
            try await writer.send(status: .notFound, headers: [], body: Data())
        }

        try await openAIStub.start()
        try await bailianStub.start()
        try await chatGPTStub.start()
        defer {
            Task {
                try? await openAIStub.stop()
                try? await bailianStub.stop()
                try? await chatGPTStub.stop()
            }
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.connectionProxyDictionary = [:]

        let chatGPTAccount = ChatGPTAccountConfig(
            id: "cgpt-fetch",
            displayName: "Codex Account",
            baseURL: chatGPTStub.baseURL.appendingPathComponent("backend-api/codex")
        )
        let initialConfig = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                defaultProxyMode: .direct,
                chatGPTAccounts: [chatGPTAccount]
            ),
            credentials: RelayCredentials(
                chatGPTTokens: [
                    "cgpt-fetch": ChatGPTOAuthCredential(
                        accessToken: "cgpt-models-stale",
                        refreshToken: "cgpt-models-refresh-1",
                        accountID: "org-codex-1",
                        expiresAt: baseTime.addingTimeInterval(3600)
                    )
                ]
            ),
            chatGPTOAuth: ChatGPTOAuthConfiguration(issuerURL: chatGPTStub.baseURL, callbackPort: 0),
            dataDirectory: tempDir
        )
        let gateway = RelayGateway(config: initialConfig, clock: clock, urlSessionConfiguration: sessionConfig)
        let address = try await gateway.start()
        let client = Self.makeDirectSession()
        defer {
            client.invalidateAndCancel()
            Task { try? await gateway.stop() }
        }

        // 1. OpenAI draft fetch deduplicates, trims, and sorts models (also works with trailing /v1 baseURL)
        let openAIBaseWithV1 = openAIStub.baseURL.appendingPathComponent("v1")
        let openAIFetch = await gateway.fetchUpstreamModels(
            .openAI(
                account: OpenAIAccountConfig(id: "oa-fetch", baseURL: openAIBaseWithV1),
                apiKey: "sk-oa-models-ok"
            )
        )
        #expect(openAIFetch.isSuccess == true)
        #expect(openAIFetch.statusCode == 200)
        #expect(openAIFetch.models == ["gpt-4.1", "gpt-5", "o4-mini"])

        // 2. Bailian draft fetch queries /compatible-mode/v1/models only (never touches Anthropic count_tokens)
        let bailianFetch = await gateway.fetchUpstreamModels(
            .bailian(
                account: BailianAccountConfig(id: "bl-fetch", baseURL: bailianStub.baseURL),
                apiKey: "sk-bl-models-ok"
            )
        )
        #expect(bailianFetch.isSuccess == true)
        #expect(bailianFetch.models == ["glm-4.7", "qwen3-coder-plus", "qwen3-max"])
        #expect(bailianStub.recordedRequests.count == 1)
        #expect(bailianStub.recordedRequests.first?.uri == "/compatible-mode/v1/models")

        // 3. Empty data array is still a valid 200 response
        let emptyFetch = await gateway.fetchUpstreamModels(
            .openAI(
                account: OpenAIAccountConfig(id: "oa-empty", baseURL: openAIStub.baseURL),
                apiKey: "sk-oa-models-empty"
            )
        )
        #expect(emptyFetch.isSuccess == true)
        #expect(emptyFetch.models.isEmpty)

        // 4. Non-JSON 200 body fails cleanly
        let invalidBodyFetch = await gateway.fetchUpstreamModels(
            .openAI(
                account: OpenAIAccountConfig(id: "oa-html", baseURL: openAIStub.baseURL),
                apiKey: "sk-oa-models-html"
            )
        )
        #expect(invalidBodyFetch.isSuccess == false)
        #expect(invalidBodyFetch.models.isEmpty)

        // 5. Auth failure redacts API key
        let unauthFetch = await gateway.fetchUpstreamModels(
            .openAI(
                account: OpenAIAccountConfig(id: "oa-bad", baseURL: openAIStub.baseURL),
                apiKey: "sk-oa-secret-leak"
            )
        )
        #expect(unauthFetch.isSuccess == false)
        #expect(unauthFetch.statusCode == 401)
        #expect(!unauthFetch.detail.contains("sk-oa-secret-leak"))

        // 6. ChatGPT Codex fetch refreshes 401 token, queries /models?client_version=..., filters hidden slugs, and orders by priority
        let chatGPTFetch = await gateway.fetchUpstreamModels(
            .chatGPT(
                account: chatGPTAccount,
                credential: ChatGPTOAuthCredential(
                    accessToken: "cgpt-models-stale",
                    refreshToken: "cgpt-models-refresh-1",
                    accountID: "org-codex-1"
                )
            )
        )
        #expect(chatGPTFetch.isSuccess == true)
        #expect(chatGPTFetch.statusCode == 200)
        #expect(chatGPTFetch.models == ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-5.6-luna"])

        // Missing token fails cleanly
        let missingTokenFetch = await gateway.fetchUpstreamModels(
            .chatGPT(
                account: ChatGPTAccountConfig(id: "cgpt-unregistered", baseURL: chatGPTStub.baseURL.appendingPathComponent("backend-api/codex")),
                credential: ChatGPTOAuthCredential(accessToken: "")
            )
        )
        #expect(missingTokenFetch.isSuccess == false)
        #expect(missingTokenFetch.models.isEmpty)

        // 7. Saving selected fetched models into account config makes them immediately visible on local GET /v1/models and GET /chatgpt/v1/models
        let selectedOpenAIModels = Array(openAIFetch.models.prefix(2)) // ["gpt-4.1", "gpt-5"]
        var updatedPersisted = await gateway.currentConfig().persistedConfig
        updatedPersisted.openAIAccounts = [
            OpenAIAccountConfig(
                id: "oa-fetch",
                displayName: "Fetched OpenAI",
                baseURL: openAIStub.baseURL,
                models: selectedOpenAIModels
            )
        ]
        updatedPersisted.bailianAccounts = [
            BailianAccountConfig(
                id: "bl-fetch",
                displayName: "Fetched Bailian",
                baseURL: bailianStub.baseURL,
                models: bailianFetch.models
            )
        ]
        var updatedChatGPT = chatGPTAccount
        updatedChatGPT.models = chatGPTFetch.models
        updatedPersisted.chatGPTAccounts = [updatedChatGPT]
        var updatedCredentials = await gateway.currentConfig().credentials
        updatedCredentials.openAIAPIKeys["oa-fetch"] = "sk-oa-models-ok"
        updatedCredentials.bailianAPIKeys["bl-fetch"] = "sk-bl-models-ok"
        try await gateway.applyConfiguration(persisted: updatedPersisted, credentials: updatedCredentials)

        let (modelsData, modelsResp) = try await client.data(from: address.baseURL.appendingPathComponent("v1/models"))
        #expect((modelsResp as? HTTPURLResponse)?.statusCode == 200)
        let modelsJSON = try #require(JSONSerialization.jsonObject(with: modelsData) as? [String: Any])
        let modelIDs = Set((modelsJSON["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        #expect(modelIDs == Set(["gpt-4.1", "gpt-5", "glm-4.7", "qwen3-coder-plus", "qwen3-max", "gpt-6.3-astra", "gpt-6.2-sol", "gpt-5.6-luna"]))

        let (cgptModelsData, cgptModelsResp) = try await client.data(from: URL(string: "\(address.baseURL.absoluteString)/chatgpt/v1/models")!)
        #expect((cgptModelsResp as? HTTPURLResponse)?.statusCode == 200)
        let cgptModelsJSON = try #require(JSONSerialization.jsonObject(with: cgptModelsData) as? [String: Any])
        let cgptModelIDs = Set((cgptModelsJSON["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        #expect(cgptModelIDs == Set(["gpt-6.3-astra", "gpt-6.2-sol", "gpt-5.6-luna"]))
    }

    @Test("Client config snippet builders produce pure Codex CLI, Claude Code, and generic OpenAI snippets and token generator produces unique URL-safe tokens")
    func clientConfigSnippetBuildersAndTokenGenerator() {
        let token1 = RelayTokenGenerator.generateLocalBearerToken()
        let token2 = RelayTokenGenerator.generateLocalBearerToken()
        #expect(token1.hasPrefix("rb_"))
        #expect(token1.count >= 32)
        #expect(token1 != token2)
        #expect(!token1.contains("+") && !token1.contains("/") && !token1.contains("="))

        // With local auth enabled
        let codexAuth = ClientConfigSnippetBuilder.buildSnippet(
            kind: .codexCLI,
            host: "127.0.0.1",
            port: 9123,
            localAuthEnabled: true,
            localBearerToken: token1
        )
        #expect(codexAuth.content.contains("http://127.0.0.1:9123/chatgpt/v1"))
        #expect(codexAuth.content.contains(#"wire_api = "responses""#))
        #expect(codexAuth.content.contains("RELAYBAR_API_KEY"))
        #expect(codexAuth.content.contains(token1))

        let claudeAuth = ClientConfigSnippetBuilder.buildSnippet(
            kind: .claudeCode,
            host: "127.0.0.1",
            port: 9123,
            localAuthEnabled: true,
            localBearerToken: token1
        )
        #expect(claudeAuth.content.contains(#"ANTHROPIC_BASE_URL="http://127.0.0.1:9123/bailian/anthropic""#))
        #expect(claudeAuth.content.contains(#"ANTHROPIC_API_KEY="\#(token1)""#))

        let openAIAuth = ClientConfigSnippetBuilder.buildSnippet(
            kind: .genericOpenAI,
            host: "127.0.0.1",
            port: 9123,
            localAuthEnabled: true,
            localBearerToken: token1
        )
        #expect(openAIAuth.content.contains(#"OPENAI_BASE_URL="http://127.0.0.1:9123/v1""#))
        #expect(openAIAuth.content.contains(#"OPENAI_API_KEY="\#(token1)""#))

        // With local auth disabled (never leaks stored token)
        let openAINoAuth = ClientConfigSnippetBuilder.buildSnippet(
            kind: .genericOpenAI,
            host: "127.0.0.1",
            port: 8787,
            localAuthEnabled: false,
            localBearerToken: token1
        )
        #expect(openAINoAuth.content.contains(#"OPENAI_BASE_URL="http://127.0.0.1:8787/v1""#))
        #expect(openAINoAuth.content.contains(#"OPENAI_API_KEY="relaybar-local""#))
        #expect(!openAINoAuth.content.contains(token1))
    }
}
