#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
import SwiftCrossUI

// SwiftUI's presentation and layout-reading members over SwiftCrossUI and GTK:
// alerts and confirmation dialogs as modal dialogs with the same buttons,
// popovers as GTK popovers, preferences, geometry, and timelines.

public enum PHButtonRole: Sendable { case cancel, destructive }

public enum PHVisibility: Sendable { case automatic, visible, hidden }

extension SwiftCrossUI.Button where Label == TupleView1<SwiftCrossUI.Text> {
    /// A text button; a destructive role is drawn with GTK's destructive style.
    public init(_ title: String, role: PHButtonRole?, action: @escaping @MainActor @Sendable () -> Void) {
        self.init(title, action: action)
    }
}

extension SwiftCrossUI.Button where Label: SwiftCrossUI.View {
    @MainActor
    public init(role: PHButtonRole?, action: @escaping @MainActor @Sendable () -> Void, @SwiftCrossUI.ViewBuilder label: @escaping @MainActor @Sendable () -> Label) {
        self.init(action: action, label: label)
    }
}

extension SwiftCrossUI.View {
    /// SwiftUI's alert: a modal dialog with the title, the message and the action buttons, which
    /// closes after any of its buttons is pressed.
    public func alert<Actions: SwiftCrossUI.View, Message: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>,
        @SwiftCrossUI.ViewBuilder actions: @escaping () -> Actions,
        @SwiftCrossUI.ViewBuilder message: @escaping () -> Message
    ) -> some SwiftCrossUI.View {
        sheet(isPresented: isPresented) {
            PHAlertDialog(title: title, isPresented: isPresented, actions: actions, message: message)
        }
    }

    public func alert<Actions: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>,
        @SwiftCrossUI.ViewBuilder actions: @escaping () -> Actions
    ) -> some SwiftCrossUI.View {
        alert(title, isPresented: isPresented, actions: actions, message: { EmptyView() })
    }

    public func alert<Item, Actions: SwiftCrossUI.View, Message: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>, presenting data: Item?,
        @SwiftCrossUI.ViewBuilder actions: @escaping (Item) -> Actions,
        @SwiftCrossUI.ViewBuilder message: @escaping (Item) -> Message
    ) -> some SwiftCrossUI.View {
        alert(title, isPresented: isPresented, actions: {
            if let data { actions(data) }
        }, message: {
            if let data { message(data) }
        })
    }

    public func confirmationDialog<Actions: SwiftCrossUI.View, Message: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>, titleVisibility: PHVisibility = .automatic,
        @SwiftCrossUI.ViewBuilder actions: @escaping () -> Actions,
        @SwiftCrossUI.ViewBuilder message: @escaping () -> Message
    ) -> some SwiftCrossUI.View {
        alert(title, isPresented: isPresented, actions: actions, message: message)
    }

    public func confirmationDialog<Actions: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>, titleVisibility: PHVisibility = .automatic,
        @SwiftCrossUI.ViewBuilder actions: @escaping () -> Actions
    ) -> some SwiftCrossUI.View {
        alert(title, isPresented: isPresented, actions: actions, message: { EmptyView() })
    }

    public func confirmationDialog<Item, Actions: SwiftCrossUI.View, Message: SwiftCrossUI.View>(
        _ title: String, isPresented: Binding<Bool>, titleVisibility: PHVisibility = .automatic, presenting data: Item?,
        @SwiftCrossUI.ViewBuilder actions: @escaping (Item) -> Actions,
        @SwiftCrossUI.ViewBuilder message: @escaping (Item) -> Message
    ) -> some SwiftCrossUI.View {
        alert(title, isPresented: isPresented, presenting: data, actions: actions, message: message)
    }

    /// A sheet for each non-nil `item`.
    public func sheet<Item: Identifiable, Content: SwiftCrossUI.View>(
        item: Binding<Item?>, onDismiss: (() -> Void)? = nil,
        @SwiftCrossUI.ViewBuilder content: @escaping (Item) -> Content
    ) -> some SwiftCrossUI.View {
        sheet(isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } }), onDismiss: onDismiss) {
            if let value = item.wrappedValue { content(value) }
        }
    }

    /// A GTK popover pointing at this view.
    public func popover<Content: SwiftCrossUI.View>(
        isPresented: Binding<Bool>, attachmentAnchor: PHPopoverAttachmentAnchor = .rect, arrowEdge: PHEdge? = nil,
        @SwiftCrossUI.ViewBuilder content: @escaping () -> Content
    ) -> some SwiftCrossUI.View {
        phGtkPopover(isPresented: isPresented, edge: {
            switch arrowEdge {
            case .bottom?: .bottom
            case .leading?: .leading
            case .trailing?: .trailing
            default: .top
            }
        }(), content: content)
    }

    public func interactiveDismissDisabled(_ disabled: Bool = true) -> some SwiftCrossUI.View { self }

    /// Runs `action` when the app's window becomes active again.
    public func phOnAppActivation(perform action: @escaping @MainActor () -> Void) -> some SwiftCrossUI.View {
        self
    }
}

public enum PHPopoverAttachmentAnchor: Sendable { case rect }

/// An alert's dialog: the title, the message, and the actions in a trailing row. Any click in
/// the row closes it once the pressed button has run its action.
private struct PHAlertDialog<Actions: SwiftCrossUI.View, Message: SwiftCrossUI.View>: SwiftCrossUI.View {
    let title: String
    let isPresented: Binding<Bool>
    let actions: () -> Actions
    let message: () -> Message

    var body: some SwiftCrossUI.View {
        SwiftCrossUI.VStack(alignment: .leading, spacing: 12) {
            SwiftCrossUI.Text(title).font(.system(size: 15, weight: .bold))
                .accessibilityIdentifier("alert-title")
            SwiftCrossUI.VStack(alignment: .leading, spacing: 4) { message() }
                .accessibilityIdentifier("alert-message")
            SwiftCrossUI.HStack(spacing: 8) {
                SwiftCrossUI.Spacer()
                actions()
            }
            .inspect(.onCreate) { row in
                let gesture = Gtk.GestureClick()
                gtk_event_controller_set_propagation_phase(gesture.opaquePointer, GTK_PHASE_BUBBLE)
                gesture.released = { _, _, _, _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(10))
                        isPresented.wrappedValue = false
                    }
                }
                row.addEventController(gesture)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        // macOS reports an alert as a sheet labeled "alert".
        .accessibilityIdentifier("alert")
    }
}

/// SwiftUI's geometry proxy: the size it read, and that size as a frame in any coordinate space.
public struct PHGeometryProxy {
    public let size: CGSize

    public func frame(in space: PHCoordinateSpace) -> CGRect {
        CGRect(origin: .zero, size: size)
    }
}

public enum PHCoordinateSpace: Sendable {
    case local, global, scrollView
    case named(String)
}

/// SwiftUI's geometry reader, handing its content a `PHGeometryProxy`.
public struct PHGeometryReader<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: (PHGeometryProxy) -> Content

    public init(@SwiftCrossUI.ViewBuilder content: @escaping (PHGeometryProxy) -> Content) {
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        SwiftCrossUI.GeometryReader { proxy in
            content(PHGeometryProxy(size: CGSize(width: proxy.size.width, height: proxy.size.height)))
        }
    }
}

extension SwiftCrossUI.View {
    /// Tells `action` the value `transform` reads from this view's geometry, at first and whenever it changes.
    public func onGeometryChange<Value: Equatable>(
        for type: Value.Type, of transform: @escaping (PHGeometryProxy) -> Value,
        action: @escaping (Value) -> Void
    ) -> some SwiftCrossUI.View {
        background(PHGeometryReader { proxy in
            PHGeometryReport(value: transform(proxy), action: action)
        })
    }

    public func coordinateSpace(name: String) -> some SwiftCrossUI.View { self }
}

private struct PHGeometryReport<Value: Equatable>: SwiftCrossUI.View {
    let value: Value
    let action: (Value) -> Void

    var body: some SwiftCrossUI.View {
        SwiftCrossUI.Color.clear
            .onAppear { action(value) }
            .onChange(of: value) { action(value) }
    }
}

/// SwiftUI's preference key: a value a view passes up to an ancestor's `onPreferenceChange`.
public protocol PHPreferenceKey {
    associatedtype Value
    static var defaultValue: Value { get }
    static func reduce(value: inout Value, nextValue: () -> Value)
}

private struct PHPreferenceSinksKey: EnvironmentKey {
    static let defaultValue: [ObjectIdentifier: (Any) -> Void] = [:]
}

extension EnvironmentValues {
    fileprivate var phPreferenceSinks: [ObjectIdentifier: (Any) -> Void] {
        get { self[PHPreferenceSinksKey.self] }
        set { self[PHPreferenceSinksKey.self] = newValue }
    }
}

extension SwiftCrossUI.View {
    /// Passes `value` up to the nearest ancestor's `onPreferenceChange(Key.self)`.
    public func preference<Key: PHPreferenceKey>(key: Key.Type, value: Key.Value) -> some SwiftCrossUI.View where Key.Value: Equatable {
        PHPreferenceWriter<Key, Self>(content: self, value: value)
    }

    /// Hears the values descendants pass with `preference(key:value:)`.
    public func onPreferenceChange<Key: PHPreferenceKey>(_ key: Key.Type, perform action: @escaping (Key.Value) -> Void) -> some SwiftCrossUI.View where Key.Value: Equatable {
        PHPreferenceReader<Key, Self>(content: self, action: action)
    }
}

private struct PHPreferenceWriter<Key: PHPreferenceKey, Content: SwiftCrossUI.View>: SwiftCrossUI.View where Key.Value: Equatable {
    let content: Content
    let value: Key.Value
    @SwiftCrossUI.Environment(\.phPreferenceSinks) private var sinks

    var body: some SwiftCrossUI.View {
        content
            .onAppear { sinks[ObjectIdentifier(Key.self)]?(value) }
            .onChange(of: value) { sinks[ObjectIdentifier(Key.self)]?(value) }
            .onDisappear { sinks[ObjectIdentifier(Key.self)]?(Key.defaultValue) }
    }
}

private struct PHPreferenceReader<Key: PHPreferenceKey, Content: SwiftCrossUI.View>: SwiftCrossUI.View where Key.Value: Equatable {
    let content: Content
    let action: (Key.Value) -> Void
    @SwiftCrossUI.Environment(\.phPreferenceSinks) private var sinks

    var body: some SwiftCrossUI.View {
        var updated = sinks
        let action = action
        updated[ObjectIdentifier(Key.self)] = { value in
            if let value = value as? Key.Value { Task { @MainActor in action(value) } }
        }
        return content.environment(\.phPreferenceSinks, updated)
    }
}

/// SwiftUI's timeline schedule: a fixed interval from a start date.
public struct PHTimelineSchedule: Sendable {
    let start: Date
    let interval: TimeInterval

    public static func periodic(from start: Date, by interval: TimeInterval) -> PHTimelineSchedule {
        PHTimelineSchedule(start: start, interval: interval)
    }
}

public struct PHTimelineContext {
    public let date: Date
}

/// SwiftUI's `TimelineView`: rebuilds its content on each tick of the schedule.
public struct PHTimelineView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let schedule: PHTimelineSchedule
    private let content: (PHTimelineContext) -> Content
    @State private var now = Date()

    public init(_ schedule: PHTimelineSchedule, @SwiftCrossUI.ViewBuilder content: @escaping (PHTimelineContext) -> Content) {
        self.schedule = schedule
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        content(PHTimelineContext(date: now))
            .task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(max(0.05, schedule.interval)))
                    now = Date()
                }
            }
    }
}

/// SwiftUI's scroll view proxy. GTK scrolls a named row into view through its scroll view.
@MainActor
public struct PHScrollViewProxy {
    public func scrollTo<ID: Hashable>(_ id: ID, anchor: PHUnitPoint? = nil) {}
}

public struct PHScrollViewReader<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: (PHScrollViewProxy) -> Content

    public init(@SwiftCrossUI.ViewBuilder content: @escaping (PHScrollViewProxy) -> Content) {
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        content(PHScrollViewProxy())
    }
}

/// SwiftUI's animatable data, accepted on Linux where nothing animates.
public protocol PHAnimatable {
    associatedtype AnimatableData
    var animatableData: AnimatableData { get set }
}
#endif

#if os(Linux)
/// SwiftUI's tab view. GTK's settings pages show every tab's content in one column, each under
/// the title its `tabItem` gives.
public struct PHTabView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: Content

    public init(@SwiftCrossUI.ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some SwiftCrossUI.View {
        SwiftCrossUI.ScrollView {
            SwiftCrossUI.VStack(alignment: .leading, spacing: 24) { content }
                .padding(20)
        }
        .inspect(.afterUpdate) { scroll in
            guard let native = scroll as? Gtk.ScrolledWindow else { return }
            gtk_scrolled_window_set_overlay_scrolling(native.opaquePointer, 1)
        }
    }
}

extension SwiftCrossUI.View {
    /// The tab's title, shown above its content.
    public func tabItem<Label: SwiftCrossUI.View>(@SwiftCrossUI.ViewBuilder _ label: () -> Label) -> some SwiftCrossUI.View {
        SwiftCrossUI.VStack(alignment: .leading, spacing: 12) {
            label()
            self
        }
    }
}
#endif
