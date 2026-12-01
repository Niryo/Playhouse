#if os(Linux)
import CGtkPlayhouse
import Gtk
import SwiftCrossUI

package struct PHGtkScroll<Content: PHView>: PHView {
    let axis: String?
    let onEndReached: (() -> Void)?
    @PHViewBuilder var content: () -> Content
    @State private var endWatch = PHScrollEndWatch()

    package init(axis: String? = nil, onEndReached: (() -> Void)? = nil, @PHViewBuilder content: @escaping () -> Content) {
        self.axis = axis
        self.onEndReached = onEndReached
        self.content = content
    }

    package var body: some PHView {
        endWatch.onEndReached = onEndReached
        let endWatch = endWatch
        return SwiftCrossUI.ScrollView(axes, content)
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
                endWatch.attach(to: native.opaquePointer)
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

/// Reports reaching the end of a vertical scroll view: when its last pixels scroll into view,
/// or when its content fits without scrolling.
@MainActor
final class PHScrollEndWatch {
    var onEndReached: (() -> Void)?
    private var adjustment: UnsafeMutablePointer<GtkAdjustment>?
    private var wasAtEnd = false

    func attach(to scrolledWindow: OpaquePointer?) {
        guard onEndReached != nil, adjustment == nil, let scrolledWindow else { return }
        let adjustment = gtk_scrolled_window_get_vadjustment(scrolledWindow)
        self.adjustment = adjustment
        // Retained for the adjustment's lifetime: its signals can outlive this view's state.
        let box = Unmanaged.passRetained(self).toOpaque()
        for signal in ["value-changed", "changed"] {
            _ = playhouse_connect_adjustment(adjustment, signal, box) { context in
                MainActor.assumeIsolated { Unmanaged<PHScrollEndWatch>.fromOpaque(context!).takeUnretainedValue().check() }
            }
        }
        check()
    }

    private func check() {
        guard let adjustment else { return }
        let atEnd = gtk_adjustment_get_value(adjustment) + gtk_adjustment_get_page_size(adjustment) >= gtk_adjustment_get_upper(adjustment) - 40
        if atEnd && !wasAtEnd { onEndReached?() }
        wasAtEnd = atEnd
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
