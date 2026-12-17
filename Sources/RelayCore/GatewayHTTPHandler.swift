import Foundation
import NIOCore
import NIOHTTP1
import os

struct HealthResponse: Codable, Sendable {
    let status: String
    let version: String
}

final class GatewayHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let config: RelayGatewayConfig
    private let clock: any RelayClock
    private let upstreamClient: UpstreamHTTPClient

    private struct ActiveTaskState {
        var task: URLSessionDataTask?
        var finished = false
    }

    private var requestHead: HTTPRequestHead?
    private var requestBody = Data()
    private let activeUpstreamTask = OSAllocatedUnfairLock<ActiveTaskState>(initialState: ActiveTaskState())

    private static let hopByHopHeaders: Set<String> = [
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
    ]

    init(
        config: RelayGatewayConfig,
        clock: any RelayClock,
        upstreamClient: UpstreamHTTPClient
    ) {
        self.config = config
        self.clock = clock
        self.upstreamClient = upstreamClient
    }

    func channelInactive(context: ChannelHandlerContext) {
        let task = activeUpstreamTask.withLock { state -> URLSessionDataTask? in
            let existing = state.task
            state.task = nil
            state.finished = true
            return existing
        }
        task?.cancel()
        context.fireChannelInactive()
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
            handleRequest(head: head, body: body, channel: context.channel)
        }
    }

    private func handleRequest(head: HTTPRequestHead, body: Data, channel: any Channel) {
        let path = Self.extractPath(from: head.uri)

        if head.method == .GET && path == "/health" {
            let payload = HealthResponse(status: "ok", version: config.version)
            let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"status\":\"ok\"}".utf8)
            Self.writeSimpleResponse(
                channel: channel,
                status: .ok,
                contentType: "application/json",
                body: data,
                keepAlive: head.isKeepAlive
            )
            return
        }

        if let expectedToken = config.localBearerToken, !expectedToken.isEmpty {
            guard Self.isAuthorized(headers: head.headers, expectedToken: expectedToken) else {
                Self.writeJSONError(
                    channel: channel,
                    status: .unauthorized,
                    message: "Unauthorized",
                    keepAlive: head.isKeepAlive
                )
                return
            }
        }

        if head.method == .POST && path == "/v1/chat/completions" {
            forwardToOpenAI(head: head, body: body, channel: channel)
            return
        }

        Self.writeJSONError(
            channel: channel,
            status: .notFound,
            message: "Not found",
            keepAlive: head.isKeepAlive
        )
    }

    private func forwardToOpenAI(head: HTTPRequestHead, body: Data, channel: any Channel) {
        guard let upstream = config.openAIUpstream else {
            Self.writeJSONError(
                channel: channel,
                status: .serviceUnavailable,
                message: "No OpenAI upstream configured",
                keepAlive: head.isKeepAlive
            )
            return
        }

        guard let targetURL = Self.resolveUpstreamURL(baseURL: upstream.baseURL, uri: head.uri) else {
            Self.writeJSONError(
                channel: channel,
                status: .badGateway,
                message: "Invalid upstream URL",
                keepAlive: head.isKeepAlive
            )
            return
        }

        var upstreamRequest = URLRequest(url: targetURL)
        upstreamRequest.httpMethod = head.method.rawValue
        upstreamRequest.httpBody = body

        for (name, value) in head.headers {
            let lower = name.lowercased()
            if Self.hopByHopHeaders.contains(lower)
                || lower == "host"
                || lower == "content-length"
                || lower == "authorization"
                || lower == "accept-encoding"
            {
                continue
            }
            upstreamRequest.addValue(value, forHTTPHeaderField: name)
        }
        upstreamRequest.setValue("Bearer \(upstream.apiKey)", forHTTPHeaderField: "Authorization")

        let keepAlive = head.isKeepAlive
        let headWritten = OSAllocatedUnfairLock<Bool>(initialState: false)
        let activeTaskBox = self.activeUpstreamTask
        activeTaskBox.withLock { state in
            state.task = nil
            state.finished = false
        }

        let task = upstreamClient.stream(
            request: upstreamRequest,
            onHead: { httpResponse in
                headWritten.withLock { $0 = true }
                let status = HTTPResponseStatus(statusCode: httpResponse.statusCode)
                var responseHeaders = HTTPHeaders()
                let hasContentEncoding = httpResponse.allHeaderFields.keys.contains {
                    String(describing: $0).caseInsensitiveCompare("Content-Encoding") == .orderedSame
                }
                for (rawKey, rawValue) in httpResponse.allHeaderFields {
                    let key = String(describing: rawKey)
                    let lower = key.lowercased()
                    if Self.hopByHopHeaders.contains(lower) || lower == "content-encoding" {
                        continue
                    }
                    if hasContentEncoding && lower == "content-length" {
                        continue
                    }
                    responseHeaders.add(name: key, value: String(describing: rawValue))
                }
                responseHeaders.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")

                let responseHead = HTTPResponseHead(
                    version: .http1_1,
                    status: status,
                    headers: responseHeaders
                )
                channel.eventLoop.execute {
                    channel.writeAndFlush(HTTPServerResponsePart.head(responseHead), promise: nil)
                }
            },
            onChunk: { chunk in
                channel.eventLoop.execute {
                    var buffer = channel.allocator.buffer(capacity: chunk.count)
                    buffer.writeBytes(chunk)
                    channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
                }
            },
            onComplete: { error in
                activeTaskBox.withLock { state in
                    state.task = nil
                    state.finished = true
                }
                channel.eventLoop.execute {
                    let alreadySentHead = headWritten.withLock { $0 }
                    if let error {
                        if !alreadySentHead {
                            Self.writeJSONError(
                                channel: channel,
                                status: .badGateway,
                                message: "Upstream request failed: \(error.localizedDescription)",
                                keepAlive: keepAlive
                            )
                        } else {
                            channel.close(promise: nil)
                        }
                        return
                    }

                    Self.finishResponse(channel: channel, keepAlive: keepAlive)
                }
            }
        )

        activeTaskBox.withLock { state in
            if !state.finished {
                state.task = task
            }
        }
    }

    static func resolveUpstreamURL(baseURL: URL, uri: String) -> URL? {
        var baseString = baseURL.absoluteString
        while baseString.hasSuffix("/") {
            baseString.removeLast()
        }
        var normalizedURI = uri.hasPrefix("/") ? uri : "/\(uri)"
        if baseString.hasSuffix("/v1") && normalizedURI.hasPrefix("/v1/") {
            normalizedURI = String(normalizedURI.dropFirst(3))
        }
        return URL(string: baseString + normalizedURI)
    }

    static func isAuthorized(headers: HTTPHeaders, expectedToken: String) -> Bool {
        guard let authHeader = headers.first(name: "Authorization") else {
            return false
        }
        let parts = authHeader.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else {
            return false
        }
        return constantTimeEqual(String(parts[1]), expectedToken)
    }

    private static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    static func extractPath(from uri: String) -> String {
        if let queryIndex = uri.firstIndex(of: "?") {
            return String(uri[..<queryIndex])
        }
        return uri
    }

    static func writeJSONError(
        channel: any Channel,
        status: HTTPResponseStatus,
        message: String,
        keepAlive: Bool
    ) {
        struct ErrorEnvelope: Codable {
            struct Inner: Codable {
                let message: String
                let type: String
            }
            let error: Inner
        }
        let envelope = ErrorEnvelope(error: .init(message: message, type: "relay_error"))
        let data = (try? JSONEncoder().encode(envelope)) ?? Data("{\"error\":{\"message\":\"\(message)\"}}".utf8)
        writeSimpleResponse(
            channel: channel,
            status: status,
            contentType: "application/json",
            body: data,
            keepAlive: keepAlive
        )
    }

    static func writeSimpleResponse(
        channel: any Channel,
        status: HTTPResponseStatus,
        contentType: String,
        body: Data,
        keepAlive: Bool
    ) {
        channel.eventLoop.execute {
            var headers = HTTPHeaders()
            headers.add(name: "Content-Type", value: contentType)
            headers.add(name: "Content-Length", value: "\(body.count)")
            headers.add(name: "Connection", value: keepAlive ? "keep-alive" : "close")

            let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
            channel.write(HTTPServerResponsePart.head(head), promise: nil)

            if !body.isEmpty {
                var buffer = channel.allocator.buffer(capacity: body.count)
                buffer.writeBytes(body)
                channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            }

            finishResponse(channel: channel, keepAlive: keepAlive)
        }
    }

    private static func finishResponse(channel: any Channel, keepAlive: Bool) {
        let future = channel.writeAndFlush(HTTPServerResponsePart.end(nil))
        if !keepAlive {
            future.whenComplete { _ in
                channel.close(promise: nil)
            }
        }
    }
}
