#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomPressArea<Content: PHView>: PHView {
    package var props: PressAreaProps
    package var common: AtomCommon
    package let onPress: () -> Void
    package let onLongPress: () -> Void
    @PHViewBuilder package let content: () -> Content

    package init(props: PressAreaProps = PressAreaProps(), common: AtomCommon = AtomCommon(),
                 onPress: @escaping () -> Void, onLongPress: @escaping () -> Void,
                 @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onPress = onPress
        self.onLongPress = onLongPress
        self.content = content
    }

    package var body: some PHView {
        PHGtkButton(props: ButtonProps(style: "plain"), common: common, action: onPress,
                    pointer: props.pointer == true, onLongPress: onLongPress) {
            AtomStack(props: StackProps(spacing: props.spacing, align: "leading"),
                      common: AtomCommon(fillWidth: common.fillWidth), content: content)
        }
        .atomCommon(common, atom: .pressArea, accessibility: false)
    }
}
#endif
