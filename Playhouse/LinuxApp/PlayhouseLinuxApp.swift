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
    private let container: PlayhouseModelContainer
    private let updates: LinuxUpdateController
    @State private var conversationRuntime = ConversationRuntimeModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var cpuUsageModel = TaskCPUUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var agentUsageModel = AgentUsageModel(client: DaemonClient(configuration: .fromEnvironment()))
    @State private var pluginRegistry = PluginRegistry()

    init() {
        Self.ensureMainThreadStack()
        Self.scheduleWidgetDumps()
        // SwiftCrossUI's animated geometry changes can stall part way under GTK, leaving a view
        // at its starting size; until that is fixed, changes land at once.
        Animator.isEnabled = false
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
        do {
            container = try PlayhouseStore.makeContainer(
                dataDirectory: ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"]
            )
        } catch {
            fatalError("Couldn't open the Playhouse task store: \(error.localizedDescription)")
        }
    }

    var body: some Scene {
        WindowGroup(windowTitle) {
            LinuxMainWindow(updates: updates)
                .modelContainer(container)
                .environment(conversationRuntime)
                .environment(cpuUsageModel)
                .environment(agentUsageModel)
                .environment(pluginRegistry)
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

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, align: "leading"), common: AtomCommon(fillWidth: true, fillHeight: true)) {
            LinuxUpdateStatusBar(updates: updates)
            if isLifecycleReady {
                KanbanBoardView()
            } else if let lifecycleError {
                AtomText(props: TextProps(text: "Couldn't prepare Playhouse: \(lifecycleError)", color: "red", wrap: true),
                         common: AtomCommon(padding: 24))
            } else {
                AtomSpinner(props: SpinnerProps(size: "regular"), common: AtomCommon(fillWidth: true, fillHeight: true))
            }
        }
        .preferredColorScheme(appearance == "light" ? .light : .dark)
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
