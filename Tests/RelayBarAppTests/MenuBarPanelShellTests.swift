import AppKit
import RelayCore
import SwiftUI
import Testing

@testable import RelayBarApp

@Suite("MenuBarPanelShell Tests")
@MainActor
struct MenuBarPanelShellTests {
    @Test("Status bar icon is a monochrome template image with transparent corners and distinct states")
    func statusBarIconIsMonochromeTemplateWithDistinctStates() throws {
        _ = NSApplication.shared
        let states: [StatusBarIconState] = [.offline, .ready, .active]
        var inkCounts: [StatusBarIconState: Int] = [:]

        for state in states {
            let image = StatusBarIconRenderer.renderImage(for: state)
            #expect(image.isTemplate)
            #expect(abs(image.size.width - 20) <= 0.5)
            #expect(abs(image.size.height - 18) <= 0.5)

            let bitmap = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: 40,
                    pixelsHigh: 36,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            image.draw(in: NSRect(x: 0, y: 0, width: 40, height: 36))
            NSGraphicsContext.restoreGraphicsState()

            let corner = try #require(bitmap.colorAt(x: 1, y: 1))
            #expect(corner.alphaComponent < 0.05)

            var ink = 0
            for y in 0..<36 {
                for x in 0..<40 {
                    if let px = bitmap.colorAt(x: x, y: y), px.alphaComponent > 0.2 {
                        ink += 1
                    }
                }
            }
            #expect(ink > 20)
            inkCounts[state] = ink
        }

        let offlineInk = try #require(inkCounts[.offline])
        let activeInk = try #require(inkCounts[.active])
        #expect(offlineInk < activeInk)
    }

    @Test("Floating menu bar panel uses borderless underWindowBackground vibrancy and outer cutout shadow")
    func floatingPanelUsesBorderlessNativeVibrancyAndCutoutShadow() throws {
        _ = NSApplication.shared
        let options = AppLaunchOptions(
            appearanceOverride: nil,
            openPanelOnLaunch: false,
            openWindowOnLaunch: false,
            useDemoData: true,
            demoFiveHourQuota: 82,
            demoGatewayState: .active,
            exportIconSheetPath: nil,
            exportSnapshotsDirectory: nil
        )
        let viewModel = AppViewModel(options: options)
        let controller = VibrancyPanelController(
            viewModel: viewModel,
            onOpenMainWindow: { _ in },
            onQuit: {}
        )

        let panel = controller.ensurePanel()
        defer { panel.orderOut(nil) }

        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.isOpaque)
        #expect(panel.backgroundColor == .clear)
        #expect(!panel.hasShadow)

        let unconstrained = NSRect(x: 100, y: 1400, width: panel.frame.width, height: panel.frame.height)
        #expect(panel.constrainFrameRect(unconstrained, to: NSScreen.main) == unconstrained)

        let container = try #require(panel.contentView as? LunarFloatingVibrancyContainerView)
        #expect(abs(container.cardRect.size.width - LunarVibrancyMetrics.panelWidth) <= 0.5)
        #expect(container.shadowView.cutoutMaskLayer.fillRule == .evenOdd)
        #expect(container.shadowView.shadowLayer.shadowPath != nil)
        #expect(container.shadowView.shadowLayer.path != nil)

        #expect(container.hitTest(NSPoint(x: 4, y: 4)) == nil)
        #expect(container.hitTest(NSPoint(x: container.cardRect.midX, y: container.cardRect.midY)) != nil)

        let effect = container.effectView
        #expect(effect.material == .underWindowBackground)
        #expect(effect.blendingMode == .behindWindow)
        #expect(effect.state == .active)
        let mask = try #require(effect.maskImage)
        #expect(mask.resizingMode == .stretch)

        let hosting = try #require(effect.subviews.first { $0.className.contains("NSHostingView") })
        #expect(hosting.translatesAutoresizingMaskIntoConstraints)

        // Verify adaptive shadow opacity in Dark and Light appearances
        panel.appearance = NSAppearance(named: .darkAqua)
        container.shadowView.viewDidChangeEffectiveAppearance()
        #expect(abs(container.shadowView.shadowLayer.shadowOpacity - 0.48) <= 0.01)

        panel.appearance = NSAppearance(named: .aqua)
        container.shadowView.viewDidChangeEffectiveAppearance()
        #expect(abs(container.shadowView.shadowLayer.shadowOpacity - 0.22) <= 0.01)

        // Automated cutout-shadow pixel check: interior alpha == 0, outer shadow below card > 5
        let hostLayer = try #require(container.shadowView.layer)
        let w = Int(panel.frame.size.width)
        let h = Int(panel.frame.size.height)
        let bitmap = try #require(
            CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        hostLayer.render(in: bitmap)
        let pixels = try #require(bitmap.data?.assumingMemoryBound(to: UInt8.self))
        func alpha(at x: Int, y: Int) -> UInt8 {
            pixels[((h - 1 - y) * w + x) * 4 + 3]
        }

        #expect(alpha(at: Int(container.cardRect.midX), y: Int(container.cardRect.midY)) == 0)
        #expect(alpha(at: Int(container.cardRect.midX), y: Int(container.cardRect.minY) - 4) > 5)
    }

    @Test("LunarFormatting formats uppercase compact tokens, USD cost, median TTFT, and compact speed")
    func lunarFormattingUsageStatsHelpers() {
        #expect(LunarFormatting.compactTokensUppercase(0) == "0")
        #expect(LunarFormatting.compactTokensUppercase(950) == "950")
        #expect(LunarFormatting.compactTokensUppercase(1_500) == "1.5K")
        #expect(LunarFormatting.compactTokensUppercase(46_200) == "46K")
        #expect(LunarFormatting.compactTokensUppercase(151_400) == "151K")
        #expect(LunarFormatting.compactTokensUppercase(999_600) == "1M")
        #expect(LunarFormatting.compactTokensUppercase(1_500_000) == "1.5M")
        #expect(LunarFormatting.compactTokensUppercase(130_000_000) == "130M")
        #expect(LunarFormatting.compactTokensUppercase(1_300_000_000) == "1.3B")

        #expect(LunarFormatting.costString(nil) == "—")
        #expect(LunarFormatting.costString(0.0) == "$0.00")
        #expect(LunarFormatting.costString(0.004) == "<$0.01")
        #expect(LunarFormatting.costString(70.61) == "$70.61")
        #expect(LunarFormatting.costString(1250.4) == "$1250")

        #expect(LunarFormatting.medianTTFTString(nil) == "—")
        #expect(LunarFormatting.medianTTFTString(410) == "410ms")
        #expect(LunarFormatting.medianTTFTString(3000) == "3.0s")

        #expect(LunarFormatting.compactSpeedString(nil) == "—")
        #expect(LunarFormatting.compactSpeedString(38.2) == "38 tok/s")
        #expect(LunarFormatting.compactSpeedString(6.4) == "6.4 tok/s")
    }

    @Test("LunarFormatting formats quota reset schedules across same-day, weekday, 7d+, soon, and fallback windows")
    func lunarFormattingResetScheduleHelpers() throws {
        let timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int = 0) throws -> Date {
            let components = DateComponents(
                calendar: calendar,
                timeZone: timeZone,
                year: year,
                month: month,
                day: day,
                hour: hour,
                minute: minute,
                second: second
            )
            return try #require(calendar.date(from: components))
        }

        // Wednesday 2026-12-23 10:51:00 +0800
        let now = try makeDate(year: 2026, month: 12, day: 23, hour: 10, minute: 51)

        // Same day (+2h 14m)
        let sameDayWindow = ChatGPTQuotaWindow(
            remainingPercent: 82,
            windowMinutes: 300,
            resetAt: now.addingTimeInterval(2 * 3600 + 14 * 60)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: sameDayWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets 13:05 · in 2h 14m"
        )

        // Crosses midnight into next day (Thu)
        let lateNightNow = try makeDate(year: 2026, month: 12, day: 23, hour: 23, minute: 0)
        let nextDayWindow = ChatGPTQuotaWindow(
            remainingPercent: 45,
            windowMinutes: 300,
            resetAt: lateNightNow.addingTimeInterval(2 * 3600 + 14 * 60)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: nextDayWindow,
                now: lateNightNow,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets Thu 01:14 · in 2h 14m"
        )

        // Exact 4 days later (Sun 07:29)
        let morningNow = try makeDate(year: 2026, month: 12, day: 23, hour: 7, minute: 29)
        let fourDaysWindow = ChatGPTQuotaWindow(
            remainingPercent: 80,
            windowMinutes: 10080,
            resetAt: morningNow.addingTimeInterval(4 * 86_400)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: fourDaysWindow,
                now: morningNow,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets Sun 07:29 · in 4d"
        )

        // 4d 6h later (Sun 16:51)
        let fourDaysSixHoursWindow = ChatGPTQuotaWindow(
            remainingPercent: 64,
            windowMinutes: 10080,
            resetAt: now.addingTimeInterval(4 * 86_400 + 6 * 3600)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: fourDaysSixHoursWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets Sun 16:51 · in 4d 6h"
        )

        // 7 calendar days later -> uses month + day instead of repeating today's weekday
        let sevenDaysLater = try makeDate(year: 2026, month: 12, day: 30, hour: 7, minute: 29)
        let nextWeekWindow = ChatGPTQuotaWindow(
            remainingPercent: 95,
            windowMinutes: 10080,
            resetAt: sevenDaysLater
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: nextWeekWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets Dec 30 07:29 · in 6d 20h"
        )

        // <= 30s or already past -> "Resets soon"
        let soonWindow = ChatGPTQuotaWindow(
            remainingPercent: 0,
            windowMinutes: 300,
            resetAt: now.addingTimeInterval(20)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: soonWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets soon"
        )

        let pastWindow = ChatGPTQuotaWindow(
            remainingPercent: 0,
            windowMinutes: 300,
            resetAt: now.addingTimeInterval(-120)
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: pastWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets soon"
        )

        // Fallback to resetAfterSeconds when resetAt is nil
        let relativeOnlyWindow = ChatGPTQuotaWindow(
            remainingPercent: 50,
            windowMinutes: 300,
            resetAt: nil,
            resetAfterSeconds: 3600
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: relativeOnlyWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == "Resets 11:51 · in 1h"
        )

        // Missing reset metadata returns nil
        let noResetWindow = ChatGPTQuotaWindow(remainingPercent: 50, windowMinutes: 300)
        #expect(
            LunarFormatting.resetScheduleString(
                for: noResetWindow,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == nil
        )
        #expect(
            LunarFormatting.resetScheduleString(
                for: nil,
                now: now,
                calendar: calendar,
                timeZone: timeZone
            ) == nil
        )
    }

    @Test("AppViewModel filters menu bar panel today stats and recent requests by provider")
    func panelStatsFilterByProvider() {
        let options = AppLaunchOptions(
            useDemoData: true,
            demoFiveHourQuota: 82,
            demoGatewayState: .active
        )
        let viewModel = AppViewModel(options: options)

        #expect(viewModel.selectedPanelStatsUpstream == .chatGPT)
        #expect(viewModel.panelTodaySummary.requestCount == 14)
        #expect(viewModel.recentRequestsForPanel.allSatisfy { $0.upstreamType == .chatGPT })

        viewModel.selectedPanelStatsUpstream = nil
        #expect(viewModel.panelTodaySummary.requestCount == 28)
        #expect(viewModel.recentRequestsForPanel.count == 3)

        viewModel.selectedPanelStatsUpstream = .bailian
        #expect(viewModel.panelTodaySummary.requestCount == 9)
        #expect(viewModel.panelTodaySummary.uncachedInputTokens == 412_000)
        #expect(viewModel.recentRequestsForPanel.allSatisfy { $0.upstreamType == .bailian })
        #expect(!viewModel.recentRequestsForPanel.isEmpty)

        viewModel.selectedPanelStatsUpstream = .openAI
        #expect(viewModel.panelTodaySummary.requestCount == 5)
        #expect(viewModel.recentRequestsForPanel.allSatisfy { $0.upstreamType == .openAI })
    }

    @Test("openRequestDetail resets narrow filters, selects target request, and sets scroll target")
    func openRequestDetailSelectsAndTargetsRecord() {
        let options = AppLaunchOptions(
            useDemoData: true,
            demoFiveHourQuota: 82,
            demoGatewayState: .active
        )
        let viewModel = AppViewModel(options: options)

        // Apply a narrow filter that hides req-02 (success Bailian request)
        viewModel.updateLogFilter { filter in
            filter.status = .error
            filter.upstreamType = .openAI
        }
        #expect(!viewModel.logQueryResult.records.contains(where: { $0.id == "req-02" }))

        let previousToken = viewModel.scrollToLogRequestToken
        viewModel.openRequestDetail(recordID: "req-02")

        #expect(viewModel.selectedTab == .requests)
        #expect(!viewModel.hasActiveLogFilters)
        #expect(viewModel.selectedLogRecordID == "req-02")
        #expect(viewModel.selectedLogRecord?.id == "req-02")
        #expect(viewModel.scrollToLogRecordID == "req-02")
        #expect(viewModel.scrollToLogRequestToken == previousToken + 1)

        // Verify per-request normalized cache hit rate on req-02 (Anthropic: 12400 uncached + 8600 cacheRead)
        let rate = viewModel.selectedLogRecord?.normalizedUsage.cacheHitRate
        #expect(rate != nil)
        #expect(abs((rate ?? 0) - (8600.0 / 21000.0)) < 0.0001)
    }

    @Test("AppLaunchOptions reports usage error when --export-snapshots omits output directory")
    func exportSnapshotsMissingArgumentProducesCLIUsageError() {
        let missing = AppLaunchOptions.parse(
            arguments: ["RelayBarApp", "--export-snapshots"],
            environment: [:]
        )
        #expect(missing.exportSnapshotsDirectory == nil)
        #expect(missing.cliUsageError?.contains("--export-snapshots") == true)

        let provided = AppLaunchOptions.parse(
            arguments: ["RelayBarApp", "--export-snapshots", "/tmp/out"],
            environment: [:]
        )
        #expect(provided.exportSnapshotsDirectory == "/tmp/out")
        #expect(provided.cliUsageError == nil)
    }
}
