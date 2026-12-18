#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import Observation
import PlayhouseCore
@_spi(Backends) import SwiftCrossUI

#if DEBUG
private struct HighlightNativeAtomsKey: PHEnvironmentKey {
    static let defaultValue = false
}

extension PHEnvironmentValues {
    package var highlightNativeAtoms: Bool {
        get { self[HighlightNativeAtomsKey.self] }
        set { self[HighlightNativeAtomsKey.self] = newValue }
    }
}
#endif

@MainActor
@Observable
package final class PHAtomOutlineHover {
    package fileprivate(set) var isInside = false
}

/// One layout step of an atom's common props, innermost first: what SwiftCrossUI's `padding`,
/// `frame(width:height:)`, `frame(minWidth:maxWidth:…)` and `fixedSize` modifiers each do.
package enum PHAtomFrameStep: Equatable {
    case padding(top: Int, leading: Int, bottom: Int, trailing: Int)
    case frame(width: Double?, height: Double?, alignment: Alignment)
    case flexibleFrame(minWidth: Double?, maxWidth: Double?, minHeight: Double?, maxHeight: Double?, alignment: Alignment)
    case fixedSize(horizontal: Bool, vertical: Bool)
}

/// An atom's padding, frames, fixed size, opacity, layout priority and hit testing in one view
/// with one widget. Each of SwiftCrossUI's modifiers is a container widget and view graph node
/// of its own, and an atom applied them one by one behind a type-erasing `AnyView` (a container
/// too), so an atom with a few common props had five to ten `GtkFixed` around it, each built,
/// laid out and committed. This lays out the same steps, in the same order and with the same
/// arithmetic as those modifiers, and places the content once in its own container.
package struct PHAtomFrame<Content: View>: View {
    package var body: TupleView1<Content>
    let steps: [PHAtomFrameStep]
    let opacity: Double?
    let layoutPriority: Double?
    /// nil leaves the container's hit testing as it is (on).
    let hitTesting: Bool?
    let accessibility: AtomCommon?
    #if DEBUG
    let outline: ((PHAtomOutlineHover) -> AnyView)?
    #endif

    package init(
        steps: [PHAtomFrameStep], opacity: Double?, layoutPriority: Double?, hitTesting: Bool?,
        accessibility: AtomCommon? = nil, outline: ((PHAtomOutlineHover) -> AnyView)? = nil,
        content: Content
    ) {
        self.body = TupleView1(content)
        self.steps = steps
        self.opacity = opacity
        self.layoutPriority = layoutPriority
        self.hitTesting = hitTesting
        self.accessibility = accessibility
        #if DEBUG
        self.outline = outline
        #endif
    }

    package func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let container = backend.createContainer()
        if let child = children.widgets(for: backend).first {
            backend.insert(child, into: container, at: 0)
        }
        return container
    }

    package func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return .leafView(size: .zero) }
        var result: ViewLayoutResult
        if steps.isEmpty {
            result = child.computeLayout(proposedSize: proposedSize, environment: environment)
        } else {
            var pass = PHAtomFramePass(steps: steps, outer: proposedSize)
            let childResult = pass.layOut(child, environment: environment)
            result = ViewLayoutResult(size: pass.sizes[steps.count], childResults: [childResult])
            result.commitData = PHAtomFrameLayout(pass: pass)
        }
        if let layoutPriority { result.preferences.layoutPriority = layoutPriority }
        if hitTesting != nil { result.isNeverFocusable = true }
        return result
    }

    package func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return }
        var position = SIMD2<Int>(0, 0)
        if !steps.isEmpty, let layoutData = layout.commitData as? PHAtomFrameLayout {
            var pass = layoutData.pass
            // Match FlexibleFrameView's commit when a constrained axis had no proposal.
            pass.pinFlexibleFrames(child, environment: environment)
            let childSize = child.commit().size
            for index in steps.indices {
                let inner = index == 0 ? childSize : pass.sizes[index]
                position &+= pass.offset(ofStep: index, inner: inner)
            }
        } else {
            _ = child.commit()
        }
        if let accessibility, let childWidget = children.widgets(for: backend).first as? Gtk.Widget {
            updateGTKAtomAccessibility(accessibility, on: childWidget)
        }
        backend.setSize(of: widget, to: layout.size.vector)
        backend.setPosition(ofChildAt: 0, in: widget, to: position)
        // Attach the Debug outline to this frame when enabled, keeping the atom and its
        // content in place when toggling. An outline adds no nodes to the normal layout.
        let effects = PHAtomFrameEffects.existing(on: widget)
        if opacity != nil || hitTesting != nil || effects != nil {
            (effects ?? PHAtomFrameEffects.of(widget)).apply(opacity: opacity, hitTesting: hitTesting, to: widget)
        }
        #if DEBUG
        if let outline, environment.highlightNativeAtoms || effects?.outlineNode != nil {
            (effects ?? PHAtomFrameEffects.of(widget)).updateOutline(
                outline, in: widget, size: layout.size, environment: environment, backend: backend
            )
        }
        #endif
    }
}

/// One layout of a frame's steps: the proposal each step passes in, and the size each settles at.
struct PHAtomFramePass {
    let steps: [PHAtomFrameStep]
    /// `proposals[i]` is what step `i` offers what it wraps; `proposals[steps.count]` is the frame's.
    var proposals: [ProposedViewSize]
    /// `sizes[0]` is the content's; `sizes[i + 1]` is step `i`'s.
    var sizes: [ViewSize]

    init(steps: [PHAtomFrameStep], outer: ProposedViewSize) {
        self.steps = steps
        proposals = Array(repeating: outer, count: steps.count + 1)
        sizes = Array(repeating: .zero, count: steps.count + 1)
    }

    /// Lays the content out through every step below `top` (all of them by default) at the
    /// proposal step `top` passes in, and sizes those steps from the content's result.
    @MainActor mutating func layOut(_ child: LayoutSystem.LayoutableChild, environment: EnvironmentValues, below top: Int? = nil) -> ViewLayoutResult {
        let top = top ?? steps.count
        for index in stride(from: top - 1, through: 0, by: -1) {
            proposals[index] = Self.inward(steps[index], proposals[index + 1])
        }
        let result = child.computeLayout(proposedSize: proposals[0], environment: environment)
        sizes[0] = result.size
        for index in 0..<top {
            sizes[index + 1] = Self.outward(steps[index], inner: sizes[index], proposal: proposals[index + 1])
        }
        return result
    }

    @MainActor mutating func pinFlexibleFrames(_ child: LayoutSystem.LayoutableChild, environment: EnvironmentValues) {
        for index in steps.indices.reversed() {
            guard case let .flexibleFrame(minWidth, maxWidth, minHeight, maxHeight, _) = steps[index] else { continue }
            let offered = proposals[index]
            guard (offered.width == nil && (minWidth != nil || maxWidth != nil))
                || (offered.height == nil && (minHeight != nil || maxHeight != nil)) else { continue }
            let enclosing = LayoutContext.isPinnedRelayout
            LayoutContext.isPinnedRelayout = true
            defer { LayoutContext.isPinnedRelayout = enclosing }
            // The frame passes its own size in, unclamped, as the modifier does.
            proposals[index] = ProposedViewSize(sizes[index + 1])
            if index > 0 {
                for inner in stride(from: index - 1, through: 0, by: -1) {
                    proposals[inner] = Self.inward(steps[inner], proposals[inner + 1])
                }
            }
            sizes[0] = child.computeLayout(proposedSize: proposals[0], environment: environment).size
            for inner in 0..<index {
                sizes[inner + 1] = Self.outward(steps[inner], inner: sizes[inner], proposal: proposals[inner + 1])
            }
        }
    }

    /// Where step `index` puts what it wraps (`inner`) inside its own size.
    func offset(ofStep index: Int, inner: ViewSize) -> SIMD2<Int> {
        let outer = sizes[index + 1]
        switch steps[index] {
        case let .padding(top, leading, _, _):
            return SIMD2(leading, top)
        case let .frame(_, _, alignment), let .flexibleFrame(_, _, _, _, alignment):
            return alignment.position(ofChild: inner.vector, in: outer.vector)
        case .fixedSize:
            return Alignment.center.position(ofChild: inner.vector, in: outer.vector)
        }
    }

    static func inward(_ step: PHAtomFrameStep, _ proposal: ProposedViewSize) -> ProposedViewSize {
        var inner = proposal
        switch step {
        case let .padding(top, leading, bottom, trailing):
            if let width = proposal.width { inner.width = max(width - Double(leading + trailing), 0) }
            if let height = proposal.height { inner.height = max(height - Double(top + bottom), 0) }
        case let .frame(width, height, _):
            inner = ProposedViewSize(width ?? proposal.width, height ?? proposal.height)
        case let .flexibleFrame(minWidth, maxWidth, minHeight, maxHeight, _):
            if let width = proposal.width { inner.width = clamp(width, minWidth, maxWidth) }
            if let height = proposal.height { inner.height = clamp(height, minHeight, maxHeight) }
        case let .fixedSize(horizontal, vertical):
            if horizontal { inner.width = nil }
            if vertical { inner.height = nil }
        }
        return inner
    }

    static func outward(_ step: PHAtomFrameStep, inner: ViewSize, proposal: ProposedViewSize) -> ViewSize {
        switch step {
        case let .padding(top, leading, bottom, trailing):
            return ViewSize(inner.width + Double(leading + trailing), inner.height + Double(top + bottom))
        case let .frame(width, height, _):
            return ViewSize(width ?? inner.width, height ?? inner.height)
        case let .flexibleFrame(minWidth, maxWidth, minHeight, maxHeight, _):
            var size = ViewSize(clamp(inner.width, minWidth, maxWidth), clamp(inner.height, minHeight, maxHeight))
            // As SwiftUI's flexible frame, a maximum takes what is offered up to it.
            if let maxWidth, let offered = proposal.width { size.width = min(maxWidth, max(size.width, offered)) }
            if let maxHeight, let offered = proposal.height { size.height = min(maxHeight, max(size.height, offered)) }
            return size
        case .fixedSize:
            return inner
        }
    }

    private static func clamp(_ value: Double, _ minimum: Double?, _ maximum: Double?) -> Double {
        var value = value
        if let minimum { value = max(minimum, value) }
        if let maximum { value = min(maximum, value) }
        return value
    }
}

private final class PHAtomFrameLayout {
    let pass: PHAtomFramePass

    init(pass: PHAtomFramePass) { self.pass = pass }
}

/// Effect overrides that must be reset when their props are removed from a retained widget.
private final class PHAtomFrameEffects {
    private var appliedOpacity = false
    private var appliedHitTesting = false

    private static let key = "playhouse-atom-frame"

    #if DEBUG
    var outlineNode: AnyViewGraphNode<AnyView>?
    private var outlineHover: PHAtomOutlineHover?

    @MainActor func updateOutline<Backend: BaseAppBackend>(
        _ content: (PHAtomOutlineHover) -> AnyView, in widget: Backend.Widget,
        size: ViewSize, environment: EnvironmentValues, backend: Backend
    ) {
        guard environment.highlightNativeAtoms else {
            if outlineNode != nil {
                backend.remove(childAt: 1, from: widget)
                outlineNode = nil
            }
            return
        }
        let pointer: PHAtomOutlineHover
        if let outlineHover {
            pointer = outlineHover
        } else {
            let hover = PHAtomOutlineHover()
            let tracker = PHWidgetHover()
            tracker.changed = { [weak hover] inside in hover?.isInside = inside }
            tracker.install(on: widget as! Gtk.Widget)
            outlineHover = hover
            pointer = hover
        }
        let view = content(pointer)
        let node: AnyViewGraphNode<AnyView>
        if let outlineNode {
            node = outlineNode
        } else {
            node = AnyViewGraphNode(for: view, backend: backend, environment: environment)
            outlineNode = node
            backend.insert(node.widget.into(), into: widget, at: 1)
            backend.setPosition(ofChildAt: 1, in: widget, to: .zero)
        }
        _ = node.computeLayout(
            with: view,
            proposedSize: ProposedViewSize(size.width, size.height),
            environment: environment
        )
        _ = node.commit()
    }
    #endif

    @MainActor static func existing<Widget>(on widget: Widget) -> PHAtomFrameEffects? {
        let object = (widget as! Gtk.Widget).gobjectPointer
        return g_object_get_data(object, key).map { Unmanaged<PHAtomFrameEffects>.fromOpaque($0).takeUnretainedValue() }
    }

    @MainActor static func of<Widget>(_ widget: Widget) -> PHAtomFrameEffects {
        if let existing = existing(on: widget) { return existing }
        let object = (widget as! Gtk.Widget).gobjectPointer
        let effects = PHAtomFrameEffects()
        g_object_set_data_full(object, key, Unmanaged.passRetained(effects).toOpaque()) { pointer in
            if let pointer { Unmanaged<PHAtomFrameEffects>.fromOpaque(pointer).release() }
        }
        return effects
    }

    @MainActor func apply<Widget>(opacity: Double?, hitTesting: Bool?, to widget: Widget) {
        let gtkWidget = widget as! Gtk.Widget
        if let opacity {
            gtkWidget.opacity = opacity
            appliedOpacity = true
        } else if appliedOpacity {
            gtkWidget.opacity = 1
            appliedOpacity = false
        }
        if let hitTesting {
            gtk_widget_set_can_target(gtkWidget.widgetPointer, hitTesting ? 1 : 0)
            appliedHitTesting = true
        } else if appliedHitTesting {
            gtk_widget_set_can_target(gtkWidget.widgetPointer, 1)
            appliedHitTesting = false
        }
    }
}
#endif
