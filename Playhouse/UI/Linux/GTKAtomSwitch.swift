#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkSwitch: PHView {
    private let props: ToggleProps
    private let common: AtomCommon
    private let onToggle: () -> Void

    package init(props: ToggleProps, common: AtomCommon, onToggle: @escaping () -> Void) {
        self.props = props
        self.common = common
        self.onToggle = onToggle
    }

    package var body: some PHView {
        Control(props: props, common: common, onToggle: onToggle)
    }

    /// A native switch whose appearance is applied before GTK measures its preferred size.
    private struct Control: GtkWidgetRepresentable {
        let props: ToggleProps
        let common: AtomCommon
        let onToggle: () -> Void

        func makeGtkWidget(context: Context) -> Gtk.Switch {
            Gtk.Switch()
        }

        func updateGtkWidget(_ toggle: Gtk.Switch, context: Context) {
            let widget = toggle.widgetPointer
            GTKInputAppearance.apply("ph-input-switch", dark: context.environment.colorScheme == .dark, to: widget)
            // As AppKit's switch, the track of an on switch takes the window's tint.
            GTKInputAppearance.applyTint(context.environment.phControlTint.resolve(in: context.environment), to: widget)
            for size in ["mini", "small"] {
                let name = "ph-input-\(size)"
                if props.size == size { gtk_widget_add_css_class(widget, name) }
                else { gtk_widget_remove_css_class(widget, name) }
            }

            toggle.sensitive = context.environment.isEnabled && props.disabled != true
            toggle.withBlockedSignal(named: "notify::active") {
                toggle.active = props.isOn
            }
            toggle.notifyActive = { toggle, _ in
                if toggle.active != props.isOn { Task { @MainActor in onToggle() } }
            }
            let fields = gtkAccessibleTexts(common)
            playhouse_gtk_accessibility(widget, common.testID, common.label, fields.description, fields.help)
            gtk_widget_set_cursor_from_name(widget, toggle.sensitive ? "pointer" : nil)
            playhouse_set_tooltip_text(widget, common.help)
        }
    }
}
#endif
