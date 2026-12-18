import Foundation

enum ChatGPTQuotaParser {
    static func parseResponseHeaders(
        _ headers: [(String, String)],
        now: Date
    ) -> ChatGPTQuotaUpdate {
        let reachedType = headerValue("x-codex-rate-limit-reached-type", in: headers)?.lowercased()
        let primaryReached: Bool? = reachedType.map { $0.contains("primary") || $0.contains("both") || $0 == "all" }
        let secondaryReached: Bool? = reachedType.map { $0.contains("secondary") || $0.contains("both") || $0 == "all" }

        let primary = parseHeaderWindow(
            prefix: "x-codex-primary",
            headers: headers,
            limitReached: primaryReached,
            now: now
        )
        let secondary = parseHeaderWindow(
            prefix: "x-codex-secondary",
            headers: headers,
            limitReached: secondaryReached,
            now: now
        )
        let clearsPrimary = primary == nil && hasExplicitDisabledHeaderWindow(prefix: "x-codex-primary", headers: headers)
        let clearsSecondary = secondary == nil && hasExplicitDisabledHeaderWindow(prefix: "x-codex-secondary", headers: headers)
        let planType = headerValue("x-codex-plan-type", in: headers)

        return ChatGPTQuotaUpdate(
            primaryWindow: primary,
            secondaryWindow: secondary,
            clearsPrimaryWindow: clearsPrimary,
            clearsSecondaryWindow: clearsSecondary,
            planType: planType,
            email: nil
        )
    }

    static func parseUsageJSON(
        _ data: Data,
        now: Date
    ) -> ChatGPTQuotaUpdate? {
        guard !data.isEmpty,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return nil
        }

        let planType = nonEmptyString(root["plan_type"]) ?? nonEmptyString(root["planType"])
        let email = nonEmptyString(root["email"])

        let rateLimitDict = (root["rate_limit"] as? [String: Any])
            ?? (root["rateLimit"] as? [String: Any])
        let parentLimitReached = boolValue(rateLimitDict?["limit_reached"])
            ?? boolValue(rateLimitDict?["limitReached"])

        let primaryDict = (rateLimitDict?["primary_window"] as? [String: Any])
            ?? (rateLimitDict?["primaryWindow"] as? [String: Any])
            ?? (root["primary_window"] as? [String: Any])
            ?? (root["primaryWindow"] as? [String: Any])
        let secondaryDict = (rateLimitDict?["secondary_window"] as? [String: Any])
            ?? (rateLimitDict?["secondaryWindow"] as? [String: Any])
            ?? (root["secondary_window"] as? [String: Any])
            ?? (root["secondaryWindow"] as? [String: Any])

        let primaryWindow = primaryDict.flatMap {
            parseJSONWindow($0, fallbackLimitReached: parentLimitReached, now: now)
        }
        let secondaryWindow = secondaryDict.flatMap {
            parseJSONWindow($0, fallbackLimitReached: parentLimitReached, now: now)
        }

        let update = ChatGPTQuotaUpdate(
            primaryWindow: primaryWindow,
            secondaryWindow: secondaryWindow,
            planType: planType,
            email: email
        )
        guard update.hasAnyWindowData || update.planType != nil || update.email != nil else {
            return nil
        }
        return update
    }

    private static func parseJSONWindow(
        _ dict: [String: Any],
        fallbackLimitReached: Bool?,
        now: Date
    ) -> ChatGPTQuotaWindow? {
        let usedPercent = doubleValue(dict["used_percent"]) ?? doubleValue(dict["usedPercent"])
        let remainingPercent = doubleValue(dict["remaining_percent"]) ?? doubleValue(dict["remainingPercent"])

        let rawWindowMinutes = intValue(dict["window_minutes"]) ?? intValue(dict["windowMinutes"])
        if let rawWindowMinutes, rawWindowMinutes <= 0 {
            return nil
        }

        let rawWindowSeconds = doubleValue(dict["limit_window_seconds"])
            ?? doubleValue(dict["limitWindowSeconds"])
            ?? doubleValue(dict["window_seconds"])
        if rawWindowMinutes == nil, let rawWindowSeconds, rawWindowSeconds <= 0 {
            return nil
        }

        let windowMinutes: Int? = {
            if let mins = rawWindowMinutes {
                return mins
            }
            if let seconds = rawWindowSeconds {
                return max(1, Int((seconds / 60.0).rounded()))
            }
            return nil
        }()

        let resetAfterSeconds = doubleValue(dict["reset_after_seconds"])
            ?? doubleValue(dict["resetAfterSeconds"])

        let parsedResetAt: Date? = {
            let raw = dict["reset_at"] ?? dict["resetAt"] ?? dict["resets_at"]
            if let numeric = doubleValue(raw), numeric.isFinite {
                if numeric > 1_000_000_000_000 {
                    return Date(timeIntervalSince1970: numeric / 1000.0)
                }
                if numeric > 1_000_000_000 {
                    return Date(timeIntervalSince1970: numeric)
                }
            }
            if let str = raw as? String {
                return parseTimestampOrDate(str)
            }
            return nil
        }()

        let resetAt = parsedResetAt ?? resetAfterSeconds.map { now.addingTimeInterval($0) }
        let limitReached = boolValue(dict["limit_reached"])
            ?? boolValue(dict["limitReached"])
            ?? fallbackLimitReached

        guard usedPercent != nil
            || remainingPercent != nil
            || windowMinutes != nil
            || resetAt != nil
            || resetAfterSeconds != nil
        else {
            return nil
        }

        return ChatGPTQuotaWindow(
            usedPercent: usedPercent,
            remainingPercent: remainingPercent,
            windowMinutes: windowMinutes,
            resetAt: resetAt,
            resetAfterSeconds: resetAfterSeconds,
            limitReached: limitReached
        )
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d.isFinite ? d : nil }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber {
            // Avoid accidentally coercing JSON Bool to 0/1
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String { return parseDouble(s) }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = doubleValue(value) { return Int(d.rounded()) }
        return nil
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() {
            return n.boolValue
        }
        return nil
    }

    private static func parseHeaderWindow(
        prefix: String,
        headers: [(String, String)],
        limitReached: Bool?,
        now: Date
    ) -> ChatGPTQuotaWindow? {
        let usedPercent = headerValue("\(prefix)-used-percent", in: headers).flatMap(parseDouble)
        let remainingPercent = headerValue("\(prefix)-remaining-percent", in: headers).flatMap(parseDouble)
        let windowMinutes = headerValue("\(prefix)-window-minutes", in: headers).flatMap(parseInt)
        if let windowMinutes, windowMinutes <= 0 {
            return nil
        }
        let resetAfterSeconds = headerValue("\(prefix)-reset-after-seconds", in: headers).flatMap(parseDouble)
        let parsedResetAt = headerValue("\(prefix)-reset-at", in: headers).flatMap(parseTimestampOrDate)
        let resetAt = parsedResetAt ?? resetAfterSeconds.map { now.addingTimeInterval($0) }

        guard usedPercent != nil
            || remainingPercent != nil
            || windowMinutes != nil
            || resetAt != nil
            || resetAfterSeconds != nil
        else {
            return nil
        }

        return ChatGPTQuotaWindow(
            usedPercent: usedPercent,
            remainingPercent: remainingPercent,
            windowMinutes: windowMinutes,
            resetAt: resetAt,
            resetAfterSeconds: resetAfterSeconds,
            limitReached: limitReached
        )
    }

    private static func hasExplicitDisabledHeaderWindow(
        prefix: String,
        headers: [(String, String)]
    ) -> Bool {
        guard let windowMinutes = headerValue("\(prefix)-window-minutes", in: headers).flatMap(parseInt) else {
            return false
        }
        return windowMinutes <= 0
    }

    static func parseTimestampOrDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let numeric = Double(trimmed), numeric.isFinite {
            if numeric > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: numeric / 1000.0)
            }
            if numeric > 1_000_000_000 {
                return Date(timeIntervalSince1970: numeric)
            }
            return nil
        }
        let isoFractional = ISO8601DateFormatter()
        isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoFractional.date(from: trimmed) {
            return date
        }
        let isoBasic = ISO8601DateFormatter()
        isoBasic.formatOptions = [.withInternetDateTime]
        return isoBasic.date(from: trimmed)
    }

    private static func headerValue(_ name: String, in headers: [(String, String)]) -> String? {
        guard let raw = headers.first(where: { $0.0.caseInsensitiveCompare(name) == .orderedSame })?.1 else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseDouble(_ raw: String) -> Double? {
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    private static func parseInt(_ raw: String) -> Int? {
        if let i = Int(raw) { return i }
        if let d = Double(raw), d.isFinite { return Int(d.rounded()) }
        return nil
    }
}
