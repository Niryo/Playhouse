#if os(Linux)
import GtkBackend
import PlayhouseCore
@_spi(Backends) import SwiftCrossUI

private enum PHLinkButtonLabelKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var phLinkButtonLabel: Bool {
        get { self[PHLinkButtonLabelKey.self] }
        set { self[PHLinkButtonLabelKey.self] = newValue }
    }
}

package struct PHGtkAtomText: PHView {
    @Environment(\.phLinkButtonLabel) private var linkButtonLabel
    private let text: String
    private let props: TextProps
    private let common: AtomCommon

    package init(_ text: String, props: TextProps, common: AtomCommon) {
        self.text = text
        self.props = props
        self.common = common
    }

    package var body: some PHView {
        GTKAtomTextLayout(
            content: Text(props.strikethrough == true ? Self.struckThrough(text) : text),
            hasTracking: props.tracking.map { $0 != 0 } ?? false
        )
            .phAccessibility(common)
            .font(font)
            .foregroundColor(linkButtonLabel && props.color == nil ? .accentColor : GTKAtomAppearance.contentColor(props.color))
            .multilineTextAlignment(alignment)
            // As on macOS: extra space between characters and between wrapped lines.
            .tracking(props.tracking ?? 0)
            .lineSpacing(props.lineSpacing ?? 0)
            .lineLimit(props.lineLimit)
            .textSelectionEnabled(props.selectable == true)
            .fixedSize(horizontal: false, vertical: props.wrap == true)
    }

    /// SwiftCrossUI's text has no strikethrough, so a long stroke overlay (U+0336) follows each
    /// character, which GTK draws through the glyph.
    private static func struckThrough(_ text: String) -> String {
        text.map { $0.isNewline ? String($0) : "\($0)\u{0336}" }.joined()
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

private struct GTKAtomTextLayout: View {
    let content: Text
    let hasTracking: Bool

    var body: EmptyView { return EmptyView() }
    var _asMenuItems: [MenuItem] { content._asMenuItems }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        content.asWidget(children, backend: backend)
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        let layout = content.computeLayout(widget, children: children, proposedSize: proposedSize,
                                           environment: environment, backend: backend)
        let width = layout.size.width
        // Pango rounds tracked glyph advances when measuring. A label allocated that rounded
        // width can still ellipsize. Allow the rounding pixel when the parent has room.
        guard hasTracking, width > 0, width + 1 <= (proposedSize.width ?? .infinity) else { return layout }
        return .leafView(size: ViewSize(width + 1, layout.size.height))
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        content.commit(widget, children: children, layout: layout, environment: environment, backend: backend)
    }
}
#endif
