import AppKit
import Foundation
import SwiftUI
import PlayhouseCore
import PlayhouseViews
import PlayhouseAtoms
import PlayhouseUI

/// Imports a conversation that Claude Code or Codex recorded in another client
/// (VS Code, a terminal) into a new Playhouse task, so the same conversation can
/// be compared side by side.
///
/// Nothing here renders or stores rows of its own:
/// - Codex: Playhouse already shows a Codex task by loading its native thread
///   through the Codex app-server (`thread/resume`). The import links the new
///   task to the rollout's thread ID, and the existing history path does the rest.
/// - Claude: the session file is replayed through `ClaudeSessionRunner`'s live
///   stream-json handler, with its callbacks wired to the same transcript
///   recording `ConversationManager` uses for a live turn. Only where the on-disk
///   format differs from the live stream is a line adapted (see
///   `ClaudeSessionFileAdapter`); lines with no live equivalent are skipped.
///
/// Both imports link the task to the original session, so a follow-up message
/// resumes it.
struct DebugConversationImportMenu: View {
    let modelContainer: PlayhouseModelContainer

    var body: some View {
        PHButton("Import Conversation…", diagnostic: .init(control: "debug-import-conversation")) {
            Task { @MainActor in await DebugConversationImporter.pickAndImport(container: modelContainer) }
        }
        .help("Import a Claude Code or Codex conversation into a new task")
    }
}

extension DebugConversationImporter {
    static func pickAndImport(container: PlayhouseModelContainer) async {
        let panel = NSOpenPanel()
        panel.title = "Import a Claude Code or Codex conversation"
        panel.message = "Pick a Claude session (~/.claude/projects/…/<session>.jsonl) or a Codex rollout (~/.codex/sessions/…/*.jsonl)."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects", isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let summary = try await importConversation(at: url, container: container)
            alert("Conversation imported", summary)
        } catch {
            alert("Couldn't import the conversation", error.localizedDescription)
        }
    }

    private static func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
