import AppKit
import Foundation
import Observation
import RelayCore
import UniformTypeIdentifiers

enum MainWindowTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case requests
    case upstreams
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:
            return "Overview"
        case .requests:
            return "Requests"
        case .upstreams:
            return "Upstreams"
        case .settings:
            return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            return "gauge.with.dots.needle.33percent"
        case .requests:
            return "list.bullet.rectangle"
        case .upstreams:
            return "arrow.triangle.branch"
        case .settings:
            return "slider.horizontal.3"
        }
    }
}

struct InlineBannerMessage: Equatable, Sendable {
    let text: String
    let isError: Bool
}

enum ConfigTransferSheetRequest: Identifiable {
    case export
    case importPreview(sourceURL: URL, preview: RelayConfigImportPreview)

    var id: String {
        switch self {
        case .export:
            return "config-export"
        case .importPreview(let url, _):
            return "config-import-\(url.path)"
        }
    }
}

enum ConfigImportApplyOutcome: Equatable, Sendable {
    case applied(warnings: [RelayConfigImportWarning])
    case portConflict(attemptedPort: Int)
    case failed(String)
}

@MainActor
@Observable
final class AppViewModel {
    private let gateway: RelayGateway
    #if DEBUG
    private let isDemoMode: Bool
    private let demoState: DemoGatewayState
    private let demoQuotaOverride: Double?
    #endif

    private var streamTask: Task<Void, Never>?
    private var panelTickerTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?
    private var snippetCopyResetTask: Task<Void, Never>?
    private var tokenCopyResetTask: Task<Void, Never>?
    private var bannerResetTask: Task<Void, Never>?
    private var settingsBannerResetTask: Task<Void, Never>?
    private var overviewQueryTask: Task<Void, Never>?
    private var logsQueryTask: Task<Void, Never>?
    private var oauthTask: Task<Void, Never>?
    private var activeOAuthSession: ChatGPTOAuthSession?
    private var isMainWindowVisible: Bool = false

    var snapshot: RelayStatusSnapshot
    var persistedConfig: RelayPersistedConfig
    var credentials: RelayCredentials
    let dataDirectoryPath: String

    var selectedTab: MainWindowTab = .overview
    var selectedOverviewRange: MetricsTimeRange = .today
    var selectedPanelStatsUpstream: UpstreamType? = .chatGPT
    var overviewSummary: OverviewMetricsSummary = .empty(for: .today)
    var logFilter: RequestLogFilter = RequestLogFilter(timeRange: .all, limit: 200)
    var logQueryResult: RequestHistoryQueryResult = .empty
    var selectedLogRecordID: String?
    var scrollToLogRecordID: String?
    var scrollToLogRequestToken: Int = 0

    var selectedProviderTab: UpstreamType = .chatGPT
    var selectedSnippetKind: ClientSnippetKind = .codexCLI
    var testingAccountKeys: Set<String> = []
    var connectivityResults: [String: UpstreamConnectivityResult] = [:]
    var isOAuthLoginInProgress: Bool = false
    var providersBanner: InlineBannerMessage?
    var settingsBanner: InlineBannerMessage?

    var launchAtLoginEnabled: Bool
    var isLaunchAtLoginSupported: Bool
    var launchAtLoginNote: String?

    var isTogglingGateway: Bool = false
    var isRefreshingQuota: Bool = false
    var isApplyingSettings: Bool = false
    var isImportingConfiguration: Bool = false
    var activeTransferSheet: ConfigTransferSheetRequest?
    var justCopiedBaseURL: Bool = false
    var justCopiedSnippet: Bool = false
    var justCopiedToken: Bool = false
    var gatewayErrorMessage: String?
    var panelNow: Date = Date()

    @ObservationIgnored
    var onStatusChange: (() -> Void)?

    init(options: AppLaunchOptions = AppLaunchOptions.parse()) {
        #if DEBUG
        self.isDemoMode = options.useDemoData
        self.demoState = options.demoGatewayState
        self.demoQuotaOverride = options.demoFiveHourQuota
        #endif

        let dataDirURL: URL = {
            if let path = options.dataDirectoryPath, !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
            return RelayGatewayConfig.defaultDataDirectory
        }()
        self.dataDirectoryPath = dataDirURL.path

        let store = RelayConfigStore(dataDirectory: dataDirURL)
        let loadedConfig = (try? store.loadGatewayConfig()) ?? RelayGatewayConfig(dataDirectory: dataDirURL)
        self.gateway = RelayGateway(config: loadedConfig)

        let loginState = LaunchAtLoginController.currentState()
        self.launchAtLoginEnabled = loginState.isEnabled
        self.isLaunchAtLoginSupported = loginState.isSupported
        self.launchAtLoginNote = loginState.statusNote

        #if DEBUG
        if options.useDemoData {
            let now = Date()
            self.persistedConfig = DemoSnapshotFactory.makeDemoPersistedConfig()
            self.credentials = DemoSnapshotFactory.makeDemoCredentials()
            self.connectivityResults = DemoSnapshotFactory.makeDemoConnectivityResults()
            self.snapshot = DemoSnapshotFactory.makeSnapshot(
                fiveHourRemaining: options.demoFiveHourQuota,
                state: options.demoGatewayState,
                now: now
            )
            self.overviewSummary = DemoSnapshotFactory.makeDemoOverviewSummary(
                range: .today,
                now: now
            )
            let demoLogs = DemoSnapshotFactory.filterDemoHistory(
                filter: self.logFilter,
                now: now
            )
            self.logQueryResult = demoLogs
            self.selectedLogRecordID = demoLogs.records.first?.id
            return
        }
        #endif

        self.persistedConfig = loadedConfig.persistedConfig
        self.credentials = loadedConfig.credentials
        self.snapshot = RelayStatusSnapshot(
            isRunning: false,
            host: loadedConfig.host,
            port: nil,
            version: loadedConfig.version,
            generatedAt: Date(),
            inFlightRequests: [],
            recentRequests: [],
            todaySummary: .empty,
            accountHealth: [],
            activeChatGPTAccountID: loadedConfig.selectedChatGPTAccountID,
            chatGPTQuotas: []
        )
    }

    // MARK: - Derived Read-Only State

    var isRunning: Bool {
        snapshot.isRunning
    }

    var effectiveHost: String {
        if !snapshot.host.isEmpty {
            return snapshot.host
        }
        return persistedConfig.host.isEmpty ? "127.0.0.1" : persistedConfig.host
    }

    var effectivePort: Int {
        snapshot.port ?? persistedConfig.port
    }

    var baseURLString: String {
        "http://\(effectiveHost):\(effectivePort)"
    }

    var endpointDisplayString: String {
        "\(effectiveHost):\(effectivePort)"
    }

    var statusIconState: StatusBarIconState {
        guard snapshot.isRunning else {
            return .offline
        }
        return snapshot.inFlightRequests.isEmpty ? .ready : .active
    }

    var chatGPTQuotas: [ChatGPTAccountQuotaSnapshot] {
        snapshot.chatGPTQuotas
    }

    var activeChatGPTQuota: ChatGPTAccountQuotaSnapshot? {
        if let activeID = snapshot.activeChatGPTAccountID,
           let matched = snapshot.chatGPTQuotas.first(where: { $0.accountID == activeID })
        {
            return matched
        }
        return snapshot.chatGPTQuotas.first
    }

    var headlineQuotaWindow: ChatGPTQuotaWindowEntry? {
        activeChatGPTQuota?.headlineWindow
    }

    var headlineQuotaRemainingPercent: Double? {
        headlineQuotaWindow?.window.remainingPercent
    }

    var isHeadlineQuotaLimitReached: Bool {
        headlineQuotaWindow?.window.limitReached == true
    }

    var fiveHourRemainingPercent: Double? {
        activeChatGPTQuota?.fiveHourRemainingPercent
    }

    var isFiveHourLimitReached: Bool {
        activeChatGPTQuota?.fiveHourWindow?.limitReached == true
    }

    var inFlightRequests: [InFlightRequestSnapshot] {
        snapshot.inFlightRequests
    }

    var panelTodaySummary: TodayMetricsSummary {
        snapshot.todaySummary(for: selectedPanelStatsUpstream)
    }

    var recentRequestsForPanel: [RequestMetricRecord] {
        let records: [RequestMetricRecord]
        if let upstream = selectedPanelStatsUpstream {
            records = snapshot.recentRequests.filter { $0.upstreamType == upstream }
        } else {
            records = snapshot.recentRequests
        }
        return Array(records.prefix(3))
    }

    var selectedLogRecord: RequestMetricRecord? {
        if let selectedLogRecordID,
           let matched = logQueryResult.records.first(where: { $0.id == selectedLogRecordID })
        {
            return matched
        }
        return logQueryResult.records.first
    }

    var hasActiveLogFilters: Bool {
        logFilter.upstreamType != nil
            || logFilter.status != .all
            || logFilter.timeRange != .all
            || !(logFilter.modelQuery?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    var currentClientSnippet: ClientConfigSnippet {
        ClientConfigSnippetBuilder.buildSnippet(
            kind: selectedSnippetKind,
            host: effectiveHost,
            port: effectivePort,
            localAuthEnabled: persistedConfig.localAuthEnabled,
            localBearerToken: credentials.localBearerToken
        )
    }

    func accountKey(upstreamType: UpstreamType, accountID: String) -> String {
        "\(upstreamType.rawValue):\(accountID)"
    }

    func accountHealth(upstreamType: UpstreamType, accountID: String) -> AccountHealthSnapshot? {
        snapshot.accountHealth.first {
            $0.upstreamType == upstreamType && $0.accountID == accountID
        }
    }

    func isPrimaryAccount(upstreamType: UpstreamType, accountID: String) -> Bool {
        persistedConfig.primaryAccountIDs[upstreamType] == accountID
    }

    func accountCount(for upstreamType: UpstreamType) -> Int {
        switch upstreamType {
        case .chatGPT: return persistedConfig.chatGPTAccounts.count
        case .openAI: return persistedConfig.openAIAccounts.count
        case .bailian: return persistedConfig.bailianAccounts.count
        }
    }

    func accountIDs(for upstreamType: UpstreamType) -> [(id: String, name: String)] {
        switch upstreamType {
        case .chatGPT:
            return persistedConfig.chatGPTAccounts.map { ($0.id, $0.displayName) }
        case .openAI:
            return persistedConfig.openAIAccounts.map { ($0.id, $0.displayName) }
        case .bailian:
            return persistedConfig.bailianAccounts.map { ($0.id, $0.displayName) }
        }
    }

    // MARK: - Lifecycle

    func boot() {
        #if DEBUG
        guard !isDemoMode else {
            onStatusChange?()
            return
        }
        #endif

        startSubscribingToGateway()
        Task { [weak self] in
            guard let self else { return }
            await self.startGateway()
            if self.isRunning, self.persistedConfig.chatGPTAccounts.contains(where: \.isEnabled) {
                let gateway = self.gateway
                Task {
                    await gateway.refreshChatGPTQuotas()
                }
            }
        }
    }

    func setPanelVisible(_ visible: Bool) {
        panelTickerTask?.cancel()
        panelTickerTask = nil
        guard visible else { return }

        panelNow = Date()
        panelTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let interval: Duration = self.inFlightRequests.isEmpty ? .seconds(30) : .seconds(1)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { break }
                self.panelNow = Date()
            }
        }
    }

    func setMainWindowVisible(_ visible: Bool) {
        isMainWindowVisible = visible
        if visible {
            panelNow = Date()
            refreshOverviewMetrics()
            refreshRequestLogs()
            refreshLaunchAtLoginState()
            syncConfigFromGateway()
        }
    }

    func selectMainWindowTab(_ tab: MainWindowTab) {
        selectedTab = tab
        switch tab {
        case .overview:
            refreshOverviewMetrics()
        case .requests:
            refreshRequestLogs()
        case .upstreams:
            syncConfigFromGateway()
        case .settings:
            refreshLaunchAtLoginState()
            syncConfigFromGateway()
        }
    }

    func setOverviewRange(_ range: MetricsTimeRange) {
        guard selectedOverviewRange != range else { return }
        selectedOverviewRange = range
        refreshOverviewMetrics()
    }

    func refreshOverviewMetrics() {
        let range = selectedOverviewRange
        #if DEBUG
        if isDemoMode {
            overviewSummary = DemoSnapshotFactory.makeDemoOverviewSummary(range: range, now: panelNow)
            return
        }
        #endif

        overviewQueryTask?.cancel()
        let gateway = self.gateway
        overviewQueryTask = Task { [weak self] in
            guard let summary = try? await gateway.overviewMetrics(range: range) else { return }
            guard !Task.isCancelled else { return }
            self?.overviewSummary = summary
        }
    }

    func refreshRequestLogs() {
        let filter = logFilter
        #if DEBUG
        if isDemoMode {
            let result = DemoSnapshotFactory.filterDemoHistory(filter: filter, now: panelNow)
            applyLogQueryResult(result)
            return
        }
        #endif

        logsQueryTask?.cancel()
        let gateway = self.gateway
        logsQueryTask = Task { [weak self] in
            guard let result = try? await gateway.queryRequestHistory(filter: filter) else { return }
            guard !Task.isCancelled else { return }
            self?.applyLogQueryResult(result)
        }
    }

    func updateLogFilter(_ mutate: (inout RequestLogFilter) -> Void) {
        var next = logFilter
        mutate(&next)
        next.offset = 0
        guard next != logFilter else { return }
        logFilter = next
        refreshRequestLogs()
    }

    func resetLogFilters() {
        logFilter = RequestLogFilter(timeRange: .all, limit: 200)
        refreshRequestLogs()
    }

    func openRequestLogs(upstream: UpstreamType? = nil, model: String? = nil) {
        logFilter = RequestLogFilter(
            upstreamType: upstream,
            modelQuery: model,
            status: .all,
            timeRange: logTimeRangeMatchingOverview(),
            limit: 200
        )
        selectedTab = .requests
        refreshRequestLogs()
    }

    func openRequestDetail(recordID: String) {
        logFilter = RequestLogFilter(timeRange: .all, limit: 200)
        selectedLogRecordID = recordID
        scrollToLogRecordID = recordID
        scrollToLogRequestToken += 1
        selectedTab = .requests
        refreshRequestLogs()
    }

    private func logTimeRangeMatchingOverview() -> RequestLogTimeRange {
        switch selectedOverviewRange {
        case .today: return .today
        case .last7Days: return .last7Days
        case .last30Days: return .last30Days
        }
    }

    private func applyLogQueryResult(_ result: RequestHistoryQueryResult) {
        logQueryResult = result
        if let currentID = selectedLogRecordID,
           result.records.contains(where: { $0.id == currentID })
        {
            return
        }
        selectedLogRecordID = result.records.first?.id
    }

    func shutdownSynchronously() {
        streamTask?.cancel()
        streamTask = nil
        panelTickerTask?.cancel()
        panelTickerTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil
        snippetCopyResetTask?.cancel()
        snippetCopyResetTask = nil
        tokenCopyResetTask?.cancel()
        tokenCopyResetTask = nil
        bannerResetTask?.cancel()
        bannerResetTask = nil
        settingsBannerResetTask?.cancel()
        settingsBannerResetTask = nil
        overviewQueryTask?.cancel()
        overviewQueryTask = nil
        logsQueryTask?.cancel()
        logsQueryTask = nil
        oauthTask?.cancel()
        oauthTask = nil

        #if DEBUG
        guard !isDemoMode else { return }
        #endif
        let gateway = self.gateway
        let oauthSession = self.activeOAuthSession
        self.activeOAuthSession = nil
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            await oauthSession?.cancel()
            try? await gateway.stop()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2)
    }

    private func startSubscribingToGateway() {
        streamTask?.cancel()
        let gateway = self.gateway
        streamTask = Task { [weak self] in
            let stream = await gateway.statusStream(recentLimit: 20)
            for await nextSnapshot in stream {
                guard !Task.isCancelled else { break }
                self?.applySnapshot(nextSnapshot)
            }
        }
    }

    private func syncConfigFromGateway() {
        #if DEBUG
        guard !isDemoMode else { return }
        #endif
        let gateway = self.gateway
        Task { [weak self] in
            let current = await gateway.currentConfig()
            self?.persistedConfig = current.persistedConfig
            self?.credentials = current.credentials
        }
    }

    private func applySnapshot(_ next: RelayStatusSnapshot) {
        self.snapshot = next
        self.onStatusChange?()
        if isMainWindowVisible {
            if selectedTab == .overview {
                refreshOverviewMetrics()
            } else if selectedTab == .requests {
                refreshRequestLogs()
            }
        }
    }

    // MARK: - Gateway Commands

    func startGateway() async {
        guard !isTogglingGateway else { return }
        #if DEBUG
        if isDemoMode {
            snapshot = DemoSnapshotFactory.makeSnapshot(
                fiveHourRemaining: demoQuotaOverride,
                state: demoState == .stopped ? .running : demoState,
                now: Date()
            )
            gatewayErrorMessage = nil
            onStatusChange?()
            return
        }
        #endif

        isTogglingGateway = true
        gatewayErrorMessage = nil
        defer { isTogglingGateway = false }

        do {
            _ = try await gateway.start()
            let updated = await gateway.statusSnapshot(recentLimit: 20)
            applySnapshot(updated)
        } catch {
            gatewayErrorMessage = error.localizedDescription
            onStatusChange?()
        }
    }

    func stopGateway() async {
        guard !isTogglingGateway else { return }
        #if DEBUG
        if isDemoMode {
            snapshot = RelayStatusSnapshot(
                isRunning: false,
                host: snapshot.host,
                port: nil,
                version: snapshot.version,
                generatedAt: Date(),
                inFlightRequests: [],
                recentRequests: snapshot.recentRequests,
                todaySummary: snapshot.todaySummary,
                todaySummaryByUpstream: snapshot.todaySummaryByUpstream,
                accountHealth: snapshot.accountHealth,
                activeChatGPTAccountID: snapshot.activeChatGPTAccountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            gatewayErrorMessage = nil
            onStatusChange?()
            return
        }
        #endif

        isTogglingGateway = true
        gatewayErrorMessage = nil
        defer { isTogglingGateway = false }

        do {
            try await gateway.stop()
            let updated = await gateway.statusSnapshot(recentLimit: 20)
            applySnapshot(updated)
        } catch {
            gatewayErrorMessage = error.localizedDescription
            onStatusChange?()
        }
    }

    func toggleGateway() {
        Task { [weak self] in
            guard let self else { return }
            if self.isRunning {
                await self.stopGateway()
            } else {
                await self.startGateway()
            }
        }
    }

    func selectChatGPTAccount(_ accountID: String) {
        persistedConfig.selectedChatGPTAccountID = accountID
        #if DEBUG
        if isDemoMode {
            snapshot = RelayStatusSnapshot(
                isRunning: snapshot.isRunning,
                host: snapshot.host,
                port: snapshot.port,
                version: snapshot.version,
                generatedAt: Date(),
                inFlightRequests: snapshot.inFlightRequests,
                recentRequests: snapshot.recentRequests,
                todaySummary: snapshot.todaySummary,
                todaySummaryByUpstream: snapshot.todaySummaryByUpstream,
                accountHealth: snapshot.accountHealth,
                activeChatGPTAccountID: accountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            onStatusChange?()
            return
        }
        #endif

        Task { [weak self] in
            guard let self else { return }
            await self.gateway.selectActiveChatGPTAccount(accountID)
            let updated = await self.gateway.statusSnapshot(recentLimit: 20)
            self.applySnapshot(updated)
        }
    }

    func refreshChatGPTQuota() {
        guard !isRefreshingQuota else { return }
        isRefreshingQuota = true

        #if DEBUG
        if isDemoMode {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.isRefreshingQuota = false
                self?.panelNow = Date()
            }
            return
        }
        #endif

        let targetAccountID = activeChatGPTQuota?.accountID
        Task { [weak self] in
            guard let self else { return }
            await self.gateway.refreshChatGPTQuotas(accountID: targetAccountID)
            let updated = await self.gateway.statusSnapshot(recentLimit: 20)
            self.isRefreshingQuota = false
            self.applySnapshot(updated)
        }
    }

    func copyBaseURL() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(baseURLString, forType: .string)

        justCopiedBaseURL = true
        copyResetTask?.cancel()
        copyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.justCopiedBaseURL = false
        }
    }

    func copyCurrentSnippet() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(currentClientSnippet.content, forType: .string)

        justCopiedSnippet = true
        snippetCopyResetTask?.cancel()
        snippetCopyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.justCopiedSnippet = false
        }
    }

    func copyLocalBearerToken(_ token: String) {
        guard !token.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(token, forType: .string)

        justCopiedToken = true
        tokenCopyResetTask?.cancel()
        tokenCopyResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled else { return }
            self?.justCopiedToken = false
        }
    }

    // MARK: - Providers & Routing Persistence

    private func commitConfiguration(
        persisted nextPersisted: RelayPersistedConfig,
        credentials nextCredentials: RelayCredentials,
        successMessage: String?,
        target: BannerTarget
    ) async -> Bool {
        #if DEBUG
        if isDemoMode {
            persistedConfig = nextPersisted
            credentials = nextCredentials
            if snapshot.isRunning {
                snapshot = RelayStatusSnapshot(
                    isRunning: snapshot.isRunning,
                    host: nextPersisted.host,
                    port: nextPersisted.port,
                    version: snapshot.version,
                    generatedAt: Date(),
                    inFlightRequests: snapshot.inFlightRequests,
                    recentRequests: snapshot.recentRequests,
                    todaySummary: snapshot.todaySummary,
                    todaySummaryByUpstream: snapshot.todaySummaryByUpstream,
                    accountHealth: snapshot.accountHealth,
                    activeChatGPTAccountID: snapshot.activeChatGPTAccountID,
                    chatGPTQuotas: snapshot.chatGPTQuotas
                )
            }
            if let successMessage {
                showBanner(successMessage, isError: false, target: target)
            }
            onStatusChange?()
            return true
        }
        #endif

        do {
            let bound = try await gateway.applyConfiguration(
                persisted: nextPersisted,
                credentials: nextCredentials
            )
            let latestConfig = await gateway.currentConfig()
            persistedConfig = latestConfig.persistedConfig
            credentials = latestConfig.credentials
            let updatedSnapshot = await gateway.statusSnapshot(recentLimit: 20)
            applySnapshot(updatedSnapshot)

            if let successMessage {
                let message = bound.map { "\(successMessage) · :\($0.port)" } ?? successMessage
                showBanner(message, isError: false, target: target)
            }
            return true
        } catch let error as RelayGatewayError {
            let msg: String
            switch error {
            case .failedToBindPort:
                msg = "Port \(nextPersisted.port) is unavailable — kept previous port"
            case .invalidPort(let port):
                msg = "Invalid port \(port) (use 1–65535)"
            case .alreadyRunning:
                msg = "Gateway is already running"
            }
            showBanner(msg, isError: true, target: target)
            return false
        } catch {
            showBanner(error.localizedDescription, isError: true, target: target)
            return false
        }
    }

    private enum BannerTarget {
        case providers
        case settings
    }

    private func showBanner(_ text: String, isError: Bool, target: BannerTarget) {
        let banner = InlineBannerMessage(text: text, isError: isError)
        switch target {
        case .providers:
            providersBanner = banner
            bannerResetTask?.cancel()
            bannerResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(isError ? 5 : 3))
                guard !Task.isCancelled else { return }
                self?.providersBanner = nil
            }
        case .settings:
            settingsBanner = banner
            settingsBannerResetTask?.cancel()
            settingsBannerResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(isError ? 5 : 3))
                guard !Task.isCancelled else { return }
                self?.settingsBanner = nil
            }
        }
    }

    // MARK: - Account CRUD & Health

    func saveOpenAIAccount(_ account: OpenAIAccountConfig, apiKey: String?) {
        var nextPersisted = persistedConfig
        var nextCredentials = credentials
        if let idx = nextPersisted.openAIAccounts.firstIndex(where: { $0.id == account.id }) {
            nextPersisted.openAIAccounts[idx] = account
        } else {
            nextPersisted.openAIAccounts.append(account)
            if nextPersisted.primaryAccountIDs[.openAI] == nil {
                nextPersisted.primaryAccountIDs[.openAI] = account.id
            }
        }
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                nextCredentials.openAIAPIKeys[account.id] = trimmed
            }
        }
        Task { [weak self] in
            _ = await self?.commitConfiguration(
                persisted: nextPersisted,
                credentials: nextCredentials,
                successMessage: "Saved \(account.displayName)",
                target: .providers
            )
        }
    }

    func saveBailianAccount(_ account: BailianAccountConfig, apiKey: String?) {
        var nextPersisted = persistedConfig
        var nextCredentials = credentials
        if let idx = nextPersisted.bailianAccounts.firstIndex(where: { $0.id == account.id }) {
            nextPersisted.bailianAccounts[idx] = account
        } else {
            nextPersisted.bailianAccounts.append(account)
            if nextPersisted.primaryAccountIDs[.bailian] == nil {
                nextPersisted.primaryAccountIDs[.bailian] = account.id
            }
        }
        if let apiKey {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                nextCredentials.bailianAPIKeys[account.id] = trimmed
            }
        }
        Task { [weak self] in
            _ = await self?.commitConfiguration(
                persisted: nextPersisted,
                credentials: nextCredentials,
                successMessage: "Saved \(account.displayName)",
                target: .providers
            )
        }
    }

    func saveChatGPTAccount(_ account: ChatGPTAccountConfig) {
        var nextPersisted = persistedConfig
        let nextCredentials = credentials
        if let idx = nextPersisted.chatGPTAccounts.firstIndex(where: { $0.id == account.id }) {
            nextPersisted.chatGPTAccounts[idx] = account
        }
        Task { [weak self] in
            _ = await self?.commitConfiguration(
                persisted: nextPersisted,
                credentials: nextCredentials,
                successMessage: "Updated \(account.displayName)",
                target: .providers
            )
        }
    }

    func toggleAccountEnabled(upstreamType: UpstreamType, accountID: String) {
        var nextPersisted = persistedConfig
        switch upstreamType {
        case .chatGPT:
            if let idx = nextPersisted.chatGPTAccounts.firstIndex(where: { $0.id == accountID }) {
                nextPersisted.chatGPTAccounts[idx].isEnabled.toggle()
            }
        case .openAI:
            if let idx = nextPersisted.openAIAccounts.firstIndex(where: { $0.id == accountID }) {
                nextPersisted.openAIAccounts[idx].isEnabled.toggle()
            }
        case .bailian:
            if let idx = nextPersisted.bailianAccounts.firstIndex(where: { $0.id == accountID }) {
                nextPersisted.bailianAccounts[idx].isEnabled.toggle()
            }
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    func deleteAccount(upstreamType: UpstreamType, accountID: String) {
        var nextPersisted = persistedConfig
        var nextCredentials = credentials
        switch upstreamType {
        case .chatGPT:
            nextPersisted.chatGPTAccounts.removeAll { $0.id == accountID }
            nextCredentials.chatGPTTokens.removeValue(forKey: accountID)
            if nextPersisted.primaryAccountIDs[.chatGPT] == accountID {
                nextPersisted.primaryAccountIDs[.chatGPT] = nextPersisted.chatGPTAccounts.first?.id
            }
        case .openAI:
            nextPersisted.openAIAccounts.removeAll { $0.id == accountID }
            nextCredentials.openAIAPIKeys.removeValue(forKey: accountID)
            if nextPersisted.primaryAccountIDs[.openAI] == accountID {
                nextPersisted.primaryAccountIDs[.openAI] = nextPersisted.openAIAccounts.first?.id
            }
        case .bailian:
            nextPersisted.bailianAccounts.removeAll { $0.id == accountID }
            nextCredentials.bailianAPIKeys.removeValue(forKey: accountID)
            if nextPersisted.primaryAccountIDs[.bailian] == accountID {
                nextPersisted.primaryAccountIDs[.bailian] = nextPersisted.bailianAccounts.first?.id
            }
        }
        connectivityResults.removeValue(forKey: accountKey(upstreamType: upstreamType, accountID: accountID))
        Task { [weak self] in
            _ = await self?.commitConfiguration(
                persisted: nextPersisted,
                credentials: nextCredentials,
                successMessage: "Removed account",
                target: .providers
            )
        }
    }

    func setPrimaryAccount(upstreamType: UpstreamType, accountID: String) {
        var nextPersisted = persistedConfig
        nextPersisted.primaryAccountIDs[upstreamType] = accountID
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: "Primary account updated",
                target: .providers
            )
        }
    }

    func clearCooldown(upstreamType: UpstreamType, accountID: String) {
        #if DEBUG
        if isDemoMode {
            let updatedHealth = snapshot.accountHealth.map { entry -> AccountHealthSnapshot in
                guard entry.upstreamType == upstreamType && entry.accountID == accountID else {
                    return entry
                }
                return AccountHealthSnapshot(
                    upstreamType: entry.upstreamType,
                    accountID: entry.accountID,
                    isPrimary: entry.isPrimary,
                    status: .healthy
                )
            }
            snapshot = RelayStatusSnapshot(
                isRunning: snapshot.isRunning,
                host: snapshot.host,
                port: snapshot.port,
                version: snapshot.version,
                generatedAt: Date(),
                inFlightRequests: snapshot.inFlightRequests,
                recentRequests: snapshot.recentRequests,
                todaySummary: snapshot.todaySummary,
                accountHealth: updatedHealth,
                activeChatGPTAccountID: snapshot.activeChatGPTAccountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            showBanner("Cleared cooldown", isError: false, target: .providers)
            return
        }
        #endif

        Task { [weak self] in
            guard let self else { return }
            await self.gateway.clearCooldown(for: upstreamType, accountID: accountID)
            let updated = await self.gateway.statusSnapshot(recentLimit: 20)
            self.applySnapshot(updated)
            self.showBanner("Cleared cooldown", isError: false, target: .providers)
        }
    }

    func testAccountConnectivity(upstreamType: UpstreamType, accountID: String) {
        let key = accountKey(upstreamType: upstreamType, accountID: accountID)
        guard !testingAccountKeys.contains(key) else { return }
        testingAccountKeys.insert(key)

        #if DEBUG
        if isDemoMode {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self else { return }
                self.testingAccountKeys.remove(key)
                self.connectivityResults[key] = UpstreamConnectivityResult(
                    upstreamType: upstreamType,
                    accountID: accountID,
                    isReachable: true,
                    statusCode: 200,
                    latencyMs: 92,
                    detail: "Connected (HTTP 200)"
                )
            }
            return
        }
        #endif

        let gateway = self.gateway
        Task { [weak self] in
            let result = await gateway.testAccountConnectivity(
                upstreamType: upstreamType,
                accountID: accountID
            )
            guard let self else { return }
            self.testingAccountKeys.remove(key)
            self.connectivityResults[key] = result
            if upstreamType == .chatGPT && result.isReachable {
                let updated = await gateway.statusSnapshot(recentLimit: 20)
                self.applySnapshot(updated)
            }
        }
    }

    func testDraftConnectivity(_ target: ConnectivityTestTarget) async -> UpstreamConnectivityResult {
        #if DEBUG
        if isDemoMode {
            try? await Task.sleep(for: .milliseconds(250))
            let demoModels: [String]
            switch target.upstreamType {
            case .openAI:
                demoModels = ["gpt-4.1", "gpt-4.1-mini", "gpt-5", "o4-mini"]
            case .bailian:
                demoModels = ["glm-4.7", "qwen3-coder-plus", "qwen3-max"]
            case .chatGPT:
                demoModels = []
            }
            return UpstreamConnectivityResult(
                upstreamType: target.upstreamType,
                accountID: target.accountID,
                isReachable: true,
                statusCode: 200,
                latencyMs: 88,
                detail: demoModels.isEmpty ? "Connected (HTTP 200)" : "Connected (HTTP 200 · \(demoModels.count) models)",
                discoveredModels: demoModels
            )
        }
        #endif
        return await gateway.testAccountConnectivity(target)
    }

    func fetchDraftModels(_ target: ConnectivityTestTarget) async -> UpstreamModelsFetchResult {
        #if DEBUG
        if isDemoMode {
            try? await Task.sleep(for: .milliseconds(220))
            switch target.upstreamType {
            case .openAI:
                let models = ["gpt-4.1", "gpt-4.1-mini", "gpt-5", "o4-mini"]
                return UpstreamModelsFetchResult(
                    upstreamType: .openAI,
                    accountID: target.accountID,
                    isSuccess: true,
                    statusCode: 200,
                    latencyMs: 76,
                    models: models,
                    detail: "Fetched \(models.count) models (HTTP 200)"
                )
            case .bailian:
                let models = ["glm-4.7", "qwen3-coder-plus", "qwen3-max"]
                return UpstreamModelsFetchResult(
                    upstreamType: .bailian,
                    accountID: target.accountID,
                    isSuccess: true,
                    statusCode: 200,
                    latencyMs: 84,
                    models: models,
                    detail: "Fetched \(models.count) models (HTTP 200)"
                )
            case .chatGPT:
                let models = ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-5.3-codex"]
                return UpstreamModelsFetchResult(
                    upstreamType: .chatGPT,
                    accountID: target.accountID,
                    isSuccess: true,
                    statusCode: 200,
                    latencyMs: 92,
                    models: models,
                    detail: "Fetched \(models.count) models (HTTP 200)"
                )
            }
        }
        #endif
        return await gateway.fetchUpstreamModels(target)
    }

    // MARK: - ChatGPT OAuth & Codex Import

    func startChatGPTOAuthLogin() {
        guard !isOAuthLoginInProgress else { return }
        #if DEBUG
        if isDemoMode {
            showBanner("OAuth browser login is ready in live mode", isError: false, target: .providers)
            return
        }
        #endif

        isOAuthLoginInProgress = true
        showBanner("Complete Codex sign-in in your browser…", isError: false, target: .providers)

        let gateway = self.gateway
        oauthTask?.cancel()
        oauthTask = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await gateway.beginChatGPTOAuthLogin()
                self.activeOAuthSession = session
                NSWorkspace.shared.open(session.authorizationURL)
                let authenticated = try await session.waitForCompletion()
                self.activeOAuthSession = nil
                self.isOAuthLoginInProgress = false

                let latestConfig = await gateway.currentConfig()
                self.persistedConfig = latestConfig.persistedConfig
                self.credentials = latestConfig.credentials
                await gateway.refreshChatGPTQuotas(accountID: authenticated.account.id)
                let updated = await gateway.statusSnapshot(recentLimit: 20)
                self.applySnapshot(updated)
                self.showBanner("Signed in as \(authenticated.account.displayName)", isError: false, target: .providers)
            } catch ChatGPTOAuthError.cancelled {
                self.activeOAuthSession = nil
                self.isOAuthLoginInProgress = false
                self.showBanner("OAuth sign-in cancelled", isError: false, target: .providers)
            } catch {
                self.activeOAuthSession = nil
                self.isOAuthLoginInProgress = false
                self.showBanner("OAuth failed: \(error.localizedDescription)", isError: true, target: .providers)
            }
        }
    }

    func cancelChatGPTOAuthLogin() {
        let session = activeOAuthSession
        activeOAuthSession = nil
        oauthTask?.cancel()
        oauthTask = nil
        isOAuthLoginInProgress = false
        Task {
            await session?.cancel()
        }
    }

    func importCodexAccount() {
        #if DEBUG
        if isDemoMode {
            showBanner("Imported Codex account from ~/.codex/auth.json", isError: false, target: .providers)
            return
        }
        #endif

        let gateway = self.gateway
        Task { [weak self] in
            guard let self else { return }
            do {
                let imported = try await gateway.importCodexAuth()
                let latestConfig = await gateway.currentConfig()
                self.persistedConfig = latestConfig.persistedConfig
                self.credentials = latestConfig.credentials
                await gateway.refreshChatGPTQuotas(accountID: imported.account.id)
                let updated = await gateway.statusSnapshot(recentLimit: 20)
                self.applySnapshot(updated)
                self.showBanner("Imported \(imported.account.displayName)", isError: false, target: .providers)
            } catch CodexAuthImporterError.fileNotFound {
                self.showBanner("No ~/.codex/auth.json found", isError: true, target: .providers)
            } catch {
                self.showBanner("Import failed: \(error.localizedDescription)", isError: true, target: .providers)
            }
        }
    }

    // MARK: - Routing Rules & Defaults

    func saveRoutingRule(_ rule: ModelRoutingRule) {
        var nextPersisted = persistedConfig
        if let idx = nextPersisted.routingRules.firstIndex(where: { $0.id == rule.id }) {
            nextPersisted.routingRules[idx] = rule
        } else {
            nextPersisted.routingRules.append(rule)
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: "Saved rule \(rule.pattern)",
                target: .providers
            )
        }
    }

    func toggleRoutingRule(id: String) {
        var nextPersisted = persistedConfig
        if let idx = nextPersisted.routingRules.firstIndex(where: { $0.id == id }) {
            nextPersisted.routingRules[idx].isEnabled.toggle()
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    func deleteRoutingRule(id: String) {
        var nextPersisted = persistedConfig
        nextPersisted.routingRules.removeAll { $0.id == id }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: "Removed routing rule",
                target: .providers
            )
        }
    }

    func moveRoutingRule(id: String, delta: Int) {
        var nextPersisted = persistedConfig
        guard let idx = nextPersisted.routingRules.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = idx + delta
        guard (0..<nextPersisted.routingRules.count).contains(targetIndex) else { return }
        let rule = nextPersisted.routingRules.remove(at: idx)
        nextPersisted.routingRules.insert(rule, at: targetIndex)
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    func updateDefaultUpstreams(_ defaults: ProtocolDefaultUpstreams) {
        var nextPersisted = persistedConfig
        nextPersisted.defaultUpstreams = defaults
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    // MARK: - Parameter Override Rules

    func saveParameterOverrideRule(_ rule: ParameterOverrideRule) {
        var nextPersisted = persistedConfig
        if let idx = nextPersisted.parameterOverrideRules.firstIndex(where: { $0.id == rule.id }) {
            nextPersisted.parameterOverrideRules[idx] = rule
        } else {
            nextPersisted.parameterOverrideRules.append(rule)
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: "Saved override \(rule.displayLabel)",
                target: .providers
            )
        }
    }

    func toggleParameterOverrideRule(id: String) {
        var nextPersisted = persistedConfig
        if let idx = nextPersisted.parameterOverrideRules.firstIndex(where: { $0.id == id }) {
            nextPersisted.parameterOverrideRules[idx].isEnabled.toggle()
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    func deleteParameterOverrideRule(id: String) {
        var nextPersisted = persistedConfig
        nextPersisted.parameterOverrideRules.removeAll { $0.id == id }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: "Removed parameter rule",
                target: .providers
            )
        }
    }

    func moveParameterOverrideRule(id: String, delta: Int) {
        var nextPersisted = persistedConfig
        guard let idx = nextPersisted.parameterOverrideRules.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = idx + delta
        guard (0..<nextPersisted.parameterOverrideRules.count).contains(targetIndex) else { return }
        let rule = nextPersisted.parameterOverrideRules.remove(at: idx)
        nextPersisted.parameterOverrideRules.insert(rule, at: targetIndex)
        Task { [weak self] in
            guard let self else { return }
            _ = await self.commitConfiguration(
                persisted: nextPersisted,
                credentials: self.credentials,
                successMessage: nil,
                target: .providers
            )
        }
    }

    // MARK: - General Settings & History

    func applyGeneralSettings(
        port: Int,
        localAuthEnabled: Bool,
        localBearerToken: String,
        retentionDays: Int,
        defaultProxyMode: UpstreamProxyMode,
        upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode]
    ) async -> Bool {
        guard (1...65_535).contains(port) else {
            showBanner("Port must be between 1 and 65535", isError: true, target: .settings)
            return false
        }

        let trimmedToken = localBearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if localAuthEnabled && trimmedToken.isEmpty {
            showBanner("Enter or generate a Bearer Token before enabling auth", isError: true, target: .settings)
            return false
        }

        var nextPersisted = persistedConfig
        nextPersisted.port = port
        nextPersisted.localAuthEnabled = localAuthEnabled
        nextPersisted.retentionDays = max(1, retentionDays)
        nextPersisted.defaultProxyMode = defaultProxyMode
        nextPersisted.upstreamProxyOverrides = upstreamProxyOverrides

        var nextCredentials = credentials
        nextCredentials.localBearerToken = trimmedToken.isEmpty ? nil : trimmedToken

        isApplyingSettings = true
        defer { isApplyingSettings = false }

        return await commitConfiguration(
            persisted: nextPersisted,
            credentials: nextCredentials,
            successMessage: "Settings saved",
            target: .settings
        )
    }

    func generateLocalBearerToken() -> String {
        RelayTokenGenerator.generateLocalBearerToken()
    }

    func refreshLaunchAtLoginState() {
        let state = LaunchAtLoginController.currentState()
        launchAtLoginEnabled = state.isEnabled
        isLaunchAtLoginSupported = state.isSupported
        launchAtLoginNote = state.statusNote
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let state = LaunchAtLoginController.setEnabled(enabled)
        launchAtLoginEnabled = state.isEnabled
        isLaunchAtLoginSupported = state.isSupported
        launchAtLoginNote = state.statusNote
    }

    func clearAllHistory() {
        #if DEBUG
        if isDemoMode {
            overviewSummary = .empty(for: selectedOverviewRange, generatedAt: panelNow)
            logQueryResult = .empty
            selectedLogRecordID = nil
            snapshot = RelayStatusSnapshot(
                isRunning: snapshot.isRunning,
                host: snapshot.host,
                port: snapshot.port,
                version: snapshot.version,
                generatedAt: Date(),
                inFlightRequests: snapshot.inFlightRequests,
                recentRequests: [],
                todaySummary: .empty,
                accountHealth: snapshot.accountHealth,
                activeChatGPTAccountID: snapshot.activeChatGPTAccountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            showBanner("Cleared request history", isError: false, target: .settings)
            return
        }
        #endif

        let gateway = self.gateway
        Task { [weak self] in
            guard let self else { return }
            do {
                try await gateway.clearHistory()
                let updated = await gateway.statusSnapshot(recentLimit: 20)
                self.applySnapshot(updated)
                self.refreshOverviewMetrics()
                self.refreshRequestLogs()
                self.showBanner("Cleared request history", isError: false, target: .settings)
            } catch {
                self.showBanner("Clear failed: \(error.localizedDescription)", isError: true, target: .settings)
            }
        }
    }

    // MARK: - Configuration Export & Import

    func presentExportConfiguration() {
        selectedTab = .settings
        activeTransferSheet = .export
    }

    func presentImportConfiguration() {
        selectedTab = .settings
        let panel = NSOpenPanel()
        panel.title = "Import RelayBar Configuration"
        panel.message = "Choose a RelayBar configuration export or config.json file."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        beginImportFromFile(url)
    }

    func beginImportFromFile(_ url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let preview = try RelayConfigTransfer.parseImportData(data)
            activeTransferSheet = .importPreview(sourceURL: url, preview: preview)
        } catch {
            showBanner("Import failed: \(error.localizedDescription)", isError: true, target: .settings)
        }
    }

    func suggestedExportFilename(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "relaybar-config-\(formatter.string(from: now)).json"
    }

    func exportConfiguration(
        sections: Set<RelayConfigSection>,
        includeCredentials: Bool,
        passphrase: String?,
        to destinationURL: URL
    ) throws -> RelayConfigExportBundle {
        let bundle = try RelayConfigTransfer.exportBundle(
            config: persistedConfig,
            credentials: includeCredentials ? credentials : nil,
            sections: sections,
            includeCredentials: includeCredentials,
            passphrase: passphrase,
            appVersion: snapshot.version
        )
        let data = try RelayConfigTransfer.encodeBundle(bundle)
        let fileMode: mode_t = (bundle.encryptedCredentials != nil) ? 0o600 : 0o644
        try RelayConfigStore.writeExportFile(data: data, to: destinationURL, mode: fileMode)

        let credNote = bundle.encryptedCredentials != nil ? " · encrypted credentials" : ""
        showBanner(
            "Exported \(sections.count) section\(sections.count == 1 ? "" : "s")\(credNote)",
            isError: false,
            target: .settings
        )
        return bundle
    }

    func applyImportedConfiguration(
        preview: RelayConfigImportPreview,
        options: RelayConfigImportOptions
    ) async -> ConfigImportApplyOutcome {
        isImportingConfiguration = true
        defer { isImportingConfiguration = false }

        let resolution: RelayConfigImportResolution
        do {
            resolution = try RelayConfigTransfer.resolveImport(
                preview: preview,
                currentConfig: persistedConfig,
                currentCredentials: credentials,
                options: options
            )
        } catch {
            return .failed(error.localizedDescription)
        }

        #if DEBUG
        if isDemoMode {
            persistedConfig = resolution.persistedConfig
            credentials = resolution.credentials
            pruneStaleConnectivityResults(for: resolution.appliedSections)
            if snapshot.isRunning {
                snapshot = RelayStatusSnapshot(
                    isRunning: snapshot.isRunning,
                    host: resolution.persistedConfig.host,
                    port: resolution.persistedConfig.port,
                    version: snapshot.version,
                    generatedAt: Date(),
                    inFlightRequests: snapshot.inFlightRequests,
                    recentRequests: snapshot.recentRequests,
                    todaySummary: snapshot.todaySummary,
                    todaySummaryByUpstream: snapshot.todaySummaryByUpstream,
                    accountHealth: snapshot.accountHealth,
                    activeChatGPTAccountID: resolution.persistedConfig.selectedChatGPTAccountID,
                    chatGPTQuotas: snapshot.chatGPTQuotas
                )
            }
            showImportSuccessBanner(resolution: resolution, boundPort: snapshot.port)
            onStatusChange?()
            return .applied(warnings: resolution.warnings)
        }
        #endif

        // Create pre-import backup snapshot before modifying live persisted config.
        let store = RelayConfigStore(dataDirectory: URL(fileURLWithPath: dataDirectoryPath, isDirectory: true))
        do {
            _ = try store.createBackupSnapshot()
        } catch {
            return .failed("Backup before import failed: \(error.localizedDescription)")
        }

        do {
            let bound = try await gateway.applyConfiguration(
                persisted: resolution.persistedConfig,
                credentials: resolution.credentials
            )
            let latestConfig = await gateway.currentConfig()
            persistedConfig = latestConfig.persistedConfig
            credentials = latestConfig.credentials
            pruneStaleConnectivityResults(for: resolution.appliedSections)

            let updatedSnapshot = await gateway.statusSnapshot(recentLimit: 20)
            applySnapshot(updatedSnapshot)

            if isRunning,
               resolution.appliedSections.contains(.chatGPTAccounts),
               persistedConfig.chatGPTAccounts.contains(where: \.isEnabled)
            {
                let gateway = self.gateway
                Task {
                    await gateway.refreshChatGPTQuotas()
                }
            }

            showImportSuccessBanner(resolution: resolution, boundPort: bound?.port)
            return .applied(warnings: resolution.warnings)
        } catch let error as RelayGatewayError {
            switch error {
            case .failedToBindPort:
                return .portConflict(attemptedPort: resolution.persistedConfig.port)
            case .invalidPort(let port):
                return .failed("Invalid port \(port) (use 1–65535)")
            case .alreadyRunning:
                return .failed("Gateway is already running")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func pruneStaleConnectivityResults(for appliedSections: Set<RelayConfigSection>) {
        if appliedSections.contains(.chatGPTAccounts) {
            connectivityResults = connectivityResults.filter { !$0.key.hasPrefix("\(UpstreamType.chatGPT.rawValue):") }
        }
        if appliedSections.contains(.openAIAccounts) {
            connectivityResults = connectivityResults.filter { !$0.key.hasPrefix("\(UpstreamType.openAI.rawValue):") }
        }
        if appliedSections.contains(.bailianAccounts) {
            connectivityResults = connectivityResults.filter { !$0.key.hasPrefix("\(UpstreamType.bailian.rawValue):") }
        }
    }

    private func showImportSuccessBanner(resolution: RelayConfigImportResolution, boundPort: Int?) {
        let sectionCount = resolution.appliedSections.count
        var parts: [String] = [
            "Imported \(sectionCount) section\(sectionCount == 1 ? "" : "s")"
        ]
        if resolution.didImportCredentials {
            parts.append("credentials restored")
        }
        if let boundPort {
            parts.append(":\(boundPort)")
        }
        if !resolution.warnings.isEmpty {
            parts.append("\(resolution.warnings.count) warning\(resolution.warnings.count == 1 ? "" : "s")")
        }
        showBanner(parts.joined(separator: " · "), isError: false, target: .settings)
    }
}
