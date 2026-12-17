import AppKit

enum StatusBarIconState: Equatable, Sendable {
    case offline
    case ready
    case active
}

enum StatusBarIconRenderer {
    static let iconSize = NSSize(width: 21, height: 18)

    /// Renders a pure monochrome macOS template status bar icon (`isTemplate = true`).
    /// Silhouette: centered rounded relay core flanked by symmetrical left & right signal arcs.
    /// Each arc is drawn as its own NSBezierPath with `.round` lineCapStyle to avoid CoreGraphics
    /// mitered-beak artifacts on multi-subpath stroked arcs.
    static func renderImage(for state: StatusBarIconState) -> NSImage {
        let image = NSImage(size: iconSize, flipped: false) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            let cx = rect.midX
            let cy = rect.midY

            // Centered vertical relay capsule core
            let coreWidth: CGFloat = 4.2
            let coreHeight: CGFloat = 8.6
            let coreRect = NSRect(
                x: cx - coreWidth / 2,
                y: cy - coreHeight / 2,
                width: coreWidth,
                height: coreHeight
            )
            let corePath = NSBezierPath(
                roundedRect: coreRect,
                xRadius: coreWidth / 2,
                yRadius: coreWidth / 2
            )

            switch state {
            case .offline:
                corePath.lineWidth = 1.4
                corePath.stroke()

                // Single subtle inner pair of symmetrical arcs
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.5,
                    startAngle: -36,
                    endAngle: 36,
                    lineWidth: 1.35
                )
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.5,
                    startAngle: 144,
                    endAngle: 216,
                    lineWidth: 1.35
                )

            case .ready:
                corePath.fill()

                // Inner symmetrical arcs
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.2,
                    startAngle: -37,
                    endAngle: 37,
                    lineWidth: 1.45
                )
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.2,
                    startAngle: 143,
                    endAngle: 217,
                    lineWidth: 1.45
                )

                // Outer symmetrical arcs
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 8.2,
                    startAngle: -41,
                    endAngle: 41,
                    lineWidth: 1.45
                )
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 8.2,
                    startAngle: 139,
                    endAngle: 221,
                    lineWidth: 1.45
                )

            case .active:
                corePath.fill()

                // Bolder inner & outer symmetrical arcs with clean breathing room
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.2,
                    startAngle: -39,
                    endAngle: 39,
                    lineWidth: 1.7
                )
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 5.2,
                    startAngle: 141,
                    endAngle: 219,
                    lineWidth: 1.7
                )

                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 8.2,
                    startAngle: -43,
                    endAngle: 26,
                    lineWidth: 1.7
                )
                strokeArc(
                    center: NSPoint(x: cx, y: cy),
                    radius: 8.2,
                    startAngle: 137,
                    endAngle: 223,
                    lineWidth: 1.7
                )

                // Crisp top-right live transmission indicator dot
                let dotDiameter: CGFloat = 2.8
                let dotRect = NSRect(
                    x: rect.maxX - dotDiameter - 0.8,
                    y: rect.maxY - dotDiameter - 1.0,
                    width: dotDiameter,
                    height: dotDiameter
                )
                NSBezierPath(ovalIn: dotRect).fill()
            }

            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription(for: state)
        return image
    }

    private static func strokeArc(
        center: NSPoint,
        radius: CGFloat,
        startAngle: CGFloat,
        endAngle: CGFloat,
        lineWidth: CGFloat
    ) {
        let path = NSBezierPath()
        path.appendArc(
            withCenter: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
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
        NSColor(red: 0.12, green: 0.11, blue: 0.14, alpha: 1.0).setFill()
        NSRect(x: 0, y: height / 2, width: width, height: height / 2).fill()

        // Bottom half: Light menu bar strip (pure black template tint)
        NSColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1.0).setFill()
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
}
