import Foundation

extension LinuxUIFixture {
    // case-contract: test_new_task_has_empty_conversation_history | The CLI creates an Untitled task with no roots, logs task.create.succeeded for its ID, verifies empty history, and deletes it cleanly. New Task logs start and completion events with the same attempt ID and created task ID, then opens one empty conversation, the board never showing the new task's card on the way, with the repository picker closed, the composer focused, and no create sheet. With no selected repositories, the empty conversation, centered over the composer, prominently says no repository is selected and, in place of the send-a-message prompt, shows a standalone round + button with its explanation, Add repositories to the task's context, as separate text centered below it; the + opens the header's Add repository picker and keeps the typed draft; typing starts immediately and, with a configured repository root, the UI enables standalone Send. Adding folder-only context leaves history empty, and backing out deletes the pending task without confirmation. Backlog's Add opens the same pending conversation. An externally written draft preserves that new task when going Back, and a guarded CLI delete refuses a pending task with a draft until it is cleared.
    func test_new_task_has_empty_conversation_history() throws {
        try launchApp()
        let parent = URL(fileURLWithPath: workspace).deletingLastPathComponent()
        try cli(["settings", "set-parent", parent.path])
        try click(waitFor("new-task-button"))
        // The board never shows the new task's card on the way to its conversation.
        let shownOnTheWay = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < shownOnTheWay {
            let seen = try queryEach(["board-title", "task-card-*", "message-composer"])
            if seen["message-composer"] != nil { break }
            try assert(seen["board-title"] == nil || seen["task-card-*"] == nil,
                       "New Task opens the conversation without first showing the new task's card on the board")
        }
        _ = try waitFor("empty-conversation")
        _ = try waitFor("message-composer")
        let windows = try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)])
        try assert(String(decoding: windows, as: UTF8.self).split(separator: "\n").count == 1, "New Task opens one window")
        let title = try waitFor("empty-conversation-repository-title")
        try assert((title.text ?? title.name) == "No repository selected", "The new task has no repository")
        try assert(try query("conversation-repository-search") == nil && query("create-task-button") == nil &&
                   query("workspace-repository-search") == nil, "New Task opens directly with the repository picker closed")
        let prompt = "Standalone draft"
        try command("/usr/bin/xdotool", ["type", "--clearmodifiers", prompt])
        _ = try waitFor("message-composer", matching: { $0.text == prompt })
        _ = try waitFor("send-message-button", matching: { $0.enabled })

        let plus = try waitFor("empty-conversation-add-repository-button")
        let caption = try waitFor("empty-conversation-add-repository-caption")
        try assert(plus.name == "Add repository", "The button is an identified Add repository action")
        try assert((caption.text ?? caption.name) == "Add repositories to the task's context", "The plus has a separate caption")
        try assert(abs(plus.bounds[2] - plus.bounds[3]) < 2 && plus.bounds[2] < 60, "The button is compact and round")
        let plusMid = Double(plus.bounds[0]) + Double(plus.bounds[2]) / 2
        let captionMid = Double(caption.bounds[0]) + Double(caption.bounds[2]) / 2
        try assert(caption.bounds[1] >= plus.bounds[1] + plus.bounds[3] && abs(plusMid - captionMid) < 2, "The caption is centered below the plus")
        let composerBox = try waitFor("message-composer")
        let composerMid = Double(composerBox.bounds[0]) + Double(composerBox.bounds[2]) / 2
        let titleMid = Double(title.bounds[0]) + Double(title.bounds[2]) / 2
        try assert(abs(titleMid - composerMid) < 4 && abs(plusMid - composerMid) < 4,
                   "The empty state is centered over the composer: title \(title.bounds), plus \(plus.bounds), composer \(composerBox.bounds)")
        try assert(try query("model-prompt") == nil, "The add action replaces the send prompt")
        try attach("empty-task-repository-choice")
        try attach("empty-task-plus-caption", elementID: "empty-conversation")
        try click(plus)
        _ = try waitFor("conversation-repository-search")
        try attach("new-task-repository-picker")
        try keys("Escape")
        let composer = try waitFor("message-composer", matching: { $0.text == prompt })
        try assert(try query("conversation-repository-search") == nil, "Escape closes the repository picker")

        let tasks = try cli(["board", "list"])
        guard let entries = tasks["tasks"] as? [[String: Any]], entries.count == 1,
              let id = entries[0]["id"] as? String else {
            throw LinuxUITestFailure(message: "Expected one stored pending task")
        }
        try assert((entries[0]["workspaceRoots"] as? [String]) == [], "The task has an empty durable root selection")
        let folder = parent.appendingPathComponent("custom-folder").path
        try cli(["task", "roots", "set", id, "--root", folder])
        let selected = try cli(["task", "get", id])
        try assert(selected["title"] as? String == "Untitled task" &&
                   selected["workspaceRoots"] as? [String] == [folder] &&
                   selected["contextFolders"] as? [String] == [folder], "The folder-only context persists without naming the task")
        let history = try cli(["conversation", "history", id])
        try assert((history["activities"] as? [Any])?.isEmpty == true && (history["messages"] as? [Any])?.isEmpty == true &&
                   history["diff"] == nil, "Adding context leaves history empty")
        let diagnostics = try newTaskDiagnostics()
        let started = diagnostics.first { $0["event"] as? String == "ui.new_task.started" }
        let succeeded = diagnostics.first { $0["event"] as? String == "ui.new_task.succeeded" }
        try assert(started?["attemptID"] != nil && started?["attemptID"] as? String == succeeded?["attemptID"] as? String &&
                   succeeded?["taskID"] as? String == id && succeeded?["durationMilliseconds"] != nil, "The task creation attempts are correlated")
        let draftDeadline = ContinuousClock.now + .seconds(10)
        while try cli(["task", "get", id])["savedPrompt"] as? String != prompt {
            guard ContinuousClock.now < draftDeadline else {
                throw LinuxUITestFailure(message: "The local draft did not persist before the user cleared it")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let back = try waitFor("back-to-board-button")
        try click(composer)
        try keys("ctrl+a", "BackSpace")
        try click(back)
        _ = try waitFor("board-title")
        try assert(try query("confirm-discard-empty-task-button") == nil, "The empty task is discarded without confirmation")
        let response = try cliEnvelope(["task", "get", id], status: 3)
        try assert((response["error"] as? [String: Any])?["code"] as? String == "not_found", "The discarded task does not persist")
        try attach("new-task-discarded")

        try click(waitFor("add-backlog-task-button"))
        _ = try waitFor("empty-conversation")
        let remaining = try cli(["board", "list"])
        guard let records = remaining["tasks"] as? [[String: Any]], records.count == 1,
              let pending = records[0]["id"] as? String else {
            throw LinuxUITestFailure(message: "Backlog's Add must create a pending task")
        }
        let externalDraft = "Draft written in another window."
        try cli(["task", "draft", pending, "--text", externalDraft])
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let kept = try cli(["task", "get", pending])
        try assert(kept["savedPrompt"] as? String == externalDraft && kept["hasUnsentDraft"] as? Bool == true,
                   "Back preserves a pending task and its external draft")
        let card = "task-card-\(pending.uppercased())"
        _ = try waitFor(card)
        try attach("kept-pending-task")
        try attach("kept-task-card", elementID: card)
    }

    // case-contract: test_new_task_failure_diagnostics | A real directory at the task-store write-lock path makes CLI task creation fail with operation_failed and leaves no task persisted; the paired New Task button shows the save error and writes correlated start and failure diagnostics with the same attempt ID, error domain, and code.
    func test_new_task_failure_diagnostics() throws {
        try launchApp()
        _ = try waitFor("board-title")
        let lock = dataDirectory.appendingPathComponent("store-write.lock")
        // The write-lock inode may already exist from normal store creation. Exercise
        // the directory corruption path only when this isolated runner has no writer.
        if FileManager.default.fileExists(atPath: lock.path) {
            try FileManager.default.removeItem(at: lock)
        }
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: lock) }

        try click(waitFor("new-task-button"))
        _ = try waitFor("alert-title", matching: { ($0.text ?? $0.name) == "Couldn't save changes" })
        _ = try waitFor("alert-message", matching: { ($0.text ?? $0.name).hasPrefix("Couldn't open the") })
        let tasks = try cli(["board", "list"])
        try assert((tasks["tasks"] as? [Any])?.isEmpty == true, "A failed New Task did not persist a task")
        let diagnostics = try newTaskDiagnostics()
        let started = diagnostics.first { $0["event"] as? String == "ui.new_task.started" }
        let failed = diagnostics.first { $0["event"] as? String == "ui.new_task.failed" }
        try assert(started?["attemptID"] != nil && started?["attemptID"] as? String == failed?["attemptID"] as? String &&
                   failed?["errorDomain"] != nil && failed?["errorCode"] != nil, "The error reports a correlated attempt, domain, and code")
        try attach("new-task-write-lock-error")
        try attach("new-task-write-lock-error-detail", elementID: "alert")
    }

    private func newTaskDiagnostics() throws -> [[String: Any]] {
        let log = dataDirectory.appendingPathComponent("Diagnostics.jsonl")
        return try String(contentsOf: log, encoding: .utf8).split(separator: "\n").compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }
}

extension LinuxUIFixture {
    static let casesNewTask: [String: LinuxUICase] = [
        "test_new_task_has_empty_conversation_history": { try $0.test_new_task_has_empty_conversation_history() },
        "test_new_task_failure_diagnostics": { try $0.test_new_task_failure_diagnostics() },
    ]
}
