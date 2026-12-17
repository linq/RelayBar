import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

public enum RelayGatewayError: Error, Sendable, Equatable {
    case alreadyRunning
    case failedToBindPort
}

public actor RelayGateway {
    private let configBox: LiveGatewayConfigBox
    private let configStore: RelayConfigStore
    private let clock: any RelayClock
    private let calendar: Calendar
    private let urlSessionConfiguration: URLSessionConfiguration?
    private let powerEventSource: any SystemPowerEventSource
    private let healthRegistry: AccountHealthRegistry
    private let quotaRegistry: ChatGPTQuotaRegistry
    private let tokenManager: ChatGPTTokenManager
    private let quotaPoller: ChatGPTQuotaPoller
    private let observabilityHub: RelayObservabilityHub
    private var upstreamClientPool: UpstreamHTTPClientPool?
    private var upstreamWebSocketPool: UpstreamWebSocketClientPool?
    private var eventLoopGroup: MultiThreadedEventLoopGroup?
    private var serverChannel: (any Channel)?
    private var currentBoundAddress: BoundAddress?
    private var dailyPruneTask: Task<Void, Never>?

    public init(
        config: RelayGatewayConfig = RelayGatewayConfig(),
        clock: any RelayClock = SystemRelayClock(),
        calendar: Calendar = .current,
        urlSessionConfiguration: URLSessionConfiguration? = nil,
        powerEventSource: (any SystemPowerEventSource)? = nil
    ) {
        let configBox = LiveGatewayConfigBox(config)
        let configStore = RelayConfigStore(dataDirectory: config.dataDirectory)
        let resolvedPowerSource = powerEventSource ?? MacOSSystemPowerEventSource()
        let baseSessionConfig = urlSessionConfiguration ?? URLSessionConfiguration.default

        self.configBox = configBox
        self.configStore = configStore
        self.clock = clock
        self.calendar = calendar
        self.urlSessionConfiguration = urlSessionConfiguration
        self.powerEventSource = resolvedPowerSource
        let healthRegistry = AccountHealthRegistry(
            primaryAccountIDs: config.primaryAccountIDs,
            clock: clock
        )
        self.healthRegistry = healthRegistry
        let quotaRegistry = ChatGPTQuotaRegistry()
        self.quotaRegistry = quotaRegistry
        let tokenManager = ChatGPTTokenManager(
            configBox: configBox,
            configStore: configStore,
            clock: clock
        )
        self.tokenManager = tokenManager
        self.quotaPoller = ChatGPTQuotaPoller(
            configBox: configBox,
            quotaRegistry: quotaRegistry,
            tokenManager: tokenManager,
            clock: clock,
            baseSessionConfiguration: baseSessionConfig,
            powerEventSource: resolvedPowerSource
        )
        let hub = RelayObservabilityHub(
            host: config.host,
            version: config.version,
            retentionDays: config.retentionDays,
            clock: clock,
            calendar: calendar
        )
        hub.setAccountHealthProvider { now in
            healthRegistry.snapshots(for: configBox.current, at: now)
        }
        hub.setChatGPTQuotaProvider {
            quotaRegistry.snapshotState(
                for: configBox.current,
                primaryAccountID: healthRegistry.primaryAccountID(for: .chatGPT)
            )
        }
        healthRegistry.setOnChange { [weak hub] in
            hub?.notifyStateChanged()
        }
        quotaRegistry.setOnChange { [weak hub] in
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

    public func overviewMetrics(range: MetricsTimeRange) throws -> OverviewMetricsSummary {
        if observabilityHub.hasAttachedStore {
            return try observabilityHub.overviewMetrics(range: range)
        }
        let dbURL = configBox.current.dataDirectory.appendingPathComponent("metrics.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return .empty(for: range, generatedAt: clock.now)
        }
        let store = try SQLiteMetricsStore(databaseURL: dbURL)
        defer { store.close() }
        return try store.overviewMetrics(range: range, now: clock.now, calendar: calendar)
    }

    public func queryRequestHistory(filter: RequestLogFilter) throws -> RequestHistoryQueryResult {
        if observabilityHub.hasAttachedStore {
            return try observabilityHub.queryRequestHistory(filter: filter)
        }
        let dbURL = configBox.current.dataDirectory.appendingPathComponent("metrics.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return .empty
        }
        let store = try SQLiteMetricsStore(databaseURL: dbURL)
        defer { store.close() }
        return try store.queryHistory(filter: filter, now: clock.now, calendar: calendar)
    }

    public func clearHistory() throws {
        try observabilityHub.clearHistory()
    }

    public func accountHealthSnapshots() -> [AccountHealthSnapshot] {
        healthRegistry.snapshots(for: configBox.current)
    }

    public func chatGPTQuotaSnapshots() -> [ChatGPTAccountQuotaSnapshot] {
        quotaRegistry.snapshotState(
            for: configBox.current,
            primaryAccountID: healthRegistry.primaryAccountID(for: .chatGPT)
        ).quotas
    }

    public func selectActiveChatGPTAccount(_ accountID: String?) {
        quotaRegistry.selectAccount(accountID)
    }

    public func refreshChatGPTQuotas(accountID: String? = nil) async {
        await quotaPoller.refresh(accountID: accountID)
    }

    public func handleSystemWillSleep() async {
        await quotaPoller.handleSystemWillSleep()
    }

    public func handleSystemDidWake() async {
        await quotaPoller.handleSystemDidWake()
    }

    public func setPrimaryAccount(_ accountID: String?, for upstreamType: UpstreamType) {
        configBox.update { config in
            if let accountID, !accountID.isEmpty {
                config.primaryAccountIDs[upstreamType] = accountID
            } else {
                config.primaryAccountIDs.removeValue(forKey: upstreamType)
            }
        }
        healthRegistry.setPrimaryAccountID(accountID, for: upstreamType)
    }

    public func clearCooldown(for upstreamType: UpstreamType, accountID: String) {
        healthRegistry.clearCooldown(upstreamType: upstreamType, accountID: accountID)
    }

    @discardableResult
    public func importCodexAuth(
        from fileURL: URL = CodexAuthImporter.defaultAuthFileURL,
        baseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        usageURL: URL? = nil
    ) throws -> ChatGPTAuthenticatedAccount {
        let imported = try CodexAuthImporter.importAccount(
            from: fileURL,
            baseURL: baseURL,
            usageURL: usageURL
        )
        try registerAuthenticatedChatGPTAccount(imported)
        return imported
    }

    public func beginChatGPTOAuthLogin(
        configuration: ChatGPTOAuthConfiguration? = nil,
        accountBaseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        accountUsageURL: URL? = nil,
        proxyOverride: UpstreamProxyMode? = nil
    ) async throws -> ChatGPTOAuthSession {
        let current = configBox.current
        let effectiveOAuth = configuration ?? current.chatGPTOAuth
        let proxyMode = proxyOverride
            ?? current.upstreamProxyOverrides[.chatGPT]
            ?? current.defaultProxyMode
        let baseSessionConfig = urlSessionConfiguration ?? URLSessionConfiguration.default
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfig,
            proxyMode: proxyMode
        )

        return try await ChatGPTOAuthClient.beginLogin(
            configuration: effectiveOAuth,
            accountBaseURL: accountBaseURL,
            accountUsageURL: accountUsageURL,
            sessionConfiguration: sessionConfig,
            clock: clock,
            onAuthenticated: { [self] authenticated in
                try await self.registerAuthenticatedChatGPTAccount(authenticated)
            }
        )
    }

    private func registerAuthenticatedChatGPTAccount(_ authenticated: ChatGPTAuthenticatedAccount) throws {
        let (persisted, credentials, becamePrimary) = configBox.update { config -> (RelayPersistedConfig, RelayCredentials, Bool) in
            if let index = config.chatGPTAccounts.firstIndex(where: { $0.id == authenticated.account.id }) {
                var existing = config.chatGPTAccounts[index]
                existing.displayName = authenticated.account.displayName
                existing.email = authenticated.account.email ?? existing.email
                existing.planType = authenticated.account.planType ?? existing.planType
                existing.isEnabled = true
                config.chatGPTAccounts[index] = existing
            } else {
                config.chatGPTAccounts.append(authenticated.account)
            }
            config.credentials.chatGPTTokens[authenticated.account.id] = authenticated.credential

            var becamePrimary = false
            if config.primaryAccountIDs[.chatGPT] == nil {
                config.primaryAccountIDs[.chatGPT] = authenticated.account.id
                becamePrimary = true
            }
            return (config.persistedConfig, config.credentials, becamePrimary)
        }

        try configStore.save(config: persisted, credentials: credentials)
        if becamePrimary {
            healthRegistry.setPrimaryAccountID(authenticated.account.id, for: .chatGPT)
        } else {
            observabilityHub.notifyStateChanged()
        }
    }

    public func start() async throws -> BoundAddress {
        guard serverChannel == nil else {
            throw RelayGatewayError.alreadyRunning
        }

        let currentConfig = configBox.current
        let dbURL = currentConfig.dataDirectory.appendingPathComponent("metrics.sqlite")
        let metricsStore = try SQLiteMetricsStore(databaseURL: dbURL)
        observabilityHub.attachStore(metricsStore)

        // Default configuration automatically inherits macOS system proxy settings.
        let sessionConfig = urlSessionConfiguration ?? URLSessionConfiguration.default
        let clientPool = UpstreamHTTPClientPool(baseConfiguration: sessionConfig)
        let webSocketPool = UpstreamWebSocketClientPool(baseConfiguration: sessionConfig)
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 2)

        let configBox = self.configBox
        let healthRegistry = self.healthRegistry
        let quotaRegistry = self.quotaRegistry
        let tokenManager = self.tokenManager
        let clock = self.clock
        let observabilityHub = self.observabilityHub
        let wsCoordinator = WebSocketUpgradeCoordinator(
            configBox: configBox,
            healthRegistry: healthRegistry,
            quotaRegistry: quotaRegistry,
            tokenManager: tokenManager,
            clock: clock,
            upstreamWebSocketPool: webSocketPool,
            observabilityHub: observabilityHub
        )

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 256)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                let upgradeBox = WebSocketChannelUpgradeBox()
                let httpHandler = GatewayHTTPHandler(
                    configBox: configBox,
                    healthRegistry: healthRegistry,
                    quotaRegistry: quotaRegistry,
                    tokenManager: tokenManager,
                    clock: clock,
                    upstreamClientPool: clientPool,
                    observabilityHub: observabilityHub,
                    webSocketUpgradeBox: upgradeBox
                )

                let upgrader = NIOWebSocketServerUpgrader(
                    maxFrameSize: WebSocketUpgradeCoordinator.maxFrameSize,
                    automaticErrorHandling: true,
                    shouldUpgrade: { channel, head in
                        let promise = channel.eventLoop.makePromise(of: HTTPHeaders?.self)
                        promise.completeWithTask {
                            guard let evaluation = await wsCoordinator.evaluateUpgrade(head: head) else {
                                return nil
                            }
                            switch evaluation {
                            case .success(let (accepted, responseHeaders)):
                                upgradeBox.setAccepted(accepted)
                                return responseHeaders
                            case .failure(let rejection):
                                upgradeBox.setRejection(rejection)
                                return nil
                            }
                        }
                        return promise.futureResult
                    },
                    upgradePipelineHandler: { channel, _ in
                        guard let accepted = upgradeBox.takeAccepted() else {
                            return channel.close()
                        }
                        let wsHandler = GatewayWebSocketHandler(
                            accepted: accepted,
                            coordinator: wsCoordinator
                        )
                        return channel.pipeline.addHandler(wsHandler)
                    }
                )

                let upgradeConfig: NIOHTTPServerUpgradeSendableConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { context in
                        context.pipeline.removeHandler(httpHandler, promise: nil)
                    }
                )

                return channel.pipeline.configureHTTPServerPipeline(
                    withPipeliningAssistance: true,
                    withServerUpgrade: upgradeConfig,
                    withErrorHandling: true
                ).flatMap {
                    channel.pipeline.addHandler(httpHandler)
                }
            }
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)

        do {
            let channel = try await bootstrap.bind(host: currentConfig.host, port: currentConfig.port).get()
            guard let port = channel.localAddress?.port else {
                try await channel.close().get()
                throw RelayGatewayError.failedToBindPort
            }

            self.upstreamClientPool = clientPool
            self.upstreamWebSocketPool = webSocketPool
            self.eventLoopGroup = group
            self.serverChannel = channel
            let address = BoundAddress(host: currentConfig.host, port: port)
            self.currentBoundAddress = address
            self.observabilityHub.setRunning(true, boundAddress: address)
            await self.quotaPoller.start()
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
            webSocketPool.invalidateAndCancel()
            try? await group.shutdownGracefully()
            throw error
        }
    }

    public func stop() async throws {
        await quotaPoller.stop()
        dailyPruneTask?.cancel()
        dailyPruneTask = nil

        let clientPool = upstreamClientPool
        let webSocketPool = upstreamWebSocketPool
        let channel = serverChannel
        let group = eventLoopGroup

        upstreamClientPool = nil
        upstreamWebSocketPool = nil
        serverChannel = nil
        eventLoopGroup = nil
        currentBoundAddress = nil
        observabilityHub.setRunning(false, boundAddress: nil)

        clientPool?.invalidateAndCancel()
        webSocketPool?.invalidateAndCancel()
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
