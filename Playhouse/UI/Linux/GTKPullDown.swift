#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkPullDown: PHView {
    private let props: MenuProps
    private let common: AtomCommon
    private let onMenu: (String) -> Void

    package init(props: MenuProps, common: AtomCommon, onMenu: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onMenu = onMenu
    }

    /// SwiftCrossUI's GTK representable keeps the value it was first created with, so each render
    /// hands the anchor its menu through this box: a skill's menu follows the skill (Enable once it
    /// is off, Remove Outside Link once it is linked) instead of keeping its first items.
    @State private var latest = LatestMenu()

    package var body: some PHView {
        let _ = { latest.value = (props, common, onMenu) }()
        Anchor(latest: latest, rendered: (props, common, onMenu))
    }

    @MainActor
    private final class LatestMenu {
        var value: (MenuProps, AtomCommon, (String) -> Void)?
    }

    private struct Anchor: GtkWidgetRepresentable {
        let latest: LatestMenu
        let rendered: (MenuProps, AtomCommon, (String) -> Void)

        func makeGtkWidget(context: Context) -> MenuAnchor { MenuAnchor() }
        func updateGtkWidget(_ widget: MenuAnchor, context: Context) {
            let (props, common, onMenu) = latest.value ?? rendered
            GTKInputAppearance.apply("ph-input-menu", dark: context.environment.colorScheme == .dark, to: widget.widgetPointer)
            widget.configure(props, common: common, onMenu: onMenu)
        }
    }
}

private final class MenuAnchor: Gtk.Widget {
    convenience init() {
        self.init(gtk_menu_button_new())
    }

    private var groups: [[MenuProps.Item]]?
    private var menu: Gtk.Popover?
    private var rows: [Gtk.Button] = []
    private var onMenu: ((String) -> Void)?
    private var displayedLabel: Label?

    private struct Label: Equatable {
        let text: String?
        let icon: PHIcon?
        let iconSize: Int32
    }

    func configure(_ props: MenuProps, common: AtomCommon, onMenu: @escaping (String) -> Void) {
        self.onMenu = onMenu
        let nextLabel = Label(text: props.text.flatMap { $0.isEmpty ? nil : $0 },
                              icon: props.icon.map(PHIcon.init(named:)),
                              iconSize: Int32(min(128, max(1, props.size ?? 16)).rounded()))
        if displayedLabel != nextLabel {
            displayedLabel = nextLabel
            setLabel(nextLabel)
        }
        gtk_menu_button_set_always_show_arrow(opaquePointer, props.indicator == true ? 1 : 0)
        let bordered = props.style == "bordered"
        gtk_menu_button_set_has_frame(opaquePointer, bordered ? 1 : 0)
        if bordered { gtk_widget_add_css_class(widgetPointer, "ph-input-bordered") }
        else { gtk_widget_remove_css_class(widgetPointer, "ph-input-bordered") }
        gtk_widget_set_sensitive(widgetPointer, props.disabled == true ? 0 : 1)
        gtk_widget_set_cursor_from_name(widgetPointer, props.disabled == true ? nil : "pointer")
        playhouse_set_tooltip_text(widgetPointer, common.help ?? common.label ?? props.text)
        applyGTKAccessibility(common, to: self)
        if groups != props.items {
            groups = props.items
            replaceMenu(props.items)
        }
    }

    private func setLabel(_ label: Label) {
        // GTK configures its widgets on the main thread only.
        if let image = label.icon.flatMap({ icon in MainActor.assumeIsolated { PHBundledIcons.image(icon) } }) {
            gtk_image_set_pixel_size(OpaquePointer(image), label.iconSize)
            if let text = label.text, let content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6) {
                let box = UnsafeMutableRawPointer(content).assumingMemoryBound(to: GtkBox.self)
                gtk_box_append(box, image)
                gtk_box_append(box, gtk_label_new(text))
                gtk_menu_button_set_child(opaquePointer, content)
            } else {
                gtk_menu_button_set_child(opaquePointer, image)
            }
        } else if let text = label.text {
            gtk_menu_button_set_label(opaquePointer, text)
        } else {
            gtk_menu_button_set_icon_name(opaquePointer, "open-menu-symbolic")
        }
    }

    private func replaceMenu(_ groups: [[MenuProps.Item]]) {
        guard let model = g_menu_new() else { return }
        defer { g_object_unref(UnsafeMutableRawPointer(model)) }
        for (groupIndex, items) in groups.enumerated() where !items.isEmpty {
            guard let section = g_menu_new() else { continue }
            defer { g_object_unref(UnsafeMutableRawPointer(section)) }
            for itemIndex in items.indices {
                guard let placeholder = g_menu_item_new(nil, nil) else { continue }
                g_menu_item_set_attribute_value(placeholder, "custom", g_variant_new_string("group\(groupIndex)-row\(itemIndex)"))
                g_menu_append_item(section, placeholder)
                g_object_unref(UnsafeMutableRawPointer(placeholder))
            }
            g_menu_append_section(model, nil, UnsafeMutablePointer<GMenuModel>(section))
        }
        let popup = Gtk.Popover(gtk_popover_menu_new_from_model(UnsafeMutablePointer<GMenuModel>(model)))
        var newRows: [Gtk.Button] = []
        for (groupIndex, items) in groups.enumerated() {
            for (itemIndex, item) in items.enumerated() {
                let row = Gtk.Button(label: item.title)
                    // no-pointer: the native menu supplies item tracking.
                    // no-tooltip: the menu item displays its action name.
                row.hasFrame = false
                applyGTKAccessibility(AtomCommon(testID: item.testID, label: item.title, help: item.help), to: row)
                gtk_widget_add_css_class(row.widgetPointer, "model")
                gtk_widget_set_sensitive(row.widgetPointer, item.disabled == true || item.informational == true ? 0 : 1)
                if item.destructive == true { gtk_widget_add_css_class(row.widgetPointer, "destructive-action") }
                if let image = (item.icon.map(PHIcon.init(named:)) ?? (item.checked == true ? .checkmark : nil))
                    .flatMap({ icon in MainActor.assumeIsolated { PHBundledIcons.image(icon) } }),
                   let content = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 6) {
                    let box = UnsafeMutableRawPointer(content).assumingMemoryBound(to: GtkBox.self)
                    let button = UnsafeMutableRawPointer(row.widgetPointer).assumingMemoryBound(to: GtkButton.self)
                    gtk_box_append(box, image)
                    gtk_box_append(box, gtk_label_new(item.title))
                    gtk_button_set_child(button, content)
                }
                row.clicked = { [weak self] _ in
                    guard let self else { return }
                    gtk_menu_button_popdown(self.opaquePointer)
                    self.onMenu?(item.id)
                }
                gtk_popover_menu_add_child(OpaquePointer(popup.widgetPointer), row.widgetPointer, "group\(groupIndex)-row\(itemIndex)")
                row.parentWidget = popup
                newRows.append(row)
            }
        }
        // Clearing the popup first disables the native toggle button and cancels a held press.
        // GTK detaches the previous popup itself when attaching the replacement.
        gtk_menu_button_set_popover(opaquePointer, popup.widgetPointer)
        menu = popup
        rows = newRows
    }
}
#endif
