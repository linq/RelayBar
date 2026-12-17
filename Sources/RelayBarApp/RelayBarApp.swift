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
        app.delegate = delegate
        app.run()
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
}
