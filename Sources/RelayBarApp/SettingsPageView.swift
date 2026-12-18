import RelayCore
import SwiftUI

struct SettingsPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel

    @ViewState private var portText: String = "8787"
    @ViewState private var localAuthEnabled: Bool = false
    @ViewState private var localTokenText: String = ""
    @ViewState private var revealToken: Bool = false
    @ViewState private var retentionText: String = "90"
    @ViewState private var defaultProxyDraft: ProxyOverrideDraft = .systemDefault
    @ViewState private var chatGPTProxyDraft: ProxyOverrideDraft = .inherit
    @ViewState private var openAIProxyDraft: ProxyOverrideDraft = .inherit
    @ViewState private var bailianProxyDraft: ProxyOverrideDraft = .inherit
    @ViewState private var showClearHistoryConfirm: Bool = false
    @ViewState private var localValidationError: String? = nil
    @ViewState private var didLoadDraft: Bool = false

    private let retentionPresets = [30, 90, 180, 365]

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 20) {
                leftColumn(palette: palette)
                    .frame(width: 352)

                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)

                rightProxyColumn(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
                .padding(.top, 10)
                .padding(.bottom, 10)

            footerActionBar(palette: palette)
        }
        .onAppear {
            if !didLoadDraft {
                didLoadDraft = true
                syncDraftFromModel()
            }
            viewModel.refreshLaunchAtLoginState()
        }
        .onChange(of: viewModel.persistedConfig) { _, _ in
            syncDraftFromModel()
        }
        .alert("Clear Request History?", isPresented: $showClearHistoryConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) {
                viewModel.clearAllHistory()
            }
        } message: {
            Text("This permanently deletes all recorded request metrics from the local SQLite database.")
        }
    }

    // MARK: - Left Column: Gateway, Local Auth, History

    private func leftColumn(palette: LunarPalette) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                gatewaySection(palette: palette)

                Rectangle().fill(palette.hairline).frame(height: 1)

                localAuthSection(palette: palette)

                Rectangle().fill(palette.hairline).frame(height: 1)

                historySection(palette: palette)
            }
            .padding(.vertical, 2)
        }
    }

    private func gatewaySection(palette: LunarPalette) -> some View {
        let loginBinding = Binding<Bool>(
            get: { viewModel.launchAtLoginEnabled },
            set: { viewModel.setLaunchAtLogin($0) }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Text("GATEWAY")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            HStack(spacing: 8) {
                Text("Listen Port")
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                Text("\(viewModel.persistedConfig.host):")
                    .font(LunarTypography.metricDigit(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)

                TextField("8787", text: $portText)
                    .textFieldStyle(.plain)
                    .font(LunarTypography.metricDigit(size: 12, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 68)
                    .lunarFieldChrome(palette: palette, height: 26)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("Launch at Login")
                        .font(LunarTypography.rowTitle())
                        .foregroundStyle(palette.textPrimary)

                    Spacer()

                    LunarToggleSwitch(
                        isOn: loginBinding,
                        isDisabled: !viewModel.isLaunchAtLoginSupported
                    )
                }

                if let note = viewModel.launchAtLoginNote, !note.isEmpty {
                    Text(note)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func localAuthSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("LOCAL AUTH")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.3)
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                if localAuthEnabled {
                    Text("ACTIVE")
                        .font(LunarTypography.metricDigit(size: 9, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .circular)
                                .fill(LunarColors.lunarYellow)
                        )
                }
            }

            HStack(spacing: 8) {
                Text("Require Bearer Token")
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                LunarToggleSwitch(isOn: $localAuthEnabled)
                    .onChange(of: localAuthEnabled) { _, enabled in
                        if enabled && localTokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            localTokenText = viewModel.generateLocalBearerToken()
                        }
                    }
            }

            HStack(spacing: 5) {
                Group {
                    if revealToken {
                        TextField("rb_...", text: $localTokenText)
                            .textFieldStyle(.plain)
                    } else {
                        SecureField("rb_...", text: $localTokenText)
                            .textFieldStyle(.plain)
                    }
                }
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .lunarFieldChrome(palette: palette, height: 28)

                Button {
                    revealToken.toggle()
                } label: {
                    Image(systemName: revealToken ? "eye.slash" : "eye")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(LunarVibrancyIconButtonStyle())
                .help(revealToken ? "Hide Token" : "Reveal Token")

                Button {
                    localTokenText = viewModel.generateLocalBearerToken()
                } label: {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(LunarVibrancyIconButtonStyle())
                .help("Generate Random Token")

                Button {
                    viewModel.copyLocalBearerToken(localTokenText)
                } label: {
                    Image(systemName: viewModel.justCopiedToken ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(LunarVibrancyIconButtonStyle(isHighlighted: viewModel.justCopiedToken))
                .disabled(localTokenText.isEmpty)
                .help("Copy Token")
            }
            .opacity(localAuthEnabled ? 1.0 : 0.62)
        }
    }

    private func historySection(palette: LunarPalette) -> some View {
        let currentDays = Int(retentionText.trimmingCharacters(in: .whitespacesAndNewlines))

        return VStack(alignment: .leading, spacing: 10) {
            Text("HISTORY & STORAGE")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            HStack(spacing: 8) {
                Text("Retention")
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                HStack(spacing: 2) {
                    ForEach(retentionPresets, id: \.self) { days in
                        let selected = currentDays == days
                        Button {
                            retentionText = "\(days)"
                        } label: {
                            Text("\(days)d")
                                .font(LunarTypography.metricDigit(size: 10, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? palette.textPrimary : palette.textSecondary)
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background {
                                    if selected {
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
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.tabTrackFill)
                )

                TextField("90", text: $retentionText)
                    .textFieldStyle(.plain)
                    .font(LunarTypography.metricDigit(size: 11.5, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 46)
                    .lunarFieldChrome(palette: palette, height: 26)
            }

            HStack(spacing: 8) {
                Text(abbreviatedPath(viewModel.dataDirectoryPath))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 6)

                Button {
                    showClearHistoryConfirm = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 10, weight: .bold))
                        Text("Clear History")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .danger))
            }

            HStack(spacing: 6) {
                Text("Configuration")
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                Button {
                    viewModel.presentExportConfiguration()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 10, weight: .bold))
                        Text("Export…")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))

                Button {
                    viewModel.presentImportConfiguration()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10, weight: .bold))
                        Text("Import…")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))
            }
        }
    }

    // MARK: - Right Column: Network & Per-Upstream Proxy Overrides

    private func rightProxyColumn(palette: LunarPalette) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("DEFAULT UPSTREAM PROXY")
                        .font(LunarTypography.eyebrow())
                        .tracking(1.3)
                        .foregroundStyle(palette.textTertiary)

                    ProxyOverrideEditorRow(draft: $defaultProxyDraft, allowInherit: false)
                }

                Rectangle().fill(palette.hairline).frame(height: 1)

                VStack(alignment: .leading, spacing: 8) {
                    Text("PER-UPSTREAM OVERRIDES")
                        .font(LunarTypography.eyebrow())
                        .tracking(1.3)
                        .foregroundStyle(palette.textTertiary)

                    LunarSectionFrame {
                        VStack(spacing: 8) {
                            upstreamProxyRow(
                                upstream: .chatGPT,
                                draft: $chatGPTProxyDraft,
                                palette: palette
                            )

                            Rectangle().fill(palette.hairline).frame(height: 1)

                            upstreamProxyRow(
                                upstream: .openAI,
                                draft: $openAIProxyDraft,
                                palette: palette
                            )

                            Rectangle().fill(palette.hairline).frame(height: 1)

                            upstreamProxyRow(
                                upstream: .bailian,
                                draft: $bailianProxyDraft,
                                palette: palette
                            )
                        }
                        .padding(10)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func upstreamProxyRow(
        upstream: UpstreamType,
        draft: Binding<ProxyOverrideDraft>,
        palette: LunarPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(LunarFormatting.upstreamShortLabel(upstream))
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                if draft.wrappedValue.kind != .inherit {
                    Text("OVERRIDE")
                        .font(LunarTypography.metricDigit(size: 8.5, weight: .heavy))
                        .foregroundStyle(palette.accentGoldText)
                }
            }

            ProxyOverrideEditorRow(draft: draft, allowInherit: true)
        }
    }

    // MARK: - Bottom Action Bar

    private func footerActionBar(palette: LunarPalette) -> some View {
        HStack(spacing: 10) {
            if let error = localValidationError {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(palette.danger)
                    Text(error)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger)
                        .lineLimit(1)
                }
            } else if let banner = viewModel.settingsBanner {
                HStack(spacing: 5) {
                    Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(banner.isError ? palette.danger : palette.mint)
                    Text(banner.text)
                        .font(LunarTypography.caption())
                        .foregroundStyle(banner.isError ? palette.danger : palette.textPrimary)
                        .lineLimit(1)
                }
            } else {
                Text(hasUnsavedChanges ? "Unsaved changes" : "Config synced · 0600 credentials")
                    .font(LunarTypography.caption())
                    .foregroundStyle(hasUnsavedChanges ? palette.accentGoldText : palette.textTertiary)
            }

            Spacer()

            if hasUnsavedChanges {
                Button("Revert") {
                    localValidationError = nil
                    syncDraftFromModel()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))
            }

            Button {
                applyChanges()
            } label: {
                HStack(spacing: 5) {
                    if viewModel.isApplyingSettings {
                        ProgressView().controlSize(.mini)
                    }
                    Text("Apply Changes")
                }
            }
            .buttonStyle(LunarPillButtonStyle(tone: .gold))
            .disabled(viewModel.isApplyingSettings)
        }
    }

    // MARK: - Draft Sync & Apply

    private var hasUnsavedChanges: Bool {
        let persisted = viewModel.persistedConfig
        if portText.trimmingCharacters(in: .whitespacesAndNewlines) != "\(persisted.port)" {
            return true
        }
        if localAuthEnabled != persisted.localAuthEnabled {
            return true
        }
        let currentToken = viewModel.credentials.localBearerToken ?? ""
        if localTokenText != currentToken {
            return true
        }
        if retentionText.trimmingCharacters(in: .whitespacesAndNewlines) != "\(persisted.retentionDays)" {
            return true
        }
        if defaultProxyDraft != ProxyOverrideDraft(nonOptionalMode: persisted.defaultProxyMode) {
            return true
        }
        if chatGPTProxyDraft != ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.chatGPT]) {
            return true
        }
        if openAIProxyDraft != ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.openAI]) {
            return true
        }
        if bailianProxyDraft != ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.bailian]) {
            return true
        }
        return false
    }

    private func syncDraftFromModel() {
        let persisted = viewModel.persistedConfig
        portText = "\(persisted.port)"
        localAuthEnabled = persisted.localAuthEnabled
        localTokenText = viewModel.credentials.localBearerToken ?? ""
        retentionText = "\(persisted.retentionDays)"
        defaultProxyDraft = ProxyOverrideDraft(nonOptionalMode: persisted.defaultProxyMode)
        chatGPTProxyDraft = ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.chatGPT])
        openAIProxyDraft = ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.openAI])
        bailianProxyDraft = ProxyOverrideDraft(mode: persisted.upstreamProxyOverrides[.bailian])
    }

    private func applyChanges() {
        localValidationError = nil

        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65_535).contains(port)
        else {
            localValidationError = "Port must be an integer between 1 and 65535"
            return
        }

        guard let retention = Int(retentionText.trimmingCharacters(in: .whitespacesAndNewlines)),
              retention >= 1
        else {
            localValidationError = "Retention days must be at least 1"
            return
        }

        guard let resolvedDefaultProxy = defaultProxyDraft.resolveNonOptional() else {
            localValidationError = "Default custom proxy requires valid host and port"
            return
        }

        var overrides: [UpstreamType: UpstreamProxyMode] = [:]
        let pairs: [(UpstreamType, ProxyOverrideDraft)] = [
            (.chatGPT, chatGPTProxyDraft),
            (.openAI, openAIProxyDraft),
            (.bailian, bailianProxyDraft),
        ]
        for (upstream, draft) in pairs {
            guard let resolved = draft.resolveOptional() else {
                localValidationError = "\(LunarFormatting.upstreamShortLabel(upstream)) custom proxy requires valid host and port"
                return
            }
            if let mode = resolved {
                overrides[upstream] = mode
            }
        }

        Task {
            _ = await viewModel.applyGeneralSettings(
                port: port,
                localAuthEnabled: localAuthEnabled,
                localBearerToken: localTokenText,
                retentionDays: retention,
                defaultProxyMode: resolvedDefaultProxy,
                upstreamProxyOverrides: overrides
            )
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
