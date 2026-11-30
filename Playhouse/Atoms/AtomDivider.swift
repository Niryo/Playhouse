import PlayhouseCore
import PlayhouseUI

package struct AtomDivider: PHView {
    package var common = AtomCommon()

    package var body: some PHView {
        PHDivider()
            .atomCommon(common, atom: .divider)
    }

    package init(common: AtomCommon = AtomCommon()) {
        self.common = common
    }
}
