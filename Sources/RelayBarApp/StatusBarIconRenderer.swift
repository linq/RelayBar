import AppKit

enum StatusBarIconState: Equatable, Sendable {
    case offline
    case ready
    case active
}

enum StatusBarIconRenderer {
    static let iconSize = NSSize(width: 20, height: 18)

    /// Renders a pure monochrome macOS template status bar icon (`isTemplate = true`).
    /// Silhouette: left local gateway node branching via symmetrical horizontal S-curves
    /// into two right-hand upstream nodes. Each curve is drawn as its own NSBezierPath
    /// with `.round` lineCapStyle to avoid CoreGraphics miter artifacts.
    static func renderImage(for state: StatusBarIconState) -> NSImage {
        let image = NSImage(size: iconSize, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let cy = rect.midY
            let inputCenter = NSPoint(x: 3.7, y: cy)
            let splitPoint = NSPoint(x: 7.7, y: cy)
            let upperCenter = NSPoint(x: 16.1, y: cy + 4.6)
            let lowerCenter = NSPoint(x: 16.1, y: cy - 4.6)

            switch state {
            case .offline:
                let strokeWidth: CGFloat = 1.35
                let inputRadius: CGFloat = 2.05
                let outputRadius: CGFloat = 1.85

                // Connect cleanly from node perimeters so tracks never cross inside hollow circles
                let stemStart = NSPoint(x: inputCenter.x + inputRadius, y: cy)
                let upperEnd = NSPoint(x: upperCenter.x - outputRadius, y: upperCenter.y)
                let lowerEnd = NSPoint(x: lowerCenter.x - outputRadius, y: lowerCenter.y)

                strokeUpperTrack(
                    from: stemStart,
                    split: splitPoint,
                    to: upperEnd,
                    control1X: 11.1,
                    control2X: 10.9,
                    lineWidth: strokeWidth
                )
                strokeLowerTrack(
                    from: splitPoint,
                    to: lowerEnd,
                    control1X: 11.1,
                    control2X: 10.9,
                    lineWidth: strokeWidth
                )

                strokeCircle(center: inputCenter, radius: inputRadius, lineWidth: strokeWidth)
                strokeCircle(center: upperCenter, radius: outputRadius, lineWidth: strokeWidth)
                strokeCircle(center: lowerCenter, radius: outputRadius, lineWidth: strokeWidth)

            case .ready:
                let strokeWidth: CGFloat = 1.55
                let inputRadius: CGFloat = 2.25
                let outputRadius: CGFloat = 2.05

                strokeUpperTrack(
                    from: inputCenter,
                    split: splitPoint,
                    to: upperCenter,
                    control1X: 11.7,
                    control2X: 11.5,
                    lineWidth: strokeWidth
                )
                strokeLowerTrack(
                    from: splitPoint,
                    to: lowerCenter,
                    control1X: 11.7,
                    control2X: 11.5,
                    lineWidth: strokeWidth
                )

                fillCircle(center: inputCenter, radius: inputRadius)
                fillCircle(center: upperCenter, radius: outputRadius)
                fillCircle(center: lowerCenter, radius: outputRadius)

            case .active:
                let strokeWidth: CGFloat = 1.85
                let inputRadius: CGFloat = 2.35
                let outputRadius: CGFloat = 2.15

                strokeUpperTrack(
                    from: inputCenter,
                    split: splitPoint,
                    to: upperCenter,
                    control1X: 11.7,
                    control2X: 11.5,
                    lineWidth: strokeWidth
                )
                strokeLowerTrack(
                    from: splitPoint,
                    to: lowerCenter,
                    control1X: 11.7,
                    control2X: 11.5,
                    lineWidth: strokeWidth
                )

                fillCircle(center: inputCenter, radius: inputRadius)
                fillCircle(center: upperCenter, radius: outputRadius)
                fillCircle(center: lowerCenter, radius: outputRadius)

                // Crisp centered live transmission pulse dot between upstream nodes
                fillCircle(center: NSPoint(x: 15.9, y: cy), radius: 1.2)
            }

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription(for: state)
        return image
    }

    private static func strokeUpperTrack(
        from start: NSPoint,
        split: NSPoint,
        to end: NSPoint,
        control1X: CGFloat,
        control2X: CGFloat,
        lineWidth: CGFloat
    ) {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: split)
        path.curve(
            to: end,
            controlPoint1: NSPoint(x: control1X, y: split.y),
            controlPoint2: NSPoint(x: control2X, y: end.y)
        )
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func strokeLowerTrack(
        from split: NSPoint,
        to end: NSPoint,
        control1X: CGFloat,
        control2X: CGFloat,
        lineWidth: CGFloat
    ) {
        let path = NSBezierPath()
        path.move(to: split)
        path.curve(
            to: end,
            controlPoint1: NSPoint(x: control1X, y: split.y),
            controlPoint2: NSPoint(x: control2X, y: end.y)
        )
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }

    private static func fillCircle(center: NSPoint, radius: CGFloat) {
        let rect = NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        NSBezierPath(ovalIn: rect).fill()
    }

    private static func strokeCircle(center: NSPoint, radius: CGFloat, lineWidth: CGFloat) {
        let rect = NSRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        let path = NSBezierPath(ovalIn: rect)
        path.lineWidth = lineWidth
        path.stroke()
    }

    private static func accessibilityDescription(for state: StatusBarIconState) -> String {
        switch state {
        case .offline:
            return "RelayBar Offline"
        case .ready:
            return "RelayBar Ready"
        case .active:
            return "RelayBar Active"
        }
    }

    #if DEBUG
    /// Exports a high-DPI preview sheet of all monochrome template states + quota color states
    /// tinted pure white over a dark bar and pure black over a light bar.
    static func exportVerificationSheet(to url: URL) throws {
        let scale: CGFloat = 2.0
        let width: CGFloat = 540
        let height: CGFloat = 188
        let pixelWidth = Int(width * scale)
        let pixelHeight = Int(height * scale)

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return
        }
        rep.size = NSSize(width: width, height: height)

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return
        }
        NSGraphicsContext.current = ctx
        ctx.shouldAntialias = true

        // Top half: Dark menu bar strip (pure white template tint)
        LunarColors.verificationDarkBarNSColor.setFill()
        NSRect(x: 0, y: height / 2, width: width, height: height / 2).fill()

        // Bottom half: Light menu bar strip (pure black template tint)
        LunarColors.verificationLightBarNSColor.setFill()
        NSRect(x: 0, y: 0, width: width, height: height / 2).fill()

        let entries: [(StatusBarIconState, String, String, NSColor?)] = [
            (.offline, "Offline", " --", LunarColors.statusBarMutedNSColor),
            (.ready, "Ready (82%)", " 82%", nil),
            (.active, "Active (<20%)", " 14%", LunarColors.statusBarWarningNSColor),
            (.ready, "Exhausted (0%)", " 0%", LunarColors.statusBarAlertNSColor),
        ]

        let columnWidth = width / CGFloat(entries.count)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let labelFont = NSFont.systemFont(ofSize: 10, weight: .semibold)

        for (idx, entry) in entries.enumerated() {
            let (state, caption, text, overrideColor) = entry
            let baseImage = renderImage(for: state)
            let colOriginX = CGFloat(idx) * columnWidth

            for isDark in [true, false] {
                let rowOriginY: CGFloat = isDark ? height / 2 : 0
                let tint: NSColor = isDark ? .white : .black
                let tinted = tintTemplateImage(baseImage, with: tint)

                let iconY = rowOriginY + 48
                let iconX = colOriginX + 26
                tinted.draw(
                    in: NSRect(x: iconX, y: iconY, width: iconSize.width, height: iconSize.height),
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )

                let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                appearance?.performAsCurrentDrawingAppearance {
                    let resolvedColor = overrideColor ?? tint
                    let attr = NSAttributedString(
                        string: text,
                        attributes: [.font: font, .foregroundColor: resolvedColor]
                    )
                    attr.draw(at: NSPoint(x: iconX + iconSize.width + 2, y: iconY + 1))
                }

                // 1.6x zoomed icon preview below for stroke & arc cap inspection
                let zoomRect = NSRect(
                    x: colOriginX + 46,
                    y: rowOriginY + 10,
                    width: iconSize.width * 1.6,
                    height: iconSize.height * 1.6
                )
                tinted.draw(in: zoomRect, from: .zero, operation: .sourceOver, fraction: 1.0)

                let capAttr = NSAttributedString(
                    string: caption,
                    attributes: [
                        .font: labelFont,
                        .foregroundColor: tint.withAlphaComponent(0.55),
                    ]
                )
                capAttr.draw(at: NSPoint(x: colOriginX + 12, y: rowOriginY + 75))
            }
        }

        NSGraphicsContext.restoreGraphicsState()

        if let data = rep.representation(using: .png, properties: [:]) {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: url)
        }
    }

    private static func tintTemplateImage(_ image: NSImage, with color: NSColor) -> NSImage {
        let copy = NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        copy.isTemplate = false
        return copy
    }
    #endif
}
