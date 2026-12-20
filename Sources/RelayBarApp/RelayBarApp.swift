import AppKit
import Foundation

@main
struct RelayBarMain {
    @MainActor
    static func main() {
        let options = AppLaunchOptions.parse()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // Default nil follows macOS system appearance automatically;
        // optional --appearance light|dark or RELAYBAR_APPEARANCE overrides for verification.
        app.appearance = options.appearanceOverride?.nsAppearance

        let delegate = RelayBarAppDelegate(options: options)
        app.mainMenu = makeMainMenu(delegate: delegate)
        app.delegate = delegate
        app.run()
    }

    /// Accessory apps without a NIB/SwiftUI `App` have a nil `mainMenu`, which prevents
    /// AppKit from dispatching Cmd+C/V/X/A/Z/W/Q key equivalents to focused text fields.
    @MainActor
    private static func makeMainMenu(delegate: RelayBarAppDelegate) -> NSMenu {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Hide RelayBar", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(
            withTitle: "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit RelayBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        let exportItem = fileMenu.addItem(
            withTitle: "Export Configuration…",
            action: #selector(RelayBarAppDelegate.exportConfigurationMenuAction(_:)),
            keyEquivalent: "e"
        )
        exportItem.keyEquivalentModifierMask = [.command, .shift]
        exportItem.target = delegate

        let importItem = fileMenu.addItem(
            withTitle: "Import Configuration…",
            action: #selector(RelayBarAppDelegate.importConfigurationMenuAction(_:)),
            keyEquivalent: "i"
        )
        importItem.keyEquivalentModifierMask = [.command, .shift]
        importItem.target = delegate

        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let pastePlain = editMenu.addItem(
            withTitle: "Paste and Match Style",
            action: #selector(NSTextView.pasteAsPlainText(_:)),
            keyEquivalent: "v"
        )
        pastePlain.keyEquivalentModifierMask = [.command, .option, .shift]
        editMenu.addItem(withTitle: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        return mainMenu
    }
}

@MainActor
final class RelayBarAppDelegate: NSObject, NSApplicationDelegate {
    private let options: AppLaunchOptions
    private let viewModel: AppViewModel
    private let mainWindowController: MainWindowController
    private var panelController: VibrancyPanelController?
    private var statusBarController: StatusBarController?

    init(options: AppLaunchOptions = AppLaunchOptions.parse()) {
        self.options = options
        let viewModel = AppViewModel(options: options)
        self.viewModel = viewModel
        self.mainWindowController = MainWindowController(viewModel: viewModel)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let usageError = options.cliUsageError {
            fputs("\(usageError)\n", stderr)
            exit(1)
        }

        let panelController = VibrancyPanelController(
            viewModel: viewModel,
            onOpenMainWindow: { [weak self] tab in
                self?.mainWindowController.showWindow(selecting: tab)
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )
        self.panelController = panelController

        let statusBarController = StatusBarController(
            viewModel: viewModel,
            panelController: panelController,
            onOpenMainWindow: { [weak self] tab in
                self?.mainWindowController.showWindow(selecting: tab)
            },
            onQuit: {
                NSApplication.shared.terminate(nil)
            }
        )
        self.statusBarController = statusBarController

        viewModel.onStatusChange = { [weak statusBarController] in
            statusBarController?.updateStatusItemAppearance()
        }

        #if DEBUG
        if let iconSheetPath = options.exportIconSheetPath {
            try? StatusBarIconRenderer.exportVerificationSheet(to: URL(fileURLWithPath: iconSheetPath))
            NSApplication.shared.terminate(nil)
            return
        }

        if let snapshotsDir = options.exportSnapshotsDirectory {
            try? SnapshotVerificationExporter.exportAll(to: URL(fileURLWithPath: snapshotsDir))
            NSApplication.shared.terminate(nil)
            return
        }
        #endif

        viewModel.boot()

        #if DEBUG
        if options.openPanelOnLaunch {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.statusBarController?.openPanelForVerification()
                try? await Task.sleep(for: .milliseconds(350))
                self?.logCaptureGeometry()
            }
        }

        if options.openWindowOnLaunch {
            let initialTab = options.initialWindowTab
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.mainWindowController.showWindow(selecting: initialTab)
                try? await Task.sleep(for: .milliseconds(250))
                if let winID = self?.mainWindowController.windowNumberForCapture {
                    print("RELAYBAR_WINDOW_ID=\(winID)")
                    fflush(stdout)
                }
            }
        }
        #endif
    }

    #if DEBUG
    private func logCaptureGeometry() {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        if let frame = panelController?.panelFrame {
            let cgY = primaryHeight - frame.maxY
            print("RELAYBAR_PANEL_RECT=\(Int(frame.origin.x)),\(Int(cgY)),\(Int(frame.width)),\(Int(frame.height))")
        }
        if let button = statusBarController?.statusButton, let btnWin = button.window {
            let screenRect = btnWin.convertToScreen(button.convert(button.bounds, to: nil))
            let cgY = primaryHeight - screenRect.maxY
            print("RELAYBAR_STATUS_RECT=\(Int(screenRect.origin.x)),\(Int(cgY)),\(Int(screenRect.width)),\(Int(screenRect.height))")
        }
        fflush(stdout)
    }
    #endif

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.shutdownSynchronously()
    }

    @objc func exportConfigurationMenuAction(_ sender: Any?) {
        mainWindowController.showWindow(selecting: .settings)
        viewModel.presentExportConfiguration()
    }

    @objc func importConfigurationMenuAction(_ sender: Any?) {
        mainWindowController.showWindow(selecting: .settings)
        viewModel.presentImportConfiguration()
    }
}
