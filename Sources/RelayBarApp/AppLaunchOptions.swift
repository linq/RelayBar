import AppKit
import Foundation
import RelayCore

enum AppearanceOverride: String, Sendable {
    case light
    case dark

    var nsAppearance: NSAppearance? {
        switch self {
        case .light:
            return NSAppearance(named: .aqua)
        case .dark:
            return NSAppearance(named: .darkAqua)
        }
    }
}

enum DemoGatewayState: String, Sendable {
    case running
    case active
    case stopped
}

struct AppLaunchOptions: Sendable {
    var appearanceOverride: AppearanceOverride?
    var openPanelOnLaunch: Bool
    var openWindowOnLaunch: Bool
    var useDemoData: Bool
    var demoFiveHourQuota: Double?
    var demoGatewayState: DemoGatewayState
    var exportIconSheetPath: String?
    var exportSnapshotsDirectory: String?

    static func parse(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppLaunchOptions {
        var appearance: AppearanceOverride?
        if let envAppearance = environment["RELAYBAR_APPEARANCE"]?.lowercased() {
            appearance = AppearanceOverride(rawValue: envAppearance)
        }

        var openPanel = environment["RELAYBAR_OPEN_PANEL"] == "1"
        var openWindow = environment["RELAYBAR_OPEN_WINDOW"] == "1"
        var useDemoData = environment["RELAYBAR_DEMO_DATA"] == "1"
        var demoQuota = environment["RELAYBAR_DEMO_QUOTA"].flatMap(Double.init)
        var demoState = environment["RELAYBAR_DEMO_STATE"]
            .flatMap { DemoGatewayState(rawValue: $0.lowercased()) } ?? .active
        var exportIconSheetPath: String? = environment["RELAYBAR_EXPORT_ICON_SHEET"]
        var exportSnapshotsDirectory: String? = environment["RELAYBAR_EXPORT_SNAPSHOTS"]

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--appearance":
                if index + 1 < arguments.count {
                    appearance = AppearanceOverride(rawValue: arguments[index + 1].lowercased())
                    index += 1
                }
            case "--open-panel":
                openPanel = true
            case "--open-window":
                openWindow = true
            case "--demo-data":
                useDemoData = true
            case "--demo-quota":
                if index + 1 < arguments.count {
                    demoQuota = Double(arguments[index + 1])
                    index += 1
                }
            case "--demo-state":
                if index + 1 < arguments.count,
                   let parsed = DemoGatewayState(rawValue: arguments[index + 1].lowercased()) {
                    demoState = parsed
                    index += 1
                }
            case "--export-icon-sheet":
                if index + 1 < arguments.count {
                    exportIconSheetPath = arguments[index + 1]
                    index += 1
                }
            case "--export-snapshots":
                if index + 1 < arguments.count {
                    exportSnapshotsDirectory = arguments[index + 1]
                    index += 1
                }
            default:
                break
            }
            index += 1
        }

        return AppLaunchOptions(
            appearanceOverride: appearance,
            openPanelOnLaunch: openPanel,
            openWindowOnLaunch: openWindow,
            useDemoData: useDemoData,
            demoFiveHourQuota: demoQuota,
            demoGatewayState: demoState,
            exportIconSheetPath: exportIconSheetPath,
            exportSnapshotsDirectory: exportSnapshotsDirectory
        )
    }
}

enum DemoSnapshotFactory {
    static func makeSnapshot(
        fiveHourRemaining: Double?,
        state: DemoGatewayState,
        now: Date = Date()
    ) -> RelayStatusSnapshot {
        let isRunning = state != .stopped
        let primaryRemaining = fiveHourRemaining ?? 82.0

        let primaryAccount = ChatGPTAccountQuotaSnapshot(
            accountID: "acct-pro-main",
            displayName: "linq@work",
            email: "linq@work.dev",
            planType: "Pro",
            isPrimary: true,
            primaryWindow: ChatGPTQuotaWindow(
                remainingPercent: primaryRemaining,
                windowMinutes: 300,
                resetAt: now.addingTimeInterval(2 * 3600 + 14 * 60),
                limitReached: primaryRemaining <= 0.0
            ),
            secondaryWindow: ChatGPTQuotaWindow(
                remainingPercent: 64.0,
                windowMinutes: 10080,
                resetAt: now.addingTimeInterval(4 * 86400 + 6 * 3600),
                limitReached: false
            ),
            lastRefreshedAt: now.addingTimeInterval(-42),
            source: .responseHeaders,
            lastError: nil
        )

        let backupAccount = ChatGPTAccountQuotaSnapshot(
            accountID: "acct-plus-backup",
            displayName: "linq@personal",
            email: "linq@personal.me",
            planType: "Plus",
            isPrimary: false,
            primaryWindow: ChatGPTQuotaWindow(
                remainingPercent: 14.0,
                windowMinutes: 300,
                resetAt: now.addingTimeInterval(47 * 60),
                limitReached: false
            ),
            secondaryWindow: ChatGPTQuotaWindow(
                remainingPercent: 41.0,
                windowMinutes: 10080,
                resetAt: now.addingTimeInterval(2 * 86400 + 11 * 3600),
                limitReached: false
            ),
            lastRefreshedAt: now.addingTimeInterval(-120),
            source: .usageAPI,
            lastError: nil
        )

        let inFlight: [InFlightRequestSnapshot] = state == .active
            ? [
                InFlightRequestSnapshot(
                    id: "req-live-01",
                    startedAt: now.addingTimeInterval(-2.4),
                    protocolKind: .openAIResponses,
                    transport: .websocket,
                    isStreaming: true,
                    route: "/v1/responses",
                    upstreamType: .chatGPT,
                    accountID: "acct-pro-main",
                    requestedModel: "gpt-5.3-codex"
                )
            ]
            : []

        let recent: [RequestMetricRecord] = [
            RequestMetricRecord(
                id: "req-01",
                createdAt: now.addingTimeInterval(-18),
                protocolKind: .openAIResponses,
                transport: .http,
                isStreaming: true,
                route: "/v1/responses",
                upstreamType: .chatGPT,
                accountID: "acct-pro-main",
                requestedModel: "gpt-5.3-codex",
                mappedModel: "gpt-5.3-codex",
                statusCode: 200,
                inputTokens: 4820,
                outputTokens: 612,
                cachedTokens: 3200,
                ttftMs: 410,
                durationMs: 9240,
                tokensPerSecond: 69.3,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-02",
                createdAt: now.addingTimeInterval(-95),
                protocolKind: .anthropicMessages,
                transport: .http,
                isStreaming: true,
                route: "/bailian/anthropic/v1/messages",
                upstreamType: .bailian,
                accountID: "bailian-cn",
                requestedModel: "claude-sonnet-4-5",
                mappedModel: "qwen3-coder-plus",
                statusCode: 200,
                inputTokens: 12400,
                outputTokens: 940,
                cachedTokens: nil,
                cacheCreationTokens: 0,
                cacheReadTokens: 8600,
                ttftMs: 620,
                durationMs: 14900,
                tokensPerSecond: 65.8,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-03",
                createdAt: now.addingTimeInterval(-240),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: true,
                route: "/openai/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "openai-main",
                requestedModel: "gpt-4.1",
                mappedModel: "gpt-4.1",
                statusCode: 200,
                inputTokens: 1580,
                outputTokens: 284,
                cachedTokens: 0,
                ttftMs: 315,
                durationMs: 4180,
                tokensPerSecond: 73.5,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-04",
                createdAt: now.addingTimeInterval(-510),
                protocolKind: .openAIResponses,
                transport: .http,
                isStreaming: false,
                route: "/v1/responses",
                upstreamType: .chatGPT,
                accountID: "acct-pro-main",
                requestedModel: "gpt-5.3-codex",
                mappedModel: "gpt-5.3-codex",
                statusCode: 200,
                inputTokens: 920,
                outputTokens: 145,
                cachedTokens: 512,
                ttftMs: nil,
                durationMs: 2810,
                tokensPerSecond: 51.6,
                tokensPerSecondBasis: .nonStreamingTotalDuration,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-05",
                createdAt: now.addingTimeInterval(-890),
                protocolKind: .anthropicMessages,
                transport: .http,
                isStreaming: true,
                route: "/bailian/anthropic/v1/messages",
                upstreamType: .bailian,
                accountID: "bailian-cn",
                requestedModel: "qwen3-coder-plus",
                mappedModel: "qwen3-coder-plus",
                statusCode: 429,
                inputTokens: nil,
                outputTokens: nil,
                cachedTokens: nil,
                ttftMs: nil,
                durationMs: 185,
                tokensPerSecond: nil,
                tokensPerSecondBasis: nil,
                errorSummary: "Upstream rate limit exceeded (429)"
            ),
            RequestMetricRecord(
                id: "req-06",
                createdAt: now.addingTimeInterval(-1420),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: true,
                route: "/openai/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "openai-main",
                requestedModel: "o4-mini",
                mappedModel: "o4-mini",
                statusCode: 200,
                inputTokens: nil,
                outputTokens: nil,
                cachedTokens: nil,
                ttftMs: 540,
                durationMs: 5300,
                tokensPerSecond: nil,
                tokensPerSecondBasis: nil,
                errorSummary: nil
            ),
        ]

        return RelayStatusSnapshot(
            isRunning: isRunning,
            host: "127.0.0.1",
            port: isRunning ? 8787 : nil,
            version: RelayCoreVersion.current,
            generatedAt: now,
            inFlightRequests: inFlight,
            recentRequests: recent,
            todaySummary: TodayMetricsSummary(
                requestCount: 28,
                successCount: 27,
                errorCount: 1,
                inputTokens: 148_200,
                outputTokens: 21_450,
                cachedTokens: 64_900,
                averageTTFTMs: 448,
                averageTokensPerSecond: 67.4
            ),
            accountHealth: [],
            activeChatGPTAccountID: primaryAccount.accountID,
            chatGPTQuotas: [primaryAccount, backupAccount]
        )
    }
}
