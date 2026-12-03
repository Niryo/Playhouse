import Foundation
import CGtkPlayhouse
import Glibc
import GtkBackend
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseUI
import PlayhouseViews
import SwiftCrossUI

@main
struct PlayhouseLinuxApp: App {
    let backend = GtkBackend(appIdentifier: "com.playhouse.app")
    @State private var container: PlayhouseModelContainer?
    @State private var storeOpeningError: String?
    private let updates: LinuxUpdateController
    @State private var conversationRuntime = ConversationRuntimeModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var cpuUsageModel = TaskCPUUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var agentUsageModel = AgentUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var pluginRegistry = PluginRegistry()

    init() {
        Self.ensureMainThreadStack()
        Self.scheduleWidgetDumps()
        Platform.services = LinuxDesktopServices()
        NativeViews.factory = LinuxNativeViews()
        updates = LinuxUpdateController(client: DaemonClient(configuration: .fromEnvironment()))
        // The built-in plugins' services run in the daemon; a change this window saves itself
        // (a card dragged to Review) reaches them there.
        let eventClient = DaemonClient(configuration: .fromEnvironment())
        PluginServiceHost.forward = { event in
            Task { @MainActor in
                do {
                    try await eventClient.call("plugin.event", ["name": .string(event.name), "payload": BridgeValue(plugin: .object(event.payload))])
                } catch {
                    PlayhouseDiagnostics.record("plugin.event.forward.failed", fields: ["name": event.name, "error": "\(error)"])
                }
            }
        }
        #if DEBUG
        // A test launch names the parent folder the app starts with, as the macOS app does.
        let environment = ProcessInfo.processInfo.environment
        if environment["PLAYHOUSE_E2E_DEFAULTS_SUITE"] != nil,
           let parentPath = environment["PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER"] {
            WorkspaceSettings.preferencesStore.set(parentPath == "__unset__" ? "" : parentPath,
                                                   forKey: WorkspaceSettings.defaultParentFolderKey)
        }
        #endif
    }

    @MainActor
    private func openStore() async {
        guard container == nil, storeOpeningError == nil else { return }
        do {
            let opened = try await PlayhouseStore.makeContainer(
                dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
            )
            // Settings and provider lists saved by the daemon reach this window's views.
            if Self.preferenceWrites == nil {
                Self.preferenceWrites = WorkspaceSettings.followPreferenceWrites(storeURL: opened.storeURL)
            }
            container = opened
        } catch {
            storeOpeningError = error.localizedDescription
        }
    }

    nonisolated(unsafe) private static var preferenceWrites: StoreChangeSignal?

    /// The macOS Edit menu's Search Tasks command (⌘F): Ctrl+F anywhere in the window reveals and
    /// focuses the board search, with no button for it.
    @MainActor
    private static func addSearchTasksShortcut(to widget: UnsafeMutablePointer<GtkWidget>) {
        playhouse_gtk_add_window_shortcut(widget, UInt32(GDK_KEY_f), GDK_CONTROL_MASK, nil) { _ in
            NotificationCenter.default.post(name: .playhouseShowBoardSearch, object: nil)
        }
    }

    /// As macOS overlay scrollers: a knob under the pointer stays subdued, and holding it makes
    /// it fully opaque (Adwaita draws a hovered and a held slider alike). GTK keeps `hovering` on
    /// a scrollbar while the pointer is near it, and doesn't restore the slider's `:hover` after
    /// a release until the pointer moves.
    @MainActor
    private static func addScrollerStyles() {
        playhouse_gtk_add_app_css("""
            scrollbar.hovering slider, scrollbar slider:hover { background-color: alpha(currentColor, 0.4); }
            scrollbar slider:active { background-color: currentColor; }
            """)
    }

    var body: some Scene {
        WindowGroup(windowTitle) {
            // The stack gives the inspected content a node of its own, so its inspection runs.
            SwiftCrossUI.VStack(spacing: 0) {
                if let container {
                    LinuxMainWindow(updates: updates)
                        .modelContainer(container)
                        .environment(conversationRuntime)
                        .environment(cpuUsageModel)
                        .environment(agentUsageModel)
                        .environment(pluginRegistry)
                        .inspect(.onCreate) { widget in
                            Self.addSearchTasksShortcut(to: widget.widgetPointer)
                            Self.addScrollerStyles()
                        }
                } else if let storeOpeningError {
                    AtomText(props: TextProps(text: "Couldn't open the Playhouse task store: \(storeOpeningError)",
                                              color: "red", wrap: true), common: AtomCommon(padding: 24))
                } else {
                    AtomSpinner(props: SpinnerProps(size: "regular"), common: AtomCommon(fillWidth: true, fillHeight: true))
                }
            }
            .task { await openStore() }
        }
        // Wide enough for the board beside the open chat (`ChatSidebarLayout`): macOS grows the
        // window when the chat opens, which GTK 4 can't do to a window already on screen.
        .defaultSize(width: 1680, height: 900)
    }

    /// The shared views nest deeply, and a debug build's frames are large, so laying out a window
    /// can need more than the usual 8 MB main-thread stack. The main thread's stack size is fixed
    /// when a process starts, so raise the limit and start over once.
    private static func ensureMainThreadStack() {
        let wanted: rlim_t = 512 * 1024 * 1024
        var limit = rlimit()
        guard getrlimit(Int32(RLIMIT_STACK.rawValue), &limit) == 0,
              limit.rlim_cur != rlim_t.max, limit.rlim_cur < wanted,
              ProcessInfo.processInfo.environment["PLAYHOUSE_STACK_RAISED"] == nil else { return }
        limit.rlim_cur = limit.rlim_max == rlim_t.max ? wanted : min(wanted, limit.rlim_max)
        guard setrlimit(Int32(RLIMIT_STACK.rawValue), &limit) == 0 else { return }
        setenv("PLAYHOUSE_STACK_RAISED", "1", 1)
        let arguments = CommandLine.arguments.map { strdup($0) } + [nil]
        execv("/proc/self/exe", arguments)
    }

    /// For debugging layout: with PLAYHOUSE_GTK_DUMP set to a path, the widget tree with each
    /// widget's identifier and bounds is written there every two seconds.
    private static func scheduleWidgetDumps() {
        guard let path = ProcessInfo.processInfo.environment["PLAYHOUSE_GTK_DUMP"], !path.isEmpty else { return }
        LayoutStats.byTypeEnabled = true
        // GTK runs the main thread's loop, so Foundation timers never fire; a main-actor task does.
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(2))
                playhouse_dump_windows(path)
                FileHandle.standardError.write(Data("\(Date()) layout: \(LayoutStats.summary)\n".utf8))
                LayoutStats.reset()
            }
        }
    }

    private var windowTitle: String {
        let configured = ProcessInfo.processInfo.environment["PLAYHOUSE_WINDOW_TITLE"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let configured, !configured.isEmpty { return configured }
        let label = ProcessInfo.processInfo.environment["PLAYHOUSE_WORKTREE_LABEL"].flatMap { $0.isEmpty ? nil : $0 }
        return label.map { "Playhouse — \($0)" } ?? "Playhouse"
    }
}

/// The main window: the board once the store's lifecycle is prepared, as on macOS.
private struct LinuxMainWindow: PHView {
    let updates: LinuxUpdateController
    @PHAppStorage(WorkspaceSettings.appearanceKey, store: WorkspaceSettings.preferencesStore) private var appearance = "dark"
    @PHAppStorage(WorkspaceSettings.pluginsRevisionKey, store: WorkspaceSettings.preferencesStore) private var pluginsRevision = 0
    @PHEnvironment(PluginRegistry.self) private var pluginRegistry
    @PHEnvironment(\.modelContext) private var modelContext
    @PHEnvironment(ConversationRuntimeModel.self) private var conversationRuntime
    @PHEnvironment(TaskCPUUsageModel.self) private var cpuUsageModel
    @PHState private var lifecycleError: String?
    @PHState private var isLifecycleReady = false
    @PHState private var page: LinuxAppPage?

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, align: "leading"), common: AtomCommon(fillWidth: true, fillHeight: true)) {
            LinuxUpdateStatusBar(updates: updates)
            if isLifecycleReady {
                LinuxAppBar(page: page, open: { page = $0 })
                KanbanBoardView()
                    .atomPage(PageProps(isPresented: page != nil), common: AtomCommon(testID: "linux-app-page")) {
                        if let page { LinuxAppPageView(page: page, close: { self.page = nil }) }
                    }
            } else if let lifecycleError {
                AtomText(props: TextProps(text: "Couldn't prepare Playhouse: \(lifecycleError)", color: "red", wrap: true),
                         common: AtomCommon(padding: 24))
            } else {
                AtomSpinner(props: SpinnerProps(size: "regular"), common: AtomCommon(fillWidth: true, fillHeight: true))
            }
        }
        // The Suggestions from modal: at launch while no folder is set, and when a send needs one.
        .modifier(SuggestionsFolderPromptModifier(isReady: isLifecycleReady))
        .preferredColorScheme(appearance == "light" ? .light : .dark)
        // SwiftCrossUI's GTK backend ignores a preferred color scheme (it can't override a
        // window's), so the chosen appearance is set on the environment the views resolve
        // their adaptive colors from, and on GTK's own widgets.
        .environment(\.colorScheme, appearance == "light" ? .light : .dark)
        .task(id: appearance) { playhouse_gtk_prefer_dark_theme(appearance == "light" ? 0 : 1) }
        .task { PHDialogFocusReturn.install() }
        .task(id: pluginsRevision) { await pluginRegistry.reload() }
        .task {
            guard !isLifecycleReady else { return }
            do {
                try await PlayhouseStore.prepareLifecycle(
                    container: modelContext.container,
                    dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
                )
                conversationRuntime.start()
                cpuUsageModel.start()
                updates.start()
                isLifecycleReady = true
            } catch {
                lifecycleError = error.localizedDescription
            }
        }
    }
}

/// What the app bar opens over the board: macOS shows these in their own windows from the menu bar.
private enum LinuxAppPage: Equatable {
    case settings
    case pluginCatalog
}

/// The GNOME window's app bar: Settings and the Plugins menu, which macOS keeps in its menu bar.
private struct LinuxAppBar: PHView {
    let page: LinuxAppPage?
    let open: (LinuxAppPage) -> Void

    var body: some PHView {
        AtomStack(props: StackProps(axis: "h", spacing: 8, fill: "window"), common: AtomCommon(fillWidth: true, paddingX: 16, paddingY: 4)) {
            AtomSpacer()
            AtomMenu(
                props: MenuProps(text: "Plugins", items: [[
                    .init(id: "catalog", title: "Plugin Catalog", testID: "open-plugin-catalog"),
                ]]),
                common: AtomCommon(testID: "plugins-menu", label: "Plugins"),
                onMenu: { if $0 == "catalog" { open(.pluginCatalog) } }
            )
            AtomButton(
                props: ButtonProps(style: "borderless", shortcut: "cmd+,"),
                common: AtomCommon(testID: "open-workspace-settings", label: "Settings", help: "Open Settings"),
                action: { open(.settings) }
            ) {
                AtomLabel(props: LabelProps(text: "Settings", icon: PHIcon.gearshape.name, size: 12))
            }
        }
    }
}

/// Settings or the Plugin Catalog, with a button back to the board.
private struct LinuxAppPageView: PHView {
    let page: LinuxAppPage
    let close: () -> Void

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, align: "leading", fill: "window"), common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "topLeading")) {
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(fillWidth: true, paddingX: 16, paddingY: 8)) {
                AtomButton(
                    props: ButtonProps(style: "borderless", shortcut: "cancel"),
                    common: AtomCommon(testID: page == .settings ? "close-workspace-settings" : "close-plugin-catalog", label: "Back", help: "Back to the board"),
                    action: close
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.chevronBackward.name, size: 13, weight: "semibold"))
                }
                AtomText(props: TextProps(text: page == .settings ? "Settings" : "Plugin Catalog", size: 13, weight: "bold"))
                AtomSpacer()
            }
            switch page {
            case .settings: WorkspaceSettingsView()
            case .pluginCatalog: PluginCatalogView()
            }
        }
    }
}
