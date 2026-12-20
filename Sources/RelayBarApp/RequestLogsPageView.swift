import RelayCore
import SwiftUI

struct RequestLogsPageView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var viewModel: AppViewModel

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)

        VStack(spacing: 0) {
            filterBar(palette: palette)

            Rectangle()
                .fill(palette.hairline)
                .frame(height: 1)
                .padding(.vertical, 11)

            HStack(alignment: .top, spacing: 18) {
                requestListColumn(palette: palette)
                    .frame(width: 432)

                Rectangle()
                    .fill(palette.hairline)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)

                detailInspectorColumn(palette: palette)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: - Top Slim Filter Strip

    private func filterBar(palette: LunarPalette) -> some View {
        let modelBinding = Binding<String>(
            get: { viewModel.logFilter.modelQuery ?? "" },
            set: { newValue in
                viewModel.updateLogFilter { filter in
                    filter.modelQuery = newValue.isEmpty ? nil : newValue
                }
            }
        )

        return HStack(spacing: 6) {
            // Upstream filter pills
            HStack(spacing: 2) {
                filterPill(
                    title: "All",
                    isSelected: viewModel.logFilter.upstreamType == nil,
                    palette: palette
                ) {
                    viewModel.updateLogFilter { $0.upstreamType = nil }
                }

                ForEach([UpstreamType.chatGPT, .openAI, .bailian], id: \.self) { upstream in
                    filterPill(
                        title: LunarFormatting.upstreamShortLabel(upstream),
                        isSelected: viewModel.logFilter.upstreamType == upstream,
                        palette: palette
                    ) {
                        viewModel.updateLogFilter { $0.upstreamType = upstream }
                    }
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.tabTrackFill)
            )
            .fixedSize(horizontal: true, vertical: false)

            // Status filter pills
            HStack(spacing: 2) {
                ForEach(RequestStatusFilter.allCases) { status in
                    filterPill(
                        title: statusFilterTitle(status),
                        isSelected: viewModel.logFilter.status == status,
                        palette: palette
                    ) {
                        viewModel.updateLogFilter { $0.status = status }
                    }
                }
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.tabTrackFill)
            )
            .fixedSize(horizontal: true, vertical: false)

            // Time range menu pill
            Menu {
                ForEach(RequestLogTimeRange.allCases) { range in
                    Button {
                        viewModel.updateLogFilter { $0.timeRange = range }
                    } label: {
                        let mark = viewModel.logFilter.timeRange == range ? "✓ " : ""
                        Text("\(mark)\(timeRangeTitle(range))")
                    }
                }
            } label: {
                Text("\(timeRangeTitle(viewModel.logFilter.timeRange)) ▾")
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.pillBackground)
            )

            // Model search + quick-pick menu
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)

                TextField("Model", text: modelBinding)
                    .textFieldStyle(.plain)
                    .font(LunarTypography.body())
                    .foregroundStyle(palette.textPrimary)
                    .frame(minWidth: 56, maxWidth: .infinity)

                if !(viewModel.logFilter.modelQuery ?? "").isEmpty {
                    Button {
                        viewModel.updateLogFilter { $0.modelQuery = nil }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .buttonStyle(.plain)
                } else if !viewModel.logQueryResult.availableModels.isEmpty {
                    Menu {
                        Button("All Models") {
                            viewModel.updateLogFilter { $0.modelQuery = nil }
                        }
                        Divider()
                        ForEach(viewModel.logQueryResult.availableModels, id: \.self) { model in
                            Button(model) {
                                viewModel.updateLogFilter { $0.modelQuery = model }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.insetFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )

            if viewModel.hasActiveLogFilters {
                Button {
                    viewModel.resetLogFilters()
                } label: {
                    Text("Reset")
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .bold))
                        .foregroundStyle(palette.inkOnFilledAccent)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.coral)
                        )
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            Text("\(viewModel.logQueryResult.totalCount)")
                .font(LunarTypography.metricDigit(size: 10.5, weight: .bold))
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    Capsule(style: .circular)
                        .fill(palette.insetFill)
                )
                .fixedSize()

            Button {
                viewModel.refreshRequestLogs()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(LunarVibrancyIconButtonStyle())
            .help("Refresh Request Logs")
        }
    }

    private func filterPill(
        title: String,
        isSelected: Bool,
        palette: LunarPalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(LunarTypography.metricDigit(size: 10.5, weight: isSelected ? .bold : .medium))
                .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 7)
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
                    }
                }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Left Column: Request List

    private func requestListColumn(palette: LunarPalette) -> some View {
        let records = viewModel.logQueryResult.records
        let selectedID = viewModel.selectedLogRecord?.id

        return LunarSectionFrame {
            if records.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "tray")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                    Text(viewModel.hasActiveLogFilters ? "No matching requests" : "No recorded requests")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textSecondary)
                    if viewModel.hasActiveLogFilters {
                        Button("Reset Filters") {
                            viewModel.resetLogFilters()
                        }
                        .buttonStyle(LunarPillButtonStyle(tone: .gold))
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 6) {
                            ForEach(records) { record in
                                requestRow(
                                    record: record,
                                    isSelected: record.id == selectedID,
                                    palette: palette
                                )
                                .id(record.id)
                            }
                        }
                        .padding(8)
                    }
                    .onAppear {
                        scrollToPendingRecordIfPresent(proxy: proxy, records: records)
                    }
                    .onChange(of: viewModel.scrollToLogRequestToken) { _, _ in
                        scrollToPendingRecordIfPresent(proxy: proxy, records: viewModel.logQueryResult.records)
                    }
                    .onChange(of: viewModel.logQueryResult.records.map(\.id)) { _, _ in
                        scrollToPendingRecordIfPresent(proxy: proxy, records: viewModel.logQueryResult.records)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func scrollToPendingRecordIfPresent(
        proxy: ScrollViewProxy,
        records: [RequestMetricRecord]
    ) {
        guard let targetID = viewModel.scrollToLogRecordID,
              records.contains(where: { $0.id == targetID })
        else {
            return
        }
        withAnimation(.easeOut(duration: 0.2)) {
            proxy.scrollTo(targetID, anchor: .center)
        }
        viewModel.scrollToLogRecordID = nil
    }

    private func requestRow(
        record: RequestMetricRecord,
        isSelected: Bool,
        palette: LunarPalette
    ) -> some View {
        let isError = !record.isSuccess
        let statusText = record.statusCode.map(String.init) ?? "ERR"
        let displayModel = record.requestedModel ?? record.mappedModel ?? "unknown"
        let hasAlias = record.mappedModel != nil
            && record.requestedModel != nil
            && record.mappedModel != record.requestedModel

        let rowFill: Color = {
            if isSelected {
                return isError ? palette.errorRowFill : palette.selectedRowFill
            }
            return isError ? palette.errorRowFill : palette.insetFill
        }()

        let rowBorder: Color? = {
            if isSelected {
                return isError ? palette.danger.opacity(0.55) : palette.selectedRowBorder
            }
            return isError ? palette.errorRowBorder : nil
        }()

        return Button {
            viewModel.selectedLogRecordID = record.id
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(statusText)
                        .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                        .foregroundStyle(isError ? palette.danger : palette.mint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .circular)
                                .fill((isError ? palette.danger : palette.mint).opacity(palette.isDark ? 0.18 : 0.12))
                        )

                    Text(displayModel)
                        .font(LunarTypography.rowTitle())
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if hasAlias {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(palette.accentGoldText)
                    }

                    Spacer(minLength: 4)

                    Text(LunarFormatting.shortTimeString(record.createdAt))
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textTertiary)
                }

                HStack(spacing: 6) {
                    Text(LunarFormatting.upstreamShortLabel(record.upstreamType))
                        .font(LunarTypography.microBadge())
                        .foregroundStyle(palette.textSecondary)

                    if record.transport == .websocket {
                        Text("WS")
                            .font(LunarTypography.metricDigit(size: 9, weight: .heavy))
                            .foregroundStyle(palette.inkOnGold)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule(style: .circular)
                                    .fill(LunarColors.lunarYellow)
                            )
                    } else if !record.isStreaming {
                        Text("SYNC")
                            .font(LunarTypography.microBadge())
                            .foregroundStyle(palette.textTertiary)
                    }

                    Spacer(minLength: 4)

                    Text(LunarFormatting.tokenPairString(
                        input: record.inputTokens,
                        output: record.outputTokens,
                        cached: record.cachedTokens,
                        cacheCreation: record.cacheCreationTokens,
                        cacheRead: record.cacheReadTokens
                    ))
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)

                    Text("·")
                        .foregroundStyle(palette.textTertiary)

                    Text(LunarFormatting.ttftString(record.ttftMs, isStreaming: record.isStreaming))
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)

                    Text("·")
                        .foregroundStyle(palette.textTertiary)

                    Text(LunarFormatting.speedString(record.tokensPerSecond))
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .semibold))
                        .foregroundStyle(record.tokensPerSecond != nil ? palette.accentGoldText : palette.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(rowFill)
            )
            .overlay {
                if let rowBorder {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(rowBorder, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Column: Selected Record Inspector (Frameless on Canvas)

    private func detailInspectorColumn(palette: LunarPalette) -> some View {
        Group {
            if let record = viewModel.selectedLogRecord {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        inspectorHeader(record: record, palette: palette)

                        if let errorSummary = record.errorSummary, !errorSummary.isEmpty {
                            inspectorErrorSection(summary: errorSummary, palette: palette)
                        }

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        inspectorTimingSection(record: record, palette: palette)

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        inspectorTokensSection(record: record, palette: palette)

                        Rectangle().fill(palette.hairline).frame(height: 1)

                        inspectorRoutingSection(record: record, palette: palette)
                    }
                    .padding(.vertical, 2)
                }
            } else {
                VStack(spacing: 6) {
                    Spacer()
                    Text("Select a request to inspect")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textTertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func inspectorHeader(record: RequestMetricRecord, palette: LunarPalette) -> some View {
        let isError = !record.isSuccess
        let statusLabel = record.statusCode.map { "\($0) \(isError ? "ERROR" : "OK")" } ?? "ERROR"
        let requested = record.requestedModel ?? record.mappedModel ?? "unknown"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(statusLabel)
                    .font(LunarTypography.metricDigit(size: 10.5, weight: .heavy))
                    .foregroundStyle(palette.inkOnFilledAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .circular)
                            .fill(isError ? palette.danger : palette.mint)
                    )

                if record.transport == .websocket {
                    Text("WebSocket")
                        .font(LunarTypography.metricDigit(size: 10, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .circular)
                                .fill(LunarColors.lunarYellow)
                        )
                } else {
                    Text(LunarFormatting.transportDisplayName(record.transport, isStreaming: record.isStreaming))
                        .font(LunarTypography.metricDigit(size: 10, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.pillBackground)
                        )
                }

                Spacer()
            }

            Text(requested)
                .font(LunarTypography.sectionTitle())
                .foregroundStyle(palette.textPrimary)
                .textSelection(.enabled)
                .lineLimit(2)

            if let mapped = record.mappedModel, mapped != requested {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.accentGoldText)
                    Text(mapped)
                        .font(LunarTypography.metricDigit(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.accentGoldText)
                        .textSelection(.enabled)
                }
            }

            Text(LunarFormatting.fullTimestampString(record.createdAt))
                .font(LunarTypography.metricDigit(size: 10.5, weight: .medium))
                .foregroundStyle(palette.textTertiary)
        }
    }

    private func inspectorTimingSection(record: RequestMetricRecord, palette: LunarPalette) -> some View {
        let totalMs = max(0, record.durationMs)
        let ttftMs = record.isStreaming ? record.ttftMs : nil
        let genMs: Double? = {
            guard let ttftMs, totalMs >= ttftMs else { return nil }
            return max(0, totalMs - ttftMs)
        }()
        let ttftShare: Double = {
            guard let ttftMs, totalMs > 0 else { return 0 }
            return min(0.95, max(0.05, ttftMs / totalMs))
        }()

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("TIMING")
                    .font(LunarTypography.eyebrow())
                    .tracking(1.3)
                    .foregroundStyle(palette.textTertiary)

                Spacer()

                if let basisLabel = LunarFormatting.tpsBasisLabel(record.tokensPerSecondBasis) {
                    Text(basisLabel)
                        .font(LunarTypography.microBadge())
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.insetFill)
                        )
                }
            }

            // Proportional timing breakdown bar (TTFT + Generation)
            GeometryReader { proxy in
                let width = proxy.size.width
                if ttftMs != nil, totalMs > 0 {
                    let ttftW = max(8, width * ttftShare)
                    let genW = max(8, width - ttftW - 2)
                    HStack(spacing: 2) {
                        Capsule(style: .circular)
                            .fill(palette.accentGold)
                            .frame(width: ttftW)
                        Capsule(style: .circular)
                            .fill(palette.mint)
                            .frame(width: genW)
                    }
                } else {
                    Capsule(style: .circular)
                        .fill(record.isSuccess ? palette.mint.opacity(0.8) : palette.danger.opacity(0.8))
                }
            }
            .frame(height: 6)

            HStack(spacing: 8) {
                timingTile(
                    label: "TTFT",
                    value: LunarFormatting.ttftString(record.ttftMs, isStreaming: record.isStreaming),
                    accent: ttftMs != nil ? palette.accentGoldText : palette.textTertiary,
                    palette: palette
                )

                timingTile(
                    label: genMs != nil ? "GEN" : "TOTAL",
                    value: LunarFormatting.durationString(genMs ?? totalMs),
                    accent: palette.textPrimary,
                    palette: palette
                )

                timingTile(
                    label: "SPEED",
                    value: {
                        guard let tps = record.tokensPerSecond, tps > 0 else { return "—" }
                        return tps >= 100 ? String(format: "%.0f/s", tps) : String(format: "%.1f/s", tps)
                    }(),
                    accent: record.tokensPerSecond != nil ? palette.accentGoldText : palette.textTertiary,
                    palette: palette
                )
            }

            if genMs != nil {
                inspectorKeyValueRow(
                    key: "Total Duration",
                    value: LunarFormatting.durationString(totalMs),
                    palette: palette
                )
            }
        }
    }

    private func timingTile(
        label: String,
        value: String,
        accent: Color,
        palette: LunarPalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(LunarTypography.microBadge())
                .tracking(0.8)
                .foregroundStyle(palette.textTertiary)
            Text(value)
                .font(LunarTypography.metricDigit(size: 13.5, weight: .bold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.readoutFill)
        )
    }

    private func inspectorTokensSection(record: RequestMetricRecord, palette: LunarPalette) -> some View {
        let hasCacheSplit = record.cacheReadTokens != nil || record.cacheCreationTokens != nil
        let effectiveCached = LunarFormatting.effectiveCachedTokens(
            cached: record.cachedTokens,
            cacheCreation: record.cacheCreationTokens,
            cacheRead: record.cacheReadTokens
        )
        let cacheHitRate = record.normalizedUsage.cacheHitRate
        let cacheHitDisplay = cacheHitRate.map { LunarFormatting.percentString($0 * 100.0) } ?? "—"

        return VStack(alignment: .leading, spacing: 6) {
            Text("TOKENS")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            inspectorKeyValueRow(
                key: "Input",
                value: record.inputTokens.map(formattedInteger) ?? "—",
                palette: palette
            )
            inspectorKeyValueRow(
                key: "Output",
                value: record.outputTokens.map(formattedInteger) ?? "—",
                palette: palette
            )
            if let reasoning = record.reasoningTokens, reasoning > 0 {
                inspectorKeyValueRow(
                    key: "Reasoning",
                    value: formattedInteger(reasoning),
                    palette: palette
                )
            }
            if hasCacheSplit {
                inspectorKeyValueRow(
                    key: "Cache Read",
                    value: record.cacheReadTokens.map(formattedInteger) ?? "—",
                    palette: palette
                )
                if let creation = record.cacheCreationTokens, creation > 0 {
                    inspectorKeyValueRow(
                        key: "Cache Write",
                        value: formattedInteger(creation),
                        palette: palette
                    )
                }
            } else {
                inspectorKeyValueRow(
                    key: "Cached",
                    value: record.cachedTokens != nil ? formattedInteger(effectiveCached) : "—",
                    palette: palette
                )
            }
            inspectorKeyValueRow(
                key: "Cache Hit",
                value: cacheHitDisplay,
                valueColor: (cacheHitRate ?? 0) > 0 ? palette.accentGoldText : nil,
                palette: palette
            )
        }
    }

    private func inspectorRoutingSection(record: RequestMetricRecord, palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ROUTING")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.textTertiary)

            inspectorKeyValueRow(
                key: "Upstream",
                value: LunarFormatting.upstreamShortLabel(record.upstreamType),
                palette: palette
            )
            inspectorKeyValueRow(
                key: "Account",
                value: record.accountID,
                monospaced: true,
                palette: palette
            )
            inspectorKeyValueRow(
                key: "Route",
                value: record.route,
                monospaced: true,
                palette: palette
            )
            inspectorKeyValueRow(
                key: "Protocol",
                value: LunarFormatting.protocolDisplayName(record.protocolKind),
                palette: palette
            )
            if let overrideSummary = record.parameterOverrideSummary, !overrideSummary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Overrides")
                        .font(LunarTypography.body())
                        .foregroundStyle(palette.textSecondary)

                    Text(overrideSummary)
                        .font(LunarTypography.metricDigit(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accentGoldText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.readoutFill)
                        )
                }
                .padding(.top, 2)
            }
        }
    }

    private func inspectorErrorSection(summary: String, palette: LunarPalette) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ERROR SUMMARY")
                .font(LunarTypography.eyebrow())
                .tracking(1.3)
                .foregroundStyle(palette.danger)

            Text(summary)
                .font(LunarTypography.metricDigit(size: 11, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.errorRowFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.errorRowBorder, lineWidth: 1)
                )
        }
    }

    private func inspectorKeyValueRow(
        key: String,
        value: String,
        monospaced: Bool = true,
        valueColor: Color? = nil,
        palette: LunarPalette
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(key)
                .font(LunarTypography.body())
                .foregroundStyle(palette.textSecondary)

            Spacer(minLength: 8)

            Text(value)
                .font(monospaced ? LunarTypography.metricDigit(size: 11.5, weight: .semibold) : LunarTypography.rowTitle())
                .foregroundStyle(value == "—" ? palette.textTertiary : (valueColor ?? palette.textPrimary))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func formattedInteger(_ value: Int) -> String {
        Self.intFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static let intFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()

    private func statusFilterTitle(_ status: RequestStatusFilter) -> String {
        switch status {
        case .all:
            return "All"
        case .success:
            return "OK"
        case .error:
            return "Err"
        }
    }

    private func timeRangeTitle(_ range: RequestLogTimeRange) -> String {
        switch range {
        case .today:
            return "Today"
        case .last7Days:
            return "7D"
        case .last30Days:
            return "30D"
        case .all:
            return "All Time"
        }
    }
}
