import Foundation

public protocol RelayClock: Sendable {
    var now: Date { get }
}

public struct SystemRelayClock: RelayClock {
    public init() {}

    public var now: Date {
        Date()
    }
}
