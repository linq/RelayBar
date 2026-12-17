import Foundation

public enum ChatGPTCodexAdapter {
    public static let defaultOriginator = "codex_cli_rs"

    /// Resolves the Codex HTTP Responses URL from a ChatGPT account baseURL
    /// (default `https://chatgpt.com/backend-api/codex`) and a local forwarded URI
    /// (such as `/v1/responses` or `/v1/responses?...`), stripping `/v1` so requests hit `<baseURL>/responses`.
    public static func resolveResponsesHTTPURL(baseURL: URL, forwardedURI: String) -> URL? {
        var baseString = baseURL.absoluteString
        while baseString.hasSuffix("/") {
            baseString.removeLast()
        }

        var normalizedURI = forwardedURI.hasPrefix("/") ? forwardedURI : "/\(forwardedURI)"
        if normalizedURI.hasPrefix("/v1/") {
            normalizedURI = String(normalizedURI.dropFirst(3))
        } else if normalizedURI == "/v1" {
            normalizedURI = ""
        }

        if baseString.hasSuffix("/responses") && normalizedURI.hasPrefix("/responses") {
            normalizedURI = String(normalizedURI.dropFirst("/responses".count))
        }

        return URL(string: baseString + normalizedURI)
    }

    /// Resolves the Codex WebSocket Responses URL (`wss://` or `ws://`) for Ticket 06.
    public static func resolveResponsesWebSocketURL(baseURL: URL, forwardedURI: String) -> URL? {
        guard let httpURL = resolveResponsesHTTPURL(baseURL: baseURL, forwardedURI: forwardedURI),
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

    /// Resolves the ChatGPT quota usage endpoint (`https://chatgpt.com/backend-api/wham/usage` by default),
    /// deriving from `account.baseURL` when `account.usageURL` is not explicitly overridden.
    public static func resolveUsageURL(for account: ChatGPTAccountConfig) -> URL? {
        if let override = account.usageURL {
            return override
        }
        guard var components = URLComponents(url: account.baseURL, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var path = components.path
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if path.hasSuffix("/codex") {
            path = String(path.dropLast("/codex".count)) + "/wham/usage"
        } else if path.hasSuffix("/backend-api") {
            path += "/wham/usage"
        } else if path.isEmpty {
            path = "/backend-api/wham/usage"
        } else {
            path += "/wham/usage"
        }
        components.path = path
        components.query = nil
        components.fragment = nil
        return components.url
    }

    /// Applies ChatGPT Codex required headers (`Authorization`, `chatgpt-account-id`, `originator`)
    /// while preserving an explicit client-provided `originator` if present.
    public static func applyCodexHeaders(
        to request: inout URLRequest,
        accessToken: String,
        accountID: String?,
        incomingHeaders: [(String, String)] = []
    ) {
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if let accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "chatgpt-account-id")
        }
        let hasClientOriginator = incomingHeaders.contains {
            $0.0.caseInsensitiveCompare("originator") == .orderedSame
                && !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !hasClientOriginator && request.value(forHTTPHeaderField: "originator") == nil {
            request.setValue(defaultOriginator, forHTTPHeaderField: "originator")
        }
    }
}
