import Darwin
import Foundation
import NIOCore
import NIOHTTP1
import os

struct HealthResponse: Codable, Sendable {
    let status: String
    let version: String
}

final class GatewayHTTPHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let configBox: LiveGatewayConfigBox
    private let healthRegistry: AccountHealthRegistry
    private let quotaRegistry: ChatGPTQuotaRegistry
    private let tokenManager: ChatGPTTokenManager
    private let clock: any RelayClock
    private let upstreamClientPool: UpstreamHTTPClientPool
    private let observabilityHub: RelayObservabilityHub
    private let webSocketUpgradeBox: WebSocketChannelUpgradeBox?

    private var config: RelayGatewayConfig {
        configBox.current
    }

    private func makeRouter() -> RelayRouter {
        RelayRouter(config: configBox.current, healthRegistry: healthRegistry)
    }

    private static let maxBufferedErrorBodyBytes = 256 * 1024

    private struct ActiveRequest {
        var task: URLSessionDataTask?
        let observer: RequestMetricsObserver?
    }

    private struct AttemptState {
        var upstreamAccepted = false
        var bufferedErrorResponse: HTTPURLResponse?
        var bufferedErrorHeaders: [(String, String)] = []
        var bufferedErrorBody = Data()
    }

    private struct TranslationRuntimeConfig: Sendable {
        let clientRequestedStreaming: Bool
        let includeUsageInStream: Bool
        let fallbackModel: String
    }

    private struct AttemptContext: @unchecked Sendable {
        let requestID: String
        let requestHead: HTTPRequestHead
        let forwardedBody: Data
        let route: ResolvedUpstreamRoute
        let isStreaming: Bool
        let requestedModel: String?
        let translation: TranslationRuntimeConfig?
        let observer: RequestMetricsObserver?
        let channel: any Channel
        let keepAlive: Bool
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
        configBox: LiveGatewayConfigBox,
        healthRegistry: AccountHealthRegistry,
        quotaRegistry: ChatGPTQuotaRegistry,
        tokenManager: ChatGPTTokenManager,
        clock: any RelayClock,
        upstreamClientPool: UpstreamHTTPClientPool,
        observabilityHub: RelayObservabilityHub,
        webSocketUpgradeBox: WebSocketChannelUpgradeBox? = nil
    ) {
        self.configBox = configBox
        self.healthRegistry = healthRegistry
        self.quotaRegistry = quotaRegistry
        self.tokenManager = tokenManager
        self.clock = clock
        self.upstreamClientPool = upstreamClientPool
        self.observabilityHub = observabilityHub
        self.webSocketUpgradeBox = webSocketUpgradeBox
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
        if let rejection = webSocketUpgradeBox?.takeRejection() {
            if let rawBody = rejection.rawBody, !rawBody.isEmpty {
                Self.writeBufferedUpstreamResponse(
                    channel: channel,
                    statusCode: Int(rejection.status.code),
                    headers: rejection.additionalHeaders,
                    body: rawBody,
                    keepAlive: false
                )
            } else {
                Self.writeJSONError(
                    channel: channel,
                    status: rejection.status,
                    type: rejection.type,
                    message: rejection.message,
                    additionalHeaders: rejection.additionalHeaders,
                    keepAlive: false
                )
            }
            return
        }

        let isUpgradeRequest = head.headers.contains(name: "Upgrade")
        let effectiveKeepAlive = isUpgradeRequest ? false : head.isKeepAlive

        let router = makeRouter()
        let currentConfig = router.config
        let endpoint = router.classifyEndpoint(method: head.method, uri: head.uri)

        if case .health = endpoint {
            let payload = HealthResponse(status: "ok", version: currentConfig.version)
            let data = (try? JSONEncoder().encode(payload)) ?? Data("{\"status\":\"ok\"}".utf8)
            Self.writeSimpleResponse(
                channel: channel,
                status: .ok,
                contentType: "application/json",
                body: data,
                keepAlive: effectiveKeepAlive
            )
            return
        }

        if currentConfig.localAuthEnabled {
            let allowAPIKeyHeader = router.isAnthropicEndpoint(uri: head.uri)
            guard let expectedToken = currentConfig.localBearerToken,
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
                    keepAlive: effectiveKeepAlive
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
                keepAlive: effectiveKeepAlive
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
                keepAlive: effectiveKeepAlive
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
                keepAlive: effectiveKeepAlive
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
        let router = makeRouter()

        let resolution = router.resolveInference(
            uri: head.uri,
            protocolKind: protocolKind,
            isCountTokens: isCountTokens,
            requestedModel: inspected.model,
            at: startedAt
        )

        let route: ResolvedUpstreamRoute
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

        case .allCoolingDown(
            let upstreamType,
            let proto,
            let countTokens,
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

            if !countTokens {
                recordGatewayError(
                    GatewayErrorMetric(
                        requestID: requestID,
                        startedAt: startedAt,
                        protocolKind: proto,
                        isStreaming: inspected.isStreaming,
                        route: routeLabel,
                        upstreamType: upstreamType,
                        accountID: accountID,
                        requestedModel: inspected.model,
                        mappedModel: rewrittenModel ?? inspected.model,
                        statusCode: statusCode,
                        message: errorSummary
                    )
                )
            }

            if let lastFailure, !lastFailure.body.isEmpty {
                Self.writeBufferedUpstreamResponse(
                    channel: channel,
                    statusCode: lastFailure.statusCode,
                    headers: lastFailure.headers.map { ($0.name, $0.value) },
                    body: lastFailure.body,
                    keepAlive: head.isKeepAlive,
                    overrideRetryAfterSeconds: retryAfterSeconds
                )
            } else {
                Self.writeJSONError(
                    channel: channel,
                    status: HTTPResponseStatus(statusCode: statusCode),
                    type: "all_accounts_cooling_down",
                    message: fallbackMessage,
                    additionalHeaders: [("Retry-After", "\(retryAfterSeconds)")],
                    keepAlive: head.isKeepAlive
                )
            }
            return

        case .targets(let resolvedRoute):
            route = resolvedRoute
        }

        guard let firstCandidate = route.candidates.first else {
            Self.writeJSONError(
                channel: channel,
                status: .serviceUnavailable,
                message: "No healthy upstream account available",
                keepAlive: head.isKeepAlive
            )
            return
        }

        let forwardedBody: Data
        let parameterOverrideSummary: String?
        let clientIsStreaming: Bool
        let translationConfig: TranslationRuntimeConfig?

        if route.requiresChatToResponsesTranslation {
            do {
                let translated = try ChatCompletionsToResponsesRequestTranslator.translate(
                    body: body,
                    requestedModel: inspected.model,
                    rewrittenModel: route.rewrittenModel,
                    parameterOverrideRules: router.config.parameterOverrideRules
                )
                forwardedBody = translated.responsesBody
                parameterOverrideSummary = translated.parameterOverrideSummary
                clientIsStreaming = translated.clientRequestedStreaming
                translationConfig = TranslationRuntimeConfig(
                    clientRequestedStreaming: translated.clientRequestedStreaming,
                    includeUsageInStream: translated.includeUsageInStream,
                    fallbackModel: translated.effectiveModel
                )
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                if !route.isCountTokens {
                    recordGatewayError(
                        GatewayErrorMetric(
                            requestID: requestID,
                            startedAt: startedAt,
                            protocolKind: route.protocolKind,
                            isStreaming: inspected.isStreaming,
                            route: route.routeLabel,
                            upstreamType: route.upstreamType,
                            accountID: "invalid_request",
                            requestedModel: inspected.model,
                            mappedModel: route.rewrittenModel ?? inspected.model,
                            statusCode: 400,
                            message: message
                        )
                    )
                }
                Self.writeJSONError(
                    channel: channel,
                    status: .badRequest,
                    type: "invalid_request_error",
                    message: message,
                    keepAlive: head.isKeepAlive
                )
                return
            }
        } else {
            let preparedBody = RequestBodyInspector.prepareForwardedBody(
                body: body,
                protocolKind: route.protocolKind,
                isCountTokens: route.isCountTokens,
                upstreamType: route.upstreamType,
                requestedModel: inspected.model,
                rewrittenModel: route.rewrittenModel,
                parameterOverrideRules: router.config.parameterOverrideRules
            )
            forwardedBody = preparedBody.data
            parameterOverrideSummary = preparedBody.parameterOverrideSummary
            clientIsStreaming = inspected.isStreaming
            translationConfig = nil
        }

        let observer: RequestMetricsObserver?
        if route.isCountTokens {
            observer = nil
        } else {
            let inFlight = InFlightRequestSnapshot(
                id: requestID,
                startedAt: startedAt,
                protocolKind: route.protocolKind,
                transport: .http,
                isStreaming: clientIsStreaming,
                route: route.routeLabel,
                upstreamType: route.upstreamType,
                accountID: firstCandidate.accountID,
                requestedModel: inspected.model,
                parameterOverrideSummary: parameterOverrideSummary
            )
            observer = RequestMetricsObserver(
                metadata: inFlight,
                initialMappedModel: route.rewrittenModel
            )
            observabilityHub.beginRequest(inFlight)
        }

        activeRequests.withLock { requests in
            requests[requestID] = ActiveRequest(task: nil, observer: observer)
        }

        let context = AttemptContext(
            requestID: requestID,
            requestHead: head,
            forwardedBody: forwardedBody,
            route: route,
            isStreaming: clientIsStreaming,
            requestedModel: inspected.model,
            translation: translationConfig,
            observer: observer,
            channel: channel,
            keepAlive: head.isKeepAlive
        )

        dispatchAttempt(candidateIndex: 0, context: context)
    }

    private func dispatchAttempt(
        candidateIndex: Int,
        context: AttemptContext,
        hasRefreshedCurrentCandidate: Bool = false,
        refreshedCredential: ChatGPTOAuthCredential? = nil
    ) {
        let isStillActive = activeRequests.withLock { $0[context.requestID] != nil }
        guard isStillActive, context.channel.isActive else { return }

        let baseTarget = context.route.candidates[candidateIndex]
        if candidateIndex > 0 && !hasRefreshedCurrentCandidate {
            context.observer?.updateAccountID(baseTarget.accountID)
            observabilityHub.updateInFlightAccount(requestID: context.requestID, accountID: baseTarget.accountID)
        }

        if baseTarget.upstreamType == .chatGPT {
            if let refreshedCredential {
                let updatedTarget = Self.target(baseTarget, with: refreshedCredential)
                executeStreamAttempt(
                    candidateIndex: candidateIndex,
                    target: updatedTarget,
                    usedChatGPTAccessToken: refreshedCredential.accessToken,
                    hasRefreshedCurrentCandidate: hasRefreshedCurrentCandidate,
                    context: context
                )
                return
            }

            let sessionConfig = upstreamClientPool.sessionConfiguration(for: baseTarget.proxyMode)
            Task { [self] in
                do {
                    let credential = try await tokenManager.validCredential(
                        for: baseTarget.accountID,
                        sessionConfiguration: sessionConfig
                    )
                    let stillActive = activeRequests.withLock { $0[context.requestID] != nil }
                    guard stillActive, context.channel.isActive else { return }
                    let updatedTarget = Self.target(baseTarget, with: credential)
                    executeStreamAttempt(
                        candidateIndex: candidateIndex,
                        target: updatedTarget,
                        usedChatGPTAccessToken: credential.accessToken,
                        hasRefreshedCurrentCandidate: hasRefreshedCurrentCandidate,
                        context: context
                    )
                } catch {
                    let completedAt = clock.now
                    let errorMessage = "ChatGPT token refresh failed: \(error)"
                    let bodyData = Data("{\"error\":{\"type\":\"unauthorized\",\"message\":\"ChatGPT authentication expired and refresh failed\"}}".utf8)
                    healthRegistry.recordCooldown(
                        upstreamType: baseTarget.upstreamType,
                        accountID: baseTarget.accountID,
                        until: completedAt.addingTimeInterval(FailoverClassifier.defaultCooldownSeconds),
                        reason: FailoverReason.unauthorized.rawValue,
                        statusCode: 401,
                        headers: [("Content-Type", "application/json")],
                        body: bodyData,
                        at: completedAt
                    )

                    if let nextIndex = findNextHealthyCandidateIndex(
                        after: candidateIndex,
                        in: context.route.candidates,
                        at: completedAt
                    ) {
                        let stillActive = activeRequests.withLock { $0[context.requestID] != nil }
                        if stillActive && context.channel.isActive {
                            dispatchAttempt(candidateIndex: nextIndex, context: context)
                            return
                        }
                    }

                    activeRequests.withLock { _ = $0.removeValue(forKey: context.requestID) }
                    if let record = context.observer?.finalizeIfNeeded(
                        completedAt: completedAt,
                        fallbackStatusCode: 401,
                        explicitErrorMessage: errorMessage,
                        knownSecrets: configuredSecrets()
                    ) {
                        observabilityHub.completeRequest(record)
                    }
                    Self.writeJSONError(
                        channel: context.channel,
                        status: .unauthorized,
                        type: "unauthorized",
                        message: "ChatGPT authentication expired and refresh failed",
                        keepAlive: context.keepAlive
                    )
                }
            }
            return
        }

        executeStreamAttempt(
            candidateIndex: candidateIndex,
            target: baseTarget,
            usedChatGPTAccessToken: nil,
            hasRefreshedCurrentCandidate: hasRefreshedCurrentCandidate,
            context: context
        )
    }

    private func executeStreamAttempt(
        candidateIndex: Int,
        target: ResolvedUpstreamTarget,
        usedChatGPTAccessToken: String?,
        hasRefreshedCurrentCandidate: Bool,
        context: AttemptContext
    ) {
        let isStillActive = activeRequests.withLock { $0[context.requestID] != nil }
        guard isStillActive, context.channel.isActive else { return }

        guard let targetURL = Self.resolveUpstreamURL(for: target) else {
            activeRequests.withLock { _ = $0.removeValue(forKey: context.requestID) }
            if let record = context.observer?.finalizeIfNeeded(
                completedAt: clock.now,
                fallbackStatusCode: 502,
                explicitErrorMessage: "Invalid upstream URL",
                knownSecrets: configuredSecrets()
            ) {
                observabilityHub.completeRequest(record)
            }
            Self.writeJSONError(
                channel: context.channel,
                status: .badGateway,
                message: "Invalid upstream URL",
                keepAlive: context.keepAlive
            )
            return
        }

        let upstreamRequest = Self.buildUpstreamRequest(
            head: context.requestHead,
            forwardedBody: context.forwardedBody,
            target: target,
            targetURL: targetURL
        )

        let attemptState = OSAllocatedUnfairLock<AttemptState>(initialState: AttemptState())
        let responseTranslator: ResponsesToChatCompletionsTranslator? = context.translation.map { cfg in
            ResponsesToChatCompletionsTranslator(
                clientRequestedStreaming: cfg.clientRequestedStreaming,
                includeUsageInStream: cfg.includeUsageInStream,
                fallbackModel: cfg.fallbackModel,
                now: clock.now
            )
        }
        let upstreamClient = upstreamClientPool.client(for: target.proxyMode)

        let task = upstreamClient.stream(
            request: upstreamRequest,
            onHead: { [self] httpResponse in
                let rawHeaders = Self.extractHeaders(from: httpResponse)
                if target.upstreamType == .chatGPT {
                    let quotaUpdate = ChatGPTQuotaParser.parseResponseHeaders(rawHeaders, now: clock.now)
                    quotaRegistry.applyUpdate(
                        accountID: target.accountID,
                        update: quotaUpdate,
                        source: .responseHeaders,
                        refreshedAt: clock.now,
                        markActive: httpResponse.statusCode < 400
                    )
                }
                if httpResponse.statusCode < 400 {
                    attemptState.withLock { $0.upstreamAccepted = true }
                    healthRegistry.recordSuccess(upstreamType: target.upstreamType, accountID: target.accountID)

                    if let responseTranslator {
                        responseTranslator.configureUpstreamContentType(
                            httpResponse.value(forHTTPHeaderField: "Content-Type")
                        )
                        if context.isStreaming {
                            context.observer?.recordHead(
                                statusCode: httpResponse.statusCode,
                                contentType: "text/event-stream"
                            )
                            var responseHeaders = HTTPHeaders()
                            for (key, value) in rawHeaders {
                                let lower = key.lowercased()
                                if Self.hopByHopHeaders.contains(lower)
                                    || lower == "content-encoding"
                                    || lower == "content-length"
                                    || lower == "content-type"
                                    || lower == "cache-control"
                                {
                                    continue
                                }
                                responseHeaders.add(name: key, value: value)
                            }
                            responseHeaders.replaceOrAdd(
                                name: "Content-Type",
                                value: "text/event-stream; charset=utf-8"
                            )
                            responseHeaders.replaceOrAdd(name: "Cache-Control", value: "no-cache")
                            responseHeaders.replaceOrAdd(
                                name: "Connection",
                                value: context.keepAlive ? "keep-alive" : "close"
                            )

                            let responseHead = HTTPResponseHead(
                                version: .http1_1,
                                status: HTTPResponseStatus(statusCode: httpResponse.statusCode),
                                headers: responseHeaders
                            )
                            context.channel.eventLoop.execute {
                                context.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead), promise: nil)
                            }
                        }
                        // For non-streaming translated responses, defer writing the HTTP head until
                        // upstream SSE finishes so response.failed can still return a non-200 error.
                        return
                    }

                    context.observer?.recordHead(
                        statusCode: httpResponse.statusCode,
                        contentType: httpResponse.value(forHTTPHeaderField: "Content-Type")
                    )

                    let status = HTTPResponseStatus(statusCode: httpResponse.statusCode)
                    var responseHeaders = HTTPHeaders()
                    let canHaveBody = (httpResponse.statusCode != 204 && httpResponse.statusCode != 304)
                    for (key, value) in rawHeaders {
                        let lower = key.lowercased()
                        if Self.hopByHopHeaders.contains(lower) || lower == "content-encoding" {
                            continue
                        }
                        // Streamed upstream bodies are framed by NIO (chunked) so the client does not
                        // treat the response as finished before onComplete records final metrics.
                        if canHaveBody && lower == "content-length" {
                            continue
                        }
                        responseHeaders.add(name: key, value: value)
                    }
                    responseHeaders.replaceOrAdd(
                        name: "Connection",
                        value: context.keepAlive ? "keep-alive" : "close"
                    )

                    let responseHead = HTTPResponseHead(
                        version: .http1_1,
                        status: status,
                        headers: responseHeaders
                    )
                    context.channel.eventLoop.execute {
                        context.channel.writeAndFlush(HTTPServerResponsePart.head(responseHead), promise: nil)
                    }
                } else {
                    // Hold back 4xx/5xx responses before first byte so retryable failures
                    // can refresh tokens or cool down this account and seamlessly fail over.
                    attemptState.withLock { state in
                        state.bufferedErrorResponse = httpResponse
                        state.bufferedErrorHeaders = rawHeaders
                        state.bufferedErrorBody = Data()
                    }
                }
            },
            onChunk: { [self] chunk in
                let isAccepted = attemptState.withLock { state -> Bool in
                    if state.upstreamAccepted {
                        return true
                    }
                    let remaining = Self.maxBufferedErrorBodyBytes - state.bufferedErrorBody.count
                    if remaining > 0 {
                        state.bufferedErrorBody.append(chunk.prefix(remaining))
                    }
                    return false
                }

                if isAccepted {
                    let now = clock.now
                    if let responseTranslator {
                        let step = responseTranslator.consumeChunk(chunk, at: now)
                        context.observer?.recordTranslatedProgress(step.metricsUpdate, at: now)
                        if context.isStreaming && !step.emittedBytes.isEmpty {
                            let bytes = step.emittedBytes
                            context.channel.eventLoop.execute {
                                var buffer = context.channel.allocator.buffer(capacity: bytes.count)
                                buffer.writeBytes(bytes)
                                context.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
                            }
                        }
                        return
                    }

                    context.observer?.consumeChunk(chunk, at: now)
                    context.channel.eventLoop.execute {
                        var buffer = context.channel.allocator.buffer(capacity: chunk.count)
                        buffer.writeBytes(chunk)
                        context.channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
                    }
                }
            },
            onComplete: { [self] error in
                let snapshot = attemptState.withLock { $0 }
                let completedAt = clock.now

                // 1. Once upstream returned 2xx/3xx, NEVER fail over.
                if snapshot.upstreamAccepted {
                    activeRequests.withLock { _ = $0.removeValue(forKey: context.requestID) }

                    if let responseTranslator {
                        let finishResult = responseTranslator.finish(transportError: error, at: completedAt)
                        context.observer?.recordTranslatedProgress(finishResult.metricsUpdate, at: completedAt)

                        if context.isStreaming {
                            let errorStatus: HTTPResponseStatus? = {
                                guard let error else { return nil }
                                if let urlError = error as? URLError, urlError.code == .timedOut {
                                    return .gatewayTimeout
                                }
                                return .badGateway
                            }()

                            if let record = context.observer?.finalizeIfNeeded(
                                completedAt: completedAt,
                                fallbackStatusCode: errorStatus.map { Int($0.code) },
                                transportError: error,
                                explicitErrorMessage: finishResult.errorMessage,
                                knownSecrets: configuredSecrets()
                            ) {
                                observabilityHub.completeRequest(record)
                            }

                            let trailingBytes = finishResult.trailingBytes
                            context.channel.eventLoop.execute {
                                if error != nil {
                                    if let provider = context.channel as? any SocketOptionProvider {
                                        _ = provider.setSoLinger(linger(l_onoff: 1, l_linger: 0)).always { _ in
                                            context.channel.close(promise: nil)
                                        }
                                    } else {
                                        context.channel.close(promise: nil)
                                    }
                                } else {
                                    if !trailingBytes.isEmpty {
                                        var buffer = context.channel.allocator.buffer(capacity: trailingBytes.count)
                                        buffer.writeBytes(trailingBytes)
                                        context.channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
                                    }
                                    Self.finishResponse(channel: context.channel, keepAlive: context.keepAlive)
                                }
                            }
                            return
                        }

                        // Non-streaming translated response: emit final JSON or non-200 error.
                        switch finishResult.nonStreamingOutcome {
                        case .jsonBody(let bodyData):
                            context.observer?.recordHead(statusCode: 200, contentType: "application/json")
                            if let record = context.observer?.finalizeIfNeeded(
                                completedAt: completedAt,
                                fallbackStatusCode: 200,
                                knownSecrets: configuredSecrets()
                            ) {
                                observabilityHub.completeRequest(record)
                            }
                            Self.writeSimpleResponse(
                                channel: context.channel,
                                status: .ok,
                                contentType: "application/json",
                                body: bodyData,
                                keepAlive: context.keepAlive
                            )

                        case .failure(let statusCode, let errorType, let message):
                            context.observer?.recordHead(statusCode: statusCode, contentType: "application/json")
                            if let record = context.observer?.finalizeIfNeeded(
                                completedAt: completedAt,
                                fallbackStatusCode: statusCode,
                                transportError: error,
                                explicitErrorMessage: message,
                                knownSecrets: configuredSecrets()
                            ) {
                                observabilityHub.completeRequest(record)
                            }
                            Self.writeJSONError(
                                channel: context.channel,
                                status: HTTPResponseStatus(statusCode: statusCode),
                                type: errorType,
                                message: message,
                                keepAlive: context.keepAlive
                            )

                        case nil:
                            let statusCode = 502
                            let message = finishResult.errorMessage ?? "Failed to translate upstream response"
                            context.observer?.recordHead(statusCode: statusCode, contentType: "application/json")
                            if let record = context.observer?.finalizeIfNeeded(
                                completedAt: completedAt,
                                fallbackStatusCode: statusCode,
                                transportError: error,
                                explicitErrorMessage: message,
                                knownSecrets: configuredSecrets()
                            ) {
                                observabilityHub.completeRequest(record)
                            }
                            Self.writeJSONError(
                                channel: context.channel,
                                status: .badGateway,
                                type: "translation_error",
                                message: message,
                                keepAlive: context.keepAlive
                            )
                        }
                        return
                    }

                    let errorStatus: HTTPResponseStatus? = {
                        guard let error else { return nil }
                        if let urlError = error as? URLError, urlError.code == .timedOut {
                            return .gatewayTimeout
                        }
                        return .badGateway
                    }()

                    if let record = context.observer?.finalizeIfNeeded(
                        completedAt: completedAt,
                        fallbackStatusCode: errorStatus.map { Int($0.code) },
                        transportError: error,
                        knownSecrets: configuredSecrets()
                    ) {
                        observabilityHub.completeRequest(record)
                    }

                    context.channel.eventLoop.execute {
                        if error != nil {
                            if let provider = context.channel as? any SocketOptionProvider {
                                _ = provider.setSoLinger(linger(l_onoff: 1, l_linger: 0)).always { _ in
                                    context.channel.close(promise: nil)
                                }
                            } else {
                                context.channel.close(promise: nil)
                            }
                        } else {
                            Self.finishResponse(channel: context.channel, keepAlive: context.keepAlive)
                        }
                    }
                    return
                }

                // 2. Complete non-2xx/3xx error buffered before first byte:
                //    For ChatGPT 401, attempt a single-flight OAuth token refresh and retry this
                //    candidate once before falling back to cooldown & same-provider failover.
                if error == nil, let httpResponse = snapshot.bufferedErrorResponse {
                    if target.upstreamType == .chatGPT,
                       httpResponse.statusCode == 401,
                       !hasRefreshedCurrentCandidate,
                       let failedToken = usedChatGPTAccessToken
                    {
                        let sessionConfig = upstreamClientPool.sessionConfiguration(for: target.proxyMode)
                        let headers = snapshot.bufferedErrorHeaders
                        let body = snapshot.bufferedErrorBody
                        Task { [self] in
                            do {
                                let refreshed = try await tokenManager.refreshAfterUnauthorized(
                                    for: target.accountID,
                                    failedAccessToken: failedToken,
                                    sessionConfiguration: sessionConfig
                                )
                                let stillActive = activeRequests.withLock { $0[context.requestID] != nil }
                                guard stillActive, context.channel.isActive else { return }
                                dispatchAttempt(
                                    candidateIndex: candidateIndex,
                                    context: context,
                                    hasRefreshedCurrentCandidate: true,
                                    refreshedCredential: refreshed
                                )
                            } catch {
                                handleBufferedUpstreamError(
                                    httpResponse: httpResponse,
                                    headers: headers,
                                    body: body,
                                    candidateIndex: candidateIndex,
                                    target: target,
                                    completedAt: clock.now,
                                    context: context
                                )
                            }
                        }
                        return
                    }

                    handleBufferedUpstreamError(
                        httpResponse: httpResponse,
                        headers: snapshot.bufferedErrorHeaders,
                        body: snapshot.bufferedErrorBody,
                        candidateIndex: candidateIndex,
                        target: target,
                        completedAt: completedAt,
                        context: context
                    )
                    return
                }

                // 3. Transport failure before response head (timeout, connection refused, etc.).
                activeRequests.withLock { _ = $0.removeValue(forKey: context.requestID) }

                let errorStatus: HTTPResponseStatus = {
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                        return .gatewayTimeout
                    }
                    return .badGateway
                }()

                if let record = context.observer?.finalizeIfNeeded(
                    completedAt: completedAt,
                    fallbackStatusCode: Int(errorStatus.code),
                    transportError: error,
                    explicitErrorMessage: error == nil ? "Empty upstream response" : nil,
                    knownSecrets: configuredSecrets()
                ) {
                    observabilityHub.completeRequest(record)
                }

                let message = error.map { "Upstream request failed: \($0.localizedDescription)" }
                    ?? "Empty upstream response"
                Self.writeJSONError(
                    channel: context.channel,
                    status: errorStatus,
                    message: message,
                    keepAlive: context.keepAlive
                )
            }
        )

        activeRequests.withLock { requests in
            if var active = requests[context.requestID] {
                active.task = task
                requests[context.requestID] = active
            }
        }
    }

    private func handleBufferedUpstreamError(
        httpResponse: HTTPURLResponse,
        headers: [(String, String)],
        body: Data,
        candidateIndex: Int,
        target: ResolvedUpstreamTarget,
        completedAt: Date,
        context: AttemptContext
    ) {
        let decision = FailoverClassifier.classify(
            statusCode: httpResponse.statusCode,
            headers: headers,
            body: body,
            now: completedAt
        )

        if case .failover(let reason, let cooldownUntil) = decision {
            healthRegistry.recordCooldown(
                upstreamType: target.upstreamType,
                accountID: target.accountID,
                until: cooldownUntil,
                reason: reason.rawValue,
                statusCode: httpResponse.statusCode,
                headers: headers,
                body: body,
                at: completedAt
            )

            if let nextIndex = findNextHealthyCandidateIndex(
                after: candidateIndex,
                in: context.route.candidates,
                at: completedAt
            ) {
                let stillActive = activeRequests.withLock { $0[context.requestID] != nil }
                if stillActive && context.channel.isActive {
                    dispatchAttempt(candidateIndex: nextIndex, context: context)
                    return
                }
            }
        }

        // Either non-retryable HTTP error or all same-provider candidates exhausted:
        // complete metrics first, then flush this buffered upstream error to the client.
        activeRequests.withLock { _ = $0.removeValue(forKey: context.requestID) }

        context.observer?.recordHead(
            statusCode: httpResponse.statusCode,
            contentType: httpResponse.value(forHTTPHeaderField: "Content-Type")
        )
        if !body.isEmpty {
            context.observer?.consumeChunk(body, at: completedAt)
        }
        if let record = context.observer?.finalizeIfNeeded(
            completedAt: completedAt,
            fallbackStatusCode: httpResponse.statusCode,
            knownSecrets: configuredSecrets()
        ) {
            observabilityHub.completeRequest(record)
        }

        Self.writeBufferedUpstreamResponse(
            channel: context.channel,
            statusCode: httpResponse.statusCode,
            headers: headers,
            body: body,
            keepAlive: context.keepAlive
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
            rewrittenModel: base.rewrittenModel,
            requiresChatToResponsesTranslation: base.requiresChatToResponsesTranslation
        )
    }

    private func findNextHealthyCandidateIndex(
        after currentIndex: Int,
        in candidates: [ResolvedUpstreamTarget],
        at now: Date
    ) -> Int? {
        guard currentIndex + 1 < candidates.count else { return nil }
        for idx in (currentIndex + 1)..<candidates.count {
            let candidate = candidates[idx]
            if !healthRegistry.isCoolingDown(
                upstreamType: candidate.upstreamType,
                accountID: candidate.accountID,
                at: now
            ) {
                return idx
            }
        }
        return nil
    }

    private static func buildUpstreamRequest(
        head: HTTPRequestHead,
        forwardedBody: Data,
        target: ResolvedUpstreamTarget,
        targetURL: URL
    ) -> URLRequest {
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
            if target.upstreamType == .chatGPT {
                ChatGPTCodexAdapter.applyCodexHeaders(
                    to: &upstreamRequest,
                    accessToken: token,
                    accountID: target.chatGPTAccountID,
                    incomingHeaders: head.headers.map { ($0.name, $0.value) }
                )
            } else {
                upstreamRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
        case .anthropicAPIKey(let apiKey):
            upstreamRequest.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        if target.requiresChatToResponsesTranslation {
            upstreamRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            upstreamRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }

        return upstreamRequest
    }

    private static func extractHeaders(from httpResponse: HTTPURLResponse) -> [(String, String)] {
        httpResponse.allHeaderFields.map { (String(describing: $0.key), String(describing: $0.value)) }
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

    static func resolveUpstreamURL(for target: ResolvedUpstreamTarget) -> URL? {
        if target.upstreamType == .chatGPT {
            return ChatGPTCodexAdapter.resolveResponsesHTTPURL(
                baseURL: target.baseURL,
                forwardedURI: target.forwardedURI
            )
        }
        return resolveUpstreamURL(baseURL: target.baseURL, uri: target.forwardedURI)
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
        additionalHeaders: [(String, String)] = [],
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
            additionalHeaders: additionalHeaders,
            keepAlive: keepAlive
        )
    }

    static func writeSimpleResponse(
        channel: any Channel,
        status: HTTPResponseStatus,
        contentType: String,
        body: Data,
        additionalHeaders: [(String, String)] = [],
        keepAlive: Bool
    ) {
        channel.eventLoop.execute {
            var headers = HTTPHeaders()
            headers.add(name: "Content-Type", value: contentType)
            headers.add(name: "Content-Length", value: "\(body.count)")
            for (name, value) in additionalHeaders {
                headers.replaceOrAdd(name: name, value: value)
            }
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

    private static func writeBufferedUpstreamResponse(
        channel: any Channel,
        statusCode: Int,
        headers rawHeaders: [(String, String)],
        body: Data,
        keepAlive: Bool,
        overrideRetryAfterSeconds: Int? = nil
    ) {
        channel.eventLoop.execute {
            let status = HTTPResponseStatus(statusCode: statusCode)
            var responseHeaders = HTTPHeaders()
            for (key, value) in rawHeaders {
                let lower = key.lowercased()
                if Self.hopByHopHeaders.contains(lower)
                    || lower == "content-encoding"
                    || lower == "content-length"
                {
                    continue
                }
                responseHeaders.add(name: key, value: value)
            }
            if let retryAfter = overrideRetryAfterSeconds {
                responseHeaders.replaceOrAdd(name: "Retry-After", value: "\(retryAfter)")
            }
            responseHeaders.replaceOrAdd(name: "Content-Length", value: "\(body.count)")
            responseHeaders.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")

            let head = HTTPResponseHead(version: .http1_1, status: status, headers: responseHeaders)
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
