#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomMenu: PHView {
    package let props: MenuProps
    package let common: AtomCommon
    package let onMenu: (String) -> Void

    package var body: some PHView {
        PHGtkPullDown(props: props, common: common, onMenu: onMenu)
            .atomCommon(common, atom: .menu, accessibility: false)
    }

    package init(props: MenuProps, common: AtomCommon = AtomCommon(), onMenu: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onMenu = onMenu
    }
}
#endif
