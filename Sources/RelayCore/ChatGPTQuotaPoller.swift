import Foundation

actor ChatGPTQuotaPoller {
    private let configBox: LiveGatewayConfigBox
    private let quotaRegistry: ChatGPTQuotaRegistry
    private let tokenManager: ChatGPTTokenManager
    private let clock: any RelayClock
    private let baseSessionConfiguration: URLSessionConfiguration
    private let powerEventSource: any SystemPowerEventSource

    private var isRunning = false
    private var isSleeping = false
    private var pollLoopTask: Task<Void, Never>?
    private var powerListenerTask: Task<Void, Never>?

    init(
        configBox: LiveGatewayConfigBox,
        quotaRegistry: ChatGPTQuotaRegistry,
        tokenManager: ChatGPTTokenManager,
        clock: any RelayClock,
        baseSessionConfiguration: URLSessionConfiguration,
        powerEventSource: any SystemPowerEventSource
    ) {
        self.configBox = configBox
        self.quotaRegistry = quotaRegistry
        self.tokenManager = tokenManager
        self.clock = clock
        self.baseSessionConfiguration = (baseSessionConfiguration.copy() as? URLSessionConfiguration) ?? .default
        self.powerEventSource = powerEventSource
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        isSleeping = false

        let powerStream = powerEventSource.events()
        powerListenerTask = Task { [weak self] in
            for await event in powerStream {
                guard let self, !Task.isCancelled else { break }
                switch event {
                case .willSleep:
                    await self.handleSystemWillSleep()
                case .didWake:
                    await self.handleSystemDidWake()
                }
            }
        }

        startPeriodicLoop()
    }

    func stop() {
        isRunning = false
        isSleeping = false
        pollLoopTask?.cancel()
        pollLoopTask = nil
        powerListenerTask?.cancel()
        powerListenerTask = nil
    }

    func handleSystemWillSleep() {
        guard isRunning else { return }
        isSleeping = true
        pollLoopTask?.cancel()
        pollLoopTask = nil
    }

    func handleSystemDidWake() {
        guard isRunning else { return }
        isSleeping = false
        pollLoopTask?.cancel()
        pollLoopTask = nil

        pollLoopTask = Task { [weak self] in
            guard let self else { return }
            await self.refresh(accountID: nil)
            await self.runPeriodicLoopBody()
        }
    }

    func refresh(accountID: String? = nil) async {
        let config = configBox.current
        let accounts = config.chatGPTAccounts.filter { account in
            guard account.isEnabled else { return false }
            if let accountID, account.id != accountID {
                return false
            }
            guard let cred = config.credentials.chatGPTTokens[account.id],
                  !cred.accessToken.isEmpty
            else {
                return false
            }
            return true
        }

        guard !accounts.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for account in accounts {
                group.addTask { [self] in
                    await self.refreshSingleAccount(account: account, config: config)
                }
            }
        }
    }

    private func startPeriodicLoop() {
        pollLoopTask?.cancel()
        pollLoopTask = Task { [weak self] in
            await self?.runPeriodicLoopBody()
        }
    }

    private func runPeriodicLoopBody() async {
        while isRunning && !isSleeping && !Task.isCancelled {
            let interval = max(0.01, configBox.current.chatGPTQuotaPollInterval)
            do {
                try await Task.sleep(for: .seconds(interval))
            } catch {
                break
            }
            guard isRunning && !isSleeping && !Task.isCancelled else { break }
            await refresh(accountID: nil)
        }
    }

    private func refreshSingleAccount(
        account: ChatGPTAccountConfig,
        config: RelayGatewayConfig
    ) async {
        guard let usageURL = ChatGPTCodexAdapter.resolveUsageURL(for: account) else {
            quotaRegistry.recordRefreshError(accountID: account.id, error: "Invalid ChatGPT usage URL")
            return
        }

        let proxyMode = account.proxyOverride
            ?? config.upstreamProxyOverrides[.chatGPT]
            ?? config.defaultProxyMode
        let sessionConfig = UpstreamHTTPClientPool.makeSessionConfiguration(
            base: baseSessionConfiguration,
            proxyMode: proxyMode
        )

        do {
            var credential = try await tokenManager.validCredential(
                for: account.id,
                sessionConfiguration: sessionConfig
            )

            var (data, httpResponse) = try await fetchUsage(
                url: usageURL,
                credential: credential,
                sessionConfiguration: sessionConfig
            )

            if httpResponse.statusCode == 401 {
                credential = try await tokenManager.refreshAfterUnauthorized(
                    for: account.id,
                    failedAccessToken: credential.accessToken,
                    sessionConfiguration: sessionConfig
                )
                (data, httpResponse) = try await fetchUsage(
                    url: usageURL,
                    credential: credential,
                    sessionConfiguration: sessionConfig
                )
            }

            let now = clock.now
            let rawHeaders = httpResponse.allHeaderFields.map {
                (String(describing: $0.key), String(describing: $0.value))
            }
            let headerUpdate = ChatGPTQuotaParser.parseResponseHeaders(rawHeaders, now: now)

            guard (200..<300).contains(httpResponse.statusCode) else {
                if headerUpdate.hasAnyWindowData {
                    quotaRegistry.applyUpdate(
                        accountID: account.id,
                        update: headerUpdate,
                        source: .responseHeaders,
                        refreshedAt: now
                    )
                }
                let secrets = configBox.current.credentials.allSecrets
                let summary = ErrorSummarySanitizer.buildSummary(
                    statusCode: httpResponse.statusCode,
                    errorBody: data,
                    transportError: nil,
                    knownSecrets: secrets
                ) ?? "HTTP \(httpResponse.statusCode)"
                quotaRegistry.recordRefreshError(accountID: account.id, error: summary)
                return
            }

            let bodyUpdate = ChatGPTQuotaParser.parseUsageJSON(data, now: now)
            let merged = ChatGPTQuotaUpdate(
                primaryWindow: bodyUpdate?.primaryWindow ?? headerUpdate.primaryWindow,
                secondaryWindow: bodyUpdate?.secondaryWindow ?? headerUpdate.secondaryWindow,
                planType: bodyUpdate?.planType ?? headerUpdate.planType,
                email: bodyUpdate?.email ?? headerUpdate.email
            )

            if merged.hasAnyWindowData || merged.planType != nil || merged.email != nil {
                quotaRegistry.applyUpdate(
                    accountID: account.id,
                    update: merged,
                    source: .usageAPI,
                    refreshedAt: now
                )
            } else {
                quotaRegistry.recordRefreshError(accountID: account.id, error: "Unrecognized quota payload")
            }
        } catch {
            let secrets = configBox.current.credentials.allSecrets
            let sanitized = ErrorSummarySanitizer.sanitize(error.localizedDescription, knownSecrets: secrets)
            quotaRegistry.recordRefreshError(accountID: account.id, error: sanitized)
        }
    }

    private func fetchUsage(
        url: URL,
        credential: ChatGPTOAuthCredential,
        sessionConfiguration: URLSessionConfiguration
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        ChatGPTCodexAdapter.applyCodexHeaders(
            to: &request,
            accessToken: credential.accessToken,
            accountID: credential.accountID
        )

        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}
