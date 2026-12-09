#if os(Linux)
import Foundation
import PlayhouseCore
import PlayhouseUI

/// A picture from a URL, loaded and cached by `AtomImageLoader`, showing its
/// placeholder while it loads and when it fails.
package struct AtomImage: PHView {
    package var props: ImageProps
    package var common = AtomCommon()
    private var suppliedImage: PHPlatformImage?
    @PHState private var loaded: LoadedImage?

    package var body: some PHView {
        let source = props.source
        let image = suppliedImage ?? source.flatMap { source in
            loaded?.url == source ? loaded?.image : AtomImageLoader.shared.cached(source)
        }
        // Bounded only by a maximum, the picture fits its box at its aspect ratio, as macOS's
        // aspect-fit frame grows it (a tiny picture would otherwise draw at its pixel size).
        let fitted = props.size == nil && common.width == nil && common.height == nil && (common.maxWidth != nil || common.maxHeight != nil)
            ? image.flatMap { picture -> (width: Double, height: Double)? in
                let pixelWidth = Double(picture.size.width), pixelHeight = Double(picture.size.height)
                guard pixelWidth > 0, pixelHeight > 0 else { return nil }
                let scale = min(common.maxWidth.map { $0 / pixelWidth } ?? .infinity,
                                common.maxHeight.map { $0 / pixelHeight } ?? .infinity)
                return (pixelWidth * scale, pixelHeight * scale)
            }
            : nil
        let side = props.size ?? common.width ?? fitted?.width
        let width = side ?? image.map { picture in (props.size ?? common.height).map { $0 * picture.size.width / max(1, picture.size.height) } ?? picture.size.width }
        let height = props.size ?? common.height ?? fitted?.height ?? image.map { picture in (width ?? picture.size.width) * picture.size.height / max(1, picture.size.width) }
        return PHGroup {
            if let image {
                PHGtkPicture(image: image, fill: props.contentMode != "fit")
            } else {
                placeholder
            }
        }
        .frame(width: width, height: height)
        .cornerRadius(Int((props.circle == true ? min(width ?? 0, height ?? 0) / 2 : props.cornerRadius ?? 0).rounded()))
        // As on macOS, an Image without a label is decorative.
        .accessibilityHidden(common.label == nil)
        .atomCommon(common, atom: .image)
        .task(id: source) {
            guard let source, AtomImageLoader.shared.cached(source) == nil else { return }
            let image = await AtomImageLoader.shared.load(source)
            if !Task.isCancelled { loaded = LoadedImage(url: source, image: image) }
        }
    }

    private var placeholder: some PHView {
        PHZStack {
            PHRectangle().fill(PHColor.atom("primary").opacity(0.06))
            if let name = props.placeholder {
                AtomIcon(props: IconProps(name: name, size: min(props.size ?? common.width ?? 24, props.size ?? common.height ?? 24) * 0.5, color: "secondary"))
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

private struct LoadedImage {
    let url: URL
    let image: PHPlatformImage?
}

/// A link: its content as a borderless button that opens `url` in the
/// desktop's handler for it.
package struct AtomLink<Content: PHView>: PHView {
    package var props: LinkProps
    package var common = AtomCommon()
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        if let url = URL(string: props.url) {
            // As on macOS, `emphasis` gives the link the hover capsule an action button has.
            AtomButton(props: ButtonProps(style: "link", emphasis: props.emphasis), common: common, diagnosticKind: "link", action: { Platform.services.open(url) }, content: content)
                .atomHighlight(.link)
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

/// Collapsed it shows the selected option and a chevron; clicked, it opens
/// into every option. A choice shows at once and reverts after five seconds
/// unless `selected` catches up.
package struct AtomPillPicker: PHView {
    package var props: PillPickerProps
    package var common = AtomCommon()
    package let onChange: (String) -> Void
    @PHState private var isExpanded = false
    @PHState private var chosen: String?

    private var shown: String { chosen ?? props.selected }
    private var shownOption: PillPickerProps.Option? { props.options.first { $0.value == shown } }

    package var body: some PHView {
        // The atom's own outline for Debug ▸ Highlight Native Atoms: it is composed of other
        // atoms, which outline only themselves.
        unhighlighted.atomHighlight(.pillPicker)
    }

    @PHViewBuilder
    private var unhighlighted: some PHView {
        PHHStack(spacing: 0) {
            if isExpanded {
                PHForEach(Array(props.options.enumerated()), id: \.element.value) { index, option in
                    optionButton(option, index: index)
                }
            } else {
                AtomButton(
                    props: ButtonProps(style: "plain"),
                    common: common.childControl(AtomCommon(
                        testID: common.testID, label: common.label ?? shownOption?.label ?? shown, value: shown,
                        help: (common.help ?? "{help}").replacingOccurrences(of: "{help}", with: shownOption?.help ?? ""),
                        minHeight: 30
                    ), index: -1),
                    action: { isExpanded = true }
                ) {
                    AtomStack(props: StackProps(axis: "h", spacing: 3, fill: "primary", fillOpacity: 0.14, capsule: true),
                              common: AtomCommon(height: 17, paddingX: 7)) {
                        AtomText(props: TextProps(text: shownOption?.label ?? shown, size: 9, weight: "semibold"))
                        AtomIcon(props: IconProps(name: PHIcon.chevronRight.sfSymbolName, size: 7, color: "secondary"))
                    }
                }
            }
        }
        .padding(.horizontal, 1)
        .background(PHCapsule().fill(PHColor.atom("primary").opacity(0.07)).frame(height: 19))
        .fixedSize()
        .onChange(of: props.selected) { _, stored in
            if stored == chosen { chosen = nil }
        }
        .task(id: chosen) {
            guard chosen != nil else { return }
            try? await Task.sleep(for: .seconds(5))
            chosen = nil
        }
    }

    private func optionButton(_ option: PillPickerProps.Option, index: Int) -> some PHView {
        let isSelected = option.value == shown
        return AtomButton(
            props: ButtonProps(style: "plain", selected: isSelected),
            // As on macOS, the 17-point capsule sits in a 30-point tall hit target.
            common: common.childControl(AtomCommon(testID: option.testID, label: option.label, value: isSelected ? "selected" : "", help: option.help ?? option.label, minHeight: 30), index: index),
            action: {
                if !isSelected {
                    chosen = option.value
                    onChange(option.value)
                }
                isExpanded = false
            }
        ) {
            AtomStack(props: StackProps(axis: "h", fill: isSelected ? "primary" : nil, fillOpacity: 0.14, capsule: true),
                      common: AtomCommon(height: 17, paddingX: 7)) {
                AtomText(props: TextProps(text: option.label, size: 9, weight: "semibold", color: isSelected ? "primary" : "secondary"))
            }
        }
    }

    package init(props: PillPickerProps, common: AtomCommon = AtomCommon(), onChange: @escaping (String) -> Void) {
        self.props = props
        self.common = common
        self.onChange = onChange
    }
}

/// A titled section whose children show while it isn't `collapsed`: the
/// title is a button with a chevron that calls `onToggle`.
package struct AtomDisclosure<Content: PHView>: PHView {
    package var props: DisclosureProps
    package var common = AtomCommon()
    package let onToggle: () -> Void
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        PHVStack(alignment: .leading, spacing: Int((props.spacing ?? 6).rounded())) {
            AtomButton(
                props: ButtonProps(style: "plain"),
                common: common.childControl(AtomCommon(
                    testID: props.toggleTestID, label: props.title, value: props.collapsed ? "Collapsed" : "Expanded",
                    help: props.collapsed ? "Expand \(props.title)" : "Collapse \(props.title)", fillWidth: true
                ), index: 0),
                diagnosticKind: "disclosure", action: onToggle
            ) {
                AtomStack(props: StackProps(axis: "h", spacing: 4), common: AtomCommon(fillWidth: true)) {
                    AtomIcon(props: IconProps(name: (props.collapsed ? PHIcon.chevronUp : PHIcon.chevronDown).sfSymbolName, size: 8, color: "secondary"))
                    AtomText(props: TextProps(text: props.title, size: 10, weight: "semibold", color: "secondary"))
                    AtomSpacer()
                }
            }
            if !props.collapsed {
                content()
            }
        }
        .atomCommon(common, atom: .disclosure)
    }

    package init(props: DisclosureProps, common: AtomCommon = AtomCommon(), onToggle: @escaping () -> Void, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.onToggle = onToggle
        self.content = content
    }
}

/// A capsule usage bar filled to `fraction`.
package struct AtomMeter: PHView {
    package var props: MeterProps
    package var common = AtomCommon()

    package var body: some PHView {
        let fraction = min(1, max(0, props.fraction))
        let thickness = props.thickness ?? 3
        return PHGeometryReader { proxy in
            PHZStack(alignment: .leading) {
                PHCapsule().fill(PHColor.atom("primary").opacity(props.trackOpacity ?? 0.12))
                PHCapsule().fill(PHColor.atom(props.color ?? "accent"))
                    .frame(width: min(Double(proxy.size.width), max(props.minFill ?? 0, Double(proxy.size.width) * fraction)))
            }
        }
        .frame(height: thickness)
        .atomCommon(common, atom: .meter)
    }

    package init(props: MeterProps, common: AtomCommon = AtomCommon()) {
        self.props = props
        self.common = common
    }
}
#endif
