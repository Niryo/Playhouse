#if os(Linux)
import CGtkPlayhouse
import Gtk
import SwiftCrossUI

package struct PHGtkScroll<Content: PHView>: PHView {
    let axis: String?
    @PHViewBuilder var content: () -> Content

    package init(axis: String? = nil, @PHViewBuilder content: @escaping () -> Content) {
        self.axis = axis
        self.content = content
    }

    package var body: some PHView {
        SwiftCrossUI.ScrollView(axes, content)
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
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
#endif
