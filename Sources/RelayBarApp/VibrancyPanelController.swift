import AppKit
import SwiftUI

private final class FloatingVibrancyPanel: NSPanel {
    var onEscapeKey: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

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
final class VibrancyPanelController: NSObject, NSWindowDelegate {
    static let panelWidth: CGFloat = 344
    private static let minPanelHeight: CGFloat = 200
    private static let maxPanelHeight: CGFloat = 620
    private static let cornerRadius: CGFloat = 16
    private static let horizontalScreenMargin: CGFloat = 8
    private static let verticalGapBelowMenuBar: CGFloat = 6
    private static let resignReopenDebounceSeconds: TimeInterval = 0.18

    private let viewModel: AppViewModel
    private let onOpenMainWindow: (MainWindowTab) -> Void
    private let onQuit: () -> Void

    private var panel: FloatingVibrancyPanel?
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
        panel?.frame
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
        panel.invalidateShadow()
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

    private func ensurePanel() -> FloatingVibrancyPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: currentHeight)
        let panel = FloatingVibrancyPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovable = false
        panel.contentMinSize = NSSize(width: Self.panelWidth, height: Self.minPanelHeight)
        panel.contentMaxSize = NSSize(width: Self.panelWidth, height: Self.maxPanelHeight)
        panel.delegate = self
        panel.onEscapeKey = { [weak self] in
            self?.dismiss(recordResignTimestamp: false)
        }

        let visualEffect = NSVisualEffectView(frame: NSRect(origin: .zero, size: initialRect.size))
        visualEffect.material = .underWindowBackground
        visualEffect.blendingMode = .behindWindow
        visualEffect.state = .active
        visualEffect.autoresizingMask = [.width, .height]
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
        panel.contentView = visualEffect

        self.panel = panel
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

        panel.contentMinSize = NSSize(width: Self.panelWidth, height: clamped)
        panel.contentMaxSize = NSSize(width: Self.panelWidth, height: clamped)

        if let button = anchorButton, panel.isVisible {
            positionPanel(panel, relativeTo: button, height: clamped)
        } else {
            var frame = panel.frame
            let topY = frame.maxY
            frame.size = NSSize(width: Self.panelWidth, height: clamped)
            frame.origin.y = topY - clamped
            panel.setFrame(frame, display: true)
        }

        if let effectView, let hostingView {
            effectView.frame = NSRect(origin: .zero, size: NSSize(width: Self.panelWidth, height: clamped))
            hostingView.frame = effectView.bounds
        }
        panel.invalidateShadow()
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

        var x = buttonRectInScreen.midX - Self.panelWidth / 2
        let minX = visibleFrame.minX + Self.horizontalScreenMargin
        let maxX = visibleFrame.maxX - Self.panelWidth - Self.horizontalScreenMargin
        x = min(max(x, minX), maxX)

        let topY = min(buttonRectInScreen.minY, visibleFrame.maxY) - Self.verticalGapBelowMenuBar
        let y = max(visibleFrame.minY + Self.horizontalScreenMargin, topY - height)

        let targetFrame = NSRect(
            x: round(x),
            y: round(y),
            width: Self.panelWidth,
            height: height
        )
        panel.setFrame(targetFrame, display: true)
        if let effectView, let hostingView {
            effectView.frame = NSRect(origin: .zero, size: targetFrame.size)
            hostingView.frame = effectView.bounds
        }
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
                if let frame = self.panel?.frame, !frame.contains(mouseLocation) {
                    self.dismiss(recordResignTimestamp: true)
                }
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isVisible else { return event }
            if event.window === self.panel {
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
