import CGtkPlayhouse
import CVtePlayhouse
import Foundation
import Gtk
import GtkBackend
import Observation
import PlayhouseAtoms
import PlayhouseCore
import PlayhouseUI
import PlayhouseViews
@_spi(Backends) import SwiftCrossUI

/// One task's shells on Linux: one VTE terminal per created repository worktree, as
/// `TaskTerminalSession` keeps one SwiftTerm view per worktree on macOS. The session outlives
/// the panel: hiding the panel keeps the shells and their scrollback, and only closing the
/// task's conversation (or restarting after an exit) ends them.
@MainActor
@Observable
final class LinuxTerminalSession: NativeTerminalSession {
    private(set) var panes: [LinuxTerminalPane] = []
    private(set) var launchError: String?
    private(set) var taskID: UUID?

    /// Starts the shells the first time the panel opens for this task. Later calls reuse running
    /// shells, open a pane for a worktree created since, and close the pane of a worktree the
    /// task no longer has.
    func startIfNeeded(taskID: UUID, workspaceManager: WorkspaceManager) {
        if self.taskID != taskID { terminate() }
        self.taskID = taskID
        do {
            let launch = try workspaceManager.terminalLaunch(for: taskID)
            launchError = nil
            sync(launch)
        } catch {
            // Shells already running stay open, and a pane left without one closes; the error
            // replaces the panes only once none runs.
            guard !panes.contains(where: \.isRunning) else {
                panes.removeAll { !$0.hasTerminal }
                return
            }
            terminate()
            launchError = error.localizedDescription
        }
    }

    private func sync(_ launch: TaskTerminalLaunch) {
        let existing = panes
        for pane in existing where !launch.panes.contains(where: { $0.directory == pane.directory }) {
            pane.terminate()
        }
        panes = launch.panes.map { spec in
            let pane = existing.first { $0.directory == spec.directory } ?? LinuxTerminalPane(spec, taskID: launch.taskID)
            if !pane.hasTerminal { pane.start(launch) }
            return pane
        }
    }

    /// Starts every pane again from a fresh launch, as Try Again after a launch error does.
    func restart(workspaceManager: WorkspaceManager) {
        guard let taskID else { return }
        terminate()
        startIfNeeded(taskID: taskID, workspaceManager: workspaceManager)
    }

    /// Starts a new shell in one pane's worktree, leaving the other panes' shells running.
    func restart(_ pane: LinuxTerminalPane, workspaceManager: WorkspaceManager) {
        guard let taskID else { return }
        pane.terminate()
        startIfNeeded(taskID: taskID, workspaceManager: workspaceManager)
    }

    func terminate() {
        panes.forEach { $0.terminate() }
        panes = []
    }
}

/// What a pending spawn reports back to: its pane, and which of the pane's shells it started.
@MainActor
private final class LinuxTerminalSpawn {
    let pane: LinuxTerminalPane
    let generation: Int

    init(pane: LinuxTerminalPane, generation: Int) {
        self.pane = pane
        self.generation = generation
    }
}

/// One shell in the terminal panel, running in one repository worktree.
@MainActor
@Observable
final class LinuxTerminalPane: Identifiable {
    let repositoryPath: String
    let name: String
    /// The worktree the shell starts in, which identifies the pane across launches.
    let directory: String
    let taskID: UUID
    private(set) var exitStatus: String?
    private(set) var currentDirectory: String?
    /// Bumped each time a new shell starts, so the panel reattaches its terminal widget.
    private(set) var generation = 0
    @ObservationIgnored private(set) var terminal: UnsafeMutablePointer<GtkWidget>?
    @ObservationIgnored private var processID: Int32 = 0
    @ObservationIgnored private var handlers: [gulong] = []
    @ObservationIgnored private var textRefreshPending = false
    @ObservationIgnored private var context: Unmanaged<LinuxTerminalPane>?

    nonisolated var id: String { directory }
    var hasTerminal: Bool { terminal != nil }
    var isRunning: Bool { terminal != nil && processID > 0 && exitStatus == nil }

    init(_ spec: TaskTerminalLaunch.Pane, taskID: UUID) {
        repositoryPath = spec.repositoryPath
        name = spec.name
        directory = spec.directory
        self.taskID = taskID
    }

    fileprivate func start(_ launch: TaskTerminalLaunch) {
        guard let terminal = playhouse_vte_new() else { return }
        self.terminal = terminal
        playhouse_vte_set_font(terminal, "Monospace 12")
        playhouse_gtk_accessibility(UnsafeMutableRawPointer(terminal), "task-terminal-view", "Terminal", "", nil)
        let context = Unmanaged.passRetained(self)
        self.context = context
        handlers.append(playhouse_vte_connect_exited(terminal, context.toOpaque()) { context, exited, code in
            MainActor.assumeIsolated {
                Unmanaged<LinuxTerminalPane>.fromOpaque(context!).takeUnretainedValue().processExited(code: exited != 0 ? code : nil)
            }
        })
        handlers.append(playhouse_vte_connect_contents_changed(terminal, context.toOpaque()) { context in
            MainActor.assumeIsolated {
                Unmanaged<LinuxTerminalPane>.fromOpaque(context!).takeUnretainedValue().contentsChanged()
            }
        })
        var environment = ProcessInfo.processInfo.environment
        environment.merge(launch.environment) { _, playhouse in playhouse }
        exitStatus = nil
        currentDirectory = directory
        generation += 1
        // VTE reports the spawn even after the terminal is gone (cancelled), so the callback holds
        // its own reference, and the generation tells a stale spawn from the current one.
        let spawn = Unmanaged.passRetained(LinuxTerminalSpawn(pane: self, generation: generation)).toOpaque()
        withCStringArray([launch.shell] + launch.arguments) { argv in
            withCStringArray(environment.map { "\($0.key)=\($0.value)" }) { envv in
                playhouse_vte_spawn(terminal, directory, argv, envv, spawn) { context, pid, error in
                    MainActor.assumeIsolated {
                        let spawn = Unmanaged<LinuxTerminalSpawn>.fromOpaque(context!).takeRetainedValue()
                        spawn.pane.spawned(pid: pid, error: error.map { String(cString: $0) }, generation: spawn.generation)
                    }
                }
            }
        }
        PlayhouseDiagnostics.record("terminal.session.started", fields: [
            "taskID": taskID.uuidString,
            "directory": directory,
            "shell": launch.shell,
        ])
    }

    fileprivate func spawned(pid: Int32, error: String?, generation: Int) {
        guard terminal != nil, generation == self.generation else { return }
        if let error {
            exitStatus = "Shell couldn't start: \(error)"
            return
        }
        processID = pid
    }

    fileprivate func terminate() {
        if isRunning { POSIX.kill(processID, SIGHUP) }
        if let terminal {
            handlers.forEach { playhouse_vte_disconnect(terminal, $0) }
            playhouse_vte_release(terminal)
        }
        handlers = []
        terminal = nil
        processID = 0
        currentDirectory = nil
        context?.release()
        context = nil
    }

    private func processExited(code: Int32?) {
        guard terminal != nil else { return }
        exitStatus = code.map { "Shell exited with status \($0)." } ?? "Shell exited."
        processID = 0
        PlayhouseDiagnostics.record("terminal.session.exited", fields: [
            "taskID": taskID.uuidString,
            "directory": directory,
            "exitCode": code.map(String.init) ?? "unknown",
        ])
    }

    /// The terminal reads as a text area whose description is its scrollback and screen text,
    /// as the macOS terminal view reports that text as its accessibility value. A burst of
    /// output refreshes it once.
    private func contentsChanged() {
        guard !textRefreshPending else { return }
        textRefreshPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            self.textRefreshPending = false
            guard let terminal = self.terminal, let text = playhouse_vte_text(terminal) else { return }
            defer { g_free(text) }
            let value = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
            playhouse_gtk_accessibility(UnsafeMutableRawPointer(terminal), "task-terminal-view", "Terminal", value, nil)
        }
    }
}

/// Calls `body` with a NULL-terminated C array of `strings`.
private func withCStringArray<Result>(_ strings: [String], _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Result) -> Result {
    var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    pointers.append(nil)
    defer { pointers.forEach { free($0) } }
    return pointers.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
}

/// The terminal panel that slides in from the right edge of a task's conversation, as
/// `TaskTerminalPanel` on macOS. A task with several repository worktrees shows one shell per
/// worktree, stacked top to bottom.
struct LinuxTaskTerminalPanel: PHView {
    var session: LinuxTerminalSession
    let onRestart: () -> Void
    let onRestartPane: (LinuxTerminalPane) -> Void
    let onClose: () -> Void

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, group: true, material: "ultraThin"), common: AtomCommon(testID: "task-terminal-panel", fillWidth: true, fillHeight: true)) {
            AtomStack(props: StackProps(axis: "h", spacing: 8), common: AtomCommon(paddingX: 14, paddingTop: 16, paddingBottom: 10)) {
                AtomIcon(props: IconProps(name: PHIcon.terminal.name, size: 11, weight: "semibold", color: "secondary"))
                AtomText(props: TextProps(text: "Terminal", size: 13, weight: "semibold"), common: AtomCommon(testID: "task-terminal-title"))
                if session.panes.count == 1, let pane = session.panes.first {
                    LinuxTerminalPaneDirectory(pane: pane)
                }
                AtomSpacer(props: SpacerProps(minLength: 0))
                AtomButton(
                    common: AtomCommon(testID: "close-terminal-button", label: "Hide terminal", help: "Hide the terminal", width: 24, height: 24),
                    action: onClose
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.xmark.name, size: 11, weight: "medium"))
                }
            }

            AtomStack(props: StackProps(fill: "primary", fillOpacity: 0.07), common: AtomCommon(height: 1, fillWidth: true)) {
                PHEmptyView()
            }

            if let launchError = session.launchError {
                AtomStack(
                    props: StackProps(spacing: 8, group: true),
                    common: AtomCommon(testID: "task-terminal-error", fillWidth: true, fillHeight: true, frameAlign: "center", paddingX: 16, paddingY: 16)
                ) {
                    AtomIcon(props: IconProps(name: PHIcon.exclamationmarkTriangleFill.name, size: 18, color: "orange"))
                    AtomText(props: TextProps(text: "Couldn't open a terminal", size: 12, weight: "medium"))
                    AtomText(props: TextProps(text: launchError, size: 11, color: "secondary", wrap: true, align: "center"), common: AtomCommon(testID: "task-terminal-error-message"))
                    AtomButton(
                        props: ButtonProps(style: "automatic", controlSize: "small"),
                        common: AtomCommon(testID: "retry-terminal-button", help: "Try opening the terminal again"),
                        action: onRestart
                    ) {
                        AtomText(props: TextProps(text: "Try Again"))
                    }
                }
            } else if session.panes.count == 1, let pane = session.panes.first {
                LinuxTerminalPaneView(pane: pane, showsHeader: false, focusesOnAttach: true) { onRestartPane(pane) }
            } else if !session.panes.isEmpty {
                AtomStack(props: StackProps(spacing: 0, group: true), common: AtomCommon(testID: "task-terminal-split", fillWidth: true, fillHeight: true)) {
                    PHForEach(session.panes, id: \.id) { pane in
                        LinuxTerminalPaneView(pane: pane, showsHeader: true, focusesOnAttach: pane === session.panes.first) {
                            onRestartPane(pane)
                        }
                    }
                }
            }
        }
    }
}

/// A pane's current folder, abbreviated against the home folder.
private struct LinuxTerminalPaneDirectory: PHView {
    var pane: LinuxTerminalPane

    var body: some PHView {
        if let directory = pane.currentDirectory {
            AtomText(
                props: TextProps(text: Self.abbreviated(directory), size: 11, color: "secondary", lineLimit: 1, truncation: "head"),
                common: AtomCommon(testID: "task-terminal-directory", help: directory)
            )
        }
    }

    /// GTK's text atom doesn't truncate, so the folder keeps only its last characters itself:
    /// its natural width would otherwise widen the panel past the width the user set.
    private static let shownCharacters = 26

    private static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let shown = path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        return shown.count > shownCharacters ? "…" + shown.suffix(shownCharacters - 1) : shown
    }
}

/// One worktree's shell; in a split it carries a header naming its repository.
private struct LinuxTerminalPaneView: PHView {
    var pane: LinuxTerminalPane
    let showsHeader: Bool
    let focusesOnAttach: Bool
    let onRestart: () -> Void

    var body: some PHView {
        AtomStack(props: StackProps(spacing: 0, group: true),
                  common: AtomCommon(testID: "task-terminal-pane", label: pane.name, minHeight: Double(TerminalPanelLayout.minimumPaneHeight), fillWidth: true, fillHeight: true)) {
            if showsHeader {
                AtomStack(props: StackProps(axis: "h", spacing: 6, fill: "primary", fillOpacity: 0.04), common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 5)) {
                    AtomIcon(props: IconProps(name: PHIcon.folder.name, size: 10, weight: "medium", color: "secondary"))
                    AtomText(props: TextProps(text: pane.name, size: 11, weight: "semibold", lineLimit: 1), common: AtomCommon(testID: "task-terminal-pane-name"))
                    LinuxTerminalPaneDirectory(pane: pane)
                    AtomSpacer(props: SpacerProps(minLength: 0))
                }
            }
            if pane.hasTerminal {
                // The terminal itself stays native, framed by a Stack; an exited shell's bar sits below it.
                // The inset around the grid is padding, so it stays inside the pane's frame.
                AtomStack(common: AtomCommon(fillWidth: true, fillHeight: true, frameAlign: "center", paddingTop: 4, paddingLeading: 6)) {
                    LinuxTerminalHost(pane: pane, generation: pane.generation, focusesOnAttach: focusesOnAttach)
                }
                if let exitStatus = pane.exitStatus {
                    AtomStack(props: StackProps(axis: "h", spacing: 10, material: "regular"), common: AtomCommon(fillWidth: true, paddingX: 12, paddingY: 8)) {
                        AtomText(props: TextProps(text: exitStatus, size: 11, weight: "medium"), common: AtomCommon(testID: "task-terminal-exit-status"))
                        AtomSpacer(props: SpacerProps(minLength: 0))
                        AtomButton(
                            props: ButtonProps(style: "automatic", controlSize: "small"),
                            common: AtomCommon(testID: "restart-terminal-button", help: "Start a new shell in this worktree"),
                            action: onRestart
                        ) {
                            AtomText(props: TextProps(text: "Restart"))
                        }
                    }
                }
            }
        }
    }
}

/// The look of macOS Terminal's built-in Clear Dark and Clear Light profiles, as `TerminalTheme`
/// on macOS: soft, desaturated ANSI colors, following the app's appearance between the two. Dark
/// uses a solid black background; light keeps Clear Light's translucent white.
struct LinuxTerminalTheme: Equatable {
    let foreground: UInt32
    let background: UInt32
    let backgroundOpacity: Double
    let cursor: UInt32
    let selection: UInt32
    let ansi: [UInt32]

    static func terminalClear(dark: Bool) -> LinuxTerminalTheme {
        dark
            ? LinuxTerminalTheme(
                foreground: 0xE6E6E6, background: 0x000000, backgroundOpacity: 1, cursor: 0xE6E6E6, selection: 0x334E5E,
                ansi: [
                    0x35424C, 0xB45648, 0x6CAA71, 0xC4AC62, 0x6D96B4, 0xBD7BCD, 0x7CCBCD, 0xDEE5EB,
                    0x465C6D, 0xDF6C5A, 0x79BE7E, 0xE5C872, 0x67B5ED, 0xD389E5, 0x84DDE0, 0xE5EFF5,
                ]
            )
            : LinuxTerminalTheme(
                foreground: 0x3A4851, background: 0xFFFFFF, backgroundOpacity: 0.93, cursor: 0x919191, selection: 0xE5ECF1,
                ansi: [
                    0x2D3840, 0xB45648, 0x6CAA71, 0xC4AC62, 0x5685A8, 0xAD64BE, 0x69C6C9, 0xC1C8CC,
                    0x506573, 0xDF6C5A, 0x79BE7E, 0xE5C872, 0x49A2E1, 0xD389E5, 0x77E1E5, 0xD8E1E7,
                ]
            )
    }

    func apply(to terminal: UnsafeMutablePointer<GtkWidget>) {
        ansi.map { UInt32($0) }.withUnsafeBufferPointer { palette in
            playhouse_vte_set_theme(terminal, foreground, background, backgroundOpacity, cursor, selection, palette.baseAddress)
        }
    }
}

/// Hosts a pane's long-lived terminal widget, so hiding and reshowing the panel reattaches the
/// same shell instead of starting a new one.
private struct LinuxTerminalHost: GtkWidgetRepresentable {
    let pane: LinuxTerminalPane
    /// Changes when the pane starts a new shell, so the new terminal widget is attached.
    let generation: Int
    /// Opening the panel focuses one shell: the only one, or the split's first.
    let focusesOnAttach: Bool

    func makeCoordinator() -> LinuxTerminalHostCoordinator { LinuxTerminalHostCoordinator() }

    func makeGtkWidget(context: Context) -> Gtk.Widget {
        let box = Gtk.Widget(gtk_box_new(GTK_ORIENTATION_VERTICAL, 0))
        gtk_widget_set_hexpand(box.widgetPointer, 1)
        gtk_widget_set_vexpand(box.widgetPointer, 1)
        return box
    }

    func updateGtkWidget(_ widget: Gtk.Widget, context: Context) {
        guard let terminal = pane.terminal else { return }
        let attached = context.coordinator.terminal == terminal && gtk_widget_get_parent(terminal) == widget.widgetPointer
        if !attached {
            playhouse_vte_attach(terminal, widget.widgetPointer)
            context.coordinator.terminal = terminal
            context.coordinator.theme = nil
            if focusesOnAttach {
                Task { @MainActor in gtk_widget_grab_focus(terminal) }
            }
        }
        let theme = LinuxTerminalTheme.terminalClear(dark: context.environment.colorScheme == .dark)
        if context.coordinator.theme != theme {
            theme.apply(to: terminal)
            context.coordinator.theme = theme
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, gtkWidget: Gtk.Widget, context: Context) -> ViewSize {
        func finite(_ value: Double?, _ fallback: Double) -> Double { value.flatMap { $0.isFinite ? $0 : nil } ?? fallback }
        return ViewSize(finite(proposal.width, 460), finite(proposal.height, 320))
    }
}

@MainActor
private final class LinuxTerminalHostCoordinator {
    var terminal: UnsafeMutablePointer<GtkWidget>?
    var theme: LinuxTerminalTheme?
}
