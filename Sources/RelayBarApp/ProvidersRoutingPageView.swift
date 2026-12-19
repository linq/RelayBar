import RelayCore
import SwiftUI

private enum AccountEditorContext: Identifiable {
    case addOpenAI
    case editOpenAI(OpenAIAccountConfig)
    case addBailian
    case editBailian(BailianAccountConfig)
    case editChatGPT(ChatGPTAccountConfig)

    var id: String {
        switch self {
        case .addOpenAI: return "add-openai"
        case .editOpenAI(let a): return "edit-openai-\(a.id)"
        case .addBailian: return "add-bailian"
        case .editBailian(let a): return "edit-bailian-\(a.id)"
        case .editChatGPT(let a): return "edit-chatgpt-\(a.id)"
        }
    }
}

private enum RuleEditorContext: Identifiable {
    case add
    case edit(ModelRoutingRule)

    var id: String {
        switch self {
        case .add: return "add-rule"
        case .edit(let r): return "edit-rule-\(r.id)"
        }
    }
}

private enum RightColumnRulesTab: String, CaseIterable, Identifiable {
    case routing
    case params

    var id: String { rawValue }
}

struct ProvidersRoutingPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel
    @Namespace private var providerNamespace
    @Namespace private var snippetNamespace
    @Namespace private var rulesTabNamespace

    @ViewState private var accountEditorContext: AccountEditorContext? = nil
    @ViewState private var ruleEditorContext: RuleEditorContext? = nil
    @ViewState private var parameterRuleEditorContext: ParameterRuleEditorContext? = nil
    @ViewState private var selectedRulesTab: RightColumnRulesTab = .routing

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        HStack(alignment: .top, spacing: 18) {
            accountsColumn(palette: palette)
                .frame(width: 356)

            Rectangle()
                .fill(palette.hairline)
                .frame(width: 1)
                .frame(maxHeight: .infinity)

            routingAndSnippetsColumn(palette: palette)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
        .sheet(item: $accountEditorContext) { context in
            AccountEditorSheet(
                context: context,
                viewModel: viewModel
            )
        }
        .sheet(item: $ruleEditorContext) { context in
            RoutingRuleEditorSheet(
                context: context,
                viewModel: viewModel
            )
        }
        .sheet(item: $parameterRuleEditorContext) { context in
            ParameterOverrideRuleEditorSheet(
                context: context,
                viewModel: viewModel
            )
        }
    }

    // MARK: - Left Column: Upstream Accounts (Frameless + Flat Section List)

    private func accountsColumn(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                providerSegmentControl(palette: palette)
                Spacer(minLength: 4)
            }

            providerActionStrip(palette: palette)

            if let banner = viewModel.providersBanner {
                inlineBanner(banner, palette: palette)
            }

            LunarSectionFrame {
                accountListContent(palette: palette)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func providerSegmentControl(palette: LunarPalette) -> some View {
        HStack(spacing: 3) {
            ForEach([UpstreamType.chatGPT, .openAI, .bailian], id: \.self) { upstream in
                let isSelected = viewModel.selectedProviderTab == upstream
                let count = viewModel.accountCount(for: upstream)
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        viewModel.selectedProviderTab = upstream
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(LunarFormatting.upstreamShortLabel(upstream))
                            .font(LunarTypography.body())
                            .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)

                        Text("\(count)")
                            .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                            .foregroundStyle(isSelected ? palette.accentGoldText : palette.textTertiary)
                    }
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(palette.tabActiveFill)
                                .shadow(
                                    color: palette.isDark ? .clear : palette.shadowTint,
                                    radius: 2,
                                    y: 1
                                )
                                .matchedGeometryEffect(id: "providerTab", in: providerNamespace)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.tabTrackFill)
        )
    }

    private func providerActionStrip(palette: LunarPalette) -> some View {
        HStack(spacing: 8) {
            switch viewModel.selectedProviderTab {
            case .chatGPT:
                if viewModel.isOAuthLoginInProgress {
                    Button {
                        viewModel.cancelChatGPTOAuthLogin()
                    } label: {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Cancel OAuth")
                        }
                    }
                    .buttonStyle(LunarPillButtonStyle(tone: .coral))
                } else {
                    Button {
                        viewModel.startChatGPTOAuthLogin()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.badge.key.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("OAuth Login")
                        }
                    }
                    .buttonStyle(LunarPillButtonStyle(tone: .gold))
                }

                Button {
                    viewModel.importCodexAccount()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Import Codex")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))

            case .openAI:
                Button {
                    accountEditorContext = .addOpenAI
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Add OpenAI")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))

            case .bailian:
                Button {
                    accountEditorContext = .addBailian
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("Add Bailian")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
            }

            Spacer(minLength: 4)
        }
    }

    @ViewBuilder
    private func accountListContent(palette: LunarPalette) -> some View {
        switch viewModel.selectedProviderTab {
        case .chatGPT:
            let accounts = viewModel.persistedConfig.chatGPTAccounts
            if accounts.isEmpty {
                emptyAccountsState(
                    icon: "person.crop.circle.badge.plus",
                    message: "No ChatGPT accounts",
                    palette: palette
                )
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 7) {
                        ForEach(accounts) { account in
                            accountRow(
                                upstreamType: .chatGPT,
                                accountID: account.id,
                                title: account.displayName,
                                subtitle: chatGPTSubtitle(account),
                                isEnabled: account.isEnabled,
                                onEdit: { accountEditorContext = .editChatGPT(account) },
                                palette: palette
                            )
                        }
                    }
                    .padding(8)
                }
            }

        case .openAI:
            let accounts = viewModel.persistedConfig.openAIAccounts
            if accounts.isEmpty {
                emptyAccountsState(
                    icon: "key.horizontal",
                    message: "No OpenAI API accounts",
                    palette: palette
                )
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 7) {
                        ForEach(accounts) { account in
                            accountRow(
                                upstreamType: .openAI,
                                accountID: account.id,
                                title: account.displayName,
                                subtitle: compactURLHost(account.baseURL),
                                isEnabled: account.isEnabled,
                                onEdit: { accountEditorContext = .editOpenAI(account) },
                                palette: palette
                            )
                        }
                    }
                    .padding(8)
                }
            }

        case .bailian:
            let accounts = viewModel.persistedConfig.bailianAccounts
            if accounts.isEmpty {
                emptyAccountsState(
                    icon: "cloud",
                    message: "No Bailian Coding Plan accounts",
                    palette: palette
                )
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 7) {
                        ForEach(accounts) { account in
                            accountRow(
                                upstreamType: .bailian,
                                accountID: account.id,
                                title: account.displayName,
                                subtitle: bailianSubtitle(account),
                                isEnabled: account.isEnabled,
                                onEdit: { accountEditorContext = .editBailian(account) },
                                palette: palette
                            )
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func accountRow(
        upstreamType: UpstreamType,
        accountID: String,
        title: String,
        subtitle: String,
        isEnabled: Bool,
        onEdit: @escaping () -> Void,
        palette: LunarPalette
    ) -> some View {
        let isPrimary = viewModel.isPrimaryAccount(upstreamType: upstreamType, accountID: accountID)
        let health = viewModel.accountHealth(upstreamType: upstreamType, accountID: accountID)
        let isCoolingDown = health?.status == .coolingDown
        let key = viewModel.accountKey(upstreamType: upstreamType, accountID: accountID)
        let isTesting = viewModel.testingAccountKeys.contains(key)
        let testResult = viewModel.connectivityResults[key]

        let dotColor: Color = {
            if !isEnabled { return palette.textTertiary }
            if isCoolingDown { return palette.warning }
            return palette.mint
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LunarStatusDot(color: dotColor, size: 6.5)

                Text(title)
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(isEnabled ? palette.textPrimary : palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if isPrimary {
                    Text("PRIMARY")
                        .font(LunarTypography.metricDigit(size: 8.5, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .circular)
                                .fill(LunarColors.lunarYellow)
                        )
                }

                Spacer(minLength: 4)

                HStack(spacing: 1) {
                    Button {
                        viewModel.toggleAccountEnabled(upstreamType: upstreamType, accountID: accountID)
                    } label: {
                        Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(isEnabled ? palette.mint : palette.textTertiary)
                            .frame(width: 21, height: 21)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isEnabled ? "Disable Account" : "Enable Account")

                    Button {
                        viewModel.setPrimaryAccount(upstreamType: upstreamType, accountID: accountID)
                    } label: {
                        Image(systemName: isPrimary ? "star.fill" : "star")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isPrimary ? palette.accentGoldText : palette.textSecondary)
                            .frame(width: 21, height: 21)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Set as Primary Account")

                    Button {
                        viewModel.testAccountConnectivity(upstreamType: upstreamType, accountID: accountID)
                    } label: {
                        Group {
                            if isTesting {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "bolt.horizontal")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .frame(width: 21, height: 21)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isTesting)
                    .help("Test Connectivity")

                    Button(action: onEdit) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 21, height: 21)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Edit Account")

                    Button {
                        viewModel.deleteAccount(upstreamType: upstreamType, accountID: accountID)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .frame(width: 21, height: 21)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Delete Account")
                }
            }

            HStack(spacing: 6) {
                Text(subtitle)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if isCoolingDown, let health {
                    HStack(spacing: 4) {
                        Text(cooldownLabel(health))
                            .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.warning)

                        Button {
                            viewModel.clearCooldown(upstreamType: upstreamType, accountID: accountID)
                        } label: {
                            Text("Clear")
                                .font(LunarTypography.metricDigit(size: 9, weight: .heavy))
                                .foregroundStyle(palette.inkOnFilledAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .circular)
                                        .fill(palette.coral)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                } else if let testResult {
                    connectivityBadge(testResult, palette: palette)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCoolingDown ? palette.errorRowFill : palette.insetFill)
        )
        .overlay {
            if isCoolingDown {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.errorRowBorder, lineWidth: 1)
            }
        }
        .opacity(isEnabled ? 1.0 : 0.65)
    }

    private func connectivityBadge(_ result: UpstreamConnectivityResult, palette: LunarPalette) -> some View {
        let tint = result.isReachable ? palette.mint : palette.danger
        let label: String = {
            if result.isReachable {
                let ms = Int(result.latencyMs.rounded())
                let code = result.statusCode.map(String.init) ?? "OK"
                return "\(code) · \(ms)ms"
            }
            if let code = result.statusCode {
                return "HTTP \(code)"
            }
            return "Failed"
        }()

        return Text(label)
            .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 1.5)
            .background(
                Capsule(style: .circular)
                    .fill(tint.opacity(palette.isDark ? 0.16 : 0.11))
            )
            .help(result.detail)
    }

    private func emptyAccountsState(icon: String, message: String, palette: LunarPalette) -> some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: icon)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(palette.textTertiary)
            Text(message)
                .font(LunarTypography.body())
                .foregroundStyle(palette.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Column: Routing Rules + Protocol Defaults + Client Snippets

    private func routingAndSnippetsColumn(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Routing / Parameter Overrides header
            HStack(spacing: 8) {
                rulesTabSegmentControl(palette: palette)

                Spacer()

                Button {
                    switch selectedRulesTab {
                    case .routing:
                        ruleEditorContext = .add
                    case .params:
                        parameterRuleEditorContext = .add
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                        Text("Rule")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
            }
            .padding(.bottom, 8)

            // Ordered rules list
            LunarSectionFrame {
                switch selectedRulesTab {
                case .routing:
                    let rules = viewModel.persistedConfig.routingRules
                    if rules.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("No model rules — uses protocol defaults")
                                .font(LunarTypography.body())
                                .foregroundStyle(palette.textTertiary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 5) {
                                ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                                    routingRuleRow(
                                        rule: rule,
                                        index: index,
                                        total: rules.count,
                                        palette: palette
                                    )
                                }
                            }
                            .padding(7)
                        }
                    }

                case .params:
                    let paramRules = viewModel.persistedConfig.parameterOverrideRules
                    if paramRules.isEmpty {
                        VStack(spacing: 6) {
                            Spacer()
                            Text("No parameter override rules")
                                .font(LunarTypography.body())
                                .foregroundStyle(palette.textTertiary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 5) {
                                ForEach(Array(paramRules.enumerated()), id: \.element.id) { index, rule in
                                    parameterOverrideRuleRow(
                                        rule: rule,
                                        index: index,
                                        total: paramRules.count,
                                        palette: palette
                                    )
                                }
                            }
                            .padding(7)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Compact inline protocol defaults
            protocolDefaultsStrip(palette: palette)
                .padding(.top, 8)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
                .padding(.vertical, 10)

            // Client snippets section (pure clipboard copy, never touches external files)
            clientSnippetsSection(palette: palette)
        }
    }

    private func routingRuleRow(
        rule: ModelRoutingRule,
        index: Int,
        total: Int,
        palette: LunarPalette
    ) -> some View {
        HStack(spacing: 6) {
            Text("\(index + 1)")
                .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                .foregroundStyle(palette.textTertiary)
                .frame(width: 14, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text(rule.pattern)
                        .font(LunarTypography.metricDigit(size: 11.5, weight: .bold))
                        .foregroundStyle(rule.isEnabled ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)

                    if let targetModel = rule.targetModel, !targetModel.isEmpty {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(palette.accentGoldText)

                        Text(targetModel)
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.accentGoldText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack(spacing: 5) {
                    Text(LunarFormatting.upstreamShortLabel(rule.upstreamType))
                        .font(LunarTypography.microBadge())
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.pillBackground)
                        )

                    if let acct = rule.targetAccountID, !acct.isEmpty {
                        Text(acct)
                            .font(LunarTypography.metricDigit(size: 9.5, weight: .medium))
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                compactRuleIconButton("chevron.up", disabled: index == 0, palette: palette) {
                    viewModel.moveRoutingRule(id: rule.id, delta: -1)
                }
                compactRuleIconButton("chevron.down", disabled: index == total - 1, palette: palette) {
                    viewModel.moveRoutingRule(id: rule.id, delta: 1)
                }
                Button {
                    viewModel.toggleRoutingRule(id: rule.id)
                } label: {
                    Image(systemName: rule.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(rule.isEnabled ? palette.mint : palette.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                compactRuleIconButton("pencil", disabled: false, palette: palette) {
                    ruleEditorContext = .edit(rule)
                }
                compactRuleIconButton("trash", disabled: false, palette: palette) {
                    viewModel.deleteRoutingRule(id: rule.id)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.insetFill)
        )
        .opacity(rule.isEnabled ? 1.0 : 0.58)
    }

    private func rulesTabSegmentControl(palette: LunarPalette) -> some View {
        HStack(spacing: 2) {
            rulesTabButton(
                tab: .routing,
                title: "Routing",
                count: viewModel.persistedConfig.routingRules.count,
                palette: palette
            )
            rulesTabButton(
                tab: .params,
                title: "Params",
                count: viewModel.persistedConfig.parameterOverrideRules.count,
                palette: palette
            )
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.tabTrackFill)
        )
    }

    private func rulesTabButton(
        tab: RightColumnRulesTab,
        title: String,
        count: Int,
        palette: LunarPalette
    ) -> some View {
        let isSelected = selectedRulesTab == tab
        return Button {
            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                selectedRulesTab = tab
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)

                Text("\(count)")
                    .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                    .foregroundStyle(isSelected ? palette.accentGoldText : palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.tabActiveFill)
                        .shadow(
                            color: palette.isDark ? .clear : palette.shadowTint,
                            radius: 2,
                            y: 1
                        )
                        .matchedGeometryEffect(id: "rulesTab", in: rulesTabNamespace)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func parameterOverrideRuleRow(
        rule: ParameterOverrideRule,
        index: Int,
        total: Int,
        palette: LunarPalette
    ) -> some View {
        let opPreview: String = {
            let parts = rule.bodyOperations.prefix(2).map(\.compactDescription)
            let extra = rule.bodyOperations.count - parts.count
            let base = parts.joined(separator: ", ")
            return extra > 0 ? "\(base) +\(extra)" : base
        }()

        return HStack(spacing: 6) {
            Text("\(index + 1)")
                .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                .foregroundStyle(palette.textTertiary)
                .frame(width: 14, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text(rule.pattern)
                        .font(LunarTypography.metricDigit(size: 11.5, weight: .bold))
                        .foregroundStyle(rule.isEnabled ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)

                    if !opPreview.isEmpty {
                        Text(opPreview)
                            .font(LunarTypography.metricDigit(size: 10, weight: .semibold))
                            .foregroundStyle(palette.accentGoldText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                HStack(spacing: 4) {
                    if let upstream = rule.upstreamType {
                        Text(LunarFormatting.upstreamShortLabel(upstream))
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.pillBackground)
                            )
                    }

                    if let proto = rule.protocolKind {
                        Text(protocolShortBadge(proto))
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.pillBackground)
                            )
                    }

                    if rule.matchTarget == .requestedModel {
                        Text("Client")
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.pillBackground)
                            )
                    }

                    if rule.upstreamType == nil && rule.protocolKind == nil && rule.matchTarget == .effectiveModel {
                        Text("All")
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textTertiary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.pillBackground)
                            )
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                compactRuleIconButton("chevron.up", disabled: index == 0, palette: palette) {
                    viewModel.moveParameterOverrideRule(id: rule.id, delta: -1)
                }
                compactRuleIconButton("chevron.down", disabled: index == total - 1, palette: palette) {
                    viewModel.moveParameterOverrideRule(id: rule.id, delta: 1)
                }
                Button {
                    viewModel.toggleParameterOverrideRule(id: rule.id)
                } label: {
                    Image(systemName: rule.isEnabled ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(rule.isEnabled ? palette.mint : palette.textTertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                compactRuleIconButton("pencil", disabled: false, palette: palette) {
                    parameterRuleEditorContext = .edit(rule)
                }
                compactRuleIconButton("trash", disabled: false, palette: palette) {
                    viewModel.deleteParameterOverrideRule(id: rule.id)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.insetFill)
        )
        .opacity(rule.isEnabled ? 1.0 : 0.58)
    }

    private func protocolShortBadge(_ protocolKind: RelayProtocol) -> String {
        switch protocolKind {
        case .openAIChatCompletions: return "Chat"
        case .openAIResponses: return "Responses"
        case .anthropicMessages: return "Anthropic"
        }
    }

    private func protocolDefaultsStrip(palette: LunarPalette) -> some View {
        let defaults = viewModel.persistedConfig.defaultUpstreams

        return HStack(spacing: 5) {
            Text("DEFAULTS")
                .font(LunarTypography.microBadge())
                .tracking(0.6)
                .foregroundStyle(palette.textTertiary)
                .lineLimit(1)
                .fixedSize()

            defaultUpstreamPicker(
                label: "Chat",
                current: defaults.chatCompletions,
                options: [.chatGPT, .openAI, .bailian],
                palette: palette
            ) { next in
                var updated = defaults
                updated.chatCompletions = next
                viewModel.updateDefaultUpstreams(updated)
            }

            defaultUpstreamPicker(
                label: "Resp",
                current: defaults.responses,
                options: [.chatGPT, .openAI, .bailian],
                palette: palette
            ) { next in
                var updated = defaults
                updated.responses = next
                viewModel.updateDefaultUpstreams(updated)
            }

            defaultUpstreamPicker(
                label: "Anth",
                current: defaults.anthropicMessages,
                options: [.bailian],
                palette: palette
            ) { next in
                var updated = defaults
                updated.anthropicMessages = next
                viewModel.updateDefaultUpstreams(updated)
            }

            Spacer(minLength: 0)
        }
    }

    private func compactRuleIconButton(
        _ systemImage: String,
        disabled: Bool,
        palette: LunarPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.textSecondary)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.28 : 1.0)
    }

    private func defaultUpstreamPicker(
        label: String,
        current: UpstreamType,
        options: [UpstreamType],
        palette: LunarPalette,
        onSelect: @escaping (UpstreamType) -> Void
    ) -> some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    onSelect(option)
                } label: {
                    let mark = option == current ? "✓ " : ""
                    Text("\(mark)\(LunarFormatting.upstreamShortLabel(option))")
                }
            }
        } label: {
            Text("\(label): \(LunarFormatting.upstreamShortLabel(current)) ▾")
                .font(LunarTypography.metricDigit(size: 10, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 6.5)
        .frame(height: 22)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(palette.pillBackground)
        )
    }

    private func clientSnippetsSection(palette: LunarPalette) -> some View {
        let snippet = viewModel.currentClientSnippet

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(ClientSnippetKind.allCases) { kind in
                        let isSelected = viewModel.selectedSnippetKind == kind
                        Button {
                            withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                viewModel.selectedSnippetKind = kind
                            }
                        } label: {
                            Text(kind.shortTitle)
                                .font(LunarTypography.metricDigit(size: 10.5, weight: isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                                .padding(.horizontal, 9)
                                .frame(height: 22)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(palette.tabActiveFill)
                                            .shadow(
                                                color: palette.isDark ? .clear : palette.shadowTint,
                                                radius: 2,
                                                y: 1
                                            )
                                            .matchedGeometryEffect(id: "snippetTab", in: snippetNamespace)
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

                Spacer()

                Button {
                    viewModel.copyCurrentSnippet()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.justCopiedSnippet ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .bold))
                        Text(viewModel.justCopiedSnippet ? "Copied" : "Copy")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: viewModel.justCopiedSnippet ? .neutral : .gold))
            }

            LunarSectionFrame {
                ScrollView(.vertical, showsIndicators: false) {
                    Text(snippet.content)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 142)
        }
    }

    // MARK: - Formatting & Helpers

    private func inlineBanner(_ banner: InlineBannerMessage, palette: LunarPalette) -> some View {
        let tint = banner.isError ? palette.danger : palette.mint
        return HStack(spacing: 6) {
            Image(systemName: banner.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(tint)
            Text(banner.text)
                .font(LunarTypography.caption())
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(palette.isDark ? 0.14 : 0.09))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
        )
    }

    private func chatGPTSubtitle(_ account: ChatGPTAccountConfig) -> String {
        var parts: [String] = []
        if let email = account.email, !email.isEmpty, email != account.displayName {
            parts.append(email)
        }
        if let plan = account.planType, !plan.isEmpty {
            parts.append(plan)
        }
        if let quota = viewModel.chatGPTQuotas.first(where: { $0.accountID == account.id }),
           let headline = quota.headlineWindow,
           let rem = headline.window.remainingPercent
        {
            parts.append("\(headline.shortLabel) \(Int(rem.rounded()))%")
        }
        return parts.isEmpty ? compactURLHost(account.baseURL) : parts.joined(separator: " · ")
    }

    private func bailianSubtitle(_ account: BailianAccountConfig) -> String {
        compactURLHost(account.baseURL)
    }

    private func compactURLHost(_ url: URL) -> String {
        if let host = url.host {
            let path = url.path == "/" ? "" : url.path
            return host + path
        }
        return url.absoluteString
    }

    private func cooldownLabel(_ health: AccountHealthSnapshot) -> String {
        let codeStr = health.lastFailureStatusCode.map(String.init) ?? "Cooldown"
        if let until = health.cooldownUntil {
            let secs = max(1, Int(ceil(until.timeIntervalSince(viewModel.panelNow))))
            return "\(codeStr) · \(secs)s"
        }
        return codeStr
    }
}

// MARK: - Account Models Editor Helper

enum AccountModelsEditorHelper {
    static func parse(_ text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for token in text.components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    static func format(_ models: [String]) -> String {
        var seen = Set<String>()
        var result: [String] = []
        for model in models {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result.joined(separator: ", ")
    }

    static func toggle(_ model: String, in text: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }
        var current = parse(text)
        if let idx = current.firstIndex(of: trimmed) {
            current.remove(at: idx)
        } else {
            current.append(trimmed)
        }
        return format(current)
    }

    static func addAll(_ candidates: [String], to text: String) -> String {
        format(parse(text) + candidates)
    }

    static func removeAll(_ candidates: [String], from text: String) -> String {
        let removalSet = Set(candidates)
        let remaining = parse(text).filter { !removalSet.contains($0) }
        return format(remaining)
    }

    static func filter(_ models: [String], query: String) -> [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return models }
        return models.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }
}

// MARK: - Account Add / Edit Sheet

private struct AccountEditorSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let context: AccountEditorContext
    @Bindable var viewModel: AppViewModel

    @ViewState private var displayName: String = ""
    @ViewState private var apiKey: String = ""
    @ViewState private var revealKey: Bool = false
    @ViewState private var baseURLText: String = ""
    @ViewState private var modelsText: String = ""
    @ViewState private var isEnabled: Bool = true
    @ViewState private var proxyDraft: ProxyOverrideDraft = .inherit
    @ViewState private var validationError: String? = nil
    @ViewState private var isTesting: Bool = false
    @ViewState private var testResult: UpstreamConnectivityResult? = nil
    @ViewState private var isFetchingModels: Bool = false
    @ViewState private var fetchedModels: [String] = []
    @ViewState private var modelSearchQuery: String = ""
    @ViewState private var fetchModelsError: String? = nil
    @ViewState private var fetchModelsStatus: String? = nil
    @ViewState private var didInitialize: Bool = false

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(sheetTitle)
                    .font(LunarTypography.sectionTitle())
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Toggle("Enabled", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textSecondary)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    labeledField("Display Name", palette: palette) {
                        TextField("e.g. Work Primary", text: $displayName)
                            .textFieldStyle(.plain)
                            .lunarFieldChrome(palette: palette)
                    }

                    if !isChatGPT {
                        labeledField(isEditing ? "API Key (leave blank to keep)" : "API Key", palette: palette) {
                            HStack(spacing: 6) {
                                if revealKey {
                                    TextField("sk-...", text: $apiKey)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11.5, design: .monospaced))
                                } else {
                                    SecureField("sk-...", text: $apiKey)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11.5, design: .monospaced))
                                }
                                Button {
                                    revealKey.toggle()
                                } label: {
                                    Image(systemName: revealKey ? "eye.slash" : "eye")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(LunarVibrancyIconButtonStyle())
                            }
                            .lunarFieldChrome(palette: palette)
                        }
                    }

                    switch context {
                    case .addOpenAI, .editOpenAI:
                        labeledField("Base URL", palette: palette) {
                            TextField("https://api.openai.com", text: $baseURLText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lunarFieldChrome(palette: palette)
                        }

                    case .addBailian, .editBailian:
                        labeledField("Base URL", palette: palette) {
                            TextField(BailianAccountConfig.defaultBaseURL.absoluteString, text: $baseURLText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lunarFieldChrome(palette: palette)
                        }

                    case .editChatGPT(let existing):
                        if let email = existing.email {
                            HStack(spacing: 8) {
                                Text(email)
                                    .font(LunarTypography.metricDigit(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                if let plan = existing.planType {
                                    Text(plan)
                                        .font(LunarTypography.microBadge())
                                        .foregroundStyle(palette.inkOnGold)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Capsule(style: .circular).fill(LunarColors.lunarYellow))
                                }
                            }
                        }

                        labeledField("Codex Base URL", palette: palette) {
                            TextField(ChatGPTAccountConfig.defaultBaseURL.absoluteString, text: $baseURLText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 11, design: .monospaced))
                                .lunarFieldChrome(palette: palette)
                        }
                    }

                    labeledField("Models (comma-separated, optional)", palette: palette) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                TextField(modelsPlaceholder, text: $modelsText)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .lunarFieldChrome(palette: palette)

                                Button {
                                    runFetchModels()
                                } label: {
                                    HStack(spacing: 4) {
                                        if isFetchingModels {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "arrow.down.circle")
                                                .font(.system(size: 10.5, weight: .semibold))
                                        }
                                        Text("Fetch")
                                    }
                                }
                                .buttonStyle(LunarPillButtonStyle(tone: .neutral))
                                .disabled(isFetchingModels || isTesting)
                            }

                            if let fetchModelsError {
                                Text(fetchModelsError)
                                    .font(LunarTypography.caption())
                                    .foregroundStyle(palette.danger)
                            } else if let fetchModelsStatus {
                                Text(fetchModelsStatus)
                                    .font(LunarTypography.caption())
                                    .foregroundStyle(palette.textSecondary)
                            }

                            if !fetchedModels.isEmpty {
                                fetchedModelsPicker(palette: palette)
                            }
                        }
                    }

                    labeledField("Proxy Override", palette: palette) {
                        ProxyOverrideEditorRow(draft: $proxyDraft, allowInherit: true)
                    }

                    if let validationError {
                        Text(validationError)
                            .font(LunarTypography.caption())
                            .foregroundStyle(palette.danger)
                    }

                    if let testResult {
                        HStack(spacing: 6) {
                            Image(systemName: testResult.isReachable ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(testResult.isReachable ? palette.mint : palette.danger)
                            Text(testResult.detail)
                                .font(LunarTypography.caption())
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(2)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill((testResult.isReachable ? palette.mint : palette.danger).opacity(palette.isDark ? 0.14 : 0.09))
                        )
                    }
                }
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            HStack {
                Button {
                    runDraftTest()
                } label: {
                    HStack(spacing: 5) {
                        if isTesting {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "bolt.horizontal")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        Text("Test")
                    }
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))
                .disabled(isTesting || isFetchingModels)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .neutral))

                Button("Save") {
                    saveAccount()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
            }
        }
        .padding(20)
        .frame(width: 460, height: 500)
        .background(palette.canvas)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            populateFields()
        }
    }

    private var isChatGPT: Bool {
        if case .editChatGPT = context { return true }
        return false
    }

    private var isEditing: Bool {
        switch context {
        case .addOpenAI, .addBailian: return false
        case .editOpenAI, .editBailian, .editChatGPT: return true
        }
    }

    private var sheetTitle: String {
        switch context {
        case .addOpenAI: return "Add OpenAI Account"
        case .editOpenAI: return "Edit OpenAI Account"
        case .addBailian: return "Add Bailian Account"
        case .editBailian: return "Edit Bailian Account"
        case .editChatGPT: return "Edit ChatGPT Account"
        }
    }

    private var modelsPlaceholder: String {
        switch context {
        case .addOpenAI, .editOpenAI: return "e.g. gpt-4.1, o4-mini"
        case .addBailian, .editBailian: return "e.g. qwen3-coder-plus, qwen3-max"
        case .editChatGPT: return "e.g. gpt-5.3-codex"
        }
    }

    private func populateFields() {
        switch context {
        case .addOpenAI:
            displayName = ""
            baseURLText = "https://api.openai.com"
            modelsText = ""
            isEnabled = true
            proxyDraft = .inherit
        case .editOpenAI(let acct):
            displayName = acct.displayName
            baseURLText = acct.baseURL.absoluteString
            modelsText = acct.models.joined(separator: ", ")
            isEnabled = acct.isEnabled
            proxyDraft = ProxyOverrideDraft(mode: acct.proxyOverride)
        case .addBailian:
            displayName = ""
            baseURLText = BailianAccountConfig.defaultBaseURL.absoluteString
            modelsText = ""
            isEnabled = true
            proxyDraft = .inherit
        case .editBailian(let acct):
            displayName = acct.displayName
            baseURLText = acct.baseURL.absoluteString
            modelsText = acct.models.joined(separator: ", ")
            isEnabled = acct.isEnabled
            proxyDraft = ProxyOverrideDraft(mode: acct.proxyOverride)
        case .editChatGPT(let acct):
            displayName = acct.displayName
            baseURLText = acct.baseURL.absoluteString
            modelsText = acct.models.joined(separator: ", ")
            isEnabled = acct.isEnabled
            proxyDraft = ProxyOverrideDraft(mode: acct.proxyOverride)
        }
    }

    private func parsedModels() -> [String] {
        AccountModelsEditorHelper.parse(modelsText)
    }

    @ViewBuilder
    private func fetchedModelsPicker(palette: LunarPalette) -> some View {
        let selectedSet = Set(AccountModelsEditorHelper.parse(modelsText))
        let visibleModels = AccountModelsEditorHelper.filter(fetchedModels, query: modelSearchQuery)
        let selectedFetchedCount = fetchedModels.filter { selectedSet.contains($0) }.count
        let canAddAny = visibleModels.contains { !selectedSet.contains($0) }
        let canClearAny = visibleModels.contains { selectedSet.contains($0) }

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(selectedFetchedCount)/\(fetchedModels.count)")
                    .font(LunarTypography.metricDigit(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)

                Spacer()

                Button("Add All") {
                    modelsText = AccountModelsEditorHelper.addAll(visibleModels, to: modelsText)
                }
                .buttonStyle(.plain)
                .font(LunarTypography.caption())
                .foregroundStyle(canAddAny ? palette.accentGoldText : palette.textTertiary)
                .disabled(!canAddAny)

                Button("Clear") {
                    modelsText = AccountModelsEditorHelper.removeAll(visibleModels, from: modelsText)
                }
                .buttonStyle(.plain)
                .font(LunarTypography.caption())
                .foregroundStyle(canClearAny ? palette.textSecondary : palette.textTertiary)
                .disabled(!canClearAny)

                Button {
                    fetchedModels = []
                    modelSearchQuery = ""
                    fetchModelsStatus = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.textTertiary)
                }
                .buttonStyle(.plain)
            }

            if fetchedModels.count > 6 {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.textTertiary)
                    TextField("Filter models", text: $modelSearchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                    if !modelSearchQuery.isEmpty {
                        Button {
                            modelSearchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.canvas)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 1)
                )
            }

            if visibleModels.isEmpty {
                Text("No matching models")
                    .font(LunarTypography.caption())
                    .foregroundStyle(palette.textTertiary)
                    .padding(.vertical, 4)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visibleModels, id: \.self) { model in
                            let isSelected = selectedSet.contains(model)
                            Button {
                                modelsText = AccountModelsEditorHelper.toggle(model, in: modelsText)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? palette.accentGoldText : palette.textTertiary)
                                    Text(model)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? palette.selectedRowFill : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 132)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.insetFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 1)
        )
    }

    private enum DraftBuildResult {
        case success(ConnectivityTestTarget)
        case failure(String)
    }

    private func buildDraftTarget() -> DraftBuildResult {
        guard let proxyModeResult = proxyDraft.resolveOptional() else {
            return .failure("Custom proxy requires a valid host and port (1–65535)")
        }
        let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let models = parsedModels()

        switch context {
        case .addOpenAI, .editOpenAI:
            let existingID: String? = {
                if case .editOpenAI(let a) = context { return a.id }
                return nil
            }()
            let id = existingID ?? "openai-\(UUID().uuidString.prefix(8).lowercased())"
            let rawURL = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: rawURL.isEmpty ? "https://api.openai.com" : rawURL),
                  url.scheme?.hasPrefix("http") == true
            else {
                return .failure("Base URL must be a valid http(s) URL")
            }
            let effectiveKey: String = {
                let entered = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if !entered.isEmpty { return entered }
                if let existingID { return viewModel.credentials.openAIAPIKeys[existingID] ?? "" }
                return ""
            }()
            guard !effectiveKey.isEmpty else {
                return .failure("API Key is required")
            }
            let account = OpenAIAccountConfig(
                id: id,
                displayName: name.isEmpty ? id : name,
                baseURL: url,
                isEnabled: isEnabled,
                models: models,
                proxyOverride: proxyModeResult
            )
            return .success(.openAI(account: account, apiKey: effectiveKey))

        case .addBailian, .editBailian:
            let existingID: String? = {
                if case .editBailian(let a) = context { return a.id }
                return nil
            }()
            let id = existingID ?? "bailian-\(UUID().uuidString.prefix(8).lowercased())"
            let rawURL = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: rawURL.isEmpty ? BailianAccountConfig.defaultBaseURL.absoluteString : rawURL),
                  url.scheme?.hasPrefix("http") == true
            else {
                return .failure("Base URL must be a valid http(s) URL")
            }

            let effectiveKey: String = {
                let entered = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                if !entered.isEmpty { return entered }
                if let existingID { return viewModel.credentials.bailianAPIKeys[existingID] ?? "" }
                return ""
            }()
            guard !effectiveKey.isEmpty else {
                return .failure("API Key is required")
            }
            let account = BailianAccountConfig(
                id: id,
                displayName: name.isEmpty ? id : name,
                baseURL: url,
                isEnabled: isEnabled,
                models: models,
                proxyOverride: proxyModeResult
            )
            return .success(.bailian(account: account, apiKey: effectiveKey))

        case .editChatGPT(let existing):
            let rawURL = baseURLText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: rawURL.isEmpty ? ChatGPTAccountConfig.defaultBaseURL.absoluteString : rawURL),
                  url.scheme?.hasPrefix("http") == true
            else {
                return .failure("Base URL must be a valid http(s) URL")
            }
            var updated = existing
            updated.displayName = name.isEmpty ? existing.displayName : name
            updated.baseURL = url
            updated.isEnabled = isEnabled
            updated.models = models
            updated.proxyOverride = proxyModeResult
            let cred = viewModel.credentials.chatGPTTokens[existing.id] ?? ChatGPTOAuthCredential(accessToken: "")
            return .success(.chatGPT(account: updated, credential: cred))
        }
    }

    private func runDraftTest() {
        validationError = nil
        switch buildDraftTarget() {
        case .failure(let msg):
            validationError = msg
        case .success(let target):
            isTesting = true
            Task {
                let result = await viewModel.testDraftConnectivity(target)
                isTesting = false
                testResult = result
                if !result.discoveredModels.isEmpty {
                    fetchedModels = result.discoveredModels
                    fetchModelsError = nil
                    fetchModelsStatus = nil
                }
            }
        }
    }

    private func runFetchModels() {
        validationError = nil
        fetchModelsError = nil
        fetchModelsStatus = nil
        switch buildDraftTarget() {
        case .failure(let msg):
            validationError = msg
        case .success(let target):
            isFetchingModels = true
            Task {
                let result = await viewModel.fetchDraftModels(target)
                isFetchingModels = false
                if result.isSuccess {
                    fetchedModels = result.models
                    modelSearchQuery = ""
                    if result.models.isEmpty {
                        fetchModelsStatus = result.detail
                    }
                } else {
                    fetchModelsError = result.detail
                }
            }
        }
    }

    private func saveAccount() {
        validationError = nil
        switch buildDraftTarget() {
        case .failure(let msg):
            validationError = msg
        case .success(let target):
            switch target {
            case .openAI(let account, let key):
                viewModel.saveOpenAIAccount(account, apiKey: key)
            case .bailian(let account, let key):
                viewModel.saveBailianAccount(account, apiKey: key)
            case .chatGPT(let account, _):
                viewModel.saveChatGPTAccount(account)
            }
            dismiss()
        }
    }

    private func labeledField<Content: View>(
        _ title: String,
        palette: LunarPalette,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title.uppercased())
                .font(LunarTypography.microBadge())
                .tracking(0.8)
                .foregroundStyle(palette.textTertiary)
            content()
        }
    }
}

// MARK: - Routing Rule Add / Edit Sheet

private struct RoutingRuleEditorSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let context: RuleEditorContext
    @Bindable var viewModel: AppViewModel

    @ViewState private var pattern: String = ""
    @ViewState private var upstreamType: UpstreamType = .bailian
    @ViewState private var targetAccountID: String = ""
    @ViewState private var targetModel: String = ""
    @ViewState private var isEnabled: Bool = true
    @ViewState private var validationError: String? = nil
    @ViewState private var didInitialize: Bool = false

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let availableAccounts = viewModel.accountIDs(for: upstreamType)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isEditing ? "Edit Routing Rule" : "Add Routing Rule")
                    .font(LunarTypography.sectionTitle())
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Toggle("Enabled", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textSecondary)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("MODEL PATTERN (PREFIX OR WILDCARD)")
                        .font(LunarTypography.microBadge())
                        .tracking(0.8)
                        .foregroundStyle(palette.textTertiary)
                    TextField("e.g. claude*, qwen*, gpt-5*", text: $pattern)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .lunarFieldChrome(palette: palette)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("TARGET UPSTREAM")
                        .font(LunarTypography.microBadge())
                        .tracking(0.8)
                        .foregroundStyle(palette.textTertiary)
                    HStack(spacing: 6) {
                        ForEach([UpstreamType.chatGPT, .openAI, .bailian], id: \.self) { upstream in
                            let active = upstreamType == upstream
                            Button {
                                upstreamType = upstream
                                targetAccountID = ""
                            } label: {
                                Text(LunarFormatting.upstreamShortLabel(upstream))
                                    .font(LunarTypography.body())
                                    .foregroundStyle(active ? palette.inkOnGold : palette.textSecondary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 26)
                                    .background(
                                        Capsule(style: .circular)
                                            .fill(active ? LunarColors.lunarYellow : palette.pillBackground)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("PINNED ACCOUNT (OPTIONAL)")
                        .font(LunarTypography.microBadge())
                        .tracking(0.8)
                        .foregroundStyle(palette.textTertiary)
                    Menu {
                        Button("Auto (Primary)") {
                            targetAccountID = ""
                        }
                        if !availableAccounts.isEmpty {
                            Divider()
                            ForEach(availableAccounts, id: \.id) { acct in
                                Button("\(acct.name) (\(acct.id))") {
                                    targetAccountID = acct.id
                                }
                            }
                        }
                    } label: {
                        HStack {
                            let label = availableAccounts.first(where: { $0.id == targetAccountID })?.name
                                ?? (targetAccountID.isEmpty ? "Auto (Primary)" : targetAccountID)
                            Text(label)
                                .font(LunarTypography.body())
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(palette.textTertiary)
                        }
                        .lunarFieldChrome(palette: palette)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("ALIAS REWRITE TARGET MODEL (OPTIONAL)")
                        .font(LunarTypography.microBadge())
                        .tracking(0.8)
                        .foregroundStyle(palette.textTertiary)
                    TextField("Leave blank to forward original model name", text: $targetModel)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lunarFieldChrome(palette: palette)
                }

                if let validationError {
                    Text(validationError)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger)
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

                Button("Save Rule") {
                    saveRule()
                }
                .buttonStyle(LunarPillButtonStyle(tone: .gold))
            }
        }
        .padding(20)
        .frame(width: 400, height: 372)
        .background(palette.canvas)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            if case .edit(let rule) = context {
                pattern = rule.pattern
                upstreamType = rule.upstreamType
                targetAccountID = rule.targetAccountID ?? ""
                targetModel = rule.targetModel ?? ""
                isEnabled = rule.isEnabled
            }
        }
    }

    private var isEditing: Bool {
        if case .edit = context { return true }
        return false
    }

    private func saveRule() {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else {
            validationError = "Pattern cannot be empty"
            return
        }
        let ruleID: String = {
            if case .edit(let existing) = context { return existing.id }
            return "rule-\(UUID().uuidString.prefix(8).lowercased())"
        }()
        let trimmedTargetModel = targetModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = ModelRoutingRule(
            id: ruleID,
            pattern: trimmedPattern,
            upstreamType: upstreamType,
            targetAccountID: targetAccountID.isEmpty ? nil : targetAccountID,
            targetModel: trimmedTargetModel.isEmpty ? nil : trimmedTargetModel,
            isEnabled: isEnabled
        )
        viewModel.saveRoutingRule(rule)
        dismiss()
    }
}

// MARK: - Shared Proxy Draft & Lunar Field Helper

enum ProxySelectionKind: String, CaseIterable, Identifiable {
    case inherit
    case systemDefault
    case direct
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .inherit: return "Inherit"
        case .systemDefault: return "System"
        case .direct: return "Direct"
        case .custom: return "Custom"
        }
    }
}

struct ProxyOverrideDraft: Equatable {
    var kind: ProxySelectionKind
    var scheme: ProxyScheme
    var host: String
    var portText: String

    static let inherit = ProxyOverrideDraft(kind: .inherit, scheme: .http, host: "127.0.0.1", portText: "7890")
    static let systemDefault = ProxyOverrideDraft(kind: .systemDefault, scheme: .http, host: "127.0.0.1", portText: "7890")

    init(kind: ProxySelectionKind, scheme: ProxyScheme = .http, host: String = "127.0.0.1", portText: String = "7890") {
        self.kind = kind
        self.scheme = scheme
        self.host = host
        self.portText = portText
    }

    init(mode: UpstreamProxyMode?) {
        switch mode {
        case nil:
            self = .inherit
        case .systemDefault:
            self = .systemDefault
        case .direct:
            self = ProxyOverrideDraft(kind: .direct)
        case .custom(let host, let port, let scheme):
            self = ProxyOverrideDraft(kind: .custom, scheme: scheme, host: host, portText: "\(port)")
        }
    }

    init(nonOptionalMode: UpstreamProxyMode) {
        switch nonOptionalMode {
        case .systemDefault:
            self = .systemDefault
        case .direct:
            self = ProxyOverrideDraft(kind: .direct)
        case .custom(let host, let port, let scheme):
            self = ProxyOverrideDraft(kind: .custom, scheme: scheme, host: host, portText: "\(port)")
        }
    }

    /// Returns `nil` when invalid custom proxy, `.some(nil)` when Inherit, `.some(mode)` otherwise.
    func resolveOptional() -> UpstreamProxyMode?? {
        switch kind {
        case .inherit:
            return .some(nil)
        case .systemDefault:
            return .some(.systemDefault)
        case .direct:
            return .some(.direct)
        case .custom:
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedHost.isEmpty,
                  let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...65_535).contains(port)
            else {
                return nil
            }
            return .some(.custom(host: trimmedHost, port: port, scheme: scheme))
        }
    }

    func resolveNonOptional() -> UpstreamProxyMode? {
        guard let resolved = resolveOptional() else { return nil }
        return resolved ?? .systemDefault
    }
}

struct ProxyOverrideEditorRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var draft: ProxyOverrideDraft
    let allowInherit: Bool

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let choices: [ProxySelectionKind] = allowInherit
            ? [.inherit, .systemDefault, .direct, .custom]
            : [.systemDefault, .direct, .custom]

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                ForEach(choices) { choice in
                    let active = draft.kind == choice
                    Button {
                        draft.kind = choice
                    } label: {
                        Text(choice.label)
                            .font(LunarTypography.metricDigit(size: 10.5, weight: active ? .bold : .medium))
                            .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                            .padding(.horizontal, 9)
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
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.tabTrackFill)
            )

            if draft.kind == .custom {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        ForEach([ProxyScheme.http, .socks5], id: \.self) { scheme in
                            let active = draft.scheme == scheme
                            Button {
                                draft.scheme = scheme
                            } label: {
                                Text(scheme == .http ? "HTTP" : "SOCKS5")
                                    .font(LunarTypography.metricDigit(size: 9.5, weight: active ? .bold : .medium))
                                    .foregroundStyle(active ? palette.inkOnGold : palette.textSecondary)
                                    .padding(.horizontal, 7)
                                    .frame(height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(active ? LunarColors.lunarYellow : .clear)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(2)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(palette.tabTrackFill)
                    )

                    TextField("127.0.0.1", text: $draft.host)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .lunarFieldChrome(palette: palette, height: 26)

                    TextField("7890", text: $draft.portText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 60)
                        .lunarFieldChrome(palette: palette, height: 26)
                }
            }
        }
    }
}

extension View {
    func lunarFieldChrome(palette: LunarPalette, height: CGFloat = 28) -> some View {
        self
            .padding(.horizontal, 9)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.insetFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
    }
}
