#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

extension PHView {
    @PHViewBuilder
    package func phAccessibility(_ common: AtomCommon) -> some PHView {
        if common.testID != nil || common.label != nil || common.hint != nil || common.help != nil || common.value != nil
            || common.decorative == true {
            inspect(.afterUpdate) { widget in
                applyGTKAccessibility(common, to: widget)
                // A decorative atom is left out of the accessibility tree, as macOS hides it.
                if common.decorative == true { playhouse_gtk_set_accessible_hidden(widget.widgetPointer, 1) }
            }
        } else {
            self
        }
    }
}

func applyGTKAccessibility(_ common: AtomCommon, to widget: Gtk.Widget) {
    let fields = gtkAccessibleTexts(common)
    playhouse_gtk_accessibility(widget.widgetPointer, common.testID, common.label, fields.description, fields.help)
    labelRepresentedImage(of: widget, common.label)
}

/// A representable GTK widget sits inside a generic wrapper, whose role GTK forbids a name, so an
/// image atom's label (the board's "Playhouse logo") would never reach AT-SPI. The image itself
/// takes the label, as macOS exposes a labelled image.
private func labelRepresentedImage(of widget: Gtk.Widget, _ label: String?) {
    let wrapper = widget.widgetPointer
    guard let label, gtk_accessible_get_accessible_role(OpaquePointer(wrapper)) == GTK_ACCESSIBLE_ROLE_GENERIC,
          let child = gtk_widget_get_first_child(wrapper), gtk_widget_get_next_sibling(child) == nil,
          gtk_accessible_get_accessible_role(OpaquePointer(child)) == GTK_ACCESSIBLE_ROLE_IMG else { return }
    playhouse_gtk_set_accessible_label(child, label)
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
