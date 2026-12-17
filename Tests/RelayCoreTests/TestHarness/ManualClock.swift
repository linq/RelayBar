import Foundation
import os
import RelayCore

final class ManualClock: RelayClock, Sendable {
    private let state: OSAllocatedUnfairLock<Date>

    init(initialDate: Date = Date(timeIntervalSince1970: 1_760_000_000)) {
        self.state = OSAllocatedUnfairLock(initialState: initialDate)
    }

    var now: Date {
        state.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        state.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func set(_ date: Date) {
        state.withLock { $0 = date }
    }
}
