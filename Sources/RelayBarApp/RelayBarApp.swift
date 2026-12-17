import AppKit
import RelayCore

@main
struct RelayBarMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = RelayBarAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class RelayBarAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let gateway = RelayGateway()
    private var statusMenuItem: NSMenuItem?
    private var toggleMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let image = NSImage(
                systemSymbolName: "bolt.horizontal",
                accessibilityDescription: "RelayBar"
            )
            image?.isTemplate = true
            button.image = image
        }

        let menu = NSMenu()

        let statusLine = NSMenuItem(title: "Gateway: Starting...", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        self.statusMenuItem = statusLine

        let toggleItem = NSMenuItem(
            title: "Stop Gateway",
            action: #selector(toggleGateway),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)
        self.toggleMenuItem = toggleItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit RelayBar",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        self.statusItem = item

        Task {
            await startGateway()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        let gateway = self.gateway
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            try? await gateway.stop()
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 2)
    }

    private func startGateway() async {
        do {
            let address = try await gateway.start()
            statusMenuItem?.title = "Gateway: Running (\(address.host):\(address.port))"
            toggleMenuItem?.title = "Stop Gateway"
        } catch {
            statusMenuItem?.title = "Gateway: Failed to start"
            toggleMenuItem?.title = "Start Gateway"
        }
    }

    private func stopGateway() async {
        try? await gateway.stop()
        statusMenuItem?.title = "Gateway: Stopped"
        toggleMenuItem?.title = "Start Gateway"
    }

    @objc private func toggleGateway() {
        Task {
            if await gateway.isRunning {
                await stopGateway()
            } else {
                await startGateway()
            }
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}
