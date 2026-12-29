import Foundation

extension LinuxUIFixture {
    // case-contract: test_turn_events_stream_to_a_watcher_that_did_not_send | `conversation watch` (conversation.events.subscribe) on a task with no running turn returns at once with watched=false, and fails for an unknown task. While a turn another caller sent is running, a watcher receives a `watching` event, the turn's live text deltas and its final `completed` history, while the sender still gets its own stream; the window streams such a turn the same way. The early watcher receives the completed first block as progress before the next reply starts, and the window shows those replies separately. A further delta grows that same live reply in place, both to the watcher and in the window, which shows it as one message and never twice, even after the turn's later text arrives. If the task folder disappears, trying to send the same prompt again leaves the original transcript intact and restores the repeated prompt to the durable draft and open composer.
    func test_turn_events_stream_to_a_watcher_that_did_not_send() throws {
        try launchApp()
        guard let executable = ProcessInfo.processInfo.environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] else {
            throw LinuxUITestFailure(message: "Missing the Claude reattach fixture")
        }
        let root = URL(fileURLWithPath: workspace).deletingLastPathComponent()
        try cli(["settings", "set-parent", root.path])
        let taskFolder = root.appendingPathComponent("Watched turn folder", isDirectory: true)
        try FileManager.default.createDirectory(at: taskFolder, withIntermediateDirectories: false)
        let task = try cli(["task", "create", "--title", "Watched turn", "--prompt", "Fixture task description.",
                            "--root", taskFolder.path, "--provider", "claude"])
        guard let rawID = task["id"] as? String, let id = UUID(uuidString: rawID)?.uuidString else {
            throw LinuxUITestFailure(message: "Missing watched task ID")
        }
        // The creation prompt is the composer's unsent draft, and while the composer holds a draft
        // Send takes Stop's place; the watched turn is shown with an empty composer (the macOS
        // case clears it the same way).
        try cli(["task", "draft", id, "--text", ""])
        try assert(try cli(["conversation", "watch", id])["watched"] as? Bool == false, "An idle watch returns immediately")
        let missing = try cliEnvelope(["conversation", "watch", UUID().uuidString], status: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "An unknown task cannot be watched")
        try click(waitFor("task-card-\(id)"))
        _ = try waitFor("message-composer")
        let prompt = "Stream to a watcher."
        let sender = Process()
        sender.executableURL = URL(fileURLWithPath: cliPath)
        sender.arguments = ["conversation", "send", id, "--message", prompt]
        let senderLog = artifacts.appendingPathComponent("sender.jsonl")
        try Data().write(to: senderLog)
        let output = try FileHandle(forWritingTo: senderLog)
        defer { try? output.close() }
        sender.standardOutput = output
        let release = URL(fileURLWithPath: executable + ".reattach-release")
        try sender.run()
        defer {
            if sender.isRunning { try? Data().write(to: release) }
        }

        _ = try waitFor("pause-response-button")
        let live = try cli(["conversation", "history", id])
        let promptMessage = try watchedMessage(in: live, text: prompt)
        _ = try waitFor("user-message-\(promptMessage)", matching: { ($0.text ?? $0.name).contains(prompt) })
        try Data().write(to: URL(fileURLWithPath: executable + ".reattach-live"))
        let liveText = try waitFor("assistant-message-*", containing: "Live before release.")
        _ = try waitFor("pause-response-button")
        try assert(liveText.bounds[3] > 0, "Live text is visible before the source turn completes")
        // A second delta grows the same reply in place rather than adding another message.
        try Data().write(to: URL(fileURLWithPath: executable + ".reattach-live-more"))
        let grownText = try waitFor("assistant-message-*", containing: "Live before release. Still streaming.")
        try assert(grownText.id == liveText.id, "The live reply grows in the same message")
        _ = try waitFor("pause-response-button")
        try assert(try queryAll("assistant-message-*", containing: "Live before release.").count == 1,
                   "The growing reply stays one message")
        try attach("watched-turn-running")
        try attach("watched-live-reply", elementID: grownText.id)
        try Data().write(to: release)
        try waitForTurnToSettle()
        sender.waitUntilExit()
        try assert(sender.terminationStatus == 0, "The independent CLI sender completed")
        let stream = try String(contentsOf: senderLog, encoding: .utf8).split(separator: "\n").map {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] ?? [:]
        }
        let senderText = stream.filter { $0["type"] as? String == "text_delta" }
            .compactMap { ($0["payload"] as? [String: Any])?["text"] as? String }.joined()
        try assert(senderText.contains("After restart."), "The independent sender received its live deltas")
        try assert(stream.last?["ok"] as? Bool == true, "The independent sender received a successful conclusion")
        let final = try cli(["conversation", "history", id])
        let reply = try watchedMessage(in: final, text: "After restart.")
        _ = try waitFor("assistant-message-\(reply)", matching: { ($0.text ?? $0.name).contains("After restart.") })
        try assert(try queryAll("assistant-message-*", containing: "Live before release.").count <= 1,
                   "The live reply is not duplicated when the turn's later text arrives")
        try attach("watched-turn-finished")
        try attach("watched-reply", elementID: "assistant-message-\(reply)")

        try FileManager.default.removeItem(at: taskFolder)
        try sendTranscriptPrompt(prompt)
        _ = try waitFor("codex-chat-error", timeout: .seconds(15))
        _ = try waitFor("message-composer", matching: { $0.text == prompt })
        let retained = try cli(["task", "get", id])
        try assert(retained["hasUnsentDraft"] as? Bool == true && retained["savedPrompt"] as? String == prompt,
                   "A rejected repeat submission preserves its draft")
        let unchanged = try cli(["conversation", "history", id])
        let priorMessages = try JSONSerialization.data(withJSONObject: final["messages"] ?? [], options: .sortedKeys)
        let savedMessages = try JSONSerialization.data(withJSONObject: unchanged["messages"] ?? [], options: .sortedKeys)
        try assert(priorMessages == savedMessages, "The rejected repeat did not alter the transcript")
        try attach("repeated-prompt-restored")
        try attach("repeated-prompt-composer", elementID: "message-composer")
    }

    private func watchedMessage(in history: [String: Any], text: String) throws -> String {
        let matches = (history["messages"] as? [[String: Any]] ?? []).filter { $0["text"] as? String == text }
        guard matches.count == 1, let id = matches[0]["id"] as? String else {
            throw LinuxUITestFailure(message: "Expected exactly one saved message with text: \(text)")
        }
        return id
    }
}

extension LinuxUIFixture {
    static let casesWatchedTurn: [String: LinuxUICase] = [
        "test_turn_events_stream_to_a_watcher_that_did_not_send": { try $0.test_turn_events_stream_to_a_watcher_that_did_not_send() },
    ]
}
