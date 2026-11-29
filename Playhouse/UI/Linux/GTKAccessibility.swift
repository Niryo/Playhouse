#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

extension PHView {
    @PHViewBuilder
    package func phAccessibility(_ common: AtomCommon) -> some PHView {
        if common.testID != nil || common.label != nil || common.hint != nil || common.help != nil || common.value != nil {
            inspect(.afterUpdate) { widget in
                applyGTKAccessibility(common, to: widget)
            }
        } else {
            self
        }
    }
}

func applyGTKAccessibility(_ common: AtomCommon, to widget: Gtk.Widget) {
    let fields = gtkAccessibleTexts(common)
    playhouse_gtk_accessibility(widget.widgetPointer, common.testID, common.label, fields.description, fields.help)
}

/// Where an atom's value, hint and help go on a GTK widget. AT-SPI shows a value only on a range
/// widget (`accessibilityValue` sets both), so the value is the description and a hint it
/// displaces joins the help text.
func gtkAccessibleTexts(_ common: AtomCommon) -> (description: String?, help: String?) {
    guard let value = common.value else { return (common.hint, common.help) }
    let help = [common.hint, common.help].compactMap { $0 }.joined(separator: " ")
    return (value, help.isEmpty ? nil : help)
}
#endif
