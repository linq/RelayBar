import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum RelayConfigSection: String, Sendable, Equatable, Hashable, Codable, CaseIterable, Identifiable {
    case chatGPTAccounts = "chatgpt_accounts"
    case openAIAccounts = "openai_accounts"
    case bailianAccounts = "bailian_accounts"
    case routing = "routing"
    case parameterOverrides = "parameter_overrides"
    case gatewayAndProxy = "gateway_and_proxy"

    public var id: String { rawValue }

    public var hasCredentialCategory: Bool {
        switch self {
        case .chatGPTAccounts, .openAIAccounts, .bailianAccounts, .gatewayAndProxy:
            return true
        case .routing, .parameterOverrides:
            return false
        }
    }

    public static let allSections: Set<RelayConfigSection> = Set(allCases)
}

public enum RelayConfigImportMode: String, Sendable, Equatable, Hashable, CaseIterable, Identifiable {
    case replace
    case merge

    public var id: String { rawValue }
}

public struct RelayConfigBundlePayload: Sendable, Equatable, Codable {
    public var chatGPTAccounts: [ChatGPTAccountConfig]?
    public var chatGPTPrimaryAccountID: String?
    public var selectedChatGPTAccountID: String?

    public var openAIAccounts: [OpenAIAccountConfig]?
    public var openAIPrimaryAccountID: String?

    public var bailianAccounts: [BailianAccountConfig]?
    public var bailianPrimaryAccountID: String?

    public var routingRules: [ModelRoutingRule]?
    public var defaultUpstreams: ProtocolDefaultUpstreams?

    public var parameterOverrideRules: [ParameterOverrideRule]?

    public var host: String?
    public var port: Int?
    public var localAuthEnabled: Bool?
    public var retentionDays: Int?
    public var defaultProxyMode: UpstreamProxyMode?
    public var upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode]?

    public init(
        chatGPTAccounts: [ChatGPTAccountConfig]? = nil,
        chatGPTPrimaryAccountID: String? = nil,
        selectedChatGPTAccountID: String? = nil,
        openAIAccounts: [OpenAIAccountConfig]? = nil,
        openAIPrimaryAccountID: String? = nil,
        bailianAccounts: [BailianAccountConfig]? = nil,
        bailianPrimaryAccountID: String? = nil,
        routingRules: [ModelRoutingRule]? = nil,
        defaultUpstreams: ProtocolDefaultUpstreams? = nil,
        parameterOverrideRules: [ParameterOverrideRule]? = nil,
        host: String? = nil,
        port: Int? = nil,
        localAuthEnabled: Bool? = nil,
        retentionDays: Int? = nil,
        defaultProxyMode: UpstreamProxyMode? = nil,
        upstreamProxyOverrides: [UpstreamType: UpstreamProxyMode]? = nil
    ) {
        self.chatGPTAccounts = chatGPTAccounts
        self.chatGPTPrimaryAccountID = chatGPTPrimaryAccountID
        self.selectedChatGPTAccountID = selectedChatGPTAccountID
        self.openAIAccounts = openAIAccounts
        self.openAIPrimaryAccountID = openAIPrimaryAccountID
        self.bailianAccounts = bailianAccounts
        self.bailianPrimaryAccountID = bailianPrimaryAccountID
        self.routingRules = routingRules
        self.defaultUpstreams = defaultUpstreams
        self.parameterOverrideRules = parameterOverrideRules
        self.host = host
        self.port = port
        self.localAuthEnabled = localAuthEnabled
        self.retentionDays = retentionDays
        self.defaultProxyMode = defaultProxyMode
        self.upstreamProxyOverrides = upstreamProxyOverrides
    }

    public static func from(
        config: RelayPersistedConfig,
        sections: Set<RelayConfigSection>
    ) -> RelayConfigBundlePayload {
        var payload = RelayConfigBundlePayload()
        if sections.contains(.chatGPTAccounts) {
            payload.chatGPTAccounts = config.chatGPTAccounts
            payload.chatGPTPrimaryAccountID = config.primaryAccountIDs[.chatGPT]
            payload.selectedChatGPTAccountID = config.selectedChatGPTAccountID
        }
        if sections.contains(.openAIAccounts) {
            payload.openAIAccounts = config.openAIAccounts
            payload.openAIPrimaryAccountID = config.primaryAccountIDs[.openAI]
        }
        if sections.contains(.bailianAccounts) {
            payload.bailianAccounts = config.bailianAccounts
            payload.bailianPrimaryAccountID = config.primaryAccountIDs[.bailian]
        }
        if sections.contains(.routing) {
            payload.routingRules = config.routingRules
            payload.defaultUpstreams = config.defaultUpstreams
        }
        if sections.contains(.parameterOverrides) {
            payload.parameterOverrideRules = config.parameterOverrideRules
        }
        if sections.contains(.gatewayAndProxy) {
            payload.host = config.host
            payload.port = config.port
            payload.localAuthEnabled = config.localAuthEnabled
            payload.retentionDays = config.retentionDays
            payload.defaultProxyMode = config.defaultProxyMode
            payload.upstreamProxyOverrides = config.upstreamProxyOverrides
        }
        return payload
    }
}

public struct RelayEncryptedCredentialsPayload: Sendable, Equatable, Codable {
    public static let algorithmName = "AES-256-GCM"
    public static let kdfName = "PBKDF2-HMAC-SHA256"
    public static let defaultIterations = 200_000

    public var algorithm: String
    public var kdf: String
    public var iterations: Int
    public var salt: String
    public var nonce: String
    public var ciphertext: String
    public var tag: String

    public init(
        algorithm: String = RelayEncryptedCredentialsPayload.algorithmName,
        kdf: String = RelayEncryptedCredentialsPayload.kdfName,
        iterations: Int = RelayEncryptedCredentialsPayload.defaultIterations,
        salt: String,
        nonce: String,
        ciphertext: String,
        tag: String
    ) {
        self.algorithm = algorithm
        self.kdf = kdf
        self.iterations = iterations
        self.salt = salt
        self.nonce = nonce
        self.ciphertext = ciphertext
        self.tag = tag
    }
}

public struct RelayConfigExportBundle: Sendable, Equatable, Codable {
    public static let formatIdentifier = "relaybar-config"
    public static let currentSchemaVersion = 1

    public var format: String
    public var schemaVersion: Int
    public var appVersion: String
    public var exportedAt: Date
    public var includedSections: [RelayConfigSection]
    public var config: RelayConfigBundlePayload
    public var encryptedCredentials: RelayEncryptedCredentialsPayload?

    public init(
        format: String = RelayConfigExportBundle.formatIdentifier,
        schemaVersion: Int = RelayConfigExportBundle.currentSchemaVersion,
        appVersion: String = RelayCoreVersion.current,
        exportedAt: Date = Date(),
        includedSections: [RelayConfigSection],
        config: RelayConfigBundlePayload,
        encryptedCredentials: RelayEncryptedCredentialsPayload? = nil
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.appVersion = appVersion
        self.exportedAt = exportedAt
        self.includedSections = includedSections
        self.config = config
        self.encryptedCredentials = encryptedCredentials
    }
}

public enum RelayConfigImportSourceKind: Sendable, Equatable {
    case bundle(schemaVersion: Int, appVersion: String, exportedAt: Date)
    case rawConfigJSON
}

public struct RelayConfigImportPreview: Sendable, Equatable {
    public let sourceKind: RelayConfigImportSourceKind
    public let availableSections: Set<RelayConfigSection>
    public let bundle: RelayConfigExportBundle

    public init(
        sourceKind: RelayConfigImportSourceKind,
        availableSections: Set<RelayConfigSection>,
        bundle: RelayConfigExportBundle
    ) {
        self.sourceKind = sourceKind
        self.availableSections = availableSections
        self.bundle = bundle
    }

    public var hasEncryptedCredentials: Bool {
        bundle.encryptedCredentials != nil
    }

    public var chatGPTAccountCount: Int {
        bundle.config.chatGPTAccounts?.count ?? 0
    }

    public var openAIAccountCount: Int {
        bundle.config.openAIAccounts?.count ?? 0
    }

    public var bailianAccountCount: Int {
        bundle.config.bailianAccounts?.count ?? 0
    }

    public var routingRuleCount: Int {
        bundle.config.routingRules?.count ?? 0
    }

    public var parameterOverrideRuleCount: Int {
        bundle.config.parameterOverrideRules?.count ?? 0
    }

    public var importedPort: Int? {
        bundle.config.port
    }

    public var importedHost: String? {
        bundle.config.host
    }

    public var importedLocalAuthEnabled: Bool? {
        bundle.config.localAuthEnabled
    }

    public func defaultSelectedSections(for mode: RelayConfigImportMode) -> Set<RelayConfigSection> {
        switch mode {
        case .replace:
            return availableSections
        case .merge:
            var selected = availableSections
            selected.remove(.gatewayAndProxy)
            if selected.isEmpty {
                return availableSections
            }
            return selected
        }
    }
}

public struct RelayConfigImportOptions: Sendable, Equatable {
    public var mode: RelayConfigImportMode
    public var selectedSections: Set<RelayConfigSection>
    public var includeCredentials: Bool
    public var passphrase: String?
    public var keepCurrentPort: Bool

    public init(
        mode: RelayConfigImportMode = .replace,
        selectedSections: Set<RelayConfigSection>,
        includeCredentials: Bool = true,
        passphrase: String? = nil,
        keepCurrentPort: Bool = false
    ) {
        self.mode = mode
        self.selectedSections = selectedSections
        self.includeCredentials = includeCredentials
        self.passphrase = passphrase
        self.keepCurrentPort = keepCurrentPort
    }
}

public enum RelayConfigImportWarning: Sendable, Equatable {
    case localAuthDisabledDueToMissingToken
    case danglingRoutingRuleAccountReference(rulePattern: String, upstreamType: UpstreamType, accountID: String)
    case accountsMissingCredentials(upstreamType: UpstreamType, accountIDs: [String])
    case invalidPrimaryAccountReset(upstreamType: UpstreamType, accountID: String)
}

public struct RelayConfigImportResolution: Sendable, Equatable {
    public let persistedConfig: RelayPersistedConfig
    public let credentials: RelayCredentials
    public let warnings: [RelayConfigImportWarning]
    public let appliedSections: Set<RelayConfigSection>
    public let didImportCredentials: Bool

    public init(
        persistedConfig: RelayPersistedConfig,
        credentials: RelayCredentials,
        warnings: [RelayConfigImportWarning],
        appliedSections: Set<RelayConfigSection>,
        didImportCredentials: Bool
    ) {
        self.persistedConfig = persistedConfig
        self.credentials = credentials
        self.warnings = warnings
        self.appliedSections = appliedSections
        self.didImportCredentials = didImportCredentials
    }
}

public enum RelayConfigTransferError: Error, Sendable, Equatable, LocalizedError {
    case emptySectionSelection
    case passphraseRequired
    case invalidPassphrase
    case unsupportedSchemaVersion(Int)
    case invalidFormat(String)
    case unrecognizedJSON
    case invalidPort(Int)
    case invalidRetentionDays(Int)
    case emptyAccountID(UpstreamType)
    case emptyRoutingPattern
    case emptyParameterRulePattern
    case invalidParameterOverride(ruleLabel: String, detail: String)
    case encryptionFailed(String)
    case decryptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptySectionSelection:
            return "Select at least one configuration section"
        case .passphraseRequired:
            return "A passphrase is required to encrypt or decrypt credentials"
        case .invalidPassphrase:
            return "Incorrect passphrase for encrypted credentials"
        case .unsupportedSchemaVersion(let version):
            return "Unsupported configuration schema version \(version)"
        case .invalidFormat(let format):
            return "Unrecognized configuration format '\(format)'"
        case .unrecognizedJSON:
            return "File is not a valid RelayBar configuration JSON"
        case .invalidPort(let port):
            return "Invalid listen port \(port) (expected 1–65535)"
        case .invalidRetentionDays(let days):
            return "Invalid retention days \(days) (expected at least 1)"
        case .emptyAccountID(let upstream):
            return "Imported \(upstream.rawValue) account has an empty ID"
        case .emptyRoutingPattern:
            return "Imported routing rule has an empty model pattern"
        case .emptyParameterRulePattern:
            return "Imported parameter override rule has an empty model pattern"
        case .invalidParameterOverride(let ruleLabel, let detail):
            return "Invalid parameter override rule '\(ruleLabel)': \(detail)"
        case .encryptionFailed(let detail):
            return "Failed to encrypt credentials: \(detail)"
        case .decryptionFailed(let detail):
            return "Failed to decrypt credentials: \(detail)"
        }
    }
}

public enum RelayConfigTransfer {
    private static let knownRawConfigKeys: Set<String> = [
        "host",
        "port",
        "localAuthEnabled",
        "retentionDays",
        "defaultProxyMode",
        "upstreamProxyOverrides",
        "openAIAccounts",
        "bailianAccounts",
        "chatGPTAccounts",
        "primaryAccountIDs",
        "selectedChatGPTAccountID",
        "defaultUpstreams",
        "routingRules",
        "parameterOverrideRules",
    ]

    public static func scopedCredentials(
        from credentials: RelayCredentials,
        config: RelayPersistedConfig,
        sections: Set<RelayConfigSection>
    ) -> RelayCredentials {
        var scoped = RelayCredentials()
        if sections.contains(.gatewayAndProxy),
           let token = credentials.localBearerToken?.trimmingCharacters(in: .whitespacesAndNewlines),
           !token.isEmpty
        {
            scoped.localBearerToken = token
        }
        if sections.contains(.openAIAccounts) {
            let validIDs = Set(config.openAIAccounts.map(\.id))
            scoped.openAIAPIKeys = credentials.openAIAPIKeys.filter {
                validIDs.contains($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        if sections.contains(.bailianAccounts) {
            let validIDs = Set(config.bailianAccounts.map(\.id))
            scoped.bailianAPIKeys = credentials.bailianAPIKeys.filter {
                validIDs.contains($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        if sections.contains(.chatGPTAccounts) {
            let validIDs = Set(config.chatGPTAccounts.map(\.id))
            scoped.chatGPTTokens = credentials.chatGPTTokens.filter {
                validIDs.contains($0.key) && !$0.value.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return scoped
    }

    public static func credentialCount(
        in credentials: RelayCredentials,
        config: RelayPersistedConfig,
        sections: Set<RelayConfigSection>
    ) -> Int {
        let scoped = scopedCredentials(from: credentials, config: config, sections: sections)
        return (scoped.localBearerToken != nil ? 1 : 0)
            + scoped.openAIAPIKeys.count
            + scoped.bailianAPIKeys.count
            + scoped.chatGPTTokens.count
    }

    public static func hasChatGPTCredentials(
        in credentials: RelayCredentials,
        config: RelayPersistedConfig,
        sections: Set<RelayConfigSection>
    ) -> Bool {
        let scoped = scopedCredentials(from: credentials, config: config, sections: sections)
        return !scoped.chatGPTTokens.isEmpty
    }

    public static func exportBundle(
        config: RelayPersistedConfig,
        credentials: RelayCredentials? = nil,
        sections: Set<RelayConfigSection> = RelayConfigSection.allSections,
        includeCredentials: Bool = false,
        passphrase: String? = nil,
        appVersion: String = RelayCoreVersion.current,
        exportedAt: Date = Date(),
        kdfIterations: Int = RelayEncryptedCredentialsPayload.defaultIterations
    ) throws -> RelayConfigExportBundle {
        guard !sections.isEmpty else {
            throw RelayConfigTransferError.emptySectionSelection
        }

        let orderedSections = RelayConfigSection.allCases.filter { sections.contains($0) }
        let payload = RelayConfigBundlePayload.from(config: config, sections: sections)

        var encryptedCredentials: RelayEncryptedCredentialsPayload?
        if includeCredentials {
            let trimmedPassphrase = passphrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedPassphrase.isEmpty else {
                throw RelayConfigTransferError.passphraseRequired
            }
            let rawCredentials = credentials ?? RelayCredentials()
            let scoped = scopedCredentials(from: rawCredentials, config: config, sections: sections)
            if !scoped.allSecrets.isEmpty {
                encryptedCredentials = try encryptCredentials(
                    scoped,
                    passphrase: trimmedPassphrase,
                    format: RelayConfigExportBundle.formatIdentifier,
                    schemaVersion: RelayConfigExportBundle.currentSchemaVersion,
                    iterations: kdfIterations
                )
            }
        }

        return RelayConfigExportBundle(
            format: RelayConfigExportBundle.formatIdentifier,
            schemaVersion: RelayConfigExportBundle.currentSchemaVersion,
            appVersion: appVersion,
            exportedAt: exportedAt,
            includedSections: orderedSections,
            config: payload,
            encryptedCredentials: encryptedCredentials
        )
    }

    public static func encodeBundle(_ bundle: RelayConfigExportBundle) throws -> Data {
        let encoder = makeEncoder()
        return try encoder.encode(bundle)
    }

    public static func exportData(
        config: RelayPersistedConfig,
        credentials: RelayCredentials? = nil,
        sections: Set<RelayConfigSection> = RelayConfigSection.allSections,
        includeCredentials: Bool = false,
        passphrase: String? = nil,
        appVersion: String = RelayCoreVersion.current,
        exportedAt: Date = Date(),
        kdfIterations: Int = RelayEncryptedCredentialsPayload.defaultIterations
    ) throws -> Data {
        let bundle = try exportBundle(
            config: config,
            credentials: credentials,
            sections: sections,
            includeCredentials: includeCredentials,
            passphrase: passphrase,
            appVersion: appVersion,
            exportedAt: exportedAt,
            kdfIterations: kdfIterations
        )
        return try encodeBundle(bundle)
    }

    public static func parseImportData(_ data: Data) throws -> RelayConfigImportPreview {
        let rootObject: Any
        do {
            rootObject = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw RelayConfigTransferError.unrecognizedJSON
        }

        guard let rootDict = rootObject as? [String: Any] else {
            throw RelayConfigTransferError.unrecognizedJSON
        }

        let decoder = makeDecoder()

        if let formatValue = rootDict["format"] {
            guard let format = formatValue as? String else {
                throw RelayConfigTransferError.invalidFormat(String(describing: formatValue))
            }
            guard format == RelayConfigExportBundle.formatIdentifier else {
                throw RelayConfigTransferError.invalidFormat(format)
            }
            if let versionNumber = rootDict["schemaVersion"] as? Int,
               versionNumber != RelayConfigExportBundle.currentSchemaVersion
            {
                throw RelayConfigTransferError.unsupportedSchemaVersion(versionNumber)
            }

            let bundle: RelayConfigExportBundle
            do {
                bundle = try decoder.decode(RelayConfigExportBundle.self, from: data)
            } catch {
                throw RelayConfigTransferError.unrecognizedJSON
            }

            guard bundle.schemaVersion == RelayConfigExportBundle.currentSchemaVersion else {
                throw RelayConfigTransferError.unsupportedSchemaVersion(bundle.schemaVersion)
            }

            let availableSections = Set(bundle.includedSections)
            guard !availableSections.isEmpty else {
                throw RelayConfigTransferError.emptySectionSelection
            }

            return RelayConfigImportPreview(
                sourceKind: .bundle(
                    schemaVersion: bundle.schemaVersion,
                    appVersion: bundle.appVersion,
                    exportedAt: bundle.exportedAt
                ),
                availableSections: availableSections,
                bundle: bundle
            )
        }

        // Backward-compatible fallback: raw RelayBar config.json
        let rootKeys = Set(rootDict.keys)
        guard !rootKeys.isDisjoint(with: knownRawConfigKeys) else {
            throw RelayConfigTransferError.unrecognizedJSON
        }

        let persisted: RelayPersistedConfig
        do {
            persisted = try decoder.decode(RelayPersistedConfig.self, from: data)
        } catch {
            throw RelayConfigTransferError.unrecognizedJSON
        }

        let payload = RelayConfigBundlePayload.from(
            config: persisted,
            sections: RelayConfigSection.allSections
        )
        let bundle = RelayConfigExportBundle(
            format: RelayConfigExportBundle.formatIdentifier,
            schemaVersion: RelayConfigExportBundle.currentSchemaVersion,
            appVersion: RelayCoreVersion.current,
            exportedAt: Date(timeIntervalSince1970: 0),
            includedSections: RelayConfigSection.allCases,
            config: payload,
            encryptedCredentials: nil
        )
        return RelayConfigImportPreview(
            sourceKind: .rawConfigJSON,
            availableSections: RelayConfigSection.allSections,
            bundle: bundle
        )
    }

    public static func resolveImport(
        preview: RelayConfigImportPreview,
        currentConfig: RelayPersistedConfig,
        currentCredentials: RelayCredentials,
        options: RelayConfigImportOptions
    ) throws -> RelayConfigImportResolution {
        let effectiveSections = options.selectedSections.intersection(preview.availableSections)
        guard !effectiveSections.isEmpty else {
            throw RelayConfigTransferError.emptySectionSelection
        }

        try validateSelectedPayload(
            preview.bundle.config,
            sections: effectiveSections,
            keepCurrentPort: options.keepCurrentPort
        )

        var importedCredentials: RelayCredentials?
        var didImportCredentials = false
        if options.includeCredentials, let encrypted = preview.bundle.encryptedCredentials {
            let trimmedPassphrase = options.passphrase?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedPassphrase.isEmpty else {
                throw RelayConfigTransferError.passphraseRequired
            }
            importedCredentials = try decryptCredentials(
                from: encrypted,
                passphrase: trimmedPassphrase,
                format: preview.bundle.format,
                schemaVersion: preview.bundle.schemaVersion
            )
            didImportCredentials = true
        }

        return mergeOrReplace(
            payload: preview.bundle.config,
            importedCredentials: importedCredentials,
            didImportCredentials: didImportCredentials,
            effectiveSections: effectiveSections,
            currentConfig: currentConfig,
            currentCredentials: currentCredentials,
            options: options
        )
    }

    /// Computes non-blocking preview warnings without requiring decryption passphrase.
    public static func previewWarnings(
        preview: RelayConfigImportPreview,
        currentConfig: RelayPersistedConfig,
        currentCredentials: RelayCredentials,
        options: RelayConfigImportOptions
    ) -> [RelayConfigImportWarning] {
        let effectiveSections = options.selectedSections.intersection(preview.availableSections)
        guard !effectiveSections.isEmpty else { return [] }

        let assumeCredentialsWillBeImported = options.includeCredentials && preview.hasEncryptedCredentials
        let simulatedResolution = mergeOrReplace(
            payload: preview.bundle.config,
            importedCredentials: nil,
            didImportCredentials: false,
            effectiveSections: effectiveSections,
            currentConfig: currentConfig,
            currentCredentials: currentCredentials,
            options: options,
            suppressCredentialWarnings: assumeCredentialsWillBeImported
        )
        return simulatedResolution.warnings
    }

    // MARK: - Resolution Engine

    private static func validateSelectedPayload(
        _ payload: RelayConfigBundlePayload,
        sections: Set<RelayConfigSection>,
        keepCurrentPort: Bool
    ) throws {
        if sections.contains(.chatGPTAccounts) {
            for account in payload.chatGPTAccounts ?? [] {
                if account.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RelayConfigTransferError.emptyAccountID(.chatGPT)
                }
            }
        }
        if sections.contains(.openAIAccounts) {
            for account in payload.openAIAccounts ?? [] {
                if account.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RelayConfigTransferError.emptyAccountID(.openAI)
                }
            }
        }
        if sections.contains(.bailianAccounts) {
            for account in payload.bailianAccounts ?? [] {
                if account.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RelayConfigTransferError.emptyAccountID(.bailian)
                }
            }
        }
        if sections.contains(.routing) {
            for rule in payload.routingRules ?? [] {
                if rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RelayConfigTransferError.emptyRoutingPattern
                }
            }
        }
        if sections.contains(.parameterOverrides) {
            for rule in payload.parameterOverrideRules ?? [] {
                if rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    throw RelayConfigTransferError.emptyParameterRulePattern
                }
                for op in rule.bodyOperations {
                    if let validationError = ParameterOverrideEngine.validateOperation(op) {
                        throw RelayConfigTransferError.invalidParameterOverride(
                            ruleLabel: rule.displayLabel,
                            detail: validationError.localizedDescription
                        )
                    }
                }
            }
        }
        if sections.contains(.gatewayAndProxy) {
            if !keepCurrentPort, let port = payload.port, !(1...65_535).contains(port) {
                throw RelayConfigTransferError.invalidPort(port)
            }
            if let retentionDays = payload.retentionDays, retentionDays < 1 {
                throw RelayConfigTransferError.invalidRetentionDays(retentionDays)
            }
        }
    }

    private static func mergeOrReplace(
        payload: RelayConfigBundlePayload,
        importedCredentials: RelayCredentials?,
        didImportCredentials: Bool,
        effectiveSections: Set<RelayConfigSection>,
        currentConfig: RelayPersistedConfig,
        currentCredentials: RelayCredentials,
        options: RelayConfigImportOptions,
        suppressCredentialWarnings: Bool = false
    ) -> RelayConfigImportResolution {
        var nextConfig = currentConfig
        var nextCredentials = currentCredentials
        var warnings: [RelayConfigImportWarning] = []

        // 1. ChatGPT Accounts
        if effectiveSections.contains(.chatGPTAccounts) {
            let incoming = payload.chatGPTAccounts ?? []
            switch options.mode {
            case .replace:
                nextConfig.chatGPTAccounts = incoming
                nextConfig.primaryAccountIDs[.chatGPT] = payload.chatGPTPrimaryAccountID
                nextConfig.selectedChatGPTAccountID = payload.selectedChatGPTAccountID

                let validIDs = Set(incoming.map(\.id))
                if let importedCredentials {
                    nextCredentials.chatGPTTokens = importedCredentials.chatGPTTokens.filter { validIDs.contains($0.key) }
                } else {
                    nextCredentials.chatGPTTokens = nextCredentials.chatGPTTokens.filter { validIDs.contains($0.key) }
                }
            case .merge:
                nextConfig.chatGPTAccounts = upsertByID(existing: nextConfig.chatGPTAccounts, incoming: incoming)
                let validIDs = Set(nextConfig.chatGPTAccounts.map(\.id))
                if let currentPrimary = nextConfig.primaryAccountIDs[.chatGPT], validIDs.contains(currentPrimary) {
                    // keep local
                } else if let incomingPrimary = payload.chatGPTPrimaryAccountID, validIDs.contains(incomingPrimary) {
                    nextConfig.primaryAccountIDs[.chatGPT] = incomingPrimary
                }
                if let currentSelected = nextConfig.selectedChatGPTAccountID, validIDs.contains(currentSelected) {
                    // keep local
                } else if let incomingSelected = payload.selectedChatGPTAccountID, validIDs.contains(incomingSelected) {
                    nextConfig.selectedChatGPTAccountID = incomingSelected
                }
                if let importedCredentials {
                    for (accountID, cred) in importedCredentials.chatGPTTokens where validIDs.contains(accountID) {
                        nextCredentials.chatGPTTokens[accountID] = cred
                    }
                }
            }
        }

        // 2. OpenAI Accounts
        if effectiveSections.contains(.openAIAccounts) {
            let incoming = payload.openAIAccounts ?? []
            switch options.mode {
            case .replace:
                nextConfig.openAIAccounts = incoming
                nextConfig.primaryAccountIDs[.openAI] = payload.openAIPrimaryAccountID

                let validIDs = Set(incoming.map(\.id))
                if let importedCredentials {
                    nextCredentials.openAIAPIKeys = importedCredentials.openAIAPIKeys.filter { validIDs.contains($0.key) }
                } else {
                    nextCredentials.openAIAPIKeys = nextCredentials.openAIAPIKeys.filter { validIDs.contains($0.key) }
                }
            case .merge:
                nextConfig.openAIAccounts = upsertByID(existing: nextConfig.openAIAccounts, incoming: incoming)
                let validIDs = Set(nextConfig.openAIAccounts.map(\.id))
                if let currentPrimary = nextConfig.primaryAccountIDs[.openAI], validIDs.contains(currentPrimary) {
                    // keep local
                } else if let incomingPrimary = payload.openAIPrimaryAccountID, validIDs.contains(incomingPrimary) {
                    nextConfig.primaryAccountIDs[.openAI] = incomingPrimary
                }
                if let importedCredentials {
                    for (accountID, apiKey) in importedCredentials.openAIAPIKeys where validIDs.contains(accountID) {
                        nextCredentials.openAIAPIKeys[accountID] = apiKey
                    }
                }
            }
        }

        // 3. Bailian Accounts
        if effectiveSections.contains(.bailianAccounts) {
            let incoming = payload.bailianAccounts ?? []
            switch options.mode {
            case .replace:
                nextConfig.bailianAccounts = incoming
                nextConfig.primaryAccountIDs[.bailian] = payload.bailianPrimaryAccountID

                let validIDs = Set(incoming.map(\.id))
                if let importedCredentials {
                    nextCredentials.bailianAPIKeys = importedCredentials.bailianAPIKeys.filter { validIDs.contains($0.key) }
                } else {
                    nextCredentials.bailianAPIKeys = nextCredentials.bailianAPIKeys.filter { validIDs.contains($0.key) }
                }
            case .merge:
                nextConfig.bailianAccounts = upsertByID(existing: nextConfig.bailianAccounts, incoming: incoming)
                let validIDs = Set(nextConfig.bailianAccounts.map(\.id))
                if let currentPrimary = nextConfig.primaryAccountIDs[.bailian], validIDs.contains(currentPrimary) {
                    // keep local
                } else if let incomingPrimary = payload.bailianPrimaryAccountID, validIDs.contains(incomingPrimary) {
                    nextConfig.primaryAccountIDs[.bailian] = incomingPrimary
                }
                if let importedCredentials {
                    for (accountID, apiKey) in importedCredentials.bailianAPIKeys where validIDs.contains(accountID) {
                        nextCredentials.bailianAPIKeys[accountID] = apiKey
                    }
                }
            }
        }

        // 4. Routing Rules & Protocol Default Upstreams
        if effectiveSections.contains(.routing) {
            let incomingRules = payload.routingRules ?? []
            switch options.mode {
            case .replace:
                nextConfig.routingRules = incomingRules
                if let defaults = payload.defaultUpstreams {
                    nextConfig.defaultUpstreams = defaults
                }
            case .merge:
                nextConfig.routingRules = upsertByID(existing: nextConfig.routingRules, incoming: incomingRules)
                if effectiveSections.contains(.gatewayAndProxy), let defaults = payload.defaultUpstreams {
                    nextConfig.defaultUpstreams = defaults
                }
            }
        }

        // 5. Parameter Override Rules
        if effectiveSections.contains(.parameterOverrides) {
            let incomingRules = payload.parameterOverrideRules ?? []
            switch options.mode {
            case .replace:
                nextConfig.parameterOverrideRules = incomingRules
            case .merge:
                nextConfig.parameterOverrideRules = upsertByID(
                    existing: nextConfig.parameterOverrideRules,
                    incoming: incomingRules
                )
            }
        }

        // 6. Gateway & Proxy Settings
        if effectiveSections.contains(.gatewayAndProxy) {
            if let host = payload.host {
                let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
                nextConfig.host = trimmed.isEmpty ? "127.0.0.1" : trimmed
            }
            if !options.keepCurrentPort, let port = payload.port {
                nextConfig.port = port
            }
            if let localAuthEnabled = payload.localAuthEnabled {
                nextConfig.localAuthEnabled = localAuthEnabled
            }
            if let retentionDays = payload.retentionDays {
                nextConfig.retentionDays = max(1, retentionDays)
            }
            if let defaultProxyMode = payload.defaultProxyMode {
                nextConfig.defaultProxyMode = defaultProxyMode
            }
            if let upstreamProxyOverrides = payload.upstreamProxyOverrides {
                nextConfig.upstreamProxyOverrides = upstreamProxyOverrides
            }

            if let importedCredentials {
                let incomingToken = importedCredentials.localBearerToken?.trimmingCharacters(in: .whitespacesAndNewlines)
                switch options.mode {
                case .replace:
                    nextCredentials.localBearerToken = (incomingToken?.isEmpty == false) ? incomingToken : nil
                case .merge:
                    if let incomingToken, !incomingToken.isEmpty {
                        nextCredentials.localBearerToken = incomingToken
                    }
                }
            }

            if nextConfig.localAuthEnabled {
                let effectiveToken = nextCredentials.localBearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if effectiveToken.isEmpty && !suppressCredentialWarnings {
                    nextConfig.localAuthEnabled = false
                    warnings.append(.localAuthDisabledDueToMissingToken)
                }
            }
        }

        // Post-resolution referential integrity cleanup & warnings
        let validAccountIDs: [UpstreamType: Set<String>] = [
            .chatGPT: Set(nextConfig.chatGPTAccounts.map(\.id)),
            .openAI: Set(nextConfig.openAIAccounts.map(\.id)),
            .bailian: Set(nextConfig.bailianAccounts.map(\.id)),
        ]

        for upstream in [UpstreamType.chatGPT, .openAI, .bailian] {
            let validIDs = validAccountIDs[upstream] ?? []
            if let primaryID = nextConfig.primaryAccountIDs[upstream], !validIDs.contains(primaryID) {
                warnings.append(.invalidPrimaryAccountReset(upstreamType: upstream, accountID: primaryID))
                nextConfig.primaryAccountIDs[upstream] = firstAccountID(for: upstream, in: nextConfig)
            } else if nextConfig.primaryAccountIDs[upstream] == nil,
                      let firstID = firstAccountID(for: upstream, in: nextConfig)
            {
                nextConfig.primaryAccountIDs[upstream] = firstID
            }
        }

        if let selectedChatGPT = nextConfig.selectedChatGPTAccountID,
           !(validAccountIDs[.chatGPT]?.contains(selectedChatGPT) ?? false)
        {
            nextConfig.selectedChatGPTAccountID = nextConfig.primaryAccountIDs[.chatGPT]
                ?? nextConfig.chatGPTAccounts.first?.id
        }

        // Routing rule target account warnings
        if effectiveSections.contains(.routing)
            || effectiveSections.contains(.chatGPTAccounts)
            || effectiveSections.contains(.openAIAccounts)
            || effectiveSections.contains(.bailianAccounts)
        {
            for rule in nextConfig.routingRules where rule.isEnabled {
                guard let targetAccountID = rule.targetAccountID, !targetAccountID.isEmpty else { continue }
                let valid = validAccountIDs[rule.upstreamType] ?? []
                if !valid.contains(targetAccountID) {
                    warnings.append(
                        .danglingRoutingRuleAccountReference(
                            rulePattern: rule.pattern,
                            upstreamType: rule.upstreamType,
                            accountID: targetAccountID
                        )
                    )
                }
            }
        }

        // Missing credentials warnings for selected account sections
        if !suppressCredentialWarnings {
            if effectiveSections.contains(.chatGPTAccounts) {
                let missing = nextConfig.chatGPTAccounts
                    .filter { $0.isEnabled && (nextCredentials.chatGPTTokens[$0.id]?.accessToken.isEmpty ?? true) }
                    .map(\.id)
                if !missing.isEmpty {
                    warnings.append(.accountsMissingCredentials(upstreamType: .chatGPT, accountIDs: missing))
                }
            }
            if effectiveSections.contains(.openAIAccounts) {
                let missing = nextConfig.openAIAccounts
                    .filter { $0.isEnabled && (nextCredentials.openAIAPIKeys[$0.id]?.isEmpty ?? true) }
                    .map(\.id)
                if !missing.isEmpty {
                    warnings.append(.accountsMissingCredentials(upstreamType: .openAI, accountIDs: missing))
                }
            }
            if effectiveSections.contains(.bailianAccounts) {
                let missing = nextConfig.bailianAccounts
                    .filter { $0.isEnabled && (nextCredentials.bailianAPIKeys[$0.id]?.isEmpty ?? true) }
                    .map(\.id)
                if !missing.isEmpty {
                    warnings.append(.accountsMissingCredentials(upstreamType: .bailian, accountIDs: missing))
                }
            }
        }

        return RelayConfigImportResolution(
            persistedConfig: nextConfig,
            credentials: nextCredentials,
            warnings: warnings,
            appliedSections: effectiveSections,
            didImportCredentials: didImportCredentials
        )
    }

    private static func upsertByID<T: Identifiable>(existing: [T], incoming: [T]) -> [T] where T.ID: Equatable {
        var result = existing
        for item in incoming {
            if let idx = result.firstIndex(where: { $0.id == item.id }) {
                result[idx] = item
            } else {
                result.append(item)
            }
        }
        return result
    }

    private static func firstAccountID(for upstream: UpstreamType, in config: RelayPersistedConfig) -> String? {
        switch upstream {
        case .chatGPT:
            return config.chatGPTAccounts.first?.id
        case .openAI:
            return config.openAIAccounts.first?.id
        case .bailian:
            return config.bailianAccounts.first?.id
        }
    }

    // MARK: - Encryption / Decryption (PBKDF2-HMAC-SHA256 + AES-256-GCM)

    public static func encryptCredentials(
        _ credentials: RelayCredentials,
        passphrase: String,
        format: String = RelayConfigExportBundle.formatIdentifier,
        schemaVersion: Int = RelayConfigExportBundle.currentSchemaVersion,
        iterations: Int = RelayEncryptedCredentialsPayload.defaultIterations
    ) throws -> RelayEncryptedCredentialsPayload {
        guard !passphrase.isEmpty else {
            throw RelayConfigTransferError.passphraseRequired
        }
        let plaintext: Data
        do {
            plaintext = try makeEncoder().encode(credentials)
        } catch {
            throw RelayConfigTransferError.encryptionFailed(error.localizedDescription)
        }

        let salt = try randomBytes(count: 16)
        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: max(10_000, iterations))
        let nonce = AES.GCM.Nonce()
        let aad = Data("\(format):v\(schemaVersion)".utf8)

        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad)
        } catch {
            throw RelayConfigTransferError.encryptionFailed(error.localizedDescription)
        }

        return RelayEncryptedCredentialsPayload(
            algorithm: RelayEncryptedCredentialsPayload.algorithmName,
            kdf: RelayEncryptedCredentialsPayload.kdfName,
            iterations: max(10_000, iterations),
            salt: salt.base64EncodedString(),
            nonce: Data(nonce).base64EncodedString(),
            ciphertext: sealedBox.ciphertext.base64EncodedString(),
            tag: sealedBox.tag.base64EncodedString()
        )
    }

    public static func decryptCredentials(
        from payload: RelayEncryptedCredentialsPayload,
        passphrase: String,
        format: String = RelayConfigExportBundle.formatIdentifier,
        schemaVersion: Int = RelayConfigExportBundle.currentSchemaVersion
    ) throws -> RelayCredentials {
        guard !passphrase.isEmpty else {
            throw RelayConfigTransferError.passphraseRequired
        }
        guard payload.algorithm == RelayEncryptedCredentialsPayload.algorithmName else {
            throw RelayConfigTransferError.decryptionFailed("Unsupported cipher '\(payload.algorithm)'")
        }
        guard payload.kdf == RelayEncryptedCredentialsPayload.kdfName else {
            throw RelayConfigTransferError.decryptionFailed("Unsupported KDF '\(payload.kdf)'")
        }
        guard payload.iterations >= 10_000,
              let salt = Data(base64Encoded: payload.salt),
              salt.count >= 8,
              let nonceData = Data(base64Encoded: payload.nonce),
              let ciphertext = Data(base64Encoded: payload.ciphertext),
              let tag = Data(base64Encoded: payload.tag)
        else {
            throw RelayConfigTransferError.decryptionFailed("Malformed encrypted credentials envelope")
        }

        let key = try deriveKey(passphrase: passphrase, salt: salt, iterations: payload.iterations)
        let aad = Data("\(format):v\(schemaVersion)".utf8)

        let nonce: AES.GCM.Nonce
        let sealedBox: AES.GCM.SealedBox
        do {
            nonce = try AES.GCM.Nonce(data: nonceData)
            sealedBox = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        } catch {
            throw RelayConfigTransferError.decryptionFailed("Malformed AES-GCM parameters")
        }

        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: aad)
        } catch CryptoKitError.authenticationFailure {
            throw RelayConfigTransferError.invalidPassphrase
        } catch {
            throw RelayConfigTransferError.invalidPassphrase
        }

        do {
            return try makeDecoder().decode(RelayCredentials.self, from: plaintext)
        } catch {
            throw RelayConfigTransferError.decryptionFailed("Decrypted payload is not valid credentials JSON")
        }
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = Data(count: count)
        let status = bytes.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let baseAddress = rawBuffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, baseAddress)
        }
        guard status == errSecSuccess else {
            throw RelayConfigTransferError.encryptionFailed("SecRandomCopyBytes failed (\(status))")
        }
        return bytes
    }

    private static func deriveKey(passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let passwordData = Data(passphrase.utf8)
        var derivedBytes = Data(count: 32)
        let status = derivedBytes.withUnsafeMutableBytes { derivedPtr -> Int32 in
            salt.withUnsafeBytes { saltPtr -> Int32 in
                passwordData.withUnsafeBytes { passwordPtr -> Int32 in
                    guard let out = derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                          let saltBase = saltPtr.bindMemory(to: UInt8.self).baseAddress,
                          let passBase = passwordPtr.bindMemory(to: Int8.self).baseAddress
                    else {
                        return Int32(kCCParamError)
                    }
                    return CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBase,
                        passwordData.count,
                        saltBase,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        out,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw RelayConfigTransferError.encryptionFailed("PBKDF2 failed (\(status))")
        }
        return SymmetricKey(data: derivedBytes)
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
