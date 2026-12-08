#if os(Linux)
import CGtkPlayhouse
import Gtk
import SwiftCrossUI

package struct PHGtkScroll<Content: PHView>: PHView {
    let axis: String?
    let onEndReached: (() -> Void)?
    /// Each new `scrollRequest` scrolls the descendant Stack whose `scrollID` is `scrollTo` to the top.
    var scrollTo: String? = nil
    var scrollRequest: Int? = nil
    @PHViewBuilder var content: () -> Content
    @State private var endWatch = PHScrollEndWatch()
    @State private var anchorRequest = PHScrollAnchorRequest()

    package init(axis: String? = nil, onEndReached: (() -> Void)? = nil, scrollTo: String? = nil, scrollRequest: Int? = nil,
                 @PHViewBuilder content: @escaping () -> Content) {
        self.axis = axis
        self.onEndReached = onEndReached
        self.scrollTo = scrollTo
        self.scrollRequest = scrollRequest
        self.content = content
    }

    package var body: some PHView {
        endWatch.onEndReached = onEndReached
        let endWatch = endWatch
        let anchorRequest = anchorRequest
        let target = scrollTo, request = scrollRequest
        return SwiftCrossUI.ScrollView(axes, content)
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
                endWatch.attach(to: native.opaquePointer)
                anchorRequest.update(native, target: target, request: request)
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

/// Scrolls to the marked Stack once per new request, on the next turn, once the content that
/// grows to reach it is laid out, as macOS's AtomScroll does.
@MainActor
final class PHScrollAnchorRequest {
    private var handled: Int?

    func update(_ scroll: Gtk.ScrolledWindow, target: String?, request: Int?) {
        guard request != handled else { return }
        let first = handled == nil
        handled = request
        // The first request seen is the one the view was built with, not a new one.
        guard !first || (request ?? 0) > 0, let target else { return }
        let pointer = scroll.widgetPointer
        let name = PHGtkScrollAnchor.prefix + target
        Task { @MainActor in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(30))
                if playhouse_scrolled_window_scroll_to_named(pointer, name) != 0 { return }
            }
        }
    }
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
        final class Pending {
            let action: @MainActor () -> Void
            var frames = 0
            init(_ action: @escaping @MainActor () -> Void) { self.action = action }
        }
        let pending = Unmanaged.passRetained(Pending(action)).toOpaque()
        _ = gtk_widget_add_tick_callback(scrolledWindow, { _, _, context in
            let pending = Unmanaged<Pending>.fromOpaque(context!).takeUnretainedValue()
            pending.frames += 1
            guard pending.frames >= 2 else { return 1 }
            MainActor.assumeIsolated { pending.action() }
            return 0
        }, pending, { context in
            Unmanaged<Pending>.fromOpaque(context!).release()
        })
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
