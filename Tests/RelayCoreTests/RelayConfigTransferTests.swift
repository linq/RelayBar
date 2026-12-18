import Darwin
import Foundation
import RelayCore
import Testing

@Suite("RelayConfigTransfer")
struct RelayConfigTransferTests {
    private static func filePermissions(at url: URL) throws -> UInt16 {
        var statBuf = stat()
        guard stat(url.path, &statBuf) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
        }
        return UInt16(statBuf.st_mode & 0o777)
    }

    private static func makeSampleConfig() -> RelayPersistedConfig {
        RelayPersistedConfig(
            host: "127.0.0.1",
            port: 8899,
            localAuthEnabled: true,
            retentionDays: 180,
            defaultProxyMode: .custom(host: "127.0.0.1", port: 7890, scheme: .socks5),
            upstreamProxyOverrides: [.bailian: .direct],
            openAIAccounts: [
                OpenAIAccountConfig(
                    id: "oa-1",
                    displayName: "OpenAI Work",
                    baseURL: URL(string: "https://api.openai.com")!,
                    isEnabled: true,
                    models: ["gpt-5"]
                )
            ],
            bailianAccounts: [
                BailianAccountConfig(
                    id: "bl-1",
                    displayName: "Bailian Domestic",
                    baseURL: BailianRegionPreset.domestic.baseURL,
                    isEnabled: true,
                    models: ["qwen3-coder-plus"]
                )
            ],
            chatGPTAccounts: [
                ChatGPTAccountConfig(
                    id: "cg-1",
                    displayName: "Personal ChatGPT",
                    email: "alice@example.com",
                    planType: "plus",
                    isEnabled: true
                )
            ],
            primaryAccountIDs: [
                .openAI: "oa-1",
                .bailian: "bl-1",
                .chatGPT: "cg-1",
            ],
            selectedChatGPTAccountID: "cg-1",
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .openAI,
                responses: .chatGPT,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(
                    id: "route-qwen",
                    pattern: "qwen*",
                    upstreamType: .bailian,
                    targetAccountID: "bl-1",
                    targetModel: "qwen3-coder-plus",
                    isEnabled: true
                )
            ],
            parameterOverrideRules: [
                ParameterOverrideRule(
                    id: "param-no-think",
                    name: "Disable Thinking",
                    pattern: "qwen3*",
                    matchTarget: .effectiveModel,
                    upstreamType: .bailian,
                    protocolKind: .openAIChatCompletions,
                    bodyOperations: [
                        ParameterOverrideOperation(
                            id: "op-1",
                            path: "enable_thinking",
                            kind: .set,
                            value: .bool(false)
                        )
                    ],
                    isEnabled: true
                )
            ]
        )
    }

    private static func makeSampleCredentials() -> RelayCredentials {
        RelayCredentials(
            localBearerToken: "rb_local_secret_123456",
            openAIAPIKeys: ["oa-1": "sk-openai-secret-111"],
            bailianAPIKeys: ["bl-1": "sk-bailian-secret-222"],
            chatGPTTokens: [
                "cg-1": ChatGPTOAuthCredential(
                    accessToken: "cg-access-secret-333",
                    refreshToken: "cg-refresh-secret-444",
                    accountID: "acct_123",
                    expiresAt: Date(timeIntervalSince1970: 1_800_000_000)
                )
            ]
        )
    }

    @Test("Plaintext full export omits all secrets and roundtrips through parser")
    func plaintextFullExportRoundtrip() throws {
        let config = Self.makeSampleConfig()
        let credentials = Self.makeSampleCredentials()

        let data = try RelayConfigTransfer.exportData(
            config: config,
            credentials: credentials,
            sections: RelayConfigSection.allSections,
            includeCredentials: false,
            passphrase: nil,
            appVersion: "0.1.0",
            exportedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )

        let rawText = try #require(String(data: data, encoding: .utf8))
        #expect(!rawText.contains("rb_local_secret_123456"))
        #expect(!rawText.contains("sk-openai-secret-111"))
        #expect(!rawText.contains("sk-bailian-secret-222"))
        #expect(!rawText.contains("cg-access-secret-333"))
        #expect(!rawText.contains("cg-refresh-secret-444"))

        let preview = try RelayConfigTransfer.parseImportData(data)
        #expect(!preview.hasEncryptedCredentials)
        #expect(preview.availableSections == RelayConfigSection.allSections)
        #expect(preview.openAIAccountCount == 1)
        #expect(preview.bailianAccountCount == 1)
        #expect(preview.chatGPTAccountCount == 1)
        #expect(preview.routingRuleCount == 1)
        #expect(preview.parameterOverrideRuleCount == 1)
        #expect(preview.importedPort == 8899)
    }

    @Test("Partial export only serializes selected sections and scopes encrypted credentials")
    func partialExportOmitsUnselectedSectionsAndScopesCredentials() throws {
        let config = Self.makeSampleConfig()
        let credentials = Self.makeSampleCredentials()
        let selected: Set<RelayConfigSection> = [.openAIAccounts, .bailianAccounts]

        let data = try RelayConfigTransfer.exportData(
            config: config,
            credentials: credentials,
            sections: selected,
            includeCredentials: true,
            passphrase: "correct horse battery staple",
            kdfIterations: 10_000
        )

        let rawText = try #require(String(data: data, encoding: .utf8))
        // Unselected ChatGPT email and proxy host must not appear anywhere in the exported JSON
        #expect(!rawText.contains("alice@example.com"))
        #expect(!rawText.contains("7890"))
        #expect(!rawText.contains("route-qwen"))
        #expect(!rawText.contains("enable_thinking"))
        // Secrets must be encrypted, never plaintext
        #expect(!rawText.contains("sk-openai-secret-111"))
        #expect(!rawText.contains("sk-bailian-secret-222"))

        let preview = try RelayConfigTransfer.parseImportData(data)
        #expect(preview.availableSections == selected)
        #expect(preview.hasEncryptedCredentials)
        #expect(preview.bundle.config.chatGPTAccounts == nil)
        #expect(preview.bundle.config.port == nil)

        let encrypted = try #require(preview.bundle.encryptedCredentials)
        let decrypted = try RelayConfigTransfer.decryptCredentials(
            from: encrypted,
            passphrase: "correct horse battery staple"
        )
        #expect(decrypted.openAIAPIKeys == ["oa-1": "sk-openai-secret-111"])
        #expect(decrypted.bailianAPIKeys == ["bl-1": "sk-bailian-secret-222"])
        #expect(decrypted.chatGPTTokens.isEmpty)
        #expect(decrypted.localBearerToken == nil)
    }

    @Test("Encrypted credentials reject wrong passphrase and support skipping credentials on import")
    func encryptedCredentialsPassphraseHandlingAndSkip() throws {
        let config = Self.makeSampleConfig()
        let credentials = Self.makeSampleCredentials()

        let data = try RelayConfigTransfer.exportData(
            config: config,
            credentials: credentials,
            sections: RelayConfigSection.allSections,
            includeCredentials: true,
            passphrase: "my-strong-passphrase",
            kdfIterations: 10_000
        )

        let preview = try RelayConfigTransfer.parseImportData(data)
        #expect(preview.hasEncryptedCredentials)
        // Outer config is readable before decryption
        #expect(preview.openAIAccountCount == 1)

        #expect(throws: RelayConfigTransferError.passphraseRequired) {
            _ = try RelayConfigTransfer.resolveImport(
                preview: preview,
                currentConfig: RelayPersistedConfig(),
                currentCredentials: RelayCredentials(),
                options: RelayConfigImportOptions(
                    mode: .replace,
                    selectedSections: RelayConfigSection.allSections,
                    includeCredentials: true,
                    passphrase: ""
                )
            )
        }

        #expect(throws: RelayConfigTransferError.invalidPassphrase) {
            _ = try RelayConfigTransfer.resolveImport(
                preview: preview,
                currentConfig: RelayPersistedConfig(),
                currentCredentials: RelayCredentials(),
                options: RelayConfigImportOptions(
                    mode: .replace,
                    selectedSections: RelayConfigSection.allSections,
                    includeCredentials: true,
                    passphrase: "wrong-password"
                )
            )
        }

        // Skipping credentials works without passphrase, preserves matching local keys,
        // and disables localAuth when local token is missing.
        let localCredentials = RelayCredentials(
            localBearerToken: nil,
            openAIAPIKeys: ["oa-1": "sk-local-existing-key", "oa-old": "sk-orphan"],
            bailianAPIKeys: [:]
        )
        let skipped = try RelayConfigTransfer.resolveImport(
            preview: preview,
            currentConfig: RelayPersistedConfig(),
            currentCredentials: localCredentials,
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: RelayConfigSection.allSections,
                includeCredentials: false,
                passphrase: nil
            )
        )
        #expect(!skipped.didImportCredentials)
        #expect(skipped.credentials.openAIAPIKeys == ["oa-1": "sk-local-existing-key"])
        #expect(skipped.persistedConfig.localAuthEnabled == false)
        #expect(skipped.warnings.contains(.localAuthDisabledDueToMissingToken))

        // Correct passphrase restores full credentials cleanly
        let full = try RelayConfigTransfer.resolveImport(
            preview: preview,
            currentConfig: RelayPersistedConfig(),
            currentCredentials: localCredentials,
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: RelayConfigSection.allSections,
                includeCredentials: true,
                passphrase: "my-strong-passphrase"
            )
        )
        #expect(full.didImportCredentials)
        #expect(full.persistedConfig == config)
        #expect(full.credentials == credentials)
        #expect(full.warnings.isEmpty)
    }

    @Test("Selective import leaves unselected local sections and credentials untouched")
    func selectiveImportPreservesUnselectedSections() throws {
        var localConfig = Self.makeSampleConfig()
        localConfig.port = 9001
        localConfig.openAIAccounts = [
            OpenAIAccountConfig(id: "oa-local", displayName: "Local OA")
        ]
        localConfig.bailianAccounts = [
            BailianAccountConfig(id: "bl-local", displayName: "Local BL")
        ]
        localConfig.primaryAccountIDs[.openAI] = "oa-local"
        localConfig.primaryAccountIDs[.bailian] = "bl-local"

        let localCredentials = RelayCredentials(
            localBearerToken: "rb_keep_local_token",
            openAIAPIKeys: ["oa-local": "sk-local-oa"],
            bailianAPIKeys: ["bl-local": "sk-local-bl"],
            chatGPTTokens: ["cg-1": ChatGPTOAuthCredential(accessToken: "cg-keep-me")]
        )

        let importedConfig = Self.makeSampleConfig()
        let importedCredentials = Self.makeSampleCredentials()
        let data = try RelayConfigTransfer.exportData(
            config: importedConfig,
            credentials: importedCredentials,
            sections: RelayConfigSection.allSections,
            includeCredentials: true,
            passphrase: "pass",
            kdfIterations: 10_000
        )
        let preview = try RelayConfigTransfer.parseImportData(data)

        // Only import OpenAI and Bailian in replace mode
        let resolution = try RelayConfigTransfer.resolveImport(
            preview: preview,
            currentConfig: localConfig,
            currentCredentials: localCredentials,
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: [.openAIAccounts, .bailianAccounts],
                includeCredentials: true,
                passphrase: "pass"
            )
        )

        // OpenAI and Bailian replaced
        #expect(resolution.persistedConfig.openAIAccounts.map(\.id) == ["oa-1"])
        #expect(resolution.persistedConfig.bailianAccounts.map(\.id) == ["bl-1"])
        #expect(resolution.credentials.openAIAPIKeys == ["oa-1": "sk-openai-secret-111"])
        #expect(resolution.credentials.bailianAPIKeys == ["bl-1": "sk-bailian-secret-222"])

        // Unselected sections completely untouched
        #expect(resolution.persistedConfig.port == 9001)
        #expect(resolution.persistedConfig.chatGPTAccounts.map(\.id) == ["cg-1"])
        #expect(resolution.credentials.chatGPTTokens["cg-1"]?.accessToken == "cg-keep-me")
        #expect(resolution.credentials.localBearerToken == "rb_keep_local_token")
    }

    @Test("Merge mode upserts lists by ID, preserves local gateway/proxy by default, and fills missing primary IDs")
    func mergeModeSemantics() throws {
        var localConfig = RelayPersistedConfig(
            host: "127.0.0.1",
            port: 8787,
            localAuthEnabled: false,
            retentionDays: 30,
            defaultProxyMode: .direct,
            openAIAccounts: [
                OpenAIAccountConfig(id: "oa-local", displayName: "Local Only"),
                OpenAIAccountConfig(id: "oa-shared", displayName: "Old Shared Name"),
            ],
            primaryAccountIDs: [.openAI: "oa-local"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .bailian,
                responses: .openAI,
                anthropicMessages: .bailian
            ),
            routingRules: [
                ModelRoutingRule(id: "r-local", pattern: "local*", upstreamType: .openAI),
                ModelRoutingRule(id: "r-shared", pattern: "old*", upstreamType: .openAI),
            ]
        )
        localConfig.parameterOverrideRules = [
            ParameterOverrideRule(
                id: "p-local",
                pattern: "local*",
                bodyOperations: [ParameterOverrideOperation(path: "temperature", kind: .set, value: .number(0.1))]
            )
        ]

        let localCredentials = RelayCredentials(
            openAIAPIKeys: ["oa-local": "sk-local", "oa-shared": "sk-shared-old"]
        )

        let incomingConfig = RelayPersistedConfig(
            host: "0.0.0.0",
            port: 9999,
            localAuthEnabled: true,
            retentionDays: 365,
            defaultProxyMode: .systemDefault,
            openAIAccounts: [
                OpenAIAccountConfig(id: "oa-shared", displayName: "Updated Shared Name"),
                OpenAIAccountConfig(id: "oa-new", displayName: "New OA"),
            ],
            bailianAccounts: [
                BailianAccountConfig(id: "bl-new", displayName: "New Bailian")
            ],
            primaryAccountIDs: [.openAI: "oa-new", .bailian: "bl-new"],
            defaultUpstreams: ProtocolDefaultUpstreams(
                chatCompletions: .chatGPT,
                responses: .chatGPT,
                anthropicMessages: .openAI
            ),
            routingRules: [
                ModelRoutingRule(id: "r-shared", pattern: "updated*", upstreamType: .bailian),
                ModelRoutingRule(id: "r-new", pattern: "qwen*", upstreamType: .bailian, targetAccountID: "bl-new"),
            ],
            parameterOverrideRules: [
                ParameterOverrideRule(
                    id: "p-new",
                    pattern: "qwen*",
                    bodyOperations: [ParameterOverrideOperation(path: "enable_thinking", kind: .set, value: .bool(false))]
                )
            ]
        )
        let incomingCredentials = RelayCredentials(
            openAIAPIKeys: ["oa-shared": "sk-shared-new", "oa-new": "sk-new"],
            bailianAPIKeys: ["bl-new": "sk-bl-new"]
        )

        let data = try RelayConfigTransfer.exportData(
            config: incomingConfig,
            credentials: incomingCredentials,
            sections: RelayConfigSection.allSections,
            includeCredentials: true,
            passphrase: "merge-pass",
            kdfIterations: 10_000
        )
        let preview = try RelayConfigTransfer.parseImportData(data)

        let defaultMergeSections = preview.defaultSelectedSections(for: .merge)
        #expect(!defaultMergeSections.contains(.gatewayAndProxy))
        #expect(defaultMergeSections.contains(.openAIAccounts))

        let resolution = try RelayConfigTransfer.resolveImport(
            preview: preview,
            currentConfig: localConfig,
            currentCredentials: localCredentials,
            options: RelayConfigImportOptions(
                mode: .merge,
                selectedSections: defaultMergeSections,
                includeCredentials: true,
                passphrase: "merge-pass"
            )
        )

        // Accounts upserted in order
        #expect(resolution.persistedConfig.openAIAccounts.map(\.id) == ["oa-local", "oa-shared", "oa-new"])
        #expect(resolution.persistedConfig.openAIAccounts[1].displayName == "Updated Shared Name")
        #expect(resolution.persistedConfig.bailianAccounts.map(\.id) == ["bl-new"])

        // Primary preserved for openAI (already set locally), filled for bailian (was nil locally)
        #expect(resolution.persistedConfig.primaryAccountIDs[.openAI] == "oa-local")
        #expect(resolution.persistedConfig.primaryAccountIDs[.bailian] == "bl-new")

        // Routing & parameter rules upserted; defaultUpstreams & gateway/proxy kept local
        #expect(resolution.persistedConfig.routingRules.map(\.id) == ["r-local", "r-shared", "r-new"])
        #expect(resolution.persistedConfig.routingRules[1].pattern == "updated*")
        #expect(resolution.persistedConfig.parameterOverrideRules.map(\.id) == ["p-local", "p-new"])
        #expect(resolution.persistedConfig.defaultUpstreams == localConfig.defaultUpstreams)
        #expect(resolution.persistedConfig.port == 8787)
        #expect(resolution.persistedConfig.defaultProxyMode == .direct)

        // Credentials merged
        #expect(resolution.credentials.openAIAPIKeys == [
            "oa-local": "sk-local",
            "oa-shared": "sk-shared-new",
            "oa-new": "sk-new",
        ])
        #expect(resolution.credentials.bailianAPIKeys == ["bl-new": "sk-bl-new"])
    }

    @Test("Raw config.json is supported and unrelated JSON or unsupported versions are rejected")
    func rawConfigCompatibilityAndInvalidInputs() throws {
        let rawConfig = Self.makeSampleConfig()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let rawData = try encoder.encode(rawConfig)

        let preview = try RelayConfigTransfer.parseImportData(rawData)
        #expect(preview.sourceKind == .rawConfigJSON)
        #expect(preview.availableSections == RelayConfigSection.allSections)
        #expect(!preview.hasEncryptedCredentials)
        #expect(preview.importedPort == 8899)

        #expect(throws: RelayConfigTransferError.unrecognizedJSON) {
            _ = try RelayConfigTransfer.parseImportData(Data("{\"unrelated\":true}".utf8))
        }
        #expect(throws: RelayConfigTransferError.unrecognizedJSON) {
            _ = try RelayConfigTransfer.parseImportData(Data("[1,2,3]".utf8))
        }
        #expect(throws: RelayConfigTransferError.invalidFormat("other-app")) {
            _ = try RelayConfigTransfer.parseImportData(Data("{\"format\":\"other-app\",\"schemaVersion\":1}".utf8))
        }
        #expect(throws: RelayConfigTransferError.unsupportedSchemaVersion(99)) {
            _ = try RelayConfigTransfer.parseImportData(
                Data("{\"format\":\"relaybar-config\",\"schemaVersion\":99}".utf8)
            )
        }
    }

    @Test("Validation rejects invalid port, retention, reserved parameter override path, and reports dangling references")
    func validationAndWarnings() throws {
        var badPortConfig = RelayPersistedConfig(port: 70_000)
        let badPortData = try RelayConfigTransfer.exportData(config: badPortConfig, sections: [.gatewayAndProxy])
        let badPortPreview = try RelayConfigTransfer.parseImportData(badPortData)

        #expect(throws: RelayConfigTransferError.invalidPort(70_000)) {
            _ = try RelayConfigTransfer.resolveImport(
                preview: badPortPreview,
                currentConfig: RelayPersistedConfig(),
                currentCredentials: RelayCredentials(),
                options: RelayConfigImportOptions(mode: .replace, selectedSections: [.gatewayAndProxy])
            )
        }

        // Keeping current port bypasses port validation failure when migrating
        let keptPort = try RelayConfigTransfer.resolveImport(
            preview: badPortPreview,
            currentConfig: RelayPersistedConfig(port: 8787),
            currentCredentials: RelayCredentials(),
            options: RelayConfigImportOptions(
                mode: .replace,
                selectedSections: [.gatewayAndProxy],
                keepCurrentPort: true
            )
        )
        #expect(keptPort.persistedConfig.port == 8787)

        // Reserved parameter path rejected
        badPortConfig = RelayPersistedConfig(
            parameterOverrideRules: [
                ParameterOverrideRule(
                    id: "bad-rule",
                    name: "Bad",
                    pattern: "gpt*",
                    bodyOperations: [
                        ParameterOverrideOperation(path: "model", kind: .set, value: .string("hacked"))
                    ]
                )
            ]
        )
        let badParamData = try RelayConfigTransfer.exportData(config: badPortConfig, sections: [.parameterOverrides])
        let badParamPreview = try RelayConfigTransfer.parseImportData(badParamData)
        #expect {
            _ = try RelayConfigTransfer.resolveImport(
                preview: badParamPreview,
                currentConfig: RelayPersistedConfig(),
                currentCredentials: RelayCredentials(),
                options: RelayConfigImportOptions(mode: .replace, selectedSections: [.parameterOverrides])
            )
        } throws: { error in
            if case RelayConfigTransferError.invalidParameterOverride = error {
                return true
            }
            return false
        }

        // Dangling routing reference & missing credentials warnings
        let warningConfig = RelayPersistedConfig(
            openAIAccounts: [OpenAIAccountConfig(id: "oa-1", displayName: "OA")],
            primaryAccountIDs: [.openAI: "oa-missing"],
            routingRules: [
                ModelRoutingRule(
                    id: "r1",
                    pattern: "gpt*",
                    upstreamType: .openAI,
                    targetAccountID: "oa-ghost",
                    isEnabled: true
                )
            ]
        )
        let warningData = try RelayConfigTransfer.exportData(
            config: warningConfig,
            sections: [.openAIAccounts, .routing]
        )
        let warningPreview = try RelayConfigTransfer.parseImportData(warningData)
        let resolved = try RelayConfigTransfer.resolveImport(
            preview: warningPreview,
            currentConfig: RelayPersistedConfig(),
            currentCredentials: RelayCredentials(),
            options: RelayConfigImportOptions(mode: .replace, selectedSections: [.openAIAccounts, .routing])
        )
        #expect(resolved.persistedConfig.primaryAccountIDs[.openAI] == "oa-1")
        #expect(resolved.warnings.contains(.invalidPrimaryAccountReset(upstreamType: .openAI, accountID: "oa-missing")))
        #expect(
            resolved.warnings.contains(
                .danglingRoutingRuleAccountReference(
                    rulePattern: "gpt*",
                    upstreamType: .openAI,
                    accountID: "oa-ghost"
                )
            )
        )
        #expect(
            resolved.warnings.contains(
                .accountsMissingCredentials(upstreamType: .openAI, accountIDs: ["oa-1"])
            )
        )
    }

    @Test("RelayConfigStore creates permissioned backup snapshots and rotates oldest snapshots")
    func configStoreBackupAndRotation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("relaybar-backup-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RelayConfigStore(dataDirectory: tempDir)

        // Nothing to back up before files exist
        #expect(try store.createBackupSnapshot() == nil)

        try store.save(config: Self.makeSampleConfig(), credentials: Self.makeSampleCredentials())

        let baseDate = Date(timeIntervalSince1970: 1_760_000_000)
        var createdDirs: [URL] = []
        for idx in 0..<7 {
            let created = try store.createBackupSnapshot(
                now: baseDate.addingTimeInterval(Double(idx * 10)),
                maxSnapshots: 5
            )
            let dir = try #require(created)
            createdDirs.append(dir)
        }

        let remaining = store.listBackupSnapshots()
        #expect(remaining.count == 5)
        // Oldest 2 pruned, newest 5 kept
        #expect(!FileManager.default.fileExists(atPath: createdDirs[0].path))
        #expect(!FileManager.default.fileExists(atPath: createdDirs[1].path))
        #expect(FileManager.default.fileExists(atPath: createdDirs[6].path))

        let latestConfig = createdDirs[6].appendingPathComponent("config.json")
        let latestCreds = createdDirs[6].appendingPathComponent("credentials.json")
        #expect(try Self.filePermissions(at: latestConfig) == 0o644)
        #expect(try Self.filePermissions(at: latestCreds) == 0o600)
    }
}
