#if os(Linux)
import CGtkPlayhouse
import Gtk

/// A row of a GTK popover menu, laid out as an NSMenu item: its leading icon (or its checkmark
/// when it is on), its title from the leading edge, and a chevron when it opens a submenu. The
/// context menu, the pull-down menus and the app bar's menus all build their rows here, so they
/// share one row height, inset and highlight (the `ph-menu-row` styles in
/// `playhouse_popups_restyle`). GTK's model buttons can't be used: their rows reach no
/// accessibility client, so each row is a button placed in the menu's custom slot.
@MainActor
package enum PHGtkMenuRow {
    /// A row is a button in its menu's custom slot.
    package typealias Row = Gtk.Button

    package static func make(title: String, icon: PHIcon? = nil, checked: Bool = false, submenu: Bool = false) -> Row {
        let row = Gtk.Button()
            // no-pointer: GTK menus use the desktop's standard arrow cursor.
            // no-tooltip: the menu row displays its action name.
        row.hasFrame = false
        gtk_widget_add_css_class(row.widgetPointer, "ph-menu-row")
        gtk_widget_add_css_class(row.widgetPointer, "model")
        guard let content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0) else { return row }
        let box = UnsafeMutableRawPointer(content).assumingMemoryBound(to: GtkBox.self)
        if let leading = checked ? .checkmark : icon,
           // A row whose icon has no bundled glyph keeps its place, so its title lines up.
           let image = PHBundledIcons.image(leading) ?? gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0) {
            gtk_widget_add_css_class(image, "ph-menu-row-leading")
            gtk_box_append(box, image)
        }
        let label = gtk_label_new(title)
        gtk_widget_set_hexpand(label, 1)
        gtk_label_set_xalign(OpaquePointer(label), 0)
        gtk_box_append(box, label)
        if submenu, let chevron = PHBundledIcons.image(.chevronRight) {
            gtk_box_append(box, chevron)
        }
        gtk_button_set_child(UnsafeMutableRawPointer(row.widgetPointer).assumingMemoryBound(to: GtkButton.self), content)
        return row
    }
}
#endif
