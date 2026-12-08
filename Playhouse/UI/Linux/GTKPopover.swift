#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
@_spi(Backends) import SwiftCrossUI

package enum PHGtkPopoverEdge { case top, bottom, leading, trailing }

extension PHView {
    package func phGtkPopover<Content: PHView>(
        isPresented: PHBinding<Bool>,
        edge: PHGtkPopoverEdge,
        autohide: Bool = true,
        @PHViewBuilder content: @escaping () -> Content
    ) -> some PHView {
        // In a box GTK measures by the content's laid-out size: the popover then takes that size, and
        // follows it as the content grows, not the natural width of its widest text on one line.
        GtkPopoverModifier(body: self, isPresented: isPresented, edge: edge, autohide: autohide, popoverContent: { PHMinimumSizeView(body: content()) })
    }
}

private struct GtkPopoverModifier<Anchor: PHView, Content: PHView>: PHView {
    let body: Anchor
    let isPresented: PHBinding<Bool>
    let edge: PHGtkPopoverEdge
    let autohide: Bool
    let popoverContent: () -> Content

    func children<Backend: BaseAppBackend>(
        backend: Backend,
        snapshots: [ViewGraphSnapshotter.NodeSnapshot]?,
        environment: EnvironmentValues
    ) -> any ViewGraphNodeChildren {
        GtkPopoverChildren<Anchor, Content>(
            anchor: AnyViewGraphNode(ViewGraphNode(for: body, backend: backend, environment: environment))
        )
    }

    func asWidget<Backend: BaseAppBackend>(_ children: any ViewGraphNodeChildren, backend: Backend) -> Backend.Widget {
        guard let children = children as? GtkPopoverChildren<Anchor, Content> else { preconditionFailure("Missing popover anchor") }
        return children.anchor.widget.into()
    }

    func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        guard let children = children as? GtkPopoverChildren<Anchor, Content> else { preconditionFailure("Missing popover anchor") }
        return children.anchor.computeLayout(with: body, proposedSize: proposedSize, environment: environment)
    }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        guard let children = children as? GtkPopoverChildren<Anchor, Content> else { return }
        _ = children.anchor.commit()
        guard let anchor = widget as? Gtk.Widget else { return }
        guard isPresented.wrappedValue else {
            children.close()
            return
        }
        let content = popoverContent()
        let opens = children.popover == nil
        if opens {
            let graph = AnyViewGraphNode(ViewGraphNode(for: content, backend: backend, environment: environment))
            let child: Backend.Widget = graph.widget.into()
            guard let nativeContent = child as? Gtk.Widget else { return }
            let popover = Gtk.Popover()
            popover.autohide = autohide
            popover.hasArrow = true
            let pointer = UnsafeMutableRawPointer(popover.widgetPointer).assumingMemoryBound(to: GtkPopover.self)
            gtk_popover_set_position(pointer, {
                switch edge {
                case .top: GTK_POS_TOP
                case .bottom: GTK_POS_BOTTOM
                case .leading: GTK_POS_LEFT
                case .trailing: GTK_POS_RIGHT
                }
            }())
            gtk_popover_set_child(pointer, nativeContent.widgetPointer)
            gtk_widget_set_parent(popover.widgetPointer, anchor.widgetPointer)
            popover.parentWidget = anchor
            playhouse_popover_track_escape(popover.widgetPointer)
            if autohide { playhouse_popover_forward_outside_scroll(popover.widgetPointer) }
            playhouse_popover_keep_anchor_in_window(popover.widgetPointer)
            playhouse_popover_track_layout_close(popover.widgetPointer)
            popover.closed = { [weak children, weak popover, weak anchor] _ in
                // Only GTK's own closes (an outside click, Escape) get here; `close()` detaches this first.
                if let popover, playhouse_popover_closed_by_layout(popover.widgetPointer) != 0, children?.reopensAfterLayoutClose() == true {
                    // GTK closed it on its own, not the person: it opens again, as it never closed on macOS.
                    Task { @MainActor [weak popover] in
                        guard let popover else { return }
                        gtk_popover_popup(UnsafeMutableRawPointer(popover.widgetPointer).assumingMemoryBound(to: GtkPopover.self))
                    }
                    return
                }
                if let popover, let anchor {
                    playhouse_popover_focus_text_under_pointer(popover.widgetPointer, anchor.widgetPointer)
                }
                children?.close()
                isPresented.wrappedValue = false
            }
            children.popover = popover
            children.content = graph
        }
        // The content was just built from the anchor's new inputs, so it is a new view: give it a
        // new version, or the content node would keep its cached layout and never show it.
        let parentVersion = LayoutContext.parentVersion
        LayoutContext.parentVersion = LayoutContext.newVersion()
        _ = children.content?.computeLayout(with: content, proposedSize: .unspecified, environment: environment)
        _ = children.content?.commit()
        LayoutContext.parentVersion = parentVersion
        if opens, let native = children.popover {
            gtk_popover_popup(UnsafeMutableRawPointer(native.widgetPointer).assumingMemoryBound(to: GtkPopover.self))
        }
    }
}

@MainActor
private final class GtkPopoverChildren<Anchor: PHView, Content: PHView>: ViewGraphNodeChildren {
    let anchor: AnyViewGraphNode<Anchor>
    var content: AnyViewGraphNode<Content>?
    var popover: Gtk.Popover?
    /// When GTK last closed the popover on its own, to stop opening it again should the popup
    /// never fit (content taller than the screen) rather than reopening it every frame.
    var layoutCloses: [Date] = []

    init(anchor: AnyViewGraphNode<Anchor>) { self.anchor = anchor }

    func reopensAfterLayoutClose() -> Bool {
        let now = Date()
        layoutCloses = layoutCloses.filter { now.timeIntervalSince($0) < 2 } + [now]
        return layoutCloses.count <= 5
    }

    isolated deinit { close() }

    var widgets: [AnyWidget] { [anchor.widget] }

    var erasedNodes: [ErasedViewGraphNode] {
        var nodes = [ErasedViewGraphNode(wrapping: anchor)]
        if let content { nodes.append(ErasedViewGraphNode(wrapping: content)) }
        return nodes
    }

    func close() {
        if let popover {
            popover.closed = nil
            let pointer = UnsafeMutableRawPointer(popover.widgetPointer).assumingMemoryBound(to: GtkPopover.self)
            gtk_popover_popdown(pointer)
            gtk_popover_set_child(pointer, nil)
            gtk_widget_unparent(popover.widgetPointer)
            popover.parentWidget = nil
        }
        popover = nil
        content = nil
    }
}
#endif
