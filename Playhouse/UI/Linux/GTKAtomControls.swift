#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
@_spi(Backends) import SwiftCrossUI

package struct PHGtkButton<Label: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var taskID
    @Environment(\.self) private var environment
    private let diagnostic: PHControlDiagnostic?
    private let sourceFile: StaticString
    private let sourceLine: UInt
    @PHState private var activator = GTKButtonActivator()
    private let props: ButtonProps
    private let common: AtomCommon
    private let action: () -> Void
    private let pointer: Bool
    private let onLongPress: (() -> Void)?
    private let label: () -> Label

    package init(props: ButtonProps, common: AtomCommon, diagnostic: PHControlDiagnostic? = nil, file: StaticString = #fileID, line: UInt = #line, action: @escaping () -> Void,
                 pointer: Bool = true, onLongPress: (() -> Void)? = nil, @PHViewBuilder label: @escaping () -> Label) {
        self.diagnostic = diagnostic
        self.sourceFile = file
        self.sourceLine = line
        self.props = props
        self.common = common
        self.action = action
        self.pointer = pointer
        self.onLongPress = onLongPress
        self.label = label
    }

    package var body: some PHView {
        SwiftCrossUI.Button(action: {
            var details = controlDiagnostic
            if let widget = activator.widget {
                details.state["window"] = gtk_widget_get_root(widget.widgetPointer).map { String(describing: $0) }
            }
            details.activate(source: activator.consumeSource(), file: sourceFile, line: sourceLine, perform: action)
        }) {
            if props.style == "menuItem", let title = props.title {
                SwiftCrossUI.Text(title)
            } else {
                if let selected = props.selected {
                    ForEach([selected], id: \.self) { _ in
                        GTKIdealButtonLabel(label: label(), ideal: useIdealLabelWidth)
                    }
                } else if onLongPress != nil {
                    GTKFiniteButtonLabel(label: label())
                } else {
                    GTKIdealButtonLabel(label: label(), ideal: useIdealLabelWidth)
                }
            }
        }
        .inspect(.afterUpdate) { button in
            if hasBezel {
                GTKInputAppearance.apply("ph-input-button", dark: environment.colorScheme == .dark, to: button.widgetPointer)
            }
            // As AppKit, a prominent button's bezel takes the window's tint.
            GTKInputAppearance.applyTint(props.style == "prominent" ? environment.phControlTint.resolve(in: environment) : nil,
                                         to: button.widgetPointer)
            setGTKClass("ph-input-button", on: button, active: hasBezel)
            setGTKClass("ph-input-large", on: button, active: hasBezel && props.controlSize == "large")
            activator.widget = button
            playhouse_track_button_origin(button.widgetPointer)
            preferInnerButtons(button.widgetPointer)
            // As on macOS, clicking a button leaves keyboard focus where it was (a text field
            // being edited keeps Escape and Return); Tab still reaches the button.
            gtk_widget_set_focus_on_click(button.widgetPointer, 0)
            applyShortcut(props.shortcut, to: button.widgetPointer)
            applyGTKAccessibility(common, to: button)
            // A decorative button (one shown only on hover, while hidden) is left out of the
            // accessibility tree, as macOS hides it.
            playhouse_gtk_set_accessible_hidden(button.widgetPointer, common.decorative == true ? 1 : 0)
            let selected: Int32 = props.selected.map { $0 ? 1 : 0 } ?? -1
            playhouse_gtk_accessibility_selection(button.widgetPointer, selected)
            setGTKClass("suggested-action", on: button, active: props.style == "prominent")
            setGTKClass("destructive-action", on: button, active: props.destructive == true)
            gtk_widget_set_cursor_from_name(button.widgetPointer, props.disabled == true || !pointer ? nil : "pointer")
            playhouse_set_tooltip_text(button.widgetPointer, common.help ?? common.label ?? props.title)
            if let onLongPress {
                let existing = button.eventControllers.compactMap { $0 as? GTKButtonLongPress }.first
                let gesture = existing ?? GTKButtonLongPress()
                gtk_gesture_single_set_button(gesture.opaquePointer, 1)
                gtk_event_controller_set_propagation_phase(gesture.opaquePointer, GTK_PHASE_CAPTURE)
                gesture.pressed = { source, _, _ in
                    gtk_gesture_set_state(source.opaquePointer, GTK_EVENT_SEQUENCE_CLAIMED)
                    controlDiagnostic.activate(source: "long_press", file: sourceFile, line: sourceLine, perform: onLongPress)
                }
                if existing == nil { button.addEventController(gesture) }
            }
        }
        .buttonStyle(style)
        .environment(\.phButtonLabelColor, labelColor)
        .disabled(props.disabled == true)
    }

    /// As SwiftUI's link style draws its label in the accent color and its prominent style in white
    /// on the tinted bezel.
    private var labelColor: SwiftCrossUI.Color? {
        switch props.style {
        case "link": .accentColor
        case "prominent": .white
        default: nil
        }
    }

    private var controlDiagnostic: PHControlDiagnostic {
        diagnostic ?? PHControlDiagnostic(control: common.diagnosticControl, taskID: taskID,
                                          state: ["disabled": String(props.disabled == true)])
    }

    private var useIdealLabelWidth: Bool {
        (props.style == nil || props.style == "plain") && common.width == nil &&
            common.maxWidth == nil && common.fillWidth != true
    }

    private var hasBezel: Bool {
        props.style == "bordered" || props.style == "prominent" || props.style == "automatic"
    }

    private var style: ButtonStyle {
        switch props.style {
        // The atom supplies the bezel's padding in its label. A bordered SwiftCrossUI style
        // would also reserve the default GTK padding when laying out the button.
        case "bordered", "prominent", "automatic": .plain
        case "borderless", "menuItem", "link": .borderless
        default: .plain
        }
    }

    /// A modifier shortcut (`cmd+,`) activates the button from anywhere in its window, as
    /// SwiftUI's `keyboardShortcut`; Cmd is Ctrl on Linux. The default role makes Return press
    /// it, as a macOS default button, unless a text control has focus. The cancel role makes
    /// Escape press it once the focused control has passed on the key.
    private func applyShortcut(_ spec: String?, to widget: UnsafeMutablePointer<GtkWidget>) {
        let role = spec.flatMap(AtomShortcut.init)?.role
        playhouse_gtk_set_default_button(widget, role == .default ? 1 : 0)
        playhouse_gtk_set_cancel_button(widget, role == .cancel ? 1 : 0)
        guard let spec, let shortcut = AtomShortcut(spec), shortcut.role == nil else {
            playhouse_gtk_set_button_shortcut(widget, 0, 0, GdkModifierType(rawValue: 0), 0)
            return
        }
        // The same keys its hover hint names (`AtomShortcut.linuxModifiers`).
        var modifiers: UInt32 = 0
        for modifier in shortcut.linuxModifiers {
            switch modifier {
            case .ctrl: modifiers |= GDK_CONTROL_MASK.rawValue
            case .super: modifiers |= GDK_SUPER_MASK.rawValue
            case .alt: modifiers |= GDK_ALT_MASK.rawValue
            case .shift: modifiers |= GDK_SHIFT_MASK.rawValue
            }
        }
        var keyval: UInt32 = 0
        var character: UInt32 = 0
        switch shortcut.key {
        case .character(let value): character = value.unicodeScalars.first?.value ?? 0
        case .named(let named):
            keyval = switch named {
            case .return: UInt32(GDK_KEY_Return)
            case .escape: UInt32(GDK_KEY_Escape)
            case .tab: UInt32(GDK_KEY_Tab)
            case .space: UInt32(GDK_KEY_space)
            case .delete: UInt32(GDK_KEY_BackSpace)
            }
        }
        // These take their key ahead of the focused widget, which would keep it: a terminal with
        // the keyboard keeps the toggle's Ctrl+`, and GTK's text views keep Ctrl+. for their
        // emoji chooser, which Stop's Command-. becomes on Linux.
        let beforeFocus: Int32 = [AppShortcut.terminal, AppShortcut.stopResponse].contains(spec) ? 1 : 0
        playhouse_gtk_set_button_shortcut(widget, keyval, character, GdkModifierType(rawValue: modifiers), beforeFocus)
    }

    private func setGTKClass(_ name: String, on widget: Gtk.Widget, active: Bool) {
        if active { gtk_widget_add_css_class(widget.widgetPointer, name) }
        else { gtk_widget_remove_css_class(widget.widgetPointer, name) }
    }
}

private final class GTKButtonActivator {
    weak var widget: Gtk.Widget?

    func consumeSource() -> String {
        guard let widget else { return "accessibility_or_programmatic" }
        switch playhouse_consume_button_origin(widget.widgetPointer) {
        case 1: return "mouse_or_touch"
        case 2: return "keyboard"
        case 3: return "return"
        case 4: return "keyboard_shortcut"
        case 5: return "escape"
        default: return "accessibility_or_programmatic"
        }
    }
}

private final class GTKButtonLongPress: Gtk.GestureLongPress {}

/// GTK 4 buttons take their clicks in the capture phase, so a button nested in another (a task
/// card's pull request controls inside the card) never sees a click: the outer one claims it
/// first. As in AppKit and SwiftUI, the innermost control under the pointer should win, so every
/// atom button takes its clicks in the bubble phase instead.
private func preferInnerButtons(_ widget: UnsafeMutablePointer<GtkWidget>) {
    guard g_object_get_data(UnsafeMutablePointer(OpaquePointer(widget)), "playhouse-bubble-clicks") == nil else { return }
    g_object_set_data(UnsafeMutablePointer(OpaquePointer(widget)), "playhouse-bubble-clicks", UnsafeMutableRawPointer(bitPattern: 1))
    guard let controllers = gtk_widget_observe_controllers(widget) else { return }
    defer { g_object_unref(UnsafeMutableRawPointer(controllers)) }
    for index in 0..<g_list_model_get_n_items(controllers) {
        guard let controller = g_list_model_get_item(controllers, index) else { continue }
        defer { g_object_unref(controller) }
        if g_type_check_instance_is_a(UnsafeMutablePointer<GTypeInstance>(OpaquePointer(controller)), gtk_gesture_click_get_type()) != 0 {
            gtk_event_controller_set_propagation_phase(OpaquePointer(controller), GTK_PHASE_BUBBLE)
        }
    }
}

/// Stack layout probes at infinity to measure flexibility. The GTK button
/// converts its label size to integer device coordinates, so measure at the
/// label's ideal size on unbounded axes and use the real proposal otherwise.
/// A plain button's label at its ideal width, as `fixedSize` gave it, so its text stays on one
/// line. A label that fills the width it's offered (a repository picker row's panel) instead
/// takes a real (finite, nonzero) width proposal narrower than its ideal width, as SwiftUI's
/// plain button proposes its size to the label, so the row truncates its text inside a
/// 280-point list as on macOS rather than overflowing it.
private struct GTKIdealButtonLabel<Label: PHView>: PHView {
    let label: Label
    let ideal: Bool

    var body: some PHView { label }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        func layout(width: Double?) -> ViewLayoutResult {
            var proposal = proposedSize
            proposal.width = width
            return defaultComputeLayout(widget, children: children, proposedSize: proposal, environment: environment, backend: backend)
        }
        guard ideal else { return layout(width: proposedSize.width) }
        let idealResult = layout(width: nil)
        guard let width = proposedSize.width, width.isFinite, width > 0, idealResult.size.width > width else {
            return idealResult
        }
        let fills = layout(width: .infinity).size.width > idealResult.size.width
        // The last layout is the one committed, so it is laid out again either way.
        return layout(width: fills ? width : nil)
    }
}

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
    @Environment(\.colorScheme) private var colorScheme
    private let text: PHBinding<String>
    private let common: AtomCommon
    private let placeholder: String?
    private let lineLimit: Int
    private let minimumLines: Int
    private let plain: Bool

    package init(text: PHBinding<String>, common: AtomCommon, placeholder: String?, lineLimit: Int?, plain: Bool, minimumLines: Int? = nil) {
        self.text = text
        self.common = common
        self.placeholder = placeholder
        self.plain = plain
        self.minimumLines = max(1, minimumLines ?? 1)
        self.lineLimit = max(self.minimumLines, lineLimit ?? 3)
    }

    private var horizontalInset: Double { plain ? 0 : 6 }
    private var verticalInset: Double { plain ? 0 : 4 }
    private var minimumHeight: Double {
        let baseHeight: Double = plain ? 0 : 24
        guard minimumLines > 1 else { return baseHeight }
        let lineHeight: Double = 17
        return max(baseHeight, lineHeight) + Double(minimumLines - 1) * lineHeight
    }

    package var body: some PHView {
        // The text's wrapped layout determines the field's height, up to its visible line limit.
        // The editor then scrolls when its content exceeds that height.
        PHText(text.wrappedValue.isEmpty ? " " : text.wrappedValue)
            .lineLimit(lineLimit)
            .padding(.horizontal, horizontalInset)
            .padding(.vertical, verticalInset)
            .frame(minHeight: minimumHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .opacity(0)
            .accessibilityHidden(true)
            .overlay {
                SwiftCrossUI.ScrollView(.vertical) {
                    SwiftCrossUI.TextEditor(text: text)
                        .inspect([.onCreate, .afterUpdate]) { widget in
                            GTKInputAppearance.apply("ph-multiline-input", dark: colorScheme == .dark,
                                                     to: widget.widgetPointer)
                            if plain { gtk_widget_add_css_class(widget.widgetPointer, "ph-input-plain") }
                            else { gtk_widget_remove_css_class(widget.widgetPointer, "ph-input-plain") }
                        }
                        .phAccessibility(common)
                        .frame(minHeight: minimumHeight)
                }
                .inspect(.onCreate) { scroll in
                    gtk_scrolled_window_set_overlay_scrolling(scroll.opaquePointer, 1)
                }
            }
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty, let placeholder {
                    PHText(placeholder)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, horizontalInset)
                        .padding(.top, verticalInset)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

/// A Playhouse icon in its bundled glyph (`PHBundledIcons`), at the frame SwiftUI gives the SF
/// Symbol for the point size. Like `Image(systemName:)`, an icon that inherits its style takes the
/// environment's font size, weight and foreground color where it doesn't name its own.
package struct PHGtkSymbol: PHView {
    @Environment(\.self) private var environment
    private let name: PHIcon
    private let size: Double?
    private let weight: Font.Weight?
    private let color: String?
    private let inheritsStyle: Bool

    package init(name: PHIcon, size: Double?, weight: Font.Weight? = nil, color: String?, inheritsStyle: Bool = false) {
        self.name = name
        self.size = size
        self.weight = weight
        self.color = color
        self.inheritsStyle = inheritsStyle
    }

    @ViewBuilder package var body: some PHView {
        let font = environment.resolvedFont
        let pointSize = size ?? (inheritsStyle ? font.pointSize : 13)
        if let glyph = PHBundledIcons.glyph(name), pointSize.isFinite, pointSize > 0 {
            let frame = glyph.size(pointSize: min(pointSize, 1024))
            let tint = color.map { GTKAtomAppearance.contentColor($0) } ?? environment.phButtonLabelColor
                ?? (inheritsStyle ? environment.foregroundColor : nil) ?? GTKAtomAppearance.contentColor(nil)
            let rgba = tint.resolve(in: environment)
            PHGtkGlyph(icon: name, weight: weight ?? (inheritsStyle ? font.weight : .regular),
                       width: max(1, Int(frame.width.rounded())), height: max(1, Int(frame.height.rounded())),
                       color: Gtk.Color(rgba.red, rgba.green, rgba.blue, rgba.opacity))
        }
    }
}
#endif
