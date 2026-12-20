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

#if DEBUG
enum DemoGatewayState: String, Sendable {
    case running
    case active
    case stopped
}
#endif

struct AppLaunchOptions: Sendable {
    var appearanceOverride: AppearanceOverride?
    var dataDirectoryPath: String?
    var cliUsageError: String?
    #if DEBUG
    var openPanelOnLaunch: Bool
    var openWindowOnLaunch: Bool
    var initialWindowTab: MainWindowTab
    var useDemoData: Bool
    var demoFiveHourQuota: Double?
    var demoGatewayState: DemoGatewayState
    var exportIconSheetPath: String?
    var exportSnapshotsDirectory: String?

    init(
        appearanceOverride: AppearanceOverride? = nil,
        openPanelOnLaunch: Bool = false,
        openWindowOnLaunch: Bool = false,
        initialWindowTab: MainWindowTab = .overview,
        useDemoData: Bool = false,
        demoFiveHourQuota: Double? = nil,
        demoGatewayState: DemoGatewayState = .active,
        exportIconSheetPath: String? = nil,
        exportSnapshotsDirectory: String? = nil,
        dataDirectoryPath: String? = nil,
        cliUsageError: String? = nil
    ) {
        self.appearanceOverride = appearanceOverride
        self.dataDirectoryPath = dataDirectoryPath
        self.cliUsageError = cliUsageError
        self.openPanelOnLaunch = openPanelOnLaunch
        self.openWindowOnLaunch = openWindowOnLaunch
        self.initialWindowTab = initialWindowTab
        self.useDemoData = useDemoData
        self.demoFiveHourQuota = demoFiveHourQuota
        self.demoGatewayState = demoGatewayState
        self.exportIconSheetPath = exportIconSheetPath
        self.exportSnapshotsDirectory = exportSnapshotsDirectory
    }
    #else
    init(
        appearanceOverride: AppearanceOverride? = nil,
        dataDirectoryPath: String? = nil,
        cliUsageError: String? = nil
    ) {
        self.appearanceOverride = appearanceOverride
        self.dataDirectoryPath = dataDirectoryPath
        self.cliUsageError = cliUsageError
    }
    #endif

    static func parse(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppLaunchOptions {
        var appearance: AppearanceOverride?
        if let envAppearance = environment["RELAYBAR_APPEARANCE"]?.lowercased() {
            appearance = AppearanceOverride(rawValue: envAppearance)
        }
        var dataDirectoryPath: String? = environment["RELAYBAR_DATA_DIR"]
        var cliUsageError: String?

        #if DEBUG
        var openPanel = environment["RELAYBAR_OPEN_PANEL"] == "1"
        var openWindow = environment["RELAYBAR_OPEN_WINDOW"] == "1"
        var initialWindowTab = environment["RELAYBAR_WINDOW_TAB"]
            .flatMap { MainWindowTab(rawValue: $0.lowercased()) } ?? .overview
        var useDemoData = environment["RELAYBAR_DEMO_DATA"] == "1"
        var demoQuota = environment["RELAYBAR_DEMO_QUOTA"].flatMap(Double.init)
        var demoState = environment["RELAYBAR_DEMO_STATE"]
            .flatMap { DemoGatewayState(rawValue: $0.lowercased()) } ?? .active
        var exportIconSheetPath: String? = environment["RELAYBAR_EXPORT_ICON_SHEET"]
        var exportSnapshotsDirectory: String? = environment["RELAYBAR_EXPORT_SNAPSHOTS"]
        #endif

        var index = 1
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--appearance":
                if index + 1 < arguments.count {
                    appearance = AppearanceOverride(rawValue: arguments[index + 1].lowercased())
                    index += 1
                }
            case "--data-dir":
                if index + 1 < arguments.count {
                    dataDirectoryPath = arguments[index + 1]
                    index += 1
                }
            #if DEBUG
            case "--open-panel":
                openPanel = true
            case "--open-window":
                openWindow = true
            case "--window-tab":
                if index + 1 < arguments.count,
                   let parsed = MainWindowTab(rawValue: arguments[index + 1].lowercased())
                {
                    initialWindowTab = parsed
                    index += 1
                }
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
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    exportIconSheetPath = arguments[index + 1]
                    index += 1
                } else {
                    cliUsageError = "error: --export-icon-sheet requires an output PNG path (e.g. swift run RelayBarApp -- --export-icon-sheet /tmp/icons.png)"
                }
            case "--export-snapshots":
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") {
                    exportSnapshotsDirectory = arguments[index + 1]
                    index += 1
                } else {
                    cliUsageError = "error: --export-snapshots requires an output directory path (e.g. swift run RelayBarApp -- --export-snapshots /tmp/relaybar-snapshots)"
                }
            #else
            case "--export-snapshots", "--export-icon-sheet":
                cliUsageError = "error: \(arg) is only available in Debug builds"
            #endif
            default:
                break
            }
            index += 1
        }

        #if DEBUG
        return AppLaunchOptions(
            appearanceOverride: appearance,
            openPanelOnLaunch: openPanel,
            openWindowOnLaunch: openWindow,
            initialWindowTab: initialWindowTab,
            useDemoData: useDemoData,
            demoFiveHourQuota: demoQuota,
            demoGatewayState: demoState,
            exportIconSheetPath: exportIconSheetPath,
            exportSnapshotsDirectory: exportSnapshotsDirectory,
            dataDirectoryPath: dataDirectoryPath,
            cliUsageError: cliUsageError
        )
        #else
        return AppLaunchOptions(
            appearanceOverride: appearance,
            dataDirectoryPath: dataDirectoryPath,
            cliUsageError: cliUsageError
        )
        #endif
    }
}

#if DEBUG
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
                reasoningTokens: 210,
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
                inputTokens: 1_548_200,
                outputTokens: 151_450,
                cachedTokens: 128_400_000,
                uncachedInputTokens: 1_512_000,
                cacheReadTokens: 128_400_000,
                cacheWriteTokens: 0,
                reasoningTokens: 46_200,
                estimatedCostUSD: 70.61,
                pricedRequestCount: 27,
                unpricedRequestCount: 0,
                averageTTFTMs: 448,
                medianTTFTMs: 3_000,
                ttftSampleCount: 24,
                averageTokensPerSecond: 67.4,
                streamingAverageTokensPerSecond: 38.2,
                streamingSpeedSampleCount: 22
            ),
            todaySummaryByUpstream: [
                .chatGPT: TodayMetricsSummary(
                    requestCount: 14,
                    successCount: 14,
                    errorCount: 0,
                    inputTokens: 960_000,
                    outputTokens: 92_400,
                    cachedTokens: 86_200_000,
                    uncachedInputTokens: 960_000,
                    cacheReadTokens: 86_200_000,
                    cacheWriteTokens: 0,
                    reasoningTokens: 34_800,
                    estimatedCostUSD: 44.18,
                    pricedRequestCount: 14,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 365,
                    medianTTFTMs: 2_600,
                    ttftSampleCount: 13,
                    averageTokensPerSecond: 74.2,
                    streamingAverageTokensPerSecond: 42.5,
                    streamingSpeedSampleCount: 12
                ),
                .bailian: TodayMetricsSummary(
                    requestCount: 9,
                    successCount: 8,
                    errorCount: 1,
                    inputTokens: 412_000,
                    outputTokens: 42_650,
                    cachedTokens: 36_800_000,
                    uncachedInputTokens: 412_000,
                    cacheReadTokens: 36_800_000,
                    cacheWriteTokens: 0,
                    reasoningTokens: 8_200,
                    estimatedCostUSD: 19.35,
                    pricedRequestCount: 8,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 590,
                    medianTTFTMs: 3_400,
                    ttftSampleCount: 7,
                    averageTokensPerSecond: 62.1,
                    streamingAverageTokensPerSecond: 33.4,
                    streamingSpeedSampleCount: 6
                ),
                .openAI: TodayMetricsSummary(
                    requestCount: 5,
                    successCount: 5,
                    errorCount: 0,
                    inputTokens: 176_200,
                    outputTokens: 16_400,
                    cachedTokens: 5_400_000,
                    uncachedInputTokens: 140_000,
                    cacheReadTokens: 5_400_000,
                    cacheWriteTokens: 0,
                    reasoningTokens: 3_200,
                    estimatedCostUSD: 7.08,
                    pricedRequestCount: 5,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 342,
                    medianTTFTMs: 1_850,
                    ttftSampleCount: 4,
                    averageTokensPerSecond: 68.5,
                    streamingAverageTokensPerSecond: 35.8,
                    streamingSpeedSampleCount: 4
                ),
            ],
            accountHealth: makeDemoAccountHealth(now: now),
            activeChatGPTAccountID: primaryAccount.accountID,
            chatGPTQuotas: [primaryAccount, backupAccount]
        )
    }

    static func makeDemoAccountHealth(now: Date = Date()) -> [AccountHealthSnapshot] {
        [
            AccountHealthSnapshot(
                upstreamType: .chatGPT,
                accountID: "acct-pro-main",
                isPrimary: true,
                status: .healthy
            ),
            AccountHealthSnapshot(
                upstreamType: .chatGPT,
                accountID: "acct-plus-backup",
                isPrimary: false,
                status: .coolingDown,
                cooldownUntil: now.addingTimeInterval(42),
                cooldownReason: "Rate limit 429",
                lastFailureStatusCode: 429,
                updatedAt: now.addingTimeInterval(-18)
            ),
            AccountHealthSnapshot(
                upstreamType: .openAI,
                accountID: "openai-main",
                isPrimary: true,
                status: .healthy
            ),
            AccountHealthSnapshot(
                upstreamType: .openAI,
                accountID: "openai-relay",
                isPrimary: false,
                status: .healthy
            ),
            AccountHealthSnapshot(
                upstreamType: .bailian,
                accountID: "bailian-cn",
                isPrimary: true,
                status: .healthy
            ),
            AccountHealthSnapshot(
                upstreamType: .bailian,
                accountID: "bailian-intl",
                isPrimary: false,
                status: .healthy
            ),
        ]
    }

    static func makeDemoPersistedConfig() -> RelayPersistedConfig {
        RelayPersistedConfig(
            host: "127.0.0.1",
            port: 8787,
            localAuthEnabled: true,
            retentionDays: 90,
            defaultProxyMode: .systemDefault,
            upstreamProxyOverrides: [
                .bailian: .direct,
                .chatGPT: .custom(host: "127.0.0.1", port: 7890, scheme: .http),
            ],
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "openai-main",
                    displayName: "OpenAI Official",
                    baseURL: URL(string: "https://api.openai.com")!,
                    isEnabled: true,
                    models: ["gpt-4.1", "o4-mini"]
                ),
                OpenAIAccountConfig(
                    id: "openai-relay",
                    displayName: "Team Relay",
                    baseURL: URL(string: "https://relay.internal.dev/v1")!,
                    isEnabled: true,
                    models: ["gpt-4.1-mini"]
                ),
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bailian-cn",
                    displayName: "Bailian CN Coding",
                    baseURL: BailianRegionPreset.domestic.baseURL,
                    isEnabled: true,
                    models: ["qwen3-coder-plus", "glm-4.7"]
                ),
                BailianAccountConfig(
                    id: "bailian-intl",
                    displayName: "Bailian Intl",
                    baseURL: BailianRegionPreset.international.baseURL,
                    isEnabled: false,
                    models: ["qwen3-coder-plus"]
                ),
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "acct-pro-main",
                    displayName: "linq@work",
                    email: "linq@work.dev",
                    planType: "Pro",
                    isEnabled: true,
                    models: ["gpt-5.3-codex"]
                ),
                ChatGPTAccountConfig(
                    id: "acct-plus-backup",
                    displayName: "linq@personal",
                    email: "linq@personal.me",
                    planType: "Plus",
                    isEnabled: true,
                    models: ["gpt-5.3-codex"]
                ),
            ],
            primaryAccountIDs: [
                .chatGPT: "acct-pro-main",
                .openAI: "openai-main",
                .bailian: "bailian-cn",
            ],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .chatGPT,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "rule-codex",
                    pattern: "gpt-5*",
                    upstreamType: .chatGPT,
                    targetAccountID: nil,
                    targetModel: nil,
                    isEnabled: true
                ),
                ModelRoutingRule(
                    id: "rule-claude",
                    pattern: "claude*",
                    upstreamType: .bailian,
                    targetAccountID: "bailian-cn",
                    targetModel: "qwen3-coder-plus",
                    isEnabled: true
                ),
                ModelRoutingRule(
                    id: "rule-qwen",
                    pattern: "qwen*",
                    upstreamType: .bailian,
                    targetAccountID: nil,
                    targetModel: nil,
                    isEnabled: true
                ),
                ModelRoutingRule(
                    id: "rule-gpt4",
                    pattern: "gpt-4*",
                    upstreamType: .openAI,
                    targetAccountID: "openai-main",
                    targetModel: nil,
                    isEnabled: true
                ),
            ]
        )
    }

    static func makeDemoCredentials() -> RelayCredentials {
        RelayCredentials(
            localBearerToken: "rb_demo_9f8a7c6e5d4b3a2c1e0f9a8b7c6d",
            openAIAPIKeys: [
                "openai-main": "sk-proj-demo-main-key",
                "openai-relay": "sk-relay-demo-key",
            ],
            bailianAPIKeys: [
                "bailian-cn": "sk-sp-demo-bailian-cn",
                "bailian-intl": "sk-sp-demo-bailian-intl",
            ],
            chatGPTTokens: [
                "acct-pro-main": ChatGPTOAuthCredential(
                    accessToken: "demo-pro-token",
                    refreshToken: "demo-pro-refresh",
                    accountID: "acct-pro-main"
                ),
                "acct-plus-backup": ChatGPTOAuthCredential(
                    accessToken: "demo-plus-token",
                    refreshToken: "demo-plus-refresh",
                    accountID: "acct-plus-backup"
                ),
            ]
        )
    }

    static func makeDemoConnectivityResults() -> [String: UpstreamConnectivityResult] {
        [
            "\(UpstreamType.chatGPT.rawValue):acct-pro-main": UpstreamConnectivityResult(
                upstreamType: .chatGPT,
                accountID: "acct-pro-main",
                isReachable: true,
                statusCode: 200,
                latencyMs: 142,
                detail: "Connected (HTTP 200 · 5h 82%)"
            ),
            "\(UpstreamType.openAI.rawValue):openai-main": UpstreamConnectivityResult(
                upstreamType: .openAI,
                accountID: "openai-main",
                isReachable: true,
                statusCode: 200,
                latencyMs: 118,
                detail: "Connected (HTTP 200 · 42 models)"
            ),
            "\(UpstreamType.bailian.rawValue):bailian-cn": UpstreamConnectivityResult(
                upstreamType: .bailian,
                accountID: "bailian-cn",
                isReachable: true,
                statusCode: 200,
                latencyMs: 96,
                detail: "OpenAI: HTTP 200 · Anthropic: HTTP 200"
            ),
        ]
    }

    static func makeDemoHistoryRecords(now: Date = Date()) -> [RequestMetricRecord] {
        let baseToday = makeSnapshot(fiveHourRemaining: 82, state: .active, now: now).recentRequests
        let oneDay: TimeInterval = 86_400

        let extra: [RequestMetricRecord] = [
            RequestMetricRecord(
                id: "req-ws-07",
                createdAt: now.addingTimeInterval(-2_180),
                protocolKind: .openAIResponses,
                transport: .websocket,
                isStreaming: true,
                route: "/v1/responses",
                upstreamType: .chatGPT,
                accountID: "acct-pro-main",
                requestedModel: "gpt-5.3-codex",
                mappedModel: "gpt-5.3-codex",
                statusCode: 200,
                inputTokens: 9_640,
                outputTokens: 1_280,
                cachedTokens: 6_400,
                ttftMs: 285,
                durationMs: 16_420,
                tokensPerSecond: 79.3,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-7d-08",
                createdAt: now.addingTimeInterval(-2 * oneDay - 3_600),
                protocolKind: .anthropicMessages,
                transport: .http,
                isStreaming: true,
                route: "/bailian/anthropic/v1/messages",
                upstreamType: .bailian,
                accountID: "bailian-cn",
                requestedModel: "claude-sonnet-4-5",
                mappedModel: "qwen3-coder-plus",
                statusCode: 200,
                inputTokens: 18_500,
                outputTokens: 1_620,
                cachedTokens: 11_200,
                cacheCreationTokens: 1_400,
                cacheReadTokens: 9_800,
                ttftMs: 580,
                durationMs: 25_400,
                tokensPerSecond: 65.3,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-7d-09",
                createdAt: now.addingTimeInterval(-3 * oneDay - 1_200),
                protocolKind: .openAIResponses,
                transport: .websocket,
                isStreaming: true,
                route: "/chatgpt/v1/responses",
                upstreamType: .chatGPT,
                accountID: "acct-plus-backup",
                requestedModel: "gpt-5.3-codex",
                mappedModel: "gpt-5.3-codex",
                statusCode: 200,
                inputTokens: 6_200,
                outputTokens: 840,
                cachedTokens: 3_100,
                ttftMs: 360,
                durationMs: 11_550,
                tokensPerSecond: 75.1,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-7d-10",
                createdAt: now.addingTimeInterval(-4 * oneDay - 600),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: true,
                route: "/openai/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "openai-main",
                requestedModel: "gpt-4.1",
                mappedModel: "gpt-4.1",
                statusCode: 502,
                inputTokens: nil,
                outputTokens: nil,
                cachedTokens: nil,
                ttftMs: nil,
                durationMs: 412,
                tokensPerSecond: nil,
                tokensPerSecondBasis: nil,
                errorSummary: "Upstream 502 Bad Gateway from relay endpoint (redacted)"
            ),
            RequestMetricRecord(
                id: "req-30d-11",
                createdAt: now.addingTimeInterval(-12 * oneDay - 2_400),
                protocolKind: .anthropicMessages,
                transport: .http,
                isStreaming: true,
                route: "/bailian/anthropic/v1/messages",
                upstreamType: .bailian,
                accountID: "bailian-cn",
                requestedModel: "qwen3-coder-plus",
                mappedModel: "qwen3-coder-plus",
                statusCode: 200,
                inputTokens: 24_800,
                outputTokens: 2_310,
                cachedTokens: 16_400,
                cacheCreationTokens: 2_000,
                cacheReadTokens: 14_400,
                ttftMs: 510,
                durationMs: 36_800,
                tokensPerSecond: 63.7,
                tokensPerSecondBasis: .generationWindow,
                errorSummary: nil
            ),
            RequestMetricRecord(
                id: "req-30d-12",
                createdAt: now.addingTimeInterval(-19 * oneDay - 900),
                protocolKind: .openAIChatCompletions,
                transport: .http,
                isStreaming: false,
                route: "/v1/chat/completions",
                upstreamType: .openAI,
                accountID: "openai-main",
                requestedModel: "gpt-4.1",
                mappedModel: "gpt-4.1",
                statusCode: 200,
                inputTokens: 4_100,
                outputTokens: 590,
                cachedTokens: 1_200,
                ttftMs: nil,
                durationMs: 8_420,
                tokensPerSecond: 70.1,
                tokensPerSecondBasis: .nonStreamingTotalDuration,
                errorSummary: nil
            ),
        ]

        return (baseToday + extra).sorted { $0.createdAt > $1.createdAt }
    }

    static func makeDemoOverviewSummary(
        range: MetricsTimeRange,
        now: Date = Date()
    ) -> OverviewMetricsSummary {
        switch range {
        case .today:
            return OverviewMetricsSummary(
                timeRange: .today,
                generatedAt: now,
                totals: TodayMetricsSummary(
                    requestCount: 28,
                    successCount: 27,
                    errorCount: 1,
                    inputTokens: 1_548_200,
                    outputTokens: 151_450,
                    cachedTokens: 128_400_000,
                    uncachedInputTokens: 1_512_000,
                    cacheReadTokens: 128_400_000,
                    cacheWriteTokens: 0,
                    reasoningTokens: 46_200,
                    estimatedCostUSD: 70.61,
                    pricedRequestCount: 27,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 448,
                    medianTTFTMs: 3_000,
                    ttftSampleCount: 24,
                    averageTokensPerSecond: 67.4,
                    streamingAverageTokensPerSecond: 38.2,
                    streamingSpeedSampleCount: 22
                ),
                byUpstream: [
                    UpstreamMetricsBreakdown(
                        upstreamType: .chatGPT,
                        requestCount: 14,
                        successCount: 14,
                        errorCount: 0,
                        inputTokens: 78_400,
                        outputTokens: 11_200,
                        cachedTokens: 38_100,
                        averageTTFTMs: 365,
                        averageTokensPerSecond: 74.2
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .bailian,
                        requestCount: 9,
                        successCount: 8,
                        errorCount: 1,
                        inputTokens: 52_600,
                        outputTokens: 7_450,
                        cachedTokens: 24_200,
                        averageTTFTMs: 590,
                        averageTokensPerSecond: 62.1
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .openAI,
                        requestCount: 5,
                        successCount: 5,
                        errorCount: 0,
                        inputTokens: 17_200,
                        outputTokens: 2_800,
                        cachedTokens: 2_600,
                        averageTTFTMs: 342,
                        averageTokensPerSecond: 68.5
                    ),
                ],
                byModel: [
                    ModelMetricsBreakdown(
                        modelName: "gpt-5.3-codex",
                        upstreamType: .chatGPT,
                        requestCount: 14,
                        successCount: 14,
                        errorCount: 0,
                        inputTokens: 78_400,
                        outputTokens: 11_200,
                        cachedTokens: 38_100,
                        averageTTFTMs: 365,
                        averageTokensPerSecond: 74.2
                    ),
                    ModelMetricsBreakdown(
                        modelName: "claude-sonnet-4-5",
                        upstreamType: .bailian,
                        requestCount: 6,
                        successCount: 6,
                        errorCount: 0,
                        inputTokens: 41_200,
                        outputTokens: 5_820,
                        cachedTokens: 20_900,
                        averageTTFTMs: 604,
                        averageTokensPerSecond: 63.4
                    ),
                    ModelMetricsBreakdown(
                        modelName: "gpt-4.1",
                        upstreamType: .openAI,
                        requestCount: 4,
                        successCount: 4,
                        errorCount: 0,
                        inputTokens: 14_800,
                        outputTokens: 2_410,
                        cachedTokens: 2_600,
                        averageTTFTMs: 315,
                        averageTokensPerSecond: 71.8
                    ),
                    ModelMetricsBreakdown(
                        modelName: "qwen3-coder-plus",
                        upstreamType: .bailian,
                        requestCount: 3,
                        successCount: 2,
                        errorCount: 1,
                        inputTokens: 11_400,
                        outputTokens: 1_630,
                        cachedTokens: 3_300,
                        averageTTFTMs: 560,
                        averageTokensPerSecond: 59.5
                    ),
                    ModelMetricsBreakdown(
                        modelName: "o4-mini",
                        upstreamType: .openAI,
                        requestCount: 1,
                        successCount: 1,
                        errorCount: 0,
                        inputTokens: 2_400,
                        outputTokens: 390,
                        cachedTokens: 0,
                        averageTTFTMs: 540,
                        averageTokensPerSecond: 58.2
                    ),
                ]
            )

        case .last7Days:
            return OverviewMetricsSummary(
                timeRange: .last7Days,
                generatedAt: now,
                totals: TodayMetricsSummary(
                    requestCount: 184,
                    successCount: 179,
                    errorCount: 5,
                    inputTokens: 1_042_800,
                    outputTokens: 146_900,
                    cachedTokens: 482_400,
                    uncachedInputTokens: 560_400,
                    cacheReadTokens: 482_400,
                    cacheWriteTokens: 0,
                    reasoningTokens: 38_400,
                    estimatedCostUSD: 3.12,
                    pricedRequestCount: 179,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 422,
                    medianTTFTMs: 390,
                    ttftSampleCount: 162,
                    averageTokensPerSecond: 69.8,
                    streamingAverageTokensPerSecond: 71.2,
                    streamingSpeedSampleCount: 158
                ),
                byUpstream: [
                    UpstreamMetricsBreakdown(
                        upstreamType: .chatGPT,
                        requestCount: 96,
                        successCount: 94,
                        errorCount: 2,
                        inputTokens: 548_200,
                        outputTokens: 78_600,
                        cachedTokens: 274_000,
                        averageTTFTMs: 358,
                        averageTokensPerSecond: 75.4
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .bailian,
                        requestCount: 62,
                        successCount: 60,
                        errorCount: 2,
                        inputTokens: 382_400,
                        outputTokens: 51_100,
                        cachedTokens: 186_200,
                        averageTTFTMs: 545,
                        averageTokensPerSecond: 63.8
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .openAI,
                        requestCount: 26,
                        successCount: 25,
                        errorCount: 1,
                        inputTokens: 112_200,
                        outputTokens: 17_200,
                        cachedTokens: 22_200,
                        averageTTFTMs: 336,
                        averageTokensPerSecond: 69.2
                    ),
                ],
                byModel: [
                    ModelMetricsBreakdown(
                        modelName: "gpt-5.3-codex",
                        upstreamType: .chatGPT,
                        requestCount: 96,
                        successCount: 94,
                        errorCount: 2,
                        inputTokens: 548_200,
                        outputTokens: 78_600,
                        cachedTokens: 274_000,
                        averageTTFTMs: 358,
                        averageTokensPerSecond: 75.4
                    ),
                    ModelMetricsBreakdown(
                        modelName: "claude-sonnet-4-5",
                        upstreamType: .bailian,
                        requestCount: 44,
                        successCount: 43,
                        errorCount: 1,
                        inputTokens: 289_600,
                        outputTokens: 38_400,
                        cachedTokens: 146_000,
                        averageTTFTMs: 562,
                        averageTokensPerSecond: 64.9
                    ),
                    ModelMetricsBreakdown(
                        modelName: "gpt-4.1",
                        upstreamType: .openAI,
                        requestCount: 19,
                        successCount: 18,
                        errorCount: 1,
                        inputTokens: 86_400,
                        outputTokens: 13_400,
                        cachedTokens: 19_600,
                        averageTTFTMs: 320,
                        averageTokensPerSecond: 71.1
                    ),
                    ModelMetricsBreakdown(
                        modelName: "qwen3-coder-plus",
                        upstreamType: .bailian,
                        requestCount: 18,
                        successCount: 17,
                        errorCount: 1,
                        inputTokens: 92_800,
                        outputTokens: 12_700,
                        cachedTokens: 40_200,
                        averageTTFTMs: 512,
                        averageTokensPerSecond: 61.5
                    ),
                    ModelMetricsBreakdown(
                        modelName: "o4-mini",
                        upstreamType: .openAI,
                        requestCount: 7,
                        successCount: 7,
                        errorCount: 0,
                        inputTokens: 25_800,
                        outputTokens: 3_800,
                        cachedTokens: 2_600,
                        averageTTFTMs: 490,
                        averageTokensPerSecond: 60.4
                    ),
                ]
            )

        case .last30Days:
            return OverviewMetricsSummary(
                timeRange: .last30Days,
                generatedAt: now,
                totals: TodayMetricsSummary(
                    requestCount: 742,
                    successCount: 726,
                    errorCount: 16,
                    inputTokens: 4_385_000,
                    outputTokens: 612_400,
                    cachedTokens: 2_018_600,
                    uncachedInputTokens: 2_366_400,
                    cacheReadTokens: 2_018_600,
                    cacheWriteTokens: 0,
                    reasoningTokens: 164_500,
                    estimatedCostUSD: 13.45,
                    pricedRequestCount: 726,
                    unpricedRequestCount: 0,
                    averageTTFTMs: 434,
                    medianTTFTMs: 405,
                    ttftSampleCount: 684,
                    averageTokensPerSecond: 68.9,
                    streamingAverageTokensPerSecond: 70.4,
                    streamingSpeedSampleCount: 672
                ),
                byUpstream: [
                    UpstreamMetricsBreakdown(
                        upstreamType: .chatGPT,
                        requestCount: 388,
                        successCount: 381,
                        errorCount: 7,
                        inputTokens: 2_310_000,
                        outputTokens: 329_000,
                        cachedTokens: 1_140_000,
                        averageTTFTMs: 368,
                        averageTokensPerSecond: 74.6
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .bailian,
                        requestCount: 248,
                        successCount: 242,
                        errorCount: 6,
                        inputTokens: 1_620_000,
                        outputTokens: 215_400,
                        cachedTokens: 785_600,
                        averageTTFTMs: 556,
                        averageTokensPerSecond: 62.9
                    ),
                    UpstreamMetricsBreakdown(
                        upstreamType: .openAI,
                        requestCount: 106,
                        successCount: 103,
                        errorCount: 3,
                        inputTokens: 455_000,
                        outputTokens: 68_000,
                        cachedTokens: 93_000,
                        averageTTFTMs: 344,
                        averageTokensPerSecond: 69.8
                    ),
                ],
                byModel: [
                    ModelMetricsBreakdown(
                        modelName: "gpt-5.3-codex",
                        upstreamType: .chatGPT,
                        requestCount: 388,
                        successCount: 381,
                        errorCount: 7,
                        inputTokens: 2_310_000,
                        outputTokens: 329_000,
                        cachedTokens: 1_140_000,
                        averageTTFTMs: 368,
                        averageTokensPerSecond: 74.6
                    ),
                    ModelMetricsBreakdown(
                        modelName: "claude-sonnet-4-5",
                        upstreamType: .bailian,
                        requestCount: 172,
                        successCount: 168,
                        errorCount: 4,
                        inputTokens: 1_180_000,
                        outputTokens: 156_200,
                        cachedTokens: 598_000,
                        averageTTFTMs: 571,
                        averageTokensPerSecond: 63.8
                    ),
                    ModelMetricsBreakdown(
                        modelName: "gpt-4.1",
                        upstreamType: .openAI,
                        requestCount: 78,
                        successCount: 76,
                        errorCount: 2,
                        inputTokens: 356_000,
                        outputTokens: 54_200,
                        cachedTokens: 81_200,
                        averageTTFTMs: 328,
                        averageTokensPerSecond: 71.4
                    ),
                    ModelMetricsBreakdown(
                        modelName: "qwen3-coder-plus",
                        upstreamType: .bailian,
                        requestCount: 76,
                        successCount: 74,
                        errorCount: 2,
                        inputTokens: 440_000,
                        outputTokens: 59_200,
                        cachedTokens: 187_600,
                        averageTTFTMs: 522,
                        averageTokensPerSecond: 61.1
                    ),
                    ModelMetricsBreakdown(
                        modelName: "o4-mini",
                        upstreamType: .openAI,
                        requestCount: 28,
                        successCount: 27,
                        errorCount: 1,
                        inputTokens: 99_000,
                        outputTokens: 13_800,
                        cachedTokens: 11_800,
                        averageTTFTMs: 484,
                        averageTokensPerSecond: 61.9
                    ),
                ]
            )
        }
    }

    static func filterDemoHistory(
        filter: RequestLogFilter,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> RequestHistoryQueryResult {
        let all = makeDemoHistoryRecords(now: now)
        let availableModels = Array(
            Set(all.compactMap { ($0.requestedModel?.isEmpty == false ? $0.requestedModel : $0.mappedModel) })
        ).sorted()

        let interval = filter.timeRange.dateInterval(now: now, calendar: calendar)
        let query = filter.modelQuery?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let filtered = all.filter { record in
            if let upstream = filter.upstreamType, record.upstreamType != upstream {
                return false
            }
            switch filter.status {
            case .all:
                break
            case .success:
                if !record.isSuccess { return false }
            case .error:
                if record.isSuccess { return false }
            }
            if let interval {
                if record.createdAt < interval.start || record.createdAt >= interval.end {
                    return false
                }
            }
            if let query, !query.isEmpty {
                let reqMatch = record.requestedModel?.lowercased().contains(query) ?? false
                let mapMatch = record.mappedModel?.lowercased().contains(query) ?? false
                if !reqMatch && !mapMatch {
                    return false
                }
            }
            return true
        }

        let start = min(max(0, filter.offset), filtered.count)
        let end = min(start + max(0, filter.limit), filtered.count)
        return RequestHistoryQueryResult(
            records: Array(filtered[start..<end]),
            totalCount: filtered.count,
            availableModels: availableModels
        )
    }
}
#endif
