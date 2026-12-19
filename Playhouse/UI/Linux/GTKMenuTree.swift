#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

/// One row of a `PHGtkMenuTree`: a command, a checkable command, a line of information, or a
/// submenu of its own sections, as the rows of a macOS menu-bar menu.
package struct PHMenuTreeEntry: Equatable {
    package enum Kind: Equatable {
        case action
        case toggle(isOn: Bool)
        case info
        case submenu([PHMenuTreeSection])
    }

    package var id: String
    package var title: String
    /// The row's leading icon, as a macOS menu item's image.
    package var icon: PHIcon?
    package var testID: String?
    package var help: String?
    package var disabled = false
    package var kind: Kind = .action

    package init(id: String, title: String, icon: PHIcon? = nil, testID: String? = nil, help: String? = nil, disabled: Bool = false, kind: Kind = .action) {
        self.id = id
        self.title = title
        self.icon = icon
        self.testID = testID
        self.help = help
        self.disabled = disabled
        self.kind = kind
    }
}

/// A group of rows, separated from the next, with an optional header (macOS's section title).
package struct PHMenuTreeSection: Equatable {
    package var title: String?
    package var entries: [PHMenuTreeEntry]

    package init(title: String? = nil, entries: [PHMenuTreeEntry]) {
        self.title = title
        self.entries = entries
    }
}

/// A menu button whose menu holds sections and submenus, for the GTK window's app bar menus
/// (macOS keeps them in its menu bar). Choosing a row calls `onSelect` with its id. The menu is
/// rebuilt only when its rows change, so a refresh that changes nothing leaves an open submenu open.
package struct PHGtkMenuTree: PHView {
    private let title: String
    private let testID: String?
    private let sections: [PHMenuTreeSection]
    private let onSelect: (String) -> Void
    @State private var latest = Latest()

    package init(title: String, testID: String?, sections: [PHMenuTreeSection], onSelect: @escaping (String) -> Void) {
        self.title = title
        self.testID = testID
        self.sections = sections
        self.onSelect = onSelect
    }

    @MainActor
    private final class Latest {
        var onSelect: ((String) -> Void)?
        var sections: [PHMenuTreeSection] = []
    }

    package var body: some PHView {
        let _ = { latest.onSelect = onSelect; latest.sections = sections }()
        Anchor(title: title, testID: testID, latest: latest)
    }

    private struct Anchor: GtkWidgetRepresentable {
        let title: String
        let testID: String?
        let latest: Latest

        /// Styled and labelled before GTK first measures it, as the Menu atom's anchor.
        func makeGtkWidget(context: Context) -> MenuTreeButton {
            let button = MenuTreeButton()
            updateGtkWidget(button, context: context)
            return button
        }

        func updateGtkWidget(_ widget: MenuTreeButton, context: Context) {
            // The Menu atom's anchor, titled with its chevron: the desktop's theme never picks
            // the title's font or color.
            let environment = context.environment
            GTKInputAppearance.apply("ph-input-menu", dark: environment.colorScheme == .dark, to: widget.widgetPointer)
            let label = MenuLabel(MenuProps(text: title, indicator: true, items: []), environment: environment)
            widget.configure(title: title, label: label, testID: testID, sections: latest.sections) { [latest] id in latest.onSelect?(id) }
        }
    }
}

private final class MenuTreeButton: Gtk.Widget {
    convenience init() {
        self.init(gtk_menu_button_new())
    }

    private var sections: [PHMenuTreeSection]?
    private var rows: [Gtk.Button] = []
    private var onSelect: ((String) -> Void)?

    private var displayedLabel: MenuLabel?
    /// The label's parts, kept so their CSS stays applied.
    private var labelParts: [Gtk.Widget] = []

    func configure(title: String, label: MenuLabel, testID: String?, sections: [PHMenuTreeSection], onSelect: @escaping (String) -> Void) {
        self.onSelect = onSelect
        if displayedLabel != label {
            displayedLabel = label
            labelParts = label.install(in: opaquePointer)
        }
        // The label draws its own chevron, in the title's color, instead of GTK's arrow.
        gtk_menu_button_set_always_show_arrow(opaquePointer, 0)
        gtk_menu_button_set_has_frame(opaquePointer, 0)
        gtk_widget_set_cursor_from_name(widgetPointer, "pointer")
        playhouse_gtk_accessibility(widgetPointer, testID, title, nil, nil)
        if self.sections != sections {
            self.sections = sections
            rebuild(sections)
        }
    }

    private var popovers: [Gtk.Popover] = []

    private func rebuild(_ sections: [PHMenuTreeSection]) {
        gtk_menu_button_set_popover(opaquePointer, nil)
        for popover in popovers.dropFirst() { gtk_widget_unparent(popover.widgetPointer) }
        rows = []
        popovers = []
        gtk_menu_button_set_popover(opaquePointer, makeMenu(sections).widgetPointer)
        playhouse_menu_button_open_as_menu(widgetPointer)
    }

    /// A popover menu of `sections`. A submenu is a row of its own (GTK's submenu rows reach no
    /// accessibility client) that opens its menu in a popover beside it, as a menu bar's submenu.
    private func makeMenu(_ sections: [PHMenuTreeSection]) -> Gtk.Popover {
        var custom: [(String, PHMenuTreeEntry)] = []
        let menu = g_menu_new()
        for section in sections where !section.entries.isEmpty {
            guard let group = g_menu_new() else { continue }
            for entry in section.entries {
                let slot = "row\(rows.count + custom.count)"
                custom.append((slot, entry))
                guard let placeholder = g_menu_item_new(nil, nil) else { continue }
                g_menu_item_set_attribute_value(placeholder, "custom", g_variant_new_string(slot))
                g_menu_append_item(group, placeholder)
                g_object_unref(UnsafeMutableRawPointer(placeholder))
            }
            g_menu_append_section(menu, section.title, UnsafeMutablePointer<GMenuModel>(group))
            g_object_unref(UnsafeMutableRawPointer(group))
        }
        defer { g_object_unref(UnsafeMutableRawPointer(menu)) }
        let popup = Gtk.Popover(gtk_popover_menu_new_from_model(UnsafeMutablePointer<GMenuModel>(menu)))
        popovers.append(popup)
        for (slot, entry) in custom {
            // GTK configures its widgets on the main thread only.
            let row = MainActor.assumeIsolated {
                // A toggle that is off shows no mark and no gap for one, as an NSMenu item.
                var checked = false
                if case .toggle(true) = entry.kind { checked = true }
                var opensSubmenu = false
                if case .submenu = entry.kind { opensSubmenu = true }
                return PHGtkMenuRow.make(title: entry.title, icon: entry.icon, checked: checked, submenu: opensSubmenu)
            }
            applyGTKAccessibility(AtomCommon(testID: entry.testID, label: entry.title, help: entry.help), to: row)
            gtk_widget_set_sensitive(row.widgetPointer, entry.disabled || entry.kind == .info ? 0 : 1)
            var submenu: Gtk.Popover?
            switch entry.kind {
            case .toggle(let isOn):
                playhouse_gtk_accessibility_checked(row.widgetPointer, isOn ? 1 : 0)
            case .submenu(let children):
                let child = makeMenu(children)
                gtk_widget_set_parent(child.widgetPointer, row.widgetPointer)
                gtk_popover_set_position(child.popoverPointer, GTK_POS_RIGHT)
                submenu = child
            default:
                break
            }
            row.clicked = { [weak self] _ in
                guard let self else { return }
                MainActor.assumeIsolated {
                    PHControlDiagnostic(control: entry.testID ?? entry.title,
                                        state: ["kind": "menu_item", "disabled": String(entry.disabled)]).activate {
                        if let submenu {
                            gtk_popover_popup(submenu.popoverPointer)
                            return
                        }
                        for popover in self.popovers { gtk_popover_popdown(popover.popoverPointer) }
                        gtk_menu_button_popdown(self.opaquePointer)
                        self.onSelect?(entry.id)
                    }
                }
            }
            gtk_popover_menu_add_child(OpaquePointer(popup.widgetPointer), row.widgetPointer, slot)
            row.parentWidget = popup
            rows.append(row)
        }
        return popup
    }
}

private extension Gtk.Popover {
    var popoverPointer: UnsafeMutablePointer<GtkPopover> {
        UnsafeMutableRawPointer(widgetPointer).assumingMemoryBound(to: GtkPopover.self)
    }
}
#endif
