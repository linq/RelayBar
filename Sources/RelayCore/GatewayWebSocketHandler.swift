import Foundation
import NIOCore
import NIOHTTP1
import NIOWebSocket
import os

struct WebSocketUpgradeRejection: Error, Sendable {
    let status: HTTPResponseStatus
    let type: String
    let message: String
    let additionalHeaders: [(String, String)]
    let rawBody: Data?

    init(
        status: HTTPResponseStatus,
        type: String = "relay_error",
        message: String,
        additionalHeaders: [(String, String)] = [],
        rawBody: Data? = nil
    ) {
        self.status = status
        self.type = type
        self.message = message
        self.additionalHeaders = additionalHeaders
        self.rawBody = rawBody
    }
}

struct AcceptedWebSocketUpgrade: Sendable {
    let route: ResolvedUpstreamRoute
    let target: ResolvedUpstreamTarget
    let upstream: UpstreamWebSocketConnection
    let hasExplicitPrefix: Bool
}

final class WebSocketChannelUpgradeBox: @unchecked Sendable {
    private struct State: Sendable {
        var accepted: AcceptedWebSocketUpgrade?
        var rejection: WebSocketUpgradeRejection?
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    func setAccepted(_ accepted: AcceptedWebSocketUpgrade) {
        state.withLock {
            $0.accepted = accepted
            $0.rejection = nil
        }
    }

    func takeAccepted() -> AcceptedWebSocketUpgrade? {
        state.withLock { state in
            let value = state.accepted
            state.accepted = nil
            return value
        }
    }

    func setRejection(_ rejection: WebSocketUpgradeRejection) {
        state.withLock {
            $0.rejection = rejection
            $0.accepted = nil
        }
    }

    func takeRejection() -> WebSocketUpgradeRejection? {
        state.withLock { state in
            let value = state.rejection
            state.rejection = nil
            return value
        }
    }
}

final class WebSocketUpgradeCoordinator: @unchecked Sendable {
    static let maxFrameSize = 16 * 1024 * 1024

    private static let excludedRequestHeaders: Set<String> = [
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
        "host",
        "content-length",
        "authorization",
        "x-api-key",
        "accept-encoding",
        "sec-websocket-key",
        "sec-websocket-version",
        "sec-websocket-extensions",
        "sec-websocket-accept",
    ]

    private static let excludedResponseHeaders: Set<String> = [
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
        "content-length",
        "content-encoding",
        "sec-websocket-accept",
        "sec-websocket-extensions",
    ]

    let configBox: LiveGatewayConfigBox
    let healthRegistry: AccountHealthRegistry
    let quotaRegistry: ChatGPTQuotaRegistry
    let tokenManager: ChatGPTTokenManager
    let clock: any RelayClock
    let upstreamWebSocketPool: UpstreamWebSocketClientPool
    let observabilityHub: RelayObservabilityHub

    init(
        configBox: LiveGatewayConfigBox,
        healthRegistry: AccountHealthRegistry,
        quotaRegistry: ChatGPTQuotaRegistry,
        tokenManager: ChatGPTTokenManager,
        clock: any RelayClock,
        upstreamWebSocketPool: UpstreamWebSocketClientPool,
        observabilityHub: RelayObservabilityHub
    ) {
        self.configBox = configBox
        self.healthRegistry = healthRegistry
        self.quotaRegistry = quotaRegistry
        self.tokenManager = tokenManager
        self.clock = clock
        self.upstreamWebSocketPool = upstreamWebSocketPool
        self.observabilityHub = observabilityHub
    }

    func evaluateUpgrade(head: HTTPRequestHead) async -> Result<(AcceptedWebSocketUpgrade, HTTPHeaders), WebSocketUpgradeRejection>? {
        let currentConfig = configBox.current
        let router = RelayRouter(config: currentConfig, healthRegistry: healthRegistry)

        // Check local auth before touching routing so unauthorized callers always get 401.
        if currentConfig.localAuthEnabled {
            let allowAPIKeyHeader = router.isAnthropicEndpoint(uri: head.uri)
            guard let expectedToken = currentConfig.localBearerToken,
                  !expectedToken.isEmpty,
                  GatewayHTTPHandler.isAuthorized(
                      headers: head.headers,
                      expectedToken: expectedToken,
                      allowAPIKeyHeader: allowAPIKeyHeader
                  )
            else {
                return .failure(
                    WebSocketUpgradeRejection(
                        status: .unauthorized,
                        type: "unauthorized",
                        message: "Unauthorized"
                    )
                )
            }
        }

        // Only OpenAI Responses paths (root /v1/responses and explicit prefixes) accept WebSocket upgrade.
        guard head.method == .GET, router.isResponsesWebSocketPath(uri: head.uri) else {
            return nil
        }

        let startedAt = clock.now
        let queryModel = RelayRouter.queryParameter("model", in: head.uri)
        let hasExplicitPrefix = router.hasExplicitPrefix(uri: head.uri)
        let resolution = router.resolveInference(
            uri: head.uri,
            protocolKind: .openAIResponses,
            isCountTokens: false,
            requestedModel: queryModel,
            at: startedAt
        )

        let route: ResolvedUpstreamRoute
        switch resolution {
        case .protocolMismatch(let message, let upstreamType, let proto, let routeLabel):
            recordHandshakeError(
                startedAt: startedAt,
                protocolKind: proto,
                route: routeLabel,
                upstreamType: upstreamType,
                accountID: "protocol_mismatch",
                requestedModel: queryModel,
                mappedModel: queryModel,
                statusCode: 400,
                message: message
            )
            return .failure(
                WebSocketUpgradeRejection(
                    status: .badRequest,
                    type: "protocol_mismatch",
                    message: message
                )
            )

        case .unconfigured(let message, let upstreamType, let proto, let routeLabel):
            recordHandshakeError(
                startedAt: startedAt,
                protocolKind: proto,
                route: routeLabel,
                upstreamType: upstreamType,
                accountID: "unconfigured",
                requestedModel: queryModel,
                mappedModel: queryModel,
                statusCode: 503,
                message: message
            )
            return .failure(
                WebSocketUpgradeRejection(
                    status: .serviceUnavailable,
                    message: message
                )
            )

        case .allCoolingDown(
            let upstreamType,
            let proto,
            _,
            let routeLabel,
            let rewrittenModel,
            let earliestCooldownUntil,
            let lastFailure
        ):
            let retryAfterSeconds = max(1, Int(ceil(earliestCooldownUntil.timeIntervalSince(startedAt))))
            let statusCode = lastFailure?.statusCode ?? 429
            let accountID = lastFailure?.accountID ?? "all_cooling_down"
            let fallbackMessage = "All \(upstreamType.rawValue) accounts are cooling down; retry after \(retryAfterSeconds)s"
            let errorSummary = lastFailure.flatMap { failure in
                ErrorSummarySanitizer.buildSummary(
                    statusCode: failure.statusCode,
                    errorBody: failure.body,
                    transportError: nil,
                    knownSecrets: configuredSecrets()
                )
            } ?? fallbackMessage

            recordHandshakeError(
                startedAt: startedAt,
                protocolKind: proto,
                route: routeLabel,
                upstreamType: upstreamType,
                accountID: accountID,
                requestedModel: queryModel,
                mappedModel: rewrittenModel ?? queryModel,
                statusCode: statusCode,
                message: errorSummary
            )
            return .failure(
                WebSocketUpgradeRejection(
                    status: HTTPResponseStatus(statusCode: statusCode),
                    type: "all_accounts_cooling_down",
                    message: fallbackMessage,
                    additionalHeaders: [("Retry-After", "\(retryAfterSeconds)")],
                    rawBody: lastFailure.flatMap { $0.body.isEmpty ? nil : $0.body }
                )
            )

        case .targets(let resolvedRoute):
            route = resolvedRoute
        }

        guard !route.candidates.isEmpty else {
            return .failure(
                WebSocketUpgradeRejection(
                    status: .serviceUnavailable,
                    message: "No healthy upstream account available"
                )
            )
        }

        var lastExhaustedRejection: (accountID: String, statusCode: Int, message: String, rejection: WebSocketUpgradeRejection)?

        for candidateIndex in route.candidates.indices {
            let baseTarget = route.candidates[candidateIndex]
            let attemptNow = clock.now
            if candidateIndex > 0 && healthRegistry.isCoolingDown(
                upstreamType: baseTarget.upstreamType,
                accountID: baseTarget.accountID,
                at: attemptNow
            ) {
                continue
            }

            var currentTarget = baseTarget
            var usedChatGPTAccessToken: String?
            let sessionConfig = upstreamWebSocketPool.sessionConfiguration(for: baseTarget.proxyMode)

            if baseTarget.upstreamType == .chatGPT {
                do {
                    let credential = try await tokenManager.validCredential(
                        for: baseTarget.accountID,
                        sessionConfiguration: sessionConfig
                    )
                    currentTarget = Self.target(baseTarget, with: credential)
                    usedChatGPTAccessToken = credential.accessToken
                } catch {
                    let failedAt = clock.now
                    let errorMessage = "ChatGPT token refresh failed: \(error)"
                    let cooldownUntil = failedAt.addingTimeInterval(FailoverClassifier.defaultCooldownSeconds)
                    let bodyData = Data("{\"error\":{\"type\":\"unauthorized\",\"message\":\"ChatGPT authentication expired and refresh failed\"}}".utf8)
                    healthRegistry.recordCooldown(
                        upstreamType: baseTarget.upstreamType,
                        accountID: baseTarget.accountID,
                        until: cooldownUntil,
                        reason: FailoverReason.unauthorized.rawValue,
                        statusCode: 401,
                        headers: [("Content-Type", "application/json")],
                        body: bodyData,
                        at: failedAt
                    )
                    lastExhaustedRejection = (
                        accountID: baseTarget.accountID,
                        statusCode: 401,
                        message: errorMessage,
                        rejection: WebSocketUpgradeRejection(
                            status: .unauthorized,
                            type: "unauthorized",
                            message: "ChatGPT authentication expired and refresh failed"
                        )
                    )
                    continue
                }
            }

            var hasRefreshedCurrentCandidate = false
            attemptLoop: while true {
                guard let targetURL = Self.resolveWebSocketURL(for: currentTarget) else {
                    let message = "Invalid upstream WebSocket URL"
                    recordHandshakeError(
                        startedAt: startedAt,
                        protocolKind: route.protocolKind,
                        route: route.routeLabel,
                        upstreamType: currentTarget.upstreamType,
                        accountID: currentTarget.accountID,
                        requestedModel: queryModel,
                        mappedModel: route.rewrittenModel ?? queryModel,
                        statusCode: 502,
                        message: message
                    )
                    return .failure(
                        WebSocketUpgradeRejection(
                            status: .badGateway,
                            message: message
                        )
                    )
                }

                let upstreamRequest = Self.buildUpstreamWebSocketRequest(
                    head: head,
                    target: currentTarget,
                    targetURL: targetURL
                )
                let wsClient = upstreamWebSocketPool.client(for: currentTarget.proxyMode)

                do {
                    let connection = try await wsClient.connect(request: upstreamRequest)
                    healthRegistry.recordSuccess(upstreamType: currentTarget.upstreamType, accountID: currentTarget.accountID)
                    if currentTarget.upstreamType == .chatGPT {
                        let quotaUpdate = ChatGPTQuotaParser.parseResponseHeaders(connection.responseHeaders, now: clock.now)
                        quotaRegistry.applyUpdate(
                            accountID: currentTarget.accountID,
                            update: quotaUpdate,
                            source: .responseHeaders,
                            refreshedAt: clock.now,
                            markActive: true
                        )
                    }
                    let responseHeaders = Self.filterUpgradeResponseHeaders(connection.responseHeaders)
                    let accepted = AcceptedWebSocketUpgrade(
                        route: route,
                        target: currentTarget,
                        upstream: connection,
                        hasExplicitPrefix: hasExplicitPrefix
                    )
                    return .success((accepted, responseHeaders))
                } catch let failure as UpstreamWebSocketHandshakeFailure {
                    let completedAt = clock.now
                    if currentTarget.upstreamType == .chatGPT {
                        let quotaUpdate = ChatGPTQuotaParser.parseResponseHeaders(failure.headers, now: completedAt)
                        quotaRegistry.applyUpdate(
                            accountID: currentTarget.accountID,
                            update: quotaUpdate,
                            source: .responseHeaders,
                            refreshedAt: completedAt,
                            markActive: false
                        )
                    }

                    if currentTarget.upstreamType == .chatGPT,
                       failure.statusCode == 401,
                       !hasRefreshedCurrentCandidate,
                       let failedToken = usedChatGPTAccessToken
                    {
                        do {
                            let refreshed = try await tokenManager.refreshAfterUnauthorized(
                                for: currentTarget.accountID,
                                failedAccessToken: failedToken,
                                sessionConfiguration: sessionConfig
                            )
                            currentTarget = Self.target(baseTarget, with: refreshed)
                            usedChatGPTAccessToken = refreshed.accessToken
                            hasRefreshedCurrentCandidate = true
                            continue attemptLoop
                        } catch {
                            // Refresh failed; fall through to cooldown & next same-provider candidate.
                        }
                    }

                    if let statusCode = failure.statusCode {
                        let decision = FailoverClassifier.classify(
                            statusCode: statusCode,
                            headers: failure.headers,
                            body: Data(),
                            now: completedAt
                        )
                        let filteredHeaders = Self.filterUpgradeResponseHeaders(failure.headers).map { ($0.name, $0.value) }
                        let message = "Upstream WebSocket handshake rejected with HTTP \(statusCode)"

                        if case .failover(let reason, let cooldownUntil) = decision {
                            healthRegistry.recordCooldown(
                                upstreamType: currentTarget.upstreamType,
                                accountID: currentTarget.accountID,
                                until: cooldownUntil,
                                reason: reason.rawValue,
                                statusCode: statusCode,
                                headers: failure.headers,
                                body: Data(),
                                at: completedAt
                            )
                            var rejectionHeaders = filteredHeaders
                            if !rejectionHeaders.contains(where: { $0.0.caseInsensitiveCompare("Retry-After") == .orderedSame }) {
                                let retryAfterSeconds = max(1, Int(ceil(cooldownUntil.timeIntervalSince(completedAt))))
                                rejectionHeaders.append(("Retry-After", "\(retryAfterSeconds)"))
                            }
                            lastExhaustedRejection = (
                                accountID: currentTarget.accountID,
                                statusCode: statusCode,
                                message: message,
                                rejection: WebSocketUpgradeRejection(
                                    status: HTTPResponseStatus(statusCode: statusCode),
                                    message: message,
                                    additionalHeaders: rejectionHeaders
                                )
                            )
                            break attemptLoop
                        }

                        // Non-retryable HTTP rejection (e.g. 400, 404, 500): do NOT fail over.
                        recordHandshakeError(
                            startedAt: startedAt,
                            protocolKind: route.protocolKind,
                            route: route.routeLabel,
                            upstreamType: currentTarget.upstreamType,
                            accountID: currentTarget.accountID,
                            requestedModel: queryModel,
                            mappedModel: route.rewrittenModel ?? queryModel,
                            statusCode: statusCode,
                            message: message
                        )
                        return .failure(
                            WebSocketUpgradeRejection(
                                status: HTTPResponseStatus(statusCode: statusCode),
                                message: message,
                                additionalHeaders: filteredHeaders
                            )
                        )
                    }

                    // Transport failure before HTTP status (timeout, connection refused, etc.).
                    let errorStatus: HTTPResponseStatus = {
                        if let urlError = failure.transportError as? URLError, urlError.code == .timedOut {
                            return .gatewayTimeout
                        }
                        return .badGateway
                    }()
                    let message = failure.transportError.map { "Upstream WebSocket handshake failed: \($0.localizedDescription)" }
                        ?? "Upstream WebSocket handshake failed"
                    recordHandshakeError(
                        startedAt: startedAt,
                        protocolKind: route.protocolKind,
                        route: route.routeLabel,
                        upstreamType: currentTarget.upstreamType,
                        accountID: currentTarget.accountID,
                        requestedModel: queryModel,
                        mappedModel: route.rewrittenModel ?? queryModel,
                        statusCode: Int(errorStatus.code),
                        message: message
                    )
                    return .failure(
                        WebSocketUpgradeRejection(
                            status: errorStatus,
                            message: message
                        )
                    )
                } catch {
                    let message = "Upstream WebSocket handshake failed: \(error.localizedDescription)"
                    recordHandshakeError(
                        startedAt: startedAt,
                        protocolKind: route.protocolKind,
                        route: route.routeLabel,
                        upstreamType: currentTarget.upstreamType,
                        accountID: currentTarget.accountID,
                        requestedModel: queryModel,
                        mappedModel: route.rewrittenModel ?? queryModel,
                        statusCode: 502,
                        message: message
                    )
                    return .failure(
                        WebSocketUpgradeRejection(
                            status: .badGateway,
                            message: message
                        )
                    )
                }
            }
        }

        if let exhausted = lastExhaustedRejection {
            recordHandshakeError(
                startedAt: startedAt,
                protocolKind: route.protocolKind,
                route: route.routeLabel,
                upstreamType: route.upstreamType,
                accountID: exhausted.accountID,
                requestedModel: queryModel,
                mappedModel: route.rewrittenModel ?? queryModel,
                statusCode: exhausted.statusCode,
                message: exhausted.message
            )
            return .failure(exhausted.rejection)
        }

        return .failure(
            WebSocketUpgradeRejection(
                status: .serviceUnavailable,
                message: "No healthy upstream account available"
            )
        )
    }

    private static func target(
        _ base: ResolvedUpstreamTarget,
        with credential: ChatGPTOAuthCredential
    ) -> ResolvedUpstreamTarget {
        ResolvedUpstreamTarget(
            protocolKind: base.protocolKind,
            isCountTokens: base.isCountTokens,
            upstreamType: base.upstreamType,
            accountID: base.accountID,
            chatGPTAccountID: credential.accountID ?? base.chatGPTAccountID,
            baseURL: base.baseURL,
            forwardedURI: base.forwardedURI,
            auth: .bearer(credential.accessToken),
            proxyMode: base.proxyMode,
            routeLabel: base.routeLabel,
            rewrittenModel: base.rewrittenModel
        )
    }

    func configuredSecrets() -> [String] {
        let current = configBox.current
        var secrets = current.credentials.allSecrets
        if let localToken = current.localBearerToken, !localToken.isEmpty {
            secrets.append(localToken)
        }
        return secrets
    }

    private func recordHandshakeError(
        startedAt: Date,
        protocolKind: RelayProtocol,
        route: String,
        upstreamType: UpstreamType,
        accountID: String,
        requestedModel: String?,
        mappedModel: String?,
        statusCode: Int,
        message: String
    ) {
        let sanitized = ErrorSummarySanitizer.sanitize(message, knownSecrets: configuredSecrets())
        let record = RequestMetricRecord(
            id: UUID().uuidString,
            createdAt: startedAt,
            protocolKind: protocolKind,
            transport: .websocket,
            isStreaming: true,
            route: route,
            upstreamType: upstreamType,
            accountID: accountID,
            requestedModel: requestedModel,
            mappedModel: mappedModel,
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

    static func resolveWebSocketURL(for target: ResolvedUpstreamTarget) -> URL? {
        if target.upstreamType == .chatGPT {
            return ChatGPTCodexAdapter.resolveResponsesWebSocketURL(
                baseURL: target.baseURL,
                forwardedURI: target.forwardedURI
            )
        }
        guard let httpURL = GatewayHTTPHandler.resolveUpstreamURL(baseURL: target.baseURL, uri: target.forwardedURI),
              var components = URLComponents(url: httpURL, resolvingAgainstBaseURL: false)
        else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https":
            components.scheme = "wss"
        case "http":
            components.scheme = "ws"
        case "wss", "ws":
            break
        default:
            return nil
        }
        return components.url
    }

    static func buildUpstreamWebSocketRequest(
        head: HTTPRequestHead,
        target: ResolvedUpstreamTarget,
        targetURL: URL
    ) -> URLRequest {
        var request = URLRequest(url: targetURL)
        request.httpMethod = "GET"

        for (name, value) in head.headers {
            let lower = name.lowercased()
            if excludedRequestHeaders.contains(lower) {
                continue
            }
            request.addValue(value, forHTTPHeaderField: name)
        }

        switch target.auth {
        case .bearer(let token):
            if target.upstreamType == .chatGPT {
                ChatGPTCodexAdapter.applyCodexHeaders(
                    to: &request,
                    accessToken: token,
                    accountID: target.chatGPTAccountID,
                    incomingHeaders: head.headers.map { ($0.name, $0.value) }
                )
            } else {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        case .anthropicAPIKey(let apiKey):
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        return request
    }

    static func filterUpgradeResponseHeaders(_ rawHeaders: [(String, String)]) -> HTTPHeaders {
        var headers = HTTPHeaders()
        for (name, value) in rawHeaders {
            let lower = name.lowercased()
            if excludedResponseHeaders.contains(lower) {
                continue
            }
            headers.add(name: name, value: value)
        }
        return headers
    }
}

final class GatewayWebSocketHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private enum OutgoingUpstreamFrame: Sendable {
        case text(String)
        case binary(Data)
    }

    private struct ConnectionState {
        var closed = false
        var activeTurn: RequestMetricsObserver?
    }

    private let accepted: AcceptedWebSocketUpgrade
    private let coordinator: WebSocketUpgradeCoordinator

    private var fragmentedOpcode: WebSocketOpcode?
    private var fragmentedBuffer = Data()
    private let state = OSAllocatedUnfairLock<ConnectionState>(initialState: ConnectionState())
    private var upstreamReadTask: Task<Void, Never>?
    private var upstreamWriteTask: Task<Void, Never>?
    private var outgoingContinuation: AsyncStream<OutgoingUpstreamFrame>.Continuation?
    private var pendingCloseDeadline: Scheduled<Void>?

    init(accepted: AcceptedWebSocketUpgrade, coordinator: WebSocketUpgradeCoordinator) {
        self.accepted = accepted
        self.coordinator = coordinator
    }

    func handlerAdded(context: ChannelHandlerContext) {
        let channel = context.channel
        let upstream = accepted.upstream

        var capturedContinuation: AsyncStream<OutgoingUpstreamFrame>.Continuation!
        let outgoingStream = AsyncStream<OutgoingUpstreamFrame> { continuation in
            capturedContinuation = continuation
        }
        self.outgoingContinuation = capturedContinuation

        upstreamWriteTask = Task { [weak self] in
            for await frame in outgoingStream {
                do {
                    switch frame {
                    case .text(let text):
                        try await upstream.sendText(text)
                    case .binary(let data):
                        try await upstream.sendBinary(data)
                    }
                } catch {
                    guard let self else { return }
                    self.finalizeActiveTurnOnError(
                        fallbackStatusCode: 502,
                        transportError: error,
                        explicitErrorMessage: nil
                    )
                    let shouldClose = self.state.withLock { state -> Bool in
                        if state.closed { return false }
                        state.closed = true
                        return true
                    }
                    if shouldClose {
                        channel.eventLoop.execute {
                            channel.close(promise: nil)
                        }
                    }
                    return
                }
            }
        }

        upstreamReadTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await upstream.receive()
                    switch message {
                    case .string(let text):
                        // Side-channel meter & finalize BEFORE flushing frame to client
                        // so metrics/in-flight state are up to date the instant the client receives the frame.
                        self.observeUpstreamText(text)
                        self.sendTextToClient(text, on: channel)
                    case .data(let data):
                        self.sendBinaryToClient(data, on: channel)
                    @unknown default:
                        break
                    }
                } catch {
                    let peerClose = await upstream.awaitPeerCloseEvent()
                    let alreadyClosed = self.state.withLock { state -> Bool in
                        if state.closed { return true }
                        state.closed = true
                        return false
                    }
                    guard !alreadyClosed else { return }

                    self.outgoingContinuation?.finish()

                    // If a turn was still in flight when upstream dropped/closed mid-turn,
                    // finalize it with 502 error BEFORE closing the client channel.
                    // Never fail over or retry after the WebSocket has been established.
                    let explicitMessage: String? = (peerClose != nil && peerClose?.code != .invalid)
                        ? "Upstream WebSocket closed unexpectedly (code \(peerClose!.code.rawValue))"
                        : nil
                    self.finalizeActiveTurnOnError(
                        fallbackStatusCode: 502,
                        transportError: explicitMessage == nil ? error : nil,
                        explicitErrorMessage: explicitMessage
                    )

                    if let peerClose, peerClose.code != .invalid {
                        self.sendCloseToClient(
                            code: UInt16(peerClose.code.rawValue),
                            reason: peerClose.reason,
                            on: channel
                        )
                    } else {
                        channel.eventLoop.execute {
                            channel.close(promise: nil)
                        }
                    }
                    return
                }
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
                handleClientText(String(decoding: bytes, as: UTF8.self))
            } else {
                fragmentedOpcode = .text
                fragmentedBuffer = Data(bytes)
            }

        case .binary:
            let bytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            if frame.fin {
                outgoingContinuation?.yield(.binary(Data(bytes)))
            } else {
                fragmentedOpcode = .binary
                fragmentedBuffer = Data(bytes)
            }

        case .continuation:
            let bytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            if fragmentedBuffer.count + bytes.count <= WebSocketUpgradeCoordinator.maxFrameSize {
                fragmentedBuffer.append(contentsOf: bytes)
            }
            if frame.fin, let opcode = fragmentedOpcode {
                let payload = fragmentedBuffer
                fragmentedBuffer.removeAll(keepingCapacity: false)
                fragmentedOpcode = nil
                if opcode == .text {
                    handleClientText(String(decoding: payload, as: UTF8.self))
                } else if opcode == .binary {
                    outgoingContinuation?.yield(.binary(payload))
                }
            }

        case .ping:
            let pong = WebSocketFrame(fin: true, opcode: .pong, data: unmasked)
            context.writeAndFlush(wrapOutboundOut(pong), promise: nil)

        case .pong:
            break

        case .connectionClose:
            let closeCodeRaw: UInt16? = unmasked.readInteger(as: UInt16.self)
            let reasonBytes = unmasked.readBytes(length: unmasked.readableBytes) ?? []
            let reasonData = reasonBytes.isEmpty ? nil : Data(reasonBytes)

            let shouldSendReply = state.withLock { state -> Bool in
                if state.closed { return false }
                state.closed = true
                return true
            }

            finalizeActiveTurnOnError(
                fallbackStatusCode: nil,
                transportError: nil,
                explicitErrorMessage: "Client disconnected"
            )

            pendingCloseDeadline?.cancel()
            pendingCloseDeadline = nil
            outgoingContinuation?.finish()
            let urlCloseCode = closeCodeRaw.flatMap { URLSessionWebSocketTask.CloseCode(rawValue: Int($0)) } ?? .normalClosure
            accepted.upstream.close(code: urlCloseCode, reason: reasonData)
            upstreamReadTask?.cancel()
            upstreamWriteTask?.cancel()

            let channel = context.channel
            if shouldSendReply {
                var replyBuffer = channel.allocator.buffer(capacity: 2 + (reasonData?.count ?? 0))
                if let closeCodeRaw {
                    replyBuffer.writeInteger(closeCodeRaw)
                }
                if let reasonData {
                    replyBuffer.writeBytes(reasonData)
                }
                let closeFrame = WebSocketFrame(fin: true, opcode: .connectionClose, data: replyBuffer)
                context.writeAndFlush(wrapOutboundOut(closeFrame)).whenComplete { _ in
                    channel.close(promise: nil)
                }
            } else {
                channel.close(promise: nil)
            }

        default:
            break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        let shouldCancelUpstream = state.withLock { state -> Bool in
            if state.closed { return false }
            state.closed = true
            return true
        }
        finalizeActiveTurnOnError(
            fallbackStatusCode: nil,
            transportError: nil,
            explicitErrorMessage: "Client disconnected"
        )
        pendingCloseDeadline?.cancel()
        pendingCloseDeadline = nil
        outgoingContinuation?.finish()
        outgoingContinuation = nil
        if shouldCancelUpstream {
            accepted.upstream.cancel()
        }
        upstreamReadTask?.cancel()
        upstreamReadTask = nil
        upstreamWriteTask?.cancel()
        upstreamWriteTask = nil
        context.fireChannelInactive()
    }

    private func handleClientText(_ text: String) {
        var outgoingText = text

        if let data = text.data(using: .utf8),
           var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let eventType = json["type"] as? String,
           eventType.lowercased() == "response.create"
        {
            let requestedModel = json["model"] as? String
            var effectiveRoute = accepted.route.routeLabel
            var rewrittenModel = accepted.route.rewrittenModel

            if !accepted.hasExplicitPrefix {
                let router = RelayRouter(
                    config: coordinator.configBox.current,
                    healthRegistry: coordinator.healthRegistry
                )
                if let matched = router.matchModelRule(for: requestedModel),
                   matched.upstreamType == accepted.target.upstreamType
                {
                    effectiveRoute = "rule:\(matched.pattern)"
                    if let alias = matched.targetModel, !alias.isEmpty {
                        rewrittenModel = alias
                    }
                }
            }

            if let rewrittenModel, !rewrittenModel.isEmpty, rewrittenModel != requestedModel {
                json["model"] = rewrittenModel
                if let serialized = try? JSONSerialization.data(withJSONObject: json) {
                    outgoingText = String(decoding: serialized, as: UTF8.self)
                }
            }

            beginTurn(
                requestedModel: requestedModel,
                mappedModel: rewrittenModel,
                routeLabel: effectiveRoute
            )
        }

        outgoingContinuation?.yield(.text(outgoingText))
    }

    private func beginTurn(
        requestedModel: String?,
        mappedModel: String?,
        routeLabel: String
    ) {
        let now = coordinator.clock.now
        let inFlight = InFlightRequestSnapshot(
            id: UUID().uuidString,
            startedAt: now,
            protocolKind: .openAIResponses,
            transport: .websocket,
            isStreaming: true,
            route: routeLabel,
            upstreamType: accepted.target.upstreamType,
            accountID: accepted.target.accountID,
            requestedModel: requestedModel
        )
        let observer = RequestMetricsObserver(
            metadata: inFlight,
            initialMappedModel: mappedModel
        )

        let previous = state.withLock { state -> RequestMetricsObserver? in
            let old = state.activeTurn
            state.activeTurn = observer
            return old
        }

        if let previous,
           let record = previous.finalizeIfNeeded(
               completedAt: now,
               fallbackStatusCode: 200,
               knownSecrets: coordinator.configuredSecrets()
           )
        {
            coordinator.observabilityHub.completeRequest(record)
        }

        coordinator.observabilityHub.beginRequest(inFlight)
    }

    private func observeUpstreamText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return
        }

        let now = coordinator.clock.now
        var observer = state.withLock { $0.activeTurn }

        // If the server initiates a response without a preceding client response.create,
        // start a turn lazily on response.created so it is still metered.
        if observer == nil,
           let eventType = (json["type"] as? String)?.lowercased(),
           eventType == "response.created"
        {
            let responseDict = json["response"] as? [String: Any]
            let model = responseDict?["model"] as? String
            beginTurn(
                requestedModel: model,
                mappedModel: accepted.route.rewrittenModel ?? model,
                routeLabel: accepted.route.routeLabel
            )
            observer = state.withLock { $0.activeTurn }
        }

        guard let activeObserver = observer else { return }
        let outcome = activeObserver.consumeResponsesWebSocketEvent(json, at: now)
        if case .completed(let statusCode, let explicitErrorMessage) = outcome {
            let taken = state.withLock { state -> RequestMetricsObserver? in
                guard state.activeTurn === activeObserver else { return nil }
                state.activeTurn = nil
                return activeObserver
            }
            if let taken,
               let record = taken.finalizeIfNeeded(
                   completedAt: now,
                   fallbackStatusCode: statusCode,
                   explicitErrorMessage: explicitErrorMessage,
                   knownSecrets: coordinator.configuredSecrets()
               )
            {
                coordinator.observabilityHub.completeRequest(record)
            }
        }
    }

    private func finalizeActiveTurnOnError(
        fallbackStatusCode: Int?,
        transportError: (any Error)?,
        explicitErrorMessage: String?
    ) {
        let active = state.withLock { state -> RequestMetricsObserver? in
            let current = state.activeTurn
            state.activeTurn = nil
            return current
        }
        guard let active else { return }
        if let record = active.finalizeIfNeeded(
            completedAt: coordinator.clock.now,
            fallbackStatusCode: fallbackStatusCode,
            transportError: transportError,
            explicitErrorMessage: explicitErrorMessage,
            knownSecrets: coordinator.configuredSecrets()
        ) {
            coordinator.observabilityHub.completeRequest(record)
        }
    }

    private func sendTextToClient(_ text: String, on channel: any Channel) {
        channel.eventLoop.execute {
            var buffer = channel.allocator.buffer(capacity: text.utf8.count)
            buffer.writeString(text)
            let frame = WebSocketFrame(fin: true, opcode: .text, data: buffer)
            channel.writeAndFlush(frame, promise: nil)
        }
    }

    private func sendBinaryToClient(_ data: Data, on channel: any Channel) {
        channel.eventLoop.execute {
            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            let frame = WebSocketFrame(fin: true, opcode: .binary, data: buffer)
            channel.writeAndFlush(frame, promise: nil)
        }
    }

    private func sendCloseToClient(code: UInt16, reason: Data?, on channel: any Channel) {
        channel.eventLoop.execute { [weak self] in
            var buffer = channel.allocator.buffer(capacity: 2 + (reason?.count ?? 0))
            buffer.writeInteger(code)
            if let reason {
                buffer.writeBytes(reason)
            }
            let frame = WebSocketFrame(fin: true, opcode: .connectionClose, data: buffer)
            let handler = self
            channel.writeAndFlush(frame).whenComplete { _ in
                // Allow the peer to complete the RFC 6455 close handshake cleanly;
                // channelRead(.connectionClose) will close immediately on echo,
                // otherwise this fallback closes the socket after 200ms.
                guard let handler else {
                    if channel.isActive {
                        channel.close(promise: nil)
                    }
                    return
                }
                handler.pendingCloseDeadline?.cancel()
                handler.pendingCloseDeadline = channel.eventLoop.scheduleTask(in: .milliseconds(200)) {
                    if channel.isActive {
                        channel.close(promise: nil)
                    }
                }
            }
        }
    }
}
