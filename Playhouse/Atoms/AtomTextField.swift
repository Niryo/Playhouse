import Foundation
import PlayhouseCore
import PlayhouseUI

/// A rounded one-line text field. It edits its own copy of `text` so typing
/// never waits on the owner, reports each edit through `onChange`, and takes
/// the owner's `text` whenever that changes. Only real edits reach the owner:
/// ending editing as the field goes away (a popover closing) sets the same
/// text again, which must not undo a reset the owner just made. Return goes to `onSubmit` and
/// the Up and Down arrows to `onArrow` only when they are given (and Left and
/// Right too while `horizontalArrows` is on); otherwise the field handles
/// those keys as usual.
package struct AtomTextField: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: TextFieldProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void
    package var onSubmit: (() -> Void)?
    package var onArrow: ((String) -> Void)?
    package var onEscape: (() -> Void)?
    #if os(Linux)
    /// A number field's commit: it gets the edited text on Return.
    private var commitText: ((String) -> Void)?
    #else
    private var formattedField: (() -> PHAnyView)?
    #endif
    private var namedFocus: (PHFocusState<String?>.Binding, String)?
    private var externalFocus: PHFocusState<Bool>.Binding?
    @PHState private var text: String
    @PHFocusState private var isFocused: Bool

    package init(
        props: TextFieldProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void,
        onSubmit: (() -> Void)? = nil, onArrow: ((String) -> Void)? = nil, onEscape: (() -> Void)? = nil, focus: PHFocusState<Bool>.Binding? = nil, namedFocus: (PHFocusState<String?>.Binding, String)? = nil
    ) {
        self.props = props
        self.common = common
        self.onChange = onChange
        self.onSubmit = onSubmit
        self.onArrow = onArrow
        self.onEscape = onEscape
        self.externalFocus = focus
        self.namedFocus = namedFocus
        _text = PHState(wrappedValue: props.text)
    }

    package var body: some PHView {
        #if os(Linux)
        focusedField
            .atomFont(AtomFont.font(size: props.size, weight: nil, design: props.design))
            .onSubmit {
                logKey("return") {
                    commitText?(text)
                    onSubmit?()
                }
            }
            .phTextFieldKeys(onArrow: onArrow.map { arrow in { direction in logKey("arrow") { arrow(direction) } } },
                             horizontalArrows: props.horizontalArrows == true,
                             onEscape: onEscape.map { escape in { logKey("escape", escape) } })
            .onChange(of: props.text) {
                if props.text != text { text = props.text }
            }
            .onChange(of: props.focusRequest) {
                if props.focusRequest != nil { isFocused = true }
            }
            .onAppear {
                if props.autoFocus == true { isFocused = true }
            }
            .atomCommon(common, atom: .textField, accessibility: false)
        #else
        focusedField
            .atomFont(AtomFont.font(size: props.size, weight: nil, design: props.design))
            .modifier(Applied(when: props.controlSize == "large") { $0.controlSize(.large) })
            .modifier(Applied(when: props.controlSize == "small") { $0.controlSize(.small) })
            .modifier(KeptAliveTextInput())
            .onKeyPress { press in
                switch press.key {
                case .downArrow, .upArrow:
                    guard let onArrow else { return .ignored }
                    logKey("arrow") { onArrow(press.key == .downArrow ? "down" : "up") }
                    return .handled
                case .leftArrow, .rightArrow:
                    guard props.horizontalArrows == true, let onArrow else { return .ignored }
                    logKey("arrow") { onArrow(press.key == .rightArrow ? "right" : "left") }
                    return .handled
                case .return:
                    // A multiline field's Return without a handler adds a line.
                    guard let onSubmit else { return .ignored }
                    logKey("return", onSubmit)
                    return .handled
                case .escape:
                    guard let onEscape else { return .ignored }
                    logKey("escape", onEscape)
                    return .handled
                default:
                    return .ignored
                }
            }
            .onChange(of: props.text) { _, owned in
                if owned != text { text = owned }
            }
            .onChange(of: props.focusRequest) { _, request in
                if request != nil { isFocused = true }
            }
            .onAppear {
                if props.focusRequest != nil, props.autoFocus == true { isFocused = true }
            }
            .atomCommon(common, atom: .textField)
        #endif
    }

    #if os(Linux)
    /// A field editing a number: its text is the value, and Return sets the value when the edited
    /// text parses, as SwiftUI's formatted field commits on submit. Setting it on each keystroke
    /// re-rendered the owner mid-typing, which dropped the keys that followed. Unlike SwiftUI's,
    /// leaving the field doesn't commit yet: GTK's focus state doesn't report the entry losing focus.
    package init<Value: LosslessStringConvertible>(
        value: PHBinding<Value>, format: AtomNumberFormat, placeholder: String, common: AtomCommon = AtomCommon()
    ) {
        self.init(props: TextFieldProps(text: String(describing: value.wrappedValue), placeholder: placeholder), common: common, onChange: { _ in })
        self.commitText = { text in
            if let parsed = Value(text.trimmingCharacters(in: .whitespaces)) { value.wrappedValue = parsed }
        }
    }
    #else
    package init<Format: ParseableFormatStyle>(
        value: PHBinding<Format.FormatInput>, format: Format, placeholder: String, common: AtomCommon = AtomCommon()
    ) where Format.FormatOutput == String {
        self.init(props: TextFieldProps(text: "", placeholder: placeholder), common: common, onChange: { _ in })
        self.formattedField = { PHAnyView(PHTextField(placeholder, value: value, format: format)) }
    }

    #endif

    @PHViewBuilder
    private var focusedField: some PHView {
        if let (focus, id) = namedFocus {
            styledField.focused(focus, equals: id)
        } else {
            #if os(Linux)
            if externalFocus != nil || props.autoFocus == true || props.focusRequest != nil {
                styledField.focused(externalFocus ?? $isFocused)
            } else {
                // A native entry already manages its own keyboard focus.
                styledField
            }
            #else
            styledField
                .focused(externalFocus ?? $isFocused)
                .defaultFocus(externalFocus ?? $isFocused, props.autoFocus == true)
            #endif
        }
    }

    private func logKey(_ key: String, _ action: () -> Void) {
        PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID,
                            state: ["kind": "text_field", "textUTF8Bytes": String(text.utf8.count)])
            .activate(source: key, perform: action)
    }

    private var binding: PHBinding<String> {
        PHBinding(get: { text }, set: { edited in
            guard edited != text else { return }
            text = edited
            onChange(edited)
        })
    }

    @PHViewBuilder
    private var field: some PHView {
        #if os(Linux)
        if props.secure == true {
            PHSecureField(props.placeholder ?? "", text: binding)
                .phInputField(props, common: common)
        } else if props.multiline == true {
            PHGtkMultilineInput(text: binding, common: common, placeholder: props.placeholder,
                                    lineLimit: props.lineLimit, plain: props.style == "plain",
                                    minimumLines: props.minimumLines)
        } else {
            PHTextField(props.placeholder ?? "", text: binding)
                .phInputField(props, common: common)
        }
        #else
        if let formattedField {
            formattedField()
        } else if props.secure == true {
            PHSecureField(props.placeholder ?? "", text: binding)
        } else if props.multiline == true {
            PHTextField(props.placeholder ?? "", text: binding, axis: .vertical)
                .modifier(Applied(when: props.lineLimit != nil || props.minimumLines != nil) {
                    let minimum = max(1, props.minimumLines ?? 1)
                    return $0.lineLimit(minimum...max(minimum, props.lineLimit ?? 3))
                })
        } else {
            PHTextField(props.placeholder ?? "", text: binding)
        }
        #endif
    }

    @PHViewBuilder
    private var styledField: some PHView {
        #if os(Linux)
        field
        #else
        if props.style == "plain" {
            field.textFieldStyle(.plain)
        } else {
            field.textFieldStyle(.roundedBorder)
        }
        #endif
    }
}

#if os(Linux)
/// How a number field formats its value; Linux shows the plain number.
package enum AtomNumberFormat { case number }
#endif

#if !os(Linux)
/// A field kept alive hidden (on the board behind an open task) gives up the keyboard and
/// can't take it back, by Tab or otherwise, as if it were gone. Only text fields read the flag,
/// so hiding a view full of other controls doesn't update them.
private struct KeptAliveTextInput: PHViewModifier {
    @PHEnvironment(\.isKeptAliveHidden) private var isKeptAliveHidden

    func body(content: Content) -> some PHView {
        content.disabled(isKeptAliveHidden)
    }
}
#endif
