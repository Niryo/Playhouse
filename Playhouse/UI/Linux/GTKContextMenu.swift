#if os(Linux)
import Foundation
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

extension PHView {
    package func phGtkContextMenu(_ items: [CardProps.MenuItem], taskID: UUID? = nil, diagnosticID: String? = nil, onSelect: @escaping (String) -> Void) -> some PHView {
        inspect(.afterUpdate) { widget in
            let existing = widget.eventControllers.compactMap { $0 as? GTKContextClick }.first
            guard !items.isEmpty else {
                existing?.pressed = nil
                return
            }
            let gesture = existing ?? GTKContextClick()
            gtk_gesture_single_set_button(gesture.opaquePointer, 3)
            gesture.pressed = { [weak widget, weak gesture] _, _, x, y in
                guard let widget, let gesture else { return }
                PHControlDiagnostic(control: "card-context-menu", taskID: taskID).activate(source: "mouse") {
                    gesture.open(on: widget, items: items, x: x, y: y, taskID: taskID, diagnosticID: diagnosticID, onSelect: onSelect)
                }
            }
            if existing == nil { widget.addEventController(gesture) }
        }
    }
}

private final class GTKContextClick: Gtk.GestureClick {
    private var openMenu: Gtk.Popover?
    private var menuItems: [Gtk.Button] = []

    private func popoverPointer(_ menu: Gtk.Popover) -> UnsafeMutablePointer<GtkPopover> {
        UnsafeMutableRawPointer(menu.widgetPointer).assumingMemoryBound(to: GtkPopover.self)
    }

    @MainActor
    func open(on widget: Gtk.Widget, items: [CardProps.MenuItem], x: Double, y: Double, taskID: UUID?, diagnosticID: String?, onSelect: @escaping (String) -> Void) {
        if let openMenu { gtk_popover_popdown(popoverPointer(openMenu)) }

        guard let model = g_menu_new() else { return }
        defer { g_object_unref(UnsafeMutableRawPointer(model)) }
        for index in items.indices {
            guard let entry = g_menu_item_new(nil, nil) else { continue }
            g_menu_item_set_attribute_value(entry, "custom", g_variant_new_string("item\(index)"))
            g_menu_append_item(model, entry)
            g_object_unref(UnsafeMutableRawPointer(entry))
        }
        let menu = Gtk.Popover(gtk_popover_menu_new_from_model(UnsafeMutablePointer<GMenuModel>(model)))
        menu.hasArrow = false
        menu.autohide = true
        // Explicit control labels and identifiers are needed because GTK's
        // model-generated buttons expose an empty name to AT-SPI.
        menuItems = items.enumerated().map { index, item in
            // As the macOS card's menu: every row has its icon (a circle when it names none), and
            // a destructive row is drawn like the others, as NSMenu draws it.
            let button = PHGtkMenuRow.make(title: item.title, icon: item.icon.map(PHIcon.init(named:)) ?? .circle)
            applyGTKAccessibility(AtomCommon(testID: item.testID, label: item.title), to: button)
            button.clicked = { [weak self, weak menu] _ in
                if let self, let menu { gtk_popover_popdown(self.popoverPointer(menu)) }
                PHControlDiagnostic(control: diagnosticID ?? item.testID ?? item.title, taskID: taskID,
                                    state: ["kind": "context_menu_item"]).activate { onSelect(item.id) }
            }
            gtk_popover_menu_add_child(OpaquePointer(menu.widgetPointer), button.widgetPointer, "item\(index)")
            button.parentWidget = menu
            return button
        }
        menu.closed = { [weak self, weak widget] closed in
            if let widget { playhouse_suppress_tooltips(widget.widgetPointer, 0) }
            gtk_widget_unparent(closed.widgetPointer)
            closed.parentWidget = nil
            if self?.openMenu === closed {
                self?.openMenu = nil
                self?.menuItems = []
            }
        }
        openMenu = menu
        gtk_widget_set_parent(menu.widgetPointer, widget.widgetPointer)
        menu.parentWidget = widget
        var anchor = GdkRectangle(x: Int32(x.rounded()), y: Int32(y.rounded()), width: 1, height: 1)
        // As a macOS context menu, its top leading corner at the pointer (GTK centers it there).
        gtk_widget_set_halign(menu.widgetPointer, GTK_ALIGN_START)
        gtk_popover_set_pointing_to(popoverPointer(menu), &anchor)
        // As on macOS, the menu hides the tooltips of what it opened over (such as a card's token
        // badge), which would otherwise show on top of its items and take their clicks.
        playhouse_suppress_tooltips(widget.widgetPointer, 1)
        gtk_popover_popup(popoverPointer(menu))
        if let first = menuItems.first {
            gtk_widget_grab_focus(first.widgetPointer)
        }
    }
}
#endif
