import Foundation

struct ChatGPTUsageFetchResult: Sendable {
    let statusCode: Int
    let data: Data
    let headerUpdate: ChatGPTQuotaUpdate
    let mergedUpdate: ChatGPTQuotaUpdate
    let effectiveAccessToken: String
    let fetchedAt: Date
}

enum ChatGPTUsageClient {
    static func fetchUsage(
        accountID: String,
        usageURL: URL,
        initialCredential: ChatGPTOAuthCredential? = nil,
        tokenManager: ChatGPTTokenManager?,
        sessionConfiguration: URLSessionConfiguration,
        timeoutInterval: TimeInterval? = nil,
        clock: any RelayClock
    ) async throws -> ChatGPTUsageFetchResult {
        var credential: ChatGPTOAuthCredential
        if let tokenManager {
            credential = try await tokenManager.validCredential(
                for: accountID,
                sessionConfiguration: sessionConfiguration
            )
        } else if let initialCredential {
            credential = initialCredential
        } else {
            throw ChatGPTTokenRefreshError.accountNotFound(accountID)
        }

        guard !credential.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ChatGPTTokenRefreshError.accountNotFound(accountID)
        }

        var (data, httpResponse) = try await performGET(
            url: usageURL,
            credential: credential,
            sessionConfiguration: sessionConfiguration,
            timeoutInterval: timeoutInterval
        )

        if httpResponse.statusCode == 401, let tokenManager {
            credential = try await tokenManager.refreshAfterUnauthorized(
                for: accountID,
                failedAccessToken: credential.accessToken,
                sessionConfiguration: sessionConfiguration
            )
            (data, httpResponse) = try await performGET(
                url: usageURL,
                credential: credential,
                sessionConfiguration: sessionConfiguration,
                timeoutInterval: timeoutInterval
            )
        }

        let fetchedAt = clock.now
        let rawHeaders = httpResponse.allHeaderFields.map {
            (String(describing: $0.key), String(describing: $0.value))
        }
        let headerUpdate = ChatGPTQuotaParser.parseResponseHeaders(rawHeaders, now: fetchedAt)
        let bodyUpdate: ChatGPTQuotaUpdate? = (200..<300).contains(httpResponse.statusCode)
            ? ChatGPTQuotaParser.parseUsageJSON(data, now: fetchedAt)
            : nil

        let mergedUpdate: ChatGPTQuotaUpdate
        if let bodyUpdate, bodyUpdate.hasAnyWindowData {
            mergedUpdate = ChatGPTQuotaUpdate(
                primaryWindow: bodyUpdate.primaryWindow,
                secondaryWindow: bodyUpdate.secondaryWindow,
                planType: bodyUpdate.planType ?? headerUpdate.planType,
                email: bodyUpdate.email ?? headerUpdate.email
            )
        } else {
            mergedUpdate = ChatGPTQuotaUpdate(
                primaryWindow: bodyUpdate?.primaryWindow ?? headerUpdate.primaryWindow,
                secondaryWindow: bodyUpdate?.secondaryWindow ?? headerUpdate.secondaryWindow,
                clearsPrimaryWindow: headerUpdate.clearsPrimaryWindow,
                clearsSecondaryWindow: headerUpdate.clearsSecondaryWindow,
                planType: bodyUpdate?.planType ?? headerUpdate.planType,
                email: bodyUpdate?.email ?? headerUpdate.email
            )
        }

        return ChatGPTUsageFetchResult(
            statusCode: httpResponse.statusCode,
            data: data,
            headerUpdate: headerUpdate,
            mergedUpdate: mergedUpdate,
            effectiveAccessToken: credential.accessToken,
            fetchedAt: fetchedAt
        )
    }

    private static func performGET(
        url: URL,
        credential: ChatGPTOAuthCredential,
        sessionConfiguration: URLSessionConfiguration,
        timeoutInterval: TimeInterval?
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let timeoutInterval {
            request.timeoutInterval = timeoutInterval
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        ChatGPTCodexAdapter.applyCodexHeaders(
            to: &request,
            accessToken: credential.accessToken,
            accountID: credential.accountID
        )

        let session = URLSession(configuration: sessionConfiguration)
        defer { session.finishTasksAndInvalidate() }

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        return (data, httpResponse)
    }
}
