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
        SwiftCrossUI.Toggle("", isOn: Binding(
            get: { props.isOn },
            set: { value in if value != props.isOn { Task { @MainActor in onToggle() } } }
        ))
        .inspect(.afterUpdate) { widget in
            guard let control = switchDescendant(in: widget.widgetPointer) else { return }
            let fields = gtkAccessibleTexts(common)
            playhouse_gtk_accessibility(control, common.testID, common.label, fields.description, fields.help)
            gtk_widget_set_cursor_from_name(control, props.disabled == true ? nil : "pointer")
            gtk_widget_set_tooltip_text(control, common.help)
        }
        .toggleStyle(.switch)
        .labelsHidden()
        .disabled(props.disabled == true)
    }

    private func switchDescendant(in widget: UnsafeMutablePointer<GtkWidget>) -> UnsafeMutablePointer<GtkWidget>? {
        if gtk_accessible_get_accessible_role(OpaquePointer(widget)) == GTK_ACCESSIBLE_ROLE_SWITCH {
            return widget
        }
        var child = gtk_widget_get_first_child(widget)
        while let next = child {
            if let control = switchDescendant(in: next) { return control }
            child = gtk_widget_get_next_sibling(next)
        }
        return nil
    }
}
#endif
