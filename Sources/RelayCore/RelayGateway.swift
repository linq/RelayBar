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
    private let calendar: Calendar
    private let urlSessionConfiguration: URLSessionConfiguration?
    private let healthRegistry: AccountHealthRegistry
    private let observabilityHub: RelayObservabilityHub
    private var upstreamClientPool: UpstreamHTTPClientPool?
    private var eventLoopGroup: MultiThreadedEventLoopGroup?
    private var serverChannel: (any Channel)?
    private var currentBoundAddress: BoundAddress?
    private var dailyPruneTask: Task<Void, Never>?

    public init(
        config: RelayGatewayConfig = RelayGatewayConfig(),
        clock: any RelayClock = SystemRelayClock(),
        calendar: Calendar = .current,
        urlSessionConfiguration: URLSessionConfiguration? = nil
    ) {
        self.config = config
        self.clock = clock
        self.calendar = calendar
        self.urlSessionConfiguration = urlSessionConfiguration
        let healthRegistry = AccountHealthRegistry(
            primaryAccountIDs: config.primaryAccountIDs,
            clock: clock
        )
        self.healthRegistry = healthRegistry
        let hub = RelayObservabilityHub(
            host: config.host,
            version: config.version,
            retentionDays: config.retentionDays,
            clock: clock,
            calendar: calendar
        )
        hub.setAccountHealthProvider { now in
            healthRegistry.snapshots(for: config, at: now)
        }
        healthRegistry.setOnChange { [weak hub] in
            hub?.notifyStateChanged()
        }
        self.observabilityHub = hub
    }

    public var boundAddress: BoundAddress? {
        currentBoundAddress
    }

    public var isRunning: Bool {
        serverChannel != nil
    }

    public func statusSnapshot(recentLimit: Int = 20) -> RelayStatusSnapshot {
        observabilityHub.statusSnapshot(recentLimit: recentLimit)
    }

    public func statusStream(recentLimit: Int = 20) -> AsyncStream<RelayStatusSnapshot> {
        observabilityHub.statusStream(recentLimit: recentLimit)
    }

    public func queryRequestHistory(limit: Int = 100) throws -> [RequestMetricRecord] {
        try observabilityHub.queryRequestHistory(limit: limit)
    }

    public func clearHistory() throws {
        try observabilityHub.clearHistory()
    }

    public func accountHealthSnapshots() -> [AccountHealthSnapshot] {
        healthRegistry.snapshots(for: config)
    }

    public func setPrimaryAccount(_ accountID: String?, for upstreamType: UpstreamType) {
        healthRegistry.setPrimaryAccountID(accountID, for: upstreamType)
    }

    public func clearCooldown(for upstreamType: UpstreamType, accountID: String) {
        healthRegistry.clearCooldown(upstreamType: upstreamType, accountID: accountID)
    }

    public func start() async throws -> BoundAddress {
        guard serverChannel == nil else {
            throw RelayGatewayError.alreadyRunning
        }

        let dbURL = config.dataDirectory.appendingPathComponent("metrics.sqlite")
        let metricsStore = try SQLiteMetricsStore(databaseURL: dbURL)
        observabilityHub.attachStore(metricsStore)

        // Default configuration automatically inherits macOS system proxy settings.
        let sessionConfig = urlSessionConfiguration ?? URLSessionConfiguration.default
        let clientPool = UpstreamHTTPClientPool(baseConfiguration: sessionConfig)
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

        let config = self.config
        let healthRegistry = self.healthRegistry
        let clock = self.clock
        let observabilityHub = self.observabilityHub

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(
                        GatewayHTTPHandler(
                            config: config,
                            healthRegistry: healthRegistry,
                            clock: clock,
                            upstreamClientPool: clientPool,
                            observabilityHub: observabilityHub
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

            self.upstreamClientPool = clientPool
            self.eventLoopGroup = group
            self.serverChannel = channel
            let address = BoundAddress(host: config.host, port: port)
            self.currentBoundAddress = address
            self.observabilityHub.setRunning(true, boundAddress: address)
            self.dailyPruneTask = Task { [observabilityHub] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(86_400))
                    guard !Task.isCancelled else { break }
                    _ = try? observabilityHub.pruneExpiredHistory()
                }
            }
            return address
        } catch {
            let store = observabilityHub.detachStore()
            store?.close()
            clientPool.invalidateAndCancel()
            try? await group.shutdownGracefully()
            throw error
        }
    }

    public func stop() async throws {
        dailyPruneTask?.cancel()
        dailyPruneTask = nil

        let clientPool = upstreamClientPool
        let channel = serverChannel
        let group = eventLoopGroup

        upstreamClientPool = nil
        serverChannel = nil
        eventLoopGroup = nil
        currentBoundAddress = nil
        observabilityHub.setRunning(false, boundAddress: nil)

        clientPool?.invalidateAndCancel()
        if let channel {
            try await channel.close().get()
        }
        if let group {
            try await group.shutdownGracefully()
        }
        let store = observabilityHub.detachStore()
        store?.close()
    }
}
