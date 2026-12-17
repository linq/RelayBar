import Foundation
import RelayCore

final class TestGatewayEnvironment: @unchecked Sendable {
    let tempDirectory: URL
    let ownsTempDirectory: Bool
    let clock: ManualClock
    let stubUpstream: StubHTTPServer
    let gateway: RelayGateway
    let address: BoundAddress
    let clientSession: URLSession

    private init(
        tempDirectory: URL,
        ownsTempDirectory: Bool,
        clock: ManualClock,
        stubUpstream: StubHTTPServer,
        gateway: RelayGateway,
        address: BoundAddress
    ) {
        self.tempDirectory = tempDirectory
        self.ownsTempDirectory = ownsTempDirectory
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
        clock: ManualClock = ManualClock(),
        dataDirectory: URL? = nil,
        retentionDays: Int = 90,
        upstreamSessionConfiguration: URLSessionConfiguration? = nil,
        upstreamHandler: @escaping StubHTTPServer.Handler = StubHTTPServer.defaultHandler
    ) async throws -> TestGatewayEnvironment {
        let ownsTempDirectory = (dataDirectory == nil)
        let tempDir: URL
        if let dataDirectory {
            tempDir = dataDirectory
        } else {
            tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("relaybar-tests-\(UUID().uuidString)", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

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
            dataDirectory: tempDir,
            retentionDays: retentionDays
        )

        let gateway = RelayGateway(
            config: config,
            clock: clock,
            urlSessionConfiguration: upstreamSessionConfiguration
        )
        let address = try await gateway.start()

        return TestGatewayEnvironment(
            tempDirectory: tempDir,
            ownsTempDirectory: ownsTempDirectory,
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
        if ownsTempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    static func withEnvironment<T>(
        localBearerToken: String? = nil,
        openAIAPIKey: String = "sk-test-upstream-key",
        includeUpstream: Bool = true,
        clock: ManualClock = ManualClock(),
        dataDirectory: URL? = nil,
        retentionDays: Int = 90,
        upstreamSessionConfiguration: URLSessionConfiguration? = nil,
        upstreamHandler: @escaping StubHTTPServer.Handler = StubHTTPServer.defaultHandler,
        body: (TestGatewayEnvironment) async throws -> T
    ) async throws -> T {
        let env = try await start(
            localBearerToken: localBearerToken,
            openAIAPIKey: openAIAPIKey,
            includeUpstream: includeUpstream,
            clock: clock,
            dataDirectory: dataDirectory,
            retentionDays: retentionDays,
            upstreamSessionConfiguration: upstreamSessionConfiguration,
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
