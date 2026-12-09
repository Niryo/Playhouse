import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Linux versions of the macOS standalone-chat restart helpers (PlayhouseUITestSupport03) the
/// Cases12 ports use.
extension LinuxUIFixture {
    /// Every JSON value a fixture log holds, one per line, as the macOS `jsonLines` (which also
    /// returns lines that are JSON strings, unlike the Linux `jsonLines`).
    func jsonValues(_ path: String) -> [Any] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed])
        }
    }

    /// Opens the standalone chat on the reattach fixture with its own daemon, as the macOS
    /// `launchRestartFixtureChat`.
    func launchRestartFixtureChat(provider: String = "claude") throws -> (executable: String, environment: [String: String], chatID: String) {
        let executable = fixture.root.appendingPathComponent("\(provider)-fixture-reattach").path
        if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment()
        // Set up through the runner's service, as the other restart cases do: the private
        // service's daemon starts with the window that uses it.
        _ = try cli(["settings", "set-default-provider", provider])
        _ = try cli(["settings", "clear-parent"])
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat id")
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        return (executable, environment, chatID)
    }

    func restartChatStatus(_ environment: [String: String]) -> [String: Any]? {
        try? cli(["chat", "status"], extraEnvironment: environment)
    }

    func restartChatPageTexts(_ pageID: String, environment: [String: String]) -> [String] {
        let page = try? cli(["chat", "page", "read", pageID], extraEnvironment: environment)
        return (page?["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    /// Makes the held chat turn run close-turn (opening `newTitle`'s page when given) and waits for it.
    func closeHeldChatTurn(_ executable: String, newTitle: String? = nil) throws {
        let output = executable + ".reattach-close-turn-output"
        let before = jsonValues(output).count
        FileManager.default.createFile(atPath: executable + ".reattach-close-turn", contents: Data((newTitle ?? "").utf8))
        try waitUntil(timeout: .seconds(20), "The held chat turn runs close-turn.") { self.jsonValues(output).count > before }
        let result = jsonValues(output).last as? [String: Any]
        try assert(result?["returncode"] as? Int == 0, "close-turn succeeds: \(String(describing: result))")
    }

    /// Sends `text`, lets the fixture close and finish the turn, waits for it to end and
    /// returns the prompt the provider received, as the macOS `sendFiledRestartChatTurn`.
    func sendFiledRestartChatTurn(_ executable: String, _ text: String, newTitle: String? = nil, environment: [String: String]) throws -> String {
        try startRestartChatTurn(executable, text)
        let ready = (try? String(contentsOfFile: executable + ".reattach-ready", encoding: .utf8)) ?? ""
        // Claude's ready file holds the prompt itself, Codex's a JSON record with it.
        let received = ((try? JSONSerialization.jsonObject(with: Data(ready.utf8))) as? [String: Any])?["text"] as? String ?? ready
        try closeHeldChatTurn(executable, newTitle: newTitle)
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(30), "The chat turn finishes.") {
            let runtime = try? self.cli(["conversation", "runtime"], extraEnvironment: environment)
            return runtime != nil && (runtime?["activeThreadIDs"] as? [String] ?? []).isEmpty
                && self.agentManifest(kind: "claude", service: environment) == nil
        }
        return received
    }

    /// The chat transcript's page separators titled `title`, top to bottom.
    func chatPageSeparators(_ title: String) -> [AccessibleElement] {
        ((try? queryAll("chat-page-separator")) ?? [])
            .filter { $0.label == title || $0.value == title || $0.name == title }
            .sorted { $0.top < $1.top }
    }

    /// Whether a transcript message containing `text` shows below the last separator titled `title`.
    func chatTranscriptShows(_ text: String, belowPage title: String) -> Bool {
        guard let separator = chatPageSeparators(title).last else { return false }
        return ((try? transcriptBubbles(containing: text)) ?? []).contains { $0.top > separator.top }
    }

    /// Clears a page's filed messages and close-turn record, as an earlier build left an
    /// answered turn unfiled, as the macOS `unfileChatPageForLegacyState`.
    func unfileChatPageForLegacyState(_ pageID: String) throws {
        let script = """
            import sqlite3, sys
            db = sqlite3.connect(sys.argv[1])
            page = sys.argv[2]
            db.execute("DELETE FROM chat_messages WHERE page_id = ?", (page,))
            db.execute("UPDATE chat_pages SET message_count = 0 WHERE id = ?", (page,))
            db.execute("DELETE FROM chat_turn_signals WHERE page_id = ?", (page,))
            db.commit()
            """
        _ = try command("/usr/bin/python3", ["-c", script, dataDirectory.appendingPathComponent("StandaloneChat-v1.sqlite").path, pageID])
    }

    /// How many times the transcript shows `text` as an agent message: as an answer, or as a
    /// progress message inside the turn's work.
    func shownAgentTexts(_ text: String) throws -> Int {
        try openCodeShownAnswers(text) + shownProgressMessages(text).count
    }

    /// The progress messages showing `text`, by message: its prose and each of its Markdown
    /// blocks (`…-paragraph-0`, …) carry the text, and all count as one message.
    func shownProgressMessages(_ text: String) throws -> Set<String> {
        Set(try queryAll("codex-progress-message-*", containing: text).compactMap { element -> String? in
            guard element.label == text || element.value == text || element.name == text, let id = element.id else { return nil }
            let cut = ["-prose-", "-paragraph-", "-heading-", "-list-item-", "-ordered-list-item-", "-quote-"]
                .compactMap { id.range(of: $0)?.lowerBound }.min()
            return cut.map { String(id[..<$0]) } ?? id
        })
    }

    /// A stopped reattached turn's send ends without an error once the daemon settles it; the
    /// window keeps Continue rather than going back to Send when it does.
    func assertContinueOutlastsStoppedReattachedTurn(taskID: String, threadKey: String, environment: [String: String]) throws {
        let threadID = (try taskRecord(id: taskID)?[threadKey] as? String) ?? ""
        try waitUntil(timeout: .seconds(15), "The daemon settles the stopped reattached turn as interrupted.") {
            let runtime = try? self.cli(["conversation", "runtime"], extraEnvironment: environment)
            return !(runtime?["activeThreadIDs"] as? [String] ?? [threadID]).contains(threadID)
                && (runtime?["interruptedThreadIDs"] as? [String] ?? []).contains(threadID)
        }
        try assert(try staysFalse(for: 2) {
            try self.query("continue-response-button") == nil || self.query("send-message-button") != nil
        }, "Continue stays, and Send doesn't replace it, once the stopped reattached turn's send ends.")
    }
}
