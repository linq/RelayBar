import Foundation

public enum ChatGPTTokenRefreshError: Error, Sendable, Equatable {
    case accountNotFound(String)
    case missingRefreshToken
    case refreshFailed(statusCode: Int?, message: String)
}

actor ChatGPTTokenManager {
    static let defaultRefreshLeadTime: TimeInterval = 60

    private let configBox: LiveGatewayConfigBox
    private let configStore: RelayConfigStore
    private let clock: any RelayClock
    private let refreshLeadTime: TimeInterval
    private var inFlightRefreshes: [String: Task<ChatGPTOAuthCredential, Error>] = [:]

    init(
        configBox: LiveGatewayConfigBox,
        configStore: RelayConfigStore,
        clock: any RelayClock,
        refreshLeadTime: TimeInterval = ChatGPTTokenManager.defaultRefreshLeadTime
    ) {
        self.configBox = configBox
        self.configStore = configStore
        self.clock = clock
        self.refreshLeadTime = refreshLeadTime
    }

    func validCredential(
        for accountID: String,
        sessionConfiguration: URLSessionConfiguration
    ) async throws -> ChatGPTOAuthCredential {
        let now = clock.now
        guard let current = configBox.current.credentials.chatGPTTokens[accountID] else {
            throw ChatGPTTokenRefreshError.accountNotFound(accountID)
        }

        if !needsProactiveRefresh(credential: current, now: now) {
            return current
        }

        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            if let expiresAt = current.expiresAt, expiresAt <= now {
                throw ChatGPTTokenRefreshError.missingRefreshToken
            }
            return current
        }

        do {
            return try await performSingleFlightRefresh(
                accountID: accountID,
                failedAccessToken: nil,
                sessionConfiguration: sessionConfiguration
            )
        } catch {
            // If token hasn't actually expired yet, fall back to the existing token and let
            // upstream decide; if already expired, propagate so failover can cool down immediately.
            if let expiresAt = current.expiresAt, expiresAt > now {
                return current
            }
            throw error
        }
    }

    func refreshAfterUnauthorized(
        for accountID: String,
        failedAccessToken: String,
        sessionConfiguration: URLSessionConfiguration
    ) async throws -> ChatGPTOAuthCredential {
        try await performSingleFlightRefresh(
            accountID: accountID,
            failedAccessToken: failedAccessToken,
            sessionConfiguration: sessionConfiguration
        )
    }

    private func performSingleFlightRefresh(
        accountID: String,
        failedAccessToken: String?,
        sessionConfiguration: URLSessionConfiguration
    ) async throws -> ChatGPTOAuthCredential {
        if let existingTask = inFlightRefreshes[accountID] {
            return try await existingTask.value
        }

        let now = clock.now
        let snapshotConfig = configBox.current
        guard let current = snapshotConfig.credentials.chatGPTTokens[accountID] else {
            throw ChatGPTTokenRefreshError.accountNotFound(accountID)
        }

        // Another concurrent caller already completed a refresh after our failed token.
        if let failedAccessToken,
           current.accessToken != failedAccessToken,
           !current.accessToken.isEmpty,
           !needsProactiveRefresh(credential: current, now: now)
        {
            return current
        }

        if failedAccessToken == nil && !needsProactiveRefresh(credential: current, now: now) {
            return current
        }

        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
            throw ChatGPTTokenRefreshError.missingRefreshToken
        }

        let oauthConfig = snapshotConfig.chatGPTOAuth
        let copiedSessionConfig = (sessionConfiguration.copy() as? URLSessionConfiguration) ?? .default
        let clock = self.clock

        let refreshTask = Task<ChatGPTOAuthCredential, Error> {
            let response: ChatGPTOAuthTokenResponse
            do {
                response = try await ChatGPTOAuthClient.refreshToken(
                    refreshToken: refreshToken,
                    configuration: oauthConfig,
                    sessionConfiguration: copiedSessionConfig
                )
            } catch let oauthError as ChatGPTOAuthError {
                switch oauthError {
                case .tokenExchangeFailed(let statusCode, let message):
                    throw ChatGPTTokenRefreshError.refreshFailed(statusCode: statusCode, message: message)
                default:
                    throw ChatGPTTokenRefreshError.refreshFailed(statusCode: nil, message: String(describing: oauthError))
                }
            } catch {
                throw ChatGPTTokenRefreshError.refreshFailed(statusCode: nil, message: error.localizedDescription)
            }

            let claims = ChatGPTJWTInspector.extractClaims(
                idToken: response.idToken,
                accessToken: response.accessToken
            )
            let updatedExpiresAt: Date? = {
                if let exp = claims.expiresAt {
                    return exp
                }
                if let expiresIn = response.expiresIn, expiresIn > 0 {
                    return clock.now.addingTimeInterval(expiresIn)
                }
                return current.expiresAt
            }()

            let updatedCredential = ChatGPTOAuthCredential(
                accessToken: response.accessToken,
                refreshToken: response.refreshToken ?? current.refreshToken,
                accountID: claims.accountID ?? current.accountID,
                expiresAt: updatedExpiresAt
            )

            return updatedCredential
        }

        inFlightRefreshes[accountID] = refreshTask
        defer {
            inFlightRefreshes.removeValue(forKey: accountID)
        }

        let updatedCredential = try await refreshTask.value
        let updatedCredentials = configBox.update { config -> RelayCredentials in
            config.credentials.chatGPTTokens[accountID] = updatedCredential
            return config.credentials
        }
        try? configStore.save(credentials: updatedCredentials)
        return updatedCredential
    }

    private func needsProactiveRefresh(credential: ChatGPTOAuthCredential, now: Date) -> Bool {
        guard let expiresAt = credential.expiresAt else {
            return false
        }
        return expiresAt <= now.addingTimeInterval(refreshLeadTime)
    }
}
