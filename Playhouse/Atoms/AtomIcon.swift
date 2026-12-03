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
            // The representable keeps the image it first drew, so a new tint (a mode turning
            // orange) draws a new one.
            image.id(props.color ?? "").atomCommon(common, atom: .icon)
        } else {
            PHGtkSymbol(name: props.name.map(PHIcon.init(named:)) ?? .questionmark, size: props.size, color: props.color)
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
