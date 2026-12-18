import Darwin
import Foundation

public enum RelayConfigStoreError: Error, Sendable {
    case ioFailed(path: String, errno: Int32, message: String)
}

public struct RelayConfigStore: Sendable {
    public let dataDirectory: URL

    public init(dataDirectory: URL = RelayGatewayConfig.defaultDataDirectory) {
        self.dataDirectory = dataDirectory
    }

    public var configFileURL: URL {
        dataDirectory.appendingPathComponent("config.json")
    }

    public var credentialsFileURL: URL {
        dataDirectory.appendingPathComponent("credentials.json")
    }

    public var backupsDirectoryURL: URL {
        dataDirectory.appendingPathComponent("backups", isDirectory: true)
    }

    public func save(config: RelayPersistedConfig, credentials: RelayCredentials) throws {
        try save(config: config)
        try save(credentials: credentials)
    }

    public func save(config: RelayPersistedConfig) throws {
        let data = try makeEncoder().encode(config)
        try Self.atomicWrite(data: data, to: configFileURL, mode: 0o644)
    }

    public func save(credentials: RelayCredentials) throws {
        let data = try makeEncoder().encode(credentials)
        try Self.atomicWrite(data: data, to: credentialsFileURL, mode: 0o600)
    }

    /// Snapshots existing `config.json` and `credentials.json` under `backups/` and prunes
    /// oldest snapshots beyond `maxSnapshots`. Returns nil if neither file exists yet.
    @discardableResult
    public func createBackupSnapshot(now: Date = Date(), maxSnapshots: Int = 5) throws -> URL? {
        let fm = FileManager.default
        let hasConfig = fm.fileExists(atPath: configFileURL.path)
        let hasCredentials = fm.fileExists(atPath: credentialsFileURL.path)
        guard hasConfig || hasCredentials else {
            return nil
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let snapshotName = "\(formatter.string(from: now))-\(shortID)"
        let snapshotDir = backupsDirectoryURL.appendingPathComponent(snapshotName, isDirectory: true)

        try fm.createDirectory(at: snapshotDir, withIntermediateDirectories: true)

        if hasConfig {
            let data = try Data(contentsOf: configFileURL)
            try Self.atomicWrite(
                data: data,
                to: snapshotDir.appendingPathComponent("config.json"),
                mode: 0o644
            )
        }
        if hasCredentials {
            let data = try Data(contentsOf: credentialsFileURL)
            try Self.atomicWrite(
                data: data,
                to: snapshotDir.appendingPathComponent("credentials.json"),
                mode: 0o600
            )
        }

        let limit = max(1, maxSnapshots)
        let snapshots = listBackupSnapshots()
        if snapshots.count > limit {
            for obsolete in snapshots.dropFirst(limit) {
                try? fm.removeItem(at: obsolete)
            }
        }

        return snapshotDir
    }

    /// Returns existing backup snapshot directories sorted newest-first.
    public func listBackupSnapshots() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: backupsDirectoryURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public static func writeExportFile(data: Data, to destinationURL: URL, mode: mode_t = 0o644) throws {
        try atomicWrite(data: data, to: destinationURL, mode: mode)
    }

    public func loadConfig() throws -> RelayPersistedConfig {
        guard FileManager.default.fileExists(atPath: configFileURL.path) else {
            return RelayPersistedConfig()
        }
        let data = try Data(contentsOf: configFileURL)
        return try makeDecoder().decode(RelayPersistedConfig.self, from: data)
    }

    public func loadCredentials() throws -> RelayCredentials {
        guard FileManager.default.fileExists(atPath: credentialsFileURL.path) else {
            return RelayCredentials()
        }
        let data = try Data(contentsOf: credentialsFileURL)
        return try makeDecoder().decode(RelayCredentials.self, from: data)
    }

    public func loadGatewayConfig(version: String = RelayCoreVersion.current) throws -> RelayGatewayConfig {
        let persisted = try loadConfig()
        let credentials = try loadCredentials()
        return RelayGatewayConfig(
            persisted: persisted,
            credentials: credentials,
            dataDirectory: dataDirectory,
            version: version
        )
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private static func atomicWrite(data: Data, to destinationURL: URL, mode: mode_t) throws {
        let directory = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let tempURL = directory.appendingPathComponent(
            ".\(destinationURL.lastPathComponent).tmp.\(UUID().uuidString)"
        )
        let tempPath = tempURL.path
        let destinationPath = destinationURL.path

        let fd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else {
            let err = errno
            throw RelayConfigStoreError.ioFailed(
                path: tempPath,
                errno: err,
                message: String(cString: strerror(err))
            )
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                _ = unlink(tempPath)
            }
        }

        if fchmod(fd, mode) != 0 {
            let err = errno
            _ = close(fd)
            throw RelayConfigStoreError.ioFailed(
                path: tempPath,
                errno: err,
                message: String(cString: strerror(err))
            )
        }

        let writeResult: Int32 = data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return 0 }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(
                    fd,
                    baseAddress.advanced(by: totalWritten),
                    rawBuffer.count - totalWritten
                )
                if written < 0 {
                    if errno == EINTR { continue }
                    return errno
                }
                totalWritten += written
            }
            return 0
        }

        if writeResult != 0 {
            _ = close(fd)
            throw RelayConfigStoreError.ioFailed(
                path: tempPath,
                errno: writeResult,
                message: String(cString: strerror(writeResult))
            )
        }

        _ = fsync(fd)

        if close(fd) != 0 {
            let err = errno
            throw RelayConfigStoreError.ioFailed(
                path: tempPath,
                errno: err,
                message: String(cString: strerror(err))
            )
        }

        if rename(tempPath, destinationPath) != 0 {
            let err = errno
            throw RelayConfigStoreError.ioFailed(
                path: destinationPath,
                errno: err,
                message: String(cString: strerror(err))
            )
        }

        cleanupTemp = false

        if chmod(destinationPath, mode) != 0 {
            let err = errno
            throw RelayConfigStoreError.ioFailed(
                path: destinationPath,
                errno: err,
                message: String(cString: strerror(err))
            )
        }
    }
}
