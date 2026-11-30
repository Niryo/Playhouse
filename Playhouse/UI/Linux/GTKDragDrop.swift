#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import SwiftCrossUI

// SwiftUI's drag and drop of plain text over GTK's drag source and drop target, which carry the
// dragged string. The board drags a task's ID this way.

/// The content types a drop accepts; Linux drags carry plain text.
public struct PHUTType: Hashable, Sendable {
    public static let plainText = PHUTType()
    public static let text = PHUTType()
}

/// A dragged item: the string it carries.
public final class NSItemProvider: @unchecked Sendable {
    fileprivate let string: String

    public init(object: NSString) {
        string = String(object)
    }

    @discardableResult
    public func loadObject(ofClass type: NSString.Type, completionHandler: @escaping (Any?, Error?) -> Void) -> Progress {
        completionHandler(string, nil)
        return Progress(totalUnitCount: 1)
    }
}

public enum PHDropOperation: Sendable { case move, copy, cancel, forbidden }

public struct PHDropProposal: Sendable {
    public let operation: PHDropOperation
    public init(operation: PHDropOperation) { self.operation = operation }
}

/// What is being dropped.
public struct PHDropInfo {
    fileprivate let providers: [NSItemProvider]

    public func hasItemsConforming(to types: [PHUTType]) -> Bool { !providers.isEmpty }
    public func itemProviders(for types: [PHUTType]) -> [NSItemProvider] { providers }
}

@MainActor
public protocol PHDropDelegate {
    func validateDrop(info: PHDropInfo) -> Bool
    func dropEntered(info: PHDropInfo)
    func dropUpdated(info: PHDropInfo) -> PHDropProposal?
    func dropExited(info: PHDropInfo)
    func performDrop(info: PHDropInfo) -> Bool
}

extension PHDropDelegate {
    public func validateDrop(info: PHDropInfo) -> Bool { true }
    public func dropEntered(info: PHDropInfo) {}
    public func dropUpdated(info: PHDropInfo) -> PHDropProposal? { nil }
    public func dropExited(info: PHDropInfo) {}
}

private final class PHDragSourceHandlers {
    var prepare: () -> NSItemProvider? = { nil }
}

private final class PHDropTargetHandlers {
    var enter: () -> Void = {}
    var leave: () -> Void = {}
    var drop: (String) -> Bool = { _ in false }
}

extension SwiftCrossUI.View {
    /// Makes the view draggable, carrying the item `data` makes when the drag starts.
    public func onDrag(_ data: @escaping () -> NSItemProvider) -> some SwiftCrossUI.View {
        PHDragSourceView(content: self, data: data)
    }

    /// Accepts drops, reporting them to `delegate`.
    public func onDrop(of types: [PHUTType], delegate: some PHDropDelegate) -> some SwiftCrossUI.View {
        PHDropTargetView(content: self, enter: {
            let info = PHDropInfo(providers: [])
            if delegate.validateDrop(info: info) { delegate.dropEntered(info: info) }
        }, leave: {
            delegate.dropExited(info: PHDropInfo(providers: []))
        }, drop: { value in
            let info = PHDropInfo(providers: [NSItemProvider(object: value as NSString)])
            guard delegate.validateDrop(info: info) else { return false }
            return delegate.performDrop(info: info)
        })
    }

    /// Accepts drops, setting `isTargeted` while a drag is over the view.
    public func onDrop(of types: [PHUTType], isTargeted: Binding<Bool>?, perform action: @escaping ([NSItemProvider]) -> Bool) -> some SwiftCrossUI.View {
        PHDropTargetView(content: self, enter: { isTargeted?.wrappedValue = true }, leave: { isTargeted?.wrappedValue = false }, drop: { value in
            isTargeted?.wrappedValue = false
            return action([NSItemProvider(object: value as NSString)])
        })
    }
}

/// A drop target for task IDs moved onto it (macOS's `PHMoveDropDestination`).
package struct PHMoveDropDestination<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let onDrop: (UUID) -> Void
    private let content: Content

    package init(onDrop: @escaping (UUID) -> Void, @SwiftCrossUI.ViewBuilder content: () -> Content) {
        self.onDrop = onDrop
        self.content = content()
    }

    package var body: some SwiftCrossUI.View {
        PHDropTargetView(content: content, enter: {}, leave: {}, drop: { value in
            guard let id = UUID(uuidString: value) else { return false }
            onDrop(id)
            return true
        })
    }
}

/// `content` inspected when its widget is created. A composite's body is flattened into its
/// node's children, so an `inspect` returned straight from `body` never gets a node of its own
/// and never runs; the one-child stack gives it one.
@MainActor
func inspectedNode<Content: SwiftCrossUI.View>(
    _ content: Content, _ action: @escaping @MainActor @Sendable (Gtk.Widget) -> Void
) -> some SwiftCrossUI.View {
    SwiftCrossUI.VStack(spacing: 0) { content.inspect(.onCreate, action) }
}

private struct PHDragSourceView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let data: () -> NSItemProvider
    @State private var handlers = PHDragSourceHandlers()

    var body: some SwiftCrossUI.View {
        handlers.prepare = data
        let handlers = handlers
        return inspectedNode(content) { widget in
            let box = Unmanaged.passRetained(handlers).toOpaque()
            playhouse_gtk_add_drag_source(widget.widgetPointer, box, { context in
                let handlers = Unmanaged<PHDragSourceHandlers>.fromOpaque(context!).takeUnretainedValue()
                guard let provider = MainActor.assumeIsolated({ handlers.prepare() }) else { return nil }
                return strdup(provider.string)
            }, { context in
                Unmanaged<PHDragSourceHandlers>.fromOpaque(context!).release()
            })
        }
    }
}

private struct PHDropTargetView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let enter: () -> Void
    let leave: () -> Void
    let drop: (String) -> Bool
    @State private var handlers = PHDropTargetHandlers()

    var body: some SwiftCrossUI.View {
        handlers.enter = enter
        handlers.leave = leave
        handlers.drop = drop
        let handlers = handlers
        return inspectedNode(content) { widget in
            let box = Unmanaged.passRetained(handlers).toOpaque()
            playhouse_gtk_add_drop_target(widget.widgetPointer, box, { context in
                MainActor.assumeIsolated { Unmanaged<PHDropTargetHandlers>.fromOpaque(context!).takeUnretainedValue().enter() }
            }, { context in
                MainActor.assumeIsolated { Unmanaged<PHDropTargetHandlers>.fromOpaque(context!).takeUnretainedValue().leave() }
            }, { context, value in
                guard let value else { return 0 }
                let string = String(cString: value)
                return MainActor.assumeIsolated { Unmanaged<PHDropTargetHandlers>.fromOpaque(context!).takeUnretainedValue().drop(string) } ? 1 : 0
            }, { context in
                Unmanaged<PHDropTargetHandlers>.fromOpaque(context!).release()
            })
        }
    }
}
#endif
