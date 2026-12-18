import AppKit
import Foundation

@MainActor
final class StatusBarController: NSObject {
    private let viewModel: AppViewModel
    private let panelController: VibrancyPanelController
    private let onOpenMainWindow: (MainWindowTab) -> Void
    private let onQuit: () -> Void

    private let statusItem: NSStatusItem
    private var cachedIcons: [StatusBarIconState: NSImage] = [:]

    init(
        viewModel: AppViewModel,
        panelController: VibrancyPanelController,
        onOpenMainWindow: @escaping (MainWindowTab) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.panelController = panelController
        self.onOpenMainWindow = onOpenMainWindow
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureStatusButton()
        updateStatusItemAppearance()
    }

    var statusButton: NSStatusBarButton? {
        statusItem.button
    }

    func updateStatusItemAppearance() {
        guard let button = statusItem.button else { return }

        let iconState = viewModel.statusIconState
        let icon = cachedIcon(for: iconState)
        button.image = icon
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.attributedTitle = makeAttributedTitle()
        button.toolTip = makeTooltip()
    }

    #if DEBUG
    func openPanelForVerification() {
        guard let button = statusItem.button else { return }
        panelController.show(relativeTo: button, activateKey: false)
    }
    #endif

    // MARK: - Button & Menu Handling

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        // Never assign `statusItem.menu` permanently so left-click opens the vibrancy panel
        // and right-click (or Ctrl+click) opens the native context NSMenu.
        button.target = self
        button.action = #selector(handleStatusButtonAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    @objc private func handleStatusButtonAction(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            panelController.toggle(relativeTo: sender)
            return
        }

        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            panelController.dismiss(recordResignTimestamp: false)
            let menu = buildContextMenu()
            menu.popUp(
                positioning: nil,
                at: NSPoint(x: 0, y: sender.bounds.maxY + 4),
                in: sender
            )
        } else {
            panelController.toggle(relativeTo: sender)
        }
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()

        let statusTitle: String
        if viewModel.isRunning {
            statusTitle = "Gateway Running · \(viewModel.endpointDisplayString)"
        } else {
            statusTitle = "Gateway Stopped"
        }
        let statusLine = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        menu.addItem(.separator())

        let toggleItem = NSMenuItem(
            title: viewModel.isRunning ? "Stop Gateway" : "Start Gateway",
            action: #selector(handleToggleGateway),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        let refreshItem = NSMenuItem(
            title: "Refresh ChatGPT Quota",
            action: #selector(handleRefreshQuota),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        refreshItem.isEnabled = !viewModel.chatGPTQuotas.isEmpty && !viewModel.isRefreshingQuota
        menu.addItem(refreshItem)

        let copyItem = NSMenuItem(
            title: "Copy Local Base URL",
            action: #selector(handleCopyBaseURL),
            keyEquivalent: "c"
        )
        copyItem.target = self
        menu.addItem(copyItem)

        menu.addItem(.separator())

        let openWindowItem = NSMenuItem(
            title: "Open RelayBar Window…",
            action: #selector(handleOpenMainWindow),
            keyEquivalent: ","
        )
        openWindowItem.target = self
        menu.addItem(openWindowItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit RelayBar",
            action: #selector(handleQuit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func handleToggleGateway() {
        viewModel.toggleGateway()
    }

    @objc private func handleRefreshQuota() {
        viewModel.refreshChatGPTQuota()
    }

    @objc private func handleCopyBaseURL() {
        viewModel.copyBaseURL()
    }

    @objc private func handleOpenMainWindow() {
        onOpenMainWindow(.overview)
    }

    @objc private func handleQuit() {
        onQuit()
    }

    // MARK: - Formatting

    private func cachedIcon(for state: StatusBarIconState) -> NSImage {
        if let existing = cachedIcons[state] {
            return existing
        }
        let rendered = StatusBarIconRenderer.renderImage(for: state)
        cachedIcons[state] = rendered
        return rendered
    }

    private func makeAttributedTitle() -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)

        // Never show live tok/s in the menu bar to keep width stable during streaming.
        guard viewModel.isRunning else {
            return NSAttributedString(
                string: " --",
                attributes: [
                    .font: font,
                    .foregroundColor: LunarColors.statusBarMutedNSColor,
                ]
            )
        }

        guard let remaining = viewModel.headlineQuotaRemainingPercent else {
            return NSAttributedString(
                string: " --",
                attributes: [
                    .font: font,
                    .foregroundColor: LunarColors.statusBarMutedNSColor,
                ]
            )
        }

        let rounded = min(100, max(0, Int(remaining.rounded())))
        let text = " \(rounded)%"

        let color: NSColor
        if viewModel.isHeadlineQuotaLimitReached || rounded == 0 {
            color = LunarColors.statusBarAlertNSColor
        } else if remaining < 20.0 {
            color = LunarColors.statusBarWarningNSColor
        } else {
            color = NSColor.labelColor
        }

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
            ]
        )
    }

    private func makeTooltip() -> String {
        let gatewayLine = viewModel.isRunning
            ? "RelayBar · Running on \(viewModel.endpointDisplayString)"
            : "RelayBar · Gateway Stopped"
        if let headline = viewModel.headlineQuotaWindow,
           let remaining = headline.window.remainingPercent
        {
            return "\(gatewayLine)\nChatGPT \(headline.shortLabel) Remaining: \(LunarFormatting.percentString(remaining))"
        }
        return gatewayLine
    }
}
