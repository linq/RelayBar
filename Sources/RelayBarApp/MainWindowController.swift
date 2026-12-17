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
            viewModel.selectedTab = tab
        }

        let window = ensureWindow()
        window.appearance = NSApp.appearance
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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
                    .padding(.top, 14)
                    .padding(.horizontal, 20)

                tabContent(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)

                bottomTabBar(palette: palette)
                    .padding(.bottom, 16)
            }
        }
        .ignoresSafeArea()
    }

    private func headerBar(palette: LunarPalette) -> some View {
        ZStack {
            VStack(spacing: 3) {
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
            }
        }
        .frame(height: 44)
    }

    private func tabContent(palette: LunarPalette) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: viewModel.selectedTab.systemImage)
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(palette.accentGoldText)

            Text(viewModel.selectedTab.title)
                .font(.system(size: 18, weight: .bold, design: .rounded))
                .foregroundStyle(palette.textPrimary)

            Text("Local Gateway \(viewModel.isRunning ? viewModel.baseURLString : "Stopped")")
                .font(LunarTypography.metricDigit(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
            Spacer()
        }
    }

    private func bottomTabBar(palette: LunarPalette) -> some View {
        HStack(spacing: 4) {
            ForEach(MainWindowTab.allCases) { tab in
                let isSelected = viewModel.selectedTab == tab
                Button {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        viewModel.selectedTab = tab
                    }
                } label: {
                    Text(tab.title)
                        .font(LunarTypography.body())
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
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
