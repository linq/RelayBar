import Foundation

enum ErrorSummarySanitizer {
    static let maxLength = 512

    private static let redactionPatterns: [(NSRegularExpression, String)] = {
        let specs: [(String, NSRegularExpression.Options, String)] = [
            (#"["']?authorization["']?\s*[:=]\s*["']?(?:(?:bearer|basic|token)\s+)?[^\s,"';}]+["']?"#, [.caseInsensitive], "[REDACTED]"),
            (#"\b(?:bearer|basic)\s+[A-Za-z0-9._~+/=-]+"#, [.caseInsensitive], "[REDACTED]"),
            (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#, [], "[REDACTED]"),
            (#"\b(?:sk|pk|rk)-[A-Za-z0-9._-]{8,}\b"#, [], "[REDACTED]"),
            (#"["']?(?:x-api-key|api[_-]?key|access[_-]?token|refresh[_-]?token)["']?\s*[:=]\s*["']?[^\s,"';}]+["']?"#, [.caseInsensitive], "[REDACTED]"),
        ]
        return specs.compactMap { pattern, options, template in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
                return nil
            }
            return (regex, template)
        }
    }()

    static func buildSummary(
        statusCode: Int?,
        errorBody: Data,
        transportError: Error?,
        explicitMessage: String? = nil,
        knownSecrets: [String] = []
    ) -> String? {
        let isHTTPError = (statusCode ?? 0) >= 400
        guard transportError != nil || explicitMessage != nil || isHTTPError else {
            return nil
        }

        let rawMessage: String
        if let explicitMessage, !explicitMessage.isEmpty {
            rawMessage = explicitMessage
        } else if let transportError {
            rawMessage = transportError.localizedDescription
        } else if let extracted = extractMessageFromBody(errorBody), !extracted.isEmpty {
            rawMessage = extracted
        } else if let statusCode {
            rawMessage = "HTTP \(statusCode)"
        } else {
            rawMessage = "Request failed"
        }

        return sanitize(rawMessage, knownSecrets: knownSecrets)
    }

    static func sanitize(_ raw: String, knownSecrets: [String] = []) -> String {
        var text = raw
            .replacingOccurrences(of: #"[\r\n\t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" {2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        for secret in knownSecrets where !secret.isEmpty {
            text = text.replacingOccurrences(of: secret, with: "[REDACTED]")
        }

        for (regex, template) in redactionPatterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
        }

        if text.count > maxLength {
            text = String(text.prefix(maxLength - 3)) + "..."
        }
        return text
    }

    private static func extractMessageFromBody(_ body: Data) -> String? {
        guard !body.isEmpty else { return nil }
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let errorDict = json["error"] as? [String: Any],
               let message = errorDict["message"] as? String,
               !message.isEmpty
            {
                return message
            }
            if let errorString = json["error"] as? String, !errorString.isEmpty {
                return errorString
            }
            if let message = json["message"] as? String, !message.isEmpty {
                return message
            }
        }
        let decoded = String(decoding: body, as: UTF8.self)
        return decoded.isEmpty ? nil : decoded
    }
}
