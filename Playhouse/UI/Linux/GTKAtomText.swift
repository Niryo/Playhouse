#if os(Linux)
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkAtomText: PHView {
    private let text: String
    private let props: TextProps
    private let common: AtomCommon

    package init(_ text: String, props: TextProps, common: AtomCommon) {
        self.text = text
        self.props = props
        self.common = common
    }

    package var body: some PHView {
        Text(text)
            .phAccessibility(common)
            .font(font)
            .foregroundColor(GTKAtomAppearance.color(props.color))
            .multilineTextAlignment(alignment)
            // As on macOS: extra space between characters and between wrapped lines.
            .tracking(props.tracking ?? 0)
            .lineSpacing(props.lineSpacing ?? 0)
            .lineLimit(props.lineLimit)
            .textSelectionEnabled(props.selectable == true)
            .fixedSize(horizontal: false, vertical: props.wrap == true)
    }

    private var alignment: HorizontalAlignment {
        switch props.align {
        case "center": .center
        case "trailing": .trailing
        default: .leading
        }
    }

    private var font: Font {
        let weight: Font.Weight? = switch props.weight {
        case "medium": .medium
        case "semibold": .semibold
        case "bold": .bold
        default: nil
        }
        let design: Font.Design = props.design == "monospaced" ? .monospaced : .default
        let style: Font? = switch props.textStyle {
        case "largeTitle": .largeTitle
        case "title": .title
        case "title2": .title2
        case "title3": .title3
        case "headline": .headline
        case "subheadline": .subheadline
        case "callout": .callout
        case "footnote": .footnote
        case "caption": .caption
        case "caption2": .caption2
        default: nil
        }
        if let style { return style.weight(weight).design(design) }
        return .system(size: props.size ?? 13, weight: weight, design: design)
    }
}
#endif
