import Foundation
import CGtkPlayhouse
import Glibc
import Gtk
import GtkBackend
import PlayhouseCore
import PlayhouseAtoms
import PlayhouseLinuxNativeViews
import PlayhouseUI
import PlayhouseViews
import SwiftCrossUI

@main
struct PlayhouseLinuxApp: App {
    // Each worktree's dev build has its own application ID, so its window never activates another build's.
    let backend = GtkBackend(appIdentifier: PlayhouseAppIdentity.applicationIdentifier)
    private let container: PlayhouseModelContainer
    private let updates: LinuxUpdateController
    @State private var conversationRuntime = ConversationRuntimeModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var cpuUsageModel = TaskCPUUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var agentUsageModel: AgentUsageModel
    @State private var pluginRegistry: PluginRegistry

    init() {
        Self.ensureMainThreadStack()
        Self.scheduleWidgetDumps()
        Platform.services = LinuxDesktopServices()
        PHBundledFonts.install()
        NativeViews.factory = LinuxNativeViews()
        updates = LinuxUpdateController(client: DaemonClient(configuration: .fromEnvironment()))
        // Read as the app launches, side by side, so the board's first frame has the plugins'
        // sidebar rows and the usage its Agents info section shows (`BoardSidebarLaunch`).
        let registry = PluginRegistry()
        registry.startFirstLoad()
        let usage = AgentUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
        usage.startFirstRead()
        _agentUsageModel = State(wrappedValue: usage)
        _pluginRegistry = State(wrappedValue: registry)
        // The built-in plugins' services run in the daemon; a change this window saves itself
        // (a card dragged to Review) reaches them there.
        let eventClient = DaemonClient(configuration: .fromEnvironment())
        PlayhouseEvents.relayToDaemon(using: eventClient)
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
        do {
            container = try PlayhouseStore.makeContainer(
                dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
            )
        } catch {
            fatalError("Couldn't open the Playhouse task store: \(error.localizedDescription)")
        }
        // Settings and the provider model lists the daemon saves reach this window's views.
        if Self.preferenceWrites == nil {
            Self.preferenceWrites = WorkspaceSettings.followPreferenceWrites(storeURL: container.storeURL)
        }
    }

    nonisolated(unsafe) private static var preferenceWrites: StoreChangeSignal?

    /// The macOS Edit menu's Search Tasks command (⌘F): Ctrl+F anywhere in the window reveals and
    /// focuses the board search, with no button for it.
    @MainActor
    private static func addSearchTasksShortcut(to widget: UnsafeMutablePointer<GtkWidget>) {
        playhouse_gtk_add_window_shortcut(widget, UInt32(GDK_KEY_f), GDK_CONTROL_MASK, nil) { _ in
            MainActor.assumeIsolated {
                PHControlDiagnostic(control: "search-tasks", state: ["kind": "command"])
                    .activate(source: "keyboard_shortcut") {
                        NotificationCenter.default.post(name: .playhouseShowBoardSearch, object: nil)
                    }
            }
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
                LinuxMainWindow(updates: updates)
                    .modelContainer(container)
                    .environment(conversationRuntime)
                    .environment(cpuUsageModel)
                    .environment(agentUsageModel)
                    .environment(pluginRegistry)
                    .inspect(.onCreate) { widget in
                        // GTK's own theme, not the desktop's, before the window's first frame.
                        playhouse_gtk_pin_theme()
                        LinuxPerfLog.install()
                        Self.addSearchTasksShortcut(to: widget.widgetPointer)
                        playhouse_gtk_disable_inspector_keys(widget.widgetPointer)
                        Self.addScrollerStyles()
                    }
            }
        }
        // Wide enough for the board beside the open chat (`ChatSidebarLayout`), so opening it
        // doesn't resize the window; a narrower one grows (`growActiveWindow(toMinimumWidth:)`).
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
        if ProcessInfo.processInfo.environment["PLAYHOUSE_GTK_WARNING_TRACE"] != nil { playhouse_install_warning_trace() }
        LayoutStats.byTypeEnabled = true
        // GTK runs the main thread's loop, so Foundation timers never fire; a main-actor task does.
        Task { @MainActor in
            while true {
                try? await Task.sleep(for: .seconds(2))
                playhouse_dump_windows(path)
                // malloc's bytes in use and its heap size, against RSS: a leak grows the first.
                var inUse = 0, heap = 0
                playhouse_malloc_stats(&inUse, &heap)
                let memory = "malloc=\(inUse / 1_048_576)M heap=\(heap / 1_048_576)M"
                FileHandle.standardError.write(Data("\(Date()) layout: \(memory) gobjects=\(GObjectStats.live) \(LayoutStats.summary)\n".utf8))
                LayoutStats.reset()
            }
        }
    }

    private var windowTitle: String { PlayhouseAppIdentity.windowTitle() }
}

/// The main window: the board once the store's lifecycle is prepared, as on macOS.
private struct LinuxMainWindow: PHView {
    let updates: LinuxUpdateController
    @PHAppStorage(WorkspaceSettings.appearanceKey, store: WorkspaceSettings.preferencesStore) private var appearance = "dark"
    @PHAppStorage(WorkspaceSettings.pluginsRevisionKey, store: WorkspaceSettings.preferencesStore) private var pluginsRevision = 0
    @PHAppStorage(WorkspaceSettings.pluginAddModeKey, store: WorkspaceSettings.preferencesStore) private var isPluginAddModeOn = false
    @PHEnvironment(PluginRegistry.self) private var pluginRegistry
    @PHEnvironment(\.modelContext) private var modelContext
    @PHEnvironment(ConversationRuntimeModel.self) private var conversationRuntime
    @PHEnvironment(TaskCPUUsageModel.self) private var cpuUsageModel
    @PHEnvironment(AgentUsageModel.self) private var agentUsageModel
    @PHEnvironment(\.scenePhase) private var scenePhase
    @PHState private var lifecycleError: String?
    @PHState private var isLifecycleReady = false
    @PHState private var page: LinuxAppPage?

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, align: "leading"), common: AtomCommon(fillWidth: true, fillHeight: true)) {
            // The window's title bar comes first, from the first frame on: GTK takes the window's
            // decorations from it before it shows the window.
            LinuxWindowTitleBar(open: { page = $0 })
            LinuxUpdateStatusBar(updates: updates)
            if isPluginAddModeOn, isLifecycleReady {
                PluginModeBanner()
            }
            if isLifecycleReady {
                // As macOS's board window, its controls take the workspace's blue. Settings and the
                // Plugin Catalog, windows of their own on macOS, keep the system accent.
                KanbanBoardView()
                    .equatable()
                    .tint(WorkspaceTheme.accent)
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
        .atomHighlightRoot()
        .preferredColorScheme(appearance == "light" ? .light : .dark)
        // SwiftCrossUI's GTK backend ignores a preferred color scheme (it can't override a
        // window's), so the chosen appearance is set on the environment the views resolve
        // their adaptive colors from, and on GTK's own widgets, whatever the desktop's theme.
        .environment(\.colorScheme, appearance == "light" ? .light : .dark)
        .task(id: appearance) { playhouse_gtk_set_color_scheme(appearance == "light" ? 0 : 1) }
        // The window's activity as its views see it, for the performance log: a menu or popover
        // the window opens leaves it active, as on macOS.
        .onChange(of: scenePhase, initial: true) { _, phase in
            LinuxPerfLog.mark(phase == .active ? "window-active" : "window-inactive")
        }
        .task { playhouse_gtk_disable_label_select_on_focus() }
        .task { PHDialogFocusReturn.install() }
        .task(id: pluginsRevision) {
            await pluginRegistry.load()
            LinuxPerfLog.mark("plugins-loaded")
        }
        .task {
            guard !isLifecycleReady else { return }
            do {
                try await PlayhouseStore.prepareLifecycle(
                    container: modelContext.container,
                    dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
                )
                await BoardSidebarLaunch.prepare(registry: pluginRegistry, usage: agentUsageModel)
                conversationRuntime.start()
                cpuUsageModel.start()
                updates.start()
                isLifecycleReady = true
                LinuxPerfLog.mark("lifecycle-ready")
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

/// The window's title bar, where macOS has its window title bar and menu bar: the window's title,
/// then the Debug menu in a debug build, the Plugins menu and Settings, then the desktop's window
/// buttons (`PHGtkWindowTitleBar`). It is as tall as a macOS title bar, so the board's header
/// starts where it does on macOS.
private struct LinuxWindowTitleBar: PHView {
    let open: (LinuxAppPage) -> Void
    @PHEnvironment(PluginRegistry.self) private var pluginRegistry
    #if DEBUG
    @PHAppStorage(AtomHighlight.defaultsKey) private var highlightNativeAtoms = false
    #endif

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, fill: "window", material: "bar"), common: AtomCommon(testID: "window-title-bar", fillWidth: true)) {
            PHGtkWindowTitleBar {
                AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(height: 31, fillWidth: true, paddingX: 12)) {
                    AtomText(props: TextProps(text: PlayhouseAppIdentity.windowTitle(), size: 13, weight: "bold", lineLimit: 1),
                             common: AtomCommon(testID: "window-title"))
                    AtomSpacer()
                    #if DEBUG
                    AtomMenu(
                        props: MenuProps(text: "Debug", items: [[
                            .init(id: "highlight", title: "Highlight Native Atoms", testID: "debug-highlight-native-atoms", checked: highlightNativeAtoms),
                        ]]),
                        common: AtomCommon(testID: "debug-menu", label: "Debug"),
                        onMenu: { if $0 == "highlight" { highlightNativeAtoms.toggle() } }
                    )
                    #endif
                    LinuxPluginsMenu(registry: pluginRegistry, openCatalog: { open(.pluginCatalog) })
                    AtomButton(
                        props: ButtonProps(style: "borderless", shortcut: "cmd+,"),
                        common: AtomCommon(testID: "open-workspace-settings", label: "Settings", help: "Open Settings"),
                        action: { open(.settings) }
                    ) {
                        AtomLabel(props: LabelProps(text: "Settings", icon: PHIcon.gearshape.name, size: 12))
                    }
                }
            }
            AtomDivider()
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
