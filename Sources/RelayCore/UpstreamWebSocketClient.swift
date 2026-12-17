import Foundation
import os

struct UpstreamWebSocketHandshakeFailure: Error, Sendable {
    let statusCode: Int?
    let headers: [(String, String)]
    let transportError: (any Error)?
}

final class UpstreamWebSocketConnection: @unchecked Sendable {
    struct CloseEvent: Sendable {
        let code: URLSessionWebSocketTask.CloseCode
        let reason: Data?
    }

    private struct CloseState {
        var event: CloseEvent?
        var completed = false
        var waiters: [UUID: CheckedContinuation<CloseEvent?, Never>] = [:]
    }

    static let maxMessageSize = 16 * 1024 * 1024

    let responseHeaders: [(String, String)]
    private let task: URLSessionWebSocketTask
    private let closeStateBox = OSAllocatedUnfairLock<CloseState>(initialState: CloseState())

    init(task: URLSessionWebSocketTask, responseHeaders: [(String, String)]) {
        self.task = task
        self.responseHeaders = responseHeaders
    }

    var peerCloseEvent: CloseEvent? {
        if let recorded = closeStateBox.withLock({ $0.event }) {
            return recorded
        }
        return taskCloseEvent()
    }

    func awaitPeerCloseEvent(timeoutNanoseconds: UInt64 = 250_000_000) async -> CloseEvent? {
        let immediate: (resolved: Bool, event: CloseEvent?) = closeStateBox.withLock { state in
            if let event = state.event {
                return (true, event)
            }
            if state.completed {
                return (true, nil)
            }
            return (false, nil)
        }
        if immediate.resolved {
            return immediate.event ?? taskCloseEvent()
        }
        if let fromTask = taskCloseEvent() {
            return fromTask
        }

        let token = UUID()
        return await withCheckedContinuation { continuation in
            let alreadyResolved: (resolved: Bool, event: CloseEvent?) = closeStateBox.withLock { state in
                if let event = state.event {
                    return (true, event)
                }
                if state.completed {
                    return (true, nil)
                }
                state.waiters[token] = continuation
                return (false, nil)
            }
            if alreadyResolved.resolved {
                continuation.resume(returning: alreadyResolved.event ?? taskCloseEvent())
                return
            }

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard let self else { return }
                let timedOut = self.closeStateBox.withLock { state -> CheckedContinuation<CloseEvent?, Never>? in
                    state.waiters.removeValue(forKey: token)
                }
                timedOut?.resume(returning: self.peerCloseEvent)
            }
        }
    }

    private func taskCloseEvent() -> CloseEvent? {
        let code = task.closeCode
        guard code != .invalid else { return nil }
        return CloseEvent(code: code, reason: task.closeReason)
    }

    func sendText(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func sendBinary(_ data: Data) async throws {
        try await task.send(.data(data))
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await task.receive()
    }

    func close(code: URLSessionWebSocketTask.CloseCode, reason: Data? = nil) {
        task.cancel(with: code, reason: reason)
    }

    func cancel() {
        task.cancel(with: .goingAway, reason: nil)
    }

    fileprivate func recordPeerClose(code: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let (event, waiters) = closeStateBox.withLock { state -> (CloseEvent, [CheckedContinuation<CloseEvent?, Never>]) in
            if state.event == nil {
                state.event = CloseEvent(code: code, reason: reason)
            }
            let current = state.event!
            let pending = Array(state.waiters.values)
            state.waiters.removeAll()
            return (current, pending)
        }
        for waiter in waiters {
            waiter.resume(returning: event)
        }
    }

    fileprivate func markCompleted() {
        let fallback = taskCloseEvent()
        let (event, waiters) = closeStateBox.withLock { state -> (CloseEvent?, [CheckedContinuation<CloseEvent?, Never>]) in
            state.completed = true
            if state.event == nil, let fallback {
                state.event = fallback
            }
            let pending = Array(state.waiters.values)
            state.waiters.removeAll()
            return (state.event, pending)
        }
        for waiter in waiters {
            waiter.resume(returning: event)
        }
    }
}

final class UpstreamWebSocketClient: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private struct State {
        var pendingHandshakes: [Int: CheckedContinuation<UpstreamWebSocketConnection, any Error>] = [:]
        var activeConnections: [Int: UpstreamWebSocketConnection] = [:]
    }

    private var session: URLSession!
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(configuration: URLSessionConfiguration) {
        super.init()
        let delegateQueue = OperationQueue()
        delegateQueue.name = "RelayCore.UpstreamWebSocketClient"
        delegateQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }

    func connect(request: URLRequest) async throws -> UpstreamWebSocketConnection {
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = UpstreamWebSocketConnection.maxMessageSize

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { state in
                    state.pendingHandshakes[task.taskIdentifier] = continuation
                }
                task.resume()
            }
        } onCancel: {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    func invalidateAndCancel() {
        let (pending, active) = state.withLock { state -> ([CheckedContinuation<UpstreamWebSocketConnection, any Error>], [UpstreamWebSocketConnection]) in
            let continuations = Array(state.pendingHandshakes.values)
            let connections = Array(state.activeConnections.values)
            state.pendingHandshakes.removeAll()
            state.activeConnections.removeAll()
            return (continuations, connections)
        }
        session.invalidateAndCancel()
        for connection in active {
            connection.markCompleted()
        }
        let cancelledError = UpstreamWebSocketHandshakeFailure(
            statusCode: nil,
            headers: [],
            transportError: URLError(.cancelled)
        )
        for continuation in pending {
            continuation.resume(throwing: cancelledError)
        }
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        let headers = Self.extractHeaders(from: webSocketTask.response as? HTTPURLResponse)
        let connection = UpstreamWebSocketConnection(task: webSocketTask, responseHeaders: headers)
        let continuation = state.withLock { state -> CheckedContinuation<UpstreamWebSocketConnection, any Error>? in
            state.activeConnections[webSocketTask.taskIdentifier] = connection
            return state.pendingHandshakes.removeValue(forKey: webSocketTask.taskIdentifier)
        }
        continuation?.resume(returning: connection)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        let connection = state.withLock { $0.activeConnections[webSocketTask.taskIdentifier] }
        connection?.recordPeerClose(code: closeCode, reason: reason)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (pending, active) = state.withLock { state -> (CheckedContinuation<UpstreamWebSocketConnection, any Error>?, UpstreamWebSocketConnection?) in
            let connection = state.activeConnections.removeValue(forKey: task.taskIdentifier)
            let continuation = state.pendingHandshakes.removeValue(forKey: task.taskIdentifier)
            return (continuation, connection)
        }
        active?.markCompleted()
        guard let pending else { return }

        let httpResponse = task.response as? HTTPURLResponse
        let headers = Self.extractHeaders(from: httpResponse)
        let failure = UpstreamWebSocketHandshakeFailure(
            statusCode: httpResponse?.statusCode,
            headers: headers,
            transportError: error
        )
        pending.resume(throwing: failure)
    }

    private static func extractHeaders(from response: HTTPURLResponse?) -> [(String, String)] {
        guard let response else { return [] }
        return response.allHeaderFields.map { (String(describing: $0.key), String(describing: $0.value)) }
    }
}

final class UpstreamWebSocketClientPool: @unchecked Sendable {
    private let baseConfiguration: URLSessionConfiguration
    private let clientsByMode = OSAllocatedUnfairLock<[UpstreamProxyMode: UpstreamWebSocketClient]>(initialState: [:])

    init(baseConfiguration: URLSessionConfiguration) {
        self.baseConfiguration = (baseConfiguration.copy() as? URLSessionConfiguration) ?? URLSessionConfiguration.default
    }

    func sessionConfiguration(for proxyMode: UpstreamProxyMode) -> URLSessionConfiguration {
        UpstreamHTTPClientPool.makeSessionConfiguration(base: baseConfiguration, proxyMode: proxyMode)
    }

    func client(for proxyMode: UpstreamProxyMode) -> UpstreamWebSocketClient {
        clientsByMode.withLock { map in
            if let existing = map[proxyMode] {
                return existing
            }
            let config = UpstreamHTTPClientPool.makeSessionConfiguration(base: baseConfiguration, proxyMode: proxyMode)
            let created = UpstreamWebSocketClient(configuration: config)
            map[proxyMode] = created
            return created
        }
    }

    func invalidateAndCancel() {
        let clients = clientsByMode.withLock { map -> [UpstreamWebSocketClient] in
            let all = Array(map.values)
            map.removeAll()
            return all
        }
        for client in clients {
            client.invalidateAndCancel()
        }
    }
}
