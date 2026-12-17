import Foundation
import os

public enum AccountHealthStatus: String, Sendable, Codable, Equatable {
    case healthy = "healthy"
    case coolingDown = "cooling_down"
}

public struct AccountHealthSnapshot: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(upstreamType.rawValue):\(accountID)" }
    public let upstreamType: UpstreamType
    public let accountID: String
    public let isPrimary: Bool
    public let status: AccountHealthStatus
    public let cooldownUntil: Date?
    public let cooldownReason: String?
    public let lastFailureStatusCode: Int?
    public let updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case upstreamType = "upstream_type"
        case accountID = "account_id"
        case isPrimary = "is_primary"
        case status
        case cooldownUntil = "cooldown_until"
        case cooldownReason = "cooldown_reason"
        case lastFailureStatusCode = "last_failure_status_code"
        case updatedAt = "updated_at"
    }

    public init(
        upstreamType: UpstreamType,
        accountID: String,
        isPrimary: Bool,
        status: AccountHealthStatus,
        cooldownUntil: Date? = nil,
        cooldownReason: String? = nil,
        lastFailureStatusCode: Int? = nil,
        updatedAt: Date? = nil
    ) {
        self.upstreamType = upstreamType
        self.accountID = accountID
        self.isPrimary = isPrimary
        self.status = status
        self.cooldownUntil = cooldownUntil
        self.cooldownReason = cooldownReason
        self.lastFailureStatusCode = lastFailureStatusCode
        self.updatedAt = updatedAt
    }
}

struct UpstreamFailureSnapshot: Sendable, Equatable {
    struct Header: Sendable, Equatable {
        let name: String
        let value: String
    }

    let upstreamType: UpstreamType
    let accountID: String
    let statusCode: Int
    let headers: [Header]
    let body: Data
    let recordedAt: Date
}

final class AccountHealthRegistry: @unchecked Sendable {
    private struct AccountKey: Hashable, Sendable {
        let upstreamType: UpstreamType
        let accountID: String
    }

    private struct CooldownEntry: Sendable {
        let sequence: UInt64
        let until: Date
        let reason: String
        let statusCode: Int
        let updatedAt: Date
        let failure: UpstreamFailureSnapshot
    }

    private struct State: Sendable {
        var primaryAccountIDs: [UpstreamType: String]
        var cooldowns: [AccountKey: CooldownEntry] = [:]
        var nextFailureSequence: UInt64 = 0
        var onChange: (@Sendable () -> Void)?
    }

    private let clock: any RelayClock
    private let state: OSAllocatedUnfairLock<State>

    init(
        primaryAccountIDs: [UpstreamType: String] = [:],
        clock: any RelayClock
    ) {
        self.clock = clock
        self.state = OSAllocatedUnfairLock(
            initialState: State(primaryAccountIDs: primaryAccountIDs)
        )
    }

    func setOnChange(_ handler: (@Sendable () -> Void)?) {
        state.withLock { $0.onChange = handler }
    }

    func primaryAccountID(for upstreamType: UpstreamType) -> String? {
        state.withLock { $0.primaryAccountIDs[upstreamType] }
    }

    func setPrimaryAccountID(_ accountID: String?, for upstreamType: UpstreamType) {
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            if let accountID, !accountID.isEmpty {
                state.primaryAccountIDs[upstreamType] = accountID
            } else {
                state.primaryAccountIDs.removeValue(forKey: upstreamType)
            }
            return state.onChange
        }
        onChange?()
    }

    func syncConfiguration(
        primaryAccountIDs: [UpstreamType: String],
        validAccountIDs: [UpstreamType: Set<String>]
    ) {
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            state.primaryAccountIDs = primaryAccountIDs
            state.cooldowns = state.cooldowns.filter { key, _ in
                validAccountIDs[key.upstreamType]?.contains(key.accountID) == true
            }
            return state.onChange
        }
        onChange?()
    }

    func isCoolingDown(upstreamType: UpstreamType, accountID: String, at now: Date? = nil) -> Bool {
        cooldownUntil(upstreamType: upstreamType, accountID: accountID, at: now) != nil
    }

    func cooldownUntil(upstreamType: UpstreamType, accountID: String, at now: Date? = nil) -> Date? {
        let current = now ?? clock.now
        let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
        return state.withLock { state in
            guard let entry = state.cooldowns[key] else { return nil }
            if entry.until > current {
                return entry.until
            }
            state.cooldowns.removeValue(forKey: key)
            return nil
        }
    }

    func recordCooldown(
        upstreamType: UpstreamType,
        accountID: String,
        until: Date,
        reason: String,
        statusCode: Int,
        headers: [(String, String)],
        body: Data,
        at now: Date? = nil
    ) {
        let current = now ?? clock.now
        let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
        let failure = UpstreamFailureSnapshot(
            upstreamType: upstreamType,
            accountID: accountID,
            statusCode: statusCode,
            headers: headers.map { UpstreamFailureSnapshot.Header(name: $0.0, value: $0.1) },
            body: body,
            recordedAt: current
        )
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            state.nextFailureSequence &+= 1
            let entry = CooldownEntry(
                sequence: state.nextFailureSequence,
                until: until,
                reason: reason,
                statusCode: statusCode,
                updatedAt: current,
                failure: failure
            )
            state.cooldowns[key] = entry
            return state.onChange
        }
        onChange?()
    }

    func recordSuccess(upstreamType: UpstreamType, accountID: String) {
        let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.cooldowns.removeValue(forKey: key) != nil else { return nil }
            return state.onChange
        }
        onChange?()
    }

    func clearCooldown(upstreamType: UpstreamType, accountID: String) {
        let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
        let onChange = state.withLock { state -> (@Sendable () -> Void)? in
            guard state.cooldowns.removeValue(forKey: key) != nil else { return nil }
            return state.onChange
        }
        onChange?()
    }

    func prioritize<T>(
        _ candidates: [T],
        id: (T) -> String,
        upstreamType: UpstreamType,
        preferredAccountID: String?
    ) -> [T] {
        let primaryID = primaryAccountID(for: upstreamType)
        var ordered: [T] = []
        var seen = Set<String>()

        func appendIfPresent(_ targetID: String?) {
            guard let targetID, !targetID.isEmpty, !seen.contains(targetID) else { return }
            if let match = candidates.first(where: { id($0) == targetID }) {
                ordered.append(match)
                seen.insert(targetID)
            }
        }

        appendIfPresent(preferredAccountID)
        appendIfPresent(primaryID)

        for candidate in candidates {
            let candidateID = id(candidate)
            if seen.insert(candidateID).inserted {
                ordered.append(candidate)
            }
        }

        return ordered
    }

    func partitionCandidates<T: Sendable>(
        _ candidates: [T],
        id: @Sendable (T) -> String,
        upstreamType: UpstreamType,
        preferredAccountID: String?,
        at now: Date? = nil
    ) -> (healthy: [T], earliestCooldownUntil: Date?, lastFailure: UpstreamFailureSnapshot?) {
        let current = now ?? clock.now
        let ordered = prioritize(
            candidates,
            id: id,
            upstreamType: upstreamType,
            preferredAccountID: preferredAccountID
        )

        return state.withLock { state in
            var healthy: [T] = []
            var earliestUntil: Date?
            var latestEntry: CooldownEntry?

            for candidate in ordered {
                let accountID = id(candidate)
                let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
                if let entry = state.cooldowns[key] {
                    if entry.until > current {
                        if let existingEarliest = earliestUntil {
                            if entry.until < existingEarliest {
                                earliestUntil = entry.until
                            }
                        } else {
                            earliestUntil = entry.until
                        }
                        if let existingLatest = latestEntry {
                            if entry.failure.recordedAt > existingLatest.failure.recordedAt
                                || (entry.failure.recordedAt == existingLatest.failure.recordedAt && entry.sequence > existingLatest.sequence)
                            {
                                latestEntry = entry
                            }
                        } else {
                            latestEntry = entry
                        }
                        continue
                    } else {
                        state.cooldowns.removeValue(forKey: key)
                    }
                }
                healthy.append(candidate)
            }

            return (healthy, earliestUntil, latestEntry?.failure)
        }
    }

    func snapshots(for config: RelayGatewayConfig, at now: Date? = nil) -> [AccountHealthSnapshot] {
        let current = now ?? clock.now
        return state.withLock { state in
            var results: [AccountHealthSnapshot] = []

            func appendAccounts(upstreamType: UpstreamType, accountIDs: [String]) {
                let primaryID = state.primaryAccountIDs[upstreamType]
                for accountID in accountIDs {
                    let key = AccountKey(upstreamType: upstreamType, accountID: accountID)
                    let activeEntry: CooldownEntry?
                    if let entry = state.cooldowns[key] {
                        if entry.until > current {
                            activeEntry = entry
                        } else {
                            state.cooldowns.removeValue(forKey: key)
                            activeEntry = nil
                        }
                    } else {
                        activeEntry = nil
                    }

                    if let activeEntry {
                        results.append(
                            AccountHealthSnapshot(
                                upstreamType: upstreamType,
                                accountID: accountID,
                                isPrimary: primaryID == accountID,
                                status: .coolingDown,
                                cooldownUntil: activeEntry.until,
                                cooldownReason: activeEntry.reason,
                                lastFailureStatusCode: activeEntry.statusCode,
                                updatedAt: activeEntry.updatedAt
                            )
                        )
                    } else {
                        results.append(
                            AccountHealthSnapshot(
                                upstreamType: upstreamType,
                                accountID: accountID,
                                isPrimary: primaryID == accountID,
                                status: .healthy,
                                cooldownUntil: nil,
                                cooldownReason: nil,
                                lastFailureStatusCode: nil,
                                updatedAt: nil
                            )
                        )
                    }
                }
            }

            appendAccounts(
                upstreamType: .openAI,
                accountIDs: config.openAIAccounts.filter(\.isEnabled).map(\.id)
            )
            appendAccounts(
                upstreamType: .bailian,
                accountIDs: config.bailianAccounts.filter(\.isEnabled).map(\.id)
            )
            appendAccounts(
                upstreamType: .chatGPT,
                accountIDs: config.chatGPTAccounts.filter(\.isEnabled).map(\.id)
            )

            return results
        }
    }
}
