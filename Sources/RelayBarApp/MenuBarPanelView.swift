import RelayCore
import SwiftUI

struct MenuBarPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel

    let onOpenMainWindow: (MainWindowTab) -> Void
    let onQuit: () -> Void
    let onContentHeightChange: (CGFloat) -> Void

    @ViewState private var isAccountPickerExpanded: Bool

    init(
        viewModel: AppViewModel,
        initiallyExpandedAccountPicker: Bool = false,
        onOpenMainWindow: @escaping (MainWindowTab) -> Void,
        onQuit: @escaping () -> Void,
        onContentHeightChange: @escaping (CGFloat) -> Void
    ) {
        self.viewModel = viewModel
        self._isAccountPickerExpanded = ViewState(wrappedValue: initiallyExpandedAccountPicker)
        self.onOpenMainWindow = onOpenMainWindow
        self.onQuit = onQuit
        self.onContentHeightChange = onContentHeightChange
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 0) {
            gatewayHeaderRow(palette: palette)
                .padding(.horizontal, 14)
                .padding(.top, 13)
                .padding(.bottom, 11)

            panelDivider(palette: palette)

            chatGPTQuotaSection(palette: palette)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

            panelDivider(palette: palette)

            requestsSection(palette: palette)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

            panelDivider(palette: palette)

            footerRow(palette: palette)
                .padding(.horizontal, 8)
                .padding(.vertical, 7)
        }
        .frame(width: VibrancyPanelController.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            onContentHeightChange(newHeight)
        }
    }

    // MARK: - Section 1: Gateway Header

    private func gatewayHeaderRow(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                LunarStatusDot(
                    color: gatewayDotColor(palette: palette),
                    size: 7,
                    isPulsing: viewModel.statusIconState == .active
                )

                Text(viewModel.isRunning ? viewModel.endpointDisplayString : "Gateway Stopped")
                    .font(viewModel.isRunning ? LunarTypography.metricDigit(size: 12.5, weight: .bold) : LunarTypography.panelTitle())
                    .foregroundStyle(viewModel.isRunning ? palette.textPrimary : palette.textSecondary)
                    .lineLimit(1)

                Button {
                    viewModel.copyBaseURL()
                } label: {
                    Image(systemName: viewModel.justCopiedBaseURL ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(LunarVibrancyIconButtonStyle(isHighlighted: viewModel.justCopiedBaseURL))
                .help(viewModel.justCopiedBaseURL ? "Copied \(viewModel.baseURLString)" : "Copy \(viewModel.baseURLString)")
                .accessibilityLabel("Copy Base URL")

                Spacer(minLength: 8)

                GatewayCapsuleToggle(
                    isOn: viewModel.isRunning,
                    isDisabled: viewModel.isTogglingGateway,
                    palette: palette
                ) {
                    viewModel.toggleGateway()
                }
            }

            if let errorMessage = viewModel.gatewayErrorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(LunarTypography.caption())
                    .foregroundStyle(palette.danger)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func gatewayDotColor(palette: LunarPalette) -> Color {
        switch viewModel.statusIconState {
        case .offline:
            return palette.coral
        case .ready:
            return palette.mint
        case .active:
            return palette.accentGold
        }
    }

    // MARK: - Section 2: ChatGPT Quota

    private func chatGPTQuotaSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("CHATGPT")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.1)
                    .foregroundStyle(palette.textTertiary)

                if viewModel.chatGPTQuotas.count > 1, let active = viewModel.activeChatGPTQuota {
                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            isAccountPickerExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(active.displayName)
                                .font(LunarTypography.body())
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(palette.textTertiary)
                                .rotationEffect(.degrees(isAccountPickerExpanded ? 180 : 0))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.vibrancyPillFill)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Switch ChatGPT account")

                    if let plan = active.planType, !plan.isEmpty {
                        planBadge(plan, palette: palette)
                    }
                } else if let active = viewModel.activeChatGPTQuota {
                    Text(active.displayName)
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)

                    if let plan = active.planType, !plan.isEmpty {
                        planBadge(plan, palette: palette)
                    }
                }

                Spacer(minLength: 4)

                if !viewModel.chatGPTQuotas.isEmpty {
                    Button {
                        viewModel.refreshChatGPTQuota()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .rotationEffect(.degrees(viewModel.isRefreshingQuota ? 360 : 0))
                            .animation(
                                viewModel.isRefreshingQuota
                                    ? .linear(duration: 0.85).repeatForever(autoreverses: false)
                                    : .default,
                                value: viewModel.isRefreshingQuota
                            )
                    }
                    .buttonStyle(LunarVibrancyIconButtonStyle())
                    .disabled(viewModel.isRefreshingQuota)
                    .help("Refresh ChatGPT quota")
                    .accessibilityLabel("Refresh ChatGPT quota")
                }
            }

            if let active = viewModel.activeChatGPTQuota {
                if isAccountPickerExpanded && viewModel.chatGPTQuotas.count > 1 {
                    VStack(spacing: 3) {
                        ForEach(viewModel.chatGPTQuotas) { account in
                            let isSelected = account.accountID == active.accountID
                            Button {
                                viewModel.selectChatGPTAccount(account.accountID)
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isAccountPickerExpanded = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isSelected ? "checkmark" : "")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(palette.accentGoldText)
                                        .frame(width: 11)

                                    Text(account.displayName)
                                        .font(LunarTypography.body())
                                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                                        .lineLimit(1)

                                    if let plan = account.planType, !plan.isEmpty {
                                        planBadge(plan, palette: palette)
                                    }

                                    Spacer()

                                    Text(LunarFormatting.percentString(account.fiveHourRemainingPercent))
                                        .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                                        .foregroundStyle(
                                            palette.quotaValueTextColor(
                                                remainingPercent: account.fiveHourRemainingPercent,
                                                limitReached: account.primaryWindow?.limitReached == true
                                            )
                                        )
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? palette.vibrancyPillFill : palette.vibrancySubtleFill)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                VStack(spacing: 8) {
                    quotaWindowRow(
                        title: "5h Window",
                        window: active.primaryWindow,
                        palette: palette
                    )
                    quotaWindowRow(
                        title: "7d Window",
                        window: active.secondaryWindow,
                        palette: palette
                    )
                }

                if let lastError = active.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.warning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                HStack(spacing: 8) {
                    Text("No ChatGPT account connected")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Button("Connect") {
                        onOpenMainWindow(.upstreams)
                    }
                    .buttonStyle(.plain)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.accentGoldText)
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func planBadge(_ plan: String, palette: LunarPalette) -> some View {
        Text(plan.uppercased())
            .font(LunarTypography.microBadge())
            .tracking(0.5)
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.vibrancySubtleFill)
            )
    }

    private func quotaWindowRow(
        title: String,
        window: ChatGPTQuotaWindow?,
        palette: LunarPalette
    ) -> some View {
        let remaining = window?.remainingPercent
        let limitReached = window?.limitReached == true
        let countdown = LunarFormatting.resetCountdownString(for: window, now: viewModel.panelNow)

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textSecondary)

                Spacer()

                if let countdown {
                    Text("Resets \(countdown)")
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.textTertiary)
                        .monospacedDigit()
                }

                Text(LunarFormatting.percentString(remaining))
                    .font(LunarTypography.metricDigit(size: 12, weight: .bold))
                    .foregroundStyle(
                        palette.quotaValueTextColor(
                            remainingPercent: remaining,
                            limitReached: limitReached
                        )
                    )
                    .frame(minWidth: 34, alignment: .trailing)
            }

            LunarSlimProgressBar(
                fraction: remaining.map { $0 / 100.0 },
                tint: palette.quotaColor(
                    remainingPercent: remaining,
                    limitReached: limitReached
                )
            )
        }
    }

    // MARK: - Section 3: In-Flight & Recent Requests

    private func requestsSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("REQUESTS")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.1)
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                HStack(spacing: 5) {
                    if !viewModel.inFlightRequests.isEmpty {
                        Text("\(viewModel.inFlightRequests.count) live")
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .bold))
                            .foregroundStyle(palette.accentGoldText)
                        Text("·")
                            .font(LunarTypography.caption())
                            .foregroundStyle(palette.textTertiary)
                    }
                    Text("\(viewModel.snapshot.todaySummary.requestCount) today")
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                }
            }

            if viewModel.inFlightRequests.isEmpty && viewModel.recentRequestsForPanel.isEmpty {
                HStack(spacing: 6) {
                    Text("No requests yet")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text(viewModel.endpointDisplayString)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 4) {
                    ForEach(viewModel.inFlightRequests) { active in
                        inFlightRow(active, palette: palette)
                    }
                    ForEach(viewModel.recentRequestsForPanel) { record in
                        RecentRequestPanelRow(record: record, palette: palette)
                    }
                }
            }
        }
    }

    private func inFlightRow(
        _ request: InFlightRequestSnapshot,
        palette: LunarPalette
    ) -> some View {
        HStack(spacing: 7) {
            LunarStatusDot(color: palette.accentGold, size: 6, isPulsing: true)

            Text(request.requestedModel ?? "unknown")
                .font(LunarTypography.rowTitle())
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            upstreamMicroBadge(request.upstreamType, palette: palette)

            if request.transport == .websocket {
                Text("WS")
                    .font(LunarTypography.microBadge())
                    .foregroundStyle(palette.accentGoldText)
            }

            Spacer(minLength: 4)

            Text(LunarFormatting.elapsedSecondsString(since: request.startedAt, now: viewModel.panelNow))
                .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                .foregroundStyle(palette.accentGoldText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.vibrancySubtleFill)
        )
    }

    private func upstreamMicroBadge(_ upstream: UpstreamType, palette: LunarPalette) -> some View {
        Text(LunarFormatting.upstreamShortLabel(upstream))
            .font(LunarTypography.microBadge())
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(palette.vibrancyPillFill)
            )
    }

    // MARK: - Section 4: Footer Actions

    private func footerRow(palette: LunarPalette) -> some View {
        HStack(spacing: 2) {
            Button {
                onOpenMainWindow(.overview)
            } label: {
                Label("Dashboard", systemImage: "macwindow")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(LunarVibrancyActionButtonStyle())

            Button {
                onOpenMainWindow(.settings)
            } label: {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(LunarVibrancyActionButtonStyle())

            Spacer(minLength: 4)

            Button {
                onQuit()
            } label: {
                Label("Quit", systemImage: "power")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(LunarVibrancyActionButtonStyle(isDestructive: true))
        }
    }

    private func panelDivider(palette: LunarPalette) -> some View {
        Rectangle()
            .fill(palette.vibrancyHairline)
            .frame(height: 0.5)
    }
}

private struct RecentRequestPanelRow: View {
    let record: RequestMetricRecord
    let palette: LunarPalette
    @ViewState private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(record.isSuccess ? palette.mint : palette.danger)
                    .frame(width: 5.5, height: 5.5)

                Text(displayModel)
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(LunarFormatting.upstreamShortLabel(record.upstreamType))
                    .font(LunarTypography.microBadge())
                    .foregroundStyle(palette.textSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(palette.vibrancyPillFill)
                    )

                Spacer(minLength: 4)

                Text(statusLabel)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                    .foregroundStyle(record.isSuccess ? palette.textTertiary : palette.danger)
            }

            HStack(spacing: 0) {
                if !record.isSuccess, let errorSummary = record.errorSummary, !errorSummary.isEmpty {
                    Text(errorSummary)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(tokenSummary)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    HStack(spacing: 8) {
                        Text("TTFT \(LunarFormatting.ttftString(record.ttftMs, isStreaming: record.isStreaming))")
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.textTertiary)
                            .frame(minWidth: 68, alignment: .trailing)

                        Text(LunarFormatting.speedString(record.tokensPerSecond))
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                            .foregroundStyle(record.tokensPerSecond != nil ? palette.textSecondary : palette.textTertiary)
                            .frame(minWidth: 58, alignment: .trailing)
                    }
                }
            }
            .padding(.leading, 11.5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isHovering ? palette.vibrancyHoverFill : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            isHovering = hovering
        }
    }

    private var displayModel: String {
        if let mapped = record.mappedModel, !mapped.isEmpty {
            return mapped
        }
        if let requested = record.requestedModel, !requested.isEmpty {
            return requested
        }
        return "unknown"
    }

    private var statusLabel: String {
        if let code = record.statusCode {
            return "\(code)"
        }
        return "ERR"
    }

    private var tokenSummary: String {
        LunarFormatting.tokenPairString(
            input: record.inputTokens,
            output: record.outputTokens,
            cached: record.cachedTokens,
            cacheCreation: record.cacheCreationTokens,
            cacheRead: record.cacheReadTokens
        )
    }
}

private struct GatewayCapsuleToggle: View {
    let isOn: Bool
    let isDisabled: Bool
    let palette: LunarPalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .circular)
                    .fill(isOn ? palette.mint : palette.vibrancyTrack)
                    .frame(width: 34, height: 19)

                Circle()
                    .fill(palette.inkOnFilledAccent)
                    .frame(width: 15, height: 15)
                    .padding(2)
                    .shadow(color: palette.shadowTint, radius: 1.5, y: 0.5)
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.82), value: isOn)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1.0)
        .accessibilityLabel(isOn ? "Stop Gateway" : "Start Gateway")
    }
}
