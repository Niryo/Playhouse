#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomMenu: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package let props: MenuProps
    package let common: AtomCommon
    package let onMenu: (String) -> Void

    package var body: some PHView {
        PHGtkPullDown(props: props, common: common, onMenu: { id in
            let item = props.items.lazy.flatMap { $0 }.first { $0.id == id }
            PHControlDiagnostic(control: common.diagnosticID ?? item?.testID ?? item?.title ?? common.diagnosticControl,
                                taskID: diagnosticTaskID, state: [
                                    "kind": "menu_item", "checked": String(item?.checked == true),
                                    "disabled": String(item?.disabled == true)
                                ]).activate { onMenu(id) }
        })
            .atomCommon(common, atom: .menu, accessibility: false)
    }

    package init(props: MenuProps, common: AtomCommon = AtomCommon(), onMenu: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onMenu = onMenu
    }
}
#endif
