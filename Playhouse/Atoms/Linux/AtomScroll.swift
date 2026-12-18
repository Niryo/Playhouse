#if os(Linux)
import PlayhouseCore
import PlayhouseUI

package struct AtomScroll<Content: PHView>: PHView {
    package let props: ScrollProps
    package let common: AtomCommon
    package var onEndReached: (() -> Void)?
    package var onVerticalWheel: ((Double) -> Void)?
    @PHViewBuilder package var content: () -> Content

    package init(props: ScrollProps = ScrollProps(), common: AtomCommon = AtomCommon(), onEndReached: (() -> Void)? = nil,
                 onVerticalWheel: ((Double) -> Void)? = nil,
                 @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onEndReached = onEndReached
        self.onVerticalWheel = onVerticalWheel
        self.content = content
    }

    package var body: some PHView {
        // Named scroll requests need their destination's widget even when it is offscreen.
        let lazy = props.lazy == true && props.axis != "h" && props.axis != "horizontal" && props.axis != "both"
            && props.scrollTo == nil && props.scrollRequest == nil
        PHGtkScroll(axis: props.axis, onEndReached: onEndReached, scrollTo: props.scrollTo, scrollRequest: props.scrollRequest,
                    onVerticalWheel: onVerticalWheel) {
            if props.directContent == true {
                content()
            } else {
                AtomStack(props: StackProps(axis: props.axis == "h" ? "h" : "v", spacing: props.spacing, align: "leading", lazy: lazy),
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
