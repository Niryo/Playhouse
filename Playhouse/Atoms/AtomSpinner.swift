import PlayhouseCore
import PlayhouseUI

package struct AtomSpinner: PHView {
    package var props = SpinnerProps()
    package var common = AtomCommon()

    package var body: some PHView {
        #if os(Linux)
        PHGtkSpinner(size: props.size)
            .atomCommon(common, atom: .spinner)
        #else
        PHProgressView()
            .controlSize(props.size == "mini" ? .mini : props.size == "regular" ? .regular : .small)
            .atomCommon(common, atom: .spinner)
        #endif
    }

    package init(props: SpinnerProps = SpinnerProps(), common: AtomCommon = AtomCommon()) {
        self.props = props
        self.common = common
    }
}
