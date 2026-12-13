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

        /// Styled and labelled before GTK first measures it: measured unstyled, the anchor kept
        /// GTK's 34-point button height and pushed its row down.
        func makeGtkWidget(context: Context) -> MenuAnchor {
            let anchor = MenuAnchor()
            updateGtkWidget(anchor, context: context)
            return anchor
        }

        func updateGtkWidget(_ widget: MenuAnchor, context: Context) {
            let (props, common, onMenu) = latest.value ?? rendered
            let environment = context.environment
            GTKInputAppearance.apply("ph-input-menu", dark: environment.colorScheme == .dark, to: widget.widgetPointer)
            widget.configure(props, common: common, label: MenuLabel(props, environment: environment), onMenu: onMenu)
        }
    }
}

/// What a Menu atom's anchor shows, resolved for its window: the macOS pull-down's symbol, text
/// and arrow at the sizes and weights the props name.
private struct MenuLabel: Equatable {
    enum Indicator: Equatable { case none, chevron, upDown }

    let text: String?
    let icon: PHIcon?
    let badge: PHIcon?
    let iconSize: Double
    let iconWeight: Font.Weight
    let textSize: Double
    let textWeight: Font.Weight
    let textColor: Gtk.Color
    let iconColor: Gtk.Color
    let indicator: Indicator
    let popUp: Bool

    @MainActor
    init(_ props: MenuProps, environment: EnvironmentValues) {
        func resolved(_ color: SwiftCrossUI.Color) -> Gtk.Color {
            let rgba = color.resolve(in: environment)
            return Gtk.Color(rgba.red, rgba.green, rgba.blue, rgba.opacity)
        }
        text = props.text.flatMap { $0.isEmpty ? nil : $0 }
        icon = props.icon.map(PHIcon.init(named:))
        badge = props.badgeIcon.map(PHIcon.init(named:))
        iconSize = min(128, max(1, props.size ?? 13))
        iconWeight = Self.weight(props.weight)
        textSize = min(128, max(1, props.textSize ?? 13))
        textWeight = Self.weight(props.textWeight)
        popUp = props.style == "bordered"
        indicator = props.indicator == true ? (popUp ? .upDown : .chevron) : .none
        if popUp {
            // A pop-up button's title is the control's text color.
            textColor = resolved(GTKAtomAppearance.contentColor(nil))
            iconColor = textColor
        } else if let tint = environment.phTint {
            // In a window with a tint, AppKit draws a borderless pull-down's whole label in it,
            // whatever color the label names (the composer's provider picker, a row's ⋯ menu).
            textColor = resolved(tint)
            iconColor = textColor
        } else {
            // Without one, its title and arrow take the label color and its symbol its own.
            textColor = resolved(GTKAtomAppearance.contentColor(nil))
            iconColor = resolved(GTKAtomAppearance.contentColor(props.color ?? "secondary"))
        }
    }

    private static func weight(_ name: String?) -> Font.Weight {
        switch name {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: .regular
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
    private var displayedLabel: MenuLabel?
    /// The label's parts, kept so their CSS stays applied.
    private var labelParts: [Gtk.Widget] = []

    func configure(_ props: MenuProps, common: AtomCommon, label: MenuLabel, onMenu: @escaping (String) -> Void) {
        self.onMenu = onMenu
        if displayedLabel != label {
            displayedLabel = label
            setLabel(label)
        }
        // The label draws its own indicator, in the label's color, instead of GTK's arrow.
        gtk_menu_button_set_always_show_arrow(opaquePointer, 0)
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

    private func setLabel(_ label: MenuLabel) {
        guard label.icon != nil || label.badge != nil || label.text != nil else {
            labelParts = []
            gtk_menu_button_set_icon_name(opaquePointer, "open-menu-symbolic")
            return
        }
        let row = Gtk.Box(orientation: .horizontal, spacing: 5)
        var parts: [Gtk.Widget] = [row]
        func add(_ part: Gtk.Widget?, to box: Gtk.Box) {
            guard let part else { return }
            gtk_widget_set_valign(part.widgetPointer, GTK_ALIGN_CENTER)
            box.add(part)
            parts.append(part)
        }
        if let icon = label.icon {
            add(Self.glyph(icon, pointSize: label.iconSize, weight: label.iconWeight, color: label.iconColor), to: row)
        }
        if let badge = label.badge {
            add(Self.glyph(badge, pointSize: label.textSize, weight: label.textWeight, color: label.iconColor), to: row)
        }
        // AppKit's pull-down arrow sits 3 points after the title, closer than the label's 5.
        let titled = label.text != nil && label.indicator == .chevron
        let trailing = titled ? Gtk.Box(orientation: .horizontal, spacing: 3) : row
        if titled { add(trailing, to: row) }
        if let text = label.text {
            let title = Gtk.Label(string: text)
            title.css.set(properties: Self.textCSS(size: label.textSize, weight: label.textWeight, color: label.textColor))
            add(title, to: trailing)
            if label.popUp {
                // A pop-up button's title starts at its leading edge and its chevrons sit at the
                // trailing one, as in AppKit.
                gtk_widget_set_hexpand(title.widgetPointer, 1)
                gtk_label_set_xalign(OpaquePointer(title.widgetPointer), 0)
            }
        }
        switch label.indicator {
        case .none: break
        case .chevron:
            // A small bold chevron in the title's color.
            add(Self.glyph(.chevronDown, pointSize: 7, weight: .bold, color: label.textColor), to: trailing)
        case .upDown:
            // AppKit's pop-up arrows: a chevron up over a chevron down.
            let arrows = Gtk.Box(orientation: .vertical, spacing: 1)
            for chevron in [PHIcon.chevronUp, .chevronDown] {
                add(Self.glyph(chevron, pointSize: 6, weight: .bold, color: label.textColor), to: arrows)
            }
            add(arrows, to: row)
        }
        gtk_menu_button_set_child(opaquePointer, row.widgetPointer)
        labelParts = parts
    }

    /// A bundled glyph at its SF Symbol frame for `pointSize`, as the Icon atom draws it. A
    /// GtkImage, which keeps the size it is given (a GtkPicture asks for the SVG's own size).
    private static func glyph(_ icon: PHIcon, pointSize: Double, weight: Font.Weight, color: Gtk.Color) -> Gtk.Widget? {
        // GTK configures its widgets on the main thread only.
        MainActor.assumeIsolated {
            guard let glyph = PHBundledIcons.glyph(icon), let paintable = PHBundledIcons.paintable(icon, weight: weight),
                  let pointer = gtk_image_new_from_paintable(paintable) else { return nil }
            let image = Gtk.Widget(pointer)
            let frame = glyph.size(pointSize: pointSize)
            gtk_image_set_pixel_size(OpaquePointer(pointer), Int32(max(1, max(frame.width, frame.height).rounded())))
            image.css.set(properties: [
                .foregroundColor(color),
                CSSProperty(key: "-gtk-icon-weight", value: "\(Int(PHBundledIcons.gtkWeight(weight)))"),
            ])
            return image
        }
    }

    private static func cssWeight(_ weight: Font.Weight) -> Int {
        switch weight {
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        default: 400
        }
    }

    /// The text's font as a Text atom's: the app's system family and tracking at the size and
    /// weight the props name.
    private static func textCSS(size: Double, weight: Font.Weight, color: Gtk.Color) -> [CSSProperty] {
        var properties: [CSSProperty] = [
            .foregroundColor(color), .fontSize(size), .fontWeight(cssWeight(weight)),
        ]
        if let family = GtkBackend.systemFontFamily {
            properties.append(.fontFamily("\"\(family)\""))
        }
        if let tracking = GtkBackend.systemFontTracking?(size, weight), tracking != 0 {
            properties.append(CSSProperty(key: "letter-spacing", value: "\(tracking)px"))
        }
        return properties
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
