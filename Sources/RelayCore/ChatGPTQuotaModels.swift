import Foundation
import os

public enum ChatGPTQuotaSource: String, Sendable, Codable, Equatable {
    case responseHeaders = "response_headers"
    case usageAPI = "usage_api"
}

public struct ChatGPTQuotaWindow: Sendable, Codable, Equatable {
    public let usedPercent: Double?
    public let remainingPercent: Double?
    public let windowMinutes: Int?
    public let resetAt: Date?
    public let resetAfterSeconds: Double?
    public let limitReached: Bool?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case remainingPercent = "remaining_percent"
        case windowMinutes = "window_minutes"
        case resetAt = "reset_at"
        case resetAfterSeconds = "reset_after_seconds"
        case limitReached = "limit_reached"
    }

    public init(
        usedPercent: Double? = nil,
        remainingPercent: Double? = nil,
        windowMinutes: Int? = nil,
        resetAt: Date? = nil,
        resetAfterSeconds: Double? = nil,
        limitReached: Bool? = nil
    ) {
        let clampedUsed = usedPercent.map { min(100.0, max(0.0, $0)) }
        let clampedRemaining: Double?
        if let remainingPercent {
            clampedRemaining = min(100.0, max(0.0, remainingPercent))
        } else if let clampedUsed {
            clampedRemaining = min(100.0, max(0.0, 100.0 - clampedUsed))
        } else {
            clampedRemaining = nil
        }

        self.usedPercent = clampedUsed ?? clampedRemaining.map { min(100.0, max(0.0, 100.0 - $0)) }
        self.remainingPercent = clampedRemaining
        self.windowMinutes = windowMinutes
        self.resetAt = resetAt
        self.resetAfterSeconds = resetAfterSeconds
        self.limitReached = limitReached
    }

    public var isValidWindow: Bool {
        windowMinutes.map { $0 > 0 } ?? true
    }

    public var durationLabel: String? {
        guard let minutes = windowMinutes, minutes > 0 else {
            return nil
        }
        if minutes >= 1440, minutes % 1440 == 0 {
            let days = minutes / 1440
            return days == 1 ? "24h" : "\(days)d"
        }
        if minutes >= 60, minutes % 60 == 0 {
            return "\(minutes / 60)h"
        }
        if minutes > 1440 {
            let days = minutes / 1440
            let remHours = (minutes % 1440) / 60
            return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
        }
        if minutes > 60 {
            let hours = minutes / 60
            let remMinutes = minutes % 60
            return "\(hours)h \(remMinutes)m"
        }
        return "\(minutes)m"
    }
}

public struct ChatGPTQuotaWindowEntry: Sendable, Equatable, Identifiable {
    public let id: String
    public let shortLabel: String
    public let title: String
    public let window: ChatGPTQuotaWindow

    public init(
        id: String,
        shortLabel: String,
        title: String? = nil,
        window: ChatGPTQuotaWindow
    ) {
        self.id = id
        self.shortLabel = shortLabel
        self.title = title ?? "\(shortLabel) Window"
        self.window = window
    }
}

public struct ChatGPTAccountQuotaSnapshot: Sendable, Codable, Equatable, Identifiable {
    public var id: String { accountID }
    public let accountID: String
    public let displayName: String
    public let email: String?
    public let planType: String?
    public let isPrimary: Bool
    public let primaryWindow: ChatGPTQuotaWindow?
    public let secondaryWindow: ChatGPTQuotaWindow?
    public let lastRefreshedAt: Date?
    public let source: ChatGPTQuotaSource?
    public let lastError: String?

    enum CodingKeys: String, CodingKey {
        case accountID = "account_id"
        case displayName = "display_name"
        case email
        case planType = "plan_type"
        case isPrimary = "is_primary"
        case primaryWindow = "primary_window"
        case secondaryWindow = "secondary_window"
        case lastRefreshedAt = "last_refreshed_at"
        case source
        case lastError = "last_error"
    }

    public init(
        accountID: String,
        displayName: String,
        email: String? = nil,
        planType: String? = nil,
        isPrimary: Bool = false,
        primaryWindow: ChatGPTQuotaWindow? = nil,
        secondaryWindow: ChatGPTQuotaWindow? = nil,
        lastRefreshedAt: Date? = nil,
        source: ChatGPTQuotaSource? = nil,
        lastError: String? = nil
    ) {
        self.accountID = accountID
        self.displayName = displayName
        self.email = email
        self.planType = planType
        self.isPrimary = isPrimary
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.lastRefreshedAt = lastRefreshedAt
        self.source = source
        self.lastError = lastError
    }

    public var displayWindows: [ChatGPTQuotaWindowEntry] {
        var entries: [ChatGPTQuotaWindowEntry] = []
        if let primaryWindow, primaryWindow.isValidWindow {
            let short = primaryWindow.durationLabel ?? "5h"
            entries.append(ChatGPTQuotaWindowEntry(id: "primary", shortLabel: short, window: primaryWindow))
        }
        if let secondaryWindow, secondaryWindow.isValidWindow {
            let short = secondaryWindow.durationLabel ?? "7d"
            entries.append(ChatGPTQuotaWindowEntry(id: "secondary", shortLabel: short, window: secondaryWindow))
        }
        return entries
    }

    public var headlineWindow: ChatGPTQuotaWindowEntry? {
        displayWindows.first
    }

    public var secondaryDisplayWindow: ChatGPTQuotaWindowEntry? {
        displayWindows.count > 1 ? displayWindows[1] : nil
    }

    public var fiveHourWindow: ChatGPTQuotaWindow? {
        let validWindows = [primaryWindow, secondaryWindow].compactMap { $0 }.filter(\.isValidWindow)
        if let matched = validWindows.first(where: { $0.windowMinutes == 300 }) {
            return matched
        }
        if let primaryWindow, primaryWindow.isValidWindow, primaryWindow.windowMinutes == nil {
            return primaryWindow
        }
        return nil
    }

    public var sevenDayWindow: ChatGPTQuotaWindow? {
        let validWindows = [secondaryWindow, primaryWindow].compactMap { $0 }.filter(\.isValidWindow)
        if let matched = validWindows.first(where: { $0.windowMinutes == 10080 }) {
            return matched
        }
        if let secondaryWindow, secondaryWindow.isValidWindow, secondaryWindow.windowMinutes == nil {
            return secondaryWindow
        }
        return nil
    }

    public var fiveHourRemainingPercent: Double? {
        fiveHourWindow?.remainingPercent
    }

    public var sevenDayRemainingPercent: Double? {
        sevenDayWindow?.remainingPercent
    }
}

struct ChatGPTQuotaUpdate: Sendable, Equatable {
    var primaryWindow: ChatGPTQuotaWindow?
    var secondaryWindow: ChatGPTQuotaWindow?
    var clearsPrimaryWindow: Bool = false
    var clearsSecondaryWindow: Bool = false
    var planType: String?
    var email: String?

    var hasAnyWindowData: Bool {
        primaryWindow != nil || secondaryWindow != nil
    }
}

final class ChatGPTQuotaRegistry: @unchecked Sendable {
    private struct StoredQuota: Sendable {
        var primaryWindow: ChatGPTQuotaWindow?
        var secondaryWindow: ChatGPTQuotaWindow?
        var planType: String?
        var email: String?
        var lastRefreshedAt: Date?
        var source: ChatGPTQuotaSource?
        var lastError: String?
    }

    private struct State: Sendable {
        var entries: [String: StoredQuota] = [:]
        var selectedAccountID: String?
        var lastActiveAccountID: String?
        var onChange: (@Sendable () -> Void)?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(selectedAccountID: String? = nil) {
        let normalized = (selectedAccountID?.isEmpty == false) ? selectedAccountID : nil
        self.state = OSAllocatedUnfairLock(initialState: State(selectedAccountID: normalized))
    }

    func setOnChange(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    func selectAccount(_ accountID: String?) {
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            if let accountID, !accountID.isEmpty {
                state.selectedAccountID = accountID
            } else {
                state.selectedAccountID = nil
            }
            return state.onChange
        }
        onChange?()
    }

    func markAccountActive(_ accountID: String) {
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.lastActiveAccountID != accountID else { return nil }
            state.lastActiveAccountID = accountID
            return state.onChange
        }
        onChange?()
    }

    func applyUpdate(
        accountID: String,
        update: ChatGPTQuotaUpdate,
        source: ChatGPTQuotaSource,
        refreshedAt: Date,
        markActive: Bool = false
    ) {
        guard update.hasAnyWindowData
            || update.clearsPrimaryWindow
            || update.clearsSecondaryWindow
            || update.planType != nil
            || update.email != nil
        else {
            if markActive {
                markAccountActive(accountID)
            }
            return
        }

        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            var entry = state.entries[accountID] ?? StoredQuota()
            if source == .usageAPI && update.hasAnyWindowData {
                entry.primaryWindow = update.primaryWindow
                entry.secondaryWindow = update.secondaryWindow
            } else {
                if let primary = update.primaryWindow {
                    entry.primaryWindow = primary
                } else if update.clearsPrimaryWindow {
                    entry.primaryWindow = nil
                }
                if let secondary = update.secondaryWindow {
                    entry.secondaryWindow = secondary
                } else if update.clearsSecondaryWindow {
                    entry.secondaryWindow = nil
                }
            }
            if let planType = update.planType, !planType.isEmpty {
                entry.planType = planType
            }
            if let email = update.email, !email.isEmpty {
                entry.email = email
            }
            if update.hasAnyWindowData {
                entry.lastRefreshedAt = refreshedAt
                entry.source = source
                entry.lastError = nil
            }
            state.entries[accountID] = entry
            if markActive {
                state.lastActiveAccountID = accountID
            }
            return state.onChange
        }
        onChange?()
    }

    func recordRefreshError(accountID: String, error: String) {
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            var entry = state.entries[accountID] ?? StoredQuota()
            entry.lastError = error
            state.entries[accountID] = entry
            return state.onChange
        }
        onChange?()
    }

    func snapshotState(
        for config: RelayGatewayConfig,
        primaryAccountID: String?
    ) -> (activeAccountID: String?, quotas: [ChatGPTAccountQuotaSnapshot]) {
        let enabledAccounts = config.chatGPTAccounts.filter(\.isEnabled)
        let enabledIDs = Set(enabledAccounts.map(\.id))

        return state.withLock { state in
            let resolvedPrimary = primaryAccountID ?? config.primaryAccountIDs[.chatGPT]
            let activeID: String?
            if let selected = state.selectedAccountID, enabledIDs.contains(selected) {
                activeID = selected
            } else if let primary = resolvedPrimary, enabledIDs.contains(primary) {
                activeID = primary
            } else if let lastActive = state.lastActiveAccountID, enabledIDs.contains(lastActive) {
                activeID = lastActive
            } else {
                activeID = enabledAccounts.first?.id
            }

            let quotas = enabledAccounts.map { account in
                let stored = state.entries[account.id]
                return ChatGPTAccountQuotaSnapshot(
                    accountID: account.id,
                    displayName: account.displayName,
                    email: account.email ?? stored?.email,
                    planType: stored?.planType ?? account.planType,
                    isPrimary: resolvedPrimary == account.id,
                    primaryWindow: stored?.primaryWindow,
                    secondaryWindow: stored?.secondaryWindow,
                    lastRefreshedAt: stored?.lastRefreshedAt,
                    source: stored?.source,
                    lastError: stored?.lastError
                )
            }

            return (activeID, quotas)
        }
    }
}
