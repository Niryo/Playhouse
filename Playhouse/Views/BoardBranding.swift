import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI

package struct BoardBranding: PHView {
    package init() {}

    package var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 14)) {
            AtomIcon(props: IconProps(asset: "PlayhouseLogo", original: true),
                     common: AtomCommon(label: "Playhouse logo", width: 50, height: 50))
            AtomStack(props: StackProps(spacing: 3, align: "leading")) {
                AtomText(props: TextProps(text: "Playhouse", size: 21, weight: "semibold", design: "rounded"),
                         common: AtomCommon(testID: "board-title"))
                AtomText(props: TextProps(text: "Let the show begin.", size: 12.5, color: "secondary"))
            }
        }
    }
}
