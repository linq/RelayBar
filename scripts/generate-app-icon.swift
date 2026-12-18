#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Separate Routing Branch Shapes (Separate Path per Curve to Avoid Miter Artifacts)

struct RelayUpperTrackShape: Shape {
    let inputCenter: CGPoint
    let splitPoint: CGPoint
    let upperCenter: CGPoint
    let control1X: CGFloat
    let control2X: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: inputCenter)
        path.addLine(to: splitPoint)
        path.addCurve(
            to: upperCenter,
            control1: CGPoint(x: control1X, y: splitPoint.y),
            control2: CGPoint(x: control2X, y: upperCenter.y)
        )
        return path
    }
}

struct RelayLowerTrackShape: Shape {
    let splitPoint: CGPoint
    let lowerCenter: CGPoint
    let control1X: CGFloat
    let control2X: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: splitPoint)
        path.addCurve(
            to: lowerCenter,
            control1: CGPoint(x: control1X, y: splitPoint.y),
            control2: CGPoint(x: control2X, y: lowerCenter.y)
        )
        return path
    }
}

// MARK: - RelayBar Lunar App Icon (1024x1024 Canvas, 824x824 Continuous Squircle)

struct RelayBarAppIconView: View {
    private let canvasSize: CGFloat = 1024
    private let tileSize: CGFloat = 824
    private let cornerRadius: CGFloat = 185

    // Lunar palette hex conversions (sRGB)
    private let baseTopLeft = Color(red: 0x3E / 255.0, green: 0x31 / 255.0, blue: 0x4E / 255.0)       // #3E314E
    private let baseBottomRight = Color(red: 0x27 / 255.0, green: 0x21 / 255.0, blue: 0x2D / 255.0)   // #27212D
    private let rougeBloom = Color(red: 0x99 / 255.0, green: 0x5D / 255.0, blue: 0x67 / 255.0)        // #995D67
    private let lunarYellow = Color(red: 0xFF / 255.0, green: 0xD5 / 255.0, blue: 0x86 / 255.0)       // #FFD586
    private let goldTop = Color(red: 0xFF / 255.0, green: 0xF1 / 255.0, blue: 0xCC / 255.0)           // #FFF1CC
    private let goldMid = Color(red: 0xFF / 255.0, green: 0xD5 / 255.0, blue: 0x86 / 255.0)           // #FFD586
    private let goldBottom = Color(red: 0xF6 / 255.0, green: 0xA7 / 255.0, blue: 0x2D / 255.0)        // #F6A72D

    var body: some View {
        ZStack {
            Color.clear

            squircleTile
                .frame(width: tileSize, height: tileSize)
                .shadow(color: Color.black.opacity(0.34), radius: 24, x: 0, y: 14)
        }
        .frame(width: canvasSize, height: canvasSize)
    }

    private var squircleTile: some View {
        let squircle = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return ZStack {
            // 1. Diagonal warm dark mauve base gradient
            LinearGradient(
                colors: [baseTopLeft, baseBottomRight],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // 2. Atmospheric bloom: radial rouge + inner warm lunarYellow core
            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: rougeBloom.opacity(0.46), location: 0.0),
                    .init(color: rougeBloom.opacity(0.20), location: 0.48),
                    .init(color: rougeBloom.opacity(0.0), location: 1.0),
                ]),
                center: UnitPoint(x: 0.50, y: 0.36),
                startRadius: 20,
                endRadius: 500
            )

            RadialGradient(
                gradient: Gradient(stops: [
                    .init(color: lunarYellow.opacity(0.24), location: 0.0),
                    .init(color: lunarYellow.opacity(0.08), location: 0.45),
                    .init(color: lunarYellow.opacity(0.0), location: 1.0),
                ]),
                center: UnitPoint(x: 0.50, y: 0.48),
                startRadius: 12,
                endRadius: 310
            )

            // 3. Subtle bottom horizon sweep matching main window silhouette
            horizonSweep

            // 4. Sculpted warm-gold RelayBar routing-fork emblem
            sculptedEmblem
        }
        .clipShape(squircle)
        // Inner specular glass rim (3px strokeBorder: white 0.28 -> white 0.06 -> black 0.22)
        .overlay(
            squircle
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.28), location: 0.0),
                            .init(color: Color.white.opacity(0.06), location: 0.48),
                            .init(color: Color.black.opacity(0.22), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 3
                )
        )
    }

    private var horizonSweep: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            Path { path in
                path.move(to: CGPoint(x: 0, y: h * 0.88))
                path.addQuadCurve(
                    to: CGPoint(x: w, y: h * 0.72),
                    control: CGPoint(x: w * 0.54, y: h * 0.84)
                )
                path.addLine(to: CGPoint(x: w, y: h))
                path.addLine(to: CGPoint(x: 0, y: h))
                path.closeSubpath()
            }
            .fill(Color.white.opacity(0.055))
        }
    }

    private var sculptedEmblem: some View {
        let goldGradient = LinearGradient(
            stops: [
                .init(color: goldTop, location: 0.0),
                .init(color: goldMid, location: 0.46),
                .init(color: goldBottom, location: 1.0),
            ],
            startPoint: .top,
            endPoint: .bottom
        )

        // Centered ~484x368 silhouette inside 824x824 (~21% horizontal breathing margin)
        let emblemFrameSize = CGSize(width: 510, height: 400)

        return ZStack {
            // Primary warm-gold sculpted silhouette (masked as one unified shape for uniform gradient)
            Rectangle()
                .fill(goldGradient)
                .frame(width: emblemFrameSize.width, height: emblemFrameSize.height)
                .mask(
                    emblemMask()
                        .frame(width: emblemFrameSize.width, height: emblemFrameSize.height)
                )

            // Subtle warm top specular bevel clipped cleanly inside the unified emblem silhouette
            Rectangle()
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.34), location: 0.0),
                            .init(color: Color.white.opacity(0.08), location: 0.24),
                            .init(color: Color.clear, location: 0.48),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: emblemFrameSize.width, height: emblemFrameSize.height)
                .mask(
                    emblemMask()
                        .frame(width: emblemFrameSize.width, height: emblemFrameSize.height)
                        .offset(y: 3)
                )
                .mask(
                    emblemMask()
                        .frame(width: emblemFrameSize.width, height: emblemFrameSize.height)
                )
                .opacity(0.65)
        }
        .offset(x: -5)
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.35), radius: 18, x: 0, y: 12)
    }

    private func emblemMask() -> some View {
        let trackStroke = StrokeStyle(lineWidth: 50, lineCap: .round, lineJoin: .round)

        let inputCenter = CGPoint(x: 72, y: 200)
        let splitPoint = CGPoint(x: 186, y: 200)
        let upperCenter = CGPoint(x: 442, y: 68)
        let lowerCenter = CGPoint(x: 442, y: 332)
        let control1X: CGFloat = 310
        let control2X: CGFloat = 304

        let inputRadius: CGFloat = 62
        let outputRadius: CGFloat = 52

        return ZStack(alignment: .topLeading) {
            // Stem + upper smooth S-curve routing track (separate Shape)
            RelayUpperTrackShape(
                inputCenter: inputCenter,
                splitPoint: splitPoint,
                upperCenter: upperCenter,
                control1X: control1X,
                control2X: control2X
            )
            .stroke(Color.white, style: trackStroke)

            // Lower smooth S-curve routing track (separate Shape)
            RelayLowerTrackShape(
                splitPoint: splitPoint,
                lowerCenter: lowerCenter,
                control1X: control1X,
                control2X: control2X
            )
            .stroke(Color.white, style: trackStroke)

            // Left local gateway input node
            Circle()
                .fill(Color.white)
                .frame(width: inputRadius * 2, height: inputRadius * 2)
                .position(inputCenter)

            // Upper-right upstream node
            Circle()
                .fill(Color.white)
                .frame(width: outputRadius * 2, height: outputRadius * 2)
                .position(upperCenter)

            // Lower-right upstream node
            Circle()
                .fill(Color.white)
                .frame(width: outputRadius * 2, height: outputRadius * 2)
                .position(lowerCenter)
        }
    }
}

// MARK: - Rendering & Iconset Generation

struct IconSpec {
    let filename: String
    let pixels: Int
}

let requiredIconsetSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixels: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixels: 32),
    IconSpec(filename: "icon_32x32.png", pixels: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixels: 64),
    IconSpec(filename: "icon_128x128.png", pixels: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixels: 256),
    IconSpec(filename: "icon_256x256.png", pixels: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixels: 512),
    IconSpec(filename: "icon_512x512.png", pixels: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixels: 1024),
]

enum IconGeneratorError: Error, CustomStringConvertible {
    case renderFailed
    case resizeFailed(Int)
    case pngEncodeFailed
    case iconutilFailed(Int32, String)
    case invalidArguments(String)

    var description: String {
        switch self {
        case .renderFailed:
            return "Failed to render 1024x1024 master CGImage via SwiftUI ImageRenderer"
        case .resizeFailed(let px):
            return "Failed to resample icon to \(px)x\(px)"
        case .pngEncodeFailed:
            return "Failed to encode CGImage as PNG"
        case .iconutilFailed(let code, let output):
            return "iconutil exited with status \(code): \(output)"
        case .invalidArguments(let msg):
            return msg
        }
    }
}

@MainActor
func renderMasterIcon() throws -> CGImage {
    let renderer = ImageRenderer(content: RelayBarAppIconView())
    renderer.scale = 1.0
    renderer.proposedSize = ProposedViewSize(width: 1024, height: 1024)
    guard let cgImage = renderer.cgImage,
          cgImage.width == 1024,
          cgImage.height == 1024
    else {
        throw IconGeneratorError.renderFailed
    }
    return cgImage
}

func resampleImage(_ source: CGImage, toPixels size: Int) throws -> CGImage {
    if source.width == size && source.height == size {
        return source
    }
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw IconGeneratorError.resizeFailed(size)
    }
    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.draw(source, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let result = ctx.makeImage() else {
        throw IconGeneratorError.resizeFailed(size)
    }
    return result
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = NSSize(width: image.width, height: image.height)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw IconGeneratorError.pngEncodeFailed
    }
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url, options: .atomic)
}

func runIconutil(iconsetDir: URL, outputICNS: URL) throws {
    try FileManager.default.createDirectory(
        at: outputICNS.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
    let pipe = Pipe()
    process.standardError = pipe
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    let output = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw IconGeneratorError.iconutilFailed(process.terminationStatus, output)
    }
}

func writePreviewSheet(master: CGImage, to url: URL) throws {
    let width = 840
    let height = 460
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw IconGeneratorError.renderFailed
    }

    // Top half: dark desktop strip
    ctx.setFillColor(red: 0.14, green: 0.12, blue: 0.16, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))

    // Bottom half: light desktop strip
    ctx.setFillColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))

    let displaySizes: [(label: String, px: Int)] = [
        ("256", 180),
        ("128", 128),
        ("64", 64),
        ("32", 32),
        ("16", 16),
    ]

    for row in 0..<2 {
        let baseY = row == 0 ? 25 : height / 2 + 25
        var cursorX = 36
        for item in displaySizes {
            let sourcePx = item.px == 180 ? 256 : item.px
            let resampled = try resampleImage(master, toPixels: sourcePx)
            let drawY = baseY + (180 - item.px) / 2
            ctx.interpolationQuality = .high
            ctx.draw(resampled, in: CGRect(x: cursorX, y: drawY, width: item.px, height: item.px))
            cursorX += item.px + 38
        }
    }

    guard let sheet = ctx.makeImage() else {
        throw IconGeneratorError.renderFailed
    }
    try writePNG(sheet, to: url)
}

// MARK: - CLI Entrypoint

struct CLIOptions {
    var outputICNS: String?
    var outputPNG: String?
    var outputIconset: String?
    var outputPreview: String?
}

func parseArgs(_ args: [String]) throws -> CLIOptions {
    var opts = CLIOptions()
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--output-icns":
            guard i + 1 < args.count else { throw IconGeneratorError.invalidArguments("Missing value for --output-icns") }
            opts.outputICNS = args[i + 1]
            i += 1
        case "--output-png":
            guard i + 1 < args.count else { throw IconGeneratorError.invalidArguments("Missing value for --output-png") }
            opts.outputPNG = args[i + 1]
            i += 1
        case "--output-iconset":
            guard i + 1 < args.count else { throw IconGeneratorError.invalidArguments("Missing value for --output-iconset") }
            opts.outputIconset = args[i + 1]
            i += 1
        case "--output-preview":
            guard i + 1 < args.count else { throw IconGeneratorError.invalidArguments("Missing value for --output-preview") }
            opts.outputPreview = args[i + 1]
            i += 1
        case "-h", "--help":
            print("""
            Usage: generate-app-icon.swift [--output-icns <path>] [--output-png <path>] [--output-iconset <dir>] [--output-preview <path>]
            """)
            exit(0)
        default:
            throw IconGeneratorError.invalidArguments("Unknown argument: \(args[i])")
        }
        i += 1
    }
    if opts.outputICNS == nil && opts.outputPNG == nil && opts.outputIconset == nil && opts.outputPreview == nil {
        throw IconGeneratorError.invalidArguments("Specify at least one of --output-icns, --output-png, --output-iconset, or --output-preview")
    }
    return opts
}

@MainActor
func runMain() throws {
    let opts = try parseArgs(CommandLine.arguments)
    _ = NSApplication.shared

    let master = try renderMasterIcon()

    if let pngPath = opts.outputPNG {
        try writePNG(master, to: URL(fileURLWithPath: pngPath))
    }

    if let previewPath = opts.outputPreview {
        try writePreviewSheet(master: master, to: URL(fileURLWithPath: previewPath))
    }

    if opts.outputICNS != nil || opts.outputIconset != nil {
        let tempDir: URL?
        let iconsetURL: URL
        if let explicitDir = opts.outputIconset {
            tempDir = nil
            iconsetURL = URL(fileURLWithPath: explicitDir, isDirectory: true)
        } else {
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("relaybar-icon-\(UUID().uuidString)", isDirectory: true)
            tempDir = tmp
            iconsetURL = tmp.appendingPathComponent("AppIcon.iconset", isDirectory: true)
        }
        defer {
            if let tempDir {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }

        try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
        for spec in requiredIconsetSpecs {
            let resampled = try resampleImage(master, toPixels: spec.pixels)
            try writePNG(resampled, to: iconsetURL.appendingPathComponent(spec.filename))
        }

        if let icnsPath = opts.outputICNS {
            try runIconutil(iconsetDir: iconsetURL, outputICNS: URL(fileURLWithPath: icnsPath))
        }
    }
}

do {
    try MainActor.assumeIsolated {
        try runMain()
    }
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}
