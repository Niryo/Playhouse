import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomLabel: PHView {
    package var props: LabelProps
    package var common = AtomCommon()

    package var body: some PHView {
        #if os(Linux)
        AtomStack(props: StackProps(axis: "h", spacing: 10), common: common, atom: .label) {
            AtomIcon(props: IconProps(name: props.icon, size: props.size, weight: props.weight, color: props.color))
            AtomText(props: TextProps(text: props.text, size: props.size, weight: props.weight, color: props.color, lineLimit: props.lineLimit))
        }
        #else
        PHLabel(props.text, icon: PHIcon(named: props.icon))
            .atomFont(AtomFont.font(size: props.size, weight: props.weight))
            .modifier(Applied(when: props.lineLimit != nil) { $0.lineLimit(props.lineLimit) })
            .atomForeground(props.color)
            .atomCommon(common, atom: .label)
        #endif
    }

    package init(props: LabelProps, common: AtomCommon = AtomCommon()) {
        self.props = props
        self.common = common
    }
}
