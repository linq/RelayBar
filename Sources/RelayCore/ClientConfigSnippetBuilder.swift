import Foundation
import Security

public enum RelayTokenGenerator {
    public static func generateLocalBearerToken(byteCount: Int = 24) -> String {
        let clampedCount = max(16, byteCount)
        var bytes = [UInt8](repeating: 0, count: clampedCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, clampedCount, &bytes)
        if status != errSecSuccess {
            for idx in 0..<clampedCount {
                bytes[idx] = UInt8.random(in: 0...255)
            }
        }
        return "rb_" + ChatGPTJWTInspector.base64URLEncode(Data(bytes))
    }
}

public enum ClientSnippetKind: String, CaseIterable, Identifiable, Sendable {
    case codexCLI
    case claudeCode
    case genericOpenAI

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .codexCLI:
            return "Codex CLI"
        case .claudeCode:
            return "Claude Code"
        case .genericOpenAI:
            return "OpenAI"
        }
    }

    public var shortTitle: String {
        switch self {
        case .codexCLI:
            return "Codex"
        case .claudeCode:
            return "Claude"
        case .genericOpenAI:
            return "OpenAI"
        }
    }
}

public struct ClientConfigSnippet: Sendable, Equatable, Identifiable {
    public var id: String { kind.rawValue }
    public let kind: ClientSnippetKind
    public let title: String
    public let hint: String
    public let language: String
    public let content: String

    public init(
        kind: ClientSnippetKind,
        title: String,
        hint: String,
        language: String,
        content: String
    ) {
        self.kind = kind
        self.title = title
        self.hint = hint
        self.language = language
        self.content = content
    }
}

/// Pure, read-only configuration snippet generator for clipboard copy.
/// Never reads or writes external client configuration files.
public enum ClientConfigSnippetBuilder {
    public static func buildAll(
        host: String,
        port: Int,
        localAuthEnabled: Bool,
        localBearerToken: String?
    ) -> [ClientConfigSnippet] {
        ClientSnippetKind.allCases.map {
            buildSnippet(
                kind: $0,
                host: host,
                port: port,
                localAuthEnabled: localAuthEnabled,
                localBearerToken: localBearerToken
            )
        }
    }

    public static func buildSnippet(
        kind: ClientSnippetKind,
        for config: RelayGatewayConfig,
        boundPort: Int? = nil
    ) -> ClientConfigSnippet {
        buildSnippet(
            kind: kind,
            host: config.host,
            port: boundPort ?? config.port,
            localAuthEnabled: config.localAuthEnabled,
            localBearerToken: config.localBearerToken
        )
    }

    public static func buildSnippet(
        kind: ClientSnippetKind,
        host: String,
        port: Int,
        localAuthEnabled: Bool,
        localBearerToken: String?
    ) -> ClientConfigSnippet {
        let resolvedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "127.0.0.1" : host
        let baseURL = "http://\(resolvedHost):\(port)"
        let tokenValue: String
        if localAuthEnabled {
            let trimmed = localBearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            tokenValue = trimmed.isEmpty ? "<your-relaybar-token>" : trimmed
        } else {
            tokenValue = "relaybar-local"
        }

        switch kind {
        case .codexCLI:
            let content = """
            # ~/.codex/config.toml (read-only snippet)
            model_provider = "relaybar"

            [model_providers.relaybar]
            name = "RelayBar"
            base_url = "\(baseURL)/chatgpt/v1"
            wire_api = "responses"
            env_key = "RELAYBAR_API_KEY"

            # export RELAYBAR_API_KEY="\(tokenValue)"
            """
            return ClientConfigSnippet(
                kind: .codexCLI,
                title: "Codex CLI",
                hint: "~/.codex/config.toml",
                language: "toml",
                content: content
            )

        case .claudeCode:
            let content = """
            # Claude Code (Anthropic Messages -> Bailian)
            export ANTHROPIC_BASE_URL="\(baseURL)/bailian/anthropic"
            export ANTHROPIC_API_KEY="\(tokenValue)"
            """
            return ClientConfigSnippet(
                kind: .claudeCode,
                title: "Claude Code",
                hint: "Anthropic Messages",
                language: "bash",
                content: content
            )

        case .genericOpenAI:
            let content = """
            # Generic OpenAI client (uses routing rules)
            export OPENAI_BASE_URL="\(baseURL)/v1"
            export OPENAI_API_KEY="\(tokenValue)"

            # Explicit prefixes:
            #   \(baseURL)/openai/v1
            #   \(baseURL)/bailian/v1
            #   \(baseURL)/chatgpt/v1
            """
            return ClientConfigSnippet(
                kind: .genericOpenAI,
                title: "OpenAI / Generic",
                hint: "Root /v1 Router",
                language: "bash",
                content: content
            )
        }
    }
}
