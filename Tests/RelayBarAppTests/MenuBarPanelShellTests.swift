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
}
