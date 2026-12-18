import AppKit
import RelayCore
import SwiftUI
import UniformTypeIdentifiers

private extension RelayConfigSection {
    var displayTitle: String {
        switch self {
        case .chatGPTAccounts:
            return "ChatGPT Accounts"
        case .openAIAccounts:
            return "OpenAI Accounts"
        case .bailianAccounts:
            return "Bailian Accounts"
        case .routing:
            return "Routing & Defaults"
        case .parameterOverrides:
            return "Parameter Overrides"
        case .gatewayAndProxy:
            return "Gateway & Proxy"
        }
    }

    var systemImage: String {
        switch self {
        case .chatGPTAccounts:
            return "sparkles"
        case .openAIAccounts:
            return "key.horizontal"
        case .bailianAccounts:
            return "cloud"
        case .routing:
            return "arrow.triangle.branch"
        case .parameterOverrides:
            return "slider.horizontal.below.rectangle"
        case .gatewayAndProxy:
            return "network"
        }
    }
}

private func formatWarningText(_ warning: RelayConfigImportWarning) -> String {
    switch warning {
    case .localAuthDisabledDueToMissingToken:
        return "Local Auth will be turned off because no Bearer Token is available."
    case .danglingRoutingRuleAccountReference(let pattern, let upstream, let accountID):
        return "Routing rule '\(pattern)' targets missing \(LunarFormatting.upstreamShortLabel(upstream)) account '\(accountID)'."
    case .accountsMissingCredentials(let upstream, let accountIDs):
        let count = accountIDs.count
        let label = LunarFormatting.upstreamShortLabel(upstream)
        return "\(count) enabled \(label) account\(count == 1 ? "" : "s") missing credentials."
    case .invalidPrimaryAccountReset(let upstream, let accountID):
        return "Primary \(LunarFormatting.upstreamShortLabel(upstream)) account '\(accountID)' not found; reset to default."
    }
}

// MARK: - Export Sheet

struct ConfigExportSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    @Bindable var viewModel: AppViewModel

    @ViewState private var selectedSections: Set<RelayConfigSection> = RelayConfigSection.allSections
    @ViewState private var includeCredentials: Bool = false
    @ViewState private var passphrase: String = ""
    @ViewState private var confirmPassphrase: String = ""
    @ViewState private var revealPassphrase: Bool = false
    @ViewState private var errorMessage: String? = nil

    private var availableCredentialCount: Int {
        RelayConfigTransfer.credentialCount(
            in: viewModel.credentials,
            config: viewModel.persistedConfig,
            sections: selectedSections
        )
    }

    private var includesChatGPTCredentials: Bool {
        includeCredentials && RelayConfigTransfer.hasChatGPTCredentials(
            in: viewModel.credentials,
            config: viewModel.persistedConfig,
            sections: selectedSections
        )
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Export Configuration")
                    .font(LunarTypography.sectionTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                Button(selectedSections.count == RelayConfigSection.allCases.count ? "Clear All" : "Select All") {
                    if selectedSections.count == RelayConfigSection.allCases.count {
                        selectedSections = []
                        includeCredentials = false
                    } else {
                        selectedSections = RelayConfigSection.allSections
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 6) {
                Text("SECTIONS")
                    .font(LunarTypography.microBadge())
                    .tracking(0.8)
                    .foregroundStyle(palette.textTertiary)

                LunarSectionFrame {
                    VStack(spacing: 0) {
                        ForEach(Array(RelayConfigSection.allCases.enumerated()), id: \.element.id) { index, section in
                            if index > 0 {
                                Rectangle().fill(palette.hairline).frame(height: 1)
                            }
                            exportSectionRow(section, palette: palette)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include Credentials (Encrypted)")
                            .font(LunarTypography.rowTitle())
                            .foregroundStyle(palette.textPrimary)

                        Text(
                            availableCredentialCount > 0
                                ? "\(availableCredentialCount) credential\(availableCredentialCount == 1 ? "" : "s") · AES-256-GCM"
                                : "No credentials in selected sections"
                        )
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.textTertiary)
                    }

                    Spacer()

                    LunarToggleSwitch(
                        isOn: $includeCredentials,
                        isDisabled: availableCredentialCount == 0
                    )
                }

                if includeCredentials && availableCredentialCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            passphraseField(
                                placeholder: "Passphrase",
                                text: $passphrase,
                                palette: palette
                            )

                            Button {
                                revealPassphrase.toggle()
                            } label: {
                                Image(systemName: revealPassphrase ? "eye.slash" : "eye")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .buttonStyle(LunarVibrancyIconButtonStyle())
                            .help(revealPassphrase ? "Hide Passphrase" : "Reveal Passphrase")
                        }

                        passphraseField(
                            placeholder: "Confirm Passphrase",
                            text: $confirmPassphrase,
                            palette: palette
                        )

                        if includesChatGPTCredentials {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(palette.accentGoldText)
                                    .padding(.top, 1)
                                Text("ChatGPT OAuth refresh tokens may invalidate one device if used on two Macs simultaneously.")
                                    .font(LunarTypography.caption())
                                    .foregroundStyle(palette.accentGoldText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }

            if let errorMessage {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(palette.danger)
                    Text(errorMessage)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))

                Button("Export…") {
                    runExport()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
                .disabled(selectedSections.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .frame(minHeight: includeCredentials && availableCredentialCount > 0 ? 458 : 372)
        .background(palette.canvas)
        .onChange(of: availableCredentialCount) { _, newCount in
            if newCount == 0 {
                includeCredentials = false
            }
        }
    }

    private func exportSectionRow(_ section: RelayConfigSection, palette: LunarPalette) -> some View {
        let isSelected = selectedSections.contains(section)
        return Button {
            if isSelected {
                selectedSections.remove(section)
            } else {
                selectedSections.insert(section)
            }
            errorMessage = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isSelected ? palette.accentGoldText : palette.textTertiary)

                Image(systemName: section.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 14)

                Text(section.displayTitle)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                Text(exportSummaryBadge(for: section))
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func exportSummaryBadge(for section: RelayConfigSection) -> String {
        let cfg = viewModel.persistedConfig
        switch section {
        case .chatGPTAccounts:
            return "\(cfg.chatGPTAccounts.count)"
        case .openAIAccounts:
            return "\(cfg.openAIAccounts.count)"
        case .bailianAccounts:
            return "\(cfg.bailianAccounts.count)"
        case .routing:
            return "\(cfg.routingRules.count) rule\(cfg.routingRules.count == 1 ? "" : "s")"
        case .parameterOverrides:
            return "\(cfg.parameterOverrideRules.count) rule\(cfg.parameterOverrideRules.count == 1 ? "" : "s")"
        case .gatewayAndProxy:
            return ":\(cfg.port)"
        }
    }

    private func passphraseField(
        placeholder: String,
        text: Binding<String>,
        palette: LunarPalette
    ) -> some View {
        Group {
            if revealPassphrase {
                TextField(placeholder, text: text)
                    .textFieldStyle(.plain)
            } else {
                SecureField(placeholder, text: text)
                    .textFieldStyle(.plain)
            }
        }
        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
        .foregroundStyle(palette.textPrimary)
        .lunarFieldChrome(palette: palette, height: 28)
    }

    private func runExport() {
        errorMessage = nil
        guard !selectedSections.isEmpty else {
            errorMessage = "Select at least one section to export."
            return
        }

        let effectiveIncludeCredentials = includeCredentials && availableCredentialCount > 0
        var resolvedPassphrase: String? = nil
        if effectiveIncludeCredentials {
            let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                errorMessage = "Enter a passphrase to encrypt credentials."
                return
            }
            guard passphrase == confirmPassphrase else {
                errorMessage = "Passphrases do not match."
                return
            }
            resolvedPassphrase = trimmed
        }

        let panel = NSSavePanel()
        panel.title = "Export RelayBar Configuration"
        panel.nameFieldStringValue = viewModel.suggestedExportFilename()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destinationURL = panel.url else {
            return
        }

        do {
            _ = try viewModel.exportConfiguration(
                sections: selectedSections,
                includeCredentials: effectiveIncludeCredentials,
                passphrase: resolvedPassphrase,
                to: destinationURL
            )
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Import Sheet

struct ConfigImportSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let sourceURL: URL
    let preview: RelayConfigImportPreview
    @Bindable var viewModel: AppViewModel

    @ViewState private var mode: RelayConfigImportMode = .replace
    @ViewState private var selectedSections: Set<RelayConfigSection> = []
    @ViewState private var includeCredentials: Bool = true
    @ViewState private var passphrase: String = ""
    @ViewState private var revealPassphrase: Bool = false
    @ViewState private var keepCurrentPort: Bool = false
    @ViewState private var errorMessage: String? = nil
    @ViewState private var portConflictAttemptedPort: Int? = nil
    @ViewState private var didInitialize: Bool = false

    private var effectiveSelectedSections: Set<RelayConfigSection> {
        selectedSections.intersection(preview.availableSections)
    }

    private var showsPortToggle: Bool {
        guard effectiveSelectedSections.contains(.gatewayAndProxy),
              let importedPort = preview.importedPort
        else {
            return false
        }
        return importedPort != viewModel.persistedConfig.port
    }

    private var liveWarnings: [RelayConfigImportWarning] {
        RelayConfigTransfer.previewWarnings(
            preview: preview,
            currentConfig: viewModel.persistedConfig,
            currentCredentials: viewModel.credentials,
            options: RelayConfigImportOptions(
                mode: mode,
                selectedSections: effectiveSelectedSections,
                includeCredentials: includeCredentials && preview.hasEncryptedCredentials,
                passphrase: nil,
                keepCurrentPort: keepCurrentPort
            )
        )
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Configuration")
                        .font(LunarTypography.sectionTitle())
                        .foregroundStyle(palette.textPrimary)

                    Text(sourceSummaryText)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                HStack(spacing: 2) {
                    modeButton(.replace, title: "Replace", palette: palette)
                    modeButton(.merge, title: "Merge", palette: palette)
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.tabTrackFill)
                )
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("SECTIONS")
                                .font(LunarTypography.microBadge())
                                .tracking(0.8)
                                .foregroundStyle(palette.textTertiary)

                            Spacer()

                            Text(mode == .replace ? "Selected sections replace local data" : "Selected sections merge by ID")
                                .font(LunarTypography.caption())
                                .foregroundStyle(palette.textTertiary)
                        }

                        LunarSectionFrame {
                            VStack(spacing: 0) {
                                ForEach(Array(RelayConfigSection.allCases.enumerated()), id: \.element.id) { index, section in
                                    if index > 0 {
                                        Rectangle().fill(palette.hairline).frame(height: 1)
                                    }
                                    importSectionRow(section, palette: palette)
                                }
                            }
                        }
                    }

                    if preview.hasEncryptedCredentials {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                Text("Decrypt Credentials")
                                    .font(LunarTypography.rowTitle())
                                    .foregroundStyle(palette.textPrimary)

                                Spacer()

                                LunarToggleSwitch(isOn: $includeCredentials)
                            }

                            if includeCredentials {
                                HStack(spacing: 6) {
                                    Group {
                                        if revealPassphrase {
                                            TextField("Passphrase", text: $passphrase)
                                                .textFieldStyle(.plain)
                                        } else {
                                            SecureField("Passphrase", text: $passphrase)
                                                .textFieldStyle(.plain)
                                        }
                                    }
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                                    .lunarFieldChrome(palette: palette, height: 28)

                                    Button {
                                        revealPassphrase.toggle()
                                    } label: {
                                        Image(systemName: revealPassphrase ? "eye.slash" : "eye")
                                            .font(.system(size: 11, weight: .semibold))
                                    }
                                    .buttonStyle(LunarVibrancyIconButtonStyle())
                                    .help(revealPassphrase ? "Hide Passphrase" : "Reveal Passphrase")
                                }
                            }
                        }
                    }

                    if showsPortToggle, let importedPort = preview.importedPort {
                        HStack(spacing: 8) {
                            Text("Keep Current Port (:\(viewModel.persistedConfig.port) instead of :\(importedPort))")
                                .font(LunarTypography.body())
                                .foregroundStyle(palette.textPrimary)

                            Spacer()

                            LunarToggleSwitch(isOn: $keepCurrentPort)
                        }
                    }

                    if !liveWarnings.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(liveWarnings.enumerated()), id: \.offset) { _, warning in
                                HStack(alignment: .top, spacing: 5) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(palette.accentGoldText)
                                        .padding(.top, 1.5)
                                    Text(formatWarningText(warning))
                                        .font(LunarTypography.caption())
                                        .foregroundStyle(palette.accentGoldText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    if let conflictPort = portConflictAttemptedPort {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(palette.danger)
                            Text("Port \(conflictPort) is already in use.")
                                .font(LunarTypography.caption())
                                .foregroundStyle(palette.danger)

                            Spacer()

                            Button("Keep :\(viewModel.persistedConfig.port) & Retry") {
                                keepCurrentPort = true
                                runImport(forceKeepCurrentPort: true)
                            }
                            .buttonStyle(LunarPillButtonStyle(tone: .gold))
                        }
                        .padding(9)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(palette.danger.opacity(0.10))
                        )
                    } else if let errorMessage {
                        HStack(alignment: .top, spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.danger)
                                .padding(.top, 1)
                            Text(errorMessage)
                                .font(LunarTypography.caption())
                                .foregroundStyle(palette.danger)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack {
                Text("Auto-backup saved before applying")
                    .font(LunarTypography.caption())
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))

                Button {
                    runImport(forceKeepCurrentPort: keepCurrentPort)
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isImportingConfiguration {
                            ProgressView().controlSize(.mini)
                        }
                        Text("Import")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
                .disabled(effectiveSelectedSections.isEmpty || viewModel.isImportingConfiguration)
            }
        }
        .padding(20)
        .frame(width: 500, height: 500)
        .background(palette.canvas)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            selectedSections = preview.defaultSelectedSections(for: mode)
            includeCredentials = preview.hasEncryptedCredentials
        }
        .onChange(of: mode) { _, newMode in
            selectedSections = preview.defaultSelectedSections(for: newMode)
            errorMessage = nil
            portConflictAttemptedPort = nil
        }
    }

    private var sourceSummaryText: String {
        let filename = sourceURL.lastPathComponent
        switch preview.sourceKind {
        case .rawConfigJSON:
            return "\(filename) · Raw config.json"
        case .bundle(_, let appVersion, let exportedAt):
            let formatted = exportedAt.formatted(date: .abbreviated, time: .shortened)
            return "\(filename) · v\(appVersion) · \(formatted)"
        }
    }

    private func modeButton(
        _ target: RelayConfigImportMode,
        title: String,
        palette: LunarPalette
    ) -> some View {
        let active = mode == target
        return Button {
            mode = target
        } label: {
            Text(title)
                .font(LunarTypography.metricDigit(size: 10.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.tabActiveFill)
                            .shadow(
                                color: palette.isDark ? .clear : palette.shadowTint,
                                radius: 2,
                                y: 1
                            )
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func importSectionRow(_ section: RelayConfigSection, palette: LunarPalette) -> some View {
        let isAvailable = preview.availableSections.contains(section)
        let isSelected = isAvailable && selectedSections.contains(section)

        return Button {
            guard isAvailable else { return }
            if isSelected {
                selectedSections.remove(section)
            } else {
                selectedSections.insert(section)
            }
            errorMessage = nil
            portConflictAttemptedPort = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(
                        !isAvailable
                            ? palette.textTertiary.opacity(0.4)
                            : (isSelected ? palette.accentGoldText : palette.textTertiary)
                    )

                Image(systemName: section.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isAvailable ? palette.textSecondary : palette.textTertiary.opacity(0.5))
                    .frame(width: 14)

                Text(section.displayTitle)
                    .font(LunarTypography.body())
                    .foregroundStyle(isAvailable ? palette.textPrimary : palette.textTertiary)

                Spacer()

                Text(isAvailable ? importSummaryBadge(for: section) : "Not in file")
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(isAvailable ? palette.textSecondary : palette.textTertiary.opacity(0.65))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
    }

    private func importSummaryBadge(for section: RelayConfigSection) -> String {
        switch section {
        case .chatGPTAccounts:
            return "\(preview.chatGPTAccountCount)"
        case .openAIAccounts:
            return "\(preview.openAIAccountCount)"
        case .bailianAccounts:
            return "\(preview.bailianAccountCount)"
        case .routing:
            return "\(preview.routingRuleCount) rule\(preview.routingRuleCount == 1 ? "" : "s")"
        case .parameterOverrides:
            return "\(preview.parameterOverrideRuleCount) rule\(preview.parameterOverrideRuleCount == 1 ? "" : "s")"
        case .gatewayAndProxy:
            if let port = preview.importedPort {
                return ":\(port)"
            }
            return "Included"
        }
    }

    private func runImport(forceKeepCurrentPort: Bool) {
        errorMessage = nil
        portConflictAttemptedPort = nil

        let options = RelayConfigImportOptions(
            mode: mode,
            selectedSections: effectiveSelectedSections,
            includeCredentials: includeCredentials && preview.hasEncryptedCredentials,
            passphrase: includeCredentials ? passphrase : nil,
            keepCurrentPort: forceKeepCurrentPort
        )

        Task {
            let outcome = await viewModel.applyImportedConfiguration(preview: preview, options: options)
            switch outcome {
            case .applied:
                dismiss()
            case .portConflict(let attemptedPort):
                portConflictAttemptedPort = attemptedPort
            case .failed(let message):
                errorMessage = message
            }
        }
    }
}
