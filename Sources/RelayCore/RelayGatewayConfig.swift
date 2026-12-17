import Foundation

public struct OpenAIUpstreamConfig: Sendable, Equatable, Codable {
    public var accountID: String
    public var baseURL: URL
    public var apiKey: String

    public init(
        accountID: String = "default",
        baseURL: URL = URL(string: "https://api.openai.com")!,
        apiKey: String
    ) {
        self.accountID = accountID
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public struct RelayGatewayConfig: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var localBearerToken: String?
    public var openAIUpstream: OpenAIUpstreamConfig?
    public var dataDirectory: URL
    public var retentionDays: Int
    public var version: String

    public init(
        host: String = "127.0.0.1",
        port: Int = 8787,
        localBearerToken: String? = nil,
        openAIUpstream: OpenAIUpstreamConfig? = nil,
        dataDirectory: URL = RelayGatewayConfig.defaultDataDirectory,
        retentionDays: Int = 90,
        version: String = RelayCoreVersion.current
    ) {
        self.host = host
        self.port = port
        self.localBearerToken = localBearerToken
        self.openAIUpstream = openAIUpstream
        self.dataDirectory = dataDirectory
        self.retentionDays = max(1, retentionDays)
        self.version = version
    }

    public static var defaultDataDirectory: URL {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("RelayBar", isDirectory: true)
    }
}

public struct BoundAddress: Sendable, Equatable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    public var baseURL: URL {
        URL(string: "http://\(host):\(port)")!
    }
}
