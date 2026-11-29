#if os(Linux)
import CGtkPlayhouse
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
        switch props.axis {
        case "h":
            HStack(alignment: alignment.vertical, spacing: spacing) { content() }
        case "z":
            ZStack(alignment: alignment) { content() }
        default:
            VStack(alignment: alignment.horizontal, spacing: spacing) { content() }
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
    package func phStackAppearance(_ props: StackProps, onHover: ((Bool) -> Void)?) -> some PHView {
        var content = PHAnyView(self)
        if props.hasFill || props.hasStroke {
            let radius = props.capsule == true ? Double.greatestFiniteMagnitude : max(0, props.cornerRadius ?? 0)
            let shape = RoundedRectangle(cornerRadius: radius)
            let fill = GTKAtomAppearance.color(props.fill).opacity(props.fillOpacity ?? 1)
            let stroke = GTKAtomAppearance.color(props.stroke).opacity(props.strokeOpacity ?? 1)
            let width = max(0, props.strokeWidth ?? 1)
            let dash = (props.dash ?? []).filter { $0.isFinite && $0 > 0 }
            if props.hasStroke && width > 0 && !dash.isEmpty {
                content = PHAnyView(content.background(shape.fill(props.hasFill ? fill : .clear)).overlay {
                    GTKDashedBorder(color: stroke, lineWidth: width, cornerRadius: radius, dash: dash)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The full-size frame must pass pointer input through to the controls.
                        .inspect { gtk_widget_set_can_target($0.widgetPointer, 0) }
                })
            } else {
                content = PHAnyView(content.background(
                    shape.fill(props.hasFill ? fill : .clear)
                        .stroke(props.hasStroke ? stroke : .clear, style: StrokeStyle(width: width))
                ))
            }
        }
        if let textSize = props.textSize { content = PHAnyView(content.font(.system(size: textSize))) }
        if let textColor = props.textColor { content = PHAnyView(content.foregroundColor(GTKAtomAppearance.color(textColor))) }
        if let onHover { content = PHAnyView(content.onHover(perform: onHover)) }
        if props.collapsed == true { content = PHAnyView(content.frame(height: 0, alignment: .top)) }
        return content
    }
}
#endif
