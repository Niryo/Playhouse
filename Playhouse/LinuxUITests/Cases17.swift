import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases17.swift.
extension LinuxUIFixture {
    // case-contract: test_claude_running_turn_shows_tool_calls_after_their_messages | A Claude Code fixture turn that writes commentary, runs a shell call, writes more commentary and then runs further calls streams every update of each call with the message it follows, the same message Playhouse's transcript records, and CLI/XPC history read while the turn is still the latest returns each call with that message. While the turn runs, the visible conversation shows each call right after the message written before it, below that message and above the next one, in the order the calls ran, each settling to Completed in place; a call made after a progress message is never listed above it in Working for. Once the turn finishes, the calls leave the transcript and fold into Worked for with the turn's progress, which lists each of them.
    func test_claude_running_turn_shows_tool_calls_after_their_messages() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-timeline-tools")
        // The fixture holds its turn after the call that followed its second message.
        let ready = URL(fileURLWithPath: executable.path + ".timeline-tools-ready")
        let release = URL(fileURLWithPath: executable.path + ".timeline-tools-release")
        try Data("hold\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".timeline-tools-pause"))
        defer { try? Data("release\n".utf8).write(to: release) }
        let callIDs = ["toolu_timeline_status", "toolu_timeline_list", "toolu_timeline_fail", "toolu_timeline_mcp"]
        let introText = "I'll check the repository status first."
        let middleText = "The status is clean. Next I'll list the files and run the check."
        try launchApp(defaultParent: fixture.parent.path)
        let task = try cli(["task", "create", "--title", "Running turn tool calls", "--prompt", "Fixture task description.",
                            "--root", fixture.primary.path, "--provider", "claude"])
        let id = try unwrap(task["id"] as? String, "task ID")
        try cli(["task", "draft", id, "--text", ""])
        try click(waitFor("task-card-\(id)"))
        try sendTranscriptPrompt("Please show-tool-calls-inline.")
        try waitUntil(timeout: .seconds(30), "The fixture should hold its turn after listing the files.") {
            FileManager.default.fileExists(atPath: ready.path)
        }

        // Each call joined its message's rows while it ran and settles there.
        let statusRow = try waitFor("conversation-tool-call-\(callIDs[0])", timeout: .seconds(15)) { $0.label.contains("Completed") }
        let listRow = try waitFor("conversation-tool-call-\(callIDs[1])", timeout: .seconds(15)) { $0.label.contains("Completed") }
        let intro = try unwrap(try transcriptBubbles(containing: introText).first, "the first progress message")
        let middle = try unwrap(try transcriptBubbles(containing: middleText).first, "the second progress message")
        try assert(intro.top < statusRow.top, "The first call should render below the message written before it.")
        try assert(statusRow.top < middle.top, "The first call should render above the next message.")
        try assert(middle.top < listRow.top, "A call made after a progress message should render below it, not above it in Working for.")
        let disclosure = try waitFor("codex-activity-disclosure")
        try assert((disclosure.value ?? "").hasPrefix("Expanded"), "Working for stays open while the turn runs: \(disclosure.value ?? "")")
        for call in callIDs.prefix(2) {
            try assert(try query("codex-activity-row-\(call)") == nil, "A call shown after its message should not also be listed in Working for: \(call)")
        }
        try attach("running-turn-calls-after-their-messages")
        try attach("running-turn-listed-call", elementID: listRow.id)

        try Data("release\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(40), "The fixture turn should finish with an answer.") {
            let messages = try cli(["conversation", "history", id])["messages"] as? [[String: Any]] ?? []
            let idle = try noTurnIsRunning()
            return idle && messages.contains { $0["phase"] as? String == "final_answer" }
        }
        // The finished turn folds its progress, and the calls with it, into Worked for.
        for call in callIDs {
            try waitForAbsence("conversation-tool-call-\(call)")
        }
        let workedFor = try waitFor("codex-activity-disclosure", timeout: .seconds(15)) { $0.label.hasPrefix("Worked for") || $0.name.hasPrefix("Worked for") }
        if (workedFor.value ?? "").hasPrefix("Collapsed") {
            // Playhouse's outcome nudge can follow the answer, leaving the header above the viewport.
            try assert(try revealInConversation("codex-activity-disclosure"), "The finished turn's Worked for should scroll into view.")
            try click(waitFor("codex-activity-disclosure"))
        }
        _ = try waitFor("codex-activity-details", timeout: .seconds(5))
        for call in callIDs {
            _ = try waitFor("codex-activity-row-\(call)", timeout: .seconds(5))
        }
        try attach("finished-turn-folds-calls-into-worked-for")
    }
}

extension LinuxUIFixture {
    static let cases17: [String: LinuxUICase] = [
        "test_claude_running_turn_shows_tool_calls_after_their_messages": { try $0.test_claude_running_turn_shows_tool_calls_after_their_messages() },
    ]
}
