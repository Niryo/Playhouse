import Foundation
import PlayhouseCore
import PlayhouseUI

/// value, and the owner moves `selected`.
package struct AtomChoiceBar: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: ChoiceBarProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void

    package var body: some PHView {
        PHHStack(spacing: 2) {
            PHForEach(Array(props.options.enumerated()), id: \.element.value) { index, option in
                let isSelected = option.value == props.selected
                let details = common.childControl(AtomCommon(testID: option.testID, label: option.label), index: index)
                PHButton(diagnostic: .init(control: details.diagnosticControl, taskID: diagnosticTaskID,
                                           state: ["kind": "choice", "selected": String(isSelected)])) {
                    if !isSelected { onChange(option.value) }
                } label: {
                    PHText(verbatim: option.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(PHRoundedRectangle(cornerRadius: 5).fill(isSelected ? PHColor.accentColor.opacity(0.2) : PHColor.clear))
                        .contentShape(PHRectangle())
                }
                .buttonStyle(.plain)
                .plainButtonHoverPointer()
                .nativeHelp(option.label)
                .modifier(Applied(when: option.testID != nil) { $0.accessibilityIdentifier(option.testID ?? "") })
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(PHRoundedRectangle(cornerRadius: 7).fill(PHColor.primary.opacity(0.06)))
        .atomCommon(common, atom: .choiceBar, group: true)
    }

    package init(props: ChoiceBarProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }
}

/// A switch with no visible label. A click asks the owner to flip `isOn`
/// (`onToggle`); it shows whatever `isOn` it is given.
package struct AtomToggle: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: ToggleProps
    package var common = AtomCommon()
    package let onToggle: () -> Void

    @PHViewBuilder
    package var body: some PHView {
        let selection = PHBinding(get: { props.isOn }, set: { next in
            guard next != props.isOn else { return }
            PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID, state: [
                "kind": "toggle", "isOn": String(props.isOn), "disabled": String(props.disabled == true)
            ]).activate(perform: onToggle)
        })
        let toggle = PHToggle(common.label ?? "", isOn: selection)
                         // no-pointer: styled adds window feedback and AppKit tracks menu toggles.
        if props.style == "menuItem" {
            toggle
                .disabled(props.disabled == true)
                .help(common.help ?? common.label ?? "")
        } else {
            styled(toggle)
        }
    }

    private func styled(_ toggle: some PHView) -> some PHView {
        toggle
            .modifier(Applied(when: props.style != "automatic") { $0.toggleStyle(.switch) })
            .modifier(Applied(when: props.size != nil || props.style != "automatic") {
                $0.controlSize(controlSize)
            })
            .modifier(Applied(when: props.showsLabel != true) { $0.labelsHidden() })
            .disabled(props.disabled == true)
            .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
            .atomCommon(common, atom: .toggle)
    }

    private var controlSize: PHControlSize {
        switch props.size {
        case "mini": .mini
        case "small": .small
        default: .regular
        }
    }

    package init(props: ToggleProps, common: AtomCommon = AtomCommon(), onToggle: @escaping () -> Void) {
        self.props = props
        self.common = common
        self.onToggle = onToggle
    }
}

/// A segmented control showing `selected`; choosing a segment calls
/// `onChange` with its value. Without a `width` it fits its segments.
package struct AtomSegmented: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: SegmentedProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void

    package var body: some PHView {
        styled(PHPicker(common.label ?? "", selection: PHBinding(get: { props.selected }, set: { next in
            guard next != props.selected else { return }
            PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID, state: [
                "kind": "selection",
                "previousOptionIndex": String(props.options.firstIndex { $0.value == props.selected } ?? -1),
                "nextOptionIndex": String(props.options.firstIndex { $0.value == next } ?? -1)
            ]).activate { onChange(next) }
        })) {
            PHForEach(props.options, id: \.value) { option in
                PHText(verbatim: option.label).tag(option.value)
            }
        })
        .buttonHoverPointer()
        .modifier(Applied(when: props.showsLabel != true) { $0.labelsHidden() })
        .modifier(Applied(when: common.width == nil && props.fitContent != false) { $0.fixedSize() })
        .disabled(props.disabled == true)
        .atomCommon(common, atom: .segmented)
    }

    @PHViewBuilder
    private func styled(_ picker: some PHView) -> some PHView {
        switch props.style {
        case "menu": picker.pickerStyle(.menu)
        case "radio": picker.pickerStyle(.radioGroup)
        default: picker.pickerStyle(.segmented)
        }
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

/// A borderless pull-down menu labelled by an SF Symbol, text or both. The
/// common width and height frame the label, so they are the click target; a
/// separator sits between the item groups, and a checked item is marked.
package struct AtomMenu: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: MenuProps
    package var common = AtomCommon()
    package let onMenu: (String) -> Void

    private var items: some PHView {
        let groups = props.items.filter { !$0.isEmpty }
        return PHForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { PHDivider() }
            PHForEach(group, id: \.id) { item in
                if item.informational == true {
                    PHText(verbatim: item.title)
                } else {
                    PHButton(role: item.destructive == true ? .destructive : nil,
                             diagnostic: .init(control: common.diagnosticID ?? item.testID ?? item.title, taskID: diagnosticTaskID,
                                               state: ["kind": "menu_item", "checked": String(item.checked == true),
                                                       "disabled": String(item.disabled == true)])) { onMenu(item.id) } label: {
                        if item.checked == true {
                            PHLabel(item.title, icon: .checkmark)
                        } else if let icon = item.icon {
                            PHLabel(item.title, icon: PHIcon(named: icon))
                        } else {
                            PHText(verbatim: item.title)
                        }
                    }
                        // no-pointer: AppKit tracks menu items.
                        // no-tooltip: menu items use native menu help.
                    .disabled(item.disabled == true)
                    .help(item.help ?? item.title)
                    .modifier(Applied(when: item.testID != nil) { $0.accessibilityIdentifier(item.testID ?? "") })
                }
            }
        }
    }

    package var body: some PHView {
        PHGroup {
            if props.style == "submenu" {
                PHMenu {
                    items
                } label: {
                    if let icon = props.icon {
                        PHLabel(props.text ?? "", icon: PHIcon(named: icon))
                    } else {
                        PHText(verbatim: props.text ?? "")
                    }
                }
                    // no-pointer: AppKit tracks native submenus.
                    // no-tooltip: the command menu provides the label.
            } else if props.style == "automatic" {
                PHMenu(props.text ?? "") { items }
                    .buttonHoverPointer()
                    // no-tooltip: the atom's help prop sets the tooltip.
            } else {
                borderlessMenu
            }
        }
        .disabled(props.disabled == true)
        .atomCommon(common, atom: .menu, frame: false)
    }

    private var labelCommon: AtomCommon {
        var label = common
        label.testID = nil
        label.label = nil
        label.help = nil
        return label
    }

    private var borderlessMenu: some PHView {
        PHMenu {
            items
        } label: {
            PHHStack(spacing: 5) {
                if let icon = props.icon {
                    PHImage(icon: PHIcon(named: icon))
                        .atomFont(AtomFont.font(size: props.size, weight: props.weight))
                }
                if let badge = props.badgeIcon {
                    PHImage(icon: PHIcon(named: badge))
                        .atomFont(AtomFont.font(size: props.textSize, weight: props.textWeight))
                }
                if let text = props.text {
                    PHText(verbatim: text)
                        .atomFont(AtomFont.font(size: props.textSize, weight: props.textWeight))
                }
            }
            .foregroundStyle(AtomColor.style(props.color) ?? PHAnyShapeStyle(.secondary))
            .atomFrame(labelCommon)
            .contentShape(PHRectangle())
        }
        .menuStyle(.borderlessButton)
        .modifier(Applied(when: props.indicator != true) { $0.menuIndicator(.hidden) })
        .fixedSize()
        .buttonHoverPointer()
            // no-tooltip: the atom's help prop sets the tooltip.
    }

    package init(props: MenuProps, common: AtomCommon = AtomCommon(), onMenu: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onMenu = onMenu
    }
}

/// The composer's message editor: AppKit's text view, which owns wrapping and
/// grows with its text up to a bounded height, under a placeholder. Focus is
/// the owner's: `props.focused` is what the editor shows, and the editor
/// reports its own changes through `onFocusChange`. An owner that doesn't
/// track focus always sees its `text` applied, as the conversation's draft is.
package struct AtomEditor: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: EditorProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void
    package var onSubmit: () -> Void = {}
    package var onSteerSubmit: () -> Void = {}
    package var onFocusChange: (Bool) -> Void = { _ in }
    /// A pasted image reaches only native owners.
    package var onPasteImage: (Data) -> Void = { _ in }
    /// Escape reaches only native owners, and only those that set it.
    package var onCancel: (() -> Void)? = nil
    /// The selection reaches only native owners, such as the composer's plugins.
    package var onSelectionChange: (NSRange) -> Void = { _ in }
    /// The composer's `@` mentions reach only native owners.
    package var mentions = ChatEditorMentions()
    @PHState private var text: String
    @PHState private var height: CGFloat = 28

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
            onSubmit: { logEditorAction("submit", source: "return", onSubmit) },
            onSteerSubmit: { logEditorAction("steer", source: "command_return", onSteerSubmit) },
            onPasteImage: onPasteImage,
            onCancel: onCancel.map { cancel in { logEditorAction("cancel", source: "escape", cancel) } },
            onSelectionChange: onSelectionChange,
            mentions: mentions
        )
        .frame(height: height)
        .overlay(alignment: .topLeading) {
            if props.text.isEmpty, let placeholder = props.placeholder {
                PHText(verbatim: placeholder)
                    .font(.system(size: 15))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.top, 4)
                    .allowsHitTesting(false)
                    .modifier(Applied(when: props.placeholderTestID != nil) { $0.accessibilityIdentifier(props.placeholderTestID ?? "") })
            }
        }
        .onChange(of: props.text) { _, owned in
            if owned != text { text = owned }
        }
        .disabled(props.enabled == false)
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

/// A popover over its anchor, open while `props.isPresented`. Native owners
/// give any SwiftUI content; a plugin's is every child after the anchor.
package struct AtomPopover<PHAnchor: PHView, Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    @PHEnvironment(\.isEnabled) private var isEnabled
    @PHEnvironment(\.isKeptAliveHidden) private var isKeptAliveHidden
    package var props: PopoverProps
    package var common = AtomCommon()
    package let onDismiss: () -> Void
    @PHViewBuilder package var anchor: () -> PHAnchor
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        if props.hover == true {
            anchor()
                .background(PHHoverPopoverPresenter(
                    isPresented: props.isPresented,
                    delay: props.delay ?? PopoverProps.defaultHoverDelay,
                    edge: edge,
                    content: PHAnyView(paddedContent),
                    carryEnvironment: { content, environment in PHAnyView(content.atomHighlightEnvironment(from: environment)) }
                ))
                .atomCommon(layoutOnly, atom: .popover)
        } else {
            anchor()
                .background {
                    if isPresentationVisible, isEnabled {
                        // A text-only popover can leave keyboard focus in the anchor's window.
                        PHEscapeKeyMonitor(windowScoped: true, onEscape: dismissWithDiagnostics)
                            .frame(width: 0, height: 0)
                            .accessibilityHidden(true)
                    }
                }
                .popover(isPresented: PHBinding(get: { isPresentationVisible }, set: { if !$0 && isPresentationVisible { dismissWithDiagnostics() } }), arrowEdge: edge) {
                    paddedContent
                        .onExitCommand {
                            if isEnabled { dismissWithDiagnostics() }
                        }
                }
                .atomCommon(layoutOnly, atom: .popover)
        }
    }

    private var isPresentationVisible: Bool {
        props.isPresented && !isKeptAliveHidden
    }

    private var paddedContent: some PHView {
        content()
            .padding(CGFloat(props.inset ?? PopoverProps.defaultInset))
            .modifier(Applied(when: props.width != nil) { $0.frame(width: props.width.map { CGFloat($0) }) })
    }

    /// The anchor and the content keep their own accessibility, so the popover's
    /// `testID` only names it to a plugin's events. Its `width` is the content's,
    /// so it must not also size the anchor.
    private var layoutOnly: AtomCommon {
        var copy = common
        copy.width = nil
        copy.testID = nil
        copy.label = nil
        copy.value = nil
        copy.hint = nil
        return copy
    }

    private var edge: PHEdge {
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
/// A discrete slider: an opaque-knob track drawn over an undrawn native slider
/// that takes the pointer and keyboard; SwiftUI represents it to accessibility.
package struct AtomStepSlider: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: StepSliderProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void

    private var values: [String] { props.options.map(\.value) }
    private var selection: PHBinding<String> {
        PHBinding(get: { props.selected }, set: { next in
            guard next != props.selected else { return }
            PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID, state: [
                "kind": "selection",
                "previousOptionIndex": String(props.options.firstIndex { $0.value == props.selected } ?? -1),
                "nextOptionIndex": String(props.options.firstIndex { $0.value == next } ?? -1)
            ]).activate { onChange(next) }
        })
    }
    private var selectedLabel: String { props.options.first { $0.value == props.selected }?.label ?? props.selected }

    package var body: some PHView {
        PHGroup {
            if values.count > 1 {
                EffortStepSlider(selection: selection, choices: values)
                    .overlay { PHNativeEffortSlider(selection: selection, choices: values) }
                    .accessibilityRepresentation {
                        PHSlider(value: PHBinding(
                            get: { Double(values.firstIndex(of: props.selected) ?? 0) },
                            set: { selection.wrappedValue = values[min(max(Int($0.rounded()), 0), values.count - 1)] }
                        ), in: 0...Double(values.count - 1), step: 1)
                        .accessibilityLabel(common.label ?? "")
                        .accessibilityValue(selectedLabel)
                        .modifier(Applied(when: common.testID != nil) { $0.accessibilityIdentifier(common.testID ?? "") })
                    }
            } else {
                EffortStepSlider(selection: selection, choices: values)
                    .accessibilityRepresentation {
                        PHText(verbatim: selectedLabel)
                            .accessibilityElement()
                            .accessibilityLabel(common.label ?? "")
                            .accessibilityValue(selectedLabel)
                            .modifier(Applied(when: common.testID != nil) { $0.accessibilityIdentifier(common.testID ?? "") })
                    }
            }
        }
        .atomHighlight(.stepSlider)
    }

    package init(props: StepSliderProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }
}

/// A leading column whose clicks and presses AppKit tells apart: a click
/// calls `onPress` and a press and hold calls `onLongPress`. It covers its
/// children, so it holds only the part of a row the press is for. It is one
/// accessibility container, so its identifier never replaces theirs.
package struct AtomPressArea<Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props = PressAreaProps()
    package var common = AtomCommon()
    package let onPress: () -> Void
    package let onLongPress: () -> Void
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        PHVStack(alignment: .leading, spacing: props.spacing.map { CGFloat($0) }, content: content)
            .overlay {
                PHPressArea(onClick: {
                    PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID)
                        .activate(source: "mouse", perform: onPress)
                }, onLongPress: {
                    PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID)
                        .activate(source: "long_press", perform: onLongPress)
                })
            }
            .hoverCursor(props.pointer == true ? .pointingHand : nil, overAppKitControl: true)
            .atomCommon(common, atom: .pressArea, group: true)
    }

    package init(props: PressAreaProps = PressAreaProps(), common: AtomCommon = AtomCommon(), onPress: @escaping () -> Void, onLongPress: @escaping () -> Void, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onPress = onPress
        self.onLongPress = onLongPress
        self.content = content
    }
}
/// Tracks the whole row independently of the views revealed above it. SwiftUI's
/// hover target can change when those views appear, producing exit/enter loops.

/// An invisible strip that drags a border. The resize cursor shows over it
/// and is held for the whole drag, so the pointer can leave the thin strip;
/// `onDrag` gets the translation along the axis since the drag began, and
/// `onDragEnd` follows the last one, also when the strip goes away mid-drag.
package struct AtomResizeHandle: PHView {
    package var props = ResizeHandleProps()
    package var common = AtomCommon()
    package let onDrag: (Double) -> Void
    package let onDragEnd: () -> Void
    @PHState private var isDragging = false

    private var vertical: Bool { props.axis == "v" }

    package var body: some PHView {
        PHColor.clear
            .contentShape(PHRectangle())
            .hoverCursor(vertical ? .resizeUpDown : .resizeLeftRight)
            .gesture(
                PHDragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            Platform.services.pushCursor(vertical ? .resizeUpDown : .resizeLeftRight)
                        }
                        onDrag(Double(vertical ? value.translation.height : value.translation.width))
                    }
                    .onEnded { _ in end() }
            )
            .onDisappear(perform: end)
            .accessibilityElement()
            .atomCommon(common, atom: .resizeHandle)
    }

    private func end() {
        guard isDragging else { return }
        isDragging = false
        Platform.services.popCursor()
        onDragEnd()
    }

    package init(props: ResizeHandleProps = ResizeHandleProps(), common: AtomCommon = AtomCommon(), onDrag: @escaping (Double) -> Void, onDragEnd: @escaping () -> Void = {}) {
        self.props = props
        self.common = common
        self.onDrag = onDrag
        self.onDragEnd = onDragEnd
    }
}

/// A date or time field showing `date`; each edit calls `onChange` with the
/// new date, in seconds since 1970.
package struct AtomDatePicker: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: DatePickerProps
    package var common = AtomCommon()
    package let onChange: (Double) -> Void

    package var body: some PHView {
        picker
            .datePickerStyle(.field)
            .labelsHidden()
            .buttonHoverPointer()
            .atomCommon(common, atom: .datePicker)
    }

    private var selection: PHBinding<Date> {
        PHBinding(get: { Date(timeIntervalSince1970: props.date) }, set: { date in
            let seconds = date.timeIntervalSince1970
            if seconds != props.date {
                PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID,
                                    state: ["kind": "date_picker"]).activate { onChange(seconds) }
            }
        })
    }

    private var components: PHDatePickerComponents {
        switch props.components {
        case "date": [.date]
        case "time": [.hourAndMinute]
        default: [.date, .hourAndMinute]
        }
    }

    @PHViewBuilder
    private var picker: some PHView {
        if let min = props.min {
            PHDatePicker(common.label ?? "", selection: selection, in: Date(timeIntervalSince1970: min)..., displayedComponents: components)
        } else {
            PHDatePicker(common.label ?? "", selection: selection, displayedComponents: components)
        }
    }

    /// `onValidityChange` is for a field that takes typed text (GTK's); this picker only ever
    /// holds a date it accepts, so it never calls it.
    package init(props: DatePickerProps, common: AtomCommon = AtomCommon(),
                 onValidityChange: @escaping (Bool) -> Void = { _ in }, onChange: @escaping (Double) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }
}
