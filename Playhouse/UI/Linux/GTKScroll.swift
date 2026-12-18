#if os(Linux)
import CGtkPlayhouse
import Gtk
import SwiftCrossUI

public struct PHScrollView<Content: PHView>: PHView {
    private let scroll: SwiftCrossUI.ScrollView<Content>

    public init(_ axes: Axis.Set = .vertical, @PHViewBuilder _ content: () -> Content) {
        scroll = SwiftCrossUI.ScrollView(axes, content)
    }

    public var body: some PHView {
        scroll.boundWheelDetents()
    }
}

private extension SwiftCrossUI.View {
    func boundWheelDetents() -> some PHView {
        inspect(.onCreate) { widget in
            guard let scroll = widget as? Gtk.ScrolledWindow else { return }
            playhouse_scrolled_window_bound_wheel(scroll.widgetPointer)
        }
    }
}

package struct PHGtkScroll<Content: PHView>: PHView {
    let axis: String?
    let onEndReached: (() -> Void)?
    let onVerticalWheel: ((Double) -> Void)?
    /// Each new `scrollRequest` scrolls the descendant Stack whose `scrollID` is `scrollTo` to the top.
    var scrollTo: String? = nil
    var scrollRequest: Int? = nil
    @PHViewBuilder var content: () -> Content
    @Environment(\.phGtkScrollReader) private var reader
    @Environment(\.phGtkScrollIndicators) private var indicators
    @Environment(\.phGtkInitialScrollAnchor) private var initialAnchor
    @Environment(\.phGtkScrollStartAction) private var startAction
    @State private var wheelWatch = PHGtkWheelWatch()
    @State private var endWatch = PHScrollEndWatch()
    @State private var anchorRequest = PHScrollAnchorRequest()

    package init(axis: String? = nil, onEndReached: (() -> Void)? = nil, scrollTo: String? = nil, scrollRequest: Int? = nil,
                 onVerticalWheel: ((Double) -> Void)? = nil,
                 @PHViewBuilder content: @escaping () -> Content) {
        self.axis = axis
        self.onEndReached = onEndReached
        self.onVerticalWheel = onVerticalWheel
        self.scrollTo = scrollTo
        self.scrollRequest = scrollRequest
        self.content = content
    }

    package var body: some PHView {
        endWatch.onEndReached = onEndReached
        let wheelWatch = wheelWatch
        wheelWatch.action = onVerticalWheel
        let endWatch = endWatch
        let anchorRequest = anchorRequest
        let target = scrollTo, request = scrollRequest
        let reader = reader, indicators = indicators, initialAnchor = initialAnchor, startAction = startAction
        let axes = axes
        return SwiftCrossUI.ScrollView(axes) {
            // A nested scroll view needs a reader of its own.
            content()
                .environment(\.phGtkScrollReader, nil)
                .environment(\.phGtkScrollIndicators, .automatic)
                .environment(\.phGtkInitialScrollAnchor, nil)
                .environment(\.phGtkScrollStartAction, nil)
        }
            .boundWheelDetents()
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                if wheelWatch.action == nil {
                    gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
                } else {
                    // The wheel zooms this view, so keep the scrollbar thumb available for panning.
                    gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 0)
                }
                wheelWatch.attach(to: native)
                if indicators == .never {
                    let horizontal = axes.contains(.horizontal) ? GTK_POLICY_EXTERNAL : GTK_POLICY_NEVER
                    let vertical = axes.contains(.vertical) ? GTK_POLICY_EXTERNAL : GTK_POLICY_NEVER
                    gtk_scrolled_window_set_policy(native.opaquePointer, horizontal, vertical)
                }
                if let initialAnchor {
                    playhouse_scrolled_window_initial_anchor(native.widgetPointer, initialAnchor)
                }
                startAction?.attach(to: native.widgetPointer)
                reader?.attach(to: native)
                endWatch.attach(to: native.opaquePointer)
                anchorRequest.update(native, target: target, request: request)
            }
            .onDisappear {
                wheelWatch.detach()
                wheelWatch.action = nil
            }
    }

    private var axes: SwiftCrossUI.Axis.Set {
        switch axis {
        case "h": .horizontal
        case "both": [.horizontal, .vertical]
        default: .vertical
        }
    }
}

@MainActor
private final class PHGtkWheelWatch {
    var action: ((Double) -> Void)?
    private weak var scroll: Gtk.ScrolledWindow?
    private var controller: OpaquePointer?

    func attach(to window: Gtk.ScrolledWindow) {
        if scroll === window, (controller != nil) == (action != nil) { return }
        detach()
        scroll = window
        guard action != nil else { return }
        controller = playhouse_add_scroll_watch(window.widgetPointer, Unmanaged.passRetained(self).toOpaque(), 1, { context in
            if let context { Unmanaged<PHGtkWheelWatch>.fromOpaque(context).release() }
        }) { context, dy in
            MainActor.assumeIsolated {
                Unmanaged<PHGtkWheelWatch>.fromOpaque(context!).takeUnretainedValue().action?(-dy)
            }
        }
    }

    func detach() {
        if let scroll, let controller { gtk_widget_remove_controller(scroll.widgetPointer, controller) }
        controller = nil
        scroll = nil
    }
}

private enum PHGtkScrollReaderKey: PHEnvironmentKey {
    static let defaultValue: PHGtkScrollReader? = nil
}

private enum PHGtkScrollIndicatorsKey: PHEnvironmentKey {
    static let defaultValue = PHScrollIndicatorVisibility.automatic
}

private enum PHGtkInitialScrollAnchorKey: PHEnvironmentKey {
    static let defaultValue: Double? = nil
}

private enum PHGtkScrollStartActionKey: PHEnvironmentKey {
    static let defaultValue: PHGtkScrollStartAction? = nil
}

extension PHEnvironmentValues {
    fileprivate var phGtkScrollStartAction: PHGtkScrollStartAction? {
        get { self[PHGtkScrollStartActionKey.self] }
        set { self[PHGtkScrollStartActionKey.self] = newValue }
    }
    var phGtkScrollReader: PHGtkScrollReader? {
        get { self[PHGtkScrollReaderKey.self] }
        set { self[PHGtkScrollReaderKey.self] = newValue }
    }
    var phGtkScrollIndicators: PHScrollIndicatorVisibility {
        get { self[PHGtkScrollIndicatorsKey.self] }
        set { self[PHGtkScrollIndicatorsKey.self] = newValue }
    }
    var phGtkInitialScrollAnchor: Double? {
        get { self[PHGtkInitialScrollAnchorKey.self] }
        set { self[PHGtkInitialScrollAnchorKey.self] = newValue }
    }
}

@MainActor
final class PHGtkScrollReader {
    private weak var scroll: Gtk.ScrolledWindow?
    private var request: Task<Void, Never>?
    private(set) var isRestoringPrepend = false

    func attach(to scroll: Gtk.ScrolledWindow) {
        self.scroll = scroll
    }

    func followEnd() {
        guard let scroll else { return }
        playhouse_scrolled_window_follow_end(scroll.widgetPointer)
    }

    func scroll(to id: String, anchor: PHUnitPoint?, afterLayoutOf insertedID: String? = nil) {
        guard let scroll else { return }
        request?.cancel()
        isRestoringPrepend = insertedID != nil
        request = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled { self?.isRestoringPrepend = false }
            }
            let name = PHGtkScrollAnchor.prefix + id
            let insertedName = insertedID.map { PHGtkScrollAnchor.prefix + $0 }
            // An existing target can still be allocated at its old position as rows are prepended.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(30))
                guard !Task.isCancelled, gtk_widget_get_mapped(scroll.widgetPointer) != 0 else { return }
                let aligned = if let insertedName {
                    playhouse_scrolled_window_align_named(scroll.widgetPointer, name, anchor?.y ?? 0, insertedName)
                } else {
                    playhouse_scrolled_window_align_named(scroll.widgetPointer, name, anchor?.y ?? 0, nil)
                }
                if aligned != 0 { return }
            }
        }
    }
}

extension SwiftCrossUI.View {
    package func phOnScrollUpToTop(_ action: @escaping @MainActor () -> Void) -> some SwiftCrossUI.View {
        PHGtkScrollStartObserved(content: self, action: action)
    }
}

@MainActor
private final class PHGtkScrollStartAction {
    var action: (() -> Void)?

    func attach(to widget: UnsafeMutablePointer<GtkWidget>) {
        playhouse_gtk_watch_scroll_start(widget, Unmanaged.passRetained(self).toOpaque(), { context in
            MainActor.assumeIsolated {
                Unmanaged<PHGtkScrollStartAction>.fromOpaque(context!).takeUnretainedValue().action?()
            }
        }, { context in
            Unmanaged<PHGtkScrollStartAction>.fromOpaque(context!).release()
        })
    }
}

private struct PHGtkScrollStartObserved<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let action: @MainActor () -> Void
    @State private var handler = PHGtkScrollStartAction()

    var body: some SwiftCrossUI.View {
        handler.action = action
        return content.environment(\.phGtkScrollStartAction, handler)
    }
}

/// A Stack's `scrollID`, kept as its widget name so an enclosing scroll view can find it.
@MainActor
package enum PHGtkScrollAnchor {
    static let prefix = "playhouse-scroll-"

    package static func mark(_ widget: Gtk.Widget, _ scrollID: String?) {
        let pointer = widget.widgetPointer
        if let scrollID {
            gtk_widget_set_name(pointer, prefix + scrollID)
        } else if let name = gtk_widget_get_name(pointer), String(cString: name).hasPrefix(prefix) {
            gtk_widget_set_name(pointer, "")
        }
    }
}

/// Scrolls to the marked Stack once per new request, after the expanded content has laid out.
@MainActor
final class PHScrollAnchorRequest {
    private var handled: Int?

    func update(_ scroll: Gtk.ScrolledWindow, target: String?, request: Int?) {
        guard request != handled else { return }
        let first = handled == nil
        handled = request
        // The first request seen is the one the view was built with, not a new one.
        guard !first || (request ?? 0) > 0, let target else { return }
        let name = PHGtkScrollAnchor.prefix + target
        phGtkAfterNextLayout(of: scroll.widgetPointer) { [weak self] widget in
            guard let self, self.handled == request else { return true }
            return playhouse_scrolled_window_scroll_to_named(widget, name) != 0
        }
    }
}

/// GTK tick callbacks run before layout. Start on the second tick so the first frame has
/// allocated the content and updated the scroll range. Retry while the target is being mounted.
@MainActor
private func phGtkAfterNextLayout(
    of widget: UnsafeMutablePointer<GtkWidget>,
    perform: @escaping @MainActor (UnsafeMutablePointer<GtkWidget>) -> Bool
) {
    final class Pending {
        let perform: @MainActor (UnsafeMutablePointer<GtkWidget>) -> Bool
        var frames = 0

        init(perform: @escaping @MainActor (UnsafeMutablePointer<GtkWidget>) -> Bool) {
            self.perform = perform
        }
    }
    let pending = Unmanaged.passRetained(Pending(perform: perform)).toOpaque()
    _ = gtk_widget_add_tick_callback(widget, { widget, _, context in
        let pending = Unmanaged<Pending>.fromOpaque(context!).takeUnretainedValue()
        pending.frames += 1
        guard pending.frames >= 2 else { return 1 }
        let finished = MainActor.assumeIsolated { pending.perform(widget!) }
        return finished || pending.frames >= 11 ? 0 : 1
    }, pending, { context in
        Unmanaged<Pending>.fromOpaque(context!).release()
    })
}

/// Reports reaching the end of a vertical scroll view: when its last pixels scroll into view,
/// or when its content fits without scrolling.
@MainActor
final class PHScrollEndWatch {
    var onEndReached: (() -> Void)?
    private var adjustment: UnsafeMutablePointer<GtkAdjustment>?
    private var wasAtEnd = false
    private var generation = 0
    private var scrolledWindow: UnsafeMutablePointer<GtkWidget>?

    func attach(to scrolledWindow: OpaquePointer?) {
        guard onEndReached != nil, adjustment == nil, let scrolledWindow else { return }
        self.scrolledWindow = UnsafeMutablePointer(scrolledWindow)
        let adjustment = gtk_scrolled_window_get_vadjustment(scrolledWindow)
        self.adjustment = adjustment
        // Retained for the adjustment's lifetime: its signals can outlive this view's state.
        let box = Unmanaged.passRetained(self).toOpaque()
        for signal in ["value-changed", "changed"] {
            _ = playhouse_connect_adjustment(adjustment, signal, box) { context in
                MainActor.assumeIsolated { Unmanaged<PHScrollEndWatch>.fromOpaque(context!).takeUnretainedValue().check() }
            }
        }
        // A Scroll that goes away reports no pending end, and its freed adjustment is never read.
        g_object_weak_ref(UnsafeMutablePointer(OpaquePointer(adjustment)), { context, _ in
            MainActor.assumeIsolated {
                let watch = Unmanaged<PHScrollEndWatch>.fromOpaque(context!).takeUnretainedValue()
                watch.adjustment = nil
                watch.wasAtEnd = false
                watch.generation += 1
            }
        }, box)
        check()
    }

    /// As macOS's `AtomScroll.checkEnd`, the end counts as reached only while it is still in
    /// view 0.15 s later: GTK can lay the content out once before the rows its model already
    /// holds are built (the board's archive then read as fitting and asked for a second page).
    /// Building those rows can hold the main loop past the 0.15 s, and the timer's continuation
    /// then runs ahead of the layout that adds them, so the end is read again only once two
    /// frames have started: the second begins after the first one's layout has finished.
    private func check() {
        guard let atEnd = isAtEnd, atEnd != wasAtEnd else { return }
        wasAtEnd = atEnd
        generation += 1
        guard atEnd else { return }
        let generation = generation
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard self.generation == generation, self.isAtEnd == true else { return }
            self.afterNextLayout {
                guard self.generation == generation, self.isAtEnd == true else { return }
                self.onEndReached?()
            }
        }
    }

    /// Runs `action` at the start of the second frame from now, once the frame clock has laid
    /// out whatever was pending. A scroll view that goes away first drops it.
    private func afterNextLayout(_ action: @escaping @MainActor () -> Void) {
        guard adjustment != nil, let scrolledWindow else { return }
        phGtkAfterNextLayout(of: scrolledWindow) { _ in
            action()
            return true
        }
    }

    private var isAtEnd: Bool? {
        // Until the scroll view is laid out its adjustment is all zeros, which would read as
        // content that fits and ask for the next page at once.
        guard let adjustment, gtk_adjustment_get_page_size(adjustment) > 0 else { return nil }
        return gtk_adjustment_get_value(adjustment) + gtk_adjustment_get_page_size(adjustment) >= gtk_adjustment_get_upper(adjustment) - 40
    }
}
extension SwiftCrossUI.View {
    /// SwiftUI's `onAppear` for a row of a lazy stack, which runs once the row scrolls into
    /// view. A GTK stack builds every row at once, so its own `onAppear` would run for rows
    /// that are still out of sight (a list's last row asking for its next page right away).
    public func onAppearInLazyStack(perform action: @escaping @MainActor () -> Void) -> some SwiftCrossUI.View {
        PHScrollAppearanceView(content: self, action: action)
    }
}

@MainActor
private final class PHScrollAppearanceHandler {
    var action: () -> Void = {}
}

private struct PHScrollAppearanceView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let action: @MainActor () -> Void
    @State private var handler = PHScrollAppearanceHandler()

    var body: some SwiftCrossUI.View {
        handler.action = action
        let handler = handler
        return inspectedNode(content) { widget in
            playhouse_gtk_on_scroll_appearance(widget.widgetPointer, Unmanaged.passRetained(handler).toOpaque(), { context in
                MainActor.assumeIsolated { Unmanaged<PHScrollAppearanceHandler>.fromOpaque(context!).takeUnretainedValue().action() }
            }, { context in
                Unmanaged<PHScrollAppearanceHandler>.fromOpaque(context!).release()
            })
        }
    }
}
#endif
