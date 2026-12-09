#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

// The Linux counterparts of MacInteractionShims.swift and MacViewShims.swift.

package enum HoverCursorKind {
    case pointingHand, resizeLeftRight, resizeUpDown

    var gtkName: String {
        switch self {
        case .pointingHand: "pointer"
        case .resizeLeftRight: "col-resize"
        case .resizeUpDown: "row-resize"
        }
    }
}

extension SwiftCrossUI.View {
    /// Shows `kind`'s cursor while the pointer is over the view.
    package func hoverCursor(_ kind: HoverCursorKind?, overAppKitControl: Bool = false) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in gtk_widget_set_cursor_from_name(widget.widgetPointer, kind?.gtkName) }
    }

    /// A native button's keyboard shortcut, named at the end of its hover hint.
    package func shortcutHelp(_ text: String, shortcut spec: String) -> some SwiftCrossUI.View {
        nativeHelp(AtomShortcut(spec)?.help(text) ?? text)
    }

    /// The content padded into a capsule that tints while the pointer is over it, as on macOS.
    package func actionButtonHoverEmphasis(padding: CGFloat = 4) -> some SwiftCrossUI.View {
        PHActionButtonHoverEmphasis(content: self, padding: Int(padding.rounded()))
    }

    /// SwiftUI's `equatable`: the view's subtree keeps its layouts while its parent passes an
    /// equal view (the fork's `EquatableView`).
    public func equatable() -> SwiftCrossUI.EquatableView<Self> where Self: Equatable {
        SwiftCrossUI.EquatableView(content: self)
    }

    /// SwiftUI's `ignoresSafeArea`: GTK windows have no safe area.
    public func ignoresSafeArea() -> some SwiftCrossUI.View { self }

    public func navigationSplitViewColumnWidth(min: Double? = nil, ideal: Double, max: Double? = nil) -> some SwiftCrossUI.View {
        frame(width: ideal)
    }
}

private struct PHActionButtonHoverEmphasis<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let padding: Int
    @State private var isHovering = false

    var body: some SwiftCrossUI.View {
        content
            .padding(padding)
            .background(SwiftCrossUI.Capsule().fill(GTKAtomAppearance.color("accent").opacity(isHovering ? 0.14 : 0)))
            .onHover { isHovering = $0 }
    }
}

extension SwiftCrossUI.View {
    /// Tells `onChange` when the pointer enters (true) and leaves (false) the view. GTK tells
    /// pointer crossings only to the hovered widget and its ancestors, so a tracker drawn behind
    /// the content (macOS's) would lose the pointer to whatever covers it; the view's own hover
    /// target sees it over every part of the content.
    package func phHoverTracking(_ onChange: @escaping (Bool) -> Void) -> some SwiftCrossUI.View {
        modifier(PHHoverTrackingModifier(onChange: onChange))
    }
}

/// `phHoverTracking` on the content's own widget (`phTrackHover`), not SwiftCrossUI's hover
/// target, which looks its motion controller up on a widget a redraw can replace. The stack
/// gives the content a node of its own, so its inspection runs.
private struct PHHoverTrackingModifier: PHViewModifier {
    let onChange: (Bool) -> Void
    @State private var tracker = PHWidgetHover()

    func body(content: Content) -> some SwiftCrossUI.View {
        tracker.changed = onChange
        return SwiftCrossUI.VStack(spacing: 0) { content.phTrackHover(tracker) }
    }
}

/// Tells `onChange` when the pointer enters (true) and leaves (false) the space it fills.
package struct PHHoverTracker: SwiftCrossUI.View {
    private let onChange: (Bool) -> Void

    package init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
    }

    package var body: some SwiftCrossUI.View {
        SwiftCrossUI.Color.clear.onHover(perform: onChange)
    }
}

/// An anchor for macOS's accessibility hit testing; GTK needs none.
package struct PHAccessibilityHitTestAnchor: SwiftCrossUI.View {
    package init() {}
    package var body: some SwiftCrossUI.View { SwiftCrossUI.EmptyView() }
}

/// Closes a sheet on a click outside it, on the window the sheet belongs to.
package struct PHSheetOutsideClickDismissal: SwiftCrossUI.View {
    private let onDismiss: () -> Void
    @State private var handler = DismissHandler()

    package init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    package var body: some SwiftCrossUI.View {
        // The latest closure answers, though the monitor is installed once.
        handler.onDismiss = onDismiss
        let handler = handler
        return inspectedNode(SwiftCrossUI.Color.clear) { widget in
            playhouse_gtk_sheet_outside_click(widget.widgetPointer, Unmanaged.passRetained(handler).toOpaque(), { context in
                guard let context else { return }
                let handler = Unmanaged<DismissHandler>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { handler.onDismiss?() }
            }, { context in
                if let context { Unmanaged<DismissHandler>.fromOpaque(context).release() }
            })
        }
    }

    private final class DismissHandler {
        var onDismiss: (() -> Void)?
    }
}

/// Calls `onEscape` when Escape is pressed in the view's window.
package struct PHEscapeKeyMonitor: SwiftCrossUI.View {
    private let onEscape: () -> Void
    @State private var handler = EscapeHandler()

    package init(windowScoped: Bool = false, onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
    }

    package var body: some SwiftCrossUI.View {
        // The latest closure answers, though the monitor is installed once.
        handler.onEscape = onEscape
        let handler = handler
        return inspectedNode(SwiftCrossUI.Color.clear) { widget in
            // On the window while this view shows: the monitor takes no room, so a controller
            // on its own widget would never see a key (GTK sends keys along the focus's path).
            playhouse_gtk_escape_monitor(widget.widgetPointer, Unmanaged.passRetained(handler).toOpaque(), { context in
                guard let context else { return }
                let handler = Unmanaged<EscapeHandler>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated { handler.onEscape?() }
            }, { context in
                if let context { Unmanaged<EscapeHandler>.fromOpaque(context).release() }
            })
        }
    }

    private final class EscapeHandler {
        var onEscape: (() -> Void)?
    }
}

/// SwiftUI's split view: the sidebar beside the detail.
public struct PHNavigationSplitView<Sidebar: SwiftCrossUI.View, Detail: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let sidebar: Sidebar
    private let detail: Detail

    public init(@SwiftCrossUI.ViewBuilder sidebar: () -> Sidebar, @SwiftCrossUI.ViewBuilder detail: () -> Detail) {
        self.sidebar = sidebar()
        self.detail = detail()
    }

    public var body: some SwiftCrossUI.View {
        SwiftCrossUI.HStack(spacing: 0) {
            sidebar.frame(maxHeight: .infinity, alignment: .top)
            SwiftCrossUI.Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

extension SwiftCrossUI.Color {
    /// A color from hue, saturation and brightness, each from 0 to 1.
    public init(hue: Double, saturation: Double, brightness: Double, opacity: Double = 1) {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = brightness * saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = brightness - c
        let (r, g, b): (Double, Double, Double) = switch Int(h) {
        case 0: (c, x, 0)
        case 1: (x, c, 0)
        case 2: (0, c, x)
        case 3: (0, x, c)
        case 4: (x, 0, c)
        default: (c, 0, x)
        }
        self.init(red: r + m, green: g + m, blue: b + m, opacity: opacity)
    }
}

/// The GtkScrolledWindow behind a scroll view, for a controller that positions it itself (the
/// conversation transcript's); the macOS version wraps the `NSScrollView`.
@MainActor
public final class PHScrollSurface {
    public struct Metrics: Equatable {
        public var offsetY: CGFloat
        public var documentHeight: CGFloat
        public var viewportSize: CGSize
        public var topInset: CGFloat
        public var bottomInset: CGFloat
    }

    public var onBoundsChange: (() -> Void)?
    public var onLayoutChange: (() -> Void)?
    public var onScrollWheel: ((CGFloat) -> Void)?

    fileprivate let scrolledWindow: UnsafeMutablePointer<GtkWidget>
    private var frameLoop: Task<Void, Never>?
    private var frameTick: (() -> Void)?
    private var signalHandlers: [gulong] = []
    private var adjustment: UnsafeMutablePointer<GtkAdjustment>?
    private var scrollWatch: OpaquePointer?
    private var document: UnsafeMutablePointer<GtkWidget>?
    private var documentHandler: gulong = 0

    fileprivate init(scrolledWindow: UnsafeMutablePointer<GtkWidget>) {
        self.scrolledWindow = scrolledWindow
        g_object_ref(scrolledWindow)
        let adjustment = gtk_scrolled_window_get_vadjustment(OpaquePointer(scrolledWindow))
        self.adjustment = adjustment
        // The controller owns where the viewport is. GTK's viewport scrolls to every widget that
        // takes the keyboard focus, as when the focused row stops rendering and focus moves on,
        // which an AppKit scroll view never does.
        playhouse_scrolled_window_disable_scroll_to_focus(scrolledWindow)
        let box = Unmanaged.passUnretained(self).toOpaque()
        signalHandlers = [
            playhouse_connect_adjustment(adjustment, "value-changed", box) { context in
                MainActor.assumeIsolated { Unmanaged<PHScrollSurface>.fromOpaque(context!).takeUnretainedValue().onBoundsChange?() }
            },
            playhouse_connect_adjustment(adjustment, "changed", box) { context in
                MainActor.assumeIsolated { Unmanaged<PHScrollSurface>.fromOpaque(context!).takeUnretainedValue().layoutDidChange() }
            },
        ]
        // AppKit's convention: a positive delta scrolls up.
        scrollWatch = playhouse_add_scroll_watch(scrolledWindow, box) { context, dy in
            MainActor.assumeIsolated { Unmanaged<PHScrollSurface>.fromOpaque(context!).takeUnretainedValue().onScrollWheel?(-dy) }
        }
    }

    /// A document shorter than the viewport changes no adjustment as it grows or shrinks, so its
    /// layout changes (older rows revealed above a short transcript) arrive from the height
    /// SwiftCrossUI lays out the scrolled content at instead, as AppKit reports a document view's frame.
    fileprivate func watchContent(_ content: UnsafeMutablePointer<GtkWidget>) {
        guard content != document else { return }
        if ProcessInfo.processInfo.environment["PH_NO_DOC_WATCH"] != nil { return } // TEMP-E
        stopWatchingContent()
        g_object_ref(content)
        document = content
        let box = Unmanaged.passUnretained(self).toOpaque()
        documentHandler = playhouse_connect_simple(UnsafeMutableRawPointer(content), "notify::height-request", box) { context in
            MainActor.assumeIsolated { Unmanaged<PHScrollSurface>.fromOpaque(context!).takeUnretainedValue().documentHeightDidChange() }
        }
    }

    private func stopWatchingContent() {
        guard let document else { return }
        if documentHandler != 0 { g_signal_handler_disconnect(UnsafeMutableRawPointer(document), documentHandler) }
        documentHandler = 0
        g_object_unref(document)
        self.document = nil
    }

    private func documentHeightDidChange() {
        guard let adjustment, let document,
              Double(playhouse_widget_height_request(document)) <= gtk_adjustment_get_page_size(adjustment) + 0.5 else { return }
        // Reported after the pass that set it, as the adjustment's own change arrives.
        Task { @MainActor [weak self] in self?.onLayoutChange?() }
    }

    public func invalidate() {
        stopFrameUpdates()
        if let adjustment {
            for handler in signalHandlers { g_signal_handler_disconnect(UnsafeMutableRawPointer(adjustment), handler) }
        }
        signalHandlers = []
        adjustment = nil
        if let scrollWatch {
            gtk_widget_remove_controller(scrolledWindow, scrollWatch)
            self.scrollWatch = nil
        }
        stopWatchingContent()
    }

    deinit {
        if let document {
            if documentHandler != 0 { g_signal_handler_disconnect(UnsafeMutableRawPointer(document), documentHandler) }
            g_object_unref(document)
        }
        g_object_unref(scrolledWindow)
    }

    public var metrics: Metrics? {
        guard let adjustment else { return nil }
        return Metrics(
            offsetY: gtk_adjustment_get_value(adjustment),
            documentHeight: gtk_adjustment_get_upper(adjustment),
            viewportSize: CGSize(width: Double(gtk_widget_get_width(scrolledWindow)), height: gtk_adjustment_get_page_size(adjustment)),
            topInset: 0,
            bottomInset: 0
        )
    }

    /// GtkViewport reports its new size (the adjustment's ::changed) only after it has placed
    /// the document, at the end of its allocation, and the allocation it queues when the value
    /// then changes is dropped as that allocation ends. An offset set while the change is being
    /// reported, as the controller keeps the reader in place after a width change, places the
    /// document again on the next pass of the main loop.
    private var reportingLayoutChange = false
    private var reallocationQueued = false

    private func layoutDidChange() {
        reportingLayoutChange = true
        defer { reportingLayoutChange = false }
        onLayoutChange?()
    }

    public func setOffsetY(_ offsetY: CGFloat) {
        guard let adjustment else { return }
        let target = Double(offsetY).rounded()
        guard abs(gtk_adjustment_get_value(adjustment) - target) > 0.01 else { return }
        gtk_adjustment_set_value(adjustment, target)
        guard reportingLayoutChange, !reallocationQueued else { return }
        reallocationQueued = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            reallocationQueued = false
            guard self.adjustment != nil, let viewport = gtk_scrolled_window_get_child(OpaquePointer(scrolledWindow)) else { return }
            gtk_widget_queue_allocate(viewport)
        }
    }

    public func startFrameUpdates(_ tick: @escaping () -> Void) {
        frameTick = tick
        guard frameLoop == nil else { return }
        // GTK owns the main loop, so Foundation timers never fire there; a main-actor task does.
        frameLoop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                self?.frameTick?()
            }
        }
    }

    public func stopFrameUpdates() {
        frameLoop?.cancel()
        frameLoop = nil
        frameTick = nil
    }

    public var isRunningFrameUpdates: Bool { frameLoop != nil }

    public static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

extension SwiftCrossUI.View {
    /// Finds the scroll view enclosing this view and hands it to `attach`; `update` runs on every pass.
    public func phScrollSurface(
        owner: AnyObject?,
        update: @escaping () -> Void,
        attach: @escaping (PHScrollViewHandle) -> Void,
        detach: @escaping () -> Void
    ) -> some SwiftCrossUI.View {
        inspect(.afterUpdate) { widget in
            update()
            var ancestor = gtk_widget_get_parent(widget.widgetPointer)
            while let current = ancestor {
                if g_type_check_instance_is_a(UnsafeMutablePointer<GTypeInstance>(OpaquePointer(current)), gtk_scrolled_window_get_type()) != 0 {
                    attach(PHScrollViewHandle(scrolledWindow: current, content: widget.widgetPointer))
                    return
                }
                ancestor = gtk_widget_get_parent(current)
            }
        }
        .onDisappear { detach() }
    }
}

/// A found scroll view, which a controller turns into its `PHScrollSurface` once.
@MainActor
public struct PHScrollViewHandle {
    fileprivate let scrolledWindow: UnsafeMutablePointer<GtkWidget>
    /// The scrolled content the finding view lays out, whose height the surface watches.
    fileprivate let content: UnsafeMutablePointer<GtkWidget>

    public func surface(reusing current: PHScrollSurface?) -> PHScrollSurface? {
        let surface = current.flatMap { $0.scrolledWindow == scrolledWindow ? $0 : nil } ?? PHScrollSurface(scrolledWindow: scrolledWindow)
        surface.watchContent(content)
        return surface
    }
}
#endif

#if os(Linux)
package enum HoverRevealScrollers {
    /// The lane a GTK overlay scrollbar takes at a scroll view's trailing edge once the pointer
    /// reaches it (Adwaita's hovered slider and its margins), as macOS reserves its overlay
    /// scroller's width: controls kept at the edge, such as the board's Done drawer, sit left of it.
    package static let scrollerWidth: CGFloat = 14
}

/// Builds `content` and keeps its layouts while `key` is equal and no state read while building
/// or laying it out has changed (the fork's `StateReadBoundary`). `key` must hold every value
/// `content` takes from the caller's body other than states.
public typealias PHReusedWhileUnchanged<Key: Equatable, Content: SwiftCrossUI.View> = SwiftCrossUI.StateReadBoundary<Key, Content>
#endif
