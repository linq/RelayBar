import RelayCore
import SwiftUI

struct OverviewPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel
    @Namespace private var rangeNamespace

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let summary = viewModel.overviewSummary
        let totals = summary.totals

        VStack(spacing: 0) {
            // Symmetrical 3-column Lunar Hero Stage
            HStack(alignment: .top, spacing: 20) {
                leftTokensColumn(totals: totals, palette: palette)
                    .frame(width: 206)

                centerHeroStage(palette: palette)
                    .frame(width: 296)

                rightSpeedColumn(totals: totals, palette: palette)
                    .frame(width: 206)
            }
            .padding(.top, 2)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
                .padding(.vertical, 11)

            // Two-column breakdown directly on unified canvas separated by single vertical hairline
            HStack(alignment: .top, spacing: 18) {
                upstreamBreakdownColumn(
                    items: summary.byUpstream,
                    totalRequests: max(1, totals.requestCount),
                    palette: palette
                )
                .frame(width: 306)

                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)

                modelBreakdownColumn(
                    items: summary.byModel,
                    palette: palette
                )
                .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Left Column: Tokens & Cost (Frameless on Canvas)

    private func leftTokensColumn(totals: TodayMetricsSummary, palette: LunarPalette) -> some View {
        let totalDisplay = totals.requestCount > 0 ? LunarFormatting.compactTokensUppercase(totals.totalTokens) : "—"
        let inOutCaption = totals.requestCount > 0
            ? "IN \(LunarFormatting.compactTokensUppercase(totals.uncachedInputTokens)) · OUT \(LunarFormatting.compactTokensUppercase(totals.outputTokens))"
            : "NO TRAFFIC"
        let cacheHitLabel: String? = totals.requestCount > 0
            ? LunarFormatting.percentString(totals.cacheHitRate * 100.0)
            : nil

        return VStack(alignment: .leading, spacing: 9) {
            Text("TOKENS")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            VStack(alignment: .leading, spacing: 3) {
                Text(totalDisplay)
                    .font(LunarTypography.heroReadout())
                    .foregroundStyle(totals.requestCount > 0 ? palette.accentGold : palette.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Text(inOutCaption)
                    .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.readoutFill)
            )

            VStack(spacing: 7) {
                stageStatRow(
                    label: "Cache Read",
                    value: totals.requestCount > 0 ? LunarFormatting.compactTokensUppercase(totals.cacheReadTokens) : "—",
                    secondary: cacheHitLabel,
                    valueColor: palette.textPrimary,
                    secondaryColor: totals.cacheHitRate > 0 ? palette.accentGoldText : palette.textTertiary,
                    palette: palette
                )

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)

                stageStatRow(
                    label: "Reasoning",
                    value: totals.requestCount > 0 ? LunarFormatting.compactTokensUppercase(totals.reasoningTokens) : "—",
                    valueColor: palette.textPrimary,
                    palette: palette
                )

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)

                stageStatRow(
                    label: "≈ Cost",
                    value: totals.requestCount > 0 ? LunarFormatting.costString(totals.estimatedCostUSD) : "—",
                    valueColor: totals.estimatedCostUSD != nil ? palette.textPrimary : palette.textTertiary,
                    palette: palette
                )
                .help(overviewCostTooltip(for: totals))
            }
            .padding(.top, 1)
        }
        .padding(.top, 6)
    }

    private func overviewCostTooltip(for totals: TodayMetricsSummary) -> String {
        if totals.requestCount == 0 {
            return "Estimated API-equivalent cost in USD."
        }
        if totals.pricedRequestCount == 0 && totals.unpricedRequestCount > 0 {
            return "No built-in pricing matched for \(totals.unpricedRequestCount) tokenized request\(totals.unpricedRequestCount == 1 ? "" : "s")."
        }
        if totals.unpricedRequestCount > 0 {
            let totalTokenized = totals.pricedRequestCount + totals.unpricedRequestCount
            return "Estimated API-equivalent cost (USD). Priced \(totals.pricedRequestCount) of \(totalTokenized) requests (\(totals.unpricedRequestCount) unpriced)."
        }
        return "Estimated API-equivalent cost (USD) across \(totals.pricedRequestCount) priced request\(totals.pricedRequestCount == 1 ? "" : "s")."
    }

    // MARK: - Center Column: Single Focal Hero Card + Pointer + Time Range Switcher

    private func centerHeroStage(palette: LunarPalette) -> some View {
        let activeQuota = viewModel.activeChatGPTQuota
        let headlineEntry = activeQuota?.headlineWindow
        let secondaryEntry = activeQuota?.secondaryDisplayWindow
        let headlineRemaining = headlineEntry?.window.remainingPercent
        let limitReached = headlineEntry?.window.limitReached == true
        let isStreaming = viewModel.statusIconState == .active

        let meterTone = palette.heroMeterTone(
            remainingPercent: headlineRemaining,
            limitReached: limitReached
        )

        let statusText: String = {
            if !viewModel.isRunning {
                return "GATEWAY STOPPED"
            }
            let liveCount = viewModel.inFlightRequests.count
            if liveCount > 0 {
                return "LIVE · \(liveCount) ACTIVE"
            }
            return "GATEWAY READY"
        }()

        let statusDotColor = palette.heroStatusDotColor(
            isRunning: viewModel.isRunning,
            isStreaming: isStreaming
        )

        let accountTitle = activeQuota?.displayName
            ?? activeQuota?.email
            ?? "Codex Unlinked"

        let headlinePillText: String = {
            let label = (headlineEntry?.shortLabel ?? "5h").uppercased()
            let pct = LunarFormatting.percentString(headlineRemaining)
            if let reset = LunarFormatting.resetCountdownString(for: headlineEntry?.window, now: viewModel.panelNow) {
                return "\(label) \(pct) · \(reset)"
            }
            return "\(label) \(pct)"
        }()

        let secondaryPillText: String? = {
            var parts: [String] = []
            if let secondaryEntry {
                let pct = LunarFormatting.percentString(secondaryEntry.window.remainingPercent)
                parts.append("\(secondaryEntry.shortLabel.uppercased()) \(pct)")
                if let reset = LunarFormatting.resetCountdownString(for: secondaryEntry.window, now: viewModel.panelNow) {
                    parts.append(reset)
                }
            }
            if let plan = activeQuota?.planType, !plan.isEmpty {
                parts.append(plan)
            }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }()

        return VStack(spacing: 0) {
            VStack(spacing: 12) {
                // Hero top row: status pill + circular refresh button
                HStack {
                    HStack(spacing: 5) {
                        LunarStatusDot(
                            color: statusDotColor,
                            size: 6,
                            isPulsing: isStreaming
                        )
                        Text(statusText)
                            .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(palette.heroTextPrimary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .circular)
                            .fill(palette.heroFrostedFill)
                    )

                    Spacer()

                    Button {
                        viewModel.refreshChatGPTQuota()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(palette.heroIconInk)
                            .rotationEffect(.degrees(viewModel.isRefreshingQuota ? 360 : 0))
                            .animation(
                                viewModel.isRefreshingQuota
                                    ? .linear(duration: 0.75).repeatForever(autoreverses: false)
                                    : .default,
                                value: viewModel.isRefreshingQuota
                            )
                            .frame(width: 26, height: 26)
                            .background(
                                Circle()
                                    .fill(palette.heroFrostedFill)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isRefreshingQuota)
                    .help("Refresh Codex Quota")
                }

                // Hero center: account title + stacked gold/frosted pills
                VStack(spacing: 7) {
                    if viewModel.chatGPTQuotas.count > 1 {
                        Menu {
                            ForEach(viewModel.chatGPTQuotas) { account in
                                Button {
                                    viewModel.selectChatGPTAccount(account.accountID)
                                } label: {
                                    let pct = LunarFormatting.percentString(account.headlineWindow?.window.remainingPercent)
                                    let mark = account.accountID == activeQuota?.accountID ? "✓ " : ""
                                    Text("\(mark)\(account.displayName) (\(pct))")
                                }
                            }
                        } label: {
                            Text("\(accountTitle) ▾")
                                .font(LunarTypography.heroTitle())
                                .foregroundStyle(palette.inkOnHero)
                                .lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .environment(\.colorScheme, .dark)
                        .fixedSize()
                    } else {
                        Text(accountTitle)
                            .font(LunarTypography.heroTitle())
                            .foregroundStyle(palette.inkOnHero)
                            .lineLimit(1)
                    }

                    // Primary warm gold pill -> strictly mauveDeep ink for contrast
                    Text(headlinePillText)
                        .font(LunarTypography.metricDigit(size: 11, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.heroGoldPillFill)
                        )

                    // Secondary frosted pill
                    if let secondaryPillText {
                        Text(secondaryPillText)
                            .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.heroTextSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.heroSecondaryPillFill)
                            )
                    }
                }

                // Signature golden capsule meter
                LunarCapsuleMeter(
                    fraction: headlineRemaining.map { $0 / 100.0 },
                    leadingSystemImage: "bolt.fill",
                    valueText: LunarFormatting.percentString(headlineRemaining),
                    onHero: true,
                    height: 24,
                    tone: meterTone
                )
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [palette.heroTop, palette.heroBottom],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        palette.heroBorder(isActive: isStreaming),
                        lineWidth: 1
                    )
            )

            // Signature golden rounded triangle pointer
            LunarTrianglePointer()
                .fill(palette.accentGold)
                .frame(width: 22, height: 10)
                .padding(.top, 3)

            // Time-range segmented pill (Today / 7D / 30D)
            timeRangeSwitcher(palette: palette)
                .padding(.top, 5)
        }
    }

    private func timeRangeSwitcher(palette: LunarPalette) -> some View {
        HStack(spacing: 3) {
            ForEach(MetricsTimeRange.allCases) { range in
                let isSelected = viewModel.selectedOverviewRange == range
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        viewModel.setOverviewRange(range)
                    }
                } label: {
                    Text(rangeLabel(range))
                        .font(LunarTypography.metricDigit(size: 11, weight: isSelected ? .bold : .semibold))
                        .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(palette.tabActiveFill)
                                    .shadow(
                                        color: palette.isDark ? .clear : palette.shadowTint,
                                        radius: 2,
                                        y: 1
                                    )
                                    .matchedGeometryEffect(id: "overviewRange", in: rangeNamespace)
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

    // MARK: - Right Column: Speed & Latency (Frameless on Canvas)

    private func rightSpeedColumn(totals: TodayMetricsSummary, palette: LunarPalette) -> some View {
        let speedDisplay: String = {
            guard let tps = totals.streamingAverageTokensPerSecond, tps > 0 else { return "—" }
            return tps >= 100 ? String(format: "%.0f", tps) : String(format: "%.1f", tps)
        }()

        let successRateDisplay: String = {
            guard totals.requestCount > 0 else { return "—" }
            let pct = (Double(totals.successCount) / Double(totals.requestCount)) * 100.0
            return String(format: "%.1f%%", pct)
        }()

        return VStack(alignment: .leading, spacing: 9) {
            Text("SPEED")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            VStack(alignment: .leading, spacing: 3) {
                Text(speedDisplay)
                    .font(LunarTypography.heroReadout())
                    .foregroundStyle(totals.streamingAverageTokensPerSecond != nil ? palette.accentGold : palette.textTertiary)
                    .lineLimit(1)

                Text("AVG OUTPUT TOK/S")
                    .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.readoutFill)
            )
            .help("Mean output speed across streaming generation-window requests (\(totals.streamingSpeedSampleCount) sample\(totals.streamingSpeedSampleCount == 1 ? "" : "s")).")

            VStack(spacing: 7) {
                stageStatRow(
                    label: "Median TTFT",
                    value: LunarFormatting.medianTTFTString(totals.medianTTFTMs),
                    valueColor: palette.textPrimary,
                    palette: palette
                )
                .help("Median (P50) time to first token across streaming requests (\(totals.ttftSampleCount) sample\(totals.ttftSampleCount == 1 ? "" : "s")).")

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)

                stageStatRow(
                    label: "Requests",
                    value: "\(totals.requestCount)",
                    secondary: totals.errorCount > 0 ? "\(totals.errorCount) err" : "\(totals.successCount) ok",
                    valueColor: palette.textPrimary,
                    secondaryColor: totals.errorCount > 0 ? palette.danger : palette.mint,
                    palette: palette
                )

                Rectangle()
                    .fill(palette.hairline)
                    .frame(height: 1)

                stageStatRow(
                    label: "Success",
                    value: successRateDisplay,
                    valueColor: totals.errorCount > 0 ? palette.warning : (totals.requestCount > 0 ? palette.mint : palette.textTertiary),
                    palette: palette
                )
            }
            .padding(.top, 1)
        }
        .padding(.top, 6)
    }

    private func stageStatRow(
        label: String,
        value: String,
        secondary: String? = nil,
        valueColor: Color,
        secondaryColor: Color? = nil,
        palette: LunarPalette
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label)
                .font(LunarTypography.body())
                .foregroundStyle(palette.textSecondary)

            Spacer(minLength: 4)

            if let secondary {
                Text(secondary)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                    .foregroundStyle(secondaryColor ?? palette.textTertiary)
            }

            Text(value)
                .font(LunarTypography.metricDigit(size: 13, weight: .bold))
                .foregroundStyle(valueColor)
        }
    }

    // MARK: - Bottom Breakdown Columns

    private func upstreamBreakdownColumn(
        items: [UpstreamMetricsBreakdown],
        totalRequests: Int,
        palette: LunarPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BY UPSTREAM")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.3)
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                Text("REQ · TOKENS · SPEED")
                    .font(LunarTypography.microBadge())
                    .tracking(0.6)
                    .foregroundStyle(palette.textTertiary)
            }

            LunarSectionFrame {
                if items.isEmpty {
                    emptyBreakdownView(palette: palette)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 6) {
                            ForEach(items) { item in
                                upstreamRow(
                                    item: item,
                                    share: Double(item.requestCount) / Double(totalRequests),
                                    palette: palette
                                )
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func upstreamRow(
        item: UpstreamMetricsBreakdown,
        share: Double,
        palette: LunarPalette
    ) -> some View {
        Button {
            viewModel.openRequestLogs(upstream: item.upstreamType)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(upstreamAccent(item.upstreamType, palette: palette))
                        .frame(width: 7, height: 7)

                    Text(LunarFormatting.upstreamShortLabel(item.upstreamType))
                        .font(LunarTypography.rowTitle())
                        .foregroundStyle(palette.textPrimary)

                    if item.errorCount > 0 {
                        Text("\(item.errorCount) err")
                            .font(LunarTypography.metricDigit(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.danger)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.errorRowFill)
                            )
                    }

                    Spacer(minLength: 4)

                    Text("\(item.requestCount)")
                        .font(LunarTypography.metricDigit(size: 12, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                }

                // Subtle share bar
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule(style: .circular)
                            .fill(palette.meterTrack)
                        Capsule(style: .circular)
                            .fill(upstreamAccent(item.upstreamType, palette: palette))
                            .frame(width: max(6, proxy.size.width * min(1.0, max(0.0, share))))
                    }
                }
                .frame(height: 3.5)

                HStack(spacing: 8) {
                    Text(LunarFormatting.tokenPairString(
                        input: item.inputTokens,
                        output: item.outputTokens,
                        cached: item.cachedTokens > 0 ? item.cachedTokens : nil
                    ))
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)

                    Spacer(minLength: 4)

                    Text(LunarFormatting.averageTTFTString(item.averageTTFTMs))
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textTertiary)

                    Text(LunarFormatting.speedString(item.averageTokensPerSecond))
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.accentGoldText)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.insetFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func modelBreakdownColumn(
        items: [ModelMetricsBreakdown],
        palette: LunarPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("BY MODEL")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.3)
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                Text("REQ · TOKENS · TTFT · TOK/S")
                    .font(LunarTypography.microBadge())
                    .tracking(0.6)
                    .foregroundStyle(palette.textTertiary)
            }

            LunarSectionFrame {
                if items.isEmpty {
                    emptyBreakdownView(palette: palette)
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 5) {
                            ForEach(items) { item in
                                modelRow(item: item, palette: palette)
                            }
                        }
                        .padding(7)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func modelRow(item: ModelMetricsBreakdown, palette: LunarPalette) -> some View {
        Button {
            viewModel.openRequestLogs(upstream: item.upstreamType, model: item.modelName)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.modelName)
                            .font(LunarTypography.rowTitle())
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(LunarFormatting.upstreamShortLabel(item.upstreamType))
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule(style: .circular)
                                    .fill(palette.pillBackground)
                            )
                    }

                    Text(LunarFormatting.tokenPairString(
                        input: item.inputTokens,
                        output: item.outputTokens,
                        cached: item.cachedTokens > 0 ? item.cachedTokens : nil
                    ))
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 6)

                HStack(spacing: 10) {
                    Text("\(item.requestCount)")
                        .font(LunarTypography.metricDigit(size: 11.5, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                        .frame(minWidth: 26, alignment: .trailing)

                    Text(LunarFormatting.averageTTFTString(item.averageTTFTMs))
                        .font(LunarTypography.metricDigit(size: 11, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                        .frame(minWidth: 44, alignment: .trailing)

                    Text(LunarFormatting.speedString(item.averageTokensPerSecond))
                        .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accentGoldText)
                        .frame(minWidth: 66, alignment: .trailing)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.insetFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func emptyBreakdownView(palette: LunarPalette) -> some View {
        VStack(spacing: 6) {
            Spacer()
            Text("No requests in \(rangeLabel(viewModel.selectedOverviewRange))")
                .font(LunarTypography.body())
                .foregroundStyle(palette.textTertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func rangeLabel(_ range: MetricsTimeRange) -> String {
        switch range {
        case .today:
            return "Today"
        case .last7Days:
            return "7D"
        case .last30Days:
            return "30D"
        }
    }

    private func upstreamAccent(_ upstream: UpstreamType, palette: LunarPalette) -> Color {
        palette.upstreamAccent(for: upstream)
    }
}
