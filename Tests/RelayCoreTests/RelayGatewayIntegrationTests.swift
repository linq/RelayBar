import Foundation
import Testing
import RelayCore

@Suite("RelayGateway Integration")
struct RelayGatewayIntegrationTests {
    @Test("GET /health returns ok status and version even when local auth is enabled")
    func healthEndpointReturnsStatusAndVersion() async throws {
        try await TestGatewayEnvironment.withEnvironment(localBearerToken: "secret-local-token") { env in
            let url = env.address.baseURL.appendingPathComponent("health")
            let (data, response) = try await env.clientSession.data(from: url)
            let httpResponse = try #require(response as? HTTPURLResponse)

            #expect(httpResponse.statusCode == 200)

            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["status"] as? String == "ok")
            #expect(json["version"] as? String == RelayCoreVersion.current)
        }
    }

    @Test("Business requests without or with wrong Bearer token return 401 when local auth is enabled")
    func localBearerTokenRejectsUnauthorizedRequests() async throws {
        try await TestGatewayEnvironment.withEnvironment(localBearerToken: "secret-local-token") { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")

            // 1. Missing Authorization header
            var missingAuthReq = URLRequest(url: url)
            missingAuthReq.httpMethod = "POST"
            missingAuthReq.httpBody = Data("{\"model\":\"gpt-4o-mini\",\"messages\":[]}".utf8)
            missingAuthReq.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let (_, missingResp) = try await env.clientSession.data(for: missingAuthReq)
            let missingHTTP = try #require(missingResp as? HTTPURLResponse)
            #expect(missingHTTP.statusCode == 401)

            // 2. Wrong Bearer token
            var wrongAuthReq = missingAuthReq
            wrongAuthReq.setValue("Bearer wrong-token", forHTTPHeaderField: "Authorization")

            let (_, wrongResp) = try await env.clientSession.data(for: wrongAuthReq)
            let wrongHTTP = try #require(wrongResp as? HTTPURLResponse)
            #expect(wrongHTTP.statusCode == 401)

            // Unauthorized requests must not reach upstream
            #expect(env.stubUpstream.recordedRequests.isEmpty)

            // 3. Correct Bearer token is allowed through to upstream
            var validAuthReq = missingAuthReq
            validAuthReq.setValue("Bearer secret-local-token", forHTTPHeaderField: "Authorization")

            let (_, validResp) = try await env.clientSession.data(for: validAuthReq)
            let validHTTP = try #require(validResp as? HTTPURLResponse)
            #expect(validHTTP.statusCode == 200)
            #expect(env.stubUpstream.recordedRequests.count == 1)
        }
    }

    @Test("POST /v1/chat/completions forwards non-streaming request and response natively")
    func nonStreamingChatCompletionsPassthrough() async throws {
        let upstreamReply = """
        {"id":"chatcmpl-123","object":"chat.completion","model":"gpt-4o-mini","choices":[{"index":0,"message":{"role":"assistant","content":"hello from stub"},"finish_reason":"stop"}]}
        """

        try await TestGatewayEnvironment.withEnvironment(
            localBearerToken: "local-secret",
            openAIAPIKey: "sk-upstream-secret",
            upstreamHandler: { _, writer in
                try await writer.send(
                    status: .ok,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("x-request-id", "req-stub-001"),
                    ],
                    body: Data(upstreamReply.utf8)
                )
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")
            let requestBody = Data("""
            {"model":"gpt-4o-mini","messages":[{"role":"user","content":"hi"}]}
            """.utf8)

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = requestBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("Bearer local-secret", forHTTPHeaderField: "Authorization")

            let (data, response) = try await env.clientSession.data(for: request)
            let httpResponse = try #require(response as? HTTPURLResponse)

            #expect(httpResponse.statusCode == 200)
            #expect(httpResponse.value(forHTTPHeaderField: "x-request-id") == "req-stub-001")
            #expect(String(data: data, encoding: .utf8) == upstreamReply)

            let recorded = try #require(env.stubUpstream.recordedRequests.first)
            #expect(recorded.method == "POST")
            #expect(recorded.uri == "/v1/chat/completions")
            #expect(recorded.headerValue("Authorization") == "Bearer sk-upstream-secret")
            #expect(recorded.body == requestBody)
        }
    }

    @Test("POST /v1/chat/completions forwards SSE chunks in real time without buffering full response")
    func streamingChatCompletionsForwardsChunksInRealTime() async throws {
        let (releaseSecondChunk, releaseContinuation) = AsyncStream<Void>.makeStream()

        try await TestGatewayEnvironment.withEnvironment(
            localBearerToken: nil,
            openAIAPIKey: "sk-stream-key",
            upstreamHandler: { _, writer in
                try await writer.writeHead(
                    status: .ok,
                    headers: [
                        ("Content-Type", "text/event-stream"),
                        ("Cache-Control", "no-cache"),
                    ]
                )
                try await writer.writeChunk("data: {\"id\":\"chatcmpl-s1\",\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}\n\n")

                // Hold the stream open until the client confirms it received chunk 1 in real time.
                for await _ in releaseSecondChunk {
                    break
                }

                try await writer.writeChunk("data: {\"id\":\"chatcmpl-s1\",\"choices\":[{\"delta\":{\"content\":\" world\"}}]}\n\n")
                try await writer.writeChunk("data: [DONE]\n\n")
                try await writer.finish()
            }
        ) { env in
            let url = env.address.baseURL.appendingPathComponent("v1/chat/completions")
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data("""
            {"model":"gpt-4o-mini","stream":true,"messages":[{"role":"user","content":"hi"}]}
            """.utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let (bytes, response) = try await env.clientSession.bytes(for: request)
            let httpResponse = try #require(response as? HTTPURLResponse)
            #expect(httpResponse.statusCode == 200)
            #expect(httpResponse.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true)

            var receivedLines: [String] = []
            var releasedSecondChunk = false

            for try await line in bytes.lines {
                receivedLines.append(line)
                if !releasedSecondChunk && line.contains("\"Hello\"") {
                    releasedSecondChunk = true
                    releaseContinuation.yield()
                    releaseContinuation.finish()
                }
            }

            #expect(releasedSecondChunk == true)
            #expect(receivedLines.count == 3)
            #expect(receivedLines[0].contains("\"Hello\""))
            #expect(receivedLines[1].contains("\" world\""))
            #expect(receivedLines[2] == "data: [DONE]")

            let recorded = try #require(env.stubUpstream.recordedRequests.first)
            #expect(recorded.headerValue("Authorization") == "Bearer sk-stream-key")
        }
    }
}
