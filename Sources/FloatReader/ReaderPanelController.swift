import AppKit
import SwiftUI

private final class ReaderPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class ReaderHostingView<Content: View>: NSHostingView<Content> {
    // Full-size titlebar content should genuinely occupy the entire window.
    // NSHostingView otherwise reserves the titlebar safe area even when the
    // SwiftUI root calls ignoresSafeArea().
    override var safeAreaInsets: NSEdgeInsets { NSEdgeInsets() }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        super.draw(dirtyRect)
    }
}

/// Owns the reader's floating native panel and keeps window behavior separate
/// from the SwiftUI reading surface.
@MainActor
final class ReaderPanelController: NSWindowController, NSWindowDelegate {
    private static let frameAutosaveName = "FloatReader.ReaderPanel"

    private let state: AppState

    init(state: AppState) {
        self.state = state

        let panel = ReaderPanel(
            contentRect: Self.defaultFrame(),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hostingView = ReaderHostingView(
            rootView: ReaderRootView(state: state)
        )
        hostingView.sizingOptions = []
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.isOpaque = false
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        hostingView.layerContentsRedrawPolicy = .onSetNeedsDisplay

        panel.title = "FloatReader"
        panel.contentView = hostingView
        panel.minSize = NSSize(width: 160, height: 48)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.titlebarSeparatorStyle = .none
        panel.toolbarStyle = .unifiedCompact

        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.allowsConcurrentViewDrawing = false
        panel.preservesContentDuringLiveResize = false

        if !panel.setFrameUsingName(Self.frameAutosaveName) {
            panel.setFrame(Self.defaultFrame(), display: false)
        }
        panel.setFrameAutosaveName(Self.frameAutosaveName)

        super.init(window: panel)

        panel.delegate = self
        state.panelController = self

        // Mouse pass-through is intentionally never restored from disk. This
        // guarantees that every cold launch begins in an interactive state.
        panel.ignoresMouseEvents = false
        applyWindowState()
        constrainWindowToVisibleScreensIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Applies the three independent window preferences without changing the
    /// user's saved frame.
    func applyWindowState() {
        guard let panel = window as? NSPanel else { return }

        panel.level = state.alwaysOnTop ? .floating : .normal
        panel.isFloatingPanel = state.alwaysOnTop
        panel.ignoresMouseEvents = state.clickThrough
        panel.hasShadow = state.backgroundOpacity > 0.001
        panel.invalidateShadow()

        let hidesWindowControls = state.isChromeHidden
        panel.standardWindowButton(.closeButton)?.isHidden = hidesWindowControls
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = hidesWindowControls
        panel.standardWindowButton(.zoomButton)?.isHidden = hidesWindowControls

        if state.appearsOnAllSpaces {
            panel.collectionBehavior = [
                .canJoinAllSpaces,
                .fullScreenAuxiliary,
                .participatesInCycle,
            ]
        } else {
            panel.collectionBehavior = [
                .managed,
                .participatesInCycle,
            ]
        }
    }

    func showReader(makeKey: Bool) {
        guard let panel = window as? NSPanel else { return }

        state.isReaderVisible = true
        applyWindowState()
        constrainWindowToVisibleScreensIfNeeded()

        if makeKey && !state.clickThrough {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    func hideReader() {
        state.isReaderVisible = false
        window?.orderOut(nil)
    }

    /// Brings an off-screen saved window back onto the current display while
    /// preserving its size wherever possible.
    func restoreToVisibleScreen() {
        guard let panel = window as? NSPanel else { return }
        let targetScreen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let visibleFrame = targetScreen?.visibleFrame else { return }

        var frame = panel.frame
        frame.size.width = min(max(frame.width, panel.minSize.width), visibleFrame.width)
        frame.size.height = min(max(frame.height, panel.minSize.height), visibleFrame.height)
        frame.origin.x = min(max(frame.minX, visibleFrame.minX), visibleFrame.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, visibleFrame.minY), visibleFrame.maxY - frame.height)

        panel.setFrame(frame, display: true, animate: panel.isVisible)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hideReader()
        return false
    }

    private func constrainWindowToVisibleScreensIfNeeded() {
        guard let panel = window as? NSPanel else { return }
        let hasVisibleGrabArea = NSScreen.screens.contains { screen in
            let intersection = panel.frame.intersection(screen.visibleFrame)
            return intersection.width >= 80 && intersection.height >= 44
        }

        if !hasVisibleGrabArea {
            restoreToVisibleScreen()
        }
    }

    private static func defaultFrame() -> NSRect {
        guard let visibleFrame = NSScreen.main?.visibleFrame else {
            return NSRect(x: 180, y: 160, width: 540, height: 700)
        }

        let width = min(540, max(540, visibleFrame.width * 0.42))
        let height = min(700, max(420, visibleFrame.height * 0.78))
        return NSRect(
            x: visibleFrame.maxX - width - 36,
            y: visibleFrame.midY - height / 2,
            width: width,
            height: height
        )
    }
}
