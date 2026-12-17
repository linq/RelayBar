import AppKit
import RelayCore
import SwiftUI

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 800, height: 610)

    private let viewModel: AppViewModel
    private var window: NSWindow?

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        super.init()
    }

    var windowNumberForCapture: Int? {
        window?.windowNumber
    }

    func showWindow(selecting tab: MainWindowTab? = nil) {
        if let tab {
            viewModel.selectMainWindowTab(tab)
        } else {
            viewModel.selectMainWindowTab(viewModel.selectedTab)
        }

        let window = ensureWindow()
        window.appearance = NSApp.appearance
        viewModel.setMainWindowVisible(true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        viewModel.setMainWindowVisible(false)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentRect = NSRect(origin: .zero, size: Self.defaultSize)
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "RelayBar"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = LunarColors.dynamicWindowBackground
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 560)
        window.center()
        window.delegate = self

        let hostingView = NSHostingView(rootView: MainWindowShellView(viewModel: viewModel))
        hostingView.safeAreaRegions = []
        window.contentView = hostingView

        self.window = window
        return window
    }
}

struct MainWindowShellView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel
    @Namespace private var tabNamespace

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        ZStack {
            LunarHorizonBackdrop()

            VStack(spacing: 0) {
                headerBar(palette: palette)
                    .padding(.top, 8)
                    .padding(.horizontal, 20)

                tabContent(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                bottomTabBar(palette: palette)
                    .padding(.bottom, 15)
            }
        }
        .ignoresSafeArea()
    }

    private func headerBar(palette: LunarPalette) -> some View {
        ZStack(alignment: .top) {
            VStack(spacing: 2.5) {
                Text("RELAYBAR")
                    .font(LunarTypography.wordmark())
                    .tracking(3.0)
                    .foregroundStyle(palette.wordmark)

                Text("v\(viewModel.snapshot.version)")
                    .font(LunarTypography.versionBadge())
                    .foregroundStyle(palette.inkOnFilledAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .circular)
                            .fill(palette.coral)
                    )
            }

            HStack {
                Spacer()

                Button {
                    viewModel.toggleGateway()
                } label: {
                    HStack(spacing: 6) {
                        LunarStatusDot(
                            color: viewModel.isRunning ? palette.mint : palette.coral,
                            size: 6.5,
                            isPulsing: viewModel.statusIconState == .active
                        )
                        Text(viewModel.isRunning ? viewModel.endpointDisplayString : "Stopped")
                            .font(LunarTypography.metricDigit(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(
                        Capsule(style: .circular)
                            .fill(palette.pillBackground)
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(height: 42)
    }

    private func tabContent(palette: LunarPalette) -> some View {
        Group {
            switch viewModel.selectedTab {
            case .overview:
                OverviewPageView(viewModel: viewModel)
            case .requests:
                RequestLogsPageView(viewModel: viewModel)
            case .upstreams, .settings:
                placeholderTabView(tab: viewModel.selectedTab, palette: palette)
            }
        }
    }

    private func placeholderTabView(tab: MainWindowTab, palette: LunarPalette) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: tab.systemImage)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(palette.accentGoldText)

            Text(tab.title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(palette.textPrimary)

            Text("Local Gateway \(viewModel.isRunning ? viewModel.baseURLString : "Stopped")")
                .font(LunarTypography.metricDigit(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
            Spacer()
        }
    }

    private func bottomTabBar(palette: LunarPalette) -> some View {
        let todayErrors = viewModel.snapshot.todaySummary.errorCount

        return HStack(spacing: 4) {
            ForEach(MainWindowTab.allCases) { tab in
                let isSelected = viewModel.selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        viewModel.selectMainWindowTab(tab)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                            .font(LunarTypography.body())
                            .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)

                        if tab == .requests, todayErrors > 0 {
                            Text("\(min(todayErrors, 99))")
                                .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                                .foregroundStyle(palette.inkOnFilledAccent)
                                .padding(.horizontal, 4.5)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(
                                    Capsule(style: .circular)
                                        .fill(palette.coral)
                                )
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(palette.tabActiveFill)
                                .shadow(
                                    color: palette.isDark ? .clear : palette.shadowTint,
                                    radius: 3,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "activeTab", in: tabNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.tabTrackFill)
        )
    }
}
