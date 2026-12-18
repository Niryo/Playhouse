#if os(Linux)
import CGtkPlayhouse
import Foundation
import Gtk
import GtkBackend
@_spi(Backends) import SwiftCrossUI

// SwiftUI's presentation and layout-reading members over SwiftCrossUI and GTK:
// alerts and confirmation dialogs as modal dialogs with the same buttons,
// popovers as GTK popovers, preferences, geometry, and timelines.

public enum PHButtonRole: Sendable { case cancel, destructive }

public enum PHVisibility: Sendable { case automatic, visible, hidden }

@MainActor
package func PHButton(
    _ title: String, role: PHButtonRole? = nil, diagnostic: PHControlDiagnostic = .init(),
    file: StaticString = #fileID, line: UInt = #line, action: @escaping () -> Void
) -> SwiftCrossUI.Button<TupleView1<SwiftCrossUI.Text>> {
    SwiftCrossUI.Button(title) {
        var details = diagnostic
        details.control = details.control ?? title
        details.state["disabled"] = details.state["disabled"] ?? "false"
        if let role { details.state["role"] = String(describing: role) }
        details.activate(file: file, line: line, perform: action)
    }
}

@MainActor
package func PHButton<Label: PHView>(
    role: PHButtonRole? = nil, diagnostic: PHControlDiagnostic = .init(),
    file: StaticString = #fileID, line: UInt = #line, action: @escaping () -> Void,
    @PHViewBuilder label: @escaping @MainActor @Sendable () -> Label
) -> SwiftCrossUI.Button<Label> {
    SwiftCrossUI.Button(action: {
        diagnostic.activate(file: file, line: line, perform: action)
    }, label: label)
}

extension SwiftCrossUI.View {
    package func phLoggedTap(_ control: String, file: StaticString = #fileID, line: UInt = #line,
                             perform: @escaping () -> Void) -> some PHView {
        onTapGesture {
            PHControlDiagnostic(control: control).activate(file: file, line: line, perform: perform)
        }
    }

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

    // `interactiveDismissDisabled` is SwiftCrossUI's own: it keeps Escape from dismissing a sheet.

    /// Runs `action` when the app's window becomes active again.
    public func phOnAppActivation(perform action: @escaping @MainActor () -> Void) -> some SwiftCrossUI.View {
        PHAppActivationObserver(content: self, action: action)
    }
}

/// Runs its action, as macOS's `didBecomeActiveNotification` does, whenever the app goes from
/// having no active window to having one, for as long as the view is on screen.
private struct PHAppActivationObserver<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    let content: Content
    let action: @MainActor () -> Void
    @State private var registration = PHAppActivationRegistration()

    var body: some SwiftCrossUI.View {
        registration.action = action
        return content
            .onAppear { PHAppActivationCenter.shared.add(registration) }
            .onDisappear { PHAppActivationCenter.shared.remove(registration) }
    }
}

@MainActor
private final class PHAppActivationRegistration {
    var action: (@MainActor () -> Void)?
}

/// Gives a sheet's or alert's parent window the keyboard back when the sheet closes, as a
/// desktop window manager does (and as a macOS sheet, inside its window, never takes it away). A
/// window manager that doesn't (the UI tests' display) otherwise leaves no window active, so the
/// main window's shortcuts stop working until it is clicked.
@MainActor
public enum PHDialogFocusReturn {
    private static var installed = false

    public static func install() {
        guard !installed, let toplevels = gtk_window_get_toplevels() else { return }
        installed = true
        _ = playhouse_connect_simple(UnsafeMutableRawPointer(toplevels), "items-changed", nil) { _ in
            MainActor.assumeIsolated { PHDialogFocusReturn.connectWindows() }
        }
        connectWindows()
    }

    /// Whether one of the app's other windows has the keyboard already (the user moved on to it).
    private static func anotherWindowIsActive(than closing: UnsafeMutablePointer<GtkWindow>) -> Bool {
        guard let toplevels = gtk_window_get_toplevels() else { return false }
        for index in 0..<g_list_model_get_n_items(toplevels) {
            guard let window = g_list_model_get_item(toplevels, index) else { continue }
            defer { g_object_unref(window) }
            let other = UnsafeMutablePointer<GtkWindow>(OpaquePointer(window))
            if other != closing && gtk_window_is_active(other) != 0 { return true }
        }
        return false
    }

    private static func connectWindows() {
        guard let toplevels = gtk_window_get_toplevels() else { return }
        for index in 0..<g_list_model_get_n_items(toplevels) {
            guard let window = g_list_model_get_item(toplevels, index) else { continue }
            defer { g_object_unref(window) }
            guard g_object_get_data(UnsafeMutablePointer(OpaquePointer(window)), "playhouse-focus-return") == nil else { continue }
            g_object_set_data(UnsafeMutablePointer(OpaquePointer(window)), "playhouse-focus-return", UnsafeMutableRawPointer(bitPattern: 1))
            // The window's surface is already hidden when "unmap" runs, so the window manager
            // sees the parent's activation after the sheet went away.
            _ = playhouse_connect_simple(window, "unmap", window) { window in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    let closing = UnsafeMutablePointer<GtkWindow>(OpaquePointer(window))
                    guard !PHDialogFocusReturn.anotherWindowIsActive(than: closing), let parent = gtk_window_get_transient_for(closing),
                          gtk_widget_get_visible(UnsafeMutablePointer(OpaquePointer(parent))) != 0 else { return }
                    gtk_window_present(parent)
                }
            }
        }
    }
}

/// Watches every GTK toplevel window's `is-active` and tells the registered views when the app
/// as a whole becomes active again (no window of it was active, now one is).
@MainActor
private final class PHAppActivationCenter {
    static let shared = PHAppActivationCenter()
    private var registrations: [ObjectIdentifier: PHAppActivationRegistration] = [:]
    private var watching = false
    private var appIsActive = false
    private var everActive = false
    private var inactiveSince: TimeInterval?
    /// When one of the app's windows last appeared or went away (an alert or sheet opening or
    /// closing). The window manager moves focus to or from such a window through a moment with
    /// no window focused, which on macOS (a sheet inside the same window) never deactivates the app.
    private var ownWindowChangedAt: TimeInterval?

    func add(_ registration: PHAppActivationRegistration) {
        registrations[ObjectIdentifier(registration)] = registration
        watch()
    }

    func remove(_ registration: PHAppActivationRegistration) {
        registrations[ObjectIdentifier(registration)] = nil
    }

    private func watch() {
        guard !watching, let toplevels = gtk_window_get_toplevels() else { return }
        watching = true
        appIsActive = Self.anyWindowIsActive()
        everActive = appIsActive
        _ = playhouse_connect_simple(UnsafeMutableRawPointer(toplevels), "items-changed", nil) { _ in
            MainActor.assumeIsolated {
                PHAppActivationCenter.shared.ownWindowChanged()
                PHAppActivationCenter.shared.connectWindows()
            }
        }
        connectWindows()
    }

    private func connectWindows() {
        guard let toplevels = gtk_window_get_toplevels() else { return }
        for index in 0..<g_list_model_get_n_items(toplevels) {
            guard let window = g_list_model_get_item(toplevels, index) else { continue }
            defer { g_object_unref(window) }
            guard g_object_get_data(UnsafeMutablePointer(OpaquePointer(window)), "playhouse-app-activation") == nil else { continue }
            g_object_set_data(UnsafeMutablePointer(OpaquePointer(window)), "playhouse-app-activation", UnsafeMutableRawPointer(bitPattern: 1))
            _ = playhouse_connect_simple(window, "notify::is-active", nil) { _ in
                MainActor.assumeIsolated { PHAppActivationCenter.shared.windowActivationChanged() }
            }
            // A dialog (transient for another window) showing or hiding; the main window mapping
            // again after it was minimized is the user coming back, so it doesn't count.
            for signal in ["map", "unmap"] {
                _ = playhouse_connect_simple(window, signal, window) { window in
                    MainActor.assumeIsolated {
                        guard let window, gtk_window_get_transient_for(UnsafeMutablePointer(OpaquePointer(window))) != nil else { return }
                        PHAppActivationCenter.shared.ownWindowChanged()
                    }
                }
            }
        }
    }

    private func ownWindowChanged() {
        ownWindowChangedAt = ProcessInfo.processInfo.systemUptime
    }

    /// The app becomes active as soon as one of its windows does. Focus moving between two of
    /// the app's own windows deactivates one just before it activates the other, so a gap with no
    /// active window shorter than a moment doesn't count as the app having been left, nor does a
    /// gap around one of its windows opening or closing (an alert, a sheet), however long the
    /// window manager takes to hand focus over. (This reads times rather than waiting, as nothing
    /// wakes the idle GTK loop to resume a sleeping task.)
    private func windowActivationChanged() {
        let now = ProcessInfo.processInfo.systemUptime
        if Self.anyWindowIsActive() {
            let ownWindowMoved = ownWindowChangedAt.map { now - $0 < 1 } == true
            let returned = !everActive
                || ((!appIsActive || inactiveSince.map { now - $0 >= 0.05 } == true) && !ownWindowMoved)
            everActive = true
            appIsActive = true
            inactiveSince = nil
            guard returned else { return }
            for registration in Array(registrations.values) { registration.action?() }
        } else if inactiveSince == nil {
            inactiveSince = now
        }
    }

    private static func anyWindowIsActive() -> Bool {
        guard let toplevels = gtk_window_get_toplevels() else { return false }
        for index in 0..<g_list_model_get_n_items(toplevels) {
            guard let window = g_list_model_get_item(toplevels, index) else { continue }
            defer { g_object_unref(window) }
            if gtk_window_is_active(UnsafeMutablePointer(OpaquePointer(window))) != 0 { return true }
        }
        return false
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

    @State private var closer = PHAlertCloser()

    var body: some SwiftCrossUI.View {
        let isPresented = isPresented
        closer.close = { isPresented.wrappedValue = false }
        let closer = closer
        return SwiftCrossUI.VStack(alignment: .leading, spacing: 12) {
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
            // A button claims its click, so the row's gesture above never sees a release over
            // one; every action button closes the alert as SwiftUI's do, through its "clicked".
            .inspect([.onCreate, .afterUpdate]) { row in
                closer.relayClicks(of: row.widgetPointer)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        // macOS reports an alert as a sheet labeled "alert".
        .accessibilityIdentifier("alert")
    }
}

/// Closes an alert when any of its action buttons is clicked.
@MainActor
private final class PHAlertCloser {
    var close: () -> Void = {}

    func relayClicks(of widget: UnsafeMutablePointer<GtkWidget>) {
        if g_type_check_instance_is_a(UnsafeMutablePointer<GTypeInstance>(OpaquePointer(widget)), gtk_button_get_type()) != 0,
           g_object_get_data(UnsafeMutablePointer(OpaquePointer(widget)), "playhouse-alert-close") == nil {
            g_object_set_data(UnsafeMutablePointer(OpaquePointer(widget)), "playhouse-alert-close", UnsafeMutableRawPointer(bitPattern: 1))
            // The closer is the dialog's state and outlives its buttons.
            _ = playhouse_connect_simple(UnsafeMutableRawPointer(widget), "clicked", Unmanaged.passUnretained(self).toOpaque()) { context in
                let closer = Unmanaged<PHAlertCloser>.fromOpaque(context!).takeUnretainedValue()
                MainActor.assumeIsolated {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(10))
                        closer.close()
                    }
                }
            }
        }
        var child = gtk_widget_get_first_child(widget)
        while let current = child {
            relayClicks(of: current)
            child = gtk_widget_get_next_sibling(current)
        }
    }
}

/// SwiftUI's geometry proxy: the size it read, and that size as a frame in any coordinate space.
public struct PHGeometryProxy {
    public let size: CGSize
    /// Reads where the reader's top leading corner sits in its innermost scroll view's visible
    /// area, when GTK has placed it there. Read only for a `.scrollView` frame, so readers that
    /// never ask (most) never wait for GTK to place them.
    let scrollOrigin: (@MainActor () -> CGPoint?)?

    public init(size: CGSize) {
        self.size = size
        scrollOrigin = nil
    }

    init(size: CGSize, scrollOrigin: @escaping @MainActor () -> CGPoint?) {
        self.size = size
        self.scrollOrigin = scrollOrigin
    }

    /// The reader's frame: in `.scrollView`, offset by where it sits in the scroll view's visible
    /// area (the transcript pins its selection actions inside the visible top with it); in any
    /// other space, at the origin.
    public func frame(in space: PHCoordinateSpace) -> CGRect {
        // Views read their geometry while laying out, on the main actor.
        if case .scrollView = space, let scrollOrigin, let origin = MainActor.assumeIsolated({ scrollOrigin() }) {
            return CGRect(origin: origin, size: size)
        }
        return CGRect(origin: .zero, size: size)
    }
}

/// The widget a geometry reader got, read for its place in the scroll view around it. A reader
/// GTK hasn't placed yet is asked again shortly, a few times, by bumping `retry`.
@MainActor
final class PHGeometryPlacement {
    weak var widget: Gtk.Widget?
    var retry: (() -> Void)?
    private var retries = 0
    private var retryScheduled = false

    func scrollOrigin() -> CGPoint? {
        var x = 0.0
        var y = 0.0
        let placed = widget.map { playhouse_scroll_origin($0.widgetPointer, &x, &y) } ?? -1
        switch placed {
        case 1:
            retries = 0
            return CGPoint(x: x, y: y)
        case 0:
            return nil
        default:
            if retries < 5, !retryScheduled {
                retries += 1
                retryScheduled = true
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(30))
                    self?.retryScheduled = false
                    self?.retry?()
                }
            }
            return nil
        }
    }
}

public enum PHCoordinateSpace: Sendable {
    case local, global, scrollView
    case named(String)
}

/// SwiftUI's geometry reader, handing its content a `PHGeometryProxy`.
public struct PHGeometryReader<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: (PHGeometryProxy) -> Content
    @State private var placement = PHGeometryPlacement()
    @State private var generation = 0

    public init(@SwiftCrossUI.ViewBuilder content: @escaping (PHGeometryProxy) -> Content) {
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        let placement = placement
        let content = content
        let generationBinding = $generation
        placement.retry = { generationBinding.wrappedValue += 1 }
        _ = generation
        return inspectedNode(SwiftCrossUI.GeometryReader { proxy in
            // SwiftUI lays a geometry reader's views over one another from its top leading
            // corner; SwiftCrossUI stacks several vertically, which pushed the transcript's
            // selection actions down by the height of the selection anchor drawn before them.
            SwiftCrossUI.ZStack(alignment: .topLeading) {
                content(PHGeometryProxy(size: CGSize(width: proxy.size.width, height: proxy.size.height),
                                        scrollOrigin: { placement.scrollOrigin() }))
            }
        }) { widget in
            placement.widget = widget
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
            // A layout probe can propose an unbounded size, which a flexible view takes; SwiftUI
            // only reports the geometry a view is placed at, so an unbounded one isn't reported
            // (a width fed back into a frame would otherwise grow without bound).
            if proxy.size.width.isFinite && proxy.size.height.isFinite {
                PHGeometryReport(value: transform(proxy), action: action)
            }
        })
    }

    public func coordinateSpace(name: String) -> some SwiftCrossUI.View { self }
}

/// Reports the geometry the view is committed at. SwiftCrossUI also lays a view out at the sizes
/// its parents probe (its minimum, its ideal size), and `onChange` runs during those passes, so a
/// value read there flipped between the probed and the real size on every layout: each flip set
/// the caller's state, which laid the whole conversation out again and probed it again.
private struct PHGeometryReport<Value: Equatable>: SwiftCrossUI.View {
    @SwiftCrossUI.State private var reported = PHGeometryReportStorage<Value>()
    let value: Value
    let action: (Value) -> Void

    var body: some SwiftCrossUI.View { SwiftCrossUI.Color.clear }

    func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        defaultCommit(widget, children: children, layout: layout, environment: environment, backend: backend)
        guard reported.value != value else { return }
        reported.value = value
        action(value)
    }
}

/// The value last reported, kept in a reference cell so remembering it lays nothing out.
private final class PHGeometryReportStorage<Value> {
    var value: Value?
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
    /// The first date after the one passed at which the timeline updates.
    let next: @Sendable (Date) -> Date

    public static func periodic(from start: Date, by interval: TimeInterval) -> PHTimelineSchedule {
        let interval = max(0.05, interval)
        return PHTimelineSchedule { date in
            start.addingTimeInterval(((date.timeIntervalSince(start) / interval).rounded(.down) + 1) * interval)
        }
    }

    /// SwiftUI's `PHChangeTimelineSchedule`: updates only when the content changes, at the date
    /// `next` gives after each update.
    public static func changes(next: @escaping @Sendable (Date) -> Date) -> PHTimelineSchedule {
        PHTimelineSchedule(next: next)
    }
}

public struct PHTimelineContext {
    public let date: Date
}

/// SwiftUI's `TimelineView`: rebuilds its content on each tick of the schedule. Each tick lays
/// out this view's subtree again (SwiftCrossUI doesn't compare the rebuilt content with what it
/// shows, as SwiftUI does), so a timeline whose content changes less often than its period
/// should say when it does with `.changes(next:)`.
public struct PHTimelineView<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let schedule: PHTimelineSchedule
    private let content: (PHTimelineContext) -> Content
    @State private var now = Date()
    @State private var clock = PHTimelineClock()

    public init(_ schedule: PHTimelineSchedule, @SwiftCrossUI.ViewBuilder content: @escaping (PHTimelineContext) -> Content) {
        self.schedule = schedule
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        // The latest schedule, as SwiftUI reads the timeline's schedule on each update: one from
        // new inputs (a card's start time) can change when the content next changes.
        let clock = clock
        clock.update(schedule, from: now)
        return content(PHTimelineContext(date: now))
            .task {
                while !Task.isCancelled, let schedule = clock.schedule {
                    let next = schedule.next(now)
                    await clock.sleep(until: next)
                    guard !Task.isCancelled else { return }
                    // Woken early by a schedule that changes sooner: wait for that one instead.
                    guard Date() >= next else { continue }
                    // The date of the entry, as SwiftUI's context reports it, unless the loop
                    // fell behind it (the main loop held up), when it shows the present.
                    now = max(next, Date())
                }
            }
    }
}

/// The wait of a `PHTimelineView` until its next update, which a newer schedule can cut short.
@MainActor
final class PHTimelineClock {
    private(set) var schedule: PHTimelineSchedule?
    private var due = Date.distantFuture
    private var sleeper: Task<Void, Never>?

    func update(_ schedule: PHTimelineSchedule, from date: Date) {
        self.schedule = schedule
        if schedule.next(date) < due { sleeper?.cancel() }
    }

    func sleep(until date: Date) async {
        due = date
        let sleeper = Task { _ = try? await Task.sleep(for: .seconds(max(0.02, date.timeIntervalSinceNow))) }
        self.sleeper = sleeper
        await withTaskCancellationHandler { await sleeper.value } onCancel: { sleeper.cancel() }
        self.sleeper = nil
        due = .distantFuture
    }
}

/// Scrolls named rows in the scroll view inside this reader.
@MainActor
public struct PHScrollViewProxy {
    fileprivate let reader: PHGtkScrollReader

    public func scrollTo<ID: Hashable>(_ id: ID, anchor: PHUnitPoint? = nil) {
        reader.scroll(to: String(describing: id), anchor: anchor)
    }

    package var isRestoringPrepend: Bool { reader.isRestoringPrepend }

    package func followEnd() { reader.followEnd() }

    /// Waits for a newly inserted row before locating an existing target.
    package func scrollTo<ID: Hashable>(_ id: ID, anchor: PHUnitPoint, afterLayoutOf insertedID: ID) {
        reader.scroll(to: String(describing: id), anchor: anchor, afterLayoutOf: String(describing: insertedID))
    }
}

public struct PHScrollViewReader<Content: SwiftCrossUI.View>: SwiftCrossUI.View {
    private let content: (PHScrollViewProxy) -> Content
    @State private var reader = PHGtkScrollReader()

    public init(@SwiftCrossUI.ViewBuilder content: @escaping (PHScrollViewProxy) -> Content) {
        self.content = content
    }

    public var body: some SwiftCrossUI.View {
        content(PHScrollViewProxy(reader: reader))
            .environment(\.phGtkScrollReader, reader)
    }
}

/// SwiftUI's animatable data, accepted on Linux where nothing animates.
public protocol PHAnimatable {
    associatedtype AnimatableData
    var animatableData: AnimatableData { get set }
}

/// Keeps the base's widgets and state between presentations while laying out only
/// the visible content. A replacing page sizes itself from that content, like SwiftUI.
package struct PHGtkReplacingPage<Base: SwiftCrossUI.View, Page: SwiftCrossUI.View>: SwiftCrossUI.View {
    package var body: TupleView2<Base, Page>
    private let isPresented: Bool

    package init(isPresented: Bool, base: Base, page: Page) {
        self.isPresented = isPresented
        body = TupleView2(base, page)
    }

    package func asWidget<Backend: BaseAppBackend>(
        _ children: any ViewGraphNodeChildren, backend: Backend
    ) -> Backend.Widget {
        let container = backend.createContainer()
        for (index, child) in children.widgets(for: backend).enumerated() {
            backend.insert(child, into: container, at: index)
            if index == 0 { setVisibility(child, !isPresented) }
        }
        return container
    }

    private var visibleChild: Int { isPresented ? 1 : 0 }

    package func computeLayout<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: Backend
    ) -> ViewLayoutResult {
        let children = layoutableChildren(backend: backend, children: children)
        if !isPresented {
            // Update the now-empty page so Back releases the old conversation and its resources.
            _ = children[1].computeLayout(proposedSize: .zero, environment: environment)
        }
        return children[visibleChild].computeLayout(proposedSize: proposedSize, environment: environment)
            .with(\.isNeverFocusable, true)
    }

    package func commit<Backend: BaseAppBackend>(
        _ widget: Backend.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: Backend
    ) {
        let base = children.widgets(for: backend)[0]
        if isPresented { setVisibility(base, false) }
        let layoutChildren = layoutableChildren(backend: backend, children: children)
        // GTK must see the optional child's insertion and removal while its parent is
        // visible for AT-SPI clients to receive those updates. Only the retained base hides.
        if !isPresented { _ = layoutChildren[1].commit() }
        _ = layoutChildren[visibleChild].commit()
        backend.setSize(of: widget, to: layout.size.vector)
        backend.setPosition(ofChildAt: visibleChild, in: widget, to: .zero)
        if !isPresented { setVisibility(base, true) }
    }

    @MainActor private func setVisibility<Widget>(_ widget: Widget, _ visible: Bool) {
        let pointer = (widget as! Gtk.Widget).widgetPointer
        let value: gboolean = visible ? 1 : 0
        if gtk_widget_get_visible(pointer) != value {
            gtk_widget_set_visible(pointer, value)
        }
    }
}
#endif
