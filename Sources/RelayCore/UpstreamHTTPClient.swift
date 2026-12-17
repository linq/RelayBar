import Foundation
import os

final class UpstreamHTTPClient: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct TaskCallbacks: Sendable {
        let onHead: @Sendable (HTTPURLResponse) -> Void
        let onChunk: @Sendable (Data) -> Void
        let onComplete: @Sendable (Error?) -> Void
    }

    private var session: URLSession!
    private let callbacksByTaskID = OSAllocatedUnfairLock<[Int: TaskCallbacks]>(initialState: [:])

    init(configuration: URLSessionConfiguration) {
        super.init()
        let delegateQueue = OperationQueue()
        delegateQueue.name = "RelayCore.UpstreamHTTPClient"
        // Serial delegate queue guarantees strict ordering of didReceive(response),
        // didReceive(data), and didCompleteWithError per task before dispatching to NIO.
        delegateQueue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
    }

    @discardableResult
    func stream(
        request: URLRequest,
        onHead: @escaping @Sendable (HTTPURLResponse) -> Void,
        onChunk: @escaping @Sendable (Data) -> Void,
        onComplete: @escaping @Sendable (Error?) -> Void
    ) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        let callbacks = TaskCallbacks(onHead: onHead, onChunk: onChunk, onComplete: onComplete)
        callbacksByTaskID.withLock { $0[task.taskIdentifier] = callbacks }
        task.resume()
        return task
    }

    func invalidateAndCancel() {
        session.invalidateAndCancel()
        callbacksByTaskID.withLock { $0.removeAll() }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard let httpResponse = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            return
        }
        let callbacks = callbacksByTaskID.withLock { $0[dataTask.taskIdentifier] }
        callbacks?.onHead(httpResponse)
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let callbacks = callbacksByTaskID.withLock { $0[dataTask.taskIdentifier] }
        callbacks?.onChunk(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let callbacks = callbacksByTaskID.withLock { $0.removeValue(forKey: task.taskIdentifier) }
        callbacks?.onComplete(error)
    }
}
