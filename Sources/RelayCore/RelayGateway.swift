import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

public enum RelayGatewayError: Error, Sendable, Equatable {
    case alreadyRunning
    case failedToBindPort
}

public actor RelayGateway {
    private let config: RelayGatewayConfig
    private let clock: any RelayClock
    private let urlSessionConfiguration: URLSessionConfiguration?
    private var upstreamClient: UpstreamHTTPClient?
    private var eventLoopGroup: MultiThreadedEventLoopGroup?
    private var serverChannel: (any Channel)?
    private var currentBoundAddress: BoundAddress?

    public init(
        config: RelayGatewayConfig = RelayGatewayConfig(),
        clock: any RelayClock = SystemRelayClock(),
        urlSessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.config = config
        self.clock = clock
        self.urlSessionConfiguration = urlSessionConfiguration
    }

    public var boundAddress: BoundAddress? {
        currentBoundAddress
    }

    public var isRunning: Bool {
        serverChannel != nil
    }

    public func start() async throws -> BoundAddress {
        guard serverChannel == nil else {
            throw RelayGatewayError.alreadyRunning
        }

        // Default configuration automatically inherits macOS system proxy settings.
        let sessionConfig = urlSessionConfiguration ?? URLSessionConfiguration.default
        let client = UpstreamHTTPClient(configuration: sessionConfig)
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

        let config = self.config
        let clock = self.clock

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(
                        GatewayHTTPHandler(
                            config: config,
                            clock: clock,
                            upstreamClient: client
                        )
                    )
                }
            }
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)

        do {
            let channel = try await bootstrap.bind(host: config.host, port: config.port).get()
            guard let port = channel.localAddress?.port else {
                try await channel.close().get()
                throw RelayGatewayError.failedToBindPort
            }

            self.upstreamClient = client
            self.eventLoopGroup = group
            self.serverChannel = channel
            let address = BoundAddress(host: config.host, port: port)
            self.currentBoundAddress = address
            return address
        } catch {
            client.invalidateAndCancel()
            try? await group.shutdownGracefully()
            throw error
        }
    }

    public func stop() async throws {
        let client = upstreamClient
        let channel = serverChannel
        let group = eventLoopGroup

        upstreamClient = nil
        serverChannel = nil
        eventLoopGroup = nil
        currentBoundAddress = nil

        client?.invalidateAndCancel()
        if let channel {
            try await channel.close().get()
        }
        if let group {
            try await group.shutdownGracefully()
        }
    }
}
