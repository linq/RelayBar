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

    public func save(config: RelayPersistedConfig, credentials: RelayCredentials) throws {
        try save(config: config)
        try save(credentials: credentials)
    }

    public func save(config: RelayPersistedConfig) throws {
        let data = try makeEncoder().encode(config)
        try atomicWrite(data: data, to: configFileURL, mode: 0o644)
    }

    public func save(credentials: RelayCredentials) throws {
        let data = try makeEncoder().encode(credentials)
        try atomicWrite(data: data, to: credentialsFileURL, mode: 0o600)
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

    private func atomicWrite(data: Data, to destinationURL: URL, mode: mode_t) throws {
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
