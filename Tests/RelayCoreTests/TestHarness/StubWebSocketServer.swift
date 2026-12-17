import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
import os

enum StubWebSocketHandshakeDecision: Sendable {
    case accept(
        responseHeaders: [(String, String)] = [],
        handler: @Sendable (StubWebSocketConnection) async throws -> Void
    )
    case reject(
        status: HTTPResponseStatus,
        headers: [(String, String)] = [],
        body: Data = Data()
    )
}

final class StubWebSocketConnection: @unchecked Sendable {
    struct CloseInfo: Sendable {
        let code: UInt16?
        let reason: String?
    }

    let request: StubRecordedRequest
    private let channel: any Channel
    private let textContinuation: AsyncStream<String>.Continuation
    private var textIterator: AsyncStream<String>.AsyncIterator
    private let closeBox = OSAllocatedUnfairLock<(info: CloseInfo?, waiters: [CheckedContinuation<CloseInfo, Never>])>(
        initialState: (nil, [])
    )
    private let closeSentBox = OSAllocatedUnfairLock<Bool>(initialState: false)

    init(request: StubRecordedRequest, channel: any Channel) {
        self.request = request
        self.channel = channel
        var capturedContinuation: AsyncStream<String>.Continuation!
        let stream = AsyncStream<String> { continuation in
            capturedContinuation = continuation
        }
        self.textContinuation = capturedContinuation
        self.textIterator = stream.makeAsyncIterator()
    }

    func receiveText() async -> String? {
        await textIterator.next()
    }

    func sendText(_ text: String) async throws {
        try await channel.eventLoop.submit {
            var buffer = self.channel.allocator.buffer(capacity: text.utf8.count)
            buffer.writeString(text)
            let frame = WebSocketFrame(fin: true, opcode: .text, data: buffer)
            self.channel.writeAndFlush(frame, promise: nil)
        }.get()
    }

    func sendClose(code: WebSocketErrorCode = .normalClosure, reason: String? = nil) async throws {
        closeSentBox.withLock { $0 = true }
        try await channel.eventLoop.submit {
            var buffer = self.channel.allocator.buffer(capacity: 2 + (reason?.utf8.count ?? 0))
            buffer.write(webSocketErrorCode: code)
            if let reason {
                buffer.writeString(reason)
            }
            let frame = WebSocketFrame(fin: true, opcode: .connectionClose, data: buffer)
            self.channel.writeAndFlush(frame).whenComplete { _ in
                _ = self.channel.eventLoop.scheduleTask(in: .milliseconds(200)) {
                    if self.channel.isActive {
                        self.channel.close(promise: nil)
                    }
                }
            }
        }.get()
    }

    fileprivate func markCloseFrameSentIfNeeded() -> Bool {
        closeSentBox.withLock { sent in
            if sent { return false }
            sent = true
            return true
        }
    }

    func closeAbruptly() async throws {
        try await channel.eventLoop.submit {
            if let provider = self.channel as? any SocketOptionProvider {
                _ = provider.setSoLinger(linger(l_onoff: 1, l_linger: 0)).always { _ in
                    self.channel.close(promise: nil)
                }
            } else {
                self.channel.close(promise: nil)
            }
        }.get()
    }

    func waitForClose() async -> CloseInfo {
        await withCheckedContinuation { continuation in
            let existing = closeBox.withLock { state -> CloseInfo? in
                if let info = state.info {
                    return info
                }
                state.waiters.append(continuation)
                return nil
            }
            if let existing {
                continuation.resume(returning: existing)
            }
        }
    }

    fileprivate func yieldInboundText(_ text: String) {
        textContinuation.yield(text)
    }

    fileprivate func markClosed(code: UInt16?, reason: String?) {
        textContinuation.finish()
        let waiters = closeBox.withLock { state -> [CheckedContinuation<CloseInfo, Never>] in
            guard state.info == nil else { return [] }
            state.info = CloseInfo(code: code, reason: reason)
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        let info = closeBox.withLock { $0.info } ?? CloseInfo(code: code, reason: reason)
        for waiter in waiters {
            waiter.resume(returning: info)
        }
    }
}

final class StubWebSocketServer: @unchecked Sendable {
    typealias HandshakeHandler = @Sendable (StubRecordedRequest) -> StubWebSocketHandshakeDecision

    private let eventLoopGroup: MultiThreadedEventLoopGroup
    private var serverChannel: (any Channel)?
    private let handshakeHandlerBox: OSAllocatedUnfairLock<HandshakeHandler>
    private let httpHandlerBox: OSAllocatedUnfairLock<StubHTTPServer.Handler>
    private let recordedUpgradeRequestsBox = OSAllocatedUnfairLock<[StubRecordedRequest]>(initialState: [])
    private let recordedHTTPRequestsBox = OSAllocatedUnfairLock<[StubRecordedRequest]>(initialState: [])

    private(set) var port: Int = 0

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    var webSocketBaseURL: URL {
        URL(string: "ws://127.0.0.1:\(port)")!
    }

    var recordedUpgradeRequests: [StubRecordedRequest] {
        recordedUpgradeRequestsBox.withLock { $0 }
    }

    var recordedHTTPRequests: [StubRecordedRequest] {
        recordedHTTPRequestsBox.withLock { $0 }
    }

    init(
        handshakeHandler: @escaping HandshakeHandler,
        httpHandler: @escaping StubHTTPServer.Handler = StubHTTPServer.defaultHandler
    ) {
        self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        self.handshakeHandlerBox = OSAllocatedUnfairLock(initialState: handshakeHandler)
        self.httpHandlerBox = OSAllocatedUnfairLock(initialState: httpHandler)
    }

    func setHandshakeHandler(_ handler: @escaping HandshakeHandler) {
        handshakeHandlerBox.withLock { $0 = handler }
    }

    func start() async throws {
        let handshakeHandlerBox = self.handshakeHandlerBox
        let httpHandlerBox = self.httpHandlerBox
        let recordedUpgradeRequestsBox = self.recordedUpgradeRequestsBox
        let recordedHTTPRequestsBox = self.recordedHTTPRequestsBox

        let bootstrap = ServerBootstrap(group: eventLoopGroup)
            .serverChannelOption(.backlog, value: 64)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                let pendingState = OSAllocatedUnfairLock<PendingUpgradeState>(initialState: PendingUpgradeState())
                let httpFallbackHandler = StubWSHTTPFallbackHandler(
                    pendingState: pendingState,
                    httpHandlerBox: httpHandlerBox,
                    recordedHTTPRequestsBox: recordedHTTPRequestsBox
                )

                let upgrader = NIOWebSocketServerUpgrader(
                    maxFrameSize: 16 * 1024 * 1024,
                    automaticErrorHandling: true,
                    shouldUpgrade: { channel, head in
                        let recorded = StubRecordedRequest(
                            method: head.method.rawValue,
                            uri: head.uri,
                            headers: head.headers.map { ($0.name, $0.value) },
                            body: Data()
                        )
                        recordedUpgradeRequestsBox.withLock { $0.append(recorded) }
                        let decision = handshakeHandlerBox.withLock { $0 }(recorded)
                        switch decision {
                        case .accept(let responseHeaders, let handler):
                            pendingState.withLock {
                                $0.accepted = (recorded, handler)
                            }
                            var nioHeaders = HTTPHeaders()
                            for (name, value) in responseHeaders {
                                nioHeaders.add(name: name, value: value)
                            }
                            return channel.eventLoop.makeSucceededFuture(nioHeaders)
                        case .reject(let status, let headers, let body):
                            pendingState.withLock {
                                $0.rejection = (status, headers, body)
                            }
                            return channel.eventLoop.makeSucceededFuture(nil)
                        }
                    },
                    upgradePipelineHandler: { channel, _ in
                        let accepted = pendingState.withLock { state -> (StubRecordedRequest, @Sendable (StubWebSocketConnection) async throws -> Void)? in
                            let value = state.accepted
                            state.accepted = nil
                            return value
                        }
                        guard let (recorded, handler) = accepted else {
                            return channel.close()
                        }
                        let connection = StubWebSocketConnection(request: recorded, channel: channel)
                        let wsHandler = StubWebSocketChannelHandler(connection: connection, handler: handler)
                        return channel.pipeline.addHandler(wsHandler)
                    }
                )

                let upgradeConfig: NIOHTTPServerUpgradeSendableConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { context in
                        context.pipeline.removeHandler(httpFallbackHandler, promise: nil)
                    }
                )

                return channel.pipeline.configureHTTPServerPipeline(
                    withPipeliningAssistance: true,
                    withServerUpgrade: upgradeConfig,
                    withErrorHandling: true
                ).flatMap {
                    channel.pipeline.addHandler(httpFallbackHandler)
                }
            }
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)

        let channel = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
        self.serverChannel = channel
        self.port = channel.localAddress?.port ?? 0
    }

    func stop() async throws {
        if let channel = serverChannel {
            serverChannel = nil
            try await channel.close().get()
        }
        try await eventLoopGroup.shutdownGracefully()
    }
}

private struct PendingUpgradeState: Sendable {
    var accepted: (StubRecordedRequest, @Sendable (StubWebSocketConnection) async throws -> Void)?
    var rejection: (HTTPResponseStatus, [(String, String)], Data)?
}

private final class StubWSHTTPFallbackHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let pendingState: OSAllocatedUnfairLock<PendingUpgradeState>
    private let httpHandlerBox: OSAllocatedUnfairLock<StubHTTPServer.Handler>
    private let recordedHTTPRequestsBox: OSAllocatedUnfairLock<[StubRecordedRequest]>
    private var requestHead: HTTPRequestHead?
    private var requestBody = Data()

    init(
        pendingState: OSAllocatedUnfairLock<PendingUpgradeState>,
        httpHandlerBox: OSAllocatedUnfairLock<StubHTTPServer.Handler>,
        recordedHTTPRequestsBox: OSAllocatedUnfairLock<[StubRecordedRequest]>
    ) {
        self.pendingState = pendingState
        self.httpHandlerBox = httpHandlerBox
        self.recordedHTTPRequestsBox = recordedHTTPRequestsBox
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        switch part {
        case .head(let head):
            requestHead = head
            requestBody = Data()
        case .body(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                requestBody.append(contentsOf: bytes)
            }
        case .end:
            guard let head = requestHead else { return }
            let body = requestBody
            requestHead = nil
            requestBody = Data()

            let rejection = pendingState.withLock { state -> (HTTPResponseStatus, [(String, String)], Data)? in
                let value = state.rejection
                state.rejection = nil
                return value
            }

            let writer = StubResponseWriter(channel: context.channel)
            if let (status, headers, rejectBody) = rejection {
                var finalHeaders = headers
                if !finalHeaders.contains(where: { $0.0.caseInsensitiveCompare("Connection") == .orderedSame }) {
                    finalHeaders.append(("Connection", "close"))
                }
                let channel = context.channel
                Task {
                    try? await writer.send(status: status, headers: finalHeaders, body: rejectBody)
                    try? await channel.close().get()
                }
                return
            }

            let recorded = StubRecordedRequest(
                method: head.method.rawValue,
                uri: head.uri,
                headers: head.headers.map { ($0.name, $0.value) },
                body: body
            )
            recordedHTTPRequestsBox.withLock { $0.append(recorded) }
            let handler = httpHandlerBox.withLock { $0 }
            Task {
                do {
                    try await handler(recorded, writer)
                } catch {
                    try? await writer.send(status: .internalServerError, body: Data("{\"error\":\"\(error)\"}".utf8))
                }
            }
        }
    }
}

private final class StubWebSocketChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let connection: StubWebSocketConnection
    private let handler: @Sendable (StubWebSocketConnection) async throws -> Void
    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedBuffer = Data()
    private var closedSent = false
    private var handlerTask: Task<Void, Never>?

    init(
        connection: StubWebSocketConnection,
        handler: @escaping @Sendable (StubWebSocketConnection) async throws -> Void
    ) {
        self.connection = connection
        self.handler = handler
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let conn = connection
        let runHandler = handler
        handlerTask = Task {
            do {
                try await runHandler(conn)
            } catch {
                try? await conn.sendClose(code: .unexpectedServerError)
            }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        var unmasked = frame.unmaskedData

        switch frame.opcode {
        case .text:
            let bytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            if frame.fin {
                connection.yieldInboundText(String(decoding: bytes, as: UTF8.self))
            } else {
                fragmentedOpcode = .text
                fragmentedBuffer = Data(bytes)
            }

        case .continuation:
            let bytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            fragmentedBuffer.append(contentsOf: bytes)
            if frame.fin, fragmentedOpcode == .text {
                let text = String(decoding: fragmentedBuffer, as: UTF8.self)
                fragmentedBuffer.removeAll(keepingCapacity: false)
                fragmentedOpcode = nil
                connection.yieldInboundText(text)
            }

        case .ping:
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: unmasked)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)

        case .connectionClose:
            let closeCodeRaw: UInt16? = unmasked.readInteger(as: UInt16.self)
            let reasonBytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            let reason = reasonBytes.isEmpty ? nil : String(decoding: reasonBytes, as: UTF8.self)
            connection.markClosed(code: closeCodeRaw, reason: reason)
            if !closedSent && connection.markCloseFrameSentIfNeeded() {
                closedSent = true
                var replyBuffer = context.channel.allocator.buffer(capacity: 2)
                if let closeCodeRaw {
                    replyBuffer.writeInteger(closeCodeRaw)
                }
                let closeFrame = WebSocketFrame(fin: true, opcode: .connectionClose, data: replyBuffer)
                let channel = context.channel
                context.writeAndFlush(wrapOutboundOut(closeFrame)).whenComplete { _ in
                    channel.close(promise: nil)
                }
            } else {
                closedSent = true
                context.close(promise: nil)
            }

        case .binary, .pong:
            break
        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        connection.markClosed(code: nil, reason: nil)
        handlerTask?.cancel()
        context.fireChannelInactive()
    }
}
