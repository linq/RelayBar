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

    static let maxMessageSize = 16 * 1024 * 1024

    let responseHeaders: [(String, String)]
    private let task: URLSessionWebSocketTask
    private let closeEventBox = OSAllocatedUnfairLock<CloseEvent?>(initialState: nil)

    init(task: URLSessionWebSocketTask, responseHeaders: [(String, String)]) {
        self.task = task
        self.responseHeaders = responseHeaders
    }

    var peerCloseEvent: CloseEvent? {
        closeEventBox.withLock { $0 }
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
        closeEventBox.withLock { existing in
            if existing == nil {
                existing = CloseEvent(code: code, reason: reason)
            }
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
        let pending = state.withLock { state -> [CheckedContinuation<UpstreamWebSocketConnection, any Error>] in
            let continuations = Array(state.pendingHandshakes.values)
            state.pendingHandshakes.removeAll()
            state.activeConnections.removeAll()
            return continuations
        }
        session.invalidateAndCancel()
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
        let pending = state.withLock { state -> CheckedContinuation<UpstreamWebSocketConnection, any Error>? in
            state.activeConnections.removeValue(forKey: task.taskIdentifier)
            return state.pendingHandshakes.removeValue(forKey: task.taskIdentifier)
        }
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
