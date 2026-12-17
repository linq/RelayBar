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
    private let observabilityHub: RelayObservabilityHub

    private struct ActiveRequest {
        var task: URLSessionDataTask?
        let observer: ChatCompletionsMetricsObserver
    }

    private var requestHead: HTTPRequestHead?
    private var requestBody = Data()
    private let activeRequests = OSAllocatedUnfairLock<[String: ActiveRequest]>(initialState: [:])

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
        upstreamClient: UpstreamHTTPClient,
        observabilityHub: RelayObservabilityHub
    ) {
        self.config = config
        self.clock = clock
        self.upstreamClient = upstreamClient
        self.observabilityHub = observabilityHub
    }

    func channelInactive(context: ChannelHandlerContext) {
        let remaining = activeRequests.withLock { requests -> [ActiveRequest] in
            let values = Array(requests.values)
            requests.removeAll()
            return values
        }
        let now = clock.now
        let secrets = configuredSecrets()
        for active in remaining {
            active.task?.cancel()
            if let record = active.observer.finalizeIfNeeded(
                completedAt: now,
                fallbackStatusCode: nil,
                explicitErrorMessage: "Client disconnected",
                knownSecrets: secrets
            ) {
                observabilityHub.completeRequest(record)
            }
        }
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

        if head.method == .GET && path == "/relay/status" {
            let snapshot = observabilityHub.statusSnapshot()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = (try? encoder.encode(snapshot)) ?? Data("{}".utf8)
            Self.writeSimpleResponse(
                channel: channel,
                status: .ok,
                contentType: "application/json",
                body: data,
                keepAlive: head.isKeepAlive
            )
            return
        }

        if head.method == .POST && path == "/v1/chat/completions" {
            forwardToOpenAI(head: head, body: body, path: path, channel: channel)
            return
        }

        Self.writeJSONError(
            channel: channel,
            status: .notFound,
            message: "Not found",
            keepAlive: head.isKeepAlive
        )
    }

    private func forwardToOpenAI(head: HTTPRequestHead, body: Data, path: String, channel: any Channel) {
        let inspected = ChatCompletionsRequestInspector.inspectAndPrepare(body: body)
        let requestID = UUID().uuidString
        let startedAt = clock.now

        guard let upstream = config.openAIUpstream else {
            recordGatewayError(
                requestID: requestID,
                startedAt: startedAt,
                inspected: inspected,
                path: path,
                accountID: "unconfigured",
                statusCode: 503,
                message: "No OpenAI upstream configured"
            )
            Self.writeJSONError(
                channel: channel,
                status: .serviceUnavailable,
                message: "No OpenAI upstream configured",
                keepAlive: head.isKeepAlive
            )
            return
        }

        guard let targetURL = Self.resolveUpstreamURL(baseURL: upstream.baseURL, uri: head.uri) else {
            recordGatewayError(
                requestID: requestID,
                startedAt: startedAt,
                inspected: inspected,
                path: path,
                accountID: upstream.accountID,
                statusCode: 502,
                message: "Invalid upstream URL"
            )
            Self.writeJSONError(
                channel: channel,
                status: .badGateway,
                message: "Invalid upstream URL",
                keepAlive: head.isKeepAlive
            )
            return
        }

        let inFlight = InFlightRequestSnapshot(
            id: requestID,
            startedAt: startedAt,
            protocolKind: .openAIChatCompletions,
            transport: .http,
            isStreaming: inspected.isStreaming,
            route: path,
            upstreamType: .openAI,
            accountID: upstream.accountID,
            requestedModel: inspected.model
        )
        let observer = ChatCompletionsMetricsObserver(metadata: inFlight)
        observabilityHub.beginRequest(inFlight)

        var upstreamRequest = URLRequest(url: targetURL)
        upstreamRequest.httpMethod = head.method.rawValue
        upstreamRequest.httpBody = inspected.forwardedBody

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
        let activeRequestsBox = self.activeRequests
        let clock = self.clock
        let observabilityHub = self.observabilityHub
        let knownSecrets = configuredSecrets()

        activeRequestsBox.withLock { requests in
            requests[requestID] = ActiveRequest(task: nil, observer: observer)
        }

        let task = upstreamClient.stream(
            request: upstreamRequest,
            onHead: { httpResponse in
                observer.recordHead(
                    statusCode: httpResponse.statusCode,
                    contentType: httpResponse.value(forHTTPHeaderField: "Content-Type")
                )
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
                observer.consumeChunk(chunk, at: clock.now)
                channel.eventLoop.execute {
                    var buffer = channel.allocator.buffer(capacity: chunk.count)
                    buffer.writeBytes(chunk)
                    channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
                }
            },
            onComplete: { error in
                activeRequestsBox.withLock { requests in
                    _ = requests.removeValue(forKey: requestID)
                }

                let completedAt = clock.now
                let errorStatus: HTTPResponseStatus? = {
                    guard let error else { return nil }
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        return .gatewayTimeout
                    }
                    return .badGateway
                }()

                if let record = observer.finalizeIfNeeded(
                    completedAt: completedAt,
                    fallbackStatusCode: errorStatus.map { Int($0.code) },
                    transportError: error,
                    knownSecrets: knownSecrets
                ) {
                    observabilityHub.completeRequest(record)
                }

                channel.eventLoop.execute {
                    let alreadySentHead = headWritten.withLock { $0 }
                    if let error {
                        if !alreadySentHead {
                            Self.writeJSONError(
                                channel: channel,
                                status: errorStatus ?? .badGateway,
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

        activeRequestsBox.withLock { requests in
            if var active = requests[requestID] {
                active.task = task
                requests[requestID] = active
            }
        }
    }

    private func recordGatewayError(
        requestID: String,
        startedAt: Date,
        inspected: InspectedChatRequest,
        path: String,
        accountID: String,
        statusCode: Int,
        message: String
    ) {
        let sanitized = ErrorSummarySanitizer.sanitize(message, knownSecrets: configuredSecrets())
        let record = RequestMetricRecord(
            id: requestID,
            createdAt: startedAt,
            protocolKind: .openAIChatCompletions,
            transport: .http,
            isStreaming: inspected.isStreaming,
            route: path,
            upstreamType: .openAI,
            accountID: accountID,
            requestedModel: inspected.model,
            mappedModel: inspected.model,
            statusCode: statusCode,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil,
            ttftMs: nil,
            durationMs: max(0, clock.now.timeIntervalSince(startedAt) * 1000.0),
            tokensPerSecond: nil,
            tokensPerSecondBasis: nil,
            errorSummary: sanitized
        )
        observabilityHub.completeRequest(record)
    }

    private func configuredSecrets() -> [String] {
        var secrets: [String] = []
        if let upstreamKey = config.openAIUpstream?.apiKey, !upstreamKey.isEmpty {
            secrets.append(upstreamKey)
        }
        if let localToken = config.localBearerToken, !localToken.isEmpty {
            secrets.append(localToken)
        }
        return secrets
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
