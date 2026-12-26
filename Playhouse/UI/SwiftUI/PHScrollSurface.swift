#if os(macOS)
import AppKit
import QuartzCore
import SwiftUI

/// The platform scroll view behind a `PHScrollView`, for a controller that positions it itself
/// (the conversation transcript's). On macOS it is the `NSScrollView` SwiftUI creates; its
/// notifications arrive while SwiftUI's layout pass is still running, so the controller reacts
/// within the same pass. A Linux build wraps the GtkScrolledWindow here.
@MainActor
public final class PHScrollSurface {
    public struct Metrics: Equatable {
        public var offsetY: CGFloat
        public var documentHeight: CGFloat
        public var viewportSize: CGSize
        /// The parts of the viewport that bars cover, such as a window's title bar.
        public var topInset: CGFloat
        public var bottomInset: CGFloat
    }

    /// The scroll view's bounds moved: the reader scrolled, or the content or viewport changed.
    public var onBoundsChange: (() -> Void)?
    /// The viewport or the content changed size.
    public var onLayoutChange: (() -> Void)?
    /// A scroll wheel moved over the scroll view, by this many points (positive is up).
    public var onScrollWheel: ((CGFloat) -> Void)?

    private weak var scrollView: NSScrollView?
    private var notificationTokens: [NSObjectProtocol] = []
    private var scrollWheelMonitor: Any?
    private var displayLink: CADisplayLink?
    private var frameTick: (() -> Void)?

    /// Follows `scrollView`, whose document view must be flipped (as SwiftUI's is). Nil when it isn't.
    package init?(scrollView: NSScrollView) {
        guard let documentView = scrollView.documentView, documentView.isFlipped else { return nil }
        self.scrollView = scrollView
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        documentView.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        // Delivered synchronously, on the thread that changed the view: inside SwiftUI's layout
        // pass for a layout change, and inside event handling for a scroll.
        notificationTokens = [
            center.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.onBoundsChange?() }
            },
            center.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.onLayoutChange?() }
            },
            center.addObserver(forName: NSView.frameDidChangeNotification, object: documentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.onLayoutChange?() }
            },
        ]
        // A scroll view already at an edge cannot scroll further, so a wheel there changes
        // nothing the notifications above would report.
        scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.scrollingDeltaY != 0, let scrollView = self.scrollView, event.window === scrollView.window,
                      scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil)) else { return }
                self.onScrollWheel?(event.scrollingDeltaY)
            }
            return event
        }
    }

    /// Stops following the scroll view.
    public func invalidate() {
        stopFrameUpdates()
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
        notificationTokens = []
        if let scrollWheelMonitor { NSEvent.removeMonitor(scrollWheelMonitor) }
        scrollWheelMonitor = nil
        scrollView = nil
    }

    package func isSurface(of scrollView: NSScrollView) -> Bool { self.scrollView === scrollView }

    public var metrics: Metrics? {
        guard let scrollView, let documentView = scrollView.documentView else { return nil }
        let clipView = scrollView.contentView
        let insets = clipView.contentInsets
        return Metrics(
            offsetY: clipView.bounds.minY,
            documentHeight: documentView.frame.height,
            viewportSize: clipView.bounds.size,
            topInset: insets.top,
            bottomInset: insets.bottom
        )
    }

    /// Scrolls to `offsetY`, rounded to the screen's pixels. Nothing happens for a change under
    /// a hundredth of a point.
    public func setOffsetY(_ offsetY: CGFloat) {
        guard let scrollView else { return }
        let clipView = scrollView.contentView
        let scale = scrollView.window?.backingScaleFactor ?? 2
        let target = (offsetY * scale).rounded() / scale
        guard abs(clipView.bounds.minY - target) > 0.01 else { return }
        clipView.scroll(to: NSPoint(x: clipView.bounds.minX, y: target))
        scrollView.reflectScrolledClipView(clipView)
    }

    /// Calls `tick` on every display frame until `stopFrameUpdates()`.
    public func startFrameUpdates(_ tick: @escaping () -> Void) {
        frameTick = tick
        guard displayLink == nil, let scrollView else { return }
        let link = scrollView.displayLink(target: FrameTarget(surface: self), selector: #selector(FrameTarget.tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    public func stopFrameUpdates() {
        displayLink?.invalidate()
        displayLink = nil
        frameTick = nil
    }

    public var isRunningFrameUpdates: Bool { displayLink != nil }

    /// The clock frame updates run on, in seconds.
    public static var now: TimeInterval { CACurrentMediaTime() }

    private final class FrameTarget: NSObject {
        weak var surface: PHScrollSurface?
        init(surface: PHScrollSurface) { self.surface = surface }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { surface?.frameTick?() }
        }
    }
}

extension PHView {
    /// Finds the scroll view enclosing this view. `update` runs on every pass of the view; the
    /// scroll view is handed to `attach` once it is found (again after it moves to another
    /// window) and `detach` runs when it goes. `owner` is kept alive while the view is shown.
    /// Apply it to the `PHScrollView`'s content: only a view inside the scroll view can find it.
    public func phScrollSurface(
        owner: AnyObject?,
        update: @escaping () -> Void,
        attach: @escaping (PHScrollViewHandle) -> Void,
        detach: @escaping () -> Void
    ) -> some PHView {
        background(ScrollSurfaceInstaller(owner: owner, update: update, attach: attach, detach: detach))
    }
}

/// Makes the scroll view it sits behind behave like an image viewer's: vertical wheel motion
/// over it goes to `zoom`, which returns the ratio of the new zoom to the old, and the content
/// point under the pointer stays in place; dragging the content with the mouse pans it.
/// Horizontal scrolling and the scrollers still work. The content must be centered in the
/// document where it is smaller than the viewport.
package struct PHZoomPanMonitor: NSViewRepresentable {
    package let zoom: (Double) -> Double

    package func makeNSView(context: Context) -> MonitorView { MonitorView() }
    package func updateNSView(_ view: MonitorView, context: Context) { view.zoom = zoom }

    package static func dismantleNSView(_ view: MonitorView, coordinator: ()) {
        view.stopMonitoring()
    }

    package final class MonitorView: NSView {
        var zoom: ((Double) -> Double)?
        private var monitor: Any?
        private var pan: Pan?
        private var anchorGeneration = 0

        /// A drag in progress: the scroll view, where the pointer went down and the clip origin then.
        private struct Pan {
            weak var scrollView: NSScrollView?
            let pointer: NSPoint
            let origin: NSPoint
            var moved = false
        }

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else { return }
            let events: NSEvent.EventTypeMask = [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, event.window === self.window else { return event }
                    switch event.type {
                    case .scrollWheel: return self.wheel(event)
                    case .leftMouseDown: return self.beginPan(event)
                    case .leftMouseDragged: return self.continuePan(event)
                    default: return self.endPan(event)
                    }
                }
            }
        }

        func stopMonitoring() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if pan?.moved == true { NSCursor.pop() }
            pan = nil
            clearPendingAnchor()
        }

        private func contains(_ event: NSEvent) -> Bool {
            bounds.contains(convert(event.locationInWindow, from: nil))
        }

        /// The scroll view under the pointer. This view sits behind it, not inside it, so it is
        /// found from the window's hit test rather than `enclosingScrollView`.
        private func scrollView(at event: NSEvent) -> (NSScrollView, hitScroller: Bool)? {
            // `hitTest` takes a point in the superview's coordinates, which for the content view
            // are the window's.
            guard let hit = window?.contentView?.hitTest(event.locationInWindow) else { return nil }
            var view: NSView? = hit
            var hitScroller = false
            while let current = view {
                if current is NSScroller { hitScroller = true }
                if let scrollView = current as? NSScrollView { return (scrollView, hitScroller) }
                view = current.superview
            }
            return nil
        }

        private func wheel(_ event: NSEvent) -> NSEvent? {
            guard contains(event) else { return event }
            guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else {
                // Scrolling sideways ends the zoom gesture, so its anchor no longer pulls back.
                clearPendingAnchor()
                return event
            }
            if event.momentumPhase.isEmpty {
                // Steps of one gesture keep its first anchor, read from the layout on screen when
                // it started, and add their ratios to it.
                let anchor = pendingAnchor ?? scrollView(at: event).flatMap { zoomAnchor(in: $0.0, event: event) }
                guard let ratio = zoom?(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 25 : event.deltaY),
                      var anchor else { return nil }
                anchor.ratio *= ratio
                keepAnchor(anchor)
            }
            return nil
        }

        /// The layout a zoom started from: the scroll offset, document and viewport sizes, the
        /// pointer's place in the viewport, and the ratio of the zoom applied since.
        private struct ZoomAnchor {
            weak var scrollView: NSScrollView?
            let offset: NSPoint
            let documentSize: NSSize
            let viewportSize: NSSize
            let pointer: NSPoint
            var ratio: Double = 1
        }

        private var pendingAnchor: ZoomAnchor?
        private var anchorObserver: NSObjectProtocol?

        private func zoomAnchor(in scrollView: NSScrollView, event: NSEvent) -> ZoomAnchor? {
            guard let documentView = scrollView.documentView else { return nil }
            let clipView = scrollView.contentView
            let inDocument = documentView.convert(event.locationInWindow, from: nil)
            return ZoomAnchor(
                scrollView: scrollView,
                offset: clipView.bounds.origin,
                documentSize: documentView.frame.size,
                viewportSize: clipView.bounds.size,
                pointer: NSPoint(x: inDocument.x - clipView.bounds.minX, y: inDocument.y - clipView.bounds.minY)
            )
        }

        /// The zoom action resizes the content on a later SwiftUI layout pass, possibly in more than
        /// one step when wheel events arrive quickly. Each time the document resizes until the
        /// wheel has been still for a moment, scroll so the content point that was under the
        /// pointer is under it again.
        private func keepAnchor(_ anchor: ZoomAnchor) {
            pendingAnchor = anchor
            anchorGeneration += 1
            let generation = anchorGeneration
            if anchorObserver == nil, let documentView = anchor.scrollView?.documentView {
                documentView.postsFrameChangedNotifications = true
                anchorObserver = NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification, object: documentView, queue: nil
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applyPendingAnchor() }
                }
            }
            // The layout can also have landed already, before the observer was in place.
            DispatchQueue.main.async { [weak self] in self?.applyPendingAnchor() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.anchorGeneration == generation else { return }
                self.applyPendingAnchor()
                self.clearPendingAnchor()
            }
        }

        private func applyPendingAnchor() {
            guard let anchor = pendingAnchor, let scrollView = anchor.scrollView,
                  let documentView = scrollView.documentView else { return }
            let size = documentView.frame.size
            let x = Self.anchoredOffset(offset: anchor.offset.x, pointer: anchor.pointer.x, document: anchor.documentSize.width,
                                        newDocument: size.width, viewport: anchor.viewportSize.width, ratio: anchor.ratio)
            let y = Self.anchoredOffset(offset: anchor.offset.y, pointer: anchor.pointer.y, document: anchor.documentSize.height,
                                        newDocument: size.height, viewport: anchor.viewportSize.height, ratio: anchor.ratio)
            Self.scroll(scrollView, to: NSPoint(x: x, y: y))
        }

        private func clearPendingAnchor() {
            pendingAnchor = nil
            if let anchorObserver { NotificationCenter.default.removeObserver(anchorObserver) }
            anchorObserver = nil
        }

        /// The offset along one axis that keeps the content point under the pointer after the
        /// content scaled by `ratio`. The document is the content, or the viewport with the
        /// content centered in it where the content is smaller. Content that fits before and
        /// after needs no offset.
        private static func anchoredOffset(offset: CGFloat, pointer: CGFloat, document: CGFloat, newDocument: CGFloat,
                                           viewport: CGFloat, ratio: Double) -> CGFloat {
            let ratio = CGFloat(ratio)
            let content: CGFloat
            if document > viewport + 0.5 {
                content = document
            } else if newDocument > viewport + 0.5, ratio > 0 {
                content = newDocument / ratio
            } else {
                return 0
            }
            let inContent = offset + pointer - max(0, (viewport - content) / 2)
            return ratio * inContent + max(0, (viewport - content * ratio) / 2) - pointer
        }

        private func beginPan(_ event: NSEvent) -> NSEvent? {
            pan = nil
            guard contains(event), let (scrollView, hitScroller) = scrollView(at: event), !hitScroller,
                  isScrollable(scrollView) else { return event }
            // A drag ends the zoom gesture, so its anchor no longer pulls the content back.
            clearPendingAnchor()
            pan = Pan(scrollView: scrollView, pointer: event.locationInWindow, origin: scrollView.contentView.bounds.origin)
            return event
        }

        private func continuePan(_ event: NSEvent) -> NSEvent? {
            guard var pan, let scrollView = pan.scrollView else { return event }
            if !pan.moved {
                pan.moved = true
                NSCursor.closedHand.push()
            }
            self.pan = pan
            // Window coordinates grow upward and the document's downward, so the content follows
            // the pointer when the horizontal offset moves against it and the vertical with it.
            let point = event.locationInWindow
            Self.scroll(scrollView, to: NSPoint(x: pan.origin.x - (point.x - pan.pointer.x),
                                                y: pan.origin.y + (point.y - pan.pointer.y)))
            return nil
        }

        private func endPan(_ event: NSEvent) -> NSEvent? {
            guard let pan else { return event }
            self.pan = nil
            // The view under the pointer saw the press, so it also gets the release.
            if pan.moved { NSCursor.pop() }
            return event
        }

        private func isScrollable(_ scrollView: NSScrollView) -> Bool {
            guard let documentView = scrollView.documentView else { return false }
            let viewport = scrollView.contentView.bounds.size
            return documentView.frame.width > viewport.width + 0.5 || documentView.frame.height > viewport.height + 0.5
        }

        /// Scrolls to `origin`, kept within the document.
        private static func scroll(_ scrollView: NSScrollView, to origin: NSPoint) {
            guard let documentView = scrollView.documentView else { return }
            let clipView = scrollView.contentView
            let maxX = max(0, documentView.frame.width - clipView.bounds.width)
            let maxY = max(0, documentView.frame.height - clipView.bounds.height)
            let target = NSPoint(x: min(maxX, max(0, origin.x)), y: min(maxY, max(0, origin.y)))
            guard target != clipView.bounds.origin else { return }
            clipView.scroll(to: target)
            scrollView.reflectScrolledClipView(clipView)
        }

        package override func hitTest(_ point: NSPoint) -> NSView? { nil }
        package override func isAccessibilityElement() -> Bool { false }
    }

    package init(zoom: @escaping (Double) -> Double) { self.zoom = zoom }
}

/// A found scroll view, which a controller turns into its `PHScrollSurface` once.
@MainActor
public struct PHScrollViewHandle {
    fileprivate let scrollView: NSScrollView

    /// The surface for this scroll view: `current` when it already follows it, else a new one.
    public func surface(reusing current: PHScrollSurface?) -> PHScrollSurface? {
        if let current, current.isSurface(of: scrollView) { return current }
        return PHScrollSurface(scrollView: scrollView)
    }
}

private struct ScrollSurfaceInstaller: NSViewRepresentable {
    let owner: AnyObject?
    let update: () -> Void
    let attach: (PHScrollViewHandle) -> Void
    let detach: () -> Void

    func makeNSView(context: Context) -> InstallerView {
        let view = InstallerView()
        connect(view)
        update()
        return view
    }

    // Runs on every pass, so the handlers read the view as it now is.
    func updateNSView(_ view: InstallerView, context: Context) {
        connect(view)
        update()
        // Attaching again is a no-op once attached, and picks the scroll view up on a later
        // pass if it was not there on the first.
        view.attachIfPossible()
    }

    private func connect(_ view: InstallerView) {
        view.owner = owner
        view.attach = attach
        view.detach = detach
    }

    final class InstallerView: NSView {
        package var owner: AnyObject?
        package var attach: ((PHScrollViewHandle) -> Void)?
        package var detach: (() -> Void)?

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                detach?()
            } else {
                attachIfPossible()
            }
        }

        package func attachIfPossible() {
            guard window != nil, let scrollView = enclosingScrollView else { return }
            attach?(PHScrollViewHandle(scrollView: scrollView))
        }

        package override func hitTest(_ point: NSPoint) -> NSView? { nil }
        package override func isAccessibilityElement() -> Bool { false }
    }
}
#endif
