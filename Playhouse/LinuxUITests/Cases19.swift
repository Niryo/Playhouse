import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases19.swift.
extension LinuxUIFixture {
    // case-contract: test_start_implementing_sends_composer_draft | With a plan in a task that has a working folder, a draft typed in the composer goes with Start Implementing: the click switches to Code mode and starts an implementation turn whose message is "Start implementing the plan." followed by a blank line and the draft, the draft leaves the composer, and the transcript shows the sent draft. CLI/XPC history keeps that exact message after the plan turn, and the provider's turn log records it in a Code-mode turn after the Plan-mode turn. Playhouse composes the handoff before the shared send that both providers take, so one representative provider (Codex) covers the case.
    func test_start_implementing_sends_composer_draft() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-plan-handoff-markdown")
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Plan handoff with draft", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Plan handoff with draft")
        func turnModes() -> [String] {
            fixtureHistoryTurns(executable)
                .filter { !(($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:") }
                .compactMap { $0["conversationMode"] as? String }
        }
        func conversationMessages() -> [[String: Any]] {
            (try? cli(["conversation", "history", taskID]))?["messages"] as? [[String: Any]] ?? []
        }
        try openTask(named: "Plan handoff with draft")

        try setPlanMode(true)
        try typeIntoField("message-composer", text: "Plan the task.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 30 s; a debug-build relayout of the whole transcript is slower here.
        _ = try waitFor("start-implementing-button", timeout: .seconds(60)) { $0.enabled }
        try waitUntil(timeout: .seconds(30), "The plan turn completes.") {
            conversationMessages().contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        }
        try assert(turnModes() == ["plan"], "The plan turn ran in Plan mode: \(turnModes())")

        let instructions = "Skip the persistence step for now."
        let handoff = "Start implementing the plan.\n\n\(instructions)"
        try replaceText(in: waitFor("message-composer"), with: instructions)
        _ = try waitFor("message-composer") { $0.label == instructions }
        try assert(try isModeOn("conversation-plan-button"), "Plan mode is still on before the handoff.")
        try attach("Draft typed before Start Implementing")

        try click(try waitFor("start-implementing-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "Starting implementation switches the composer to Code mode (Plan off).") {
            try !isModeOn("conversation-plan-button")
        }
        _ = try waitFor("message-composer", timeout: .seconds(20)) { !$0.label.contains(instructions) }
        try waitUntil(timeout: .seconds(45), "The handoff and the draft go out as one message that starts an implementation turn.") {
            let history = conversationMessages()
            guard let handoffIndex = history.firstIndex(where: { $0["role"] as? String == "user" && $0["text"] as? String == handoff }),
                  let finalIndex = history.lastIndex(where: { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" })
            else { return false }
            return finalIndex > handoffIndex
        }
        try waitUntil(timeout: .seconds(30), "The handoff turn runs in Code mode after the plan turn.") { turnModes() == ["plan", "default"] }
        let lastPrompt = fixtureHistoryTurns(executable).last {
            !(($0["userMessage"] as? String) ?? "").lowercased().contains("playhouse internal outcome nudge:")
        }?["userMessage"] as? String ?? ""
        try assert(lastPrompt.contains(handoff), "The provider receives the draft with the handoff: \(lastPrompt)")
        // Playhouse's automatic outcome message can follow the turn and push the sent message above the viewport.
        try waitUntil(timeout: .seconds(30), "The transcript shows the draft in the sent message.") {
            try transcriptContains(instructions) || scrollTranscriptUntilExists("user-message-*", containing: instructions) != nil
        }
        try attach("Start Implementing sent the draft in Code mode")
    }
}

extension LinuxUIFixture {
    static let cases19: [String: LinuxUICase] = [
        "test_start_implementing_sends_composer_draft": { try $0.test_start_implementing_sends_composer_draft() },
    ]
}
