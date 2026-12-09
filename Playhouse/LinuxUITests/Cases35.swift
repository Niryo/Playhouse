import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases35.swift.
extension LinuxUIFixture {
    /// Turns the composer's goal entry on, as the macOS `enterGoalMode`.
    func enterGoalMode() throws {
        let goalButton = try waitFor("conversation-goal-button", timeout: .seconds(10))
        if try !isModeOn("conversation-goal-button") { try click(goalButton) }
        try waitUntil(timeout: .seconds(5), "The Goal button should open the goal entry.") {
            try isModeOn("conversation-goal-button")
        }
    }

    /// Fails if `condition` holds at any point within `duration`, as the macOS
    /// `XCTAssertFalse(waitUntil(condition, timeout:))`.
    func assertStaysFalse(for duration: Duration, _ message: String, _ condition: () throws -> Bool) throws {
        let deadline = ContinuousClock.now + duration
        while ContinuousClock.now < deadline {
            if try condition() {
                try? attach("failure-window")
                throw LinuxUITestFailure(message: message)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    // case-contract: test_claude_goal_runs_native_goal_command | A Claude task runs goals through Claude Code's own /goal command: Claude reports goal support and its composer shows the Goal button. Without a session a Claude task has no goal, a blank objective is rejected, and pausing or resuming with no such goal is rejected, none of them reaching Claude. Setting a goal, from the CLI or by submitting goal entry in the composer, sends exactly /goal followed by the objective as the turn's whole prompt and returns when that turn ends; the task title is generated from the objective without the command, and the transcript shows the command and the turn's answer. The goal is read back from Claude Code's session transcript: once a check finds it met it reads as complete, with the check's duration and tokens, across fresh reads, and the window shows a Goal achieved row after the completing turn. While a held goal turn runs the goal reads as active and the window shows it as a pursued goal that is working; pausing stops that turn and clears the goal in the session with /goal clear, keeping the objective as a paused goal across fresh reads, and pausing again is rejected; resuming sends only the objective's /goal command again, leaving an unsent comment pending in the composer, and the goal completes. Clearing an active goal stops its turn and sends /goal clear, clearing a paused goal sends nothing, and either way the goal then reads as none and the window hides it. While the /goal clear that finishes a pause or a clear of an active goal runs, the session lists no running turn and the window offers neither Stop nor Continue. A message sent while that /goal clear runs waits for it and then runs as the next turn. A goal set in a fresh session, such as an optimized-context follow-up's, carries the turn's handoff context in the instructions Claude launches with, never ahead of the command. Clearing a met goal also makes it read as none, and an objective over 4,000 characters is rejected. While a goal is active, Stop leaves it set and an optimized-context follow-up keeps the goal's session instead of starting a fresh one. A goal whose resumed session Claude Code no longer has starts a new session with the recovered conversation in its launch instructions and the bare command as its prompt. The fresh optimized goal sends the bare command even when the task has a todo.
    func test_claude_goal_runs_native_goal_command() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-goal")
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        // The CLI's requests read Claude Code's sessions from the same configuration folder.
        func goalCLI(_ arguments: [String], expectedStatus: Int32? = 0) throws -> [String: Any] {
            try runCLI(arguments, expectedStatus: expectedStatus, extraEnvironment: environment)
        }
        let executable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"] ?? ""
        let hold = URL(fileURLWithPath: executable + ".goal-hold")
        let working = URL(fileURLWithPath: executable + ".goal-working")
        let clearHold = URL(fileURLWithPath: executable + ".goal-clear-hold")
        let clearing = URL(fileURLWithPath: executable + ".goal-clearing")
        defer {
            try? FileManager.default.removeItem(at: hold)
            try? FileManager.default.removeItem(at: clearHold)
        }
        func fixtureTurns() -> [[String: Any]] { fixtureHistoryTurns(URL(fileURLWithPath: executable)) }
        func goalCommands() -> [String] { fixtureTurns().compactMap { $0["goalCommand"] as? String } }
        func goal(_ id: String) throws -> [String: Any]? {
            try goalCLI(["conversation", "goal", id, "get"])["result"] as? [String: Any]
        }
        func errorCode(_ response: [String: Any]) -> String? { (response["error"] as? [String: Any])?["code"] as? String }
        func holdGoal() {
            try? FileManager.default.removeItem(at: working)
            FileManager.default.createFile(atPath: hold.path, contents: Data())
        }
        func releaseGoal() { try? FileManager.default.removeItem(at: hold) }
        func waitForWorkingGoal(_ objective: String) throws {
            try waitUntil(timeout: .seconds(30), "The goal turn for \(objective) should be working.") {
                FileManager.default.fileExists(atPath: working.path)
            }
        }
        func submitGoal(_ objective: String) throws {
            try enterGoalMode()
            let composer = try waitFor("message-composer", timeout: .seconds(15))
            try replaceText(in: composer, with: objective)
            try click(waitFor("send-message-button"))
        }
        /// A goal pause or clear stops the goal's turn on purpose: no error, and no stopped
        /// response to continue (a paused goal resumes from its row).
        func assertStoppedQuietly(_ action: String) throws {
            try assertStaysFalse(for: .seconds(2), "\(action) a goal ends its turn without an error or a Continue response.") {
                try query("codex-chat-error") != nil || query("continue-response-button") != nil
            }
        }
        // `/goal clear` runs after the goal's turn is stopped; holding it keeps the window in the
        // gap where the stopped turn is already reported but the pause or clear is not done.
        func holdGoalClear() {
            try? FileManager.default.removeItem(at: clearing)
            FileManager.default.createFile(atPath: clearHold.path, contents: Data())
        }
        func assertQuietWhileClearing(_ action: String, whileHeld: () throws -> Void = {}) throws {
            try waitUntil(timeout: .seconds(20), "\(action) stops the goal turn and starts /goal clear.") {
                FileManager.default.fileExists(atPath: clearing.path)
            }
            try waitForAbsence("pause-response-button", timeout: .seconds(10))
            try assertStoppedQuietly("\(action) (while /goal clear runs)")
            try assert(try query("pause-response-button") == nil, "The /goal clear that finishes \(action.lowercased()) is no turn to stop.")
            try attach("\(action) a Claude goal while /goal clear runs")
            try attach("\(action) a Claude goal while /goal clear runs: composer close up", elementID: "message-composer")
            try whileHeld()
            try? FileManager.default.removeItem(at: clearHold)
        }
        func goalTitle() -> String { accessibleLabelOrValue(of: try? query("active-goal-title")) }
        func rowExists() throws -> Bool { try query("active-goal-progress-row") != nil }
        func achievements() throws -> [AccessibleElement] { try queryAll("goal-achieved-banner").sorted { $0.top < $1.top } }
        func transcriptMessages(_ role: String, _ text: String) throws -> [AccessibleElement] {
            try queryAll("\(role)-message-*", containing: text).filter { $0.label == text }.sorted { $0.top < $1.top }
        }

        try createTaskFixture(title: "Untitled task", roots: [fixture.primary.path])
        let goalTaskID = try taskID(named: "Untitled task")
        _ = try goalCLI(["conversation", "provider", goalTaskID, "set", "claude"])
        try assert((try goalCLI(["conversation", "provider", goalTaskID])["result"] as? [String: Any])?["supportsGoals"] as? Bool == true,
                   "Claude reports goal support.")
        try assert(try goal(goalTaskID) == nil, "A Claude task with no session has no goal.")
        try assert(errorCode(try goalCLI(["conversation", "goal", goalTaskID, "pause"], expectedStatus: 1)) == "invalid_transition",
                   "Pausing with no goal is rejected.")
        try assert(errorCode(try goalCLI(["conversation", "goal", goalTaskID, "resume"], expectedStatus: 1)) == "invalid_transition",
                   "Resuming with no goal is rejected.")
        try openTask(named: "Untitled task")
        try enterGoalMode()
        try click(waitFor("send-message-button"))
        let blankError = try waitFor("codex-chat-error", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: blankError).contains("4,000 characters"), "A blank goal is rejected: \(blankError.label)")
        try assert(goalCommands().isEmpty, "Rejected goal changes reach no Claude turn.")

        // The composer's goal entry sends Claude Code's own /goal command as the turn's prompt.
        let objective = "Write done.txt containing ok"
        try submitGoal(objective)
        try waitUntil(timeout: .seconds(30), "The goal turn should run and end.") {
            try goalCommands().contains(objective) && noTurnIsRunning()
        }
        guard let goalTurn = fixtureTurns().first(where: { $0["goalCommand"] as? String == objective }),
              let titleTurn = fixtureTurns().last(where: { ($0["userText"] as? String ?? "").hasPrefix("Write a concise task title") }) else {
            throw LinuxUITestFailure(message: "The goal and title turns reach Claude: \(fixtureTurns())")
        }
        try assert(goalTurn["userText"] as? String == "/goal \(objective)", "The prompt is exactly the /goal command.")
        try assert((titleTurn["userText"] as? String ?? "").contains(objective), "The title is generated from the objective.")
        try assert(!(titleTurn["userText"] as? String ?? "").contains("/goal"), "The title request leaves out the command.")
        try waitUntil(timeout: .seconds(10), "The task title is generated.") {
            accessibleLabelOrValue(of: try query("task-view-title")) == "Generated Claude title"
        }
        try waitUntil(timeout: .seconds(10), "The transcript shows the goal command.") {
            try !transcriptMessages("user", "/goal \(objective)").isEmpty
        }
        let metAnswer = "The goal is met: \(objective)"
        try waitUntil(timeout: .seconds(10), "The transcript shows the turn's answer.") {
            try !transcriptMessages("assistant", metAnswer).isEmpty
        }
        let firstAchievement = try waitFor("goal-achieved-banner", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: firstAchievement).contains("Goal achieved"), "A met Claude goal shows its achievement.")
        try waitUntil(timeout: .seconds(10), "The achievement follows the turn that met the goal.") {
            guard let answer = try transcriptMessages("assistant", metAnswer).first,
                  let banner = try achievements().first else { return false }
            return banner.top > answer.bottom
        }
        try assert(!(try rowExists()), "A met goal is no longer pursued.")
        guard let met = try goal(goalTaskID) else { throw LinuxUITestFailure(message: "The met goal reads back.") }
        try assert(met["status"] as? String == "complete", "The met goal reads as complete: \(met)")
        try assert(met["tokensUsed"] as? Int == 1234, "The met goal keeps the check's tokens: \(met)")
        try assert(met["timeUsedSeconds"] as? Double == 4, "The met goal keeps the check's duration: \(met)")
        try attach("Claude goal met: the /goal turn and its achievement")
        try attach("Claude goal achievement close up", elementID: "goal-achieved-banner")

        // A held goal turn is a pursued goal that is working; pausing stops it and clears the goal.
        let second = "Keep the build green"
        holdGoal()
        try submitGoal(second)
        try waitForWorkingGoal(second)
        // A working goal's row counts its seconds, so two reads of it never match while reads take a
        // second or more: wait for it to show rather than for it to hold still.
        try waitUntil(timeout: .seconds(10), "The working goal's row shows.") { (try self.query("active-goal-progress-row"))?.width ?? 0 > 0 }
        try waitUntil(timeout: .seconds(10), "Unexpected goal title: \(goalTitle())") {
            goalTitle().contains("Pursuing goal") && goalTitle().contains(second)
        }
        _ = try waitFor("pause-response-button", timeout: .seconds(10))
        try assert(try goal(goalTaskID)?["status"] as? String == "active", "A working goal reads as active.")
        try attach("Pursuing a Claude goal while its turn works")
        try attach("Pursued Claude goal row close up", elementID: "active-goal-progress-row")
        holdGoalClear()
        try click(waitFor("goal-pause-resume-button"))
        try assertQuietWhileClearing("Pausing")
        try waitUntil(timeout: .seconds(20), "Pausing shows the paused goal.") { goalTitle().contains("Paused goal") }
        try waitUntil(timeout: .seconds(20), "Pausing stops the goal turn and sends /goal clear.") {
            try goalCommands().suffix(2) == [second, "clear"] && noTurnIsRunning()
        }
        releaseGoal()
        try waitForAbsence("pause-response-button", timeout: .seconds(10))
        try assertStoppedQuietly("Pausing")
        try assert(try goal(goalTaskID)?["status"] as? String == "paused", "The paused goal persists.")
        try attach("Paused Claude goal")
        try assert(errorCode(try goalCLI(["conversation", "goal", goalTaskID, "pause"], expectedStatus: 1)) == "invalid_transition",
                   "Pausing again is rejected.")
        try attach("Paused Claude goal row close up", elementID: "active-goal-progress-row")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Generated Claude title")
        _ = try waitFor("active-goal-progress-row", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Reopening the task restores the paused goal.") {
            goalTitle().contains("Paused goal") && goalTitle().contains(second)
        }
        try assert(try query("continue-response-button") == nil, "A reopened paused goal resumes from its row, not as a stopped response.")

        // Resuming sends only the objective's /goal command again, never an unsent comment, and the goal completes.
        // The latest answer is the one the reopened transcript shows.
        try click(try unwrap(try queryAll("assistant-message-*").max { $0.top < $1.top }, "The goal's answer can be commented on."))
        try keys("ctrl+a")
        try addCommentFromSelection("Unsent note before resuming")
        try waitUntil(timeout: .seconds(10), "The comment is saved as unsent.") {
            (try? self.taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int) == 1
        }
        try click(waitFor("goal-pause-resume-button"))
        try waitUntil(timeout: .seconds(30), "Resuming sends the goal's command again, without the unsent comment.") {
            try goalCommands().filter { $0 == second }.count == 2 && noTurnIsRunning()
        }
        try assert(try taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int == 1, "The comment stays unsent after resuming.")
        _ = try waitFor("pending-comment-count", timeout: .seconds(5))
        try attach("Resumed Claude goal with the comment still unsent")
        try click(waitFor("discard-pending-comments-button"))
        try waitUntil(timeout: .seconds(10), "Discarding clears the comment.") {
            (try? self.taskRecord(id: goalTaskID)?["pendingCommentCount"] as? Int) == 0
        }
        // The first achievement may have scrolled out of the lazy transcript; both stay recorded.
        try waitUntil(timeout: .seconds(15), "The resumed goal's achievement follows its own answer.") {
            guard let answer = try transcriptMessages("assistant", "The goal is met: \(second)").last else { return false }
            return try achievements().contains { $0.top > answer.bottom }
        }
        let timelineKey = "playhouse.codex.goal-achievement-timeline.\(goalTaskID.uppercased())"
        let timelineScript = """
            import json, plistlib, sys
            with open(sys.argv[1] + '.plist', 'rb') as file: value = plistlib.load(file).get(sys.argv[2])
            if isinstance(value, (bytes, str)): value = json.loads(value)
            print(len(value) if isinstance(value, list) else -1)
            """
        let timelineCount = String(decoding: try command("/usr/bin/python3", ["-c", timelineScript, preferencesSuiteName, timelineKey]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try assert(timelineCount == "2", "Both met goals keep their achievement: \(timelineCount)")
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(10))
        try assert(try goal(goalTaskID)?["status"] as? String == "complete", "The resumed goal completes.")
        try attach("Resumed Claude goal met")

        // Clearing an active goal stops its turn and clears it in the session.
        let third = "Document the release"
        holdGoal()
        try submitGoal(third)
        try waitForWorkingGoal(third)
        try waitUntil(timeout: .seconds(10), "The third goal is pursued.") { goalTitle().contains(third) }
        holdGoalClear()
        try click(waitFor("goal-clear-button"))
        // A message sent while /goal clear runs waits for it and then runs as the next turn.
        let note = "Note the release date."
        try assertQuietWhileClearing("Clearing") {
            // A plain message, not a new goal.
            if try isModeOn("conversation-goal-button") { try click(waitFor("conversation-goal-button")) }
            try waitUntil(timeout: .seconds(5), "The composer leaves goal entry.") { try !isModeOn("conversation-goal-button") }
            try typeIntoField("message-composer", text: note)
            try click(waitFor("send-message-button"))
            try waitUntil(timeout: .seconds(10), "The message sent during /goal clear is accepted.") {
                try taskRecord(id: goalTaskID)?["pendingSubmittedPrompt"] as? String == note
            }
        }
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(20))
        func ranAfterLastClear(_ text: String) -> Bool {
            let turns = fixtureTurns()
            guard let clear = turns.lastIndex(where: { $0["goalCommand"] as? String == "clear" }) else { return false }
            return turns[(clear + 1)...].contains { $0["userText"] as? String == text }
        }
        try waitUntil(timeout: .seconds(20), "The message runs after /goal clear.") {
            try goalCommands().suffix(2) == [third, "clear"] && ranAfterLastClear(note) && noTurnIsRunning()
        }
        try waitUntil(timeout: .seconds(10), "The transcript shows the message sent during /goal clear.") {
            try !transcriptMessages("user", note).isEmpty
        }
        releaseGoal()
        try assertStoppedQuietly("Clearing")
        try assert(try goal(goalTaskID) == nil, "A cleared goal reads as none.")

        // Clearing a paused goal sends nothing to Claude Code.
        let fourth = "Tidy the changelog"
        holdGoal()
        try submitGoal(fourth)
        try waitForWorkingGoal(fourth)
        try waitUntil(timeout: .seconds(10), "The fourth goal is pursued.") { goalTitle().contains(fourth) }
        try click(waitFor("goal-pause-resume-button"))
        try waitUntil(timeout: .seconds(20), "The fourth goal pauses.") { try goalTitle().contains("Paused goal") && noTurnIsRunning() }
        releaseGoal()
        let sent = goalCommands().count
        try click(waitFor("goal-clear-button"))
        try waitForAbsence("active-goal-progress-row", timeout: .seconds(10))
        try assert(try goal(goalTaskID) == nil, "A cleared paused goal reads as none.")
        try assert(goalCommands().count == sent, "Clearing a paused goal sends no command.")

        // A goal set in a fresh optimized-context session carries its context in the launch instructions.
        try createTaskFixture(title: "Seeded goal task", roots: [fixture.primary.path])
        let seededID = try taskID(named: "Seeded goal task")
        _ = try goalCLI(["conversation", "provider", seededID, "set", "claude"])
        _ = try goalCLI(["conversation", "context-mode", seededID, "set", "optimized"])
        _ = try goalCLI(["conversation", "send", seededID, "--message", "Survey the repository."])
        _ = try goalCLI(["task", "todo", "add", seededID, "--title", "Review survey"])
        try openTask(named: "Seeded goal task")
        try submitGoal("Summarize the survey")
        try waitUntil(timeout: .seconds(30), "The seeded goal runs and ends.") {
            try goalCommands().contains("Summarize the survey") && noTurnIsRunning()
        }
        let seededGoal = try goal(seededID)
        try waitUntil(timeout: .seconds(10), "The transcript shows the bare command.") {
            try !transcriptMessages("user", "/goal Summarize the survey").isEmpty
        }
        try assert(seededGoal?["status"] as? String == "complete", "The seeded goal completes: \(String(describing: seededGoal))")
        func launchInstructions(_ turn: [String: Any]) -> String {
            let arguments = turn["arguments"] as? [String] ?? []
            guard let flag = arguments.firstIndex(of: "--append-system-prompt"), flag + 1 < arguments.count else { return "" }
            return arguments[flag + 1]
        }
        guard let seededTurn = fixtureTurns().first(where: { $0["goalCommand"] as? String == "Summarize the survey" }) else {
            throw LinuxUITestFailure(message: "The seeded goal reaches Claude.")
        }
        try assert(seededTurn["userText"] as? String == "/goal Summarize the survey", "No context goes ahead of the command.")
        let instructions = launchInstructions(seededTurn)
        try assert(instructions.contains("<playhouse-handoff-context>"), "The seeded goal launches with the handoff context.")
        try assert(instructions.contains("Survey the repository."), "The seed reaches Claude in its launch instructions.")

        // Clearing a met goal makes it read as none, and an over-long goal is rejected.
        _ = try goalCLI(["conversation", "goal", seededID, "clear"])
        try assert(try goal(seededID) == nil, "A cleared met goal reads as none.")
        let tooLong = try goalCLI(["conversation", "goal", seededID, "set", "--text", String(repeating: "x", count: 4001)], expectedStatus: 2)
        try assert(errorCode(tooLong) == "invalid_argument", "An objective over 4,000 characters is rejected: \(tooLong)")

        // While a goal is active, an optimized follow-up keeps the goal's session.
        holdGoal()
        let heldSet = try startCLIProcess(["conversation", "goal", seededID, "set", "--text", "Hold the survey goal"], extraEnvironment: environment)
        try waitForWorkingGoal("Hold the survey goal")
        guard let heldSession = try taskRecord(id: seededID)?["claudeSessionID"] as? String else {
            throw LinuxUITestFailure(message: "The held goal has a Claude session.")
        }
        _ = try goalCLI(["conversation", "stop", seededID])
        releaseGoal()
        let stopped = try finishCLIProcess(heldSet)["result"] as? [String: Any]
        try assert(stopped?["status"] as? String == "active", "Stop leaves the goal set: \(String(describing: stopped))")
        _ = try goalCLI(["conversation", "send", seededID, "--message", "Status update?"])
        guard let followUp = fixtureTurns().last(where: { ($0["userText"] as? String ?? "").hasSuffix("Status update?") }) else {
            throw LinuxUITestFailure(message: "The follow-up reaches Claude.")
        }
        try assert(followUp["sessionID"] as? String == heldSession, "The goal's session is kept.")
        try assert(followUp["resumed"] as? Bool == true, "The follow-up resumes the goal's session.")
        _ = try goalCLI(["conversation", "goal", seededID, "clear"])

        // A goal whose resumed session is missing gets the recovered conversation in its launch instructions.
        _ = try goalCLI(["conversation", "context-mode", seededID, "set", "full"])
        try Data("Playhouse test owns this missing-session trigger.\n".utf8).write(to: URL(fileURLWithPath: executable + ".missing-resume"))
        let recoveredGoal = try goalCLI(["conversation", "goal", seededID, "set", "--text", "Recheck the survey"])["result"] as? [String: Any]
        try assert(recoveredGoal?["status"] as? String == "complete", "The recovered goal completes: \(String(describing: recoveredGoal))")
        guard let recovered = fixtureTurns().first(where: { $0["goalCommand"] as? String == "Recheck the survey" }) else {
            throw LinuxUITestFailure(message: "The recovered goal reaches Claude.")
        }
        try assert(recovered["userText"] as? String == "/goal Recheck the survey", "No recovered context goes ahead of the command.")
        try assert(launchInstructions(recovered).contains("Survey the repository."),
                   "The recovered conversation reaches Claude in its launch instructions.")
    }
}

extension LinuxUIFixture {
    static let cases35: [String: LinuxUICase] = [
        "test_claude_goal_runs_native_goal_command": { try $0.test_claude_goal_runs_native_goal_command() },
    ]
}
