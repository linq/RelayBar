import Dispatch
import Foundation
import IOKit
import IOKit.pwr_mgt

public enum SystemPowerEvent: Sendable, Equatable {
    case willSleep
    case didWake
}

public protocol SystemPowerEventSource: Sendable {
    func events() -> AsyncStream<SystemPowerEvent>
}

/// Pure IOKit-backed macOS system sleep/wake observer with zero AppKit dependency.
public final class MacOSSystemPowerEventSource: SystemPowerEventSource, @unchecked Sendable {
    public init() {}

    public func events() -> AsyncStream<SystemPowerEvent> {
        AsyncStream { continuation in
            let registration = PowerRegistration(continuation: continuation)
            registration.start()
            continuation.onTermination = { _ in
                registration.stop()
            }
        }
    }
}

private final class PowerRegistration: @unchecked Sendable {
    // Verified against IOKit/IOMessage.h: iokit_common_msg(sub) = 0xe0000000 | sub
    private static let msgCanSystemSleep: UInt32 = 0xe000_0270
    private static let msgSystemWillSleep: UInt32 = 0xe000_0280
    private static let msgSystemHasPoweredOn: UInt32 = 0xe000_0300

    private let continuation: AsyncStream<SystemPowerEvent>.Continuation
    private let queue = DispatchQueue(label: "RelayCore.SystemPowerEventSource")
    private let lock = NSLock()

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0
    private var isStopped = false
    private var retainedSelf: Unmanaged<PowerRegistration>?

    init(continuation: AsyncStream<SystemPowerEvent>.Continuation) {
        self.continuation = continuation
    }

    func start() {
        var localNotifyPort: IONotificationPortRef?
        var localNotifier: io_object_t = 0
        let retained = Unmanaged.passRetained(self)
        let refCon = retained.toOpaque()

        let localRootPort = IORegisterForSystemPower(
            refCon,
            &localNotifyPort,
            { refCon, _, messageType, messageArgument in
                guard let refCon else { return }
                let registration = Unmanaged<PowerRegistration>.fromOpaque(refCon).takeUnretainedValue()
                registration.handlePowerMessage(messageType: messageType, messageArgument: messageArgument)
            },
            &localNotifier
        )

        guard localRootPort != 0, let unwrappedNotifyPort = localNotifyPort else {
            retained.release()
            return
        }

        lock.lock()
        rootPort = localRootPort
        notifyPort = unwrappedNotifyPort
        notifier = localNotifier
        retainedSelf = retained
        lock.unlock()

        IONotificationPortSetDispatchQueue(unwrappedNotifyPort, queue)
    }

    func stop() {
        lock.lock()
        if isStopped {
            lock.unlock()
            return
        }
        isStopped = true
        let localRootPort = rootPort
        let localNotifyPort = notifyPort
        var localNotifier = notifier
        let localRetained = retainedSelf
        rootPort = 0
        notifyPort = nil
        notifier = 0
        retainedSelf = nil
        lock.unlock()

        if localNotifier != 0 {
            IODeregisterForSystemPower(&localNotifier)
        }
        if let localNotifyPort {
            IONotificationPortDestroy(localNotifyPort)
        }
        if localRootPort != 0 {
            IOServiceClose(localRootPort)
        }
        // Release callback reference asynchronously on the same serial queue so no
        // already-enqueued callback can use a freed pointer.
        if let localRetained {
            queue.async {
                localRetained.release()
            }
        }
    }

    private func handlePowerMessage(messageType: natural_t, messageArgument: UnsafeMutableRawPointer?) {
        lock.lock()
        let activeRootPort = isStopped ? 0 : rootPort
        lock.unlock()
        guard activeRootPort != 0 else { return }

        switch messageType {
        case Self.msgCanSystemSleep:
            if let messageArgument {
                IOAllowPowerChange(activeRootPort, Int(bitPattern: messageArgument))
            }
        case Self.msgSystemWillSleep:
            continuation.yield(.willSleep)
            if let messageArgument {
                IOAllowPowerChange(activeRootPort, Int(bitPattern: messageArgument))
            }
        case Self.msgSystemHasPoweredOn:
            continuation.yield(.didWake)
        default:
            break
        }
    }
}
