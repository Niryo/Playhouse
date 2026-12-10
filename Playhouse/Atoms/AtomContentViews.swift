import Foundation
import PlayhouseCore
import PlayhouseUI

/// A picture from a URL, loaded and cached by `AtomImageLoader`, showing its
/// placeholder while it loads and when it fails.
package struct AtomImage: PHView {
    package var props: ImageProps
    package var common = AtomCommon()
    private var suppliedImage: PHPlatformImage?

    /// The last load this view finished, for the URL it was made for.
    @PHState private var loaded: (url: URL, image: PHPlatformImage?)?

    package var body: some PHView {
        let source = props.source
        let image = suppliedImage ?? source.flatMap { source in
            loaded?.url == source ? loaded?.image : AtomImageLoader.shared.cached(source)
        }
        let width = (props.size ?? common.width).map { CGFloat($0) }
        let height = (props.size ?? common.height).map { CGFloat($0) }
        PHColor.clear
            // Without both sides set, the picture's own aspect ratio sizes it.
            .modifier(Applied(when: width == nil || height == nil) {
                $0.aspectRatio(image.map { $0.size.height > 0 ? $0.size.width / $0.size.height : 1 } ?? 1, contentMode: .fit)
            })
            .frame(width: width, height: height)
            .overlay {
                if let image {
                    PHImage(platformImage: image)
                        .resizable()
                        .aspectRatio(contentMode: props.contentMode == "fit" ? .fit : .fill)
                } else {
                    placeholder
                }
            }
            .clipShape(shape)
            .contentShape(shape)
            .modifier(Applied(when: common.label == nil) { $0.accessibilityHidden(true) })
            .modifier(Applied(when: common.label != nil) {
                $0.accessibilityElement(children: .ignore).accessibilityAddTraits(.isImage)
            })
            .atomCommon(common, atom: .image)
            .task(id: source) {
                guard let source, AtomImageLoader.shared.cached(source) == nil else { return }
                let image = await AtomImageLoader.shared.load(source)
                if !Task.isCancelled { loaded = (source, image) }
            }
    }

    private var shape: PHAnyShape {
        if props.circle == true { return PHAnyShape(PHCircle()) }
        if let radius = props.cornerRadius { return PHAnyShape(PHRoundedRectangle.phContinuous(cornerRadius: CGFloat(radius))) }
        return PHAnyShape(PHRectangle())
    }

    private var placeholder: some PHView {
        PHGeometryReader { proxy in
            PHZStack {
                PHRectangle().fill(.primary.opacity(0.06))
                if let name = props.placeholder {
                    PHImage(icon: PHIcon(named: name))
                        .font(.system(size: max(1, min(proxy.size.width, proxy.size.height) * 0.5)))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    package init(props: ImageProps, common: AtomCommon = AtomCommon()) {
        self.suppliedImage = nil
        self.props = props
        self.common = common
    }
    package init(platformImage: PHPlatformImage, contentMode: String = "fit", cornerRadius: Double? = nil, common: AtomCommon = AtomCommon()) {
        self.props = ImageProps(url: "", contentMode: contentMode, cornerRadius: cornerRadius)
        self.common = common
        self.suppliedImage = platformImage
    }
}

package struct AtomLink<Content: PHView>: PHView {
    @PHEnvironment(\.diagnosticTaskID) private var diagnosticTaskID
    package var props: LinkProps
    package var common = AtomCommon()
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        if let url = URL(string: props.url) {
            PHLink(destination: url, label: content)
                .phLogLink(.init(control: common.diagnosticControl, taskID: diagnosticTaskID, state: ["kind": "link"]))
                .buttonStyle(.borderless)
                .atomEmphasis(props.emphasis)
                .buttonHoverPointer() // no-tooltip: the atom's help prop sets it, through atomCommon.
                .atomCommon(common, atom: .link)
                .contentShape(PHRectangle())
        } else {
            content().atomCommon(common, atom: .link)
        }
    }

    package init(props: LinkProps, common: AtomCommon = AtomCommon(), @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.content = content
    }
}



/// Collapsed it shows the selected option and a chevron; clicked, it slides
/// open into every option. A choice shows at once and reverts after five
/// seconds unless `selected` catches up (a rejected choice must not stick).
/// `common.help` is the collapsed tooltip; "{help}" in it becomes the shown
/// option's help.
