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
    private let router: RelayRouter
    private let clock: any RelayClock
    private let upstreamClientPool: UpstreamHTTPClientPool
    private let observabilityHub: RelayObservabilityHub

    private struct ActiveRequest {
        var task: URLSessionDataTask?
        let observer: RequestMetricsObserver?
    }

    private struct GatewayErrorMetric {
        let requestID: String
        let startedAt: Date
        let protocolKind: RelayProtocol
        let isStreaming: Bool
        let route: String
        let upstreamType: UpstreamType
        let accountID: String
        let requestedModel: String?
        let mappedModel: String?
        let statusCode: Int
        let message: String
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
        upstreamClientPool: UpstreamHTTPClientPool,
        observabilityHub: RelayObservabilityHub
    ) {
        self.config = config
        self.router = RelayRouter(config: config)
        self.clock = clock
        self.upstreamClientPool = upstreamClientPool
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
            if let record = active.observer?.finalizeIfNeeded(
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
        let endpoint = router.classifyEndpoint(method: head.method, uri: head.uri)

        if case .health = endpoint {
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

        if config.localAuthEnabled {
            let allowAPIKeyHeader = router.isAnthropicEndpoint(uri: head.uri)
            guard let expectedToken = config.localBearerToken,
                  !expectedToken.isEmpty,
                  Self.isAuthorized(
                      headers: head.headers,
                      expectedToken: expectedToken,
                      allowAPIKeyHeader: allowAPIKeyHeader
                  )
            else {
                Self.writeJSONError(
                    channel: channel,
                    status: .unauthorized,
                    type: "unauthorized",
                    message: "Unauthorized",
                    keepAlive: head.isKeepAlive
                )
                return
            }
        }

        switch endpoint {
        case .health:
            break

        case .status:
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

        case .models(let upstreamFilter):
            let list = router.buildModelsList(
                upstreamFilter: upstreamFilter,
                createdTimestamp: Int(clock.now.timeIntervalSince1970)
            )
            let data = (try? JSONEncoder().encode(list)) ?? Data("{\"object\":\"list\",\"data\":[]}".utf8)
            Self.writeSimpleResponse(
                channel: channel,
                status: .ok,
                contentType: "application/json",
                body: data,
                keepAlive: head.isKeepAlive
            )

        case .inference(let protocolKind, let isCountTokens):
            forwardInference(
                head: head,
                body: body,
                protocolKind: protocolKind,
                isCountTokens: isCountTokens,
                channel: channel
            )

        case .notFound:
            Self.writeJSONError(
                channel: channel,
                status: .notFound,
                message: "Not found",
                keepAlive: head.isKeepAlive
            )
        }
    }

    private func forwardInference(
        head: HTTPRequestHead,
        body: Data,
        protocolKind: RelayProtocol,
        isCountTokens: Bool,
        channel: any Channel
    ) {
        let inspected = RequestBodyInspector.inspect(body: body)
        let requestID = UUID().uuidString
        let startedAt = clock.now

        let resolution = router.resolveInference(
            uri: head.uri,
            protocolKind: protocolKind,
            isCountTokens: isCountTokens,
            requestedModel: inspected.model
        )

        let target: ResolvedUpstreamTarget
        switch resolution {
        case .protocolMismatch(let message, let upstreamType, let proto, let routeLabel):
            if !isCountTokens {
                recordGatewayError(
                    GatewayErrorMetric(
                        requestID: requestID,
                        startedAt: startedAt,
                        protocolKind: proto,
                        isStreaming: inspected.isStreaming,
                        route: routeLabel,
                        upstreamType: upstreamType,
                        accountID: "protocol_mismatch",
                        requestedModel: inspected.model,
                        mappedModel: inspected.model,
                        statusCode: 400,
                        message: message
                    )
                )
            }
            Self.writeJSONError(
                channel: channel,
                status: .badRequest,
                type: "protocol_mismatch",
                message: message,
                keepAlive: head.isKeepAlive
            )
            return

        case .unconfigured(let message, let upstreamType, let proto, let routeLabel):
            if !isCountTokens {
                recordGatewayError(
                    GatewayErrorMetric(
                        requestID: requestID,
                        startedAt: startedAt,
                        protocolKind: proto,
                        isStreaming: inspected.isStreaming,
                        route: routeLabel,
                        upstreamType: upstreamType,
                        accountID: "unconfigured",
                        requestedModel: inspected.model,
                        mappedModel: inspected.model,
                        statusCode: 503,
                        message: message
                    )
                )
            }
            Self.writeJSONError(
                channel: channel,
                status: .serviceUnavailable,
                message: message,
                keepAlive: head.isKeepAlive
            )
            return

        case .target(let resolved):
            target = resolved
        }

        let forwardedBody = RequestBodyInspector.prepareForwardedBody(
            body: body,
            protocolKind: target.protocolKind,
            isCountTokens: target.isCountTokens,
            rewrittenModel: target.rewrittenModel
        )

        guard let targetURL = Self.resolveUpstreamURL(baseURL: target.baseURL, uri: target.forwardedURI) else {
            if !target.isCountTokens {
                recordGatewayError(
                    GatewayErrorMetric(
                        requestID: requestID,
                        startedAt: startedAt,
                        protocolKind: target.protocolKind,
                        isStreaming: inspected.isStreaming,
                        route: target.routeLabel,
                        upstreamType: target.upstreamType,
                        accountID: target.accountID,
                        requestedModel: inspected.model,
                        mappedModel: target.rewrittenModel ?? inspected.model,
                        statusCode: 502,
                        message: "Invalid upstream URL"
                    )
                )
            }
            Self.writeJSONError(
                channel: channel,
                status: .badGateway,
                message: "Invalid upstream URL",
                keepAlive: head.isKeepAlive
            )
            return
        }

        let observer: RequestMetricsObserver?
        if target.isCountTokens {
            observer = nil
        } else {
            let inFlight = InFlightRequestSnapshot(
                id: requestID,
                startedAt: startedAt,
                protocolKind: target.protocolKind,
                transport: .http,
                isStreaming: inspected.isStreaming,
                route: target.routeLabel,
                upstreamType: target.upstreamType,
                accountID: target.accountID,
                requestedModel: inspected.model
            )
            observer = RequestMetricsObserver(
                metadata: inFlight,
                initialMappedModel: target.rewrittenModel
            )
            observabilityHub.beginRequest(inFlight)
        }

        var upstreamRequest = URLRequest(url: targetURL)
        upstreamRequest.httpMethod = head.method.rawValue
        upstreamRequest.httpBody = forwardedBody

        for (name, value) in head.headers {
            let lower = name.lowercased()
            if Self.hopByHopHeaders.contains(lower)
                || lower == "host"
                || lower == "content-length"
                || lower == "authorization"
                || lower == "x-api-key"
                || lower == "accept-encoding"
            {
                continue
            }
            upstreamRequest.addValue(value, forHTTPHeaderField: name)
        }

        switch target.auth {
        case .bearer(let token):
            upstreamRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        case .anthropicAPIKey(let apiKey):
            upstreamRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        let keepAlive = head.isKeepAlive
        let headWritten = OSAllocatedUnfairLock<Bool>(initialState: false)
        let activeRequestsBox = self.activeRequests
        let clock = self.clock
        let observabilityHub = self.observabilityHub
        let knownSecrets = configuredSecrets()
        let upstreamClient = upstreamClientPool.client(for: target.proxyMode)

        activeRequestsBox.withLock { requests in
            requests[requestID] = ActiveRequest(task: nil, observer: observer)
        }

        let task = upstreamClient.stream(
            request: upstreamRequest,
            onHead: { httpResponse in
                observer?.recordHead(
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
                observer?.consumeChunk(chunk, at: clock.now)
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

                if let record = observer?.finalizeIfNeeded(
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

    private func recordGatewayError(_ error: GatewayErrorMetric) {
        let sanitized = ErrorSummarySanitizer.sanitize(error.message, knownSecrets: configuredSecrets())
        let record = RequestMetricRecord(
            id: error.requestID,
            createdAt: error.startedAt,
            protocolKind: error.protocolKind,
            transport: .http,
            isStreaming: error.isStreaming,
            route: error.route,
            upstreamType: error.upstreamType,
            accountID: error.accountID,
            requestedModel: error.requestedModel,
            mappedModel: error.mappedModel,
            statusCode: error.statusCode,
            inputTokens: nil,
            outputTokens: nil,
            cachedTokens: nil,
            ttftMs: nil,
            durationMs: max(0, clock.now.timeIntervalSince(error.startedAt) * 1000.0),
            tokensPerSecond: nil,
            tokensPerSecondBasis: nil,
            errorSummary: sanitized
        )
        observabilityHub.completeRequest(record)
    }

    private func configuredSecrets() -> [String] {
        var secrets = config.credentials.allSecrets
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

    static func isAuthorized(
        headers: HTTPHeaders,
        expectedToken: String,
        allowAPIKeyHeader: Bool = false
    ) -> Bool {
        if let authHeader = headers.first(name: "Authorization") {
            let parts = authHeader.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame {
                return constantTimeEqual(String(parts[1]), expectedToken)
            }
        }
        if allowAPIKeyHeader, let apiKey = headers.first(name: "x-api-key") {
            return constantTimeEqual(apiKey, expectedToken)
        }
        return false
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

    static func writeJSONError(
        channel: any Channel,
        status: HTTPResponseStatus,
        type: String = "relay_error",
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
        let envelope = ErrorEnvelope(error: .init(message: message, type: type))
        let data = (try? JSONEncoder().encode(envelope)) ?? Data("{\"error\":{\"message\":\"\(message)\",\"type\":\"\(type)\"}}".utf8)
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
