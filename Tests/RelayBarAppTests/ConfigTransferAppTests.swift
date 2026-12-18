import Darwin
import Foundation
import RelayCore
import Testing

@testable import RelayBarApp

@Suite("ConfigTransferApp Tests")
@MainActor
struct ConfigTransferAppTests {
    private static func filePermissions(at url: URL) throws -> UInt16 {
        var statBuf = stat()
        guard stat(url.path, &statBuf) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return UInt16(statBuf.st_mode & 0o777)
    }

    private static func reserveOccupiedSocket() throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, listen(fd, 1) == 0 else {
            _ = close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &addrLen)
            }
        }
        guard nameResult == 0 else {
            _ = close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return (fd, Int(UInt16(bigEndian: boundAddr.sin_port)))
    }

    @Test("AppViewModel exports encrypted file with 0600 permissions, creates pre-import backup, and recovers from port conflict")
    func viewModelExportBackupAndPortConflictRecovery() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-app-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RelayConfigStore(dataDirectory: tempDir)
        let initialConfig = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 0,
            openAIAccounts: [OpenAIAccountConfig(id: "oa-initial", displayName: "Initial OA")],
            primaryAccountIDs: [.openAI: "oa-initial"]
        )
        let initialCreds = RelayCredentials(openAIAPIKeys: ["oa-initial": "sk-initial-key"])
        try store.save(config: initialConfig, credentials: initialCreds)

        let options = AppLaunchOptions(
            appearanceOverride: nil,
            openPanelOnLaunch: false,
            openWindowOnLaunch: false,
            useDemoData: false,
            demoFiveHourQuota: nil,
            demoGatewayState: .running,
            exportIconSheetPath: nil,
            exportSnapshotsDirectory: nil,
            dataDirectoryPath: tempDir.path
        )
        let viewModel = AppViewModel(options: options)
        await viewModel.startGateway()
        defer { viewModel.shutdownSynchronously() }

        #expect(viewModel.isRunning)

        // Export encrypted configuration via ViewModel
        let exportURL = tempDir.appendingPathComponent("exported.json")
        _ = try viewModel.exportConfiguration(
            sections: [.openAIAccounts],
            includeCredentials: true,
            passphrase: "export-secret-pass",
            to: exportURL
        )
        #expect(try Self.filePermissions(at: exportURL) == 0o600)

        // Prepare an import bundle whose port is already occupied by an external socket
        let occupied = try Self.reserveOccupiedSocket()
        defer { _ = close(occupied.fd) }

        let incomingConfig = RelayPersistedConfig(
            host: "127.0.0.1",
            port: occupied.port,
            openAIAccounts: [OpenAIAccountConfig(id: "oa-imported", displayName: "Imported OA")],
            bailianAccounts: [BailianAccountConfig(id: "bl-imported", displayName: "Imported BL")],
            primaryAccountIDs: [.openAI: "oa-imported", .bailian: "bl-imported"]
        )
        let incomingCreds = RelayCredentials(
            openAIAPIKeys: ["oa-imported": "sk-oa-imported"],
            bailianAPIKeys: ["bl-imported": "sk-bl-imported"]
        )
        let incomingData = try RelayConfigTransfer.exportData(
            config: incomingConfig,
            credentials: incomingCreds,
            sections: [.openAIAccounts, .bailianAccounts, .gatewayAndProxy],
            includeCredentials: true,
            passphrase: "import-pass",
            kdfIterations: 10_000
        )
        let preview = try RelayConfigTransfer.parseImportData(incomingData)

        // First attempt hits occupied port -> returns .portConflict and keeps previous live config
        let conflictOutcome = await viewModel.applyImportedConfiguration(
            preview: preview,
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: [.openAIAccounts, .bailianAccounts, .gatewayAndProxy],
                includeCredentials: true,
                passphrase: "import-pass",
                keepCurrentPort: false
            )
        )
        #expect(conflictOutcome == .portConflict(attemptedPort: occupied.port))
        #expect(viewModel.persistedConfig.openAIAccounts.map(\.id) == ["oa-initial"])
        #expect(store.listBackupSnapshots().count == 1)

        // Retry with keepCurrentPort = true -> succeeds and updates live config & credentials
        let retryOutcome = await viewModel.applyImportedConfiguration(
            preview: preview,
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: [.openAIAccounts, .bailianAccounts, .gatewayAndProxy],
                includeCredentials: true,
                passphrase: "import-pass",
                keepCurrentPort: true
            )
        )
        #expect(retryOutcome == .applied(warnings: []))
        #expect(viewModel.persistedConfig.openAIAccounts.map(\.id) == ["oa-imported"])
        #expect(viewModel.persistedConfig.bailianAccounts.map(\.id) == ["bl-imported"])
        #expect(viewModel.credentials.openAIAPIKeys == ["oa-imported": "sk-oa-imported"])
        #expect(viewModel.credentials.bailianAPIKeys == ["bl-imported": "sk-bl-imported"])
        #expect(store.listBackupSnapshots().count == 2)
    }
}
