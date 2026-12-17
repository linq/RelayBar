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

    // MARK: - Left Column: Tokens & Request Volume (Frameless on Canvas)

    private func leftTokensColumn(totals: TodayMetricsSummary, palette: LunarPalette) -> some View {
        let totalTokens = totals.inputTokens + totals.outputTokens
        let totalDisplay = totals.requestCount > 0 ? LunarFormatting.compactTokens(totalTokens) : "—"
        let inOutCaption = totals.requestCount > 0
            ? "IN \(LunarFormatting.compactTokens(totals.inputTokens)) · OUT \(LunarFormatting.compactTokens(totals.outputTokens))"
            : "NO TRAFFIC"

        return VStack(alignment: .leading, spacing: 10) {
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
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.readoutFill)
            )

            VStack(spacing: 8) {
                stageStatRow(
                    label: "Cached",
                    value: totals.requestCount > 0 ? LunarFormatting.compactTokens(totals.cachedTokens) : "—",
                    valueColor: palette.textPrimary,
                    palette: palette
                )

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
            }
            .padding(.top, 2)
        }
        .padding(.top, 8)
    }

    // MARK: - Center Column: Single Focal Hero Card + Pointer + Time Range Switcher

    private func centerHeroStage(palette: LunarPalette) -> some View {
        let activeQuota = viewModel.activeChatGPTQuota
        let primaryWindow = activeQuota?.primaryWindow
        let secondaryWindow = activeQuota?.secondaryWindow
        let remaining5h = primaryWindow?.remainingPercent
        let limitReached = primaryWindow?.limitReached == true
        let isStreaming = viewModel.statusIconState == .active

        let meterFillColors: [Color] = {
            if limitReached || (remaining5h ?? 100) <= 0.5 {
                return [palette.danger, LunarColors.coralRed]
            }
            if let remaining5h, remaining5h < 20 {
                return [LunarColors.sunYellow, LunarColors.coralRed]
            }
            return [LunarColors.lunarYellow, LunarColors.sunYellow]
        }()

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

        let statusDotColor: Color = {
            if !viewModel.isRunning { return LunarColors.coralRed }
            return isStreaming ? LunarColors.lunarYellow : LunarColors.mintGreen
        }()

        let accountTitle = activeQuota?.displayName
            ?? activeQuota?.email
            ?? "ChatGPT Unlinked"

        let fiveHourPillText: String = {
            let pct = LunarFormatting.percentString(remaining5h)
            if let reset = LunarFormatting.resetCountdownString(for: primaryWindow, now: viewModel.panelNow) {
                return "5H \(pct) · \(reset)"
            }
            return "5H \(pct)"
        }()

        let sevenDayPillText: String = {
            let pct = LunarFormatting.percentString(secondaryWindow?.remainingPercent)
            var parts = ["7D \(pct)"]
            if let reset = LunarFormatting.resetCountdownString(for: secondaryWindow, now: viewModel.panelNow) {
                parts.append(reset)
            }
            if let plan = activeQuota?.planType, !plan.isEmpty {
                parts.append(plan)
            }
            return parts.joined(separator: " · ")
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
                            .foregroundStyle(Color.white.opacity(0.92))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .circular)
                            .fill(Color.white.opacity(0.14))
                    )

                    Spacer()

                    Button {
                        viewModel.refreshChatGPTQuota()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.88))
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
                                    .fill(Color.white.opacity(0.14))
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isRefreshingQuota)
                    .help("Refresh ChatGPT Quota")
                }

                // Hero center: account title + stacked gold/frosted pills
                VStack(spacing: 7) {
                    if viewModel.chatGPTQuotas.count > 1 {
                        Menu {
                            ForEach(viewModel.chatGPTQuotas) { account in
                                Button {
                                    viewModel.selectChatGPTAccount(account.accountID)
                                } label: {
                                    let pct = LunarFormatting.percentString(account.fiveHourRemainingPercent)
                                    let mark = account.accountID == activeQuota?.accountID ? "✓ " : ""
                                    Text("\(mark)\(account.displayName) (\(pct))")
                                }
                            }
                        } label: {
                            Text("\(accountTitle) ▾")
                                .font(LunarTypography.heroTitle())
                                .foregroundStyle(Color.white)
                                .lineLimit(1)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .environment(\.colorScheme, .dark)
                        .fixedSize()
                    } else {
                        Text(accountTitle)
                            .font(LunarTypography.heroTitle())
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                    }

                    // Primary warm gold pill -> strictly mauveDeep ink for contrast
                    Text(fiveHourPillText)
                        .font(LunarTypography.metricDigit(size: 11, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .circular)
                                .fill(LunarColors.lunarYellow)
                        )

                    // Secondary frosted pill
                    Text(sevenDayPillText)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .circular)
                                .fill(Color.white.opacity(0.13))
                        )
                }

                // Signature golden capsule meter
                LunarCapsuleMeter(
                    fraction: remaining5h.map { $0 / 100.0 },
                    leadingSystemImage: "bolt.fill",
                    valueText: LunarFormatting.percentString(remaining5h),
                    onHero: true,
                    height: 24,
                    fillColors: meterFillColors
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
                        isStreaming
                            ? LunarColors.lunarYellow.opacity(0.55)
                            : Color.white.opacity(0.12),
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
            guard let tps = totals.averageTokensPerSecond, tps > 0 else { return "—" }
            return tps >= 100 ? String(format: "%.0f", tps) : String(format: "%.1f", tps)
        }()

        let successRateDisplay: String = {
            guard totals.requestCount > 0 else { return "—" }
            let pct = (Double(totals.successCount) / Double(totals.requestCount)) * 100.0
            return String(format: "%.1f%%", pct)
        }()

        return VStack(alignment: .leading, spacing: 10) {
            Text("SPEED")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            VStack(alignment: .leading, spacing: 3) {
                Text(speedDisplay)
                    .font(LunarTypography.heroReadout())
                    .foregroundStyle(totals.averageTokensPerSecond != nil ? palette.accentGold : palette.textTertiary)
                    .lineLimit(1)

                Text("AVG TOK/S")
                    .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.readoutFill)
            )

            VStack(spacing: 8) {
                stageStatRow(
                    label: "Avg TTFT",
                    value: LunarFormatting.averageTTFTString(totals.averageTTFTMs),
                    valueColor: palette.textPrimary,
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
            .padding(.top, 2)
        }
        .padding(.top, 8)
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
        switch upstream {
        case .chatGPT:
            return palette.accentGold
        case .bailian:
            return palette.mint
        case .openAI:
            return palette.isDark ? Color.white.opacity(0.74) : LunarColors.mauve
        }
    }
}
