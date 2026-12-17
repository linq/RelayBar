import Foundation

public struct ChatGPTAuthenticatedAccount: Sendable, Equatable {
    public let account: ChatGPTAccountConfig
    public let credential: ChatGPTOAuthCredential

    public init(account: ChatGPTAccountConfig, credential: ChatGPTOAuthCredential) {
        self.account = account
        self.credential = credential
    }
}

public enum CodexAuthImporterError: Error, Sendable, Equatable {
    case fileNotFound(String)
    case unreadableFile(String)
    case invalidJSON
    case missingAccessToken
}

public enum CodexAuthImporter {
    public static var defaultAuthFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("auth.json")
    }

    /// Reads an existing Codex CLI auth.json file without modifying it and converts
    /// it into a RelayBar ChatGPT account config + OAuth credential pair.
    public static func importAccount(
        from fileURL: URL = defaultAuthFileURL,
        baseURL: URL = ChatGPTAccountConfig.defaultBaseURL,
        usageURL: URL? = nil
    ) throws -> ChatGPTAuthenticatedAccount {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw CodexAuthImporterError.fileNotFound(fileURL.path)
        }

        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw CodexAuthImporterError.unreadableFile(error.localizedDescription)
        }

        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw CodexAuthImporterError.invalidJSON
        }

        let tokensDict = (root["tokens"] as? [String: Any]) ?? root
        guard let rawAccessToken = tokensDict["access_token"] as? String else {
            throw CodexAuthImporterError.missingAccessToken
        }
        let accessToken = rawAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty else {
            throw CodexAuthImporterError.missingAccessToken
        }

        let refreshToken = nonEmpty(tokensDict["refresh_token"] as? String)
        let idToken = nonEmpty(tokensDict["id_token"] as? String)
        let explicitAccountID = nonEmpty(tokensDict["account_id"] as? String)
            ?? nonEmpty(root["account_id"] as? String)

        let claims = ChatGPTJWTInspector.extractClaims(idToken: idToken, accessToken: accessToken)
        let chatGPTAccountID = explicitAccountID ?? claims.accountID
        let email = claims.email
        let planType = claims.planType
        let expiresAt = claims.expiresAt

        let stableID = deriveAccountID(chatGPTAccountID: chatGPTAccountID, email: email)
        let displayName = email
            ?? chatGPTAccountID.map { "ChatGPT (\($0.prefix(8)))" }
            ?? "ChatGPT Codex"

        let account = ChatGPTAccountConfig(
            id: stableID,
            displayName: displayName,
            email: email,
            planType: planType,
            baseURL: baseURL,
            usageURL: usageURL,
            isEnabled: true,
            models: []
        )

        let credential = ChatGPTOAuthCredential(
            accessToken: accessToken,
            refreshToken: refreshToken,
            accountID: chatGPTAccountID,
            expiresAt: expiresAt
        )

        return ChatGPTAuthenticatedAccount(account: account, credential: credential)
    }

    static func deriveAccountID(chatGPTAccountID: String?, email: String?) -> String {
        if let chatGPTAccountID, !chatGPTAccountID.isEmpty {
            return "chatgpt-\(sanitizeIdentifier(chatGPTAccountID))"
        }
        if let email, !email.isEmpty {
            return "chatgpt-\(sanitizeIdentifier(email.lowercased()))"
        }
        return "chatgpt-\(UUID().uuidString.lowercased())"
    }

    private static func sanitizeIdentifier(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let scalars = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars)
        return collapsed.isEmpty ? UUID().uuidString.lowercased() : collapsed
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
