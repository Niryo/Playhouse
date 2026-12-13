#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

/// A segmented control showing `selected`; choosing a segment calls
/// `onChange` with its value. The menu style is a pull-down; the others are
/// linked toggle buttons, one per option.
package struct AtomSegmented: PHView {
    @PHEnvironment(\.phControlTint) private var tint
    package var props: SegmentedProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.segmented)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        if props.style == "menu", props.showsLabel == true, let label = common.label {
            // As SwiftUI's labeled Picker: its label, then the pop-up button, which a fitted
            // picker keeps beside it and a form row's (`fitContent: false`) puts at the far edge.
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: layout) {
                AtomText(props: TextProps(text: label))
                if props.fitContent == false { AtomSpacer() }
                popUp(AtomCommon(testID: common.testID, label: common.label, value: common.value, help: common.help))
            }
        } else if props.style == "menu" {
            popUp(common)
        } else {
            let radio = props.style == "radio"
            AtomStack(props: StackProps(axis: radio ? "v" : "h", spacing: radio ? 4 : 0, align: "leading"),
                      common: layout) {
                if props.showsLabel == true, let label = common.label {
                    AtomText(props: TextProps(text: label))
                }
                PHHStack(spacing: 0) {
                    if radio {
                        PHVStack(alignment: .leading, spacing: 4) { options(radio: true) }
                    } else {
                        options(radio: false)
                    }
                }
                .background(PHRoundedRectangle(cornerRadius: 6).fill(PHColor.primary.opacity(radio ? 0 : 0.09)))
            }
            .phAccessibility(AtomCommon(testID: common.testID, label: common.label, value: props.options.first { $0.value == props.selected }?.label))
        }
    }

    /// The pop-up button; beside its label it carries only the picker's identity, the stack
    /// around both taking its layout.
    private func popUp(_ common: AtomCommon) -> some PHView {
        AtomMenu(
            props: MenuProps(
                text: props.options.first { $0.value == props.selected }?.label ?? props.selected,
                indicator: true, disabled: props.disabled,
                items: [props.options.map { MenuProps.Item(id: $0.value, title: $0.label, checked: $0.value == props.selected) }],
                style: "bordered"
            ),
            common: common,
            onMenu: { if $0 != props.selected { onChange($0) } }
        )
    }

    private func options(radio: Bool) -> some PHView {
        PHForEach(Array(props.options.enumerated()), id: \.element.value) { index, option in
            let selected = option.value == props.selected
            // As AppKit, the chosen segment or radio button takes the window's tint, with its label
            // or dot in white. A disabled control shows it at 45%: GTK already draws the disabled
            // button at half strength, so the fill itself takes 90%.
            let tinted = selected
            let fill = props.disabled == true ? tint.opacity(0.9) : tint
            AtomButton(
                props: ButtonProps(style: "plain", disabled: props.disabled, selected: selected, title: option.label),
                common: common.childControl(AtomCommon(testID: common.testID.map { "\($0)-\(option.value)" },
                                                      label: option.label, help: option.label), index: index),
                action: { if !selected { onChange(option.value) } }
            ) {
                let label = AtomText(
                    props: TextProps(text: option.label, size: 13, color: tinted && !radio ? "white" : nil, lineLimit: 1),
                    common: AtomCommon(fixedSize: common.width == nil && props.fitContent != false)
                )
                if radio {
                    PHHStack(spacing: 5) {
                        PHCircle()
                            .fill(tinted ? fill : PHColor.primary.opacity(0.12))
                            .frame(width: 16, height: 16)
                            .overlay {
                                if selected {
                                    PHCircle().fill(tinted ? PHColor.white : PHColor.primary).frame(width: 6, height: 6)
                                }
                            }
                        label
                    }
                } else {
                    label
                        .padding(.horizontal, 10)
                        .frame(minWidth: 65, minHeight: 24)
                        .background(PHRoundedRectangle(cornerRadius: 6).fill(tinted ? fill : PHColor.clear))
                }
            }
        }
    }

    private var layout: AtomCommon {
        var copy = common
        copy.testID = nil
        copy.label = nil
        return copy
    }

    package init(props: SegmentedProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }

    /// Adapts a native typed selection to the same control used by plugin props.
    package init<Value: Equatable>(
        style: String = "segmented", showsLabel: Bool = false, fitContent: Bool? = nil, selection: PHBinding<Value>,
        options: [Value], label: (Value) -> String, common: AtomCommon = AtomCommon()
    ) {
        let selectedIndex = options.firstIndex(of: selection.wrappedValue)
        self.init(
            props: SegmentedProps(
                options: options.enumerated().map { .init(value: String($0.offset), label: label($0.element)) },
                selected: selectedIndex.map { String($0) } ?? "", style: style, showsLabel: showsLabel, fitContent: fitContent
            ),
            common: common,
            onChange: { value in
                if let index = Int(value), options.indices.contains(index) {
                    selection.wrappedValue = options[index]
                }
            }
        )
    }
}

/// The composer's multiline editor: the platform's native chat editor, with
/// the placeholder over it while the text is empty.
package struct AtomEditor: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: EditorProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void
    package var onSubmit: () -> Void = {}
    package var onSteerSubmit: () -> Void = {}
    package var onFocusChange: (Bool) -> Void = { _ in }
    package var onPasteImage: (Data) -> Void = { _ in }
    package var onCancel: (() -> Void)? = nil
    package var onSelectionChange: (NSRange) -> Void = { _ in }
    package var mentions = ChatEditorMentions()
    @PHState private var text: String
    @PHState private var height: CGFloat = 28
    /// The sends from the keyboard so far. A send replaces the owner's text (clearing its draft),
    /// and the render after it takes the owner's text even when typing outran every render, so
    /// the owner's text before the typing and after the send look the same.
    @PHState private var sends = 0

    private struct OwnedText: Equatable {
        var text: String
        var sends: Int
    }

    package init(
        props: EditorProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void,
        onSubmit: @escaping () -> Void = {}, onSteerSubmit: @escaping () -> Void = {},
        onFocusChange: @escaping (Bool) -> Void = { _ in }, onPasteImage: @escaping (Data) -> Void = { _ in },
        onCancel: (() -> Void)? = nil,
        onSelectionChange: @escaping (NSRange) -> Void = { _ in },
        mentions: ChatEditorMentions = ChatEditorMentions()
    ) {
        self.props = props
        self.mentions = mentions
        self.onCancel = onCancel
        self.common = common
        self.onChange = onChange
        self.onSubmit = onSubmit
        self.onSteerSubmit = onSteerSubmit
        self.onFocusChange = onFocusChange
        self.onPasteImage = onPasteImage
        self.onSelectionChange = onSelectionChange
        _text = PHState(initialValue: props.text)
    }

    package var body: some PHView {
        PHNativeChatEditor(
            text: PHBinding(get: { text }, set: { text = $0; onChange($0) }),
            height: $height,
            isFocused: PHBinding(get: { props.focused ?? false }, set: { if $0 != (props.focused ?? false) { onFocusChange($0) } }),
            focusRequest: props.focusRequest ?? 0,
            isEnabled: props.enabled != false,
            autofocusOnAppear: props.autofocus == true,
            accessibilityHelp: common.hint ?? "",
            inputTestID: props.inputTestID,
            inputLabel: props.inputLabel,
            onSubmit: { logEditorAction("submit", source: "return") { sends += 1; onSubmit() } },
            onSteerSubmit: { logEditorAction("steer", source: "command_return") { sends += 1; onSteerSubmit() } },
            onPasteImage: onPasteImage,
            onCancel: onCancel.map { cancel in { logEditorAction("cancel", source: "escape", cancel) } },
            onSelectionChange: onSelectionChange,
            mentions: mentions
        )
        .frame(height: Double(height))
        .overlay(alignment: .topLeading) {
            if props.text.isEmpty, let placeholder = props.placeholder {
                AtomText(
                    props: TextProps(text: placeholder, size: 15, color: "tertiary"),
                    common: AtomCommon(testID: props.placeholderTestID, paddingTop: 4, paddingLeading: 5, passThrough: true)
                )
            }
        }
        .onChange(of: OwnedText(text: props.text, sends: sends)) { _, owned in
            if owned.text != text { text = owned.text }
        }
        .atomCommon(common.withoutHint, atom: .editor)
    }

    private func logEditorAction(_ kind: String, source: String, _ action: () -> Void) {
        PHControlDiagnostic(control: common.diagnosticID ?? props.inputTestID ?? common.testID ?? props.inputLabel ?? "chat-editor",
                            taskID: diagnosticTaskID, state: [
                                "kind": kind, "disabled": String(props.enabled == false),
                                "draftUTF8Bytes": String(text.utf8.count)
                            ]).activate(source: source, perform: action)
    }
}

extension AtomCommon {
    /// The editor takes the hint as its text view's accessibility help, so the
    /// container must not repeat it.
    package var withoutHint: AtomCommon {
        var copy = self
        copy.hint = nil
        return copy
    }
}

@MainActor
final class AtomPopoverHoverGeneration {
    var value = 0
}

/// A popover over its anchor, open while `props.isPresented`: a GTK popover
/// pointing at the anchor from `arrowEdge`. A hover popover opens after its
/// delay while the pointer is over the anchor.
package struct AtomPopover<PHAnchor: PHView, Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: PopoverProps
    package var common = AtomCommon()
    package let onDismiss: () -> Void
    @PHViewBuilder package var anchor: () -> PHAnchor
    @PHViewBuilder package var content: () -> Content
    @PHState private var hoverShown = false
    /// Counts pointer entries and exits without redrawing: a redraw as the pointer enters a row
    /// lands between the press and release of a click on a switch in it and loses the click.
    @PHState private var hoverGeneration = AtomPopoverHoverGeneration()

    package var body: some PHView {
        let hoverGeneration = hoverGeneration
        return anchor()
            .phOnHover { hovering in
                guard props.hover == true else { return }
                hoverGeneration.value += 1
                let generation = hoverGeneration.value
                if hovering {
                    let delay = props.delay ?? PopoverProps.defaultHoverDelay
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(delay))
                        if generation == hoverGeneration.value, !hoverShown { hoverShown = true }
                    }
                } else if hoverShown {
                    hoverShown = false
                }
            }
            .phGtkPopover(isPresented: PHBinding(
                // A hover popover shows while presented or once the pointer has rested on its
                // anchor, as macOS's PHHoverPopoverPresenter does.
                get: { props.hover == true ? (props.isPresented || hoverShown) : props.isPresented },
                set: { shown in
                    if !shown {
                        hoverShown = false
                        if props.isPresented && props.hover != true { dismissWithDiagnostics() }
                    }
                }
            ), edge: edge, autohide: props.hover != true) {
                content()
                    .padding(atomInset(props.inset ?? PopoverProps.defaultInset))
                    .frame(width: props.width)
            }
            .atomCommon(layoutOnly, atom: .popover, accessibility: false)
    }

    private var layoutOnly: AtomCommon {
        var copy = common
        copy.width = nil
        copy.testID = nil
        copy.label = nil
        copy.value = nil
        copy.hint = nil
        return copy
    }

    private var edge: PHGtkPopoverEdge {
        switch props.arrowEdge {
        case "bottom": .bottom
        case "leading": .leading
        case "trailing": .trailing
        default: .top
        }
    }

    package init(props: PopoverProps, common: AtomCommon = AtomCommon(), onDismiss: @escaping () -> Void, @PHViewBuilder anchor: @escaping () -> PHAnchor, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onDismiss = onDismiss
        self.anchor = anchor
        self.content = content
    }

    private func dismissWithDiagnostics() {
        PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID,
                            state: ["kind": "popover_dismiss"]).activate(perform: onDismiss)
    }
}

/// A discrete slider over the options: a GTK scale that snaps to each step.
package struct AtomStepSlider: PHView {
    package var props: StepSliderProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void

    private var values: [String] { props.options.map(\.value) }
    private var selectedLabel: String { props.options.first { $0.value == props.selected }?.label ?? props.selected }

    package var body: some PHView {
        PHGtkStepSlider(
            count: values.count,
            index: values.firstIndex(of: props.selected) ?? 0,
            common: AtomCommon(testID: common.testID, label: common.label, value: selectedLabel, help: common.help),
            onChange: { index in
                if values.indices.contains(index), values[index] != props.selected { onChange(values[index]) }
            }
        )
        .atomCommon(layout, atom: .stepSlider, accessibility: false)
    }

    private var layout: AtomCommon {
        var copy = common
        copy.testID = nil
        copy.label = nil
        return copy
    }

    package init(props: StepSliderProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }
}

/// An invisible strip that drags a border, showing the resize cursor; `onDrag`
/// gets the translation along the axis since the drag began, and `onDragEnd`
/// follows the last one.
package struct AtomResizeHandle: PHView {
    package var props = ResizeHandleProps()
    package var common = AtomCommon()
    package let onDrag: (Double) -> Void
    package let onDragEnd: () -> Void

    package var body: some PHView {
        PHGtkDragStrip(vertical: props.axis == "v", onDrag: onDrag, onDragEnd: onDragEnd)
            .atomCommon(common, atom: .resizeHandle)
    }

    package init(props: ResizeHandleProps = ResizeHandleProps(), common: AtomCommon = AtomCommon(), onDrag: @escaping (Double) -> Void, onDragEnd: @escaping () -> Void = {}) {
        self.props = props
        self.common = common
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
    }
}
#endif
