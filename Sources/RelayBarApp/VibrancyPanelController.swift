import AppKit
import SwiftUI

private final class FloatingVibrancyPanel: NSPanel {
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

@MainActor
private enum VibrancyMaskFactory {
    /// Generates a 9-slice stretchable continuous squircle mask for `NSVisualEffectView.maskImage`.
    /// Avoiding `layer.cornerRadius` / `material = .popover` prevents macOS 26+ circular-curve
    /// clipping, dark 1px outer rings, and diagonal specular glare artifacts.
    static func makeContinuousSquircleMask(cornerRadius: CGFloat) -> NSImage? {
        let cap = ceil(cornerRadius * 1.55)
        let dimension = cap * 2 + 2
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.black)
            .frame(width: dimension, height: dimension)

        let renderer = ImageRenderer(content: shape)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2.0

        guard let cgImage = renderer.cgImage else {
            return nil
        }

        let maskImage = NSImage(
            cgImage: cgImage,
            size: NSSize(width: dimension, height: dimension)
        )
        maskImage.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        maskImage.resizingMode = .stretch
        return maskImage
    }
}

@MainActor
private final class PanelBackdropContainerView: NSView {
    private let cornerRadius: CGFloat
    private let shadowView = ShadowCutoutView()

    private(set) var cardRect: NSRect = .zero

    init(frame: NSRect, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.masksToBounds = false

        shadowView.frame = bounds
        shadowView.autoresizingMask = [.width, .height]
        addSubview(shadowView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateCardRect(_ rect: NSRect) {
        cardRect = rect
        shadowView.frame = bounds
        shadowView.updateGeometry(
            containerBounds: bounds,
            cardRect: rect,
            cornerRadius: cornerRadius,
            isDark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        )
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        shadowView.updateGeometry(
            containerBounds: bounds,
            cardRect: cardRect,
            cornerRadius: cornerRadius,
            isDark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        )
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard cardRect.contains(point) else {
            return nil
        }
        return super.hitTest(point)
    }
}

/// Renders a soft, natural Lunar-style drop shadow strictly *outside* the continuous squircle
/// card silhouette using an even-odd cutout mask, avoiding both WindowServer's 1px dark
/// window rim (`hasShadow = true`) and any shadow bleed underneath the translucent glass.
@MainActor
private final class ShadowCutoutView: NSView {
    private let shadowLayer = CALayer()
    private let cutoutMaskLayer = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        shadowLayer.masksToBounds = false
        layer?.addSublayer(shadowLayer)

        cutoutMaskLayer.fillRule = .evenOdd
        layer?.mask = cutoutMaskLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    func updateGeometry(
        containerBounds: NSRect,
        cardRect: NSRect,
        cornerRadius: CGFloat,
        isDark: Bool
    ) {
        guard cardRect.width > 0, cardRect.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        shadowLayer.frame = containerBounds
        let cardPath = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: cardRect)
            .cgPath

        shadowLayer.shadowPath = cardPath
        shadowLayer.shadowColor = NSColor(
            srgbRed: 0.112,
            green: 0.110,
            blue: 0.120,
            alpha: 1.0
        ).cgColor
        shadowLayer.shadowOpacity = isDark ? 0.50 : 0.20
        shadowLayer.shadowRadius = 8
        shadowLayer.shadowOffset = CGSize(width: 0, height: -6)

        let cutout = CGMutablePath()
        cutout.addRect(containerBounds)
        cutout.addPath(cardPath)
        cutoutMaskLayer.frame = containerBounds
        cutoutMaskLayer.path = cutout

        CATransaction.commit()
    }
}

@MainActor
final class VibrancyPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 324
    static let cornerRadius: CGFloat = 18
    private static let minPanelHeight: CGFloat = 200
    private static let maxPanelHeight: CGFloat = 620
    private static let shadowHorizontalPadding: CGFloat = 20
    private static let shadowTopPadding: CGFloat = 10
    private static let shadowBottomPadding: CGFloat = 26
    private static let horizontalScreenMargin: CGFloat = 8
    private static let verticalGapBelowMenuBar: CGFloat = 6
    private static let resignReopenDebounceSeconds: TimeInterval = 0.18

    private let viewModel: AppViewModel
    private let onOpenMainWindow: (MainWindowTab) -> Void
    private let onQuit: () -> Void

    private var panel: FloatingVibrancyPanel?
    private var containerView: PanelBackdropContainerView?
    private var effectView: NSVisualEffectView?
    private var hostingView: NSHostingView<MenuBarPanelView>?
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private weak var anchorButton: NSStatusBarButton?

    private var currentHeight: CGFloat = 380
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
        return NSRect(
            x: windowFrame.minX + Self.shadowHorizontalPadding,
            y: windowFrame.minY + Self.shadowBottomPadding,
            width: Self.panelWidth,
            height: currentHeight
        )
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
            panel.makeKeyAndOrderFront(nil)
            installOutsideClickMonitors()
        } else {
            panel.orderFrontRegardless()
        }
        containerView?.updateCardRect(cardRectInContainer(height: currentHeight))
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
        NSSize(
            width: Self.panelWidth + Self.shadowHorizontalPadding * 2,
            height: cardHeight + Self.shadowTopPadding + Self.shadowBottomPadding
        )
    }

    private func cardRectInContainer(height: CGFloat) -> NSRect {
        NSRect(
            x: Self.shadowHorizontalPadding,
            y: Self.shadowBottomPadding,
            width: Self.panelWidth,
            height: height
        )
    }

    private func ensurePanel() -> FloatingVibrancyPanel {
        if let existing = panel {
            return existing
        }

        let initialWindowSize = windowSize(forCardHeight: currentHeight)
        let initialRect = NSRect(origin: .zero, size: initialWindowSize)
        let panel = FloatingVibrancyPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Disable WindowServer shadow so macOS 26+ does not draw a hard 1px outer window rim;
        // PanelBackdropContainerView renders Lunar's soft outer shadow instead.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.contentMinSize = windowSize(forCardHeight: Self.minPanelHeight)
        panel.contentMaxSize = windowSize(forCardHeight: Self.maxPanelHeight)
        panel.delegate = self
        panel.onEscapeKey = { [weak self] in
            self?.dismiss(recordResignTimestamp: false)
        }

        let container = PanelBackdropContainerView(
            frame: NSRect(origin: .zero, size: initialWindowSize),
            cornerRadius: Self.cornerRadius
        )
        container.autoresizingMask = [.width, .height]

        let cardRect = cardRectInContainer(height: currentHeight)
        let visualEffect = NSVisualEffectView(frame: cardRect)
        visualEffect.material = .menu
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.maskImage = VibrancyMaskFactory.makeContinuousSquircleMask(
            cornerRadius: Self.cornerRadius
        )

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

        // Avoid HiDPI NSHostingView constraint-loop crashes inside floating NSPanel:
        // host inside NSVisualEffectView with sizingOptions = [], safeAreaRegions = [],
        // and autoresizingMask instead of Auto Layout constraints.
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.safeAreaRegions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        hostingView.frame = visualEffect.bounds

        visualEffect.addSubview(hostingView)
        container.addSubview(visualEffect)
        container.updateCardRect(cardRect)
        panel.contentView = container

        self.panel = panel
        self.containerView = container
        self.effectView = visualEffect
        self.hostingView = hostingView
        return panel
    }

    private func applyMeasuredHeight(_ measuredHeight: CGFloat) {
        guard measuredHeight.isFinite, measuredHeight > 1 else { return }
        let clamped = min(Self.maxPanelHeight, max(Self.minPanelHeight, ceil(measuredHeight)))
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

        var cardX = buttonRectInScreen.midX - Self.panelWidth / 2
        let minX = visibleFrame.minX + Self.horizontalScreenMargin
        let maxX = visibleFrame.maxX - Self.panelWidth - Self.horizontalScreenMargin
        cardX = min(max(cardX, minX), maxX)

        let cardTopY = min(buttonRectInScreen.minY, visibleFrame.maxY) - Self.verticalGapBelowMenuBar
        let cardY = max(visibleFrame.minY + Self.horizontalScreenMargin, cardTopY - height)

        let targetWindowSize = windowSize(forCardHeight: height)
        let targetFrame = NSRect(
            x: round(cardX - Self.shadowHorizontalPadding),
            y: round(cardY - Self.shadowBottomPadding),
            width: targetWindowSize.width,
            height: targetWindowSize.height
        )
        panel.setFrame(targetFrame, display: true)
        layoutSubviews(forCardHeight: height)
    }

    private func layoutSubviews(forCardHeight height: CGFloat) {
        let winSize = windowSize(forCardHeight: height)
        let cardRect = cardRectInContainer(height: height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let containerView {
            containerView.frame = NSRect(origin: .zero, size: winSize)
            containerView.updateCardRect(cardRect)
        }
        if let effectView, let hostingView {
            effectView.frame = cardRect
            hostingView.frame = effectView.bounds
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
                let cardRect = self.cardRectInContainer(height: self.currentHeight)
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
