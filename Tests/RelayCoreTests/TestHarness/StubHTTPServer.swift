import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import os

struct StubRecordedRequest: Sendable {
    let method: String
    let uri: String
    let headers: [(String, String)]
    let body: Data

    func headerValue(_ name: String) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }
}

final class StubResponseWriter: @unchecked Sendable {
    private let channel: any Channel

    init(channel: any Channel) {
        self.channel = channel
    }

    func writeHead(status: HTTPResponseStatus, headers: [(String, String)] = []) async throws {
        var httpHeaders = HTTPHeaders()
        for (name, value) in headers {
            httpHeaders.add(name: name, value: value)
        }
        let head = HTTPResponseHead(version: .http1_1, status: status, headers: httpHeaders)
        try await channel.eventLoop.submit {
            self.channel.writeAndFlush(HTTPServerResponsePart.head(head), promise: nil)
        }.get()
    }

    func writeChunk(_ data: Data) async throws {
        try await channel.eventLoop.submit {
            var buffer = self.channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            self.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
        }.get()
    }

    func writeChunk(_ text: String) async throws {
        try await writeChunk(Data(text.utf8))
    }

    func finish() async throws {
        try await channel.eventLoop.submit {
            self.channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
        }.get()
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

    func send(
        status: HTTPResponseStatus = .ok,
        headers: [(String, String)] = [],
        body: Data = Data()
    ) async throws {
        var finalHeaders = headers
        if !finalHeaders.contains(where: { $0.0.caseInsensitiveCompare("Content-Length") == .orderedSame }) {
            finalHeaders.append(("Content-Length", "\(body.count)"))
        }
        try await writeHead(status: status, headers: finalHeaders)
        if !body.isEmpty {
            try await writeChunk(body)
        }
        try await finish()
    }
}

final class StubHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (StubRecordedRequest, StubResponseWriter) async throws -> Void

    private let eventLoopGroup: MultiThreadedEventLoopGroup
    private var serverChannel: (any Channel)?
    private let handlerBox: OSAllocatedUnfairLock<Handler>
    private let recordedRequestsBox: OSAllocatedUnfairLock<[StubRecordedRequest]>

    private(set) var port: Int = 0

    var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    var recordedRequests: [StubRecordedRequest] {
        recordedRequestsBox.withLock { $0 }
    }

    static let defaultHandler: Handler = { _, writer in
        try await writer.send(status: .ok, headers: [("Content-Type", "application/json")], body: Data("{}".utf8))
    }

    init(handler: @escaping Handler = StubHTTPServer.defaultHandler) {
        self.eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        self.handlerBox = OSAllocatedUnfairLock(initialState: handler)
        self.recordedRequestsBox = OSAllocatedUnfairLock(initialState: [])
    }

    func start() async throws {
        let handlerBox = self.handlerBox
        let recordedRequestsBox = self.recordedRequestsBox

        let bootstrap = ServerBootstrap(group: eventLoopGroup)
            .serverChannelOption(.backlog, value: 64)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(
                        StubHTTPChannelHandler(
                            handlerBox: handlerBox,
                            recordedRequestsBox: recordedRequestsBox
                        )
                    )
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

private final class StubHTTPChannelHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let handlerBox: OSAllocatedUnfairLock<StubHTTPServer.Handler>
    private let recordedRequestsBox: OSAllocatedUnfairLock<[StubRecordedRequest]>

    private var requestHead: HTTPRequestHead?
    private var requestBody = Data()

    init(
        handlerBox: OSAllocatedUnfairLock<StubHTTPServer.Handler>,
        recordedRequestsBox: OSAllocatedUnfairLock<[StubRecordedRequest]>
    ) {
        self.handlerBox = handlerBox
        self.recordedRequestsBox = recordedRequestsBox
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
            let headers = head.headers.map { ($0.name, $0.value) }
            let recorded = StubRecordedRequest(
                method: head.method.rawValue,
                uri: head.uri,
                headers: headers,
                body: requestBody
            )
            recordedRequestsBox.withLock { $0.append(recorded) }
            let handler = handlerBox.withLock { $0 }
            let writer = StubResponseWriter(channel: context.channel)
            requestHead = nil
            requestBody = Data()

            Task {
                do {
                    try await handler(recorded, writer)
                } catch {
                    let message = Data("{\"error\":\"\(error)\"}".utf8)
                    try? await writer.send(status: .internalServerError, body: message)
                }
            }
        }
    }
}
