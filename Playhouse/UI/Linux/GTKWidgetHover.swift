#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import SwiftCrossUI

/// What `phTrackHover` tells as the pointer enters (true) and leaves (false) the view. The owner
/// keeps one in its state and sets `changed` on every update, so the controller calls the latest.
public final class PHWidgetHover {
    public var changed: (Bool) -> Void = { _ in }

    public init() {}

    func install(on widget: Gtk.Widget) {
        let box = Unmanaged.passRetained(self).toOpaque()
        playhouse_gtk_add_hover_handler(widget.widgetPointer, box, { context, inside in
            let tracker = Unmanaged<PHWidgetHover>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { tracker.changed(inside != 0) }
        }, { context in
            Unmanaged<PHWidgetHover>.fromOpaque(context!).release()
        })
    }
}

extension SwiftCrossUI.View {
    /// `phOnHover` on the view's own widget: a motion controller rather than SwiftCrossUI's hover
    /// target, which wraps the view in a widget of its own. Apply it below another modifier (an
    /// `overlay`), since an `inspect` returned straight from a body never runs.
    public func phTrackHover(_ tracker: PHWidgetHover) -> some SwiftCrossUI.View {
        inspect(.onCreate) { tracker.install(on: $0) }
    }
}
#endif
