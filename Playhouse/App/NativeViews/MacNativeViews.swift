import PlayhouseAtoms
import PlayhouseCore
import PlayhouseViews
import PlayhouseUI
import SwiftUI

/// The native views on macOS: AppKit text views (`MacTextNativeViews`), SwiftTerm's terminal,
/// Monaco in a web view, and the updater's Settings section. Installed as `NativeViews.factory` at launch.
@MainActor
struct MacNativeViews: MacTextNativeViews {
    func makeTerminalSession() -> any NativeTerminalSession {
        TaskTerminalSession()
    }

    func terminalPanel(_ panel: PHNativeTerminalPanel) -> AnyView {
        guard let session = panel.session as? TaskTerminalSession else { return AnyView(EmptyView()) }
        let workspaceManager = panel.workspaceManager
        return AnyView(TaskTerminalPanel(
            session: session,
            onRestart: { session.restart(workspaceManager: workspaceManager) },
            onRestartPane: { session.restart($0, workspaceManager: workspaceManager) },
            onClose: panel.onClose
        ))
    }

    func diffEditor(_ editor: PHNativeDiffEditor) -> AnyView {
        AnyView(MonacoDiffEditor(
            diff: editor.diff, theme: editor.theme, isReady: editor.$isReady, loadError: editor.$loadError,
            diffChangeCount: editor.$diffChangeCount, presentation: editor.$presentation
        ))
    }

    func resetDiffEditor() {
        MonacoDiffWebViewHost.shared.reset()
    }

    func settingsSection() -> AnyView {
        AnyView(UpdateSettingsSection())
    }
}

extension TaskTerminalSession: NativeTerminalSession {}
