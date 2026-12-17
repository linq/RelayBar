import CryptoKit
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import os
import Security

public struct ChatGPTOAuthConfiguration: Sendable, Equatable, Codable {
    public static let defaultIssuerURL = URL(string: "https://auth.openai.com")!
    public static let defaultClientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    public static let defaultScopes = "openid profile email offline_access"

    public var issuerURL: URL
    public var authorizeURLOverride: URL?
    public var tokenURLOverride: URL?
    public var clientID: String
    public var scopes: String
    public var callbackHost: String
    public var callbackPort: Int
    public var callbackPath: String

    public init(
        issuerURL: URL = ChatGPTOAuthConfiguration.defaultIssuerURL,
        authorizeURLOverride: URL? = nil,
        tokenURLOverride: URL? = nil,
        clientID: String = ChatGPTOAuthConfiguration.defaultClientID,
        scopes: String = ChatGPTOAuthConfiguration.defaultScopes,
        callbackHost: String = "localhost",
        callbackPort: Int = 1455,
        callbackPath: String = "/auth/callback"
    ) {
        self.issuerURL = issuerURL
        self.authorizeURLOverride = authorizeURLOverride
        self.tokenURLOverride = tokenURLOverride
        self.clientID = clientID
        self.scopes = scopes
        self.callbackHost = callbackHost
        self.callbackPort = callbackPort
        self.callbackPath = callbackPath.hasPrefix("/") ? callbackPath : "/\(callbackPath)"
    }

    public static let `default` = ChatGPTOAuthConfiguration()

    public var authorizeURL: URL {
        authorizeURLOverride ?? Self.appendPath("/oauth/authorize", to: issuerURL)
    }

    public var tokenURL: URL {
        tokenURLOverride ?? Self.appendPath("/oauth/token", to: issuerURL)
    }

    private static func appendPath(_ suffix: String, to base: URL) -> URL {
        var str = base.absoluteString
        while str.hasSuffix("/") {
            str.removeLast()
        }
        return URL(string: str + suffix) ?? base
    }
}

public enum ChatGPTOAuthError: Error, Sendable, Equatable {
    case failedToStartCallbackListener(String)
    case invalidAuthorizationURL
    case cancelled
    case oauthProviderError(code: String, description: String?)
    case tokenExchangeFailed(statusCode: Int, message: String)
    case invalidTokenResponse
}

public struct ChatGPTOAuthTokenResponse: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let idToken: String?
    public let expiresIn: TimeInterval?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        idToken: String? = nil,
        expiresIn: TimeInterval? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.expiresIn = expiresIn
    }
}

public final class ChatGPTOAuthSession: @unchecked Sendable {
    public let authorizationURL: URL
    public let redirectURI: URL
    public let state: String

    private let completionHandler: @Sendable () async throws -> ChatGPTAuthenticatedAccount
    private let cancelHandler: @Sendable () async -> Void

    init(
        authorizationURL: URL,
        redirectURI: URL,
        state: String,
        completionHandler: @escaping @Sendable () async throws -> ChatGPTAuthenticatedAccount,
        cancelHandler: @escaping @Sendable () async -> Void
    ) {
        self.authorizationURL = authorizationURL
        self.redirectURI = redirectURI
        self.state = state
        self.completionHandler = completionHandler
        self.cancelHandler = cancelHandler
    }

    public func waitForCompletion() async throws -> ChatGPTAuthenticatedAccount {
        try await completionHandler()
    }

    public func cancel() async {
        await cancelHandler()
    }
}

public enum ChatGPTOAuthClient {
    public static func beginLogin(
        configuration: ChatGPTOAuthConfiguration = .default,
        accountBaseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        accountUsageURL: URL? = nil,
        sessionConfiguration: URLSessionConfiguration = .default,
        clock: any RelayClock = SystemRelayClock(),
        onAuthenticated: (@Sendable (ChatGPTAuthenticatedAccount) async throws -> Void)? = nil
    ) async throws -> ChatGPTOAuthSession {
        let codeVerifier = generateRandomURLSafeString(byteCount: 64)
        let challengeDigest = SHA256.hash(data: Data(codeVerifier.utf8))
        let codeChallenge = ChatGPTJWTInspector.base64URLEncode(Data(challengeDigest))
        let state = generateRandomURLSafeString(byteCount: 32)

        let listener = LoopbackOAuthCallbackListener(
            expectedState: state,
            callbackPath: configuration.callbackPath
        )
        let boundPort: Int
        do {
            boundPort = try await listener.start(port: configuration.callbackPort)
        } catch {
            throw ChatGPTOAuthError.failedToStartCallbackListener(error.localizedDescription)
        }

        let redirectURIString = "http://\(configuration.callbackHost):\(boundPort)\(configuration.callbackPath)"
        guard let redirectURI = URL(string: redirectURIString) else {
            await listener.shutdown()
            throw ChatGPTOAuthError.invalidAuthorizationURL
        }

        var authComponents = URLComponents(url: configuration.authorizeURL, resolvingAgainstBaseURL: false)
        var queryItems = authComponents?.queryItems ?? []
        queryItems.append(contentsOf: [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "scope", value: configuration.scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ])
        authComponents?.queryItems = queryItems

        guard let authorizationURL = authComponents?.url else {
            await listener.shutdown()
            throw ChatGPTOAuthError.invalidAuthorizationURL
        }

        let copiedSessionConfig = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .default

        return ChatGPTOAuthSession(
            authorizationURL: authorizationURL,
            redirectURI: redirectURI,
            state: state,
            completionHandler: {
                defer {
                    Task { await listener.shutdown() }
                }
                let code = try await listener.waitForCode()
                await listener.shutdown()

                let tokenResponse = try await exchangeAuthorizationCode(
                    code: code,
                    codeVerifier: codeVerifier,
                    redirectURI: redirectURI,
                    configuration: configuration,
                    sessionConfiguration: copiedSessionConfig
                )
                let authenticated = buildAuthenticatedAccount(
                    from: tokenResponse,
                    baseURL: accountBaseURL,
                    usageURL: accountUsageURL,
                    now: clock.now
                )
                if let onAuthenticated {
                    try await onAuthenticated(authenticated)
                }
                return authenticated
            },
            cancelHandler: {
                await listener.cancel()
            }
        )
    }

    public static func exchangeAuthorizationCode(
        code: String,
        codeVerifier: String,
        redirectURI: URL,
        configuration: ChatGPTOAuthConfiguration = .default,
        sessionConfiguration: URLSessionConfiguration = .default
    ) async throws -> ChatGPTOAuthTokenResponse {
        let formFields: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("client_id", configuration.clientID),
            ("code", code),
            ("code_verifier", codeVerifier),
            ("redirect_uri", redirectURI.absoluteString),
        ]
        return try await postTokenRequest(
            formFields: formFields,
            tokenURL: configuration.tokenURL,
            sessionConfiguration: sessionConfiguration
        )
    }

    public static func refreshToken(
        refreshToken: String,
        configuration: ChatGPTOAuthConfiguration = .default,
        sessionConfiguration: URLSessionConfiguration = .default
    ) async throws -> ChatGPTOAuthTokenResponse {
        let formFields: [(String, String)] = [
            ("grant_type", "refresh_token"),
            ("client_id", configuration.clientID),
            ("refresh_token", refreshToken),
        ]
        return try await postTokenRequest(
            formFields: formFields,
            tokenURL: configuration.tokenURL,
            sessionConfiguration: sessionConfiguration
        )
    }

    static func buildAuthenticatedAccount(
        from response: ChatGPTOAuthTokenResponse,
        baseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        usageURL: URL? = nil,
        now: Date
    ) -> ChatGPTAuthenticatedAccount {
        let claims = ChatGPTJWTInspector.extractClaims(
            idToken: response.idToken,
            accessToken: response.accessToken
        )
        let expiresAt: Date? = {
            if let exp = claims.expiresAt {
                return exp
            }
            if let expiresIn = response.expiresIn, expiresIn > 0 {
                return now.addingTimeInterval(expiresIn)
            }
            return nil
        }()

        let stableID = CodexAuthImporter.deriveAccountID(
            chatGPTAccountID: claims.accountID,
            email: claims.email
        )
        let displayName = claims.email
            ?? claims.accountID.map { "ChatGPT (\($0.prefix(8)))" }
            ?? "ChatGPT"

        let account = ChatGPTAccountConfig(
            id: stableID,
            displayName: displayName,
            email: claims.email,
            planType: claims.planType,
            baseURL: baseURL,
            usageURL: usageURL,
            isEnabled: true,
            models: []
        )
        let credential = ChatGPTOAuthCredential(
            accessToken: response.accessToken,
            refreshToken: response.refreshToken,
            accountID: claims.accountID,
            expiresAt: expiresAt
        )
        return ChatGPTAuthenticatedAccount(account: account, credential: credential)
    }

    private static func postTokenRequest(
        formFields: [(String, String)],
        tokenURL: URL,
        sessionConfiguration: URLSessionConfiguration
    ) async throws -> ChatGPTOAuthTokenResponse {
        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(encodeFormURLEncoded(formFields).utf8)

        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw ChatGPTOAuthError.invalidTokenResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            let summary = ErrorSummarySanitizer.buildSummary(
                statusCode: httpResponse.statusCode,
                errorBody: data,
                transportError: nil,
                knownSecrets: []
            ) ?? "HTTP \(httpResponse.statusCode)"
            throw ChatGPTOAuthError.tokenExchangeFailed(
                statusCode: httpResponse.statusCode,
                message: summary
            )
        }

        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rawAccessToken = json["access_token"] as? String
        else {
            throw ChatGPTOAuthError.invalidTokenResponse
        }

        let accessToken = rawAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty else {
            throw ChatGPTOAuthError.invalidTokenResponse
        }

        let refreshToken = (json["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let idToken = (json["id_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expiresIn: TimeInterval? = {
            if let d = json["expires_in"] as? Double { return d }
            if let i = json["expires_in"] as? Int { return TimeInterval(i) }
            if let n = json["expires_in"] as? NSNumber { return n.doubleValue }
            return nil
        }()

        return ChatGPTOAuthTokenResponse(
            accessToken: accessToken,
            refreshToken: (refreshToken?.isEmpty == false) ? refreshToken : nil,
            idToken: (idToken?.isEmpty == false) ? idToken : nil,
            expiresIn: expiresIn
        )
    }

    private static func generateRandomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        if status != errSecSuccess {
            for i in 0..<byteCount {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        return ChatGPTJWTInspector.base64URLEncode(Data(bytes))
    }

    private static func encodeFormURLEncoded(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?/#")
        return fields.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }
}

private final class LoopbackOAuthCallbackListener: @unchecked Sendable {
    private enum Outcome: Sendable {
        case code(String)
        case failure(ChatGPTOAuthError)
    }

    private struct State {
        var continuation: CheckedContinuation<String, Error>?
        var pendingOutcome: Outcome?
        var isClosed = false
        var channel: (any Channel)?
        var group: MultiThreadedEventLoopGroup?
    }

    private let expectedState: String
    private let callbackPath: String
    private let state = OSAllocatedUnfairLock<State>(initialState: State())

    init(expectedState: String, callbackPath: String) {
        self.expectedState = expectedState
        self.callbackPath = callbackPath
    }

    func start(port: Int) async throws -> Int {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let expectedState = self.expectedState
        let callbackPath = self.callbackPath
        let onResult: @Sendable (Outcome) -> Void = { [weak self] outcome in
            self?.deliver(outcome)
        }
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(.backlog, value: 16)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline(withErrorHandling: true).flatMap {
                    channel.pipeline.addHandler(
                        OAuthCallbackHTTPHandler(
                            expectedState: expectedState,
                            callbackPath: callbackPath,
                            onResult: onResult
                        )
                    )
                }
            }
            .childChannelOption(.socketOption(.so_reuseaddr), value: 1)

        do {
            let channel = try await bootstrap.bind(host: "127.0.0.1", port: port).get()
            guard let boundPort = channel.localAddress?.port else {
                try? await channel.close().get()
                try? await group.shutdownGracefully()
                throw ChatGPTOAuthError.failedToStartCallbackListener("Failed to resolve callback port")
            }
            state.withLock { state in
                state.channel = channel
                state.group = group
            }
            return boundPort
        } catch {
            try? await group.shutdownGracefully()
            throw error
        }
    }

    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let immediateOutcome = state.withLock { state -> Outcome? in
                if let pending = state.pendingOutcome {
                    state.pendingOutcome = nil
                    return pending
                }
                if state.isClosed {
                    return .failure(.cancelled)
                }
                state.continuation = continuation
                return nil
            }

            if let immediateOutcome {
                switch immediateOutcome {
                case .code(let code):
                    continuation.resume(returning: code)
                case .failure(let error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func cancel() async {
        deliver(.failure(.cancelled))
        await shutdown()
    }

    func shutdown() async {
        let (channel, group, continuation) = state.withLock { state -> ((any Channel)?, MultiThreadedEventLoopGroup?, CheckedContinuation<String, Error>?) in
            state.isClosed = true
            let ch = state.channel
            let gr = state.group
            let cont = state.continuation
            state.channel = nil
            state.group = nil
            state.continuation = nil
            return (ch, gr, cont)
        }

        continuation?.resume(throwing: ChatGPTOAuthError.cancelled)
        if let channel {
            try? await channel.close().get()
        }
        if let group {
            try? await group.shutdownGracefully()
        }
    }

    private func deliver(_ outcome: Outcome) {
        let continuation = state.withLock { state -> CheckedContinuation<String, Error>? in
            if let cont = state.continuation {
                state.continuation = nil
                return cont
            }
            if state.pendingOutcome == nil {
                state.pendingOutcome = outcome
            }
            return nil
        }

        if let continuation {
            switch outcome {
            case .code(let code):
                continuation.resume(returning: code)
            case .failure(let error):
                continuation.resume(throwing: error)
            }
        }
    }

    private final class OAuthCallbackHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        private let expectedState: String
        private let callbackPath: String
        private let onResult: @Sendable (Outcome) -> Void
        private var requestHead: HTTPRequestHead?

        init(
            expectedState: String,
            callbackPath: String,
            onResult: @escaping @Sendable (Outcome) -> Void
        ) {
            self.expectedState = expectedState
            self.callbackPath = callbackPath
            self.onResult = onResult
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let part = unwrapInboundIn(data)
            switch part {
            case .head(let head):
                requestHead = head
            case .body:
                break
            case .end:
                guard let head = requestHead else { return }
                requestHead = nil
                handleCallback(head: head, channel: context.channel)
            }
        }

        private func handleCallback(head: HTTPRequestHead, channel: any Channel) {
            guard head.method == .GET,
                  let comps = URLComponents(string: "http://127.0.0.1\(head.uri)"),
                  comps.path == callbackPath
            else {
                writeHTML(channel: channel, status: .notFound, title: "Not Found", body: "Not found.")
                return
            }

            let query = Dictionary(
                (comps.queryItems ?? []).compactMap { item in
                    item.value.map { (item.name, $0) }
                },
                uniquingKeysWith: { first, _ in first }
            )

            guard query["state"] == expectedState else {
                writeHTML(
                    channel: channel,
                    status: .badRequest,
                    title: "RelayBar OAuth Error",
                    body: "Invalid OAuth state parameter. Please restart login from RelayBar."
                )
                return
            }

            if let errorCode = query["error"], !errorCode.isEmpty {
                let description = query["error_description"]
                writeHTML(
                    channel: channel,
                    status: .badRequest,
                    title: "RelayBar Sign-in Failed",
                    body: "Authentication failed (\(errorCode)). You may close this tab."
                )
                onResult(.failure(.oauthProviderError(code: errorCode, description: description)))
                return
            }

            guard let code = query["code"], !code.isEmpty else {
                writeHTML(
                    channel: channel,
                    status: .badRequest,
                    title: "RelayBar OAuth Error",
                    body: "Missing authorization code."
                )
                return
            }

            writeHTML(
                channel: channel,
                status: .ok,
                title: "RelayBar Sign-in Complete",
                body: "RelayBar received your ChatGPT login. You may close this browser tab."
            )
            onResult(.code(code))
        }

        private func writeHTML(
            channel: any Channel,
            status: HTTPResponseStatus,
            title: String,
            body: String
        ) {
            let escapedTitle = Self.htmlEscape(title)
            let escapedBody = Self.htmlEscape(body)
            let html = """
            <!doctype html>
            <html><head><meta charset="utf-8"><title>\(escapedTitle)</title></head>
            <body style="font-family:-apple-system,sans-serif;padding:32px;line-height:1.5;">
            <h2>\(escapedTitle)</h2><p>\(escapedBody)</p>
            </body></html>
            """
            let bytes = Data(html.utf8)
            var headers = HTTPHeaders()
            headers.add(name: "Content-Type", value: "text/html; charset=utf-8")
            headers.add(name: "Content-Length", value: "\(bytes.count)")
            headers.add(name: "Connection", value: "close")
            let head = HTTPResponseHead(version: .http1_1, status: status, headers: headers)
            var buffer = channel.allocator.buffer(capacity: bytes.count)
            buffer.writeBytes(bytes)
            channel.write(HTTPServerResponsePart.head(head), promise: nil)
            channel.write(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil)).whenComplete { _ in
                channel.close(promise: nil)
            }
        }

        private static func htmlEscape(_ text: String) -> String {
            var escaped = String()
            escaped.reserveCapacity(text.count)
            for scalar in text.unicodeScalars {
                switch scalar {
                case "&":
                    escaped.append("&amp;")
                case "<":
                    escaped.append("&lt;")
                case ">":
                    escaped.append("&gt;")
                case "\"":
                    escaped.append("&quot;")
                case "'":
                    escaped.append("&#39;")
                default:
                    escaped.unicodeScalars.append(scalar)
                }
            }
            return escaped
        }
    }
}
