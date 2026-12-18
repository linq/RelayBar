#if DEBUG
import AppKit
import RelayCore
import SwiftUI

@MainActor
enum SnapshotVerificationExporter {
    static func exportAll(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try StatusBarIconRenderer.exportVerificationSheet(
            to: directory.appendingPathComponent("statusbar-icons-sheet.png")
        )

        // Panel renders (Dark & Light active demo, Dark low-quota <20%, Light exhausted 0%, Dark empty)
        try exportPanel(
            name: "panel-dark.png",
            directory: directory,
            colorScheme: .dark,
            options: AppLaunchOptions(
                appearanceOverride: .dark,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                useDemoData: true,
                demoFiveHourQuota: 82,
                demoGatewayState: .active,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )

        try exportPanel(
            name: "panel-light.png",
            directory: directory,
            colorScheme: .light,
            options: AppLaunchOptions(
                appearanceOverride: .light,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                useDemoData: true,
                demoFiveHourQuota: 82,
                demoGatewayState: .active,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )

        try exportPanel(
            name: "panel-dark-low-quota.png",
            directory: directory,
            colorScheme: .dark,
            expandedAccountPicker: true,
            options: AppLaunchOptions(
                appearanceOverride: .dark,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                useDemoData: true,
                demoFiveHourQuota: 12,
                demoGatewayState: .running,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )

        try exportPanel(
            name: "panel-light-exhausted.png",
            directory: directory,
            colorScheme: .light,
            options: AppLaunchOptions(
                appearanceOverride: .light,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                useDemoData: true,
                demoFiveHourQuota: 0,
                demoGatewayState: .running,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )

        try exportEmptyPanel(
            name: "panel-dark-empty.png",
            directory: directory,
            colorScheme: .dark
        )

        try exportEmptyPanel(
            name: "panel-light-empty.png",
            directory: directory,
            colorScheme: .light
        )

        // Main window renders (Overview across time ranges + Request Logs with filters & inspector, Dark & Light)
        try exportMainWindow(
            name: "window-overview-dark-today.png",
            directory: directory,
            colorScheme: .dark,
            tab: .overview,
            overviewRange: .today
        )
        try exportMainWindow(
            name: "window-overview-light-today.png",
            directory: directory,
            colorScheme: .light,
            tab: .overview,
            overviewRange: .today
        )
        try exportMainWindow(
            name: "window-overview-dark-danger.png",
            directory: directory,
            colorScheme: .dark,
            tab: .overview,
            overviewRange: .today,
            demoFiveHourQuota: 0.4
        )
        try exportMainWindow(
            name: "window-overview-light-danger.png",
            directory: directory,
            colorScheme: .light,
            tab: .overview,
            overviewRange: .today,
            demoFiveHourQuota: 0.4
        )
        try exportMainWindow(
            name: "window-overview-dark-30d.png",
            directory: directory,
            colorScheme: .dark,
            tab: .overview,
            overviewRange: .last30Days
        )
        try exportMainWindow(
            name: "window-overview-light-7d.png",
            directory: directory,
            colorScheme: .light,
            tab: .overview,
            overviewRange: .last7Days
        )
        try exportMainWindow(
            name: "window-requests-dark.png",
            directory: directory,
            colorScheme: .dark,
            tab: .requests,
            selectedRecordID: "req-ws-07"
        )
        try exportMainWindow(
            name: "window-requests-light.png",
            directory: directory,
            colorScheme: .light,
            tab: .requests,
            selectedRecordID: "req-02"
        )
        try exportMainWindow(
            name: "window-requests-dark-errors.png",
            directory: directory,
            colorScheme: .dark,
            tab: .requests,
            logFilter: RequestLogFilter(status: .error, timeRange: .all),
            selectedRecordID: "req-05"
        )
        try exportMainWindow(
            name: "window-requests-light-errors.png",
            directory: directory,
            colorScheme: .light,
            tab: .requests,
            logFilter: RequestLogFilter(status: .error, timeRange: .all),
            selectedRecordID: "req-05"
        )
        try exportMainWindow(
            name: "window-upstreams-dark.png",
            directory: directory,
            colorScheme: .dark,
            tab: .upstreams,
            providerTab: .chatGPT,
            snippetKind: .codexCLI
        )
        try exportMainWindow(
            name: "window-upstreams-light.png",
            directory: directory,
            colorScheme: .light,
            tab: .upstreams,
            providerTab: .chatGPT,
            snippetKind: .codexCLI
        )
        try exportMainWindow(
            name: "window-upstreams-bailian-dark.png",
            directory: directory,
            colorScheme: .dark,
            tab: .upstreams,
            providerTab: .bailian,
            snippetKind: .claudeCode
        )
        try exportMainWindow(
            name: "window-settings-dark.png",
            directory: directory,
            colorScheme: .dark,
            tab: .settings
        )
        try exportMainWindow(
            name: "window-settings-light.png",
            directory: directory,
            colorScheme: .light,
            tab: .settings
        )
    }

    private static func exportPanel(
        name: String,
        directory: URL,
        colorScheme: ColorScheme,
        expandedAccountPicker: Bool = false,
        options: AppLaunchOptions
    ) throws {
        let vm = AppViewModel(options: options)
        try renderPanelPreview(
            viewModel: vm,
            colorScheme: colorScheme,
            expandedAccountPicker: expandedAccountPicker,
            to: directory.appendingPathComponent(name)
        )
    }

    private static func exportEmptyPanel(
        name: String,
        directory: URL,
        colorScheme: ColorScheme
    ) throws {
        let vm = AppViewModel(
            options: AppLaunchOptions(
                appearanceOverride: colorScheme == .dark ? .dark : .light,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                useDemoData: true,
                demoFiveHourQuota: nil,
                demoGatewayState: .stopped,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )
        vm.snapshot = RelayStatusSnapshot(
            isRunning: false,
            host: "127.0.0.1",
            port: nil,
            version: RelayCoreVersion.current,
            generatedAt: Date(),
            inFlightRequests: [],
            recentRequests: [],
            todaySummary: .empty,
            accountHealth: [],
            activeChatGPTAccountID: nil,
            chatGPTQuotas: []
        )
        try renderPanelPreview(
            viewModel: vm,
            colorScheme: colorScheme,
            to: directory.appendingPathComponent(name)
        )
    }

    private static func renderPanelPreview(
        viewModel: AppViewModel,
        colorScheme: ColorScheme,
        expandedAccountPicker: Bool = false,
        to url: URL
    ) throws {
        let panelView = MenuBarPanelView(
            viewModel: viewModel,
            initiallyExpandedAccountPicker: expandedAccountPicker,
            onOpenMainWindow: { _ in },
            onQuit: {},
            onContentHeightChange: { _ in }
        )
        let palette = LunarPalette(colorScheme: colorScheme)
        let cornerRadius = VibrancyPanelController.cornerRadius
        let backdrop = ZStack {
            // Patterned desktop-like wallpaper preview behind the continuous squircle HUD glass panel
            LinearGradient(
                colors: palette.verificationWallpaperColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            panelView
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(palette.verificationHudBackdrop)
                )
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: palette.verificationPanelShadow, radius: 10, y: 6)
                .padding(28)
        }
        .environment(\.colorScheme, colorScheme)

        try renderSwiftUIView(backdrop, to: url)
    }

    private static func exportMainWindow(
        name: String,
        directory: URL,
        colorScheme: ColorScheme,
        tab: MainWindowTab = .overview,
        overviewRange: MetricsTimeRange = .today,
        demoFiveHourQuota: Double = 82,
        logFilter: RequestLogFilter? = nil,
        selectedRecordID: String? = nil,
        providerTab: UpstreamType? = nil,
        snippetKind: ClientSnippetKind? = nil
    ) throws {
        let vm = AppViewModel(
            options: AppLaunchOptions(
                appearanceOverride: colorScheme == .dark ? .dark : .light,
                openPanelOnLaunch: false,
                openWindowOnLaunch: false,
                initialWindowTab: tab,
                useDemoData: true,
                demoFiveHourQuota: demoFiveHourQuota,
                demoGatewayState: .active,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )
        vm.selectMainWindowTab(tab)
        vm.setOverviewRange(overviewRange)
        if let logFilter {
            vm.logFilter = logFilter
            vm.refreshRequestLogs()
        }
        if let selectedRecordID {
            vm.selectedLogRecordID = selectedRecordID
        }
        if let providerTab {
            vm.selectedProviderTab = providerTab
        }
        if let snippetKind {
            vm.selectedSnippetKind = snippetKind
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: MainWindowController.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "RelayBar"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = LunarColors.dynamicWindowBackground
        window.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)

        let hostingView = NSHostingView(
            rootView: MainWindowShellView(viewModel: vm)
                .environment(\.colorScheme, colorScheme)
        )
        hostingView.safeAreaRegions = []
        hostingView.frame = NSRect(origin: .zero, size: MainWindowController.defaultSize)
        window.contentView = hostingView
        window.orderBack(nil)

        // Pump main run loop so SwiftUI + AppKit ScrollViews, Menus, TextFields, and traffic lights lay out cleanly
        for _ in 0..<5 {
            window.layoutIfNeeded()
            hostingView.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        let captureView = window.contentView?.superview ?? hostingView
        captureView.layoutSubtreeIfNeeded()
        try renderAppKitView(captureView, to: directory.appendingPathComponent(name))
        window.orderOut(nil)
    }

    private static func renderAppKitView(_ view: NSView, to url: URL) throws {
        let bounds = view.bounds
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        view.cacheDisplay(in: bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }

    private static func renderSwiftUIView<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        guard let cgImage = renderer.cgImage else { return }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        try data.write(to: url)
    }
}
#endif
