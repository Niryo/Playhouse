#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomCard<Content: PHView>: PHView {
    package var props: CardProps
    package var common: AtomCommon
    package let onPress: () -> Void
    package let onMenu: (String) -> Void
    @PHViewBuilder package var content: () -> Content

    package init(props: CardProps = CardProps(), common: AtomCommon = AtomCommon(), onPress: @escaping () -> Void,
                 onMenu: @escaping (String) -> Void, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onPress = onPress
        self.onMenu = onMenu
        self.content = content
    }

    private var buttonCommon: AtomCommon {
        var button = common
        button.help = common.help ?? ""
        return button
    }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.card)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        AtomButton(props: ButtonProps(style: "plain"), common: buttonCommon, action: onPress) {
            AtomPanel(
                props: PanelProps(fill: "window", cornerRadius: 12, stroke: "primary", strokeOpacity: 0.07, align: "leading"),
                common: AtomCommon(fillWidth: common.fillWidth, padding: common.padding ?? CardProps.defaultPadding),
                content: content
            )
        }
        .phGtkContextMenu(props.menu ?? [], onSelect: onMenu)
    }
}
#endif
