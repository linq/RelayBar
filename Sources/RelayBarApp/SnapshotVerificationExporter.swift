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

        // Main window shell renders (Dark & Light)
        try exportMainWindow(name: "window-dark.png", directory: directory, colorScheme: .dark)
        try exportMainWindow(name: "window-light.png", directory: directory, colorScheme: .light)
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
        let isDark = colorScheme == .dark
        let backdrop = ZStack {
            // Patterned desktop-like wallpaper preview behind the continuous squircle vibrancy card
            LinearGradient(
                colors: isDark
                    ? [
                        Color(red: 0.12, green: 0.10, blue: 0.18),
                        Color(red: 0.24, green: 0.16, blue: 0.23),
                        Color(red: 0.11, green: 0.13, blue: 0.20),
                    ]
                    : [
                        Color(red: 0.85, green: 0.88, blue: 0.96),
                        Color(red: 0.96, green: 0.88, blue: 0.84),
                        Color(red: 0.82, green: 0.90, blue: 0.93),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            panelView
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            isDark
                                ? Color(red: 0.15, green: 0.14, blue: 0.16).opacity(0.84)
                                : Color.white.opacity(0.80)
                        )
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: Color.black.opacity(isDark ? 0.45 : 0.18), radius: 22, y: 12)
                .padding(28)
        }
        .environment(\.colorScheme, colorScheme)

        try renderSwiftUIView(backdrop, to: url)
    }

    private static func exportMainWindow(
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
                demoFiveHourQuota: 82,
                demoGatewayState: .active,
                exportIconSheetPath: nil,
                exportSnapshotsDirectory: nil
            )
        )
        let windowView = ZStack(alignment: .topLeading) {
            MainWindowShellView(viewModel: vm)
                .frame(width: 800, height: 610)

            // Simulated macOS traffic lights at standard top-left inset to verify alignment
            HStack(spacing: 8) {
                Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
                Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
                Circle().fill(Color(red: 0.15, green: 0.79, blue: 0.25)).frame(width: 12, height: 12)
            }
            .padding(.leading, 20)
            .padding(.top, 20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .environment(\.colorScheme, colorScheme)

        try renderSwiftUIView(windowView, to: directory.appendingPathComponent(name))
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
