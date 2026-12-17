import AppKit
import Foundation
import Observation
import RelayCore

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

@MainActor
@Observable
final class AppViewModel {
    private let gateway: RelayGateway
    private let configuredHost: String
    private let configuredPort: Int
    private let isDemoMode: Bool
    private let demoState: DemoGatewayState
    private let demoQuotaOverride: Double?

    private var streamTask: Task<Void, Never>?
    private var panelTickerTask: Task<Void, Never>?
    private var copyResetTask: Task<Void, Never>?

    var snapshot: RelayStatusSnapshot
    var selectedTab: MainWindowTab = .overview
    var isTogglingGateway: Bool = false
    var isRefreshingQuota: Bool = false
    var justCopiedBaseURL: Bool = false
    var gatewayErrorMessage: String?
    var panelNow: Date = Date()

    @ObservationIgnored
    var onStatusChange: (() -> Void)?

    init(options: AppLaunchOptions = AppLaunchOptions.parse()) {
        self.isDemoMode = options.useDemoData
        self.demoState = options.demoGatewayState
        self.demoQuotaOverride = options.demoFiveHourQuota

        let store = RelayConfigStore()
        let loadedConfig = (try? store.loadGatewayConfig()) ?? RelayGatewayConfig()
        self.configuredHost = loadedConfig.host
        self.configuredPort = loadedConfig.port
        self.gateway = RelayGateway(config: loadedConfig)

        if options.useDemoData {
            self.snapshot = DemoSnapshotFactory.makeSnapshot(
                fiveHourRemaining: options.demoFiveHourQuota,
                state: options.demoGatewayState
            )
        } else {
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
                activeChatGPTAccountID: nil,
                chatGPTQuotas: []
            )
        }
    }

    // MARK: - Derived Read-Only State

    var isRunning: Bool {
        snapshot.isRunning
    }

    var effectiveHost: String {
        snapshot.host.isEmpty ? configuredHost : snapshot.host
    }

    var effectivePort: Int {
        snapshot.port ?? configuredPort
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
           let matched = snapshot.chatGPTQuotas.first(where: { $0.accountID == activeID }) {
            return matched
        }
        return snapshot.chatGPTQuotas.first
    }

    var fiveHourRemainingPercent: Double? {
        activeChatGPTQuota?.fiveHourRemainingPercent
    }

    var isFiveHourLimitReached: Bool {
        activeChatGPTQuota?.primaryWindow?.limitReached == true
    }

    var inFlightRequests: [InFlightRequestSnapshot] {
        snapshot.inFlightRequests
    }

    var recentRequestsForPanel: [RequestMetricRecord] {
        Array(snapshot.recentRequests.prefix(6))
    }

    // MARK: - Lifecycle

    func boot() {
        guard !isDemoMode else {
            onStatusChange?()
            return
        }

        startSubscribingToGateway()
        Task { [weak self] in
            await self?.startGateway()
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

    func shutdownSynchronously() {
        streamTask?.cancel()
        streamTask = nil
        panelTickerTask?.cancel()
        panelTickerTask = nil
        copyResetTask?.cancel()
        copyResetTask = nil

        guard !isDemoMode else { return }
        let gateway = self.gateway
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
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

    private func applySnapshot(_ next: RelayStatusSnapshot) {
        self.snapshot = next
        self.onStatusChange?()
    }

    // MARK: - Commands

    func startGateway() async {
        guard !isTogglingGateway else { return }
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
                accountHealth: snapshot.accountHealth,
                activeChatGPTAccountID: snapshot.activeChatGPTAccountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            gatewayErrorMessage = nil
            onStatusChange?()
            return
        }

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
                accountHealth: snapshot.accountHealth,
                activeChatGPTAccountID: accountID,
                chatGPTQuotas: snapshot.chatGPTQuotas
            )
            onStatusChange?()
            return
        }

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

        if isDemoMode {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.isRefreshingQuota = false
                self?.panelNow = Date()
            }
            return
        }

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
}
