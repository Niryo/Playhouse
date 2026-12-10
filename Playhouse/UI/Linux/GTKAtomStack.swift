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

    package var body: some PHView {
        let spacing = props.spacing.flatMap { Int(exactly: $0.rounded()) }
        switch props.layout == "form" ? "form" : props.layout == "section" ? "section" : props.axis {
        case "form":
            // macOS's grouped Form: its sections scroll inside whatever frame the form is given.
            SwiftCrossUI.ScrollView {
                VStack(alignment: .leading, spacing: 18) { content() }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .inspect(.afterUpdate) { scroll in
                guard let native = scroll as? Gtk.ScrolledWindow else { return }
                gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
            }
        case "section":
            // A grouped Form section: its title above a rounded, lightly filled group of rows.
            VStack(alignment: .leading, spacing: 6) {
                if let title = props.sectionTitle {
                    Text(title).font(.system(size: 13, weight: .semibold)).padding(.leading, 4)
                }
                VStack(alignment: .leading, spacing: 10) { content() }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(GTKAtomAppearance.color("primary").opacity(0.05)))
            }
        case "h":
            HStack(alignment: alignment.vertical, spacing: spacing) { content() }
        case "z":
            ZStack(alignment: alignment) { content() }
        default:
            VStack(alignment: alignment.horizontal, spacing: spacing) { content() }
                .inspect(.afterUpdate) { [scrollID = props.scrollID] widget in
                    PHGtkScrollAnchor.mark(widget, scrollID)
                }
        }
    }

    private var alignment: Alignment {
        Alignment(atomName: props.align) ?? .center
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
    private func stackStrokeColor(_ name: String?) -> SwiftCrossUI.Color {
        switch name {
        case nil, "primary":
            .adaptive(light: SwiftCrossUI.Color.black.opacity(216.0 / 255), dark: SwiftCrossUI.Color.white.opacity(216.0 / 255))
        case "accent":
            .adaptive(light: SwiftCrossUI.Color(red: 0, green: 136.0 / 255, blue: 1),
                      dark: SwiftCrossUI.Color(red: 0, green: 145.0 / 255, blue: 1))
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
            content = PHAnyView(content.background(GTKStackMaterial(props: props)))
        }
        if props.hasStroke {
            let width = max(0, props.strokeWidth ?? 1)
            let stroke = stackStrokeColor(props.stroke).opacity(props.strokeOpacity ?? 1)
            let dash = (props.dash ?? []).filter { $0.isFinite && $0 > 0 }
            if width > 0 {
                content = PHAnyView(content.overlay {
                    GTKStackBorder(color: stroke, lineWidth: width, cornerRadius: radius, dash: dash)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The frame is as transparent to input as the drawing area.
                        .inspect { gtk_widget_set_can_target($0.widgetPointer, 0) }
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

extension SwiftCrossUI.View {
    /// Let pointer input reach the view underneath without rebuilding this subtree.
    package func phPassesPointerThrough(_ passThrough: Bool = true) -> some SwiftCrossUI.View {
        inspect([.onCreate, .afterUpdate]) { gtk_widget_set_can_target($0.widgetPointer, passThrough ? 0 : 1) }
    }
}
#endif
