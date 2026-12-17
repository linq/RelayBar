import Foundation

enum FailoverReason: String, Sendable, Equatable {
    case rateLimited = "rate_limited"
    case quotaExhausted = "quota_exhausted"
    case unauthorized = "unauthorized"
}

enum FailoverDecision: Sendable, Equatable {
    case doNotFailover
    case failover(reason: FailoverReason, cooldownUntil: Date)
}

enum FailoverClassifier {
    static let defaultCooldownSeconds: TimeInterval = 60

    private static let quotaErrorCodes: Set<String> = [
        "insufficient_quota",
        "quota_exceeded",
        "usage_limit_reached",
        "rate_limit_exceeded",
        "billing_hard_limit_reached",
        "allocation_quota_exceeded",
        "allocationquota.freetieronly",
        "arrearage",
        "throttling",
        "throttling.ratequota",
        "throttling.allocationquota",
    ]

    private static let quotaMessageSubstrings: [String] = [
        "insufficient_quota",
        "insufficient quota",
        "quota_exceeded",
        "quota exceeded",
        "quota exhausted",
        "exceeded your current quota",
        "usage_limit_reached",
        "usage limit",
        "billing_hard_limit_reached",
        "credit balance is too low",
        "allocationquota",
        "free tier of the model has been exhausted",
    ]

    static func classify(
        statusCode: Int,
        headers: [(String, String)],
        body: Data,
        now: Date
    ) -> FailoverDecision {
        guard statusCode >= 400 else {
            return .doNotFailover
        }

        let reason: FailoverReason?
        switch statusCode {
        case 429:
            reason = .rateLimited
        case 401:
            reason = .unauthorized
        case 402:
            reason = .quotaExhausted
        default:
            if isExplicitQuotaExhausted(headers: headers, body: body) {
                reason = .quotaExhausted
            } else {
                reason = nil
            }
        }

        guard let reason else {
            return .doNotFailover
        }

        let cooldownUntil = parseCooldownUntil(
            headers: headers,
            body: body,
            now: now,
            defaultSeconds: defaultCooldownSeconds
        )
        return .failover(reason: reason, cooldownUntil: cooldownUntil)
    }

    static func parseCooldownUntil(
        headers: [(String, String)],
        body: Data,
        now: Date,
        defaultSeconds: TimeInterval = defaultCooldownSeconds
    ) -> Date {
        // 1. Retry-After header (delta-seconds or RFC 7231 HTTP-date)
        if let retryAfter = headerValue("Retry-After", in: headers) {
            if let seconds = parsePositiveDouble(retryAfter) {
                return now.addingTimeInterval(seconds)
            }
            if let date = parseHTTPDate(retryAfter), date > now {
                return date
            }
        }

        // 2. Codex quota reset headers
        let reachedType = headerValue("x-codex-rate-limit-reached-type", in: headers)?.lowercased()
        let preferSecondary = reachedType?.contains("secondary") == true
        let codexAfterKeys = preferSecondary
            ? ["x-codex-secondary-reset-after-seconds", "x-codex-primary-reset-after-seconds"]
            : ["x-codex-primary-reset-after-seconds", "x-codex-secondary-reset-after-seconds"]
        for key in codexAfterKeys {
            if let raw = headerValue(key, in: headers), let seconds = parsePositiveDouble(raw) {
                return now.addingTimeInterval(seconds)
            }
        }

        let codexResetAtKeys = preferSecondary
            ? ["x-codex-secondary-reset-at", "x-codex-primary-reset-at"]
            : ["x-codex-primary-reset-at", "x-codex-secondary-reset-at"]
        for key in codexResetAtKeys {
            if let raw = headerValue(key, in: headers), let date = parseTimestampOrDate(raw, now: now), date > now {
                return date
            }
        }

        // 3. Standard / OpenAI rate-limit reset headers
        for key in ["x-ratelimit-reset-requests", "x-ratelimit-reset-tokens", "x-ratelimit-reset"] {
            if let raw = headerValue(key, in: headers) {
                if let duration = parseGoStyleDuration(raw), duration > 0 {
                    return now.addingTimeInterval(duration)
                }
                if let date = parseTimestampOrDate(raw, now: now), date > now {
                    return date
                }
                if let seconds = parsePositiveDouble(raw) {
                    return now.addingTimeInterval(seconds)
                }
            }
        }

        // 4. Optional JSON body reset hints (e.g., Codex error.resets_at / resets_in_seconds)
        if let bodyDate = parseResetFromJSONBody(body, now: now), bodyDate > now {
            return bodyDate
        }

        return now.addingTimeInterval(defaultSeconds)
    }

    private static func isExplicitQuotaExhausted(headers: [(String, String)], body: Data) -> Bool {
        if let reachedType = headerValue("x-codex-rate-limit-reached-type", in: headers),
           !reachedType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }

        guard !body.isEmpty else { return false }

        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            var candidateCodes: [String] = []
            var candidateMessages: [String] = []

            if let errorDict = json["error"] as? [String: Any] {
                if let code = errorDict["code"] as? String { candidateCodes.append(code) }
                if let type = errorDict["type"] as? String { candidateCodes.append(type) }
                if let message = errorDict["message"] as? String { candidateMessages.append(message) }
            }
            if let code = json["code"] as? String { candidateCodes.append(code) }
            if let type = json["type"] as? String { candidateCodes.append(type) }
            if let message = json["message"] as? String { candidateMessages.append(message) }

            for code in candidateCodes {
                let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if quotaErrorCodes.contains(normalized) {
                    return true
                }
            }
            for message in candidateMessages {
                let normalized = message.lowercased()
                if quotaMessageSubstrings.contains(where: { normalized.contains($0) }) {
                    return true
                }
            }
        }

        let rawText = String(decoding: body.prefix(4096), as: UTF8.self).lowercased()
        return quotaMessageSubstrings.contains(where: { rawText.contains($0) })
    }

    private static func parseResetFromJSONBody(_ body: Data, now: Date) -> Date? {
        guard !body.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else {
            return nil
        }

        let containers: [[String: Any]] = [
            json["error"] as? [String: Any],
            json,
        ].compactMap { $0 }

        for dict in containers {
            for key in ["resets_in_seconds", "reset_after_seconds", "retry_after"] {
                if let seconds = doubleValue(dict[key]), seconds > 0 {
                    return now.addingTimeInterval(seconds)
                }
            }
            for key in ["resets_at", "reset_at"] {
                if let epoch = doubleValue(dict[key]), epoch > 1_000_000_000 {
                    let date = Date(timeIntervalSince1970: epoch)
                    if date > now { return date }
                } else if let str = dict[key] as? String,
                          let date = parseTimestampOrDate(str, now: now),
                          date > now
                {
                    return date
                }
            }
        }
        return nil
    }

    private static func headerValue(_ name: String, in headers: [(String, String)]) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parsePositiveDouble(_ raw: String) -> TimeInterval? {
        guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite,
              value > 0
        else {
            return nil
        }
        return value
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    private static func parseTimestampOrDate(_ raw: String, now: Date) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let numeric = Double(trimmed), numeric.isFinite {
            // Distinguish Unix epoch seconds (or milliseconds) from small relative durations.
            if numeric > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: numeric / 1000.0)
            }
            if numeric > 1_000_000_000 {
                return Date(timeIntervalSince1970: numeric)
            }
            return nil
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: trimmed) {
            return date
        }
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        if let date = isoBasic.date(from: trimmed) {
            return date
        }
        return parseHTTPDate(trimmed)
    }

    private static func parseHTTPDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) {
                return date
            }
        }
        return nil
    }

    /// Parses Go-style rate-limit durations like "500ms", "30s", "1m30s", "2h5m10s".
    private static func parseGoStyleDuration(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return nil }
        guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)(ms|s|m|h)"#) else {
            return nil
        }
        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let matches = regex.matches(in: trimmed, range: nsRange)
        guard !matches.isEmpty else { return nil }

        // Ensure the whole string consists only of matched duration segments.
        var matchedLength = 0
        var totalSeconds: TimeInterval = 0
        for match in matches {
            matchedLength += match.range.length
            guard let numRange = Range(match.range(at: 1), in: trimmed),
                  let unitRange = Range(match.range(at: 2), in: trimmed),
                  let num = Double(trimmed[numRange])
            else {
                return nil
            }
            switch trimmed[unitRange] {
            case "ms": totalSeconds += num / 1000.0
            case "s": totalSeconds += num
            case "m": totalSeconds += num * 60.0
            case "h": totalSeconds += num * 3600.0
            default: return nil
            }
        }
        guard matchedLength == trimmed.utf16.count else { return nil }
        return totalSeconds
    }
}
