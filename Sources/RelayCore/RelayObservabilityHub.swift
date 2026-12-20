import Foundation
import os

final class RelayObservabilityHub: @unchecked Sendable {
    private static let secondsPerDay: TimeInterval = 86_400

    private struct Subscriber {
        let continuation: AsyncStream<RelayStatusSnapshot>.Continuation
        let recentLimit: Int
    }

    private struct RuntimeState {
        var isRunning: Bool = false
        var host: String
        var port: Int?
        var version: String
        var retentionDays: Int
        var lastPrunedAt: Date?
        var inFlight: [InFlightRequestSnapshot] = []
        var store: SQLiteMetricsStore?
        var subscribers: [UUID: Subscriber] = [:]
        var accountHealthProvider: (@Sendable (Date) -> [AccountHealthSnapshot])?
        var chatGPTQuotaProvider: (@Sendable () -> (activeAccountID: String?, quotas: [ChatGPTAccountQuotaSnapshot]))?
    }

    private let clock: any RelayClock
    private let calendar: Calendar
    private let metricsDatabaseURL: URL?
    private let state: OSAllocatedUnfairLock<RuntimeState>

    init(
        host: String,
        version: String,
        retentionDays: Int = 90,
        metricsDatabaseURL: URL? = nil,
        clock: any RelayClock,
        calendar: Calendar = .current
    ) {
        self.clock = clock
        self.calendar = calendar
        self.metricsDatabaseURL = metricsDatabaseURL
        self.state = OSAllocatedUnfairLock(
            initialState: RuntimeState(
                host: host,
                version: version,
                retentionDays: max(1, retentionDays)
            )
        )
    }

    func attachStore(_ store: SQLiteMetricsStore) {
        let retentionDays = state.withLock { state -> Int in
            state.store = store
            state.lastPrunedAt = nil
            return state.retentionDays
        }
        _ = try? executePrune(store: store, retentionDays: retentionDays, now: clock.now)
        broadcastCurrentSnapshot()
    }

    func detachStore() -> SQLiteMetricsStore? {
        state.withLock { state -> SQLiteMetricsStore? in
            let current = state.store
            state.store = nil
            state.lastPrunedAt = nil
            return current
        }
    }

    func setRunning(_ isRunning: Bool, boundAddress: BoundAddress?) {
        state.withLock { state in
            state.isRunning = isRunning
            if let boundAddress {
                state.host = boundAddress.host
                state.port = boundAddress.port
            } else if !isRunning {
                state.port = nil
                state.inFlight.removeAll()
            }
        }
        broadcastCurrentSnapshot()
    }

    func setAccountHealthProvider(_ provider: (@Sendable (Date) -> [AccountHealthSnapshot])?) {
        state.withLock { $0.accountHealthProvider = provider }
    }

    func setChatGPTQuotaProvider(
        _ provider: (@Sendable () -> (activeAccountID: String?, quotas: [ChatGPTAccountQuotaSnapshot]))?
    ) {
        state.withLock { $0.chatGPTQuotaProvider = provider }
    }

    func notifyStateChanged() {
        broadcastCurrentSnapshot()
    }

    func updateConfiguration(host: String, retentionDays: Int) {
        let clampedRetention = max(1, retentionDays)
        let storeToPrune: SQLiteMetricsStore? = state.withLock { state in
            if !state.isRunning {
                state.host = host
            }
            let retentionChanged = state.retentionDays != clampedRetention
            state.retentionDays = clampedRetention
            if retentionChanged {
                state.lastPrunedAt = nil
                return state.store
            }
            return nil
        }
        if let storeToPrune {
            _ = try? executePrune(store: storeToPrune, retentionDays: clampedRetention, now: clock.now)
        }
        broadcastCurrentSnapshot()
    }

    func beginRequest(_ request: InFlightRequestSnapshot) {
        state.withLock { state in
            state.inFlight.insert(request, at: 0)
        }
        broadcastCurrentSnapshot()
    }

    func updateInFlightAccount(requestID: String, accountID: String) {
        let updated = state.withLock { state -> Bool in
            guard let index = state.inFlight.firstIndex(where: { $0.id == requestID }) else {
                return false
            }
            let current = state.inFlight[index]
            state.inFlight[index] = InFlightRequestSnapshot(
                id: current.id,
                startedAt: current.startedAt,
                protocolKind: current.protocolKind,
                transport: current.transport,
                isStreaming: current.isStreaming,
                route: current.route,
                upstreamType: current.upstreamType,
                accountID: accountID,
                requestedModel: current.requestedModel
            )
            return true
        }
        if updated {
            broadcastCurrentSnapshot()
        }
    }

    func completeRequest(_ record: RequestMetricRecord) {
        let store = state.withLock { state -> SQLiteMetricsStore? in
            state.inFlight.removeAll { $0.id == record.id }
            return state.store
        }
        if let store {
            try? store.insert(record)
            pruneExpiredIfDue()
        }
        broadcastCurrentSnapshot()
    }

    @discardableResult
    func pruneExpiredHistory() throws -> Int {
        let (store, retentionDays) = state.withLock { ($0.store, $0.retentionDays) }
        guard let store else { return 0 }
        let deleted = try executePrune(store: store, retentionDays: retentionDays, now: clock.now)
        if deleted > 0 {
            broadcastCurrentSnapshot()
        }
        return deleted
    }

    func clearHistory() throws {
        let store = state.withLock { $0.store }
        if let store {
            try store.deleteAll()
        }
        state.withLock { $0.lastPrunedAt = clock.now }
        broadcastCurrentSnapshot()
    }

    func queryRequestHistory(limit: Int = 100) throws -> [RequestMetricRecord] {
        pruneExpiredIfDue()
        return try withReadableStore { store in
            try store.fetchRecent(limit: limit)
        } ?? []
    }

    func overviewMetrics(range: MetricsTimeRange) throws -> OverviewMetricsSummary {
        pruneExpiredIfDue()
        let now = clock.now
        return try withReadableStore { store in
            try store.overviewMetrics(range: range, now: now, calendar: calendar)
        } ?? .empty(for: range, generatedAt: now)
    }

    func queryRequestHistory(filter: RequestLogFilter) throws -> RequestHistoryQueryResult {
        pruneExpiredIfDue()
        let now = clock.now
        return try withReadableStore { store in
            try store.queryHistory(filter: filter, now: now, calendar: calendar)
        } ?? .empty
    }

    var hasAttachedStore: Bool {
        state.withLock { $0.store != nil }
    }

    func statusSnapshot(recentLimit: Int = 20) -> RelayStatusSnapshot {
        pruneExpiredIfDue()
        let meta = state.withLock { state in
            (
                isRunning: state.isRunning,
                host: state.host,
                port: state.port,
                version: state.version,
                inFlight: state.inFlight,
                store: state.store,
                accountHealthProvider: state.accountHealthProvider,
                chatGPTQuotaProvider: state.chatGPTQuotaProvider
            )
        }

        let now = clock.now
        let startOfDay = calendar.startOfDay(for: now)
        let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay)
            ?? startOfDay.addingTimeInterval(Self.secondsPerDay)

        let recent: [RequestMetricRecord]
        let summary: TodayMetricsSummary
        let summaryByUpstream: [UpstreamType: TodayMetricsSummary]
        if let store = meta.store {
            recent = (try? store.fetchRecent(limit: recentLimit)) ?? []
            let summaries = (try? store.todaySummaries(startOfDay: startOfDay, endOfDay: endOfDay))
            summary = summaries?.overall ?? .empty
            summaryByUpstream = summaries?.byUpstream ?? [:]
        } else if let dbURL = metricsDatabaseURL,
                  FileManager.default.fileExists(atPath: dbURL.path),
                  let fallbackStore = try? SQLiteMetricsStore(databaseURL: dbURL)
        {
            defer { fallbackStore.close() }
            recent = (try? fallbackStore.fetchRecent(limit: recentLimit)) ?? []
            let summaries = (try? fallbackStore.todaySummaries(startOfDay: startOfDay, endOfDay: endOfDay))
            summary = summaries?.overall ?? .empty
            summaryByUpstream = summaries?.byUpstream ?? [:]
        } else {
            recent = []
            summary = .empty
            summaryByUpstream = [:]
        }

        let accountHealth = meta.accountHealthProvider?(now) ?? []
        let quotaState = meta.chatGPTQuotaProvider?() ?? (activeAccountID: nil, quotas: [])

        return RelayStatusSnapshot(
            isRunning: meta.isRunning,
            host: meta.host,
            port: meta.port,
            version: meta.version,
            generatedAt: now,
            inFlightRequests: meta.inFlight,
            recentRequests: recent,
            todaySummary: summary,
            todaySummaryByUpstream: summaryByUpstream,
            accountHealth: accountHealth,
            activeChatGPTAccountID: quotaState.activeAccountID,
            chatGPTQuotas: quotaState.quotas
        )
    }

    func statusStream(recentLimit: Int = 20) -> AsyncStream<RelayStatusSnapshot> {
        let subscriberID = UUID()
        let clampedLimit = max(0, recentLimit)
        return AsyncStream { continuation in
            state.withLock { state in
                state.subscribers[subscriberID] = Subscriber(
                    continuation: continuation,
                    recentLimit: clampedLimit
                )
            }
            continuation.yield(statusSnapshot(recentLimit: clampedLimit))
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { state in
                    _ = state.subscribers.removeValue(forKey: subscriberID)
                }
            }
        }
    }

    private func withReadableStore<T>(_ body: (SQLiteMetricsStore) throws -> T) throws -> T? {
        if let attached = state.withLock({ $0.store }) {
            return try body(attached)
        }
        guard let dbURL = metricsDatabaseURL,
              FileManager.default.fileExists(atPath: dbURL.path)
        else {
            return nil
        }
        let fallback = try SQLiteMetricsStore(databaseURL: dbURL)
        defer { fallback.close() }
        return try body(fallback)
    }

    private func pruneExpiredIfDue() {
        let now = clock.now
        let pending: (SQLiteMetricsStore, Int)? = state.withLock { state in
            guard let store = state.store else { return nil }
            if let last = state.lastPrunedAt,
               now.timeIntervalSince(last) < Self.secondsPerDay,
               calendar.isDate(last, inSameDayAs: now)
            {
                return nil
            }
            return (store, state.retentionDays)
        }
        guard let (store, retentionDays) = pending else { return }
        _ = try? executePrune(store: store, retentionDays: retentionDays, now: now)
    }

    @discardableResult
    private func executePrune(store: SQLiteMetricsStore, retentionDays: Int, now: Date) throws -> Int {
        let cutoff = now.addingTimeInterval(-Double(retentionDays) * Self.secondsPerDay)
        let deleted = try store.deleteOlderThan(cutoff)
        state.withLock { $0.lastPrunedAt = now }
        return deleted
    }

    private func broadcastCurrentSnapshot() {
        let subscribers = state.withLock { Array($0.subscribers.values) }
        guard !subscribers.isEmpty else { return }
        let maxLimit = subscribers.map(\.recentLimit).max() ?? 20
        let baseSnapshot = statusSnapshot(recentLimit: maxLimit)
        for subscriber in subscribers {
            if subscriber.recentLimit >= baseSnapshot.recentRequests.count {
                subscriber.continuation.yield(baseSnapshot)
            } else {
                let tailored = RelayStatusSnapshot(
                    isRunning: baseSnapshot.isRunning,
                    host: baseSnapshot.host,
                    port: baseSnapshot.port,
                    version: baseSnapshot.version,
                    generatedAt: baseSnapshot.generatedAt,
                    inFlightRequests: baseSnapshot.inFlightRequests,
                    recentRequests: Array(baseSnapshot.recentRequests.prefix(subscriber.recentLimit)),
                    todaySummary: baseSnapshot.todaySummary,
                    todaySummaryByUpstream: baseSnapshot.todaySummaryByUpstream,
                    accountHealth: baseSnapshot.accountHealth,
                    activeChatGPTAccountID: baseSnapshot.activeChatGPTAccountID,
                    chatGPTQuotas: baseSnapshot.chatGPTQuotas
                )
                subscriber.continuation.yield(tailored)
            }
        }
    }
}
