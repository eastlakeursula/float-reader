import AppKit
import SwiftUI

struct ReaderTextView: NSViewRepresentable {
    let text: String
    @Binding var progress: Double
    let fontSize: Double
    let lineSpacing: Double
    let horizontalPadding: Double
    let pageCommand: ReaderPageCommand?

    func makeCoordinator() -> Coordinator {
        Coordinator(progress: $progress)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = TransparentReaderClipView()
        scrollView.contentView = clipView
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        enforceScrollerPolicy(on: scrollView)
        scrollView.verticalScrollElasticity = .automatic
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.wantsLayer = true
        scrollView.layer?.isOpaque = false
        scrollView.layer?.backgroundColor = NSColor.clear.cgColor
        scrollView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        scrollView.canDrawConcurrently = false
        clipView.wantsLayer = true
        clipView.layer?.isOpaque = false
        clipView.layer?.backgroundColor = NSColor.clear.cgColor
        clipView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipView.canDrawConcurrently = false

        let textView = PagingTextView(
            frame: NSRect(x: 0, y: 0, width: 600, height: 400)
        )
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainer?.lineFragmentPadding = 0
        textView.wantsLayer = true
        textView.layer?.isOpaque = false
        textView.layer?.backgroundColor = NSColor.clear.cgColor
        textView.layerContentsRedrawPolicy = .onSetNeedsDisplay
        textView.canDrawConcurrently = false

        context.coordinator.attach(textView: textView, scrollView: scrollView)
        textView.pageHandler = { [weak coordinator = context.coordinator] direction in
            coordinator?.performPage(direction)
        }
        scrollView.documentView = textView

        NotificationCenter.default.addObserver(
            context.coordinator,
            selector: #selector(Coordinator.clipViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        enforceScrollerPolicy(on: scrollView)
        guard let textView = scrollView.documentView as? PagingTextView else { return }

        let coordinator = context.coordinator
        coordinator.progress = $progress

        let textChanged = coordinator.lastText != text
        let styleChanged = coordinator.lastFontSize != fontSize
            || coordinator.lastLineSpacing != lineSpacing
            || coordinator.lastHorizontalPadding != horizontalPadding

        if textChanged || styleChanged {
            let progressToRestore = textChanged ? progress : coordinator.normalizedProgress()

            coordinator.isApplyingScroll = true
            applyTextAndStyle(to: textView)
            (scrollView.contentView as? TransparentReaderClipView)?
                .synchronizeDocumentLayout(force: true)
            coordinator.isApplyingScroll = false

            coordinator.lastText = text
            coordinator.lastFontSize = fontSize
            coordinator.lastLineSpacing = lineSpacing
            coordinator.lastHorizontalPadding = horizontalPadding
            coordinator.scheduleScroll(to: progressToRestore)
        } else {
            let visibleProgress = coordinator.normalizedProgress()
            let cameFromScrollView = abs(progress - coordinator.lastReportedProgress) < 0.001
            if !cameFromScrollView, abs(progress - visibleProgress) > 0.01 {
                coordinator.scheduleScroll(to: progress)
            }
        }

        if let command = pageCommand, command.id != coordinator.lastPageCommandID {
            coordinator.lastPageCommandID = command.id
            DispatchQueue.main.async { [weak coordinator] in
                coordinator?.performPage(command.direction)
            }
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(
            coordinator,
            name: NSView.boundsDidChangeNotification,
            object: nsView.contentView
        )
        coordinator.pendingProgressUpdate?.cancel()
        coordinator.pendingScroll?.cancel()
    }

    private func enforceScrollerPolicy(on scrollView: NSScrollView) {
        // The footer already exposes reading progress and page navigation. Do
        // not create native scrollers: AppKit can reveal an overlay scroller
        // when the user session becomes active after unlocking the Mac, which
        // leaves unwanted chrome over a fully transparent reading surface.
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
    }

    private func applyTextAndStyle(to textView: NSTextView) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = max(2, lineSpacing * 0.45)
        paragraphStyle.lineBreakMode = .byWordWrapping
        paragraphStyle.hyphenationFactor = 0

        let font = NSFont(name: "New York", size: fontSize)
            ?? NSFont.systemFont(ofSize: fontSize, weight: .regular)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle,
        ]

        textView.textContainerInset = NSSize(
            width: horizontalPadding,
            height: min(18, max(8, horizontalPadding * 0.35))
        )
        textView.defaultParagraphStyle = paragraphStyle
        textView.typingAttributes = attributes

        let selectedRanges = textView.selectedRanges
        textView.textStorage?.beginEditing()
        textView.textStorage?.setAttributedString(
            NSAttributedString(string: text, attributes: attributes)
        )
        textView.textStorage?.endEditing()

        if !text.isEmpty {
            let validRanges = selectedRanges.compactMap { value -> NSValue? in
                var range = value.rangeValue
                guard range.location <= (text as NSString).length else { return nil }
                range.length = min(range.length, (text as NSString).length - range.location)
                return NSValue(range: range)
            }
            if !validRanges.isEmpty {
                textView.selectedRanges = validRanges
            }
        }

        if let textContainer = textView.textContainer {
            textView.layoutManager?.ensureLayout(for: textContainer)
        }
    }

    final class Coordinator: NSObject {
        var progress: Binding<Double>
        weak var textView: PagingTextView?
        weak var scrollView: NSScrollView?

        var lastText: String?
        var lastFontSize: Double?
        var lastLineSpacing: Double?
        var lastHorizontalPadding: Double?
        var lastPageCommandID: UUID?
        var lastReportedProgress = -1.0
        var isApplyingScroll = false
        var pendingProgressUpdate: DispatchWorkItem?
        var pendingScroll: DispatchWorkItem?

        init(progress: Binding<Double>) {
            self.progress = progress
        }

        func attach(textView: PagingTextView, scrollView: NSScrollView) {
            self.textView = textView
            self.scrollView = scrollView
        }

        @objc func clipViewBoundsDidChange(_ notification: Notification) {
            // The reader sits over a transparent visual-effect background.
            // Redraw the newly visible text instead of letting AppKit reuse
            // pixels from the previous scroll position, which causes trails.
            if let textView, let scrollView {
                let visibleTextRect = textView
                    .convert(scrollView.contentView.bounds, from: scrollView.contentView)
                    .insetBy(dx: -2, dy: -2)
                textView.setNeedsDisplay(visibleTextRect)
                scrollView.contentView.setNeedsDisplay(scrollView.contentView.bounds)
                textView.displayIfNeeded()
                scrollView.contentView.displayIfNeeded()
            }

            guard !isApplyingScroll else { return }

            let newProgress = normalizedProgress()
            lastReportedProgress = newProgress
            pendingProgressUpdate?.cancel()

            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if abs(self.progress.wrappedValue - newProgress) > 0.0005 {
                    self.progress.wrappedValue = newProgress
                }
            }
            pendingProgressUpdate = workItem
            DispatchQueue.main.async(execute: workItem)
        }

        func normalizedProgress() -> Double {
            guard let scrollView else { return 0 }
            let viewportHeight = scrollView.contentView.bounds.height
            let documentHeight = scrollView.documentView?.bounds.height ?? 0
            let maximumOffset = max(documentHeight - viewportHeight, 0)
            guard maximumOffset > 0 else { return 0 }
            return min(max(scrollView.contentView.bounds.minY / maximumOffset, 0), 1)
        }

        func scheduleScroll(to requestedProgress: Double) {
            pendingScroll?.cancel()
            let targetProgress = min(max(requestedProgress, 0), 1)
            let workItem = DispatchWorkItem { [weak self] in
                self?.scroll(to: targetProgress)
            }
            pendingScroll = workItem
            DispatchQueue.main.async(execute: workItem)
        }

        func scroll(to targetProgress: Double) {
            guard let scrollView else { return }

            textView?.layoutManager?.ensureLayout(for: textView?.textContainer ?? NSTextContainer())
            scrollView.documentView?.layoutSubtreeIfNeeded()

            let viewportHeight = scrollView.contentView.bounds.height
            let documentHeight = scrollView.documentView?.bounds.height ?? 0
            let maximumOffset = max(documentHeight - viewportHeight, 0)
            let targetY = maximumOffset * min(max(targetProgress, 0), 1)

            isApplyingScroll = true
            scrollView.contentView.scroll(
                to: NSPoint(x: scrollView.contentView.bounds.minX, y: targetY)
            )
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isApplyingScroll = false

            reportCurrentProgress()
        }

        func performPage(_ direction: ReaderPageDirection) {
            guard let scrollView else { return }

            let viewportHeight = scrollView.contentView.bounds.height
            let documentHeight = scrollView.documentView?.bounds.height ?? 0
            let maximumOffset = max(documentHeight - viewportHeight, 0)
            let pageDistance = max(viewportHeight - 56, 80)
            let currentY = scrollView.contentView.bounds.minY

            let targetY: CGFloat
            switch direction {
            case .previous:
                targetY = max(currentY - pageDistance, 0)
            case .next:
                targetY = min(currentY + pageDistance, maximumOffset)
            }

            isApplyingScroll = true
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isApplyingScroll = false

            reportCurrentProgress()
        }

        private func reportCurrentProgress() {
            let newProgress = normalizedProgress()
            lastReportedProgress = newProgress
            if abs(progress.wrappedValue - newProgress) > 0.0005 {
                progress.wrappedValue = newProgress
            }
        }
    }
}

final class TransparentReaderClipView: NSClipView {
    private var lastViewportSize = NSSize(width: -1, height: -1)

    override class var isCompatibleWithResponsiveScrolling: Bool { false }
    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        synchronizeDocumentLayout()
    }

    func synchronizeDocumentLayout(force: Bool = false) {
        guard let textView = documentView as? NSTextView else { return }

        let viewportSize = bounds.size
        let widthChanged = abs(viewportSize.width - lastViewportSize.width) > 0.5
        let heightChanged = abs(viewportSize.height - lastViewportSize.height) > 0.5
        guard force || widthChanged || heightChanged else { return }
        lastViewportSize = viewportSize

        let oldMaximumOffset = max(textView.frame.height - viewportSize.height, 0)
        let oldProgress = oldMaximumOffset > 0
            ? min(max(bounds.minY / oldMaximumOffset, 0), 1)
            : 0

        let targetWidth = max(viewportSize.width, 1)
        var documentSize = textView.frame.size
        documentSize.width = targetWidth
        textView.setFrameSize(documentSize)

        if let textContainer = textView.textContainer,
           let layoutManager = textView.layoutManager {
            textContainer.widthTracksTextView = true
            textContainer.containerSize = NSSize(
                width: max(targetWidth - (textView.textContainerInset.width * 2), 1),
                height: CGFloat.greatestFiniteMagnitude
            )

            if widthChanged || force {
                let fullRange = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
                layoutManager.invalidateLayout(forCharacterRange: fullRange, actualCharacterRange: nil)
            }
            layoutManager.ensureLayout(for: textContainer)

            let usedRect = layoutManager.usedRect(for: textContainer)
            let contentHeight = ceil(usedRect.height + (textView.textContainerInset.height * 2))
            documentSize.height = max(viewportSize.height, contentHeight)
            textView.setFrameSize(documentSize)
        }

        let newMaximumOffset = max(textView.frame.height - viewportSize.height, 0)
        super.scroll(
            to: NSPoint(
                x: 0,
                y: min(max(oldProgress * newMaximumOffset, 0), newMaximumOffset)
            )
        )
        textView.setNeedsDisplay(textView.visibleRect.insetBy(dx: -2, dy: -2))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        super.draw(dirtyRect)
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: newOrigin)
        setNeedsDisplay(bounds)

        if let documentView {
            let visibleDocumentRect = documentView
                .convert(bounds, from: self)
                .insetBy(dx: -2, dy: -2)
            documentView.setNeedsDisplay(visibleDocumentRect)
            documentView.displayIfNeeded()
        }
        displayIfNeeded()
    }
}

final class PagingTextView: NSTextView {
    var pageHandler: ((ReaderPageDirection) -> Void)?

    override class var isCompatibleWithResponsiveScrolling: Bool { false }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        super.draw(dirtyRect)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 116: // Page Up
            pageHandler?(.previous)
        case 121: // Page Down
            pageHandler?(.next)
        case 49 where event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.shift]:
            pageHandler?(.previous)
        case 49: // Space
            pageHandler?(.next)
        default:
            super.keyDown(with: event)
        }
    }
}
