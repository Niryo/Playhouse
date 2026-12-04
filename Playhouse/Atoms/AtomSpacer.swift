import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomSpacer: PHView {
    package var props = SpacerProps()

    package var body: some PHView {
        #if os(Linux)
        PHSpacer(minLength: props.minLength.map { atomInset($0) })
            .atomHighlight(.spacer)
        #else
        PHSpacer(minLength: props.minLength.map { CGFloat($0) })
            .atomHighlight(.spacer)
        #endif
    }

    package init(props: SpacerProps = SpacerProps()) {
        self.props = props
    }
}
