import AppKit
import RelayCore
import SwiftUI

enum LunarColors {
    // Raw Lunar palette (sRGB values from lunar-design/references/palette.md)
    static let darkMauve = Color(red: 0.165, green: 0.145, blue: 0.169)
    static let blackMauve = Color(red: 0.118, green: 0.106, blue: 0.122)
    static let mauve = Color(red: 0.239, green: 0.188, blue: 0.298)
    static let mauveDeep = Color(red: 0.184, green: 0.145, blue: 0.235)
    static let rouge = Color(red: 0.589, green: 0.358, blue: 0.394)
    static let rougeDeep = Color(red: 0.482, green: 0.286, blue: 0.322)
    static let lunarYellow = Color(red: 1.000, green: 0.835, blue: 0.525)
    static let sunYellow = Color(red: 0.992, green: 0.711, blue: 0.227)
    static let warmGoldDark = Color(red: 0.780, green: 0.525, blue: 0.125)
    static let mintGreen = Color(red: 0.329, green: 0.827, blue: 0.506)
    static let mintLight = Color(red: 0.145, green: 0.667, blue: 0.369)
    static let coralRed = Color(red: 0.835, green: 0.365, blue: 0.361)
    static let alertRed = Color(red: 0.949, green: 0.255, blue: 0.302)
    static let alertRedDark = Color(red: 0.976, green: 0.416, blue: 0.435)
    static let softGray = Color(red: 0.933, green: 0.937, blue: 0.953)

    // Lunar QuickActions menu bar palette (from Lunar/Views/Colors.swift)
    static let panelBlackMauve = Color(red: 0.112, green: 0.110, blue: 0.120)
    static let warmWhite = Color(red: 0.950, green: 0.906, blue: 0.883)
    static let warmBlack = Color(red: 0.180, green: 0.162, blue: 0.153)
    static let peach = Color(red: 1.000, green: 0.782, blue: 0.580)
    static let lightGold = Color(red: 0.940, green: 0.819, blue: 0.677)

    // Light-mode canvas support colors
    static let lightCanvas = Color(red: 1.0, green: 1.0, blue: 1.0)
    static let lightInsetFill = Color(red: 0.957, green: 0.957, blue: 0.969)
    static let lightReadoutFill = Color(red: 0.945, green: 0.949, blue: 0.961)
    static let lightTextPrimary = Color(red: 0.165, green: 0.145, blue: 0.196)
    static let lightWordmark = Color(red: 0.875, green: 0.671, blue: 0.310)
    static let whiteInk = Color(red: 1.0, green: 1.0, blue: 1.0)

    // Dynamic AppKit colors resolved from effective appearance
    static let dynamicWindowBackground = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(red: 0.165, green: 0.145, blue: 0.169, alpha: 1.0)
            : NSColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    }

    static let statusBarWarningNSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(red: 0.992, green: 0.711, blue: 0.227, alpha: 1.0) // sunYellow
            : NSColor(red: 0.780, green: 0.525, blue: 0.125, alpha: 1.0) // warmGoldDark
    }

    static let statusBarAlertNSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(red: 0.976, green: 0.416, blue: 0.435, alpha: 1.0) // alertRedDark
            : NSColor(red: 0.880, green: 0.200, blue: 0.250, alpha: 1.0) // deep alert red on light menu bar
    }

    static let statusBarMutedNSColor = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return isDark
            ? NSColor(white: 1.0, alpha: 0.48)
            : NSColor(red: 0.239, green: 0.188, blue: 0.298, alpha: 0.48)
    }

    #if DEBUG
    static let verificationDarkBarNSColor = NSColor(red: 0.12, green: 0.11, blue: 0.14, alpha: 1.0)
    static let verificationLightBarNSColor = NSColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1.0)
    static let verificationWallpaperDark: [Color] = [
        Color(red: 0.14, green: 0.12, blue: 0.24),
        Color(red: 0.36, green: 0.20, blue: 0.28),
        Color(red: 0.12, green: 0.22, blue: 0.30),
    ]
    static let verificationWallpaperLight: [Color] = [
        Color(red: 0.72, green: 0.79, blue: 0.94),
        Color(red: 0.95, green: 0.82, blue: 0.76),
        Color(red: 0.72, green: 0.86, blue: 0.88),
    ]
    static let verificationHudBlurDark = Color(red: 0.14, green: 0.13, blue: 0.16).opacity(0.32)
    static let verificationHudBlurLight = Color(red: 0.98, green: 0.98, blue: 0.98).opacity(0.38)
    #endif
}

enum LunarCapsuleMeterTone: Sendable {
    case gold
    case warning
    case danger
}

struct LunarPalette: Sendable {
    let colorScheme: ColorScheme

    var isDark: Bool {
        colorScheme == .dark
    }

    // Main window semantic tokens
    var canvas: Color {
        isDark ? LunarColors.darkMauve : LunarColors.lightCanvas
    }

    var insetFill: Color {
        isDark ? Color.white.opacity(0.055) : LunarColors.lightInsetFill
    }

    var readoutFill: Color {
        isDark ? Color.white.opacity(0.085) : LunarColors.lightReadoutFill
    }

    var pillBackground: Color {
        isDark ? Color.white.opacity(0.10) : LunarColors.softGray
    }

    var tabTrackFill: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var tabActiveFill: Color {
        isDark ? Color.white.opacity(0.16) : LunarColors.lightCanvas
    }

    var heroTop: Color {
        isDark ? LunarColors.rouge : LunarColors.mauve
    }

    var heroBottom: Color {
        isDark ? LunarColors.rougeDeep : LunarColors.mauveDeep
    }

    var hairline: Color {
        isDark ? Color.white.opacity(0.10) : LunarColors.mauve.opacity(0.09)
    }

    var sectionFill: Color {
        isDark ? Color.white.opacity(0.025) : Color.black.opacity(0.015)
    }

    var textPrimary: Color {
        isDark ? Color.white.opacity(0.94) : LunarColors.lightTextPrimary
    }

    var textSecondary: Color {
        isDark ? Color.white.opacity(0.62) : LunarColors.mauve.opacity(0.62)
    }

    var textTertiary: Color {
        isDark ? Color.white.opacity(0.40) : LunarColors.mauve.opacity(0.40)
    }

    var wordmark: Color {
        isDark ? LunarColors.lunarYellow : LunarColors.lightWordmark
    }

    var accentGold: Color {
        isDark ? LunarColors.lunarYellow : LunarColors.sunYellow
    }

    var accentGoldText: Color {
        isDark ? LunarColors.lunarYellow : LunarColors.warmGoldDark
    }

    var inkOnGold: Color {
        LunarColors.mauveDeep
    }

    var inkOnDanger: Color {
        LunarColors.whiteInk
    }

    var inkOnFilledAccent: Color {
        LunarColors.whiteInk
    }

    var inkOnHero: Color {
        LunarColors.whiteInk
    }

    var heroTextPrimary: Color {
        Color.white.opacity(0.92)
    }

    var heroTextSecondary: Color {
        Color.white.opacity(0.86)
    }

    var heroIconInk: Color {
        Color.white.opacity(0.88)
    }

    var heroMeterEmptyGlyph: Color {
        Color.white.opacity(0.68)
    }

    var heroFrostedFill: Color {
        Color.white.opacity(0.14)
    }

    var heroSecondaryPillFill: Color {
        Color.white.opacity(0.13)
    }

    var heroGoldPillFill: Color {
        LunarColors.lunarYellow
    }

    var heroMeterTick: Color {
        Color.white.opacity(0.13)
    }

    var heroMeterValuePillFill: Color {
        Color.white.opacity(0.94)
    }

    func heroBorder(isActive: Bool) -> Color {
        isActive ? LunarColors.lunarYellow.opacity(0.55) : Color.white.opacity(0.12)
    }

    func heroStatusDotColor(isRunning: Bool, isStreaming: Bool) -> Color {
        if !isRunning {
            return LunarColors.coralRed
        }
        return isStreaming ? LunarColors.lunarYellow : LunarColors.mintGreen
    }

    func heroMeterTone(remainingPercent: Double?, limitReached: Bool) -> LunarCapsuleMeterTone {
        if limitReached || (remainingPercent ?? 100) <= 0.5 {
            return .danger
        }
        if let remainingPercent, remainingPercent < 20 {
            return .warning
        }
        return .gold
    }

    func heroMeterFillColors(for tone: LunarCapsuleMeterTone) -> [Color] {
        switch tone {
        case .danger:
            return [danger, LunarColors.coralRed]
        case .warning:
            return [LunarColors.sunYellow, LunarColors.coralRed]
        case .gold:
            return [LunarColors.lunarYellow, LunarColors.sunYellow]
        }
    }

    func meterLeadingGlyphColor(for tone: LunarCapsuleMeterTone, isFilled: Bool, onHero: Bool) -> Color {
        guard isFilled else {
            return onHero ? heroMeterEmptyGlyph : textSecondary
        }
        switch tone {
        case .danger:
            return inkOnDanger
        case .gold, .warning:
            return inkOnGold
        }
    }

    func upstreamAccent(for upstream: UpstreamType) -> Color {
        switch upstream {
        case .chatGPT:
            return accentGold
        case .bailian:
            return mint
        case .openAI:
            return isDark ? Color.white.opacity(0.74) : LunarColors.mauve
        }
    }

    #if DEBUG
    var verificationWallpaperColors: [Color] {
        isDark ? LunarColors.verificationWallpaperDark : LunarColors.verificationWallpaperLight
    }

    var verificationHudBackdrop: Color {
        isDark ? LunarColors.verificationHudBlurDark : LunarColors.verificationHudBlurLight
    }

    var verificationPanelShadow: Color {
        LunarColors.panelBlackMauve.opacity(isDark ? 0.50 : 0.20)
    }
    #endif

    var mint: Color {
        isDark ? LunarColors.mintGreen : LunarColors.mintLight
    }

    var coral: Color {
        LunarColors.coralRed
    }

    var warning: Color {
        isDark ? LunarColors.sunYellow : LunarColors.warmGoldDark
    }

    var danger: Color {
        isDark ? LunarColors.alertRedDark : LunarColors.alertRed
    }

    var meterTrack: Color {
        isDark ? Color.white.opacity(0.11) : LunarColors.mauve.opacity(0.09)
    }

    var heroMeterTrack: Color {
        isDark ? Color.black.opacity(0.22) : Color.black.opacity(0.24)
    }

    var errorRowFill: Color {
        danger.opacity(isDark ? 0.13 : 0.08)
    }

    var errorRowBorder: Color {
        danger.opacity(0.28)
    }

    var selectedRowFill: Color {
        isDark ? LunarColors.lunarYellow.opacity(0.14) : LunarColors.mauve.opacity(0.08)
    }

    var selectedRowBorder: Color {
        isDark ? LunarColors.lunarYellow.opacity(0.42) : LunarColors.mauve.opacity(0.26)
    }

    var shadowTint: Color {
        Color.black.opacity(isDark ? 0.22 : 0.08)
    }

    // Floating vibrancy panel semantic tokens (minimal veil-free glass matching Lunar / Yuin)
    var panelInnerHighlight: Color {
        isDark ? Color.white.opacity(0.08) : Color.clear
    }

    var panelTextPrimary: Color {
        textPrimary
    }

    var panelTextSecondary: Color {
        textSecondary
    }

    var panelTextTertiary: Color {
        textTertiary
    }

    var panelAccent: Color {
        isDark ? LunarColors.lunarYellow : LunarColors.warmGoldDark
    }

    var vibrancyHairline: Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    var vibrancyTrack: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.10)
    }

    var vibrancyProgressFill: Color {
        panelAccent
    }

    var vibrancyHoverFill: Color {
        isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06)
    }

    var vibrancyPressFill: Color {
        isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.11)
    }

    var vibrancySelectedFill: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.07)
    }

    var vibrancyActiveCardFill: Color {
        isDark ? LunarColors.lunarYellow.opacity(0.10) : LunarColors.warmGoldDark.opacity(0.09)
    }

    var statsBadgeFill: Color {
        isDark ? LunarColors.lunarYellow.opacity(0.12) : LunarColors.warmGoldDark.opacity(0.11)
    }

    var statsRingTrack: Color {
        vibrancyTrack
    }

    var vibrancyDestructiveHoverFill: Color {
        danger.opacity(isDark ? 0.16 : 0.10)
    }

    var vibrancyActiveGoldFill: Color {
        isDark ? LunarColors.lunarYellow : LunarColors.sunYellow
    }

    var horizonDarkSweep: Color {
        Color.white.opacity(0.065)
    }

    var horizonLightMauveSweep: Color {
        LunarColors.mauve.opacity(0.055)
    }

    var horizonLightWarmSweep: Color {
        LunarColors.lunarYellow.opacity(0.24)
    }

    func quotaColor(remainingPercent: Double?, limitReached: Bool = false) -> Color {
        if limitReached {
            return danger
        }
        guard let remainingPercent else {
            return panelTextTertiary
        }
        if remainingPercent <= 0.5 {
            return danger
        }
        if remainingPercent < 20.0 {
            return coral
        }
        return panelAccent
    }

    func quotaFillColors(remainingPercent: Double?, limitReached: Bool = false) -> [Color] {
        if limitReached || (remainingPercent ?? 100) <= 0.5 {
            return [danger]
        }
        if let remainingPercent, remainingPercent < 20.0 {
            return [coral]
        }
        return [panelAccent]
    }

    func quotaTrackColor(remainingPercent: Double?, limitReached: Bool = false) -> Color {
        if limitReached || (remainingPercent ?? 100) <= 0.5 {
            return danger.opacity(isDark ? 0.22 : 0.14)
        }
        return vibrancyTrack
    }

    func quotaValueTextColor(remainingPercent: Double?, limitReached: Bool = false) -> Color {
        if limitReached {
            return danger
        }
        guard let remainingPercent else {
            return panelTextTertiary
        }
        if remainingPercent <= 0.5 {
            return danger
        }
        if remainingPercent < 20.0 {
            return coral
        }
        return panelTextPrimary
    }
}

enum LunarTypography {
    static func wordmark() -> Font {
        .system(size: 19, weight: .heavy, design: .rounded)
    }

    static func versionBadge() -> Font {
        .system(size: 9.5, weight: .bold, design: .rounded)
    }

    static func eyebrow() -> Font {
        .system(size: 10.5, weight: .bold, design: .rounded)
    }

    static func heroTitle() -> Font {
        .system(size: 21, weight: .heavy, design: .rounded)
    }

    static func heroReadout() -> Font {
        .system(size: 30, weight: .heavy, design: .rounded).monospacedDigit()
    }

    static func sectionTitle() -> Font {
        .system(size: 14.5, weight: .bold, design: .rounded)
    }

    static func panelTitle() -> Font {
        .system(size: 13.5, weight: .bold, design: .rounded)
    }

    static func rowTitle() -> Font {
        .system(size: 12, weight: .semibold, design: .rounded)
    }

    static func body() -> Font {
        .system(size: 11.5, weight: .medium, design: .rounded)
    }

    static func caption() -> Font {
        .system(size: 10.5, weight: .medium, design: .rounded)
    }

    static func metricDigit(size: CGFloat = 11.5, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }

    static func microBadge() -> Font {
        .system(size: 9.5, weight: .semibold, design: .rounded)
    }
}

struct LunarHorizonBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        ZStack {
            palette.canvas

            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height

                if palette.isDark {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: h * 0.91))
                        path.addQuadCurve(
                            to: CGPoint(x: w, y: h * 0.75),
                            control: CGPoint(x: w * 0.56, y: h * 0.86)
                        )
                        path.addLine(to: CGPoint(x: w, y: h))
                        path.addLine(to: CGPoint(x: 0, y: h))
                        path.closeSubpath()
                    }
                    .fill(palette.horizonDarkSweep)
                } else {
                    ZStack {
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: h * 0.91))
                            path.addQuadCurve(
                                to: CGPoint(x: w, y: h * 0.75),
                                control: CGPoint(x: w * 0.56, y: h * 0.86)
                            )
                            path.addLine(to: CGPoint(x: w, y: h))
                            path.addLine(to: CGPoint(x: 0, y: h))
                            path.closeSubpath()
                        }
                        .fill(palette.horizonLightMauveSweep)

                        Path { path in
                            path.move(to: CGPoint(x: 0, y: h * 0.84))
                            path.addQuadCurve(
                                to: CGPoint(x: w, y: h * 0.80),
                                control: CGPoint(x: w * 0.44, y: h * 0.90)
                            )
                            path.addLine(to: CGPoint(x: w, y: h))
                            path.addLine(to: CGPoint(x: 0, y: h))
                            path.closeSubpath()
                        }
                        .fill(palette.horizonLightWarmSweep)
                    }
                }
            }
        }
        .ignoresSafeArea()
    }
}

struct LunarSectionFrame<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        content
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.sectionFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(palette.hairline, lineWidth: 1)
            )
    }
}

struct LunarCapsuleMeter: View {
    @Environment(\.colorScheme) private var colorScheme
    let fraction: Double?
    let leadingSystemImage: String
    let valueText: String
    var onHero: Bool = true
    var height: CGFloat = 24
    var tone: LunarCapsuleMeterTone = .gold
    var fillColors: [Color]? = nil

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let clamped = fraction.map { min(1.0, max(0.0, $0)) } ?? 0.0
        let resolvedColors = fillColors ?? palette.heroMeterFillColors(for: tone)

        GeometryReader { proxy in
            let width = proxy.size.width
            let minFillWidth: CGFloat = height + 4
            let activeWidth = fraction != nil && clamped > 0
                ? max(minFillWidth, width * clamped)
                : 0
            let leadingColor = palette.meterLeadingGlyphColor(
                for: tone,
                isFilled: activeWidth > 0,
                onHero: onHero
            )

            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(onHero ? palette.heroMeterTrack : palette.meterTrack)

                // Subtle studio tick marks
                HStack(spacing: 0) {
                    ForEach(0..<9, id: \.self) { _ in
                        Spacer()
                        Rectangle()
                            .fill(onHero ? palette.heroMeterTick : palette.textPrimary.opacity(0.07))
                            .frame(width: 1, height: height * 0.34)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)

                if activeWidth > 0 {
                    Capsule(style: .circular)
                        .fill(
                            LinearGradient(
                                colors: resolvedColors,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: activeWidth)
                        .animation(.easeOut(duration: 0.16), value: clamped)
                }

                HStack {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(leadingColor)
                        .padding(.leading, 8)

                    Spacer()

                    Text(valueText)
                        .font(LunarTypography.metricDigit(size: 10.5, weight: .heavy))
                        .foregroundStyle(palette.inkOnGold)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .circular)
                                .fill(palette.heroMeterValuePillFill)
                        )
                        .padding(.trailing, 3)
                }
            }
        }
        .frame(height: height)
    }
}

struct LunarTrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let midX = rect.midX
        let tipY = rect.maxY - 1
        let topY = rect.minY
        let halfW = rect.width * 0.42
        path.move(to: CGPoint(x: midX - halfW, y: topY))
        path.addLine(to: CGPoint(x: midX + halfW, y: topY))
        path.addQuadCurve(
            to: CGPoint(x: midX + 2.5, y: tipY - 1.5),
            control: CGPoint(x: midX + halfW * 0.45, y: topY + rect.height * 0.52)
        )
        path.addQuadCurve(
            to: CGPoint(x: midX - 2.5, y: tipY - 1.5),
            control: CGPoint(x: midX, y: tipY + 1.5)
        )
        path.addQuadCurve(
            to: CGPoint(x: midX - halfW, y: topY),
            control: CGPoint(x: midX - halfW * 0.45, y: topY + rect.height * 0.52)
        )
        path.closeSubpath()
        return path
    }
}

struct LunarSlimProgressBar: View {
    @Environment(\.colorScheme) private var colorScheme
    let fraction: Double?
    let fillColors: [Color]
    let trackColor: Color?

    init(fraction: Double?, tint: Color, trackColor: Color? = nil) {
        self.fraction = fraction
        self.fillColors = [tint]
        self.trackColor = trackColor
    }

    init(fraction: Double?, fillColors: [Color], trackColor: Color? = nil) {
        self.fraction = fraction
        self.fillColors = fillColors
        self.trackColor = trackColor
    }

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let clamped = fraction.map { min(1.0, max(0.0, $0)) } ?? 0.0
        let resolvedTrack = trackColor ?? palette.vibrancyTrack

        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .circular)
                    .fill(resolvedTrack)

                if fraction != nil && clamped > 0 {
                    Capsule(style: .circular)
                        .fill(
                            LinearGradient(
                                colors: fillColors.count > 1 ? fillColors : [fillColors[0], fillColors[0]],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(4, proxy.size.width * clamped))
                        .animation(.easeOut(duration: 0.2), value: clamped)
                }
            }
        }
        .frame(height: 4)
    }
}

// Wraps SwiftUI.State because Swift 6.4.4 CommandLineTools lacks the SwiftUIMacros plugin for @State.
@propertyWrapper
struct ViewState<Value>: DynamicProperty {
    private var storage: SwiftUI.State<Value>

    init(wrappedValue: Value) {
        self.storage = SwiftUI.State(wrappedValue: wrappedValue)
    }

    var wrappedValue: Value {
        get { storage.wrappedValue }
        nonmutating set { storage.wrappedValue = newValue }
    }

    var projectedValue: Binding<Value> {
        storage.projectedValue
    }
}

struct LunarStatusDot: View {
    let color: Color
    var size: CGFloat = 7
    var isPulsing: Bool = false

    @ViewState private var pulse = false

    var body: some View {
        ZStack {
            if isPulsing {
                Circle()
                    .fill(color.opacity(0.32))
                    .frame(width: size + 5, height: size + 5)
                    .scaleEffect(pulse ? 1.15 : 0.78)
                    .opacity(pulse ? 0.15 : 0.65)
                    .animation(
                        .easeInOut(duration: 1.05).repeatForever(autoreverses: true),
                        value: pulse
                    )
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size + 5, height: size + 5)
        .task(id: isPulsing) {
            // Scope the repeating pulse strictly to the halo Circle's `.animation(..., value: pulse)`
            // and defer activation out of the current layout pass so it never leaks into sibling or
            // parent VStack/NSHostingView frame updates.
            pulse = false
            guard isPulsing else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            pulse = true
        }
    }
}

struct LunarVibrancyActionButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    let isDestructive: Bool

    init(isDestructive: Bool = false) {
        self.isDestructive = isDestructive
    }

    func makeBody(configuration: Configuration) -> some View {
        VibrancyActionButtonBody(
            configuration: configuration,
            isDestructive: isDestructive,
            palette: LunarPalette(colorScheme: colorScheme)
        )
    }

    private struct VibrancyActionButtonBody: View {
        let configuration: Configuration
        let isDestructive: Bool
        let palette: LunarPalette
        @ViewState private var isHovering = false

        var body: some View {
            configuration.label
                .font(.system(size: 11.5, weight: .medium, design: .rounded))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(backgroundColor)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering in
                    isHovering = hovering
                }
                .opacity(configuration.isPressed ? 0.78 : 1.0)
        }

        private var foregroundColor: Color {
            if isDestructive {
                return isHovering ? palette.danger : palette.panelTextSecondary
            }
            return isHovering ? palette.panelTextPrimary : palette.panelTextSecondary
        }

        private var backgroundColor: Color {
            if configuration.isPressed {
                return isDestructive ? palette.vibrancyDestructiveHoverFill : palette.vibrancyPressFill
            }
            if isHovering {
                return isDestructive ? palette.vibrancyDestructiveHoverFill : palette.vibrancyHoverFill
            }
            return .clear
        }
    }
}

struct LunarVibrancyIconButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    let isHighlighted: Bool

    init(isHighlighted: Bool = false) {
        self.isHighlighted = isHighlighted
    }

    func makeBody(configuration: Configuration) -> some View {
        VibrancyIconButtonBody(
            configuration: configuration,
            isHighlighted: isHighlighted,
            palette: LunarPalette(colorScheme: colorScheme)
        )
    }

    private struct VibrancyIconButtonBody: View {
        let configuration: Configuration
        let isHighlighted: Bool
        let palette: LunarPalette
        @ViewState private var isHovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(isHighlighted ? palette.accentGoldText : (isHovering ? palette.textPrimary : palette.textSecondary))
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(configuration.isPressed ? palette.vibrancyPressFill : (isHovering ? palette.vibrancyHoverFill : .clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onHover { hovering in
                    isHovering = hovering
                }
                .opacity(configuration.isPressed ? 0.75 : 1.0)
        }
    }
}

struct LunarToggleSwitch: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var isOn: Bool
    var isDisabled: Bool = false

    var body: some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        let offTrack = palette.isDark ? palette.meterTrack : LunarColors.mauve.opacity(0.18)
        Button {
            guard !isDisabled else { return }
            withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .circular)
                    .fill(isOn ? palette.mint : offTrack)
                    .frame(width: 34, height: 19)

                Circle()
                    .fill(Color.white)
                    .frame(width: 15, height: 15)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, y: 0.5)
                    .padding(2)
            }
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? (palette.isDark ? 0.50 : 0.65) : 1.0)
    }
}

struct LunarPillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme

    enum Tone {
        case neutral
        case gold
        case coral
        case danger
    }

    let tone: Tone

    init(tone: Tone = .neutral) {
        self.tone = tone
    }

    func makeBody(configuration: Configuration) -> some View {
        let palette = LunarPalette(colorScheme: colorScheme)
        configuration.label
            .font(LunarTypography.body())
            .foregroundStyle(foreground(palette))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .circular)
                    .fill(background(palette))
            )
            .opacity(configuration.isPressed ? 0.82 : 1.0)
    }

    private func foreground(_ palette: LunarPalette) -> Color {
        switch tone {
        case .neutral:
            return palette.textPrimary
        case .gold:
            return palette.inkOnGold
        case .coral, .danger:
            return palette.inkOnFilledAccent
        }
    }

    private func background(_ palette: LunarPalette) -> Color {
        switch tone {
        case .neutral:
            return palette.pillBackground
        case .gold:
            return palette.vibrancyActiveGoldFill
        case .coral:
            return palette.coral
        case .danger:
            return palette.danger
        }
    }
}

enum LunarFormatting {
    static func percentString(_ value: Double?) -> String {
        guard let value else { return "--" }
        let rounded = Int(value.rounded())
        return "\(min(100, max(0, rounded)))%"
    }

    static func compactTokens(_ count: Int) -> String {
        compactTokensUppercase(count)
    }

    static func compactTokensUppercase(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped < 1_000 {
            return "\(clamped)"
        }
        let value = Double(clamped)
        if value >= 999_500_000 {
            let billions = value / 1_000_000_000.0
            if billions >= 10.0 {
                return String(format: "%.0fB", billions)
            }
            return stripTrailingZero(String(format: "%.1f", billions)) + "B"
        }
        if value >= 999_500 {
            let millions = value / 1_000_000.0
            if millions >= 10.0 {
                return String(format: "%.0fM", millions)
            }
            return stripTrailingZero(String(format: "%.1f", millions)) + "M"
        }
        let thousands = value / 1_000.0
        if thousands >= 10.0 {
            return String(format: "%.0fK", thousands)
        }
        return stripTrailingZero(String(format: "%.1f", thousands)) + "K"
    }

    private static func stripTrailingZero(_ formatted: String) -> String {
        if formatted.hasSuffix(".0") {
            return String(formatted.dropLast(2))
        }
        return formatted
    }

    static func costString(_ usd: Double?) -> String {
        guard let usd else { return "—" }
        if usd <= 0 {
            return "$0.00"
        }
        if usd < 0.01 {
            return "<$0.01"
        }
        if usd >= 1_000 {
            return String(format: "$%.0f", usd)
        }
        return String(format: "$%.2f", usd)
    }

    static func medianTTFTString(_ ttftMs: Double?) -> String {
        guard let ttftMs else { return "—" }
        if ttftMs >= 1_000 {
            return String(format: "%.1fs", ttftMs / 1_000.0)
        }
        return "\(Int(ttftMs.rounded()))ms"
    }

    static func compactSpeedString(_ tokensPerSecond: Double?) -> String {
        guard let tokensPerSecond, tokensPerSecond > 0 else {
            return "—"
        }
        if tokensPerSecond >= 10 {
            return "\(Int(tokensPerSecond.rounded())) tok/s"
        }
        return String(format: "%.1f tok/s", tokensPerSecond)
    }

    static func effectiveCachedTokens(
        cached: Int?,
        cacheCreation: Int? = nil,
        cacheRead: Int? = nil
    ) -> Int {
        if let cached {
            return cached
        }
        return (cacheRead ?? 0) + (cacheCreation ?? 0)
    }

    static func tokenPairString(
        input: Int?,
        output: Int?,
        cached: Int?,
        cacheCreation: Int? = nil,
        cacheRead: Int? = nil
    ) -> String {
        guard input != nil || output != nil else {
            return "—"
        }
        let inStr = input.map(compactTokens) ?? "—"
        let outStr = output.map(compactTokens) ?? "—"
        let effectiveCache = effectiveCachedTokens(
            cached: cached,
            cacheCreation: cacheCreation,
            cacheRead: cacheRead
        )
        if effectiveCache > 0 {
            return "\(inStr)→\(outStr) · \(compactTokens(effectiveCache))c"
        }
        return "\(inStr)→\(outStr)"
    }

    static func durationString(_ durationMs: Double) -> String {
        if durationMs >= 10_000 {
            return String(format: "%.1fs", durationMs / 1_000.0)
        }
        if durationMs >= 1_000 {
            return String(format: "%.2fs", durationMs / 1_000.0)
        }
        return "\(Int(durationMs.rounded()))ms"
    }

    static func averageTTFTString(_ ttftMs: Double?) -> String {
        guard let ttftMs else { return "—" }
        if ttftMs >= 1_000 {
            return String(format: "%.2fs", ttftMs / 1_000.0)
        }
        return "\(Int(ttftMs.rounded()))ms"
    }

    static func protocolDisplayName(_ protocolKind: RelayProtocol) -> String {
        switch protocolKind {
        case .openAIChatCompletions:
            return "OpenAI Chat Completions"
        case .openAIResponses:
            return "OpenAI Responses"
        case .anthropicMessages:
            return "Anthropic Messages"
        }
    }

    static func transportDisplayName(_ transport: RelayTransport, isStreaming: Bool) -> String {
        switch transport {
        case .websocket:
            return "WebSocket"
        case .http:
            return isStreaming ? "HTTP SSE" : "HTTP"
        }
    }

    static func tpsBasisLabel(_ basis: TokensPerSecondBasis?) -> String? {
        switch basis {
        case .generationWindow:
            return "Gen window"
        case .totalDurationFallback:
            return "Total fallback"
        case .nonStreamingTotalDuration:
            return "Non-stream"
        case nil:
            return nil
        }
    }

    static func shortTimeString(_ date: Date) -> String {
        shortTimeFormatter.string(from: date)
    }

    static func fullTimestampString(_ date: Date) -> String {
        fullTimestampFormatter.string(from: date)
    }

    private static let shortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private static let fullTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    static func ttftString(_ ttftMs: Double?, isStreaming: Bool) -> String {
        guard isStreaming, let ttftMs else {
            return "—"
        }
        if ttftMs >= 1_000 {
            return String(format: "%.2fs", ttftMs / 1_000.0)
        }
        return "\(Int(ttftMs.rounded()))ms"
    }

    static func speedString(_ tokensPerSecond: Double?) -> String {
        guard let tokensPerSecond, tokensPerSecond > 0 else {
            return "—"
        }
        if tokensPerSecond >= 100 {
            return String(format: "%.0f tok/s", tokensPerSecond)
        }
        return String(format: "%.1f tok/s", tokensPerSecond)
    }

    static func elapsedSecondsString(since startedAt: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(startedAt))
        if seconds < 10 {
            return String(format: "%.1fs", seconds)
        }
        return "\(Int(seconds.rounded()))s"
    }

    static func resetCountdownString(for window: ChatGPTQuotaWindow?, now: Date) -> String? {
        guard let window else { return nil }
        let remainingSeconds: TimeInterval?
        if let resetAt = window.resetAt {
            remainingSeconds = resetAt.timeIntervalSince(now)
        } else if let after = window.resetAfterSeconds {
            remainingSeconds = after
        } else {
            remainingSeconds = nil
        }

        guard let remainingSeconds else { return nil }
        if remainingSeconds <= 30 {
            return "Soon"
        }

        let totalMinutes = Int(ceil(remainingSeconds / 60.0))
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    static func resetScheduleString(
        for window: ChatGPTQuotaWindow?,
        now: Date,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        guard let window else { return nil }
        let resetDate: Date?
        if let resetAt = window.resetAt {
            resetDate = resetAt
        } else if let after = window.resetAfterSeconds {
            resetDate = now.addingTimeInterval(after)
        } else {
            resetDate = nil
        }

        guard let resetDate else { return nil }
        let remainingSeconds = resetDate.timeIntervalSince(now)
        if remainingSeconds <= 30 {
            return "Resets soon"
        }

        guard let countdown = resetCountdownString(for: window, now: now) else {
            return nil
        }

        var localCalendar = calendar
        localCalendar.timeZone = timeZone

        let formattedDate = formattedResetDate(
            resetDate,
            now: now,
            calendar: localCalendar,
            timeZone: timeZone
        )
        return "Resets \(formattedDate) · in \(countdown)"
    }

    private static func formattedResetDate(
        _ resetDate: Date,
        now: Date,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = timeZone

        if calendar.isDate(resetDate, inSameDayAs: now) {
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: resetDate)
        }

        let startOfNow = calendar.startOfDay(for: now)
        let startOfReset = calendar.startOfDay(for: resetDate)
        let dayDiff = calendar.dateComponents([.day], from: startOfNow, to: startOfReset).day ?? 0

        if dayDiff > 0 && dayDiff < 7 {
            formatter.dateFormat = "EEE HH:mm"
        } else {
            formatter.dateFormat = "MMM d HH:mm"
        }
        return formatter.string(from: resetDate)
    }

    static func upstreamShortLabel(_ upstream: UpstreamType) -> String {
        switch upstream {
        case .chatGPT:
            return "Codex"
        case .openAI:
            return "OpenAI"
        case .bailian:
            return "Bailian"
        }
    }
}
