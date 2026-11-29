#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomScroll<Content: PHView>: PHView {
    package let props: ScrollProps
    package let common: AtomCommon
    @PHViewBuilder package var content: () -> Content

    package init(props: ScrollProps = ScrollProps(), common: AtomCommon = AtomCommon(),
                 @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.content = content
    }

    package var body: some PHView {
        PHGtkScroll(axis: props.axis) {
            if props.directContent == true {
                content()
            } else {
                AtomStack(props: StackProps(axis: props.axis == "h" ? "h" : "v", spacing: props.spacing, align: "leading"),
                          common: AtomCommon(fillWidth: props.axis != "h", padding: props.inset), content: content)
            }
        }
        .atomCommon(layout, atom: .scroll)
    }

    private var layout: AtomCommon {
        var framed = common
        framed.maxHeight = props.maxHeight ?? common.maxHeight
        return framed
    }
}
#endif
