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

    private var showsGatewayNotice: Bool {
        !viewModel.isRunning || !(viewModel.gatewayErrorMessage?.isEmpty ?? true)
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let cornerRadius = VibrancyPanelController.cornerRadius

        VStack(alignment: .leading, spacing: 0) {
            if showsGatewayNotice {
                gatewayNoticeRow(palette: palette)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 10)

                panelDivider(palette: palette, inset: 16)
            }

            chatGPTQuotaSection(palette: palette)
                .padding(.horizontal, 16)
                .padding(.top, showsGatewayNotice ? 11 : 14)
                .padding(.bottom, 12)

            panelDivider(palette: palette, inset: 16)

            requestsSection(palette: palette)
                .padding(.top, 11)
                .padding(.bottom, 9)

            panelDivider(palette: palette, inset: 16)

            footerRow(palette: palette)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 8)
        }
        .frame(width: VibrancyPanelController.panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .overlay {
            if palette.isDark {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(palette.panelInnerHighlight, lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            onContentHeightChange(newHeight)
        }
    }

    // MARK: - Conditional Gateway Stopped / Error Notice

    private func gatewayNoticeRow(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle()
                    .fill(viewModel.isRunning ? palette.danger : palette.coral)
                    .frame(width: 6, height: 6)

                Text(viewModel.isRunning ? "Gateway Error" : "Gateway Stopped")
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.panelTextPrimary)

                Spacer(minLength: 6)

                if !viewModel.isRunning {
                    Button("Start") {
                        viewModel.toggleGateway()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.panelAccent)
                    .disabled(viewModel.isTogglingGateway)
                    .opacity(viewModel.isTogglingGateway ? 0.55 : 1.0)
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

    // MARK: - Section 1: ChatGPT Quota

    private func chatGPTQuotaSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let active = viewModel.activeChatGPTQuota {
                HStack(spacing: 6) {
                    if viewModel.chatGPTQuotas.count > 1 {
                        AccountSelectorButton(
                            displayName: active.displayName,
                            isExpanded: isAccountPickerExpanded,
                            palette: palette
                        ) {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isAccountPickerExpanded.toggle()
                            }
                        }
                        .padding(.leading, -6)
                    } else {
                        Text(active.displayName)
                            .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.panelTextPrimary)
                            .lineLimit(1)
                    }

                    if let plan = active.planType, !plan.isEmpty {
                        Text(plan.uppercased())
                            .font(LunarTypography.microBadge())
                            .tracking(0.6)
                            .foregroundStyle(palette.panelTextTertiary)
                    }

                    Spacer(minLength: 4)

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
                    .padding(.trailing, -5)
                }

                if isAccountPickerExpanded && viewModel.chatGPTQuotas.count > 1 {
                    VStack(spacing: 2) {
                        ForEach(viewModel.chatGPTQuotas) { account in
                            AccountPickerRow(
                                account: account,
                                isSelected: account.accountID == active.accountID,
                                palette: palette
                            ) {
                                viewModel.selectChatGPTAccount(account.accountID)
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isAccountPickerExpanded = false
                                }
                            }
                        }
                    }
                    .padding(.horizontal, -6)
                }

                let displayWindows = active.displayWindows
                VStack(spacing: 10) {
                    if displayWindows.isEmpty {
                        quotaWindowRow(
                            title: "Quota",
                            window: nil,
                            palette: palette
                        )
                    } else {
                        ForEach(displayWindows) { entry in
                            quotaWindowRow(
                                title: entry.title,
                                window: entry.window,
                                palette: palette
                            )
                        }
                    }
                }

                if let lastError = active.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.coral)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                HStack(spacing: 8) {
                    Text("No ChatGPT account")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.panelTextSecondary)
                    Spacer()
                    Button("Connect") {
                        onOpenMainWindow(.upstreams)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.panelAccent)
                }
                .padding(.vertical, 2)
            }
        }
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
                    .foregroundStyle(palette.panelTextSecondary)

                Spacer()

                if let countdown {
                    Text("Resets \(countdown)")
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.panelTextTertiary)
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
                fillColors: palette.quotaFillColors(
                    remainingPercent: remaining,
                    limitReached: limitReached
                ),
                trackColor: palette.quotaTrackColor(
                    remainingPercent: remaining,
                    limitReached: limitReached
                )
            )
        }
    }

    // MARK: - Section 2: In-Flight & Recent Requests

    private func requestsSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("REQUESTS")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.1)
                    .foregroundStyle(palette.panelTextTertiary)

                Spacer()

                HStack(spacing: 5) {
                    if !viewModel.inFlightRequests.isEmpty {
                        Text("\(viewModel.inFlightRequests.count) live")
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .bold))
                            .foregroundStyle(palette.panelAccent)
                        Text("·")
                            .font(LunarTypography.caption())
                            .foregroundStyle(palette.panelTextTertiary)
                    }
                    Text("\(viewModel.snapshot.todaySummary.requestCount) today")
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.panelTextTertiary)
                }
            }
            .padding(.horizontal, 16)

            if viewModel.inFlightRequests.isEmpty && viewModel.recentRequestsForPanel.isEmpty {
                Text("No requests yet")
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.panelTextTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 2) {
                    ForEach(viewModel.inFlightRequests) { active in
                        inFlightRow(active, palette: palette)
                    }
                    ForEach(viewModel.recentRequestsForPanel) { record in
                        RecentRequestPanelRow(record: record, palette: palette)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }

    private func inFlightRow(
        _ request: InFlightRequestSnapshot,
        palette: LunarPalette
    ) -> some View {
        HStack(spacing: 6) {
            LunarStatusDot(color: palette.panelAccent, size: 6, isPulsing: true)
                .frame(width: 5.5, height: 5.5)

            Text(request.requestedModel ?? "unknown")
                .font(LunarTypography.rowTitle())
                .foregroundStyle(palette.panelTextPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(LunarFormatting.upstreamShortLabel(request.upstreamType))
                .font(LunarTypography.caption())
                .foregroundStyle(palette.panelTextTertiary)
                .lineLimit(1)

            if request.transport == .websocket {
                Text("WS")
                    .font(LunarTypography.microBadge())
                    .foregroundStyle(palette.panelAccent)
            }

            Spacer(minLength: 4)

            Text(LunarFormatting.elapsedSecondsString(since: request.startedAt, now: viewModel.panelNow))
                .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                .foregroundStyle(palette.panelAccent)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.vibrancyActiveCardFill)
        )
    }

    // MARK: - Section 3: Quiet Transparent Footer Actions

    private func footerRow(palette: LunarPalette) -> some View {
        HStack(spacing: 2) {
            Button("Dashboard") {
                onOpenMainWindow(.overview)
            }
            .buttonStyle(LunarVibrancyActionButtonStyle())

            Button("Settings") {
                onOpenMainWindow(.settings)
            }
            .buttonStyle(LunarVibrancyActionButtonStyle())

            Button("Quit") {
                onQuit()
            }
            .buttonStyle(LunarVibrancyActionButtonStyle(isDestructive: true))
        }
    }

    private func panelDivider(palette: LunarPalette, inset: CGFloat = 0) -> some View {
        Rectangle()
            .fill(palette.vibrancyHairline)
            .frame(height: 0.5)
            .padding(.horizontal, inset)
    }
}

private struct AccountSelectorButton: View {
    let displayName: String
    let isExpanded: Bool
    let palette: LunarPalette
    let action: () -> Void

    @ViewState private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(displayName)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.panelTextPrimary)
                    .lineLimit(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(palette.panelTextTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering || isExpanded ? palette.vibrancyHoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help("Switch ChatGPT account")
    }
}

private struct AccountPickerRow: View {
    let account: ChatGPTAccountQuotaSnapshot
    let isSelected: Bool
    let palette: LunarPalette
    let action: () -> Void

    @ViewState private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isSelected ? "checkmark" : "")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(palette.panelAccent)
                    .frame(width: 11)

                Text(account.displayName)
                    .font(LunarTypography.body())
                    .foregroundStyle(isSelected ? palette.panelTextPrimary : palette.panelTextSecondary)
                    .lineLimit(1)

                if let plan = account.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(LunarTypography.microBadge())
                        .tracking(0.5)
                        .foregroundStyle(palette.panelTextTertiary)
                }

                Spacer()

                let accountHeadline = account.headlineWindow?.window
                Text(LunarFormatting.percentString(accountHeadline?.remainingPercent))
                    .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                    .foregroundStyle(
                        palette.quotaValueTextColor(
                            remainingPercent: accountHeadline?.remainingPercent,
                            limitReached: accountHeadline?.limitReached == true
                        )
                    )
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? palette.vibrancySelectedFill : (isHovering ? palette.vibrancyHoverFill : .clear))
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

private struct RecentRequestPanelRow: View {
    let record: RequestMetricRecord
    let palette: LunarPalette
    @ViewState private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Circle()
                    .fill(record.isSuccess ? palette.mint : palette.danger)
                    .frame(width: 5.5, height: 5.5)

                Text(displayModel)
                    .font(LunarTypography.rowTitle())
                    .foregroundStyle(palette.panelTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(LunarFormatting.upstreamShortLabel(record.upstreamType))
                    .font(LunarTypography.caption())
                    .foregroundStyle(palette.panelTextTertiary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(statusLabel)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                    .foregroundStyle(record.isSuccess ? palette.panelTextTertiary : palette.danger)
            }

            HStack(spacing: 0) {
                if !record.isSuccess, let errorSummary = record.errorSummary, !errorSummary.isEmpty {
                    Text(errorSummary)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.danger.opacity(0.90))
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(tokenSummary)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.panelTextSecondary)
                        .lineLimit(1)

                    Spacer(minLength: 6)

                    HStack(spacing: 6) {
                        Text("TTFT \(LunarFormatting.ttftString(record.ttftMs, isStreaming: record.isStreaming))")
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                            .foregroundStyle(palette.panelTextTertiary)
                            .frame(minWidth: 62, alignment: .trailing)

                        Text(LunarFormatting.speedString(record.tokensPerSecond))
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                            .foregroundStyle(record.tokensPerSecond != nil ? palette.panelTextSecondary : palette.panelTextTertiary)
                            .frame(minWidth: 54, alignment: .trailing)
                    }
                }
            }
            .padding(.leading, 11.5)
        }
        .padding(.horizontal, 8)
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
