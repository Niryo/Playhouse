#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkButton<Label: PHView>: PHView {
    private let props: ButtonProps
    private let common: AtomCommon
    private let action: () -> Void
    private let pointer: Bool
    private let onLongPress: (() -> Void)?
    private let label: () -> Label

    package init(props: ButtonProps, common: AtomCommon, action: @escaping () -> Void,
                 pointer: Bool = true, onLongPress: (() -> Void)? = nil, @PHViewBuilder label: @escaping () -> Label) {
        self.props = props
        self.common = common
        self.action = action
        self.pointer = pointer
        self.onLongPress = onLongPress
        self.label = label
    }

    package var body: some PHView {
        SwiftCrossUI.Button(action: { action() }) {
            if props.style == "menuItem", let title = props.title {
                SwiftCrossUI.Text(title)
            } else {
                if let selected = props.selected {
                    ForEach([selected], id: \.self) { _ in
                        label().fixedSize(horizontal: useIdealLabelWidth, vertical: false)
                    }
                } else if onLongPress != nil {
                    GTKFiniteButtonLabel(label: label())
                } else {
                    label().fixedSize(horizontal: useIdealLabelWidth, vertical: false)
                }
            }
        }
        .inspect(.afterUpdate) { button in
            applyGTKAccessibility(common, to: button)
            let selected: Int32 = props.selected.map { $0 ? 1 : 0 } ?? -1
            playhouse_gtk_accessibility_selection(button.widgetPointer, selected)
            setGTKClass("suggested-action", on: button, active: props.style == "prominent")
            setGTKClass("destructive-action", on: button, active: props.destructive == true)
            gtk_widget_set_cursor_from_name(button.widgetPointer, props.disabled == true || !pointer ? nil : "pointer")
            gtk_widget_set_tooltip_text(button.widgetPointer, common.help ?? common.label ?? props.title)
            if let onLongPress {
                let existing = button.eventControllers.compactMap { $0 as? GTKButtonLongPress }.first
                let gesture = existing ?? GTKButtonLongPress()
                gtk_gesture_single_set_button(gesture.opaquePointer, 1)
                gtk_event_controller_set_propagation_phase(gesture.opaquePointer, GTK_PHASE_CAPTURE)
                gesture.pressed = { source, _, _ in
                    gtk_gesture_set_state(source.opaquePointer, GTK_EVENT_SEQUENCE_CLAIMED)
                    onLongPress()
                }
                if existing == nil { button.addEventController(gesture) }
            }
        }
        .buttonStyle(style)
        .disabled(props.disabled == true)
    }

    private var useIdealLabelWidth: Bool {
        (props.style == nil || props.style == "plain") && common.width == nil &&
            common.maxWidth == nil && common.fillWidth != true
    }

    private var style: ButtonStyle {
        switch props.style {
        case "bordered", "prominent", "automatic": .bordered
        case "borderless", "menuItem", "link": .borderless
        default: .plain
        }
    }

    private func setGTKClass(_ name: String, on widget: Gtk.Widget, active: Bool) {
        if active { gtk_widget_add_css_class(widget.widgetPointer, name) }
        else { gtk_widget_remove_css_class(widget.widgetPointer, name) }
    }
}

private final class GTKButtonLongPress: Gtk.GestureLongPress {}

/// Stack layout probes at infinity to measure flexibility. The GTK button
/// converts its label size to integer device coordinates, so measure at the
/// label's ideal size on unbounded axes and use the real proposal otherwise.
private struct GTKFiniteButtonLabel<Label: PHView>: PHView {
    let label: Label

    var body: some PHView { label }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        var proposal = proposedSize
        if proposal.width?.isFinite == false { proposal.width = nil }
        if proposal.height?.isFinite == false { proposal.height = nil }
        return defaultComputeLayout(widget, children: children, proposedSize: proposal, environment: environment, backend: backend)
    }
}

package struct PHGtkSpinner: PHView {
    package let size: String?

    package init(size: String?) {
        self.size = size
    }

    package var body: some PHView {
        let diameter = size == "mini" ? 12.0 : size == "regular" ? 20.0 : 16.0
        SwiftCrossUI.ProgressView()
            .resizable()
            .frame(width: diameter, height: diameter)
    }
}

package struct PHGtkMultilineInput: PHView {
    private let text: PHBinding<String>
    private let common: AtomCommon
    private let lineLimit: Int

    package init(text: PHBinding<String>, common: AtomCommon, lineLimit: Int?) {
        self.text = text
        self.common = common
        self.lineLimit = max(1, lineLimit ?? 3)
    }

    package var body: some PHView {
        SwiftCrossUI.ScrollView(.vertical) {
            SwiftCrossUI.TextEditor(text: text)
                .phAccessibility(common)
        }
        .inspect(.onCreate) { scroll in
            gtk_scrolled_window_set_overlay_scrolling(scroll.opaquePointer, 1)
        }
        .frame(height: Double(lineLimit) * 19)
    }
}

package struct PHGtkSymbol: PHView {
    @Environment(\.self) private var environment
    private let name: PHIcon
    private let size: Double
    private let color: String?

    package init(name: PHIcon, size: Double?, color: String?) {
        self.name = name
        self.size = size ?? 13
        self.color = color
    }

    package var body: some PHView {
        let pixels = Int(exactly: size.rounded()).map { max(1, min($0, 1024)) } ?? 13
        let rgba = GTKAtomAppearance.color(color).resolve(in: environment)
        return NativeSymbol()
            .inspect(.afterUpdate) { widget in
                guard let image = (widget as? Gtk.Fixed)?.children.first as? Gtk.Image else { return }
                image.iconName = name.iconThemeName
                image.pixelSize = pixels
                image.css.set(property: .foregroundColor(Gtk.Color(rgba.red, rgba.green, rgba.blue, rgba.opacity)))
            }
            .frame(width: Double(pixels), height: Double(pixels))
    }

    private struct NativeSymbol: GtkWidgetRepresentable {
        func makeGtkWidget(context: Context) -> Gtk.Image { Gtk.Image() }
        func updateGtkWidget(_ gtkWidget: Gtk.Image, context: Context) {}
    }
}
#endif
