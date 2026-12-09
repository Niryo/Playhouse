#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomChoiceBar: PHView {
    package let props: ChoiceBarProps
    package let common: AtomCommon
    package let onChange: (String) -> Void

    package init(props: ChoiceBarProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.choiceBar)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        AtomStack(
            props: StackProps(axis: "h", spacing: 2, group: true, fill: "primary", fillOpacity: 0.06, cornerRadius: 7),
            common: surface
        ) {
            PHForEach(Array(props.options.enumerated()), id: \.element.value) { index, option in
                let selected = option.value == props.selected
                AtomButton(
                    props: ButtonProps(selected: selected),
                    common: common.childControl(AtomCommon(testID: option.testID, label: option.label, help: option.label), index: index),
                    action: { if !selected { onChange(option.value) } }
                ) {
                    AtomStack(
                        props: StackProps(fill: "accent", fillOpacity: selected ? 0.2 : 0, cornerRadius: 5),
                        common: AtomCommon(paddingX: 10, paddingY: 4)
                    ) {
                        AtomText(props: TextProps(text: option.label, size: 11, weight: selected ? "semibold" : "regular"))
                    }
                }
            }
        }
    }

    private var surface: AtomCommon {
        var styled = common
        styled.padding = common.padding ?? 2
        return styled
    }
}
#endif
