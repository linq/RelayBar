import Foundation
import ServiceManagement

@MainActor
struct LaunchAtLoginState: Equatable {
    let isEnabled: Bool
    let isSupported: Bool
    let statusNote: String?
}

@MainActor
enum LaunchAtLoginController {
    static var isPackagedAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app"
            && Bundle.main.bundleIdentifier != nil
    }

    static func currentState() -> LaunchAtLoginState {
        guard isPackagedAppBundle else {
            return LaunchAtLoginState(
                isEnabled: false,
                isSupported: false,
                statusNote: "Available when running from RelayBar.app"
            )
        }

        switch SMAppService.mainApp.status {
        case .enabled:
            return LaunchAtLoginState(isEnabled: true, isSupported: true, statusNote: nil)
        case .requiresApproval:
            return LaunchAtLoginState(
                isEnabled: true,
                isSupported: true,
                statusNote: "Approve RelayBar in System Settings → Login Items"
            )
        case .notRegistered, .notFound:
            return LaunchAtLoginState(isEnabled: false, isSupported: true, statusNote: nil)
        @unknown default:
            return LaunchAtLoginState(isEnabled: false, isSupported: true, statusNote: nil)
        }
    }

    static func setEnabled(_ enabled: Bool) -> LaunchAtLoginState {
        guard isPackagedAppBundle else {
            return LaunchAtLoginState(
                isEnabled: false,
                isSupported: false,
                statusNote: "Requires packaged RelayBar.app bundle"
            )
        }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return currentState()
        } catch {
            let state = currentState()
            return LaunchAtLoginState(
                isEnabled: state.isEnabled,
                isSupported: true,
                statusNote: error.localizedDescription
            )
        }
    }
}
