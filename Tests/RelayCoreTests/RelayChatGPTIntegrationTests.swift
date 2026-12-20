import CryptoKit
import Darwin
import Foundation
import Testing
import RelayCore

@Suite("RelayChatGPT Integration")
struct RelayChatGPTIntegrationTests {
    @Test("Importing local Codex auth.json reads tokens and JWT claims without modifying source file, persists 0600 credentials, and registers live ChatGPT account")
    func importCodexAuthReadsTokensWithoutModifyingSourceAndPersists0600() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_000_000))
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-import-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("app-data", isDirectory: true)
        let codexDir = tempRoot.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let expTimestamp = Int(clock.now.timeIntervalSince1970) + 3600
        let idToken = makeTestJWT(payload: [
            "email": "dev@example.com",
            "sub": "user-sub-123",
            "exp": expTimestamp,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acct-uuid-9876",
                "chatgpt_plan_type": "plus",
            ],
        ])
        let accessToken = makeTestJWT(payload: [
            "exp": expTimestamp,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acct-uuid-9876",
                "chatgpt_plan_type": "plus",
            ],
            "https://api.openai.com/profile": [
                "email": "dev@example.com",
            ],
        ])

        let authJSON = """
        {
          "auth_mode": "chatgpt",
          "OPENAI_API_KEY": null,
          "tokens": {
            "id_token": "\(idToken)",
            "access_token": "\(accessToken)",
            "refresh_token": "rt_codex_imported_secret",
            "account_id": "acct-uuid-9876"
          },
          "last_refresh": "2026-10-10T10:00:00Z"
        }
        """
        let codexAuthURL = codexDir.appendingPathComponent("auth.json")
        let originalData = Data(authJSON.utf8)
        try originalData.write(to: codexAuthURL)
        let originalAttrs = try FileManager.default.attributesOfItem(atPath: codexAuthURL.path)
        let originalModDate = originalAttrs[.modificationDate] as? Date

        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: RelayPersistedConfig(host: "127.0.0.1", port: 0),
                dataDirectory: dataDir
            ),
            clock: clock
        )
        _ = try await gateway.start()

        do {
            let imported = try await gateway.importCodexAuth(from: codexAuthURL)
            #expect(imported.account.email == "dev@example.com")
            #expect(imported.account.planType == "plus")
            #expect(imported.credential.accessToken == accessToken)
            #expect(imported.credential.refreshToken == "rt_codex_imported_secret")
            #expect(imported.credential.accountID == "acct-uuid-9876")
            #expect(imported.credential.expiresAt == Date(timeIntervalSince1970: TimeInterval(expTimestamp)))

            // Source ~/.codex/auth.json must never be modified.
            let afterData = try Data(contentsOf: codexAuthURL)
            #expect(afterData == originalData)
            let afterAttrs = try FileManager.default.attributesOfItem(atPath: codexAuthURL.path)
            #expect(afterAttrs[.modificationDate] as? Date == originalModDate)

            // Persisted credentials file must exist with strict 0600 permissions.
            let store = RelayConfigStore(dataDirectory: dataDir)
            var credStat = stat()
            #expect(stat(store.credentialsFileURL.path, &credStat) == 0)
            #expect((credStat.st_mode & 0o777) == 0o600)

            let reloadedConfig = try store.loadConfig()
            let reloadedCreds = try store.loadCredentials()
            #expect(reloadedConfig.chatGPTAccounts.count == 1)
            #expect(reloadedConfig.chatGPTAccounts[0].id == imported.account.id)
            #expect(reloadedConfig.chatGPTAccounts[0].email == "dev@example.com")
            #expect(reloadedConfig.chatGPTAccounts[0].planType == "plus")
            #expect(reloadedCreds.chatGPTTokens[imported.account.id]?.accessToken == accessToken)
            #expect(reloadedCreds.chatGPTTokens[imported.account.id]?.refreshToken == "rt_codex_imported_secret")

            // Live runtime status snapshot must immediately reflect the imported account.
            let snapshot = await gateway.statusSnapshot()
            #expect(snapshot.activeChatGPTAccountID == imported.account.id)
            #expect(snapshot.chatGPTQuotas.count == 1)
            #expect(snapshot.chatGPTQuotas[0].accountID == imported.account.id)
            #expect(snapshot.chatGPTQuotas[0].email == "dev@example.com")
            #expect(snapshot.chatGPTQuotas[0].planType == "plus")
            #expect(snapshot.accountHealth.contains { $0.upstreamType == .chatGPT && $0.accountID == imported.account.id })

            try await gateway.stop()
        } catch {
            try? await gateway.stop()
            throw error
        }
    }

    @Test("Built-in OpenAI OAuth PKCE flow validates state, verifies S256 challenge, exchanges tokens, persists 0600 credentials, and supports multiple accounts")
    func oauthPKCELoginCompletesCallbackExchangesTokenAndPersists0600() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_100_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-oauth-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let challengeBox = LockedStringBox()
        let loginCounter = LockedIntBox()

        let oauthStub = StubHTTPServer { req, writer in
            if req.method == "GET", req.uri.hasPrefix("/oauth/authorize") {
                let comps = URLComponents(string: "http://127.0.0.1\(req.uri)")
                let query = Dictionary(
                    uniqueKeysWithValues: (comps?.queryItems ?? []).compactMap { item in
                        item.value.map { (item.name, $0) }
                    }
                )
                guard query["response_type"] == "code",
                      query["code_challenge_method"] == "S256",
                      let challenge = query["code_challenge"], !challenge.isEmpty,
                      let redirectURI = query["redirect_uri"], !redirectURI.isEmpty,
                      let state = query["state"], !state.isEmpty,
                      query["scope"]?.contains("offline_access") == true
                else {
                    try await writer.send(status: .badRequest, body: Data("invalid authorize query".utf8))
                    return
                }
                challengeBox.set(challenge)
                let index = loginCounter.increment()
                let location = "\(redirectURI)?code=auth-code-\(index)&state=\(state)"
                try await writer.send(
                    status: .found,
                    headers: [("Location", location)],
                    body: Data()
                )
                return
            }

            if req.method == "POST", req.uri == "/oauth/token" {
                let bodyText = String(decoding: req.body, as: UTF8.self)
                let form = parseFormURLEncoded(bodyText)
                guard form["grant_type"] == "authorization_code",
                      let code = form["code"],
                      let verifier = form["code_verifier"], !verifier.isEmpty,
                      let expectedChallenge = challengeBox.value
                else {
                    try await writer.send(status: .badRequest, body: Data("{\"error\":\"invalid_request\"}".utf8))
                    return
                }

                let digest = SHA256.hash(data: Data(verifier.utf8))
                let computedChallenge = base64URLEncode(Data(digest))
                guard computedChallenge == expectedChallenge else {
                    try await writer.send(status: .badRequest, body: Data("{\"error\":\"invalid_grant\",\"error_description\":\"pkce_mismatch\"}".utf8))
                    return
                }

                let isSecond = code.hasSuffix("-2")
                let acctUUID = isSecond ? "acct-oauth-2222" : "acct-oauth-1111"
                let email = isSecond ? "second@example.com" : "first@example.com"
                let plan = isSecond ? "pro" : "plus"
                let exp = Int(clock.now.timeIntervalSince1970) + 7200

                let idToken = makeTestJWT(payload: [
                    "email": email,
                    "exp": exp,
                    "https://api.openai.com/auth": [
                        "chatgpt_account_id": acctUUID,
                        "chatgpt_plan_type": plan,
                    ],
                ])
                let accessToken = makeTestJWT(payload: [
                    "exp": exp,
                    "https://api.openai.com/auth": [
                        "chatgpt_account_id": acctUUID,
                        "chatgpt_plan_type": plan,
                    ],
                ])
                let tokenPayload = """
                {
                  "access_token": "\(accessToken)",
                  "refresh_token": "rt_oauth_\(acctUUID)",
                  "id_token": "\(idToken)",
                  "token_type": "Bearer",
                  "expires_in": 7200
                }
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(tokenPayload.utf8)
                )
                return
            }

            try await writer.send(status: .notFound, body: Data("not found".utf8))
        }
        try await oauthStub.start()

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let oauthConfig = ChatGPTOAuthConfiguration(
            issuerURL: oauthStub.baseURL,
            callbackHost: "127.0.0.1",
            callbackPort: 0
        )

        var gatewayConfig = RelayGatewayConfig(
            persisted: RelayPersistedConfig(host: "127.0.0.1", port: 0),
            dataDirectory: tempDir
        )
        gatewayConfig.chatGPTOAuth = oauthConfig

        let gateway = RelayGateway(
            config: gatewayConfig,
            clock: clock,
            urlSessionConfiguration: directConfig
        )
        _ = try await gateway.start()

        do {
            // Login #1
            let session1 = try await gateway.beginChatGPTOAuthLogin(configuration: oauthConfig)
            let completionTask1 = Task { try await session1.waitForCompletion() }

            // Forged callback with mismatched state must be rejected (400) and keep session alive.
            var badCallbackComps = URLComponents(url: session1.redirectURI, resolvingAgainstBaseURL: false)!
            badCallbackComps.queryItems = [
                URLQueryItem(name: "code", value: "forged-code"),
                URLQueryItem(name: "state", value: "wrong-state"),
            ]
            let (_, badResp) = try await client.data(from: badCallbackComps.url!)
            #expect((badResp as? HTTPURLResponse)?.statusCode == 400)

            // Real OAuth redirect completes callback with 200 HTML.
            let (cbData1, cbResp1) = try await client.data(from: session1.authorizationURL)
            #expect((cbResp1 as? HTTPURLResponse)?.statusCode == 200)
            #expect(String(data: cbData1, encoding: .utf8)?.contains("RelayBar") == true)

            let auth1 = try await completionTask1.value
            #expect(auth1.account.email == "first@example.com")
            #expect(auth1.account.planType == "plus")
            #expect(auth1.credential.accountID == "acct-oauth-1111")
            #expect(auth1.credential.refreshToken == "rt_oauth_acct-oauth-1111")

            // Login #2 (multi-account)
            let session2 = try await gateway.beginChatGPTOAuthLogin(configuration: oauthConfig)
            let completionTask2 = Task { try await session2.waitForCompletion() }
            let (_, cbResp2) = try await client.data(from: session2.authorizationURL)
            #expect((cbResp2 as? HTTPURLResponse)?.statusCode == 200)

            let auth2 = try await completionTask2.value
            #expect(auth2.account.email == "second@example.com")
            #expect(auth2.account.planType == "pro")
            #expect(auth2.credential.accountID == "acct-oauth-2222")
            #expect(auth2.account.id != auth1.account.id)

            // Verify 0600 credentials persistence for both accounts.
            let store = RelayConfigStore(dataDirectory: tempDir)
            var credStat = stat()
            #expect(stat(store.credentialsFileURL.path, &credStat) == 0)
            #expect((credStat.st_mode & 0o777) == 0o600)

            let savedCreds = try store.loadCredentials()
            #expect(savedCreds.chatGPTTokens[auth1.account.id]?.refreshToken == "rt_oauth_acct-oauth-1111")
            #expect(savedCreds.chatGPTTokens[auth2.account.id]?.refreshToken == "rt_oauth_acct-oauth-2222")

            let snapshot = await gateway.statusSnapshot()
            #expect(snapshot.chatGPTQuotas.count == 2)
            #expect(snapshot.activeChatGPTAccountID == auth1.account.id)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await oauthStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await oauthStub.stop()
            throw error
        }
    }

    @Test("ChatGPT Codex HTTP Responses strips /v1, sends Codex headers, meters SSE usage, and passively syncs quota headers with graceful degradation")
    func chatGPTCodexHTTPResponsesForwardingMeteringAndPassiveHeaderQuotaSync() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_200_000))
        let primaryResetEpoch = Int(clock.now.timeIntervalSince1970) + 14_400
        let requestCount = LockedIntBox()
        let (completionGateStream, completionGateContinuation) = AsyncStream<Void>.makeStream()
        defer { completionGateContinuation.finish() }

        let codexStub = StubHTTPServer { req, writer in
            let count = requestCount.increment()
            if count == 1 {
                let headers: [(String, String)] = [
                    ("Content-Type", "text/event-stream"),
                    ("x-codex-primary-used-percent", "18.5"),
                    ("x-codex-primary-window-minutes", "300"),
                    ("x-codex-primary-reset-at", "\(primaryResetEpoch)"),
                    ("x-codex-secondary-used-percent", "42"),
                    ("x-codex-secondary-window-minutes", "10080"),
                    ("x-codex-secondary-reset-after-seconds", "172800"),
                ]
                try await writer.writeHead(status: .ok, headers: headers)
                clock.advance(by: 0.20)
                try await writer.writeChunk("event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"Hello \"}\n\n")
                for await _ in completionGateStream { break }
                try await writer.writeChunk("""
                event: response.completed
                data: {"type":"response.completed","response":{"id":"resp_codex_1","model":"gpt-5.3-codex","usage":{"input_tokens":120,"output_tokens":40,"input_tokens_details":{"cached_tokens":30}}}}

                """)
                try await writer.finish()
            } else {
                // Response without any Codex quota headers must degrade smoothly without clobbering existing quota.
                clock.advance(by: 0.10)
                let body = """
                {"id":"resp_codex_2","object":"response","model":"gpt-5.3-codex","output":[],"usage":{"input_tokens":10,"output_tokens":5}}
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
            }
        }
        try await codexStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-http-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let codexBaseURL = codexStub.baseURL.appendingPathComponent("backend-api/codex")
        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                chatGPTAccounts: [
                    ChatGPTAccountConfig(
                        id: "cg-main",
                        displayName: "Main Sub",
                        email: "main@example.com",
                        planType: "pro",
                        baseURL: codexBaseURL,
                        models: ["gpt-5.3-codex"]
                    )
                ],
                primaryAccountIDs: [.chatGPT: "cg-main"],
                routingRules: [
                    ModelRoutingRule(pattern: "gpt-5*", upstreamType: .chatGPT)
                ]
            ),
            credentials: RelayCredentials(
                chatGPTTokens: [
                    "cg-main": ChatGPTOAuthCredential(
                        accessToken: "chatgpt_access_valid_1",
                        refreshToken: "chatgpt_refresh_1",
                        accountID: "acct-codex-777",
                        expiresAt: clock.now.addingTimeInterval(3600)
                    )
                ]
            ),
            chatGPTQuotaPollInterval: 3600,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(
            config: config,
            clock: clock,
            urlSessionConfiguration: directConfig
        )
        let address = try await gateway.start()

        do {
            // 1. Streaming SSE via explicit /chatgpt/v1/responses
            var req1 = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/responses"))
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":true,"input":"hi"}
            """.utf8)

            let t0 = clock.now
            let (bytes1, resp1) = try await client.bytes(for: req1)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 200)
            var receivedLines: [String] = []
            var releasedCompletion = false
            for try await line in bytes1.lines {
                receivedLines.append(line)
                if !releasedCompletion && line.contains("\"Hello \"") {
                    releasedCompletion = true
                    clock.advance(by: 0.50)
                    completionGateContinuation.yield()
                    completionGateContinuation.finish()
                }
            }
            #expect(releasedCompletion)
            #expect(receivedLines.joined(separator: "\n").contains("response.completed"))

            let recorded1 = try #require(codexStub.recordedRequests.first)
            #expect(recorded1.uri == "/backend-api/codex/responses")
            #expect(recorded1.headerValue("Authorization") == "Bearer chatgpt_access_valid_1")
            #expect(recorded1.headerValue("chatgpt-account-id") == "acct-codex-777")
            #expect(recorded1.headerValue("originator") == "codex_cli_rs")

            // Verify SQLite metering
            let history = try await gateway.queryRequestHistory(limit: 10)
            #expect(history.count == 1)
            #expect(history[0].upstreamType == .chatGPT)
            #expect(history[0].accountID == "cg-main")
            #expect(history[0].protocolKind == .openAIResponses)
            #expect(history[0].inputTokens == 120)
            #expect(history[0].outputTokens == 40)
            #expect(history[0].cachedTokens == 30)
            #expect(abs((history[0].ttftMs ?? 0) - 200.0) < 1.0)
            #expect(abs((history[0].tokensPerSecond ?? 0) - 80.0) < 0.5)

            // Verify passive header quota immediately reflected in snapshot and GET /relay/status
            let status = await gateway.statusSnapshot()
            #expect(status.activeChatGPTAccountID == "cg-main")
            let quota = try #require(status.chatGPTQuotas.first { $0.accountID == "cg-main" })
            #expect(quota.email == "main@example.com")
            #expect(quota.planType == "pro")
            #expect(quota.source == .responseHeaders)
            #expect(quota.lastRefreshedAt != nil)
            #expect(quota.primaryWindow?.usedPercent == 18.5)
            #expect(quota.primaryWindow?.remainingPercent == 81.5)
            #expect(quota.primaryWindow?.windowMinutes == 300)
            #expect(quota.primaryWindow?.resetAt == Date(timeIntervalSince1970: TimeInterval(primaryResetEpoch)))
            #expect(quota.secondaryWindow?.usedPercent == 42.0)
            #expect(quota.secondaryWindow?.remainingPercent == 58.0)
            #expect(quota.secondaryWindow?.windowMinutes == 10080)
            #expect(quota.secondaryWindow?.resetAfterSeconds == 172_800)
            let secondaryResetAt = try #require(quota.secondaryWindow?.resetAt)
            #expect(abs(secondaryResetAt.timeIntervalSince(t0.addingTimeInterval(172_800))) < 1.0)

            // Verify GET /relay/status JSON exposes ChatGPT quota fields
            let (statusJSON, statusHTTP) = try await client.data(from: address.baseURL.appendingPathComponent("relay/status"))
            #expect((statusHTTP as? HTTPURLResponse)?.statusCode == 200)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decodedStatus = try decoder.decode(RelayStatusSnapshot.self, from: statusJSON)
            #expect(decodedStatus.activeChatGPTAccountID == "cg-main")
            #expect(decodedStatus.chatGPTQuotas.first?.fiveHourRemainingPercent == 81.5)
            #expect(decodedStatus.chatGPTQuotas.first?.sevenDayRemainingPercent == 58.0)

            // 2. Second request via root /v1/responses + custom originator + NO quota headers
            var req2 = URLRequest(url: address.baseURL.appendingPathComponent("v1/responses"))
            req2.httpMethod = "POST"
            req2.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req2.setValue("custom_cli", forHTTPHeaderField: "originator")
            req2.httpBody = Data("""
            {"model":"gpt-5.3-codex","stream":false,"input":"second"}
            """.utf8)

            let (_, resp2) = try await client.data(for: req2)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            #expect(codexStub.recordedRequests.count == 2)
            #expect(codexStub.recordedRequests[1].uri == "/backend-api/codex/responses")
            #expect(codexStub.recordedRequests[1].headerValue("originator") == "custom_cli")

            // Existing quota snapshot must remain intact (not overwritten with nil)
            let statusAfter2 = await gateway.statusSnapshot()
            let quotaAfter2 = try #require(statusAfter2.chatGPTQuotas.first { $0.accountID == "cg-main" })
            #expect(quotaAfter2.fiveHourRemainingPercent == 81.5)
            #expect(quotaAfter2.sevenDayRemainingPercent == 58.0)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await codexStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await codexStub.stop()
            throw error
        }
    }

    @Test("Single-flight ChatGPT token refresh deduplicates concurrent near-expiry and reactive 401 requests and persists rotated 0600 credentials")
    func singleFlightTokenRefreshDeduplicatesConcurrentExpiredAnd401Requests() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_300_000))
        let refreshCalls = LockedIntBox()
        let acceptedToken = LockedStringBox()
        acceptedToken.set("fresh_token_v2")

        let oauthStub = StubHTTPServer { req, writer in
            guard req.method == "POST", req.uri == "/oauth/token" else {
                try await writer.send(status: .notFound, body: Data("not found".utf8))
                return
            }
            let form = parseFormURLEncoded(String(decoding: req.body, as: UTF8.self))
            guard form["grant_type"] == "refresh_token", let rt = form["refresh_token"] else {
                try await writer.send(status: .badRequest, body: Data("{\"error\":\"invalid_request\"}".utf8))
                return
            }

            // Delay briefly so concurrent callers overlap and exercise single-flight deduplication.
            try await Task.sleep(for: .milliseconds(80))
            _ = refreshCalls.increment()

            let (newAccess, newRefresh): (String, String)
            if rt == "rt_initial" {
                newAccess = "fresh_token_v2"
                newRefresh = "rt_rotated_v2"
            } else if rt == "rt_rotated_v2" {
                newAccess = "fresh_token_v3"
                newRefresh = "rt_rotated_v3"
            } else {
                try await writer.send(status: .badRequest, body: Data("{\"error\":\"invalid_grant\"}".utf8))
                return
            }

            let body = """
            {"access_token":"\(newAccess)","refresh_token":"\(newRefresh)","token_type":"Bearer","expires_in":3600}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(body.utf8)
            )
        }

        let codexStub = StubHTTPServer { req, writer in
            let expected = "Bearer \(acceptedToken.value ?? "")"
            guard req.headerValue("Authorization") == expected else {
                try await writer.send(
                    status: .unauthorized,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"Token expired or revoked\"}}".utf8)
                )
                return
            }
            let body = """
            {"id":"resp_ok","object":"response","model":"gpt-5.3-codex","output":[],"usage":{"input_tokens":5,"output_tokens":3}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(body.utf8)
            )
        }

        try await oauthStub.start()
        try await codexStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-sf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                chatGPTAccounts: [
                    ChatGPTAccountConfig(
                        id: "cg-sf",
                        displayName: "SingleFlight",
                        baseURL: codexStub.baseURL.appendingPathComponent("backend-api/codex")
                    )
                ],
                primaryAccountIDs: [.chatGPT: "cg-sf"]
            ),
            credentials: RelayCredentials(
                chatGPTTokens: [
                    "cg-sf": ChatGPTOAuthCredential(
                        accessToken: "old_expiring_token",
                        refreshToken: "rt_initial",
                        accountID: "acct-sf-1",
                        // Within 60s refresh lead window -> triggers proactive refresh
                        expiresAt: clock.now.addingTimeInterval(15)
                    )
                ]
            ),
            chatGPTOAuth: ChatGPTOAuthConfiguration(issuerURL: oauthStub.baseURL, callbackPort: 0),
            chatGPTQuotaPollInterval: 3600,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            let responsesURL = address.baseURL.appendingPathComponent("chatgpt/v1/responses")

            func fireConcurrentWave() async throws -> [Int] {
                try await withThrowingTaskGroup(of: Int.self) { group in
                    for i in 0..<4 {
                        group.addTask {
                            var req = URLRequest(url: responsesURL)
                            req.httpMethod = "POST"
                            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                            req.httpBody = Data("""
                            {"model":"gpt-5.3-codex","stream":false,"input":"wave-\(i)"}
                            """.utf8)
                            let (_, resp) = try await client.data(for: req)
                            return (resp as? HTTPURLResponse)?.statusCode ?? -1
                        }
                    }
                    var statuses: [Int] = []
                    for try await code in group {
                        statuses.append(code)
                    }
                    return statuses
                }
            }

            // Wave 1: proactive near-expiry refresh across 4 concurrent requests -> exactly 1 refresh call.
            let wave1 = try await fireConcurrentWave()
            #expect(wave1 == [200, 200, 200, 200])
            #expect(refreshCalls.current == 1)

            let store = RelayConfigStore(dataDirectory: tempDir)
            var credStat = stat()
            #expect(stat(store.credentialsFileURL.path, &credStat) == 0)
            #expect((credStat.st_mode & 0o777) == 0o600)
            let credsAfterWave1 = try store.loadCredentials()
            #expect(credsAfterWave1.chatGPTTokens["cg-sf"]?.accessToken == "fresh_token_v2")
            #expect(credsAfterWave1.chatGPTTokens["cg-sf"]?.refreshToken == "rt_rotated_v2")

            // Wave 2: server revokes fresh_token_v2 (returns 401) while locally unexpired ->
            // reactive 401 single-flight refresh across 4 concurrent requests -> exactly 1 more refresh call.
            acceptedToken.set("fresh_token_v3")
            let wave2 = try await fireConcurrentWave()
            #expect(wave2 == [200, 200, 200, 200])
            #expect(refreshCalls.current == 2)

            let credsAfterWave2 = try store.loadCredentials()
            #expect(credsAfterWave2.chatGPTTokens["cg-sf"]?.accessToken == "fresh_token_v3")
            #expect(credsAfterWave2.chatGPTTokens["cg-sf"]?.refreshToken == "rt_rotated_v3")

            client.invalidateAndCancel()
            try await gateway.stop()
            try await codexStub.stop()
            try await oauthStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await codexStub.stop()
            try? await oauthStub.stop()
            throw error
        }
    }

    @Test("ChatGPT failed 401 refresh and 429 quota exhaustion cool down primary account, sync passive headers, and fail over to next healthy ChatGPT account")
    func chatGPT401RefreshFailureAnd429FailoverToNextHealthyAccount() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_400_000))
        let primaryMode = LockedStringBox()
        primaryMode.set("401")

        let oauthStub = StubHTTPServer { _, writer in
            try await writer.send(
                status: .badRequest,
                headers: [("Content-Type", "application/json")],
                body: Data("{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token revoked\"}".utf8)
            )
        }

        let primaryCodex = StubHTTPServer { _, writer in
            if primaryMode.value == "401" {
                try await writer.send(
                    status: .unauthorized,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"Invalid session\"}}".utf8)
                )
            } else {
                try await writer.send(
                    status: .tooManyRequests,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("x-codex-primary-used-percent", "100"),
                        ("x-codex-primary-window-minutes", "300"),
                        ("x-codex-primary-reset-after-seconds", "120"),
                        ("x-codex-rate-limit-reached-type", "primary"),
                    ],
                    body: Data("{\"error\":{\"code\":\"usage_limit_reached\",\"message\":\"5h quota exhausted\"}}".utf8)
                )
            }
        }

        let backupCodex = StubHTTPServer { _, writer in
            let body = """
            {"id":"resp_backup_ok","object":"response","model":"gpt-5.3-codex","output":[{"type":"message","content":[{"type":"output_text","text":"served-by-backup"}]}],"usage":{"input_tokens":12,"output_tokens":6}}
            """
            try await writer.send(
                status: .ok,
                headers: [
                    ("Content-Type", "application/json"),
                    ("x-codex-primary-used-percent", "25"),
                ],
                body: Data(body.utf8)
            )
        }

        try await oauthStub.start()
        try await primaryCodex.start()
        try await backupCodex.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-fo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                chatGPTAccounts: [
                    ChatGPTAccountConfig(
                        id: "cg-primary",
                        displayName: "Primary",
                        baseURL: primaryCodex.baseURL.appendingPathComponent("backend-api/codex")
                    ),
                    ChatGPTAccountConfig(
                        id: "cg-backup",
                        displayName: "Backup",
                        baseURL: backupCodex.baseURL.appendingPathComponent("backend-api/codex")
                    ),
                ],
                primaryAccountIDs: [.chatGPT: "cg-primary"]
            ),
            credentials: RelayCredentials(
                chatGPTTokens: [
                    "cg-primary": ChatGPTOAuthCredential(
                        accessToken: "primary_access_dead",
                        refreshToken: "primary_refresh_dead",
                        accountID: "acct-prim",
                        expiresAt: clock.now.addingTimeInterval(3600)
                    ),
                    "cg-backup": ChatGPTOAuthCredential(
                        accessToken: "backup_access_ok",
                        refreshToken: "backup_refresh_ok",
                        accountID: "acct-back",
                        expiresAt: clock.now.addingTimeInterval(3600)
                    ),
                ]
            ),
            chatGPTOAuth: ChatGPTOAuthConfiguration(issuerURL: oauthStub.baseURL, callbackPort: 0),
            chatGPTQuotaPollInterval: 3600,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let address = try await gateway.start()

        do {
            func postResponses() async throws -> (Data, Int) {
                var req = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/responses"))
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data("""
                {"model":"gpt-5.3-codex","stream":false,"input":"hello"}
                """.utf8)
                let (data, resp) = try await client.data(for: req)
                return (data, (resp as? HTTPURLResponse)?.statusCode ?? -1)
            }

            // 1. Primary returns 401 -> refresh fails -> primary cools down (60s) -> fails over to backup!
            let (data1, code1) = try await postResponses()
            #expect(code1 == 200)
            #expect(String(data: data1, encoding: .utf8)?.contains("served-by-backup") == true)
            #expect(oauthStub.recordedRequests.count == 1)

            let health1 = await gateway.accountHealthSnapshots()
            let primHealth1 = try #require(health1.first { $0.accountID == "cg-primary" })
            #expect(primHealth1.status == .coolingDown)
            #expect(primHealth1.lastFailureStatusCode == 401)

            let history1 = try await gateway.queryRequestHistory(limit: 10)
            #expect(history1.first?.accountID == "cg-backup")
            #expect(history1.first?.statusCode == 200)

            // 2. Advance past 60s cooldown, switch primary to 429 quota exhausted (120s reset)
            clock.advance(by: 61)
            primaryMode.set("429")
            let t2 = clock.now
            let (data2, code2) = try await postResponses()
            #expect(code2 == 200)
            #expect(String(data: data2, encoding: .utf8)?.contains("served-by-backup") == true)

            let status2 = await gateway.statusSnapshot()
            let primQuota2 = try #require(status2.chatGPTQuotas.first { $0.accountID == "cg-primary" })
            #expect(primQuota2.fiveHourRemainingPercent == 0.0)
            #expect(primQuota2.primaryWindow?.limitReached == true)

            let primHealth2 = try #require(status2.accountHealth.first { $0.accountID == "cg-primary" })
            #expect(primHealth2.status == .coolingDown)
            #expect(primHealth2.cooldownUntil == t2.addingTimeInterval(120))

            // 3. While primary is cooling down, next request goes straight to backup without hitting primary again.
            let primaryCallsBefore = primaryCodex.recordedRequests.count
            let (_, code3) = try await postResponses()
            #expect(code3 == 200)
            #expect(primaryCodex.recordedRequests.count == primaryCallsBefore)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await primaryCodex.stop()
            try await backupCodex.stop()
            try await oauthStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await primaryCodex.stop()
            try? await backupCodex.stop()
            try? await oauthStub.stop()
            throw error
        }
    }

    @Test("Active ChatGPT quota polling refreshes on interval, pauses on system sleep, resumes on wake, supports manual refresh, handles 401 refresh, and streams status updates")
    func chatGPTActiveQuotaPollingSleepWakePauseResumeAndManualRefresh() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_500_000))
        let primaryResetEpoch = Int(clock.now.timeIntervalSince1970) + 10_000
        let secondaryResetEpoch = Int(clock.now.timeIntervalSince1970) + 400_000
        let usagePollCount = LockedIntBox()
        let forceTransient500 = LockedFlagBox(false)

        let oauthStub = StubHTTPServer { req, writer in
            guard req.method == "POST", req.uri == "/oauth/token" else {
                try await writer.send(status: .notFound, body: Data())
                return
            }
            let body = """
            {"access_token":"refreshed_usage_token","refresh_token":"rt_usage_rotated","expires_in":3600}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(body.utf8)
            )
        }

        let usageStub = StubHTTPServer { req, writer in
            guard req.method == "GET", req.uri == "/backend-api/wham/usage" else {
                try await writer.send(status: .notFound, body: Data("not found".utf8))
                return
            }

            if forceTransient500.value {
                try await writer.send(
                    status: .internalServerError,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":\"upstream temporarily unavailable\"}".utf8)
                )
                return
            }

            let accountHeader = req.headerValue("chatgpt-account-id")
            if accountHeader == "acct-one" {
                if req.headerValue("Authorization") != "Bearer refreshed_usage_token" {
                    try await writer.send(
                        status: .unauthorized,
                        headers: [("Content-Type", "application/json")],
                        body: Data("{\"error\":\"expired\"}".utf8)
                    )
                    return
                }
                let pollNum = usagePollCount.increment()
                let usedPrimary = min(90, 29 + pollNum) // 30 on first successful poll
                let body = """
                {
                  "plan_type": "plus",
                  "email": "one@example.com",
                  "rate_limit": {
                    "limit_reached": false,
                    "primary_window": {
                      "used_percent": \(usedPrimary),
                      "limit_window_seconds": 18000,
                      "reset_after_seconds": 10000,
                      "reset_at": \(primaryResetEpoch)
                    },
                    "secondary_window": {
                      "used_percent": 65.5,
                      "limit_window_seconds": 604800,
                      "reset_after_seconds": 400000,
                      "reset_at": \(secondaryResetEpoch)
                    }
                  }
                }
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
                return
            }

            if accountHeader == "acct-two" {
                // Alternative top-level shape to verify tolerant decoding.
                let body = """
                {
                  "plan_type": "pro",
                  "primary_window": {
                    "used_percent": 12,
                    "window_minutes": 300,
                    "reset_after_seconds": 7200
                  },
                  "secondary_window": {
                    "used_percent": 5,
                    "window_minutes": 10080,
                    "reset_after_seconds": 500000
                  }
                }
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
                return
            }

            try await writer.send(status: .badRequest, body: Data())
        }

        try await oauthStub.start()
        try await usageStub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-poll-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let powerSource = ManualSystemPowerEventSource()
        let codexBase = usageStub.baseURL.appendingPathComponent("backend-api/codex")

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                chatGPTAccounts: [
                    ChatGPTAccountConfig(id: "cg-one", displayName: "One", baseURL: codexBase),
                    ChatGPTAccountConfig(id: "cg-two", displayName: "Two", email: "two@example.com", baseURL: codexBase),
                ],
                primaryAccountIDs: [.chatGPT: "cg-one"]
            ),
            credentials: RelayCredentials(
                chatGPTTokens: [
                    "cg-one": ChatGPTOAuthCredential(
                        accessToken: "expired_usage_token",
                        refreshToken: "rt_usage_initial",
                        accountID: "acct-one",
                        expiresAt: clock.now.addingTimeInterval(3600)
                    ),
                    "cg-two": ChatGPTOAuthCredential(
                        accessToken: "valid_token_two",
                        refreshToken: "rt_two",
                        accountID: "acct-two",
                        expiresAt: clock.now.addingTimeInterval(3600)
                    ),
                ]
            ),
            chatGPTOAuth: ChatGPTOAuthConfiguration(issuerURL: oauthStub.baseURL, callbackPort: 0),
            chatGPTQuotaPollInterval: 0.06,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let gateway = RelayGateway(
            config: config,
            clock: clock,
            urlSessionConfiguration: directConfig,
            powerEventSource: powerSource
        )
        let address = try await gateway.start()

        do {
            let stream = await gateway.statusStream()
            let streamCollector = Task<[RelayStatusSnapshot], Never> {
                var collected: [RelayStatusSnapshot] = []
                for await snap in stream {
                    collected.append(snap)
                    if snap.activeChatGPTAccountID == "cg-two"
                        && snap.chatGPTQuotas.first(where: { $0.accountID == "cg-one" })?.source == .usageAPI
                    {
                        break
                    }
                }
                return collected
            }

            // 1. Manual refresh trigger updates both accounts (including 401 refresh for cg-one).
            await gateway.refreshChatGPTQuotas()

            let snapAfterManual = await gateway.statusSnapshot()
            let q1 = try #require(snapAfterManual.chatGPTQuotas.first { $0.accountID == "cg-one" })
            #expect(q1.source == .usageAPI)
            #expect(q1.planType == "plus")
            #expect(q1.email == "one@example.com")
            #expect(q1.primaryWindow?.remainingPercent != nil)
            #expect((q1.primaryWindow?.remainingPercent ?? -1) <= 70.0)
            #expect(q1.primaryWindow?.windowMinutes == 300)
            #expect(q1.primaryWindow?.resetAt == Date(timeIntervalSince1970: TimeInterval(primaryResetEpoch)))
            #expect(q1.secondaryWindow?.remainingPercent == 34.5)
            #expect(q1.secondaryWindow?.windowMinutes == 10080)
            #expect(q1.secondaryWindow?.resetAt == Date(timeIntervalSince1970: TimeInterval(secondaryResetEpoch)))
            #expect(q1.lastRefreshedAt != nil)

            let q2 = try #require(snapAfterManual.chatGPTQuotas.first { $0.accountID == "cg-two" })
            #expect(q2.source == .usageAPI)
            #expect(q2.planType == "pro")
            #expect(q2.fiveHourRemainingPercent == 88.0)
            #expect(q2.sevenDayRemainingPercent == 95.0)

            // 2. Switch active observed ChatGPT account and confirm GET /relay/status + stream reflect it.
            await gateway.selectActiveChatGPTAccount("cg-two")
            let streamedSnapshots = await streamCollector.value
            #expect(streamedSnapshots.last?.activeChatGPTAccountID == "cg-two")

            let (statusData, statusResp) = try await client.data(from: address.baseURL.appendingPathComponent("relay/status"))
            #expect((statusResp as? HTTPURLResponse)?.statusCode == 200)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let decoded = try decoder.decode(RelayStatusSnapshot.self, from: statusData)
            #expect(decoded.activeChatGPTAccountID == "cg-two")
            #expect(decoded.chatGPTQuotas.count == 2)

            // 3. Background polling increments automatically while awake (bounded wait for CI/parallel load).
            let countBeforeAwakeWait = usagePollCount.current
            let pollDeadline = Date().addingTimeInterval(1.5)
            while usagePollCount.current <= countBeforeAwakeWait && Date() < pollDeadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            let countAfterAwakeWait = usagePollCount.current
            #expect(countAfterAwakeWait > countBeforeAwakeWait)

            // 4. System sleep pauses background polling completely.
            powerSource.send(.willSleep)
            try await Task.sleep(for: .milliseconds(60))
            let countAtSleep = usagePollCount.current
            try await Task.sleep(for: .milliseconds(220))
            #expect(usagePollCount.current == countAtSleep)

            // 5. Transient 500 during manual refresh records error without erasing known quota windows.
            forceTransient500.set(true)
            await gateway.refreshChatGPTQuotas(accountID: "cg-two")
            let snapAfterError = await gateway.statusSnapshot()
            let q2AfterError = try #require(snapAfterError.chatGPTQuotas.first { $0.accountID == "cg-two" })
            #expect(q2AfterError.fiveHourRemainingPercent == 88.0)
            #expect(q2AfterError.lastError != nil)
            forceTransient500.set(false)

            // 6. System wake triggers immediate catch-up refresh and resumes polling.
            powerSource.send(.didWake)
            try await Task.sleep(for: .milliseconds(160))
            #expect(usagePollCount.current > countAtSleep)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await usageStub.stop()
            try await oauthStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await usageStub.stop()
            try? await oauthStub.stop()
            throw error
        }
    }

    @Test("OAuth callback tolerates duplicate query parameters without crashing and HTML-escapes error values")
    func oauthCallbackHandlesDuplicateQueryParamsAndEscapesHTML() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_600_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-oauth-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let oauthConfig = ChatGPTOAuthConfiguration(
            issuerURL: URL(string: "http://127.0.0.1:9")!,
            callbackHost: "127.0.0.1",
            callbackPort: 0
        )
        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: RelayPersistedConfig(host: "127.0.0.1", port: 0),
                chatGPTOAuth: oauthConfig,
                dataDirectory: tempDir
            ),
            clock: clock,
            urlSessionConfiguration: directConfig
        )
        _ = try await gateway.start()

        do {
            let session = try await gateway.beginChatGPTOAuthLogin(configuration: oauthConfig)
            let completionTask = Task { try await session.waitForCompletion() }

            // 1. Duplicate state query parameters with wrong state must return 400 without trapping.
            var dupStateComps = URLComponents(url: session.redirectURI, resolvingAgainstBaseURL: false)!
            dupStateComps.queryItems = [
                URLQueryItem(name: "state", value: "wrong-a"),
                URLQueryItem(name: "state", value: "wrong-b"),
                URLQueryItem(name: "code", value: "ignored"),
            ]
            let (_, dupStateResp) = try await client.data(from: dupStateComps.url!)
            #expect((dupStateResp as? HTTPURLResponse)?.statusCode == 400)

            // 2. Duplicate state + HTML-special characters in error parameter must be safely escaped in HTML response.
            let maliciousError = "<script>alert(\"x&y\")</script>'z'"
            var errorComps = URLComponents(url: session.redirectURI, resolvingAgainstBaseURL: false)!
            errorComps.queryItems = [
                URLQueryItem(name: "state", value: session.state),
                URLQueryItem(name: "state", value: "duplicate-ignored"),
                URLQueryItem(name: "error", value: maliciousError),
                URLQueryItem(name: "error", value: "second-error-ignored"),
            ]
            let (errorData, errorResp) = try await client.data(from: errorComps.url!)
            #expect((errorResp as? HTTPURLResponse)?.statusCode == 400)
            let html = String(decoding: errorData, as: UTF8.self)
            #expect(!html.contains("<script>"))
            #expect(html.contains("&lt;script&gt;alert(&quot;x&amp;y&quot;)&lt;/script&gt;&#39;z&#39;"))

            do {
                _ = try await completionTask.value
                Issue.record("Expected OAuth provider error")
            } catch let error as ChatGPTOAuthError {
                #expect(error == .oauthProviderError(code: maliciousError, description: nil))
            }

            client.invalidateAndCancel()
            try await gateway.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            throw error
        }
    }

    @Test("Selected ChatGPT account persists to config.json and survives gateway restarts with backward-compatible decoding")
    func selectedChatGPTAccountPersistsAcrossGatewayRestart() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_700_000))
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-selected-persist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RelayConfigStore(dataDirectory: tempDir)

        // 1. Backward compatibility: legacy config.json without selectedChatGPTAccountID must decode cleanly.
        let legacyJSON = """
        {
          "bailianAccounts": [],
          "chatGPTAccounts": [
            {
              "baseURL": "https://chatgpt.com/backend-api/codex",
              "displayName": "Account One",
              "id": "cg-one",
              "isEnabled": true,
              "models": []
            },
            {
              "baseURL": "https://chatgpt.com/backend-api/codex",
              "displayName": "Account Two",
              "id": "cg-two",
              "isEnabled": true,
              "models": []
            }
          ],
          "defaultProxyMode": {"systemDefault": {}},
          "defaultUpstreams": {
            "anthropicMessages": "bailian",
            "chatCompletions": "openai",
            "responses": "openai"
          },
          "host": "127.0.0.1",
          "localAuthEnabled": false,
          "openAIAccounts": [],
          "port": 0,
          "primaryAccountIDs": {
            "chatgpt": "cg-one"
          },
          "retentionDays": 90,
          "routingRules": [],
          "upstreamProxyOverrides": {}
        }
        """
        try Data(legacyJSON.utf8).write(to: store.configFileURL)

        let initialLoaded = try store.loadGatewayConfig()
        #expect(initialLoaded.chatGPTAccounts.count == 2)

        // 2. Gateway #1 starts with primary cg-one active, then switches observed account to cg-two.
        let gateway1 = RelayGateway(config: initialLoaded, clock: clock)
        _ = try await gateway1.start()
        do {
            #expect(await gateway1.statusSnapshot().activeChatGPTAccountID == "cg-one")
            await gateway1.selectActiveChatGPTAccount("cg-two")
            #expect(await gateway1.statusSnapshot().activeChatGPTAccountID == "cg-two")
            try await gateway1.stop()
        } catch {
            try? await gateway1.stop()
            throw error
        }

        // 3. Gateway #2 reloads from disk and immediately restores cg-two as the active ChatGPT account.
        let reloadedConfig = try store.loadGatewayConfig()
        let gateway2 = RelayGateway(config: reloadedConfig, clock: clock)
        _ = try await gateway2.start()
        do {
            let restoredSnapshot = await gateway2.statusSnapshot()
            #expect(restoredSnapshot.activeChatGPTAccountID == "cg-two")
            try await gateway2.stop()
        } catch {
            try? await gateway2.stop()
            throw error
        }
    }

    @Test("Re-authenticating a cooled-down ChatGPT account via Codex re-import immediately clears cooldown")
    func reauthenticatingCooledDownChatGPTAccountClearsCooldownImmediately() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_800_000))
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-chatgpt-reauth-cooldown-\(UUID().uuidString)", isDirectory: true)
        let dataDir = tempRoot.appendingPathComponent("app-data", isDirectory: true)
        let codexDir = tempRoot.appendingPathComponent("codex-home", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let expTimestamp = Int(clock.now.timeIntervalSince1970) + 3600
        let staleAccessToken = makeTestJWT(payload: [
            "exp": expTimestamp,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acct-reauth-5555",
                "chatgpt_plan_type": "plus",
            ],
            "https://api.openai.com/profile": [
                "email": "reauth@example.com",
            ],
        ])
        let freshAccessToken = makeTestJWT(payload: [
            "exp": expTimestamp + 3600,
            "nonce": "fresh-v2",
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acct-reauth-5555",
                "chatgpt_plan_type": "plus",
            ],
            "https://api.openai.com/profile": [
                "email": "reauth@example.com",
            ],
        ])

        let oauthStub = StubHTTPServer { _, writer in
            try await writer.send(
                status: .badRequest,
                headers: [("Content-Type", "application/json")],
                body: Data("{\"error\":\"invalid_grant\"}".utf8)
            )
        }
        let codexStub = StubHTTPServer { req, writer in
            guard req.headerValue("Authorization") == "Bearer \(freshAccessToken)" else {
                try await writer.send(
                    status: .unauthorized,
                    headers: [("Content-Type", "application/json")],
                    body: Data("{\"error\":{\"message\":\"Session revoked\"}}".utf8)
                )
                return
            }
            let body = """
            {"id":"resp_recovered","object":"response","model":"gpt-5.3-codex","output":[],"usage":{"input_tokens":8,"output_tokens":4}}
            """
            try await writer.send(
                status: .ok,
                headers: [("Content-Type", "application/json")],
                body: Data(body.utf8)
            )
        }
        try await oauthStub.start()
        try await codexStub.start()

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let client = URLSession(configuration: directConfig)

        let codexBaseURL = codexStub.baseURL.appendingPathComponent("backend-api/codex")
        let gateway = RelayGateway(
            config: RelayGatewayConfig(
                persisted: RelayPersistedConfig(host: "127.0.0.1", port: 0),
                chatGPTOAuth: ChatGPTOAuthConfiguration(issuerURL: oauthStub.baseURL, callbackPort: 0),
                chatGPTQuotaPollInterval: 3600,
                dataDirectory: dataDir
            ),
            clock: clock,
            urlSessionConfiguration: directConfig
        )
        let address = try await gateway.start()

        do {
            let codexAuthURL = codexDir.appendingPathComponent("auth.json")
            func writeCodexAuth(accessToken: String, refreshToken: String) throws {
                let authJSON = """
                {
                  "auth_mode": "chatgpt",
                  "tokens": {
                    "access_token": "\(accessToken)",
                    "refresh_token": "\(refreshToken)",
                    "account_id": "acct-reauth-5555"
                  }
                }
                """
                try Data(authJSON.utf8).write(to: codexAuthURL)
            }

            // 1. Import initial stale credential.
            try writeCodexAuth(accessToken: staleAccessToken, refreshToken: "rt_stale")
            let initial = try await gateway.importCodexAuth(from: codexAuthURL, baseURL: codexBaseURL)

            // 2. Request fails with 401 -> refresh fails -> account enters cooldown.
            var req1 = URLRequest(url: address.baseURL.appendingPathComponent("chatgpt/v1/responses"))
            req1.httpMethod = "POST"
            req1.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req1.httpBody = Data("{\"model\":\"gpt-5.3-codex\",\"stream\":false,\"input\":\"ping\"}".utf8)
            let (_, resp1) = try await client.data(for: req1)
            #expect((resp1 as? HTTPURLResponse)?.statusCode == 401)

            let healthBefore = await gateway.accountHealthSnapshots()
            let cooled = try #require(healthBefore.first { $0.accountID == initial.account.id })
            #expect(cooled.status == .coolingDown)

            // 3. Re-import fresh credential without advancing clock -> cooldown must clear immediately.
            try writeCodexAuth(accessToken: freshAccessToken, refreshToken: "rt_fresh")
            _ = try await gateway.importCodexAuth(from: codexAuthURL, baseURL: codexBaseURL)

            let healthAfter = await gateway.accountHealthSnapshots()
            let recovered = try #require(healthAfter.first { $0.accountID == initial.account.id })
            #expect(recovered.status == .healthy)
            #expect(recovered.cooldownUntil == nil)

            // 4. Subsequent request succeeds immediately without waiting for cooldown expiry.
            let (_, resp2) = try await client.data(for: req1)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await codexStub.stop()
            try await oauthStub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await codexStub.stop()
            try? await oauthStub.stop()
            throw error
        }
    }

    @Test("Prolite single 7d window maps to sevenDay (not fiveHour), ignores zero-minute header placeholders, and clears stale secondary window on usage API refresh")
    func proliteSingleSevenDayWindowAndZeroDurationPlaceholder() async throws {
        let clock = ManualClock(initialDate: Date(timeIntervalSince1970: 1_760_600_000))
        let usageMode = LockedStringBox()
        usageMode.set("two_windows")

        let stub = StubHTTPServer { req, writer in
            if req.uri == "/backend-api/wham/usage" {
                if usageMode.value == "two_windows" {
                    let body = """
                    {
                      "plan_type": "pro",
                      "email": "prolite@example.com",
                      "rate_limit": {
                        "limit_reached": false,
                        "primary_window": {
                          "used_percent": 15,
                          "limit_window_seconds": 18000,
                          "reset_after_seconds": 7200
                        },
                        "secondary_window": {
                          "used_percent": 30,
                          "limit_window_seconds": 604800,
                          "reset_after_seconds": 250000
                        }
                      }
                    }
                    """
                    try await writer.send(
                        status: .ok,
                        headers: [("Content-Type", "application/json")],
                        body: Data(body.utf8)
                    )
                    return
                }

                let body = """
                {
                  "plan_type": "prolite",
                  "email": "prolite@example.com",
                  "rate_limit": {
                    "limit_reached": false,
                    "primary_window": {
                      "used_percent": 2,
                      "limit_window_seconds": 604800,
                      "reset_after_seconds": 341897
                    },
                    "secondary_window": null
                  }
                }
                """
                try await writer.send(
                    status: .ok,
                    headers: [("Content-Type", "application/json")],
                    body: Data(body.utf8)
                )
                return
            }

            // Codex responses endpoint returning 7d primary + 0-minute secondary placeholder headers
            try await writer.send(
                status: .ok,
                headers: [
                    ("Content-Type", "application/json"),
                    ("x-codex-plan-type", "prolite"),
                    ("x-codex-primary-used-percent", "3"),
                    ("x-codex-primary-window-minutes", "10080"),
                    ("x-codex-primary-reset-after-seconds", "340000"),
                    ("x-codex-secondary-used-percent", "0"),
                    ("x-codex-secondary-window-minutes", "0"),
                    ("x-codex-secondary-reset-after-seconds", "0"),
                ],
                body: Data("""
                {"id":"resp_prolite","object":"response","model":"gpt-5.3-codex","status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}],"usage":{"input_tokens":10,"output_tokens":5}}
                """.utf8)
            )
        }
        try await stub.start()

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-prolite-quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let codexBase = stub.baseURL.appendingPathComponent("backend-api/codex")
        let account = ChatGPTAccountConfig(
            id: "cg-prolite",
            displayName: "Prolite",
            email: "prolite@example.com",
            planType: "prolite",
            baseURL: codexBase
        )
        let credentials = RelayCredentials(
            chatGPTTokens: [
                "cg-prolite": ChatGPTOAuthCredential(
                    accessToken: "token_prolite",
                    refreshToken: "refresh_prolite",
                    accountID: "acct-prolite",
                    expiresAt: clock.now.addingTimeInterval(3600)
                )
            ]
        )

        let config = RelayGatewayConfig(
            persisted: RelayPersistedConfig(
                host: "127.0.0.1",
                port: 0,
                chatGPTAccounts: [account],
                primaryAccountIDs: [.chatGPT: "cg-prolite"],
                routingRules: [
                    ModelRoutingRule(pattern: "gpt-5*", upstreamType: .chatGPT)
                ]
            ),
            credentials: credentials,
            chatGPTQuotaPollInterval: 3600,
            dataDirectory: tempDir
        )

        let directConfig = URLSessionConfiguration.ephemeral
        directConfig.connectionProxyDictionary = [:]
        let gateway = RelayGateway(config: config, clock: clock, urlSessionConfiguration: directConfig)
        let client = URLSession(configuration: directConfig)

        do {
            let address = try await gateway.start()

            // 1. Seed a 2-window snapshot first, then switch usage API to single-window prolite.
            await gateway.refreshChatGPTQuotas(accountID: "cg-prolite")
            let initial = try #require(await gateway.chatGPTQuotaSnapshots().first { $0.accountID == "cg-prolite" })
            #expect(initial.fiveHourRemainingPercent == 85.0)
            #expect(initial.sevenDayRemainingPercent == 70.0)
            #expect(initial.displayWindows.map(\.shortLabel) == ["5h", "7d"])

            usageMode.set("prolite_single_7d")
            await gateway.refreshChatGPTQuotas(accountID: "cg-prolite")

            let afterUsage = try #require(await gateway.chatGPTQuotaSnapshots().first { $0.accountID == "cg-prolite" })
            #expect(afterUsage.planType == "prolite")
            #expect(afterUsage.primaryWindow?.windowMinutes == 10080)
            #expect(afterUsage.primaryWindow?.durationLabel == "7d")
            #expect(afterUsage.secondaryWindow == nil)
            #expect(afterUsage.fiveHourRemainingPercent == nil)
            #expect(afterUsage.sevenDayRemainingPercent == 98.0)
            #expect(afterUsage.displayWindows.map(\.title) == ["7d Window"])
            #expect(afterUsage.headlineWindow?.shortLabel == "7d")
            #expect(afterUsage.headlineWindow?.window.remainingPercent == 98.0)

            // 2. Proxy a Codex request whose response headers carry x-codex-secondary-window-minutes: 0.
            var req = URLRequest(url: address.baseURL.appendingPathComponent("v1/responses"))
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(#"{"model":"gpt-5.3-codex","stream":false,"input":"hi"}"#.utf8)
            let (_, resp) = try await client.data(for: req)
            #expect((resp as? HTTPURLResponse)?.statusCode == 200)

            let afterHeaders = try #require(await gateway.chatGPTQuotaSnapshots().first { $0.accountID == "cg-prolite" })
            #expect(afterHeaders.primaryWindow?.windowMinutes == 10080)
            #expect(afterHeaders.secondaryWindow == nil)
            #expect(afterHeaders.fiveHourRemainingPercent == nil)
            #expect(afterHeaders.sevenDayRemainingPercent == 97.0)
            #expect(afterHeaders.displayWindows.map(\.shortLabel) == ["7d"])

            // 3. Even if a 2-window snapshot was present, an explicit 0-minute secondary header clears it.
            usageMode.set("two_windows")
            await gateway.refreshChatGPTQuotas(accountID: "cg-prolite")
            let reseeded = try #require(await gateway.chatGPTQuotaSnapshots().first { $0.accountID == "cg-prolite" })
            #expect(reseeded.secondaryWindow != nil)

            let (_, resp2) = try await client.data(for: req)
            #expect((resp2 as? HTTPURLResponse)?.statusCode == 200)
            let clearedByHeader = try #require(await gateway.chatGPTQuotaSnapshots().first { $0.accountID == "cg-prolite" })
            #expect(clearedByHeader.secondaryWindow == nil)
            #expect(clearedByHeader.fiveHourRemainingPercent == nil)
            #expect(clearedByHeader.sevenDayRemainingPercent == 97.0)

            client.invalidateAndCancel()
            try await gateway.stop()
            try await stub.stop()
        } catch {
            client.invalidateAndCancel()
            try? await gateway.stop()
            try? await stub.stop()
            throw error
        }
    }
}

private final class LockedFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Bool

    init(_ initial: Bool) {
        self.storage = initial
    }

    var value: Bool {
        lock.withLock { storage }
    }

    func set(_ newValue: Bool) {
        lock.withLock { storage = newValue }
    }
}

private final class ManualSystemPowerEventSource: SystemPowerEventSource, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<SystemPowerEvent>.Continuation] = [:]

    func events() -> AsyncStream<SystemPowerEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            lock.withLock { continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { _ = self?.continuations.removeValue(forKey: id) }
            }
        }
    }

    func send(_ event: SystemPowerEvent) {
        let active = lock.withLock { Array(continuations.values) }
        for cont in active {
            cont.yield(event)
        }
    }
}

private final class LockedStringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: String?

    var value: String? {
        lock.withLock { storage }
    }

    func set(_ newValue: String?) {
        lock.withLock { storage = newValue }
    }
}

private final class LockedIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var current: Int {
        lock.withLock { storage }
    }

    @discardableResult
    func increment() -> Int {
        lock.withLock {
            storage += 1
            return storage
        }
    }
}

private func parseFormURLEncoded(_ text: String) -> [String: String] {
    var comps = URLComponents()
    comps.percentEncodedQuery = text.replacingOccurrences(of: "+", with: "%20")
    var result: [String: String] = [:]
    for item in comps.queryItems ?? [] {
        if let value = item.value {
            result[item.name] = value
        }
    }
    return result
}

private func makeTestJWT(payload: [String: Any]) -> String {
    let headerData = try! JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT"])
    let payloadData = try! JSONSerialization.data(withJSONObject: payload)
    return "\(base64URLEncode(headerData)).\(base64URLEncode(payloadData)).signature"
}

private func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
