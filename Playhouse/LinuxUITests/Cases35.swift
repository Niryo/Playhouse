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

// Parallel chat bubbles, as the macOS helpers in PlayhouseUITests+Cases35.swift.
private enum ParallelChat {
    static let saladPrompt = "Suggest a quick salad lunch."
    static let saladAnswer = "A Greek salad takes ten minutes."
    static let soupPrompt = "Suggest a quick soup supper."
    static let soupAnswer = "Tomato soup takes twenty minutes."
    static let dressingPrompt = "Add a dressing."
    static let dressingAnswer = "Lemon and olive oil."
    static let jupiterPrompt = "Name the largest moon of Jupiter."
    static let jupiterAnswer = "Ganymede is the largest moon of Jupiter."
    static let pastaPrompt = "Suggest a quick pasta dinner."
    static let pastaAnswer = "Cacio e pepe takes fifteen minutes."
    static let tacoPrompt = "Suggest a quick taco breakfast."
    static let tacoAnswer = "Egg tacos take five minutes."
}

extension LinuxUIFixture {
    /// The chat sidebar's own control `id`, apart from those of an opened bubble's conversation.
    fileprivate func chatSidebarElement(_ id: String) -> AccessibleElement? { inside("chat-sidebar", id) }

    fileprivate func parallelPanelElement(_ id: String) -> AccessibleElement? { inside("parallel-chat-panel", id) }

    fileprivate func parallelBubbles(environment: [String: String] = [:]) -> [[String: Any]] {
        (try? cli(["chat", "bubble", "list"], extraEnvironment: environment))?["bubbles"] as? [[String: Any]] ?? []
    }

    fileprivate func parallelHistoryTexts(_ taskID: String, environment: [String: String] = [:]) -> [String] {
        let history = try? cli(["conversation", "history", taskID], extraEnvironment: environment)
        return (history?["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    fileprivate func parallelChatPages(environment: [String: String] = [:]) -> [[String: Any]] {
        (try? cli(["chat", "page", "list"], extraEnvironment: environment))?["pages"] as? [[String: Any]] ?? []
    }

    /// Clicks the chat's composer once it has settled under the pointer: the pointer leaving the
    /// page labels folds them, which narrows the chat and moves the composer.
    fileprivate func clickChatComposer() throws {
        try hover(waitInside("chat-sidebar", "message-composer", timeout: .seconds(15)))
        try click(waitForStableFrame("message-composer"))
    }

    /// Types `prompt` into the chat's composer and presses Send in parallel.
    fileprivate func sendInParallelFromChat(_ prompt: String, captureComposer: Bool = false) throws {
        // The pointer leaving the page labels folds them, which narrows the chat and moves its
        // composer, so the composer is clicked once it has settled under the pointer.
        try clickChatComposer()
        try type(prompt)
        try waitUntil(timeout: .seconds(5), "The chat's composer holds the typed message.") {
            let composer = self.chatSidebarElement("message-composer")
            return composer?.text == prompt || composer?.value == prompt
        }
        var button: AccessibleElement?
        try waitUntil(timeout: .seconds(15), "The chat offers Send in parallel beside Send, enabled once it has the typed message.") {
            button = self.chatSidebarElement("composer-send-in-parallel-button")
            return button?.enabled == true
        }
        let parallel = try unwrap(button, "Send in parallel")
        let send = try unwrap(chatSidebarElement("send-message-button"), "Send")
        try assert(abs(parallel.midY - send.midY) <= 2, "Send in parallel sits level with Send: \(parallel.bounds) \(send.bounds)")
        let gap = parallel.left - send.right
        try assert(gap >= 0 && gap <= 8, "Send in parallel sits right beside Send: gap \(gap)")
        try assert(parallel.width < send.width, "Send in parallel is smaller than Send.")
        if captureComposer {
            try attach("parallel-send-beside-send")
            try attachRegionScreenshot([parallel], named: "parallel-send-icon", padding: 0)
        }
        try click(parallel)
    }

    /// The bubble showing `prompt`, found by its open button's label.
    fileprivate func parallelBubbleButton(_ prompt: String) -> AccessibleElement? {
        ((try? queryAll("parallel-chat-bubble-open")) ?? []).first { $0.width > 0 && ($0.name == prompt || $0.label == prompt) }
    }

    /// The close button in the same bubble, level with its open button; the bubble shown while a
    /// send starts has none.
    fileprivate func parallelBubbleClose(_ prompt: String) -> AccessibleElement? {
        guard let bubble = parallelBubbleButton(prompt) else { return nil }
        return ((try? queryAll("parallel-chat-bubble-close")) ?? []).first { $0.width > 0 && abs($0.midY - bubble.midY) < 12 }
    }

    fileprivate func parallelPlaceholder(_ prompt: String) -> AccessibleElement? {
        ((try? queryInside("chat-sidebar", id: "parallel-chat-placeholder-prompt")) ?? [])
            .first { $0.width > 0 && ($0.label == prompt || $0.value == prompt || $0.name == prompt) }
    }

    /// The chat's transcript messages reading exactly `text`, top to bottom.
    fileprivate func parallelChatMessages(_ text: String) -> [AccessibleElement] {
        let bubbles = ((try? queryInside("chat-sidebar", id: "user-message-*")) ?? [])
            + ((try? queryInside("chat-sidebar", id: "assistant-message-*")) ?? [])
        return bubbles.filter { $0.width > 0 && ($0.label == text || $0.name == text || $0.label.trimmingCharacters(in: .whitespacesAndNewlines) == text) }
            .sorted { $0.top < $1.top }
    }

    /// Scrolls the chat's transcript until `find` returns an element lying inside its viewport.
    @discardableResult
    fileprivate func revealInChatTranscript(_ what: String, _ find: () -> AccessibleElement?) throws -> AccessibleElement {
        func visible() -> AccessibleElement? {
            guard let element = find(), let viewport = chatSidebarElement("conversation-scroll-view") else { return nil }
            return element.top >= viewport.top && element.bottom <= viewport.bottom ? element : nil
        }
        if let element = visible() { return element }
        let viewport = try unwrap(chatSidebarElement("conversation-scroll-view"), "chat transcript")
        for clicks in [-2, 2] {
            for _ in 0..<30 {
                if let element = find() {
                    let distance = element.top < viewport.top ? viewport.top - element.top + 24 : element.bottom - viewport.bottom + 24
                    if element.top >= viewport.top && element.bottom <= viewport.bottom { return element }
                    try scroll(over: viewport, clicks: element.top < viewport.top ? -max(1, min(4, distance / 50)) : max(1, min(4, distance / 50)))
                } else {
                    try scroll(over: viewport, clicks: clicks)
                }
                Thread.sleep(forTimeInterval: 0.2)
                if let element = visible() { return element }
            }
        }
        return try unwrap(visible(), "\(what) in the chat's viewport")
    }

    /// Presses `id` once it has settled, holding the button as a person does: xdotool's instant
    /// click, sent as the page labels finish sliding out, reached the handle without activating it
    /// (as the Linux `test_standalone_chat_page_anchors_jump_and_recall` presses it).
    fileprivate func pressSettled(_ id: String) throws {
        let target = try waitForStableFrame(id)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(target.midX), String(target.midY)])
        Thread.sleep(forTimeInterval: 0.3)
        _ = try command("/usr/bin/xdotool", ["mousedown", "1"])
        Thread.sleep(forTimeInterval: 0.1)
        _ = try command("/usr/bin/xdotool", ["mouseup", "1"])
    }

    /// Slides the page labels out from their handle and waits until they are open (or locked).
    fileprivate func revealChatPageLabels() throws {
        let handle = try waitFor("chat-page-anchors-handle", timeout: .seconds(10))
        guard handle.value == "folded" else { return }
        try hover(handle)
        try waitUntil(timeout: .seconds(5), "Hovering the handle slides the page labels out.") {
            try self.query("chat-page-anchors-handle")?.value != "folded"
        }
    }

    fileprivate func openReturnedParallelPage(_ id: String, title: String) throws {
        try revealChatPageLabels()
        _ = try waitFor("chat-page-anchor-\(id)", timeout: .seconds(10))
        try pressSettled("chat-page-anchor-\(id)")
        try waitUntil(timeout: .seconds(15), "Selecting the returned page shows its transcript separator.") {
            self.chatPageSeparatorIsVisible(title)
        }
    }

    // case-contract: test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder | The standalone chat can ask a question in parallel: the CLI's chat bubble send, and in the chat the Send in parallel button beside Send, put the message on a new page of its own that runs in a parallel bubble, its own conversation with a fresh provider session that opens like a New page turn, while the chat itself stays free: a message sent in the chat while the bubble answers runs and finishes there at once. chat bubble list reports the bubble with its question, whether it is still answering, and the chat's turn that was last when it was sent; in the app the bubble floats out of the chat sidebar's right edge, below the board header, showing its question and a spinner, and the chat shows a small placeholder with the question where the bubble's page will return. Once answered, the bubble shows it is done and opens into a larger view of its own conversation, where a follow-up continues the bubble's page in the same provider session. Closing it removes the bubble and its placeholder and inserts the bubble's page, all its turns together, into the chat at that spot, keeping the chat's order by time without splitting a page: right after the turn that was last when it was sent, unless the chat went on with that turn's page, in which case it returns above that page, and never at or after the chat's current page. So a bubble sent on the current page returns above it, a bubble whose page the chat went on with and then left for a new page returns above that earlier page, and a bubble sent at the end of a page the chat then left returns between the two. The returned page belongs to the chat, is listed among the chat's pages in that place, its messages are filed on it, the page labels show it there and jumping to its label shows its window. Bubbles, placement and the merge are Playhouse-owned, and the bubble's turns run through the standalone chat's provider-neutral New page path, so one representative provider (Claude) covers the case. The standalone chat shows a native Claude suggestion. Its parallel bubble omits --prompt-suggestions.
    func test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder() throws {
        typealias P = ParallelChat
        let environment = try installClaudeFixture(named: "claude-fixture-ui-parallel-bubbles")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")
        try waitUntil(timeout: .seconds(15), "The empty main chat should finish loading before typing.") { try self.modelPrompt() != nil }

        func fixtureTurns(endingWith prompt: String) -> [[String: Any]] {
            fixtureHistoryTurns(URL(fileURLWithPath: executable)).filter {
                let text = ($0["userText"] as? String) ?? ""
                return text.hasSuffix(prompt) && !text.hasPrefix("Classify the latest user message")
            }
        }
        /// Sends from the chat and waits for the chat itself to finish, whatever bubbles still run.
        func sendInChat(_ prompt: String, expecting texts: [String]) throws {
            try clickChatComposer()
            try type(prompt)
            try click(unwrap(chatSidebarElement("send-message-button"), "Send"))
            try waitUntil(timeout: .seconds(30), "The chat turn \(prompt) should finish: \(parallelHistoryTexts(chatID))") {
                self.parallelHistoryTexts(chatID) == texts && self.chatSidebarElement("pause-response-button") == nil
            }
        }
        func historyMessages() -> [[String: Any]] {
            (try? cli(["conversation", "history", chatID]))?["messages"] as? [[String: Any]] ?? []
        }
        func closeOf(_ prompt: String) throws -> AccessibleElement {
            var close: AccessibleElement?
            try waitUntil(timeout: .seconds(15), "The bubble \(prompt) has its close button.") {
                close = self.parallelBubbleClose(prompt)
                return close != nil
            }
            return try unwrap(close, "close of \(prompt)")
        }

        try sendInChat(P.jupiterPrompt, expecting: [P.jupiterPrompt, P.jupiterAnswer])
        try waitForPromptSuggestionChip37(Self.nativePromptSuggestion)
        try assert(storedPromptSuggestion37(chatID)?["source"] as? String == "native", "Standalone chat receives native suggestions.")
        try attach("Standalone Claude suggestion")
        let jupiterPageID = try unwrap((try cli(["chat", "status"])["activePage"] as? [String: Any])?["id"] as? String, "Jupiter page")
        let firstJupiterTurn = try unwrap(historyMessages().last?["turnID"] as? String, "first Jupiter turn")

        // Send in parallel: the bubble floats right of the chat with a spinner, and the chat keeps
        // a placeholder where its page will return: above the current page.
        try Data("Hold the salad bubble.\n".utf8).write(to: URL(fileURLWithPath: executable + ".hold-parallel-salad-lunch"))
        try sendInParallelFromChat(P.saladPrompt, captureComposer: true)
        try waitUntil(timeout: .seconds(30), "The parallel turn is held.") {
            FileManager.default.fileExists(atPath: executable + ".parallel-salad-lunch-active")
        }
        try waitUntil(timeout: .seconds(10), "The bubble shows its question.") { self.parallelBubbleButton(P.saladPrompt) != nil }
        let saladClose = try closeOf(P.saladPrompt)
        let salad = try unwrap(parallelBubbleButton(P.saladPrompt), "salad bubble")
        let sidebar = try waitFor("chat-sidebar")
        try assert(salad.left >= sidebar.right, "The bubble floats out of the chat's right edge: \(salad.bounds) \(sidebar.bounds)")
        let header = try waitFor("name:Kanban header")
        try assert(salad.top >= header.bottom, "The bubble floats below the board header: bubble=\(salad.bounds) header=\(header.bounds)")
        let progress = try waitFor("parallel-chat-bubble-progress", timeout: .seconds(5))
        try assert(salad.value == "Answering", "The answering bubble reads Answering: \(salad)")
        try assert(!saladClose.enabled, "A bubble that is still answering can't close.")
        let composer = try waitInside("chat-sidebar", "message-composer")
        try assert((composer.value ?? composer.text ?? "").isEmpty, "The question leaves the composer: \(composer)")
        let listed = try unwrap(parallelBubbles().first, "listed bubble")
        try assert(listed["prompt"] as? String == P.saladPrompt, "chat bubble list reports the question.")
        try assert(listed["isRunning"] as? Bool == true, "chat bubble list reports the bubble still answering.")
        try assert(listed["anchorTurnID"] as? String == firstJupiterTurn, "The bubble returns relative to the chat's last turn when it was sent.")
        let saladID = try unwrap(listed["id"] as? String, "salad bubble ID")
        var placeholder = try revealInChatTranscript("The salad placeholder") { self.parallelPlaceholder(P.saladPrompt) }
        try waitUntil(timeout: .seconds(10), "The placeholder sits above the chat's current page, where the bubble's page will return.") {
            guard let placeholder = self.parallelPlaceholder(P.saladPrompt), let first = self.parallelChatMessages(P.jupiterPrompt).first else { return false }
            return placeholder.bottom < first.top
        }
        placeholder = try revealInChatTranscript("The salad placeholder") { self.parallelPlaceholder(P.saladPrompt) }
        try attach("parallel-bubble-1-running-with-placeholder")
        try attachRegionScreenshot([salad, progress], named: "parallel-bubble-1-running-close-up")
        try attachRegionScreenshot([placeholder], named: "parallel-bubble-1-placeholder-element", padding: 0)
        if let jupiter = parallelChatMessages(P.jupiterPrompt).first {
            try attachRegionScreenshot([placeholder, jupiter], named: "parallel-bubble-1-placeholder-close-up")
        }

        // The chat answers at once while the bubble is still running, and the placeholder stays
        // above the page the chat goes on with.
        try sendInChat(P.jupiterPrompt, expecting: [P.jupiterPrompt, P.jupiterAnswer, P.jupiterPrompt, P.jupiterAnswer])
        try assert(try query("parallel-chat-bubble-progress") != nil, "The bubble still answers.")
        try waitUntil(timeout: .seconds(10), "The chat shows both of its answers while the bubble answers.") {
            self.parallelChatMessages(P.jupiterAnswer).count == 2
        }
        try revealInChatTranscript("The salad placeholder") { self.parallelPlaceholder(P.saladPrompt) }
        try waitUntil(timeout: .seconds(10), "The placeholder stays above the page's first turn.") {
            guard let placeholder = self.parallelPlaceholder(P.saladPrompt), let first = self.parallelChatMessages(P.jupiterPrompt).first else { return false }
            return placeholder.bottom < first.top
        }

        touch(executable + ".parallel-salad-lunch-release")
        _ = try waitFor("parallel-chat-bubble-done", timeout: .seconds(30))
        try waitUntil(timeout: .seconds(10), "The answered bubble can close and reads Answered.") {
            self.parallelBubbleClose(P.saladPrompt)?.enabled == true && self.parallelBubbleButton(P.saladPrompt)?.value == "Answered"
        }
        let fresh = try unwrap(fixtureTurns(endingWith: P.saladPrompt).last, "salad turn")
        let arguments = try unwrap(fresh["arguments"] as? [String], "bubble arguments")
        try assert(!arguments.contains("--prompt-suggestions"), "Parallel bubbles omit suggestions.")
        let jupiterSession = try unwrap(fixtureTurns(endingWith: P.jupiterPrompt).last?["sessionID"] as? String, "Jupiter session")
        try assert(fresh["resumed"] as? Bool == false, "The bubble starts a provider session of its own.")
        try assert(fresh["sessionID"] as? String != jupiterSession, "The bubble's session is not the chat's.")

        // The answered bubble opens into its own conversation; a follow-up stays on its page.
        try click(unwrap(parallelBubbleButton(P.saladPrompt), "salad bubble"))
        _ = try waitFor("parallel-chat-panel", timeout: .seconds(10))
        func panelShows(_ text: String) -> Bool {
            ((try? queryInside("parallel-chat-panel", id: "assistant-message-*")) ?? []).contains { $0.label.contains(text) || $0.name.contains(text) }
        }
        try waitUntil(timeout: .seconds(15), "The larger view shows the bubble's answer.") { panelShows(P.saladAnswer) }
        _ = try waitInside("parallel-chat-panel", "message-composer")
        try assert(parallelPanelElement("composer-send-in-parallel-button") == nil, "A bubble doesn't open bubbles of its own.")
        try waitUntil(timeout: .seconds(10), "The expanded page shows its page header.") {
            self.parallelPanelElement("back-to-board-button") != nil && self.parallelPanelElement("task-view-title") != nil
        }
        let back = try unwrap(parallelPanelElement("back-to-board-button"), "back")
        try assert(back.name == "Back to the bubble" || back.label == "Back to the bubble", "The back button reads Back to the bubble: \(back)")
        for identifier in ["parallel-chat-panel-title", "parallel-chat-panel-collapse", "parallel-chat-panel-close"] {
            try assert(parallelPanelElement(identifier) == nil, "The expanded page uses only its page header: \(identifier)")
        }
        try attach("parallel-bubble-page-navigation")
        try attach("parallel-bubble-page-navigation-detail", elementID: "parallel-chat-panel")
        try click(back)
        try waitUntil(timeout: .seconds(10), "Back returns to the bubble and keeps its placeholder.") {
            try self.query("parallel-chat-panel") == nil && self.parallelBubbleButton(P.saladPrompt) != nil && self.parallelPlaceholder(P.saladPrompt) != nil
        }
        try click(unwrap(parallelBubbleButton(P.saladPrompt), "salad bubble"))
        let panelComposer = try waitInside("parallel-chat-panel", "message-composer")
        try click(panelComposer)
        try type(P.dressingPrompt)
        try click(waitInside("parallel-chat-panel", "send-message-button"))
        try waitUntil(timeout: .seconds(30), "The follow-up continues the bubble's conversation.") {
            self.parallelHistoryTexts(saladID) == [P.saladPrompt, P.saladAnswer, P.dressingPrompt, P.dressingAnswer]
        }
        try waitUntil(timeout: .seconds(15), "The larger view shows the follow-up's answer.") { panelShows(P.dressingAnswer) }
        let followUp = try unwrap(fixtureTurns(endingWith: P.dressingPrompt).last, "follow-up turn")
        try assert(followUp["resumed"] as? Bool == true, "The follow-up resumes the bubble's session.")
        try assert(followUp["sessionID"] as? String == fresh["sessionID"] as? String, "The follow-up keeps the bubble's session.")
        try attach("parallel-bubble-3-follow-up")
        try click(waitInside("parallel-chat-panel", "back-to-board-button"))
        try waitUntil(timeout: .seconds(15), "The answered page returns to a bubble with an available close action.") {
            try self.query("parallel-chat-panel") == nil && self.parallelBubbleClose(P.saladPrompt)?.enabled == true
        }
        var lastClose: AccessibleElement?
        try waitUntil(timeout: .seconds(5), "The close button settles.") {
            let current = self.parallelBubbleClose(P.saladPrompt)
            defer { lastClose = current }
            return current != nil && current == lastClose
        }

        // Closing the bubble returns the page above the page the chat kept adding to.
        try click(unwrap(parallelBubbleClose(P.saladPrompt), "salad close"))
        try waitUntil(timeout: .seconds(20), "The bubble, its larger view and its placeholder go away.") {
            self.parallelBubbleButton(P.saladPrompt) == nil && self.parallelPlaceholder(P.saladPrompt) == nil && ((try? self.query("parallel-chat-panel")) ?? nil) == nil
        }
        let saladTexts = [P.saladPrompt, P.saladAnswer, P.dressingPrompt, P.dressingAnswer]
        try waitUntil(timeout: .seconds(20), "The bubble's page returns above the chat's page: \(parallelHistoryTexts(chatID))") {
            self.parallelHistoryTexts(chatID) == saladTexts + [P.jupiterPrompt, P.jupiterAnswer, P.jupiterPrompt, P.jupiterAnswer]
        }
        try assert(parallelBubbles().isEmpty, "No bubble is left.")
        let pages = parallelChatPages()
        let saladPage = try unwrap(pages.first { $0["title"] as? String == "Salad lunch" }, "Salad lunch page")
        let saladPageID = try unwrap(saladPage["id"] as? String, "Salad page ID")
        try assert(saladPage["chatID"] as? String == "default", "The returned page belongs to the chat.")
        try assert(pages.compactMap { $0["id"] as? String } == [jupiterPageID, saladPageID], "The returned page is listed below the chat's page.")

        // The page labels list it above the chat's page, and jumping to it shows its window.
        _ = try waitFor("chat-page-anchors-handle", timeout: .seconds(5))
        try revealChatPageLabels()
        try waitUntil(timeout: .seconds(5), "Hovering opens the page labels.") { try self.query("chat-page-anchors-handle")?.value == "open" }
        // Keep the labels open while clicking the bubble stack. Hover-only labels change the
        // sidebar width as the pointer leaves them, moving the stack during a click.
        try pressSettled("chat-page-anchors-handle")
        try waitUntil(timeout: .seconds(5), "Clicking locks the page labels open.") { try self.query("chat-page-anchors-handle")?.value == "locked" }
        let saladLabel = try waitFor("chat-page-anchor-\(saladPageID)", timeout: .seconds(10))
        let jupiterLabel = try waitFor("chat-page-anchor-\(jupiterPageID)", timeout: .seconds(5))
        try assert(saladLabel.midY < jupiterLabel.midY, "The returned page's label sits above the chat's page.")
        try assert(saladLabel.value != "current", "The chat opens on its newest page.")
        try attach("parallel-bubble-4-returned-with-labels")
        try attachRegionScreenshot([saladLabel, jupiterLabel], named: "parallel-bubble-4-labels-close-up")
        try attach("parallel-bubble-4-returned-label-element", elementID: "chat-page-anchor-\(saladPageID)")
        try pressSettled("chat-page-anchor-\(saladPageID)")
        try waitUntil(timeout: .seconds(15), "Jumping to the returned page shows it from its first message.") {
            guard let prompt = self.parallelChatMessages(P.saladPrompt).first,
                  let viewport = self.chatSidebarElement("conversation-scroll-view") else { return false }
            return (try self.query("chat-page-anchor-\(saladPageID)"))?.value == "current" && self.chatPageSeparatorIsVisible("Salad lunch")
                && prompt.bottom > viewport.top && prompt.top < viewport.bottom
        }
        try waitUntil(timeout: .seconds(10), "The returned page displays its question and answer in order.") {
            guard let prompt = self.parallelChatMessages(P.saladPrompt).first, let reply = self.parallelChatMessages(P.saladAnswer).first,
                  let viewport = self.chatSidebarElement("conversation-scroll-view") else { return false }
            return prompt.bottom < reply.top && reply.bottom > viewport.top && reply.top < viewport.bottom
        }
        try attach("parallel-bubble-4-jumped-to-returned-page")

        // A bubble whose page the chat goes on with and then leaves returns above that page; a
        // bubble sent at the end of a page the chat then leaves returns between the two pages.
        try revealChatPageLabels()
        _ = try waitFor("chat-page-anchor-\(jupiterPageID)", timeout: .seconds(5))
        try pressSettled("chat-page-anchor-\(jupiterPageID)")
        try waitUntil(timeout: .seconds(10), "The Jupiter page is current.") { try self.query("chat-page-anchor-\(jupiterPageID)")?.value == "current" }
        try sendInParallelFromChat(P.soupPrompt)
        try waitUntil(timeout: .seconds(10), "The soup bubble shows.") { self.parallelBubbleButton(P.soupPrompt) != nil }
        try waitUntil(timeout: .seconds(30), "The soup bubble answers.") { self.parallelBubbles().first?["isRunning"] as? Bool == false }
        let jupiterTexts = Array(repeating: [P.jupiterPrompt, P.jupiterAnswer], count: 3).flatMap { $0 }
        try sendInChat(P.jupiterPrompt, expecting: saladTexts + jupiterTexts)
        try sendInParallelFromChat(P.tacoPrompt)
        try waitUntil(timeout: .seconds(10), "The taco bubble shows.") { self.parallelBubbleButton(P.tacoPrompt) != nil }
        try waitUntil(timeout: .seconds(30), "The taco bubble answers.") {
            let bubbles = self.parallelBubbles()
            return bubbles.count == 2 && bubbles.allSatisfy { $0["isRunning"] as? Bool == false }
        }
        try click(waitInside("chat-sidebar", "new-chat-page-button", timeout: .seconds(10)))
        try sendInChat(P.pastaPrompt, expecting: saladTexts + jupiterTexts + [P.pastaPrompt, P.pastaAnswer])
        // At the bottom, the taco placeholder sits between the page it was sent at the end of
        // and the new page.
        let tacoPlaceholder = try revealInChatTranscript("The taco placeholder") { self.parallelPlaceholder(P.tacoPrompt) }
        try waitUntil(timeout: .seconds(15), "The taco placeholder sits between the two pages.") {
            guard let taco = self.parallelPlaceholder(P.tacoPrompt), let lastJupiterAnswer = self.parallelChatMessages(P.jupiterAnswer).last,
                  let pasta = self.parallelChatMessages(P.pastaPrompt).first else { return false }
            return taco.top > lastJupiterAnswer.bottom && taco.bottom < pasta.top
        }
        if let pasta = parallelChatMessages(P.pastaPrompt).first {
            try attachRegionScreenshot([tacoPlaceholder, pasta], named: "parallel-bubble-5-taco-placeholder-close-up")
        }
        // Jumping to the page the chat went on with shows the soup placeholder above it.
        try revealChatPageLabels()
        _ = try waitFor("chat-page-anchor-\(jupiterPageID)", timeout: .seconds(10))
        try pressSettled("chat-page-anchor-\(jupiterPageID)")
        try waitUntil(timeout: .seconds(15), "The soup placeholder sits above the page the chat went on with.") {
            guard let soup = self.parallelPlaceholder(P.soupPrompt), let firstJupiter = self.parallelChatMessages(P.jupiterPrompt).first else { return false }
            return (try self.query("chat-page-anchor-\(jupiterPageID)"))?.value == "current" && soup.bottom < firstJupiter.top
        }
        try attach("parallel-bubble-5-soup-placeholder-above-page")
        // Unlock and fold the labels, whose extra width would otherwise move the bubbles.
        try assert(try query("chat-page-anchors-handle")?.value == "locked", "The labels are still locked open from the jump above.")
        try pressSettled("chat-page-anchors-handle")
        try waitUntil(timeout: .seconds(5), "Clicking the locked handle unlocks the labels.") { try self.query("chat-page-anchors-handle")?.value != "locked" }
        try hover(waitInside("chat-sidebar", "message-composer"))
        try waitUntil(timeout: .seconds(5), "Moving off the unlocked labels folds them.") { try self.query("chat-page-anchors-handle")?.value == "folded" }
        for prompt in [P.soupPrompt, P.tacoPrompt] {
            var last: AccessibleElement?
            try waitUntil(timeout: .seconds(10), "The \(prompt) close button is enabled and settled.") {
                let current = self.parallelBubbleClose(prompt)
                defer { last = current }
                return current?.enabled == true && current == last
            }
            try click(unwrap(last, "close of \(prompt)"))
            try waitUntil(timeout: .seconds(20), "Closing \(prompt) returns its page.") { self.parallelBubbleButton(prompt) == nil }
        }
        try waitUntil(timeout: .seconds(20), "No bubble or placeholder is left.") {
            self.parallelBubbles().isEmpty && self.parallelPlaceholder(P.soupPrompt) == nil && self.parallelPlaceholder(P.tacoPrompt) == nil
        }
        try waitUntil(timeout: .seconds(20), "Both pages return to their spots: \(parallelHistoryTexts(chatID))") {
            self.parallelHistoryTexts(chatID) == saladTexts + [P.soupPrompt, P.soupAnswer] + jupiterTexts
                + [P.tacoPrompt, P.tacoAnswer, P.pastaPrompt, P.pastaAnswer]
        }
        let finalPages = parallelChatPages()
        let titles = finalPages.compactMap { $0["title"] as? String }
        try assert(titles.count == 5, "The chat has five pages: \(titles)")
        try assert(titles[0] == "Pasta dinner" && titles[1] == "Taco breakfast", "The newest pages come first: \(titles)")
        try assert(finalPages[2]["id"] as? String == jupiterPageID, "The Jupiter page sits between them.")
        try assert(Array(titles[3...]) == ["Soup supper", "Salad lunch"], "The earlier bubbles' pages follow: \(titles)")
        let tacoPageID = try unwrap(finalPages[1]["id"] as? String, "taco page ID")
        try openReturnedParallelPage(tacoPageID, title: "Taco breakfast")
        try attach("parallel-bubble-6-returned-in-order")
    }

    // case-contract: test_parallel_chat_bubble_close_refused_while_generating | A parallel bubble cannot close while it is still answering: chat bubble close is invalid_transition, and in the app the bubble's close button is disabled while its spinner shows, so the bubble, its placeholder and its unfinished page stay where they are, and the chat lists no new page; once the answer arrives the same close succeeds. An unknown bubble is not_found, and a parallel send without a message is invalid_argument and opens no bubble. The close check reads Playhouse's own turn reservation, so one representative provider (Claude) covers the case.
    func test_parallel_chat_bubble_close_refused_while_generating() throws {
        typealias P = ParallelChat
        let environment = try installClaudeFixture(named: "claude-fixture-ui-parallel-refused")
        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "Claude fixture")
        _ = try runCLI(["settings", "set-default-provider", "claude"])
        _ = try runCLI(["settings", "clear-parent"])
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        let chatID = try unwrap(try cli(["chat", "open"])["id"] as? String, "chat ID")

        // An empty composer offers no parallel send, and the CLI refuses an empty one.
        let parallel = try waitInside("chat-sidebar", "composer-send-in-parallel-button", timeout: .seconds(10))
        try assert(!parallel.enabled, "Send in parallel needs a message.")
        let empty = try runCLI(["chat", "bubble", "send", "--message", "   "], expectedStatus: 2)
        try assert((empty["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "An empty parallel send is invalid_argument.")
        let unknown = try runCLI(["chat", "bubble", "close", UUID().uuidString], expectedStatus: 3)
        try assert((unknown["error"] as? [String: Any])?["code"] as? String == "not_found", "An unknown bubble is not_found.")
        try assert(parallelBubbles().isEmpty, "No bubble is listed.")
        try assert(try query("parallel-chat-bubble") == nil, "No bubble opens.")

        try Data("Hold the salad bubble.\n".utf8).write(to: URL(fileURLWithPath: executable + ".hold-parallel-salad-lunch"))
        try sendInParallelFromChat(P.saladPrompt)
        try waitUntil(timeout: .seconds(30), "The parallel turn is held.") {
            FileManager.default.fileExists(atPath: executable + ".parallel-salad-lunch-active")
        }
        try waitUntil(timeout: .seconds(10), "The bubble shows its question.") { self.parallelBubbleButton(P.saladPrompt) != nil }
        // The real bubble, with its close button, replaces the one shown while the send starts.
        try waitUntil(timeout: .seconds(15), "The bubble has its close button.") { self.parallelBubbleClose(P.saladPrompt) != nil }
        let close = try unwrap(parallelBubbleClose(P.saladPrompt), "close")
        let salad = try unwrap(parallelBubbleButton(P.saladPrompt), "salad bubble")
        try assert(try query("parallel-chat-bubble-progress") != nil, "The bubble shows its spinner.")
        try assert(salad.value == "Answering", "The bubble reads Answering: \(salad)")
        try assert(!close.enabled, "The close button is disabled while the bubble answers.")
        try assert(!salad.enabled, "A bubble that is still answering doesn't open yet.")
        try click(close)
        let bubbleID = try unwrap(parallelBubbles().first?["id"] as? String, "bubble ID")
        let refused = try runCLI(["chat", "bubble", "close", bubbleID], expectedStatus: 1)
        try assert((refused["error"] as? [String: Any])?["code"] as? String == "invalid_transition", "Closing an answering bubble is invalid_transition.")
        try assert(parallelBubbleButton(P.saladPrompt) != nil, "The bubble stays.")
        try assert(parallelPlaceholder(P.saladPrompt) != nil, "Its placeholder stays.")
        try assert(parallelBubbles().compactMap { $0["id"] as? String } == [bubbleID], "The bubble is still listed.")
        try assert(parallelChatPages().isEmpty, "The chat lists no new page.")
        try attach("parallel-bubble-close-disabled-while-answering")
        try attachRegionScreenshot([salad, close], named: "parallel-bubble-close-disabled-close-up")

        touch(executable + ".parallel-salad-lunch-release")
        try waitUntil(timeout: .seconds(30), "The close button turns on once the bubble answers.") {
            self.parallelBubbleClose(P.saladPrompt)?.enabled == true
        }
        try click(unwrap(parallelBubbleClose(P.saladPrompt), "close"))
        try waitUntil(timeout: .seconds(20), "The answered bubble closes.") {
            self.parallelBubbleButton(P.saladPrompt) == nil && self.parallelBubbles().isEmpty
        }
        try waitUntil(timeout: .seconds(20), "The bubble's page returns to the chat.") {
            self.parallelHistoryTexts(chatID) == [P.saladPrompt, P.saladAnswer]
        }
        let returnedPages = parallelChatPages()
        try assert(returnedPages.count == 1, "The chat lists the returned page.")
        let returnedPageID = try unwrap(returnedPages.first?["id"] as? String, "returned page")
        try assert(restartChatPageTexts(returnedPageID, environment: environment) == [P.saladPrompt, P.saladAnswer],
                   "The returned page holds the bubble's messages.")
    }

    // case-contract: test_parallel_chat_bubbles_persist_across_restart | Open parallel bubbles survive a restart: after the bridge daemon is killed while one bubble is still answering and another has answered (in the app, after a relaunch), chat bubble list still reports both with their questions and the chat turn each returns after, and the app shows both bubbles again with their placeholders. The new daemon follows the bubble turn that was running and files it on the bubble's own page, named by its close-turn, never on a page of the chat, which keeps its own messages. Both bubbles then close into place above the chat's current page, oldest first, with all their messages. The bubble is a standalone chat conversation of its own, so it recovers through the chat's provider-neutral restart path; one representative provider (Claude) covers the case.
    func test_parallel_chat_bubbles_persist_across_restart() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat()
        let mainQuestion = "Name a moon of Mars."
        _ = try sendFiledRestartChatTurn(executable, mainQuestion, environment: environment)
        let mainPageID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "main page")
        let mainTexts = [mainQuestion, "Before restart.", "After restart."]

        // One bubble answers before the restart.
        let hikeQuestion = "Plan a weekend hike."
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        try sendInParallelFromChat(hikeQuestion)
        try waitUntil(timeout: .seconds(20), "The first bubble's turn runs.") { FileManager.default.fileExists(atPath: executable + ".reattach-ready") }
        try closeHeldChatTurn(executable, newTitle: "Weekend hike")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(30), "The first bubble answers.") {
            let bubbles = self.parallelBubbles(environment: environment)
            return bubbles.count == 1 && bubbles[0]["isRunning"] as? Bool == false
                && self.agentManifest(kind: "claude", service: environment) == nil
        }

        // The other is still answering when the app closes and its daemon dies.
        let packingQuestion = "Write a packing list for the hike."
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        try sendInParallelFromChat(packingQuestion)
        try waitUntil(timeout: .seconds(20), "The second bubble's turn runs before the daemon dies.") {
            FileManager.default.fileExists(atPath: executable + ".reattach-ready")
        }
        try waitUntil(timeout: .seconds(10), "The running bubble shows.") { self.parallelBubbleButton(packingQuestion) != nil }
        try attach("parallel-bubbles-restart-1-before")
        try assert(terminateAppAndWait(), "The app quits.")
        try killDaemon(environment: environment)

        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        let bubbles = parallelBubbles(environment: environment)
        try assert(bubbles.compactMap { $0["prompt"] as? String } == [hikeQuestion, packingQuestion], "Both bubbles are listed after the restart: \(bubbles)")
        try assert(bubbles.allSatisfy { $0["anchorTurnID"] as? String != nil }, "Each bubble keeps the chat turn it returns after.")
        try waitUntil(timeout: .seconds(15), "The answered bubble is back after the relaunch.") { self.parallelBubbleButton(hikeQuestion) != nil }
        try waitUntil(timeout: .seconds(15), "The running bubble is back after the relaunch.") { self.parallelBubbleButton(packingQuestion) != nil }
        try waitUntil(timeout: .seconds(10), "The answered bubble shows it is done.") { self.parallelBubbleButton(hikeQuestion)?.value == "Answered" }
        try assert(parallelBubbleButton(packingQuestion)?.value == "Answering", "The followed bubble still shows its spinner.")
        try revealInChatTranscript("The hike placeholder") { self.parallelPlaceholder(hikeQuestion) }
        try waitUntil(timeout: .seconds(10), "Both placeholders show in the chat's viewport.") {
            guard let viewport = self.chatSidebarElement("conversation-scroll-view"),
                  let hike = self.parallelPlaceholder(hikeQuestion), let packing = self.parallelPlaceholder(packingQuestion) else { return false }
            return [hike, packing].allSatisfy { $0.top >= viewport.top && $0.bottom <= viewport.bottom }
        }
        try attach("parallel-bubbles-restart-2-restored")

        let packingID = try unwrap(bubbles[1]["id"] as? String, "packing bubble")
        try closeHeldChatTurn(executable, newTitle: "Packing list")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(40), "The followed bubble turn finishes.") {
            self.parallelHistoryTexts(packingID, environment: environment).contains("After restart.")
        }
        try waitUntil(timeout: .seconds(40), "The followed bubble answers.") {
            self.parallelBubbles(environment: environment).last?["isRunning"] as? Bool == false
        }
        try assert(parallelChatPages(environment: environment).compactMap { $0["id"] as? String } == [mainPageID],
                   "The followed bubble turn is never filed on a page of the chat.")
        try assert(restartChatPageTexts(mainPageID, environment: environment) == mainTexts, "The chat's page keeps its own messages.")

        for question in [hikeQuestion, packingQuestion] {
            try waitUntil(timeout: .seconds(15), "The \(question) bubble can close.") { self.parallelBubbleClose(question)?.enabled == true }
            try click(unwrap(parallelBubbleClose(question), "close of \(question)"))
            try waitUntil(timeout: .seconds(20), "The \(question) bubble closes.") { self.parallelBubbleButton(question) == nil }
        }
        try waitUntil(timeout: .seconds(20), "Both bubbles return above the chat's page, oldest first.") {
            self.parallelHistoryTexts(chatID, environment: environment) == [
                hikeQuestion, "Before restart.", "After restart.",
                packingQuestion, "Before restart.", "After restart.",
            ] + mainTexts
        }
        let pages = parallelChatPages(environment: environment)
        try assert(Array(pages.compactMap { $0["title"] as? String }.dropFirst()) == ["Packing list", "Weekend hike"],
                   "The returned pages follow the chat's page: \(pages)")
        let packingPageID = try unwrap(pages.first { $0["title"] as? String == "Packing list" }?["id"] as? String, "packing page")
        try assert(restartChatPageTexts(packingPageID, environment: environment) == [packingQuestion, "Before restart.", "After restart."],
                   "The packing page holds the followed turn.")
        try assert(parallelBubbles(environment: environment).isEmpty, "No bubble is left.")
        try openReturnedParallelPage(packingPageID, title: "Packing list")
        try attach("parallel-bubbles-restart-3-returned")
    }
}

extension LinuxUIFixture {
    static let cases35: [String: LinuxUICase] = [
        "test_claude_goal_runs_native_goal_command": { try $0.test_claude_goal_runs_native_goal_command() },
        "test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder": { try $0.test_parallel_chat_bubble_runs_alongside_and_returns_to_its_placeholder() },
        "test_parallel_chat_bubble_close_refused_while_generating": { try $0.test_parallel_chat_bubble_close_refused_while_generating() },
        "test_parallel_chat_bubbles_persist_across_restart": { try $0.test_parallel_chat_bubbles_persist_across_restart() },
    ]
}
