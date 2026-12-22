import Foundation
import PlayhouseCore
import PlayhouseUI

package struct AtomStack<Content: PHView>: PHView {
    package var props = StackProps()
    package var common = AtomCommon()
    /// The atom it is, for the debug highlight: a composite built on it (a Panel) passes its own.
    package var atom: AtomType = .stack
    /// Told as the pointer enters (true) and leaves (false) it.
    private var pointerChanged: ((Bool) -> Void)?
    @PHViewBuilder package var content: () -> Content

    package var body: some PHView {
        #if os(Linux)
        // A plain stack takes one branch here and is one `AxisStack` below it: each choice
        // between views on GTK is a container widget of its own.
        if props.hasSurface || PHGtkStack<Content>.isFormLayout(props) || PHGtkStack<Content>.supportsLazyLayout(props)
            || props.hasGtkAppearance || pointerChanged != nil {
            formOrSurfaceOnGTK
        } else {
            PHGtkAxisStack(props: props, content: content)
                .atomCommon(gtkLayout, atom: atom)
        }
        #else
        macStack
        #endif
    }

    #if os(macOS)
    private var macStack: PHAnyView {
        var view: PHAnyView
        if !props.hasSurface {
            view = PHAnyView(stack.atomCommon(common, atom: atom, group: props.group == true, combine: props.combine == true, summary: props.summary == true))
        } else if props.topCorners == true {
            let radius = CGFloat(props.cornerRadius ?? 0)
            view = PHAnyView(surfaced(PHUnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)))
        } else if props.capsule == true {
            view = PHAnyView(surfaced(PHCapsule()))
        } else {
            view = PHAnyView(surfaced(PHRoundedRectangle.phContinuous(cornerRadius: CGFloat(props.cornerRadius ?? 0))))
        }
        if let collapsed = props.collapsed {
            view = PHAnyView(view.frame(height: collapsed ? 0 : nil, alignment: .top))
        }
        if let font = AtomFont.font(size: props.textSize, weight: nil) { view = PHAnyView(view.font(font)) }
        if let color = AtomColor.style(props.textColor) { view = PHAnyView(view.foregroundStyle(color)) }
        if pointerChanged != nil || props.hitSurface == true { view = PHAnyView(view.contentShape(PHRectangle())) }
        if let pointerChanged { view = PHAnyView(view.phOnHover { pointerChanged($0) }) }
        if let id = props.scrollID { view = PHAnyView(view.id(id)) }
        return view
    }
    #endif


    #if os(Linux)
    /// A leading-aligned column with a fixed width may contain a wider row. Keep the row's leading
    /// edge visible when the native frame must clip the excess.
    private var keepsLeadingEdge: Bool {
        common.width != nil && common.frameAlign == nil && props.align == "leading" && props.axis != "h" && props.axis != "z"
    }

    @PHViewBuilder
    private var formOrSurfaceOnGTK: some PHView {
        if props.hasSurface {
            surfaceOnGTK
        } else {
            PHGtkStack(props: props, content: content)
                .atomCommon(gtkLayout, atom: atom)
                .phStackAppearance(props, onHover: pointerChanged)
        }
    }

    private var gtkLayout: AtomCommon {
        var layout = common
        if keepsLeadingEdge { layout.frameAlign = "leading" }
        return layout
    }

    private var surfaceOnGTK: some PHView {
        var layout = gtkLayout
        layout.minWidth = nil
        layout.minHeight = nil
        let placement = PHGtkStack<Content>.surfaceAlignment(for: props) ?? .center
        let sizing = AtomCommon(minWidth: common.minWidth, minHeight: common.minHeight)
        var stack = PHAnyView(PHGtkStack(props: props, content: content)
            .fixedSize(horizontal: props.capsule == true && common.width == nil && common.maxWidth == nil && common.fillWidth != true, vertical: false))
        if keepsLeadingEdge, let width = common.width {
            // A column narrower than its width sits in the middle, as in SwiftUI's frame: only a
            // wider one is pinned to the leading edge (the Stop button's glyph sat at the left).
            // The width frames the column with its horizontal padding.
            let inset = 2 * atomInset(common.paddingX) + atomInset(common.paddingLeading) + atomInset(common.paddingTrailing)
            stack = PHAnyView(stack.frame(minWidth: max(0, width - Double(inset)), alignment: .center))
        }
        return stack
            .atomCommon(layout, atom: atom, accessibility: false, stretchAlignment: placement)
            .atomCommon(sizing, atom: atom, accessibility: false, stretchAlignment: placement)
            .phStackAppearance(props, onHover: pointerChanged)
            .phAccessibility(common)
    }
    #endif

    #if !os(Linux)
    private var stack: some PHView {
        PHGroup {
            if props.layout == "form" {
                PHForm(content: content).formStyle(.grouped)
            } else if props.layout == "section" {
                if let title = props.sectionTitle {
                    PHSection(title, content: content)
                } else {
                    PHSection(content: content)
                }
            } else if props.axis == "h" {
                PHHStack(alignment: verticalAlignment, spacing: props.spacing.map { CGFloat($0) }, content: content)
            } else if props.axis == "z" {
                PHZStack(alignment: AtomAlignment.alignment(props.align) ?? .center, content: content)
            } else if props.lazy == true {
                PHLazyVStack(alignment: horizontalAlignment, spacing: props.spacing.map { CGFloat($0) }, content: content)
            } else {
                PHVStack(alignment: horizontalAlignment, spacing: props.spacing.map { CGFloat($0) }, content: content)
            }
        }
    }

    private var material: PHMaterial? {
        switch props.material {
        case "regular": .regular
        case "ultraThin": .ultraThin
        case "bar": .bar
        default: nil
        }
    }

    private func surfaced(_ shape: some PHInsettableShape) -> some PHView {
        let placement = surfacePlacement
        var framed = common
        framed.minWidth = nil
        framed.minHeight = nil
        let fill = props.hasFill
            ? PHAnyShapeStyle((AtomColor.style(props.fill) ?? PHAnyShapeStyle(.primary)).opacity(props.fillOpacity ?? 1))
            : PHAnyShapeStyle(PHColor.clear)
        return stack
            .atomFrame(framed, stretchAlignment: placement)
            .modifier(Applied(when: common.minWidth != nil || common.minHeight != nil) {
                $0.frame(minWidth: common.minWidth.map { CGFloat($0) }, minHeight: common.minHeight.map { CGFloat($0) }, alignment: placement)
            })
            .background(fill, in: shape)
            .modifier(Applied(when: material != nil) { $0.phMaterialBackground(material ?? .regular, in: shape) })
            .modifier(Applied(when: props.clip == true) { $0.clipShape(shape) })
            .overlay {
                if props.hasStroke {
                    shape.strokeBorder(
                        (AtomColor.style(props.stroke) ?? PHAnyShapeStyle(.primary)).opacity(props.strokeOpacity ?? 1),
                        style: PHStrokeStyle(lineWidth: CGFloat(props.strokeWidth ?? 1), dash: (props.dash ?? []).map { CGFloat($0) })
                    )
                    // A border never takes the clicks meant for the controls it frames.
                    .allowsHitTesting(false)
                }
            }
            .modifier(Applied(when: props.shadow != nil) {
                $0.phShadow(
                    color: PHColor.black.opacity(props.shadowOpacity ?? 0.33), radius: CGFloat(props.shadow ?? 0),
                    x: CGFloat(props.shadowX ?? 0), y: CGFloat(props.shadowY ?? 0)
                )
            })
            .atomCommon(common, atom: atom, group: props.group == true, combine: props.combine == true, summary: props.summary == true, frame: false)
    }

    /// Where the children sit inside the surface: at the start of the axis and
    /// at `align` across it, or centered both ways when `align` is center or
    /// unset (the default).
    private var surfacePlacement: PHAlignment {
        if props.axis == "z" { return AtomAlignment.alignment(props.align) ?? .center }
        if props.axis == "h" {
            let vertical = verticalAlignment
            if vertical == .center { return .center }
            return PHAlignment(horizontal: .leading, vertical: vertical == .bottom ? .bottom : .top)
        }
        let horizontal = horizontalAlignment
        return horizontal == .center ? .center : PHAlignment(horizontal: horizontal, vertical: .top)
    }

    private var verticalAlignment: PHVerticalAlignment {
        switch props.align {
        case "top": .top
        case "bottom": .bottom
        case "baseline": .firstTextBaseline
        default: .center
        }
    }

    private var horizontalAlignment: PHHorizontalAlignment {
        switch props.align {
        case "leading": .leading
        case "trailing": .trailing
        default: .center
        }
    }

    #endif

    package init(props: StackProps = StackProps(), common: AtomCommon = AtomCommon(), atom: AtomType = .stack, onHover: ((Bool) -> Void)? = nil, @PHViewBuilder content: @escaping () -> Content) {
        self.props = props
        self.common = common
        self.atom = atom
        self.pointerChanged = onHover
        self.content = content
    }
}
