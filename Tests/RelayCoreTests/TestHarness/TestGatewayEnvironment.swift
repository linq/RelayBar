import Foundation
import RelayCore

final class TestGatewayEnvironment: @unchecked Sendable {
    let tempDirectory: URL
    let clock: ManualClock
    let stubUpstream: StubHTTPServer
    let gateway: RelayGateway
    let address: BoundAddress
    let clientSession: URLSession

    private init(
        tempDirectory: URL,
        clock: ManualClock,
        stubUpstream: StubHTTPServer,
        gateway: RelayGateway,
        address: BoundAddress
    ) {
        self.tempDirectory = tempDirectory
        self.clock = clock
        self.stubUpstream = stubUpstream
        self.gateway = gateway
        self.address = address

        let clientConfig = URLSessionConfiguration.ephemeral
        clientConfig.connectionProxyDictionary = [:]
        self.clientSession = URLSession(configuration: clientConfig)
    }

    static func start(
        localBearerToken: String? = nil,
        openAIAPIKey: String = "sk-test-upstream-key",
        includeUpstream: Bool = true,
        upstreamHandler: @escaping StubHTTPServer.Handler = StubHTTPServer.defaultHandler
    ) async throws -> TestGatewayEnvironment {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let clock = ManualClock()
        let stubUpstream = StubHTTPServer(handler: upstreamHandler)
        try await stubUpstream.start()

        let upstreamConfig: OpenAIUpstreamConfig? = includeUpstream
            ? OpenAIUpstreamConfig(baseURL: stubUpstream.baseURL, apiKey: openAIAPIKey)
            : nil

        let config = RelayGatewayConfig(
            host: "127.0.0.1",
            port: 0,
            localBearerToken: localBearerToken,
            openAIUpstream: upstreamConfig,
            dataDirectory: tempDir
        )

        let gateway = RelayGateway(config: config, clock: clock)
        let address = try await gateway.start()

        return TestGatewayEnvironment(
            tempDirectory: tempDir,
            clock: clock,
            stubUpstream: stubUpstream,
            gateway: gateway,
            address: address
        )
    }

    func shutdown() async {
        clientSession.invalidateAndCancel()
        try? await gateway.stop()
        try? await stubUpstream.stop()
        try? FileManager.default.removeItem(at: tempDirectory)
    }

    static func withEnvironment<T>(
        localBearerToken: String? = nil,
        openAIAPIKey: String = "sk-test-upstream-key",
        includeUpstream: Bool = true,
        upstreamHandler: @escaping StubHTTPServer.Handler = StubHTTPServer.defaultHandler,
        body: (TestGatewayEnvironment) async throws -> T
    ) async throws -> T {
        let env = try await start(
            localBearerToken: localBearerToken,
            openAIAPIKey: openAIAPIKey,
            includeUpstream: includeUpstream,
            upstreamHandler: upstreamHandler
        )
        do {
            let result = try await body(env)
            await env.shutdown()
            return result
        } catch {
            await env.shutdown()
            throw error
        }
    }
}
