import Foundation

extension LinuxUIFixture {
    // case-contract: test_conversation_transcript_reopens_from_local_store | Playhouse stores every conversation turn in its own transcript store, for Codex and Claude alike. After a Codex turn and, following a provider switch, a Claude turn, a fresh daemon serves the same messages, roles, texts, providers and order without asking Codex for its thread history: Codex replies stay labeled Codex with the model that wrote them, Claude replies stay labeled Claude, and a limited read returns only the latest page with the count of earlier messages and keeps the Codex-to-Claude boundary after the last Codex message.
    func test_conversation_transcript_reopens_from_local_store() throws {
        try launchApp()
        let title = "Local transcript UI"
        try cli(["settings", "set-parent", URL(fileURLWithPath: workspace).deletingLastPathComponent().path])
        let task = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.",
                            "--provider", "codex", "--root", workspace])
        guard let rawID = task["id"] as? String, let taskID = UUID(uuidString: rawID) else {
            throw LinuxUITestFailure(message: "The new task must have an ID")
        }
        let id = taskID.uuidString
        let card = "task-card-\(id)"
        try click(waitFor(card))
        try completeCodexFixtureTurn(taskID: taskID, prompt: "Start with Codex.")
        var history = try waitForHistory(id, contains: "Answers received: Blue / fixture-secret.")
        let codexAnswer = try message(in: history, provider: "codex", containing: "Answers received: Blue")
        try waitForTurnToSettle()
        try click(waitFor("conversation-provider-menu", matching: { $0.enabled }))
        try click(waitFor("conversation-provider-claude", matching: { $0.enabled }))
        _ = try waitFor("provider-boundary-claude")
        try sendTranscriptPrompt("Tell me a very short dog story.")
        history = try waitForHistory(id, contains: "BISCUIT-7")
        let claudeAnswer = try message(in: history, provider: "claude", containing: "BISCUIT-7")
        try waitForTurnToSettle()
        history = try cli(["conversation", "history", id])
        try assertTranscriptOrder(codex: codexAnswer, claude: claudeAnswer)
        try attach("providers-in-one-transcript")

        let methods = dataDirectory.appendingPathComponent("codex-fixture-local-store.methods")
        let initialMethods = try String(contentsOf: methods, encoding: .utf8)
        try assert(initialMethods.split(separator: "\n").contains("turn/start"), "The fixture recorded the original Codex turn")
        try Data().write(to: methods, options: .atomic)
        try restartAppAndDaemon()
        try click(waitFor(card))
        // A reopened conversation renders from its latest turn; earlier turns render as it scrolls up.
        let reopenedStory = try waitFor("assistant-message-\(claudeAnswer)", matching: { ($0.text ?? $0.name).contains("BISCUIT-7") })
        _ = try scrollUp(over: reopenedStory, until: "assistant-message-\(codexAnswer)")
        try assertTranscriptOrder(codex: codexAnswer, claude: claudeAnswer)
        try attach("transcript-restored")
        try attach("restored-codex-provider", elementID: "assistant-provider-\(codexAnswer)")
        try attach("restored-claude-provider", elementID: "assistant-provider-\(claudeAnswer)")
        let fresh = try cli(["conversation", "history", id])
        let page = try cli(["conversation", "history", id, "--limit", "2"])
        try assert(try messageSummary(history) == messageSummary(fresh), "Restarting preserved the transcript")
        try assert(try messageSummary(page) == messageSummary(fresh).suffix(2), "A limited read returns the newest messages")
        let messages = try messageSummary(fresh)
        try assert(page["earlierMessageCount"] as? Int == messages.count - 2, "A limited read counts earlier messages")
        guard let lastCodex = messages.last(where: { ["user", "assistant"].contains($0[1]) && $0[2] == "codex" }) else {
            throw LinuxUITestFailure(message: "The transcript has no saved Codex message")
        }
        let expectedBoundary = [["claude", lastCodex[0]]]
        try assert(try boundarySummary(fresh) == expectedBoundary, "The sole provider boundary follows the last saved Codex message")
        try assert(try boundarySummary(page) == expectedBoundary, "A limited read keeps the same provider boundary")
        let restartedMethods = try String(contentsOf: methods, encoding: .utf8)
        let forbidden: Set<Substring> = ["thread/read", "thread/turns/list", "thread/items/list"]
        try assert(forbidden.isDisjoint(with: restartedMethods.split(separator: "\n")), "Stored history did not query Codex")
    }

    func completeCodexFixtureTurn(taskID: UUID, prompt: String) throws {
        guard let executable = ProcessInfo.processInfo.environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] else {
            throw LinuxUITestFailure(message: "Missing the installed Codex test fixture")
        }
        let hold = URL(fileURLWithPath: executable + ".outcome-hold")
        let started = URL(fileURLWithPath: executable + ".outcome-active")
        let release = URL(fileURLWithPath: executable + ".outcome-release")
        let files = FileManager.default
        for stale in [started, release] where files.fileExists(atPath: stale.path) {
            try files.removeItem(at: stale)
        }
        try Data().write(to: hold)
        defer {
            try? Data().write(to: release)
            try? files.removeItem(at: hold)
            try? files.removeItem(at: started)
            try? files.removeItem(at: release)
        }

        try sendTranscriptPrompt(prompt)
        try answerFixtureQuestions()
        let deadline = ContinuousClock.now + .seconds(15)
        while try !files.fileExists(atPath: started.path) ||
            cli(["task", "get", taskID.uuidString])["status"] as? String != "In Progress" {
            guard ContinuousClock.now < deadline else {
                throw LinuxUITestFailure(message: "The fixture did not hold its active turn")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        let outcome = try cli(["task", "outcome", taskID.uuidString, "completed"])
        try assert(outcome["outcome"] as? String == "completed", "The completed outcome was accepted for the held turn")
        try Data().write(to: release)
        try waitForTurnToSettle()
    }

    private func answerFixtureQuestions() throws {
        try click(waitFor("ai-question-option-color-Blue"))
        try click(waitFor("ai-question-answer-token"))
        try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "fixture-secret"])
        try click(waitFor("submit-ai-answers-button", matching: { $0.enabled }))
    }

    func sendTranscriptPrompt(_ text: String) throws {
        try click(waitFor("message-composer"))
        try keys("ctrl+a")
        try command("/usr/bin/xdotool", ["type", "--clearmodifiers", text])
        try click(waitFor("send-message-button", matching: { $0.enabled }))
    }

    private func waitForHistory(_ id: String, contains text: String) throws -> [String: Any] {
        let deadline = ContinuousClock.now + .seconds(20)
        repeat {
            let history = try cli(["conversation", "history", id])
            let messages = history["messages"] as? [[String: Any]] ?? []
            if messages.contains(where: { ($0["text"] as? String)?.contains(text) == true && $0["role"] as? String == "assistant" }) {
                return history
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        throw LinuxUITestFailure(message: "The assistant reply did not persist: \(text)")
    }

    func waitForTurnToSettle() throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while try query("pause-response-button") != nil {
            guard ContinuousClock.now < deadline else { throw LinuxUITestFailure(message: "The turn did not settle") }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    private func message(in history: [String: Any], provider: String, containing text: String) throws -> String {
        let messages = history["messages"] as? [[String: Any]] ?? []
        guard let found = messages.first(where: {
            $0["provider"] as? String == provider && $0["role"] as? String == "assistant" &&
                ($0["text"] as? String)?.contains(text) == true
        }), let id = found["id"] as? String else {
            throw LinuxUITestFailure(message: "No \(provider) message contains \(text)")
        }
        return id
    }

    private func assertTranscriptOrder(codex: String, claude: String) throws {
        let codexText = try waitFor("assistant-message-\(codex)", matching: {
            ($0.text ?? $0.name).contains("Answers received: Blue / fixture-secret.")
        })
        let claudeText = try waitFor("assistant-message-\(claude)", matching: {
            ($0.text ?? $0.name).contains("BISCUIT-7")
        })
        let codexLabel = try waitFor("assistant-provider-\(codex)")
        let boundary = try waitFor("provider-boundary-claude")
        let claudeLabel = try waitFor("assistant-provider-\(claude)")
        try assert((codexLabel.text ?? codexLabel.name) == "Codex · Luna", "The Codex reply keeps its model label, not \(codexLabel.text ?? codexLabel.name)")
        try assert((claudeLabel.text ?? claudeLabel.name).hasPrefix("Claude"), "The Claude reply keeps its provider label")
        try assert(codexText.bounds[1] + codexText.bounds[3] < boundary.bounds[1], "The boundary follows the Codex reply")
        try assert(boundary.bounds[1] + boundary.bounds[3] < claudeText.bounds[1], "The Claude reply follows the boundary")
    }

    private func messageSummary(_ history: [String: Any]) throws -> [[String]] {
        guard let messages = history["messages"] as? [[String: Any]] else {
            throw LinuxUITestFailure(message: "Missing transcript messages")
        }
        return messages.map { message in ["id", "role", "provider", "modelID", "text"].map { message[$0] as? String ?? "" } }
    }

    private func boundarySummary(_ history: [String: Any]) throws -> [[String]] {
        guard let boundaries = history["providerBoundaries"] as? [[String: Any]] else {
            throw LinuxUITestFailure(message: "Missing provider boundaries")
        }
        return boundaries.map { boundary in ["provider", "afterMessageID"].map { boundary[$0] as? String ?? "" } }
    }
}

extension LinuxUIFixture {
    static let casesTranscript: [String: LinuxUICase] = [
        "test_conversation_transcript_reopens_from_local_store": { try $0.test_conversation_transcript_reopens_from_local_store() },
    ]
}
