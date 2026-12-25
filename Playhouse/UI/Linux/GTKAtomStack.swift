#if os(Linux)
import CGtkPlayhouse
import Gtk
import GtkBackend
import PlayhouseCore
import SwiftCrossUI

package struct PHGtkStack<Content: PHView>: PHView {
    private let props: StackProps
    private let content: () -> Content

    package init(props: StackProps, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.content = content
    }

    /// Whether the stack is a grouped form or one of its sections rather than a plain stack.
    package static func isFormLayout(_ props: StackProps) -> Bool {
        props.layout == "form" || props.layout == "section"
    }

    package static func supportsLazyLayout(_ props: StackProps) -> Bool {
        props.lazy == true && props.axis != "h" && props.axis != "z" && props.scrollID == nil
    }

    package var body: some PHView {
        if Self.isFormLayout(props) || Self.supportsLazyLayout(props) {
            formOrLazyBody
        } else {
            PHGtkAxisStack(props: props, content: content)
        }
    }

    @PHViewBuilder
    private var formOrLazyBody: some PHView {
        if Self.isFormLayout(props) {
            formBody
        } else {
            let stackContent = content()
            let spacing = props.spacing.flatMap { Int(exactly: $0.rounded()) }
            if let rows = stackContent as? any PHGtkLazyRows,
               let lazyStack = rows.lazyStack(alignment: lazyAlignment, spacing: spacing) {
                lazyStack
            } else {
                // Mixed content keeps its ordinary layout. The lazy stack needs keyed rows.
                PHGtkAxisStack(props: props) { stackContent }
            }
        }
    }

    private var lazyAlignment: HorizontalAlignment {
        switch props.align {
        case "leading", "topLeading", "bottomLeading": .leading
        case "trailing", "topTrailing", "bottomTrailing": .trailing
        default: .center
        }
    }

    @PHViewBuilder
    private var formBody: some PHView {
        if props.layout == "form" {
            // macOS's grouped Form: its sections scroll inside whatever frame the form is given,
            // 20 points from its sides, a section's title 20 points below the previous group.
            SwiftCrossUI.ScrollView {
                VStack(alignment: .leading, spacing: 20) { content() }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
            }
        } else {
            PHGtkFormSection(title: props.sectionTitle, content: content)
        }
    }

    package static func surfaceAlignment(for props: StackProps) -> PHAlignment? {
        guard props.hasSurface else { return nil }
        let alignment = Alignment(atomName: props.align) ?? .center
        switch props.axis {
        case "z": return alignment
        case "h":
            if alignment.vertical == .center { return .center }
            return Alignment(horizontal: .leading, vertical: alignment.vertical)
        default:
            if alignment.horizontal == .center { return .center }
            return Alignment(horizontal: alignment.horizontal, vertical: .top)
        }
    }
}

extension StackProps {
    /// Whether `phStackAppearance` has anything to apply besides a surface's (a text size or
    /// color for the stack's children, or a collapse).
    package var hasGtkAppearance: Bool {
        textSize != nil || textColor != nil || collapsed != nil
    }
}

/// A plain stack along `props.axis`, as one SwiftCrossUI `AxisStack`: choosing between a `VStack`,
/// an `HStack` and a `ZStack` with a `switch` nested a container widget per choice around it.
package struct PHGtkAxisStack<Content: PHView>: PHView {
    private let props: StackProps
    private let content: () -> Content

    package init(props: StackProps, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.content = content
    }

    package var body: some PHView {
        let axis: StackAxis = switch props.axis {
        case "h": .horizontal
        case "z": .depth
        default: .vertical
        }
        AxisStack(axis: axis, alignment: Alignment(atomName: props.align) ?? .center,
                  spacing: props.spacing.flatMap { Int(exactly: $0.rounded()) }) { content() }
            .inspect(.afterUpdate) { [scrollID = props.scrollID] widget in
                // A place an enclosing Scroll's `scrollTo` reaches (a column's).
                PHGtkScrollAnchor.mark(widget, axis == .vertical ? scrollID : nil)
            }
    }
}

@MainActor
private protocol PHGtkLazyRows {
    func lazyStack(alignment: HorizontalAlignment, spacing: Int?) -> PHAnyView?
}

extension SwiftCrossUI.ForEach: PHGtkLazyRows where Items: RandomAccessCollection, Child: PHView {
    fileprivate func lazyStack(alignment: HorizontalAlignment, spacing: Int?) -> PHAnyView? {
        guard hasStableIdentity else { return nil }
        return PHAnyView(LazyVStack(alignment: alignment, spacing: spacing ?? 10, margin: 100) { self })
    }
}

extension TupleView1: PHGtkLazyRows where View0: PHGtkLazyRows {
    fileprivate func lazyStack(alignment: HorizontalAlignment, spacing: Int?) -> PHAnyView? {
        view0.lazyStack(alignment: alignment, spacing: spacing)
    }
}

extension PHAlignment {
    package init?(atomName: String?) {
        let value: Self? = switch atomName {
        case "top": .top
        case "topLeading": .topLeading
        case "topTrailing": .topTrailing
        case "bottom": .bottom
        case "bottomLeading": .bottomLeading
        case "bottomTrailing": .bottomTrailing
        case "leading": .leading
        case "trailing": .trailing
        case "center": .center
        default: nil
        }
        guard let value else { return nil }
        self = value
    }
}

extension PHView {
    /// SwiftUI's negative padding for an overhanging control (a hover capsule that spills past
    /// its row without heightening it): the view lays out that much smaller on each side and
    /// draws, and takes the pointer, past its bounds, up to the nearest container that clips on
    /// purpose, as a Stack's shadow does. Each padding is a widget of its own, so both are let
    /// through: an inner padding left clipping cut off a card token counter's leading overhang
    /// (no hover or click there), while its trailing one still worked because GTK widened the
    /// clipping widget to cover it.
    @PHViewBuilder
    package func phGtkOverhang(horizontal: Double, vertical: Double) -> some PHView {
        if horizontal == 0 && vertical == 0 {
            self
        } else {
            padding(.horizontal, -Int(horizontal.rounded()))
                .inspect(.afterUpdate) { widget in playhouse_gtk_overhang(widget.widgetPointer) }
                .padding(.vertical, -Int(vertical.rounded()))
                .inspect(.afterUpdate) { widget in playhouse_gtk_overhang(widget.widgetPointer) }
        }
    }

    private func stackStrokeColor(_ name: String?) -> SwiftCrossUI.Color {
        switch name {
        case nil, "primary":
            .adaptive(light: SwiftCrossUI.Color.black.opacity(216.0 / 255), dark: SwiftCrossUI.Color.white.opacity(216.0 / 255))
        default:
            GTKAtomAppearance.color(name)
        }
    }

    package func phStackAppearance(_ props: StackProps, onHover: ((Bool) -> Void)?) -> some PHView {
        var content = PHAnyView(self)
        // As macOS's `clipShape`: offset or positioned children (the Done drawer's resting tab)
        // don't draw outside a clipping stack.
        if props.clip == true { content = PHAnyView(content.inspect(.afterUpdate) { playhouse_mark_clips($0.widgetPointer) }) }
        let radius = props.capsule == true ? Double.greatestFiniteMagnitude : max(0, props.cornerRadius ?? 0)
        if props.hasFill {
            let fill = GTKAtomAppearance.color(props.fill).opacity(props.fillOpacity ?? 1)
            content = PHAnyView(content.background(RoundedRectangle(cornerRadius: radius).fill(fill)))
        }
        if props.material != nil || props.shadow != nil {
            content = PHAnyView(content.background(GTKStackMaterial(props: props).allowsHitTesting(false)))
        }
        if props.hasStroke {
            let width = max(0, props.strokeWidth ?? 1)
            let stroke = stackStrokeColor(props.stroke).opacity(props.strokeOpacity ?? 1)
            let dash = (props.dash ?? []).filter { $0.isFinite && $0 > 0 }
            if width > 0 {
                content = PHAnyView(content.overlay {
                    GTKStackBorder(color: stroke, lineWidth: width, cornerRadius: radius, dash: dash)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .allowsHitTesting(false)
                })
            }
        }
        if let textSize = props.textSize { content = PHAnyView(content.font(.system(size: textSize))) }
        if let textColor = props.textColor { content = PHAnyView(content.foregroundColor(GTKAtomAppearance.color(textColor))) }
        if let onHover { content = PHAnyView(content.onHover(perform: onHover)) }
        if let collapsed = props.collapsed {
            // A collapsed stack draws nothing, so, as macOS's collapsed plugin section hides its
            // content from accessibility, its content leaves the accessibility tree too.
            content = PHAnyView(PHCollapseView(
                body: content.inspect(.afterUpdate) { widget in playhouse_gtk_set_accessible_hidden(widget.widgetPointer, collapsed ? 1 : 0) },
                collapsed: collapsed))
        }
        return content
    }
}

#endif
