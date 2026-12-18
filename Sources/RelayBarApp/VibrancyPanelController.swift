import AppKit
import QuartzCore
import SwiftUI

/// Geometry constants for borderless floating vibrancy panels with soft outer cutout drop shadows.
/// Matches Lunar / Yuin's proven macOS 26+ vibrancy shell metrics.
enum LunarVibrancyMetrics {
    static let panelWidth: CGFloat = 320
    static let cornerRadius: CGFloat = 18
    static let minPanelHeight: CGFloat = 160
    static let maxPanelHeight: CGFloat = 620
    static let shadowHorizontalPadding: CGFloat = 22
    static let shadowTopPadding: CGFloat = 12
    static let shadowBottomPadding: CGFloat = 28
    static let shadowRadius: CGFloat = 10
    static let shadowOffset = CGSize(width: 0, height: -6)
    static let nsShadowColor = NSColor(srgbRed: 0.112, green: 0.110, blue: 0.120, alpha: 1.0)

    static func paddedPanelSize(for cardSize: NSSize) -> NSSize {
        NSSize(
            width: cardSize.width + shadowHorizontalPadding * 2,
            height: cardSize.height + shadowTopPadding + shadowBottomPadding
        )
    }

    static func cardRect(in containerSize: NSSize) -> NSRect {
        NSRect(
            x: shadowHorizontalPadding,
            y: shadowBottomPadding,
            width: max(0, containerSize.width - shadowHorizontalPadding * 2),
            height: max(0, containerSize.height - shadowTopPadding - shadowBottomPadding)
        )
    }

    static func screenCardRect(for panelFrame: NSRect) -> NSRect {
        NSRect(
            x: panelFrame.minX + shadowHorizontalPadding,
            y: panelFrame.minY + shadowBottomPadding,
            width: max(0, panelFrame.width - shadowHorizontalPadding * 2),
            height: max(0, panelFrame.height - shadowTopPadding - shadowBottomPadding)
        )
    }

    static func panelOrigin(forCardOrigin cardOrigin: NSPoint) -> NSPoint {
        NSPoint(
            x: cardOrigin.x - shadowHorizontalPadding,
            y: cardOrigin.y - shadowBottomPadding
        )
    }
}

final class FloatingVibrancyPanel: NSPanel {
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    override func cancelOperation(_ sender: Any?) {
        onEscapeKey?()
    }
}

/// Renders a soft outer drop shadow strictly outside `cardRect` via an `.evenOdd` cutout mask
/// so borderless panels can disable WindowServer's `hasShadow` rim without muddying vibrancy glass.
@MainActor
final class LunarCutoutShadowView: NSView {
    let cornerRadius: CGFloat
    let shadowLayer = CAShapeLayer()
    let cutoutMaskLayer = CAShapeLayer()

    init(frame frameRect: NSRect, cornerRadius: CGFloat = LunarVibrancyMetrics.cornerRadius) {
        self.cornerRadius = cornerRadius
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]

        let hostLayer = CALayer()
        hostLayer.masksToBounds = false
        hostLayer.backgroundColor = nil

        shadowLayer.masksToBounds = false
        shadowLayer.backgroundColor = nil
        shadowLayer.fillColor = LunarVibrancyMetrics.nsShadowColor.cgColor
        shadowLayer.shadowRadius = LunarVibrancyMetrics.shadowRadius
        shadowLayer.shadowOffset = LunarVibrancyMetrics.shadowOffset
        hostLayer.addSublayer(shadowLayer)

        cutoutMaskLayer.fillRule = .evenOdd
        hostLayer.mask = cutoutMaskLayer

        // Assign layer before enabling wantsLayer so AppKit treats this as a layer-hosting view.
        self.layer = hostLayer
        self.wantsLayer = true
        updateShadowGeometry()
        updateShadowAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        updateShadowGeometry()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShadowAppearance()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = scale
        shadowLayer.contentsScale = scale
        cutoutMaskLayer.contentsScale = scale
        CATransaction.commit()
    }

    func updateShadowGeometry() {
        let cardRect = LunarVibrancyMetrics.cardRect(in: bounds.size)
        guard cardRect.width > 1, cardRect.height > 1 else { return }

        let cardPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: cardRect)
            .cgPath
        // Inset the caster's fill strictly inside cardRect so anti-aliased fill edges never bleed
        // past the .evenOdd cutout while shadowPath casts from the exact continuous squircle contour.
        let insetRect = cardRect.insetBy(dx: 0.5, dy: 0.5)
        let insetPath = RoundedRectangle(cornerRadius: max(0, cornerRadius - 0.5), style: .continuous)
            .path(in: insetRect)
            .cgPath
        let cutoutPath = CGMutablePath()
        cutoutPath.addRect(bounds)
        cutoutPath.addPath(cardPath)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.frame = bounds
        shadowLayer.frame = bounds
        shadowLayer.path = insetPath
        shadowLayer.shadowPath = cardPath
        cutoutMaskLayer.frame = bounds
        cutoutMaskLayer.path = cutoutPath
        CATransaction.commit()
    }

    func updateShadowAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowLayer.shadowColor = LunarVibrancyMetrics.nsShadowColor.cgColor
        shadowLayer.shadowOpacity = isDark ? 0.48 : 0.22
        CATransaction.commit()
    }
}

/// Hosts an `.evenOdd` outer shadow backing view behind a 9-slice continuous-squircle
/// `NSVisualEffectView` and scopes hit-testing strictly to `cardRect`.
@MainActor
final class LunarFloatingVibrancyContainerView: NSView {
    let cornerRadius: CGFloat
    let shadowView: LunarCutoutShadowView
    let effectView: NSVisualEffectView
    let hostingView: NSView

    var cardRect: NSRect {
        LunarVibrancyMetrics.cardRect(in: bounds.size)
    }

    init<Content: View>(
        cardSize: NSSize,
        material: NSVisualEffectView.Material = .underWindowBackground,
        cornerRadius: CGFloat = LunarVibrancyMetrics.cornerRadius,
        rootView: Content
    ) {
        self.cornerRadius = cornerRadius
        let totalSize = LunarVibrancyMetrics.paddedPanelSize(for: cardSize)
        let initialBounds = NSRect(origin: .zero, size: totalSize)
        let initialCardRect = LunarVibrancyMetrics.cardRect(in: totalSize)

        self.shadowView = LunarCutoutShadowView(frame: initialBounds, cornerRadius: cornerRadius)

        let effect = NSVisualEffectView(frame: initialCardRect)
        effect.material = material
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.stretchableContinuousMask(radius: cornerRadius)
        self.effectView = effect

        // Avoid HiDPI NSHostingView constraint-loop crashes inside floating NSPanel:
        // host inside NSVisualEffectView with sizingOptions = [], safeAreaRegions = [],
        // and autoresizingMask instead of Auto Layout constraints.
        let hosting = NSHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = effect.bounds
        hosting.autoresizingMask = [.width, .height]
        effect.addSubview(hosting)
        self.hostingView = hosting

        super.init(frame: initialBounds)
        autoresizingMask = [.width, .height]
        addSubview(shadowView)
        addSubview(effectView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        shadowView.frame = bounds
        shadowView.updateShadowGeometry()
        effectView.frame = cardRect
        hostingView.frame = effectView.bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let localPoint = convert(point, from: superview)
        guard cardRect.contains(localPoint) else { return nil }
        return super.hitTest(point)
    }

    /// 9-slice continuous squircle mask whose cap insets cover the full superellipse corner curve
    /// (~1.55x radius) so corners stay identical to SwiftUI's continuous rounded rectangle.
    static func stretchableContinuousMask(radius: CGFloat) -> NSImage {
        let cap = ceil(radius * 1.55)
        let side = cap * 2 + 4
        let size = NSSize(width: side, height: side)
        let renderer = ImageRenderer(
            content: RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.black)
                .frame(width: side, height: side)
        )
        renderer.scale = max(2.0, NSScreen.main?.backingScaleFactor ?? 2.0)

        let image: NSImage
        if let cgImage = renderer.cgImage {
            image = NSImage(cgImage: cgImage, size: size)
        } else {
            image = NSImage(size: size, flipped: false) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                let layer = CALayer()
                layer.frame = CGRect(origin: .zero, size: size)
                layer.backgroundColor = NSColor.black.cgColor
                layer.cornerRadius = radius
                layer.cornerCurve = .continuous
                layer.render(in: context)
                return true
            }
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        return image
    }
}

@MainActor
final class VibrancyPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = LunarVibrancyMetrics.panelWidth
    static let cornerRadius: CGFloat = LunarVibrancyMetrics.cornerRadius
    private static let horizontalScreenMargin: CGFloat = 8
    private static let verticalGapBelowMenuBar: CGFloat = 6
    private static let resignReopenDebounceSeconds: TimeInterval = 0.18

    private let viewModel: AppViewModel
    private let onOpenMainWindow: (MainWindowTab) -> Void
    private let onQuit: () -> Void

    private(set) var panel: FloatingVibrancyPanel?
    private(set) var containerView: LunarFloatingVibrancyContainerView?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private weak var anchorButton: NSStatusBarButton?

    private var currentHeight: CGFloat = 340
    private var lastResignDismissAt: TimeInterval = 0
    private var suppressResignDismiss: Bool = false

    init(
        viewModel: AppViewModel,
        onOpenMainWindow: @escaping (MainWindowTab) -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.onOpenMainWindow = onOpenMainWindow
        self.onQuit = onQuit
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var panelFrame: NSRect? {
        guard let windowFrame = panel?.frame else { return nil }
        return LunarVibrancyMetrics.screenCardRect(for: windowFrame)
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        if isVisible {
            dismiss(recordResignTimestamp: false)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        if now - lastResignDismissAt < Self.resignReopenDebounceSeconds {
            return
        }

        show(relativeTo: button, activateKey: true)
    }

    func show(relativeTo button: NSStatusBarButton, activateKey: Bool = true) {
        anchorButton = button
        suppressResignDismiss = !activateKey

        let panel = ensurePanel()
        panel.appearance = NSApp.appearance

        positionPanel(panel, relativeTo: button, height: currentHeight)
        viewModel.setPanelVisible(true)

        if activateKey {
            panel.orderFrontRegardless()
            panel.makeKey()
            installOutsideClickMonitors()
        } else {
            panel.orderFrontRegardless()
        }
        containerView?.shadowView.updateShadowGeometry()
        containerView?.shadowView.updateShadowAppearance()
    }

    func dismiss(recordResignTimestamp: Bool = false) {
        removeOutsideClickMonitors()
        suppressResignDismiss = false
        viewModel.setPanelVisible(false)

        if recordResignTimestamp {
            lastResignDismissAt = ProcessInfo.processInfo.systemUptime
        }

        panel?.orderOut(nil)
    }

    // MARK: - Panel Construction

    private func windowSize(forCardHeight cardHeight: CGFloat) -> NSSize {
        LunarVibrancyMetrics.paddedPanelSize(
            for: NSSize(width: Self.panelWidth, height: cardHeight)
        )
    }

    @discardableResult
    func ensurePanel() -> FloatingVibrancyPanel {
        if let existing = panel {
            return existing
        }

        let initialCardSize = NSSize(width: Self.panelWidth, height: currentHeight)
        let initialWindowSize = LunarVibrancyMetrics.paddedPanelSize(for: initialCardSize)
        let initialRect = NSRect(origin: .zero, size: initialWindowSize)

        let panel = FloatingVibrancyPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Disable WindowServer shadow so macOS 26+ does not draw a hard 1px outer window rim;
        // LunarCutoutShadowView renders Lunar's soft outer shadow instead.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.contentMinSize = windowSize(forCardHeight: LunarVibrancyMetrics.minPanelHeight)
        panel.contentMaxSize = windowSize(forCardHeight: LunarVibrancyMetrics.maxPanelHeight)
        panel.delegate = self
        panel.onEscapeKey = { [weak self] in
            self?.dismiss(recordResignTimestamp: false)
        }

        let rootView = MenuBarPanelView(
            viewModel: viewModel,
            onOpenMainWindow: { [weak self] tab in
                self?.dismiss(recordResignTimestamp: false)
                self?.onOpenMainWindow(tab)
            },
            onQuit: { [weak self] in
                self?.dismiss(recordResignTimestamp: false)
                self?.onQuit()
            },
            onContentHeightChange: { [weak self] measuredHeight in
                self?.applyMeasuredHeight(measuredHeight)
            }
        )

        let container = LunarFloatingVibrancyContainerView(
            cardSize: initialCardSize,
            material: .underWindowBackground,
            cornerRadius: Self.cornerRadius,
            rootView: rootView
        )
        panel.contentView = container

        self.panel = panel
        self.containerView = container
        return panel
    }

    private func applyMeasuredHeight(_ measuredHeight: CGFloat) {
        guard measuredHeight.isFinite, measuredHeight > 1 else { return }
        let clamped = min(
            LunarVibrancyMetrics.maxPanelHeight,
            max(LunarVibrancyMetrics.minPanelHeight, ceil(measuredHeight))
        )
        guard abs(clamped - currentHeight) >= 1 else { return }

        currentHeight = clamped
        guard let panel else { return }

        let targetWindowSize = windowSize(forCardHeight: clamped)
        panel.contentMinSize = targetWindowSize
        panel.contentMaxSize = targetWindowSize

        if let button = anchorButton, panel.isVisible {
            positionPanel(panel, relativeTo: button, height: clamped)
        } else {
            var frame = panel.frame
            let topY = frame.maxY
            frame.size = targetWindowSize
            frame.origin.y = topY - targetWindowSize.height
            panel.setFrame(frame, display: true)
            layoutSubviews(forCardHeight: clamped)
        }
    }

    private func positionPanel(
        _ panel: NSPanel,
        relativeTo button: NSStatusBarButton,
        height: CGFloat
    ) {
        guard let buttonWindow = button.window else { return }
        let buttonRectInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        var cardX = round(buttonRectInScreen.midX - Self.panelWidth / 2)
        let minX = visibleFrame.minX + Self.horizontalScreenMargin
        let maxX = visibleFrame.maxX - Self.panelWidth - Self.horizontalScreenMargin
        cardX = min(max(cardX, minX), maxX)

        let cardTopY = min(buttonRectInScreen.minY, visibleFrame.maxY) - Self.verticalGapBelowMenuBar
        let cardY = round(max(visibleFrame.minY + Self.horizontalScreenMargin, cardTopY - height))

        let origin = LunarVibrancyMetrics.panelOrigin(forCardOrigin: NSPoint(x: cardX, y: cardY))
        let targetWindowSize = windowSize(forCardHeight: height)
        panel.setFrame(NSRect(origin: origin, size: targetWindowSize), display: true)
        layoutSubviews(forCardHeight: height)
    }

    private func layoutSubviews(forCardHeight height: CGFloat) {
        let winSize = windowSize(forCardHeight: height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let containerView {
            containerView.frame = NSRect(origin: .zero, size: winSize)
            containerView.layout()
        }
        CATransaction.commit()
    }

    // MARK: - Transient Dismissal

    private func installOutsideClickMonitors() {
        removeOutsideClickMonitors()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                let mouseLocation = NSEvent.mouseLocation
                if let cardFrame = self.panelFrame, !cardFrame.contains(mouseLocation) {
                    self.dismiss(recordResignTimestamp: true)
                }
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.window === self.panel {
                let cardRect = LunarVibrancyMetrics.cardRect(
                    in: self.panel?.frame.size ?? .zero
                )
                if cardRect.contains(event.locationInWindow) {
                    return event
                }
                self.dismiss(recordResignTimestamp: true)
                return event
            }
            if let anchorWindow = self.anchorButton?.window, event.window === anchorWindow {
                return event
            }
            self.dismiss(recordResignTimestamp: true)
            return event
        }
    }

    private func removeOutsideClickMonitors() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, self.isVisible, !self.suppressResignDismiss else { return }
            self.dismiss(recordResignTimestamp: true)
        }
    }
}
