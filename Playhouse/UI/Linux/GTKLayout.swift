#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
@_spi(Backends) import SwiftCrossUI

/// Each modifier owns its container's target flag, including when modifiers are nested.
struct PHHitTestingView<Content: View>: View {
    var body: TupleView1<Content>
    let enabled: Bool

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let container = backend.createContainer()
        if let child = children.widgets(for: backend).first {
            backend.insert(child, into: container, at: 0)
        }
        updateTarget(container)
        return container
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return .leafView(size: .zero) }
        // Focus still belongs to the child widget.
        return child.computeLayout(proposedSize: proposedSize, environment: environment)
            .with(\.isNeverFocusable, true)
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return }
        _ = child.commit()
        backend.setSize(of: widget, to: layout.size.vector)
        updateTarget(widget)
    }

    private func updateTarget(_ widget: Any) {
        if let widget = widget as? Gtk.Widget {
            gtk_widget_set_can_target(widget.widgetPointer, enabled ? 1 : 0)
        }
    }
}

// SwiftUI's custom `Layout` over SwiftCrossUI's layout system. A layout used as a
// view lays out its children: SwiftCrossUI measures each child at the proposals
// the layout asks for, then places them where `placeSubviews` puts them.

/// A size proposal: nil leaves a dimension unspecified.
public struct PHProposedViewSize: Hashable, Sendable {
    public var width: CGFloat?
    public var height: CGFloat?

    public init(width: CGFloat?, height: CGFloat?) {
        self.width = width
        self.height = height
    }

    public init(_ size: CGSize) {
        self.init(width: size.width, height: size.height)
    }

    public static let unspecified = PHProposedViewSize(width: nil, height: nil)
    public static let zero = PHProposedViewSize(width: 0, height: 0)
    public static let infinity = PHProposedViewSize(width: .infinity, height: .infinity)

    public func replacingUnspecifiedDimensions(by size: CGSize = CGSize(width: 10, height: 10)) -> CGSize {
        CGSize(width: width ?? size.width, height: height ?? size.height)
    }

    var scui: ProposedViewSize {
        ProposedViewSize(width.map { Double($0) }, height.map { Double($0) })
    }
}

/// A value a layout's child carries for the layout to read.
public protocol PHLayoutValueKey {
    associatedtype Value
    static var defaultValue: Value { get }
}

public protocol PHLayout {
    associatedtype Cache = Void
    typealias Subviews = PHLayoutSubviews

    @MainActor func makeCache(subviews: Subviews) -> Cache
    @MainActor func sizeThatFits(proposal: PHProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize
    @MainActor func placeSubviews(in bounds: CGRect, proposal: PHProposedViewSize, subviews: Subviews, cache: inout Cache)
}

extension PHLayout where Cache == Void {
    @MainActor public func makeCache(subviews: Subviews) {}
}

extension PHLayout {
    /// This layout as a view laying out `content`'s children.
    public func callAsFunction<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        PHLayoutContainer(layout: self, body: content())
    }
}

/// One child of a layout. Layouts only run on the main actor, while SwiftCrossUI lays out.
public struct PHLayoutSubview {
    fileprivate let index: Int
    fileprivate let child: LayoutSystem.LayoutableChild
    fileprivate let environment: EnvironmentValues
    fileprivate let values: [ObjectIdentifier: LayoutValue]
    fileprivate let placements: PHPlacements

    public func sizeThatFits(_ proposal: PHProposedViewSize) -> CGSize {
        // A probe: the layout's own placement lays the child out for real.
        let size = MainActor.assumeIsolated {
            child.computeLayout(proposedSize: proposal.scui, environment: environment.with(\.allowLayoutCaching, true)).size
        }
        return CGSize(width: size.width, height: size.height)
    }

    public func place(at position: CGPoint, anchor: PHUnitPoint = .topLeading, proposal: PHProposedViewSize) {
        placements.items[index] = PHPlacement(position: position, anchor: anchor, proposal: proposal)
    }

    public subscript<Key: PHLayoutValueKey>(key: Key.Type) -> Key.Value {
        values[ObjectIdentifier(key)]?.value as? Key.Value ?? Key.defaultValue
    }

    public var priority: Double { 0 }
}

public typealias PHLayoutSubviews = [PHLayoutSubview]

private struct PHPlacement {
    let position: CGPoint
    let anchor: PHUnitPoint
    let proposal: PHProposedViewSize
}

private final class PHPlacements {
    var items: [Int: PHPlacement] = [:]
}

private struct PHLayoutContainer<Layout: PHLayout, Content: View>: View {
    let layout: Layout
    var body: Content

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let container = backend.createContainer()
        for (index, child) in children.widgets(for: backend).enumerated() {
            backend.insert(child, into: container, at: index)
        }
        return container
    }

    /// The layout's subviews, as SwiftUI flattens them: one per `ForEach` element and per view
    /// of a tuple, `Group`, `if` or `AnyView` (see SwiftCrossUI's `FlatLayoutSession`).
    @MainActor
    private func collect<Backend: BaseAppBackend>(
        _ children: any ViewGraphNodeChildren, backend: Backend, proposedSize: ProposedViewSize, environment: EnvironmentValues
    ) -> FlatLayoutSession {
        FlatLayoutSession.collect(
            children: layoutableChildren(backend: backend, children: children), proposedSize: proposedSize, environment: environment
        )
    }

    @MainActor
    private func subviews(
        _ session: FlatLayoutSession, environment: EnvironmentValues, placements: PHPlacements
    ) -> PHLayoutSubviews {
        // Probing with caching on lets a subview that hasn't changed answer from its cached
        // layouts. Probing with it off laid every subview out again at each proposal, so every
        // pass over the transcript re-laid out all of its messages.
        let probing = environment.with(\.allowLayoutCaching, true)
        return session.leaves.enumerated().map { index, child in
            // The child's layout result carries the layout values it reports, cached with it.
            let values = child.computeLayout(proposedSize: .unspecified, environment: probing).preferences.layoutValues
            return PHLayoutSubview(index: index, child: child, environment: environment, values: values, placements: placements)
        }
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        let session = collect(children, backend: backend, proposedSize: proposedSize, environment: environment)
        let subviews = subviews(session, environment: environment, placements: PHPlacements())
        var cache = layout.makeCache(subviews: subviews)
        let proposal = PHProposedViewSize(width: proposedSize.width.map { CGFloat($0) }, height: proposedSize.height.map { CGFloat($0) })
        let size = layout.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
        return ViewLayoutResult.leafView(size: ViewSize(Double(size.width), Double(size.height)))
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout result: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        // Collected again for this commit, so the containers the subviews sit in place them from it.
        let final = environment.with(\.allowLayoutCaching, false)
        let session = collect(children, backend: backend, proposedSize: ProposedViewSize(result.size), environment: final)
        let placements = PHPlacements()
        let subviews = subviews(session, environment: final, placements: placements)
        var cache = layout.makeCache(subviews: subviews)
        let bounds = CGRect(x: 0, y: 0, width: result.size.width, height: result.size.height)
        layout.placeSubviews(in: bounds, proposal: PHProposedViewSize(bounds.size), subviews: subviews, cache: &cache)
        backend.setSize(of: widget, to: result.size.vector)
        for subview in subviews {
            let placement = placements.items[subview.index]
                ?? PHPlacement(position: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
            let measured = subview.child.computeLayout(proposedSize: placement.proposal.scui, environment: final).size
            let x = Double(placement.position.x) - placement.anchor.x * measured.width
            let y = Double(placement.position.y) - placement.anchor.y * measured.height
            session.setFrame(
                FlatLayoutSession.Frame(
                    x: Int(x.rounded()), y: Int(y.rounded()),
                    width: Int(measured.width.rounded(.up)), height: Int(measured.height.rounded(.up))
                ),
                ofLeaf: subview.index
            )
        }
        // Each child commits its subviews, a container placing them where the layout put them.
        for (index, child) in layoutableChildren(backend: backend, children: children).enumerated() {
            _ = child.commit()
            if let origin = session.origin(ofChild: index) {
                backend.setPosition(ofChildAt: index, in: widget, to: origin)
            }
        }
    }
}

extension View {
    /// Gives the layout laying this view out `value` for `key`.
    public func layoutValue<Key: PHLayoutValueKey>(key: Key.Type, value: Key.Value) -> some View {
        PHLayoutValueCarrier<Key, Self>(body: self, value: value)
    }
}

private struct PHLayoutValueCarrier<Key: PHLayoutValueKey, Content: View>: View {
    var body: Content
    let value: Key.Value

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        var result = defaultComputeLayout(widget, children: children, proposedSize: proposedSize, environment: environment, backend: backend)
        result.preferences.layoutValues[ObjectIdentifier(Key.self)] = LayoutValue(value)
        return result
    }
}
#endif

#if os(Linux)
/// Its content in a `PlayhouseMinimumBox`, which GTK measures by the content's laid-out size alone:
/// a popover's content, which nothing above it sizes.
struct PHMinimumSizeView<Content: View>: View {
    /// One child, the whole content: a bare body would hand over its own children instead.
    var body: TupleView1<Content>

    init(body: Content) {
        self.body = TupleView1(body)
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let child = children.widgets(for: backend).first as? Gtk.Widget
        return Gtk.Widget(playhouse_minimum_box_new(child?.widgetPointer)) as! Backend.Widget
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        layoutableChildren(backend: backend, children: children).first?.computeLayout(proposedSize: proposedSize, environment: environment)
            ?? .leafView(size: .zero)
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        // No size request of its own: its minimum follows the requests its content's widgets get.
        _ = layoutableChildren(backend: backend, children: children).first?.commit()
    }
}

/// Its content at its own size, drawn moved by the offsets.
struct PHOffsetView<Content: View>: View {
    /// One child, the whole content: a bare body would hand over its own children instead.
    var body: TupleView1<Content>
    let x: Double
    let y: Double
    /// Whether (x, y) is where the content's center goes (SwiftUI's `position`) rather than how
    /// far its top leading corner moves.
    var centered = false
    /// Whether the content may draw and take the pointer outside its parent's bounds, as a
    /// positioned view or an overlay hanging off its base does in SwiftUI. Escaping content
    /// takes no room: SwiftUI never sizes anything by an overlay or a positioned view, while
    /// GtkFixed measures each container by the size requests of its children, so a box laid out
    /// at its content's size grew every container above it (an overlay measuring a long text
    /// under a short preview held the whole text's height open below it). The box lays out at
    /// zero size and places its content around its own point by `anchor` instead.
    var escapes = false
    /// For escaping content, which point of it (as fractions of its width and height) sits at
    /// the box's point before the offsets: the overlay's alignment, or the center for `position`.
    var anchor: (x: Double, y: Double) = (0, 0)

    init(body: Content, x: Double, y: Double, centered: Bool = false, escapes: Bool = false, anchor: (x: Double, y: Double) = (0, 0)) {
        self.body = TupleView1(body)
        self.x = x
        self.y = y
        self.centered = centered
        self.escapes = escapes || centered
        self.anchor = centered ? (0.5, 0.5) : anchor
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let box = Gtk.Widget(playhouse_offset_box_new())
        if let child = children.widgets(for: backend).first as? Gtk.Widget {
            playhouse_offset_box_set(box.widgetPointer, child.widgetPointer, 0, 0)
        }
        playhouse_offset_box_set_escapes(box.widgetPointer, escapes ? 1 : 0)
        return box as! Backend.Widget
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        let child = layoutableChildren(backend: backend, children: children).first
        guard let result = child?.computeLayout(proposedSize: proposedSize, environment: environment) else { return .leafView(size: .zero) }
        return escapes ? ViewLayoutResult(size: .zero, childResults: [result]) : result
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return }
        let content = child.commit().size
        // The box allocates its child at the child's own size whatever it requests itself.
        backend.setSize(of: widget, to: layout.size.vector)
        if let box = widget as? Gtk.Widget, let contentWidget = children.widgets(for: backend).first as? Gtk.Widget {
            let anchorX = escapes ? content.width * anchor.x : 0
            let anchorY = escapes ? content.height * anchor.y : 0
            playhouse_offset_box_set(box.widgetPointer, contentWidget.widgetPointer, (x - anchorX).rounded(), (y - anchorY).rounded())
        }
    }
}
#endif

#if os(Linux)
/// Its content, rebuilt from scratch (new state, new widgets) whenever `identity` changes, as
/// SwiftUI's `id` gives a view a new identity.
struct PHIdentityView<Content: View>: View {
    let identity: AnyHashable
    var body: TupleView1<Content>

    func children<Backend: BaseAppBackend>(
        backend: Backend, snapshots: [ViewGraphSnapshotter.NodeSnapshot]?, environment: EnvironmentValues
    ) -> any ViewGraphNodeChildren {
        PHIdentityChildren(
            identity: identity,
            node: AnyViewGraphNode(ViewGraphNode(for: body.view0, backend: backend, environment: environment))
        )
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let container = backend.createContainer()
        if let children = children as? PHIdentityChildren<Content> {
            backend.insert(children.node.widget.into(), into: container, at: 0)
        }
        return container
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        guard let children = children as? PHIdentityChildren<Content> else { return .leafView(size: .zero) }
        if children.identity != identity {
            children.identity = identity
            backend.remove(childAt: 0, from: widget)
            children.node = AnyViewGraphNode(ViewGraphNode(for: body.view0, backend: backend, environment: environment))
            backend.insert(children.node.widget.into(), into: widget, at: 0)
        }
        return children.node.computeLayout(with: body.view0, proposedSize: proposedSize, environment: environment)
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let children = children as? PHIdentityChildren<Content> else { return }
        _ = children.node.commit()
        backend.setPosition(ofChildAt: 0, in: widget, to: .zero)
        backend.setSize(of: widget, to: layout.size.vector)
    }
}

@MainActor
final class PHIdentityChildren<Content: View>: ViewGraphNodeChildren {
    var identity: AnyHashable
    var node: AnyViewGraphNode<Content>

    init(identity: AnyHashable, node: AnyViewGraphNode<Content>) {
        self.identity = identity
        self.node = node
    }

    var widgets: [AnyWidget] { [node.widget] }
    var erasedNodes: [ErasedViewGraphNode] { [ErasedViewGraphNode(wrapping: node)] }
}
#endif

#if os(Linux)
/// Its content, or, while `collapsed`, nothing: a frame of no height with the content at its top,
/// as SwiftUI's `frame(height: 0, alignment: .top)`. SwiftCrossUI's own frame is a GtkFixed,
/// which GTK never makes smaller than its children, so a collapsed frame kept its content's
/// height (a minimized plugin section still pushed the sidebar's bottom out of the window); this
/// box measures nothing of its own and takes the size the layout gives it.
struct PHCollapseView<Content: View>: View {
    var body: TupleView1<Content>
    let collapsed: Bool

    init(body: Content, collapsed: Bool) {
        self.body = TupleView1(body)
        self.collapsed = collapsed
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        let box = Gtk.Widget(playhouse_offset_box_new())
        if let child = children.widgets(for: backend).first as? Gtk.Widget {
            playhouse_offset_box_set(box.widgetPointer, child.widgetPointer, 0, 0)
        }
        return box as! Backend.Widget
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return .leafView(size: .zero) }
        let proposal = collapsed ? ProposedViewSize(proposedSize.width, 0) : proposedSize
        var result = child.computeLayout(proposedSize: proposal, environment: environment)
        if collapsed { result.size = ViewSize(result.size.width, 0) }
        return result
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let child = layoutableChildren(backend: backend, children: children).first else { return }
        _ = child.commit()
        backend.setSize(of: widget, to: layout.size.vector)
        if let box = widget as? Gtk.Widget, let content = children.widgets(for: backend).first as? Gtk.Widget {
            playhouse_offset_box_set(box.widgetPointer, content.widgetPointer, 0, 0)
            // Collapsed, the content below the frame's top is cut off, as the frame's bounds end there.
            if collapsed {
                playhouse_mark_shape_clips(box.widgetPointer)
            } else {
                playhouse_unmark_shape_clips(box.widgetPointer)
            }
        }
    }
}
#endif
