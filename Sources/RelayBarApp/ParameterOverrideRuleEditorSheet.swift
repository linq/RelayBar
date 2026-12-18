import RelayCore
import SwiftUI

enum ParameterRuleEditorContext: Identifiable {
    case add
    case edit(ParameterOverrideRule)

    var id: String {
        switch self {
        case .add: return "add-param-rule"
        case .edit(let r): return "edit-param-rule-\(r.id)"
        }
    }
}

private struct ParameterOperationDraft: Identifiable, Equatable {
    var id: String
    var kind: ParameterOperationKind
    var path: String
    var valueText: String

    init(
        id: String = UUID().uuidString,
        kind: ParameterOperationKind = .set,
        path: String = "",
        valueText: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.path = path
        self.valueText = valueText
    }

    init(operation: ParameterOverrideOperation) {
        self.id = operation.id
        self.kind = operation.kind
        self.path = operation.path
        self.valueText = operation.value?.compactJSONString ?? ""
    }

    var isBlank: Bool {
        path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && valueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var parsedValueBadge: (label: String, isError: Bool)? {
        guard kind != .remove else { return nil }
        let trimmed = valueText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let parsed = try JSONValue.parseJSONFragment(trimmed)
            return (parsed.typeLabel, false)
        } catch {
            return ("Invalid", true)
        }
    }
}

struct ParameterOverrideRuleEditorSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let context: ParameterRuleEditorContext
    @Bindable var viewModel: AppViewModel

    @ViewState private var pattern: String = ""
    @ViewState private var matchTarget: ParameterMatchTarget = .effectiveModel
    @ViewState private var upstreamType: UpstreamType? = nil
    @ViewState private var protocolKind: RelayProtocol? = nil
    @ViewState private var isEnabled: Bool = true
    @ViewState private var operations: [ParameterOperationDraft] = [ParameterOperationDraft()]
    @ViewState private var validationError: String? = nil
    @ViewState private var didInitialize: Bool = false

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text(isEditing ? "Edit Parameter Rule" : "Add Parameter Rule")
                    .font(LunarTypography.sectionTitle())
                    .foregroundStyle(palette.textPrimary)

                Spacer()

                Menu {
                    ForEach(ParameterOverridePreset.builtIn) { preset in
                        Button(preset.title) {
                            applyPreset(preset)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Presets ▾")
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                    }
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(
                        Capsule(style: .circular)
                            .fill(palette.pillBackground)
                    )
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Toggle("Enabled", isOn: $isEnabled)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textSecondary)
            }

            Rectangle().fill(palette.hairline).frame(height: 1)

            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .bottom, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("MODEL PATTERN")
                            .font(LunarTypography.microBadge())
                            .tracking(0.8)
                            .foregroundStyle(palette.textTertiary)
                        TextField("qwen3*, claude*, gpt-5*", text: $pattern)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .lunarFieldChrome(palette: palette)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("MATCH")
                            .font(LunarTypography.microBadge())
                            .tracking(0.8)
                            .foregroundStyle(palette.textTertiary)
                        HStack(spacing: 2) {
                            matchTargetButton(.effectiveModel, label: "Target", palette: palette)
                            matchTargetButton(.requestedModel, label: "Client", palette: palette)
                        }
                        .padding(2)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.tabTrackFill)
                        )
                    }
                }

                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("UPSTREAM")
                            .font(LunarTypography.microBadge())
                            .tracking(0.8)
                            .foregroundStyle(palette.textTertiary)
                        HStack(spacing: 4) {
                            optionalUpstreamPill(nil, label: "Any", palette: palette)
                            optionalUpstreamPill(.bailian, label: "Bailian", palette: palette)
                            optionalUpstreamPill(.openAI, label: "OpenAI", palette: palette)
                            optionalUpstreamPill(.chatGPT, label: "ChatGPT", palette: palette)
                        }
                    }

                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("PROTOCOL")
                        .font(LunarTypography.microBadge())
                        .tracking(0.8)
                        .foregroundStyle(palette.textTertiary)
                    HStack(spacing: 4) {
                        optionalProtocolPill(nil, label: "Any", palette: palette)
                        optionalProtocolPill(.openAIChatCompletions, label: "Chat", palette: palette)
                        optionalProtocolPill(.openAIResponses, label: "Responses", palette: palette)
                        optionalProtocolPill(.anthropicMessages, label: "Anthropic", palette: palette)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("BODY PARAMETERS")
                            .font(LunarTypography.microBadge())
                            .tracking(0.8)
                            .foregroundStyle(palette.textTertiary)
                        Spacer()
                        Button {
                            operations.append(ParameterOperationDraft())
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text("Param")
                            }
                        }
                        .buttonStyle(LunarPillButtonStyle(tone: .neutral))
                    }

                    LunarSectionFrame {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 6) {
                                ForEach($operations) { $op in
                                    operationDraftRow(draft: $op, palette: palette)
                                }
                            }
                            .padding(8)
                        }
                    }
                    .frame(height: 158)
                }

                if let validationError {
                    Text(validationError)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger)
                        .lineLimit(2)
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
        .frame(width: 500, height: 506)
        .background(palette.canvas)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            if case .edit(let rule) = context {
                pattern = rule.pattern
                matchTarget = rule.matchTarget
                upstreamType = rule.upstreamType
                protocolKind = rule.protocolKind
                isEnabled = rule.isEnabled
                let drafts = rule.bodyOperations.map(ParameterOperationDraft.init(operation:))
                operations = drafts.isEmpty ? [ParameterOperationDraft()] : drafts
            }
        }
    }

    private func matchTargetButton(
        _ target: ParameterMatchTarget,
        label: String,
        palette: LunarPalette
    ) -> some View {
        let active = matchTarget == target
        return Button {
            matchTarget = target
        } label: {
            Text(label)
                .font(LunarTypography.metricDigit(size: 10.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.textPrimary : palette.textSecondary)
                .padding(.horizontal, 9)
                .frame(height: 24)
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

    private func optionalUpstreamPill(
        _ value: UpstreamType?,
        label: String,
        palette: LunarPalette
    ) -> some View {
        let active = upstreamType == value
        return Button {
            upstreamType = value
        } label: {
            Text(label)
                .font(LunarTypography.metricDigit(size: 10.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.inkOnGold : palette.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    Capsule(style: .circular)
                        .fill(active ? LunarColors.lunarYellow : palette.pillBackground)
                )
        }
        .buttonStyle(.plain)
    }

    private func optionalProtocolPill(
        _ value: RelayProtocol?,
        label: String,
        palette: LunarPalette
    ) -> some View {
        let active = protocolKind == value
        return Button {
            protocolKind = value
        } label: {
            Text(label)
                .font(LunarTypography.metricDigit(size: 10.5, weight: active ? .bold : .medium))
                .foregroundStyle(active ? palette.inkOnGold : palette.textSecondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    Capsule(style: .circular)
                        .fill(active ? LunarColors.lunarYellow : palette.pillBackground)
                )
        }
        .buttonStyle(.plain)
    }

    private func operationDraftRow(
        draft: Binding<ParameterOperationDraft>,
        palette: LunarPalette
    ) -> some View {
        let current = draft.wrappedValue
        let badge = current.parsedValueBadge

        return HStack(spacing: 6) {
            Menu {
                ForEach(ParameterOperationKind.allCases) { kind in
                    Button(operationKindLabel(kind)) {
                        draft.wrappedValue.kind = kind
                    }
                }
            } label: {
                Text("\(operationKindShortLabel(current.kind)) ▾")
                    .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                    .foregroundStyle(current.kind == .remove ? palette.danger : palette.textPrimary)
                    .frame(width: 66, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(palette.pillBackground)
                    )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            TextField("enable_thinking", text: draft.path)
                .textFieldStyle(.plain)
                .font(.system(size: 11, design: .monospaced))
                .frame(width: current.kind == .remove ? nil : 148)
                .frame(maxWidth: current.kind == .remove ? .infinity : nil)
                .lunarFieldChrome(palette: palette, height: 26)

            if current.kind != .remove {
                HStack(spacing: 4) {
                    TextField("false, 0.2, \"low\"", text: draft.valueText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))

                    if let badge {
                        Text(badge.label)
                            .font(LunarTypography.metricDigit(size: 8.5, weight: .bold))
                            .foregroundStyle(badge.isError ? palette.danger : palette.accentGoldText)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .circular)
                                    .fill((badge.isError ? palette.danger : palette.accentGold).opacity(0.14))
                            )
                    }
                }
                .lunarFieldChrome(palette: palette, height: 26)
            }

            Button {
                removeOperation(id: current.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(operations.count <= 1)
            .opacity(operations.count <= 1 ? 0.3 : 1.0)
        }
    }

    private func removeOperation(id: String) {
        guard operations.count > 1 else { return }
        operations.removeAll { $0.id == id }
    }

    private func applyPreset(_ preset: ParameterOverridePreset) {
        validationError = nil
        if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let suggested = preset.suggestedPattern
        {
            pattern = suggested
        }
        if upstreamType == nil, let suggestedUpstream = preset.suggestedUpstreamType {
            upstreamType = suggestedUpstream
        }
        if protocolKind == nil, let suggestedProtocol = preset.suggestedProtocolKind {
            protocolKind = suggestedProtocol
        }
        let presetDrafts = preset.operations.map {
            ParameterOperationDraft(
                id: UUID().uuidString,
                kind: $0.kind,
                path: $0.path,
                valueText: $0.value?.compactJSONString ?? ""
            )
        }
        if operations.count == 1 && operations[0].isBlank {
            operations = presetDrafts
        } else {
            operations.append(contentsOf: presetDrafts)
        }
    }

    private var isEditing: Bool {
        if case .edit = context { return true }
        return false
    }

    private func operationKindLabel(_ kind: ParameterOperationKind) -> String {
        switch kind {
        case .set: return "Set (Overwrite)"
        case .setIfAbsent: return "Default (If Absent)"
        case .remove: return "Remove"
        }
    }

    private func operationKindShortLabel(_ kind: ParameterOperationKind) -> String {
        switch kind {
        case .set: return "Set"
        case .setIfAbsent: return "Default"
        case .remove: return "Remove"
        }
    }

    private func saveRule() {
        validationError = nil
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else {
            validationError = "Pattern cannot be empty"
            return
        }

        let activeDrafts = operations.filter { !$0.isBlank }
        guard !activeDrafts.isEmpty else {
            validationError = "Add at least one parameter override"
            return
        }

        var builtOperations: [ParameterOverrideOperation] = []
        for draft in activeDrafts {
            let trimmedPath = draft.path.trimmingCharacters(in: .whitespacesAndNewlines)
            switch ParameterOverrideEngine.validatePath(trimmedPath) {
            case .failure(let error):
                validationError = error.localizedDescription
                return
            case .success:
                break
            }

            let parsedValue: JSONValue?
            if draft.kind == .remove {
                parsedValue = nil
            } else {
                do {
                    parsedValue = try JSONValue.parseJSONFragment(draft.valueText)
                } catch {
                    validationError = "\(trimmedPath): \(error.localizedDescription)"
                    return
                }
            }

            builtOperations.append(
                ParameterOverrideOperation(
                    id: draft.id,
                    path: trimmedPath,
                    kind: draft.kind,
                    value: parsedValue
                )
            )
        }

        let ruleID: String = {
            if case .edit(let existing) = context { return existing.id }
            return "param-\(UUID().uuidString.prefix(8).lowercased())"
        }()

        let rule = ParameterOverrideRule(
            id: ruleID,
            pattern: trimmedPattern,
            matchTarget: matchTarget,
            upstreamType: upstreamType,
            protocolKind: protocolKind,
            bodyOperations: builtOperations,
            isEnabled: isEnabled
        )
        viewModel.saveParameterOverrideRule(rule)
        dismiss()
    }
}
