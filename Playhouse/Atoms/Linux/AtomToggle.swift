#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomToggle: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    @PHEnvironment(\.phGtkFormRow) private var isFormRow
    package let props: ToggleProps
    package let common: AtomCommon
    package let onToggle: () -> Void

    package init(props: ToggleProps, common: AtomCommon = AtomCommon(), onToggle: @escaping () -> Void) {
        self.props = props
        self.common = common
        self.onToggle = onToggle
    }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.toggle)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8), common: layout) {
            if props.showsLabel == true, let label = common.label {
                // In a form row the label takes the row's room, so it wraps only where the row
                // ends; beside a Spacer, a SwiftCrossUI stack splits the room between the two.
                if isFormRow {
                    AtomText(props: TextProps(text: label, wrap: true), common: AtomCommon(fillWidth: true, frameAlign: "leading"))
                } else {
                    AtomText(props: TextProps(text: label))
                    AtomSpacer()
                }
            }
            PHGtkSwitch(props: props, common: common, onToggle: {
                PHControlDiagnostic(control: common.diagnosticControl, taskID: diagnosticTaskID, state: [
                    "kind": "toggle", "isOn": String(props.isOn), "disabled": String(props.disabled == true)
                ]).activate(perform: onToggle)
            })
        }
    }

    private var layout: AtomCommon {
        var layout = common
        layout.testID = nil
        layout.label = nil
        layout.hint = nil
        layout.help = nil
        return layout
    }
}
#endif
