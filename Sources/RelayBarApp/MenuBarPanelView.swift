import RelayCore
import SwiftUI

struct MenuBarPanelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel

    let onOpenMainWindow: (MainWindowTab) -> Void
    let onQuit: () -> Void
    let onContentHeightChange: (CGFloat) -> Void

    @ViewState private var isAccountPickerExpanded: Bool
    @ViewState private var isProviderPickerExpanded: Bool = false

    private static let providerFilterOptions: [UpstreamType?] = [
        .chatGPT,
        .openAI,
        .bailian,
        nil,
    ]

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
                    .padding(.bottom, 9)

                panelDivider(palette: palette, inset: 16)
            }

            chatGPTQuotaStrip(palette: palette)
                .padding(.horizontal, 16)
                .padding(.top, showsGatewayNotice ? 9 : 11)
                .padding(.bottom, 9)

            panelDivider(palette: palette, inset: 16)

            todayStatsSection(palette: palette)
                .padding(.horizontal, 16)
                .padding(.top, 11)
                .padding(.bottom, 12)

            panelDivider(palette: palette, inset: 16)

            requestsSection(palette: palette)
                .padding(.top, 10)
                .padding(.bottom, 8)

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

    // MARK: - Section 1: Compact ChatGPT Quota Strip

    private func chatGPTQuotaStrip(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let active = viewModel.activeChatGPTQuota {
                let displayWindows = active.displayWindows
                let quotaTooltip = makeQuotaTooltip(account: active, windows: displayWindows)
                let resetEntries: [(entry: ChatGPTQuotaWindowEntry, schedule: String)] = displayWindows.compactMap { entry in
                    guard let schedule = LunarFormatting.resetScheduleString(
                        for: entry.window,
                        now: viewModel.panelNow
                    ) else {
                        return nil
                    }
                    return (entry, schedule)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        if viewModel.chatGPTQuotas.count > 1 {
                            AccountSelectorButton(
                                displayName: active.displayName,
                                isExpanded: isAccountPickerExpanded,
                                palette: palette
                            ) {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isAccountPickerExpanded.toggle()
                                    if isAccountPickerExpanded {
                                        isProviderPickerExpanded = false
                                    }
                                }
                            }
                            .padding(.leading, -6)
                            .layoutPriority(0)
                        } else {
                            Text(active.displayName)
                                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(palette.panelTextPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .help(accountTooltip(account: active))
                                .layoutPriority(0)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 5) {
                            if displayWindows.isEmpty {
                                Text("--")
                                    .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                                    .foregroundStyle(palette.panelTextTertiary)
                            } else {
                                ForEach(Array(displayWindows.enumerated()), id: \.element.id) { index, entry in
                                    if index > 0 {
                                        Text("·")
                                            .font(LunarTypography.caption())
                                            .foregroundStyle(palette.panelTextTertiary)
                                    }
                                    compactQuotaMetric(entry: entry, palette: palette)
                                }
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .help(quotaTooltip)
                        .layoutPriority(1)

                        Button {
                            viewModel.refreshChatGPTQuota()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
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
                        .help("Refresh Codex quota")
                        .accessibilityLabel("Refresh Codex quota")
                        .padding(.trailing, -5)
                        .layoutPriority(1)
                    }

                    if !resetEntries.isEmpty {
                        quotaResetScheduleList(
                            entries: resetEntries,
                            showsWindowLabel: displayWindows.count > 1,
                            palette: palette
                        )
                    }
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

                if let lastError = active.lastError, !lastError.isEmpty {
                    Text(lastError)
                        .font(LunarTypography.caption())
                        .foregroundStyle(palette.coral)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                HStack(spacing: 8) {
                    Text("No Codex account")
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
                .padding(.vertical, 1)
            }
        }
    }

    private func quotaResetScheduleList(
        entries: [(entry: ChatGPTQuotaWindowEntry, schedule: String)],
        showsWindowLabel: Bool,
        palette: LunarPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(entries, id: \.entry.id) { item in
                HStack(spacing: 6) {
                    if showsWindowLabel {
                        Text(item.entry.shortLabel)
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.panelTextSecondary)
                            .frame(minWidth: 20, alignment: .leading)
                    }
                    Text(item.schedule)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.panelTextTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    private func compactQuotaMetric(
        entry: ChatGPTQuotaWindowEntry,
        palette: LunarPalette
    ) -> some View {
        let remaining = entry.window.remainingPercent
        let limitReached = entry.window.limitReached == true
        return HStack(spacing: 3) {
            Text(entry.shortLabel)
                .font(LunarTypography.caption())
                .foregroundStyle(palette.panelTextTertiary)
            Text(LunarFormatting.percentString(remaining))
                .font(LunarTypography.metricDigit(size: 11.5, weight: .bold))
                .foregroundStyle(
                    palette.quotaValueTextColor(
                        remainingPercent: remaining,
                        limitReached: limitReached
                    )
                )
        }
    }

    private func accountTooltip(account: ChatGPTAccountQuotaSnapshot) -> String {
        if let plan = account.planType, !plan.isEmpty {
            return "\(account.displayName) (\(plan.uppercased()))"
        }
        return account.displayName
    }

    private func makeQuotaTooltip(
        account: ChatGPTAccountQuotaSnapshot,
        windows: [ChatGPTQuotaWindowEntry]
    ) -> String {
        var lines: [String] = [accountTooltip(account: account)]
        for entry in windows {
            let pct = LunarFormatting.percentString(entry.window.remainingPercent)
            if let schedule = LunarFormatting.resetScheduleString(for: entry.window, now: viewModel.panelNow) {
                lines.append("\(entry.shortLabel): \(pct) remaining · \(schedule)")
            } else {
                lines.append("\(entry.shortLabel): \(pct) remaining")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Section 2: Today Usage & Speed Stats

    private func todayStatsSection(palette: LunarPalette) -> some View {
        let selectedUpstream = viewModel.selectedPanelStatsUpstream
        let summary = viewModel.panelTodaySummary
        let cacheHitPercent = LunarFormatting.percentString(summary.cacheHitRate * 100.0)
        let scopeSubtitle: String = {
            if let selectedUpstream {
                return "Today · \(LunarFormatting.upstreamShortLabel(selectedUpstream))"
            }
            return "Today · All"
        }()
        let columns = [
            GridItem(.flexible(), spacing: 10, alignment: .leading),
            GridItem(.flexible(), spacing: 10, alignment: .leading),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(LunarFormatting.compactTokensUppercase(summary.totalTokens))
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.panelTextPrimary)
                    .lineLimit(1)

                ProviderScopeButton(
                    title: scopeSubtitle,
                    isExpanded: isProviderPickerExpanded,
                    palette: palette
                ) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        isProviderPickerExpanded.toggle()
                        if isProviderPickerExpanded {
                            isAccountPickerExpanded = false
                        }
                    }
                }
            }

            if isProviderPickerExpanded {
                VStack(spacing: 2) {
                    ForEach(Array(Self.providerFilterOptions.enumerated()), id: \.offset) { _, option in
                        let optionSummary = viewModel.snapshot.todaySummary(for: option)
                        ProviderPickerRow(
                            title: option.map(LunarFormatting.upstreamShortLabel) ?? "All Providers",
                            tokensText: LunarFormatting.compactTokensUppercase(optionSummary.totalTokens),
                            requestCount: optionSummary.requestCount,
                            isSelected: viewModel.selectedPanelStatsUpstream == option,
                            palette: palette
                        ) {
                            viewModel.selectedPanelStatsUpstream = option
                            withAnimation(.easeOut(duration: 0.16)) {
                                isProviderPickerExpanded = false
                            }
                        }
                    }
                }
                .padding(.horizontal, -6)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                StatsMetricCell(
                    label: "≈ Cost",
                    value: LunarFormatting.costString(summary.estimatedCostUSD),
                    isMutedValue: summary.estimatedCostUSD == nil,
                    tooltip: costTooltip(for: summary),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "dollarsign", palette: palette)
                }

                StatsMetricCell(
                    label: "Cache Hit",
                    value: cacheHitPercent,
                    tooltip: cacheHitTooltip(for: summary),
                    palette: palette
                ) {
                    StatsProgressRingBadge(progress: summary.cacheHitRate, palette: palette)
                }

                StatsMetricCell(
                    label: "Input",
                    value: LunarFormatting.compactTokensUppercase(summary.uncachedInputTokens),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "arrow.down", palette: palette)
                }

                StatsMetricCell(
                    label: "Cache Read",
                    value: LunarFormatting.compactTokensUppercase(summary.cacheReadTokens),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "bolt.fill", palette: palette)
                }

                StatsMetricCell(
                    label: "Output",
                    value: LunarFormatting.compactTokensUppercase(summary.outputTokens),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "arrow.up", palette: palette)
                }

                StatsMetricCell(
                    label: "Reasoning",
                    value: LunarFormatting.compactTokensUppercase(summary.reasoningTokens),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "brain", palette: palette)
                }

                StatsMetricCell(
                    label: "Output Speed",
                    value: LunarFormatting.compactSpeedString(summary.streamingAverageTokensPerSecond),
                    isMutedValue: summary.streamingAverageTokensPerSecond == nil,
                    showsInfoGlyph: true,
                    tooltip: speedTooltip(for: summary),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "gauge.with.dots.needle.67percent", palette: palette)
                }

                StatsMetricCell(
                    label: "Median TTFT",
                    value: LunarFormatting.medianTTFTString(summary.medianTTFTMs),
                    isMutedValue: summary.medianTTFTMs == nil,
                    showsInfoGlyph: true,
                    tooltip: ttftTooltip(for: summary),
                    palette: palette
                ) {
                    StatsIconBadge(systemName: "stopwatch", palette: palette)
                }
            }
        }
    }

    private func costTooltip(for summary: TodayMetricsSummary) -> String {
        if summary.requestCount == 0 {
            return "Estimated API-equivalent cost in USD based on built-in public model rates."
        }
        if summary.pricedRequestCount == 0 && summary.unpricedRequestCount > 0 {
            return "No pricing rates matched for today's \(summary.unpricedRequestCount) tokenized request\(summary.unpricedRequestCount == 1 ? "" : "s")."
        }
        if summary.unpricedRequestCount > 0 {
            let totalTokenized = summary.pricedRequestCount + summary.unpricedRequestCount
            return "Estimated API-equivalent cost (USD). Priced \(summary.pricedRequestCount) of \(totalTokenized) requests (\(summary.unpricedRequestCount) unpriced)."
        }
        return "Estimated API-equivalent cost (USD) across \(summary.pricedRequestCount) priced request\(summary.pricedRequestCount == 1 ? "" : "s")."
    }

    private func cacheHitTooltip(for summary: TodayMetricsSummary) -> String {
        "Cache read tokens divided by total input tokens (\(LunarFormatting.compactTokensUppercase(summary.cacheReadTokens)) / \(LunarFormatting.compactTokensUppercase(summary.totalInputTokens)))."
    }

    private func speedTooltip(for summary: TodayMetricsSummary) -> String {
        let samples = summary.streamingSpeedSampleCount
        return "Mean output speed across streaming requests with a generation window (\(samples) sample\(samples == 1 ? "" : "s")). Excludes non-streaming requests."
    }

    private func ttftTooltip(for summary: TodayMetricsSummary) -> String {
        let samples = summary.ttftSampleCount
        return "Median (P50) time to first token across streaming requests (\(samples) sample\(samples == 1 ? "" : "s"))."
    }

    // MARK: - Section 3: In-Flight & Recent Requests

    private func requestsSection(palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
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
                    Text("\(viewModel.panelTodaySummary.requestCount) today")
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.panelTextTertiary)
                }
            }
            .padding(.horizontal, 16)

            if viewModel.inFlightRequests.isEmpty && viewModel.recentRequestsForPanel.isEmpty {
                let emptyLabel: String = {
                    if let upstream = viewModel.selectedPanelStatsUpstream {
                        return "No \(LunarFormatting.upstreamShortLabel(upstream)) requests yet"
                    }
                    return "No requests yet"
                }()
                Text(emptyLabel)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.panelTextTertiary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 3)
            } else {
                VStack(spacing: 2) {
                    ForEach(viewModel.inFlightRequests) { active in
                        inFlightRow(active, palette: palette)
                    }
                    ForEach(viewModel.recentRequestsForPanel) { record in
                        RecentRequestPanelRow(record: record, palette: palette) {
                            viewModel.openRequestDetail(recordID: record.id)
                            onOpenMainWindow(.requests)
                        }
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
        .padding(.vertical, 5.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.vibrancyActiveCardFill)
        )
    }

    // MARK: - Section 4: Quiet Transparent Footer Actions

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

private struct StatsIconBadge: View {
    let systemName: String
    let palette: LunarPalette

    var body: some View {
        ZStack {
            Circle()
                .fill(palette.statsBadgeFill)
                .frame(width: 26, height: 26)

            Image(systemName: systemName)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(palette.panelAccent)
        }
    }
}

private struct StatsProgressRingBadge: View {
    let progress: Double
    let palette: LunarPalette

    var body: some View {
        let clamped = min(1.0, max(0.0, progress))
        ZStack {
            Circle()
                .stroke(palette.statsRingTrack, lineWidth: 2.5)
                .frame(width: 24, height: 24)

            if clamped > 0 {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        palette.panelAccent,
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 24)
            }
        }
        .frame(width: 26, height: 26)
    }
}

private struct StatsMetricCell<Leading: View>: View {
    let label: String
    let value: String
    let isMutedValue: Bool
    let showsInfoGlyph: Bool
    let tooltip: String?
    let palette: LunarPalette
    @ViewBuilder let leading: () -> Leading

    init(
        label: String,
        value: String,
        isMutedValue: Bool = false,
        showsInfoGlyph: Bool = false,
        tooltip: String? = nil,
        palette: LunarPalette,
        @ViewBuilder leading: @escaping () -> Leading
    ) {
        self.label = label
        self.value = value
        self.isMutedValue = isMutedValue
        self.showsInfoGlyph = showsInfoGlyph
        self.tooltip = tooltip
        self.palette = palette
        self.leading = leading
    }

    var body: some View {
        HStack(spacing: 8) {
            leading()

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 3) {
                    Text(label)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.panelTextTertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if showsInfoGlyph {
                        Image(systemName: "info.circle")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(palette.panelTextTertiary.opacity(0.85))
                    }
                }

                Text(value)
                    .font(LunarTypography.metricDigit(size: 13.5, weight: .bold))
                    .foregroundStyle(isMutedValue ? palette.panelTextTertiary : palette.panelTextPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(tooltip ?? "")
    }
}

private struct ProviderScopeButton: View {
    let title: String
    let isExpanded: Bool
    let palette: LunarPalette
    let action: () -> Void

    @ViewState private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isHovering || isExpanded ? palette.panelTextSecondary : palette.panelTextTertiary)
                    .lineLimit(1)

                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(palette.panelTextTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering || isExpanded ? palette.vibrancyHoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help("Switch provider stats (Codex / OpenAI / Bailian / All)")
    }
}

private struct ProviderPickerRow: View {
    let title: String
    let tokensText: String
    let requestCount: Int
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

                Text(title)
                    .font(LunarTypography.body())
                    .foregroundStyle(isSelected ? palette.panelTextPrimary : palette.panelTextSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(tokensText)
                    .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                    .foregroundStyle(isSelected ? palette.panelTextPrimary : palette.panelTextSecondary)

                Text("·")
                    .font(LunarTypography.caption())
                    .foregroundStyle(palette.panelTextTertiary)

                Text("\(requestCount)")
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.panelTextTertiary)
                    .frame(minWidth: 20, alignment: .trailing)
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

private struct AccountSelectorButton: View {
    let displayName: String
    let isExpanded: Bool
    let palette: LunarPalette
    let action: () -> Void

    @ViewState private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Text(displayName)
                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.panelTextPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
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
        .help("Switch Codex account · \(displayName)")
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
                    .truncationMode(.middle)

                if let plan = account.planType, !plan.isEmpty {
                    Text(plan.uppercased())
                        .font(LunarTypography.microBadge())
                        .tracking(0.5)
                        .foregroundStyle(palette.panelTextTertiary)
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    ForEach(Array(account.displayWindows.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            Text("·")
                                .font(LunarTypography.caption())
                                .foregroundStyle(palette.panelTextTertiary)
                        }
                        Text(LunarFormatting.percentString(entry.window.remainingPercent))
                            .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                            .foregroundStyle(
                                palette.quotaValueTextColor(
                                    remainingPercent: entry.window.remainingPercent,
                                    limitReached: entry.window.limitReached == true
                                )
                            )
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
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
    let action: () -> Void
    @ViewState private var isHovering = false

    var body: some View {
        Button(action: action) {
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
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovering ? palette.vibrancyHoverFill : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .help("Inspect request in Requests")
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
