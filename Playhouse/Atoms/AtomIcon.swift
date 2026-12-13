import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomIcon: PHView {
    package var props = IconProps()
    package var common = AtomCommon()

    package var body: some PHView {
        #if os(Linux)
        if let asset = props.asset, let image = PHGtkAssetIcon(asset: asset, width: common.width ?? props.size, height: common.height ?? props.size,
                                                                original: props.original == true, color: props.color) {
            image.atomCommon(common, atom: .icon)
        } else {
            // As `AtomFont.font`: a size, weight or text style sets the whole font (13 points,
            // regular weight where it names neither), and an icon with none inherits the surrounding font.
            let explicit = props.size != nil || props.weight != nil || props.textStyle != nil
            PHGtkSymbol(name: props.name.map(PHIcon.init(named:)) ?? .questionmark, size: props.size ?? (explicit ? 13 : nil),
                        weight: explicit ? AtomFont.weight(props.weight) : nil, color: props.color, inheritsStyle: true)
                .atomCommon(common, atom: .icon)
        }
        #else
        PHGroup {
            if let asset = props.asset {
                PHImage(asset)
                    .resizable()
                    .renderingMode(props.original == true ? .original : .template)
                    .scaledToFit()
            } else {
                PHImage(icon: props.name.map(PHIcon.init(named:)) ?? .questionmark)
                    .atomFont(AtomFont.font(size: props.size, weight: props.weight, textStyle: props.textStyle))
            }
        }
        .modifier(Applied(when: props.secondaryColor == nil) { $0.atomForeground(props.color) })
        .modifier(Applied(when: props.secondaryColor != nil) {
            $0.foregroundStyle(
                AtomColor.style(props.color) ?? PHAnyShapeStyle(.primary),
                AtomColor.style(props.secondaryColor, opacity: props.secondaryOpacity) ?? PHAnyShapeStyle(.secondary)
            )
        })
        .atomCommon(common, atom: .icon)
        #endif
    }

    package init(props: IconProps = IconProps(), common: AtomCommon = AtomCommon()) {
        self.props = props
        self.common = common
    }
}
