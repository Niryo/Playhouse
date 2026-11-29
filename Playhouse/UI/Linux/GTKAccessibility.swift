#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

extension PHView {
    @PHViewBuilder
    package func phAccessibility(_ common: AtomCommon) -> some PHView {
        if common.testID != nil || common.label != nil || common.hint != nil || common.help != nil {
            inspect(.afterUpdate) { widget in
                applyGTKAccessibility(common, to: widget)
            }
        } else {
            self
        }
    }
}

func applyGTKAccessibility(_ common: AtomCommon, to widget: Gtk.Widget) {
    playhouse_gtk_accessibility(widget.widgetPointer, common.testID, common.label, common.hint ?? common.help)
}
#endif
