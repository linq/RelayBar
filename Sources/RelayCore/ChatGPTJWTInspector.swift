import Foundation

struct ChatGPTJWTClaims: Sendable, Equatable {
    let email: String?
    let accountID: String?
    let planType: String?
    let expiresAt: Date?
}

enum ChatGPTJWTInspector {
    static func extractClaims(
        idToken: String? = nil,
        accessToken: String? = nil
    ) -> ChatGPTJWTClaims {
        let idPayload = idToken.flatMap(decodePayload)
        let accessPayload = accessToken.flatMap(decodePayload)

        let idAuth = idPayload?["https://api.openai.com/auth"] as? [String: Any]
        let accessAuth = accessPayload?["https://api.openai.com/auth"] as? [String: Any]
        let accessProfile = accessPayload?["https://api.openai.com/profile"] as? [String: Any]

        let email = nonEmptyString(idPayload?["email"])
            ?? nonEmptyString(accessProfile?["email"])
            ?? nonEmptyString(accessPayload?["email"])

        let accountID = nonEmptyString(accessAuth?["chatgpt_account_id"])
            ?? nonEmptyString(idAuth?["chatgpt_account_id"])

        let planType = nonEmptyString(idAuth?["chatgpt_plan_type"])
            ?? nonEmptyString(accessAuth?["chatgpt_plan_type"])

        let expSeconds = doubleValue(accessPayload?["exp"]) ?? doubleValue(idPayload?["exp"])
        let expiresAt = expSeconds.map { Date(timeIntervalSince1970: $0) }

        return ChatGPTJWTClaims(
            email: email,
            accountID: accountID,
            planType: planType,
            expiresAt: expiresAt
        )
    }

    static func decodePayload(_ jwt: String) -> [String: Any]? {
        let segments = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count >= 2 else { return nil }
        guard let data = base64URLDecode(String(segments[1])) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func base64URLDecode(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s) }
        return nil
    }
}
