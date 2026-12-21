import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases21.swift.
extension LinuxUIFixture {
    // case-contract: test_claude_pending_question_recovers_after_provider_process_restarts | Claude's pending AskUserQuestion is persisted and restored from fresh CLI/XPC history after the provider turn ends; the task remains Waiting Response while unanswered, and answering resumes the saved Claude session in In Progress, delivers the answer, stores and shows the prompt that carried it as sent, clears pending state, and returns to Waiting Response. While the recovery turn applying the answer runs, the answered question is no longer pending in history or shown in the reopened conversation, which still shows the question that started it, and the task is In Progress; if that recovery dies mid-turn, the question returns for retry with the task in Waiting Response, and answering again succeeds.
    func test_claude_pending_question_recovers_after_provider_process_restarts() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-restart-question")
        let taskID = try createLaunchTask(title: "Restart-safe Claude question", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Restart-safe Claude question")
        try typeAndSend("Ask a restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))

        try backToBoard()
        try assertTaskVisible("Restart-safe Claude question", inColumn: "Waiting Response")
        try openTask(named: "Restart-safe Claude question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))

        try relaunchApp()
        try openTask(named: "Restart-safe Claude question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The saved question should return after the app and provider process restart.")
        try assert(taskStatus(taskID) == "Waiting Response", "The unanswered question keeps the task in Waiting Response.")
        try backToBoard()
        try assertTaskVisible("Restart-safe Claude question", inColumn: "Waiting Response")
        try openTask(named: "Restart-safe Claude question")
        try writeMarker(executable, "recovery-pause", "Hold the recovery turn open.\n")
        defer { try? writeMarker(executable, "recovery-release", "Release after assertion failure.\n") }
        try selectQuestionOption(identifier: "ai-question-option-question-1-Green")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(15), "The fixture should hold the recovery turn open.") { self.markerExists(executable, "recovery-ready") }
        try waitForAbsence("conversation-user-input-request", timeout: .seconds(5))
        try assert(taskStatus(taskID) == "In Progress", "The recovery turn applying the answer runs In Progress.")
        try attach("Answered question card hidden while its recovery turn runs")
        try backToBoard()
        try openTask(named: "Restart-safe Claude question")
        // The prompt that carries the answer is stored and shown as sent.
        try waitUntil(timeout: .seconds(10), "The reopened conversation should load its saved history, with the answer's prompt as sent.") {
            self.transcriptContains("Answer: Green")
        }
        try assert(transcriptContains("Ask a restart-safe structured question."),
                   "Reopening mid-recovery must still show the conversation the recovery continues.")
        try assert(!transcriptContains("[Private answer sent after restart]"), "The prompt shown as sent is not repeated as a pending stand-in bubble.")
        try assert(!holdsWithin(.seconds(2)) { try self.query("conversation-user-input-request") != nil },
                   "Reopening the task mid-recovery must not bring back the answered question.")
        try assert(try conversationHistory(taskID)["pendingUserInputRequest"] as? [String: Any] == nil, "The answered question is not pending while it is applied.")
        try assert(!transcriptContains("Recovered answer: Green."), "The recovery has not answered yet.")
        try attach("Reopened task mid-recovery keeps the answered question hidden")

        // The recovery's Claude Code process dies mid-turn (agents outlive a daemon restart, so
        // killing the daemon would not end it); the question must come back for retry.
        let recoveryTurn = try unwrap(try diagnosticEvents().last { $0["event"] as? String == "claude.turn.started" }, "claude.turn.started")
        let recoveryPID = try unwrap((recoveryTurn["claudePID"] as? String).flatMap { pid_t($0) }, "claudePID")
        try assert(kill(recoveryPID, SIGKILL) == 0, "The test should stop the Claude Code process running the recovery turn.")
        try waitUntil(timeout: .seconds(5), "The killed recovery process should exit.") { kill(recoveryPID, 0) != 0 || self.isZombie(recoveryPID) }
        for suffix in ["recovery-pause", "recovery-ready"] {
            try? FileManager.default.removeItem(atPath: executable.path + ".\(suffix)")
        }
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        try backToBoard()
        try openTask(named: "Restart-safe Claude question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(taskStatus(taskID) == "Waiting Response", "A recovery interrupted mid-turn leaves the question in Waiting Response.")
        try attach("Question returns for retry after the recovery dies mid-turn")
        try selectQuestionOption(identifier: "ai-question-option-question-1-Green")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(15), "The retried answer should be applied.") { self.transcriptContains("Recovered answer: Green.") }
        try assert(try query("conversation-user-input-request") == nil, "The applied answer clears the question.")
        try assert(transcriptContains("Question: Which color should I use?"), "The retried answer's prompt is shown as sent.")
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(10))
        try attach("Retried answer applied and the question cleared")
    }

    // case-contract: test_claude_pending_plan_mode_question_recovers_in_plan_mode | A Claude AskUserQuestion asked during a Plan mode turn persists its mode; after its provider process ends, answering resumes the saved Claude session in Plan mode rather than silently downgrading to Code mode, relaunching the recovery turn with --permission-mode plan.
    func test_claude_pending_plan_mode_question_recovers_in_plan_mode() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-restart-plan-question")
        let taskID = try createLaunchTask(title: "Restart-safe Claude plan question", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Restart-safe Claude plan question")
        try setPlanMode(true)
        try typeAndSend("Ask a restart-safe structured question.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(5))

        try relaunchApp()
        try openTask(named: "Restart-safe Claude plan question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try assert(windowShows("Which color should I use?"), "The saved question should return after the app and provider process restart.")
        try selectQuestionOption(identifier: "ai-question-option-question-1-Green")
        try submitQuestionAnswers()
        try waitUntil(timeout: .seconds(15), "The answer should be applied.") { self.transcriptContains("Recovered answer: Green.") }
        try assert(try query("conversation-user-input-request") == nil, "The applied answer clears the question.")
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(10))

        let recoveryArguments = try unwrap(fixtureHistoryTurns(executable).last?["arguments"] as? [String], "recovery arguments")
        let permissionModeIndex = try unwrap(recoveryArguments.firstIndex(of: "--permission-mode"),
                                             "The recovered turn must relaunch Claude with an explicit permission mode.")
        try assert(recoveryArguments[permissionModeIndex + 1] == "plan",
                   "The recovered turn must continue in Plan mode, not silently downgrade to Code mode: \(recoveryArguments)")
    }

    // case-contract: test_claude_background_agent_keeps_turn_open_until_resolved | A Claude background Agent/Task call renders a live subagent activity that stays in progress through its launch confirmation and intermediate progress, resolves only once its real completion notification arrives, and keeps the turn open until then instead of settling early. A status-only completion update is not shown as an agent result; the summary-bearing notification is persisted as one normal assistant message in the parent conversation, appears in the visible transcript as the agent's row (named, finished working, with an arrow) rather than a reply bubble, opens the report in the read-only agent window when clicked, and survives fresh CLI/XPC history reads and app reopening without duplication. The agent's window, opened while it runs and again after it finishes, also shows its own work read from its Claude Code sidechain file (found by the meta file naming the launching tool use): its prompt without Claude Code's own reminders, its text, and its tool calls with their input and output, each after the text it followed, ending with its report once as the final answer only after it finishes; a window left open on the running agent updates with that report when the agent finishes, without reopening it. A failed background agent remains inspectable as a failed activity, and its error summary is not added as an assistant result. When a background agent's notification wakes the parent after its result, the turn stays open through that resumed work, including when the last agent finishes while the woken parent is still streaming, and ends only with the parent's next result, keeping its final answer and both agent reports. A failed agent whose notification the running turn already consumed ends the send promptly instead of waiting for a wake. The system prompt Playhouse appends for Claude lets it run shell commands and agents in the foreground or background, forbids only processes detached with & or nohup, says it can end its response while background work runs instead of waiting and must report the outcome only after the background results, and no longer tells it to sleep, keep shell commands in the foreground, or keep its turn open for work it started.
    func test_claude_background_agent_keeps_turn_open_until_resolved() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-background-agent")
        try writeMarker(executable, "background-summary-pause", "Pause after status-only completion.\n")
        defer { try? writeMarker(executable, "background-summary-release", "Release summary notification.\n") }
        let taskID = try createLaunchTask(title: "Claude background agent", provider: "claude")
        // The fixture writes the agent's own work where Claude Code keeps its session files.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: [
            "CLAUDE_CONFIG_DIR": claudeConfig, "PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR": claudeConfig,
        ])
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path]
        try openTask(named: "Claude background agent")
        try typeAndSend("Launch a background agent for this turn.")
        try waitUntil(timeout: .seconds(15), "The fixture should pause after its status-only completion update.") {
            self.markerExists(executable, "background-summary-ready")
        }

        let subagentRowID = "codex-subagent-row-toolu_background_agent"
        let subagentRow = try waitFor(subagentRowID, timeout: .seconds(10))
        try assert(subagentRow.label.contains("started working") || subagentRow.name.contains("started working"),
                   "A background Agent/Task call should render a live subagent row: \(subagentRow)")
        try waitUntil(timeout: .seconds(10), "The parent response should be visible while the background summary notification is still pending.") {
            self.transcriptContains("STARTED")
        }
        try assert(taskStatus(taskID) == "In Progress",
                   "The parent task must remain active after Claude returns its result but before the background summary notification.")
        let reportIdentifier = "agent-report-row-toolu_background_agent"
        try assert(try query(reportIdentifier) == nil, "A status-only completion must not render progress text as the agent result.")
        // The running agent's window shows its own work so far, read from its sidechain file.
        try click(try unwrap(try queryInside(subagentRowID, id: "subagent-row-chevron").first, "the running agent's arrow"))
        _ = try waitFor("subagent-conversation-panel", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "The running agent's window should show the prompt it was given.") { self.agentWindowContains("check something") }
        try assert(agentWindowContains("Checking the fixture README first."), "The running agent's window should show its text.")
        try assert(!agentWindowContains("Fixture reminder"), "Claude Code's own reminders are not part of the agent's work.")
        let agentToolCall = try waitFor("conversation-tool-call-toolu_bg_sub_read", timeout: .seconds(5))
        try assert(!agentWindowContains("Background check finished."), "The report is not shown before the agent finishes.")
        let agentText = try unwrap(try query("assistant-message-msg_bg_sub_1-0"), "The agent's text renders as its own message.")
        try assert(agentToolCall.top >= agentText.bottom - 1, "The agent's tool call sits after the text it followed.")
        // The agent's shell call collapses to its command; expanding shows its purpose, input and output.
        let agentToolCommand = try waitFor("conversation-tool-call-command-toolu_bg_sub_read")
        try assert([agentToolCommand.label, agentToolCommand.value ?? ""].joined(separator: " ").contains("cat README.md"),
                   "The collapsed agent tool call shows the start of its command.")
        try click(waitFor("conversation-tool-call-toggle-toolu_bg_sub_read"))
        let agentToolSummary = try waitFor("conversation-tool-call-summary-toolu_bg_sub_read", timeout: .seconds(5))
        try assert((agentToolSummary.value ?? agentToolSummary.label).hasPrefix("Read the fixture") || agentToolSummary.label.hasPrefix("Read the fixture"),
                   "Expanding the agent's tool call shows its purpose: \(agentToolSummary)")
        _ = try waitFor("conversation-tool-call-input-toolu_bg_sub_read", timeout: .seconds(5))
        try assert(agentWindowContains("cat README.md"), "The agent's tool call shows its input.")
        try assert(agentWindowContains("Fixture README"), "The agent's tool call shows its output.")
        _ = try waitFor("conversation-tool-call-output-toolu_bg_sub_read", timeout: .seconds(5))
        try attach("Claude background agent work while running")
        // The window left open on the running agent updates once it finishes, without reopening it.
        try writeMarker(executable, "background-summary-release", "Release summary notification.\n")
        let agentReport = try waitFor("assistant-message-msg_bg_sub_2-0", timeout: .seconds(15))
        try assert(try query("subagent-conversation-panel") != nil, "The agent window stays open while it updates.")
        try assert(try query("assistant-message-toolu_background_agent-report") == nil,
                   "The report the agent already wrote as its last text is shown once, not added again.")
        let settledToolCall = try waitFor("conversation-tool-call-toolu_bg_sub_read")
        try assert(settledToolCall.bottom <= agentReport.top + 1, "The report follows the agent's earlier work.")
        try attach("Claude background agent window updated with its report")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))
        // The suggestion chip held back under the agent's window shows once it closes, in the composer below the transcript.
        _ = try waitFor("prompt-suggestion-chip", timeout: .seconds(10))
        let transcriptBottom = try waitFor("conversation-scroll-view").bottom
        try assert(try waitFor("chat-composer").top >= transcriptBottom - 1, "The composer, suggestion included, sits below the transcript.")
        // The fixture reports no outcome, so an outcome nudge turn follows at once; each turn
        // that settles folds Worked for closed again. Expand only after everything has settled.
        try waitForStatus(taskID, "Waiting Response")
        try waitForAbsence("pause-response-button", timeout: .seconds(15))
        var expandAttempts = 0
        try waitUntil(timeout: .seconds(15), "The row must resolve to completed only once the real notification arrives, not the launch confirmation.") {
            // The final answer folds agent rows into a collapsed Worked for; expand only when it is actually collapsed.
            if try self.query(subagentRowID) == nil { try self.expandCollapsedWorkedFor(attempts: &expandAttempts) }
            return try self.query(subagentRowID, containing: "finished working") != nil
        }
        let report = try waitFor(reportIdentifier, timeout: .seconds(10))
        let reports = try queryAll(reportIdentifier).filter { $0.width > 0 }
        try assert(reports.count == 1, "The result should appear exactly once in the parent conversation: \(reports)")
        try assert(accessibleLabelOrValue(of: report).contains("Explore finished working"),
                   "The result should appear as the agent's row, not as a reply bubble: \(report)")
        try assert(try query("assistant-message-claude-background-agent-result-toolu_background_agent") == nil,
                   "The agent's report should not render as a parent reply bubble.")
        try assert(!(try queryInside(reportIdentifier, id: "subagent-row-chevron")).isEmpty, "The agent's row should show an arrow that opens it.")
        try assert(try revealInConversation(reportIdentifier), "The agent's report row scrolls fully into view.")
        try attach("Claude background agent report row")
        try click(try unwrap(try queryInside(reportIdentifier, id: "subagent-row-chevron").first, "the report row's arrow"))
        _ = try waitFor("subagent-conversation-panel", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "The agent window should show the agent's report.") { self.agentWindowContains("Background check finished.") }
        try assert(agentWindowContains("Checking the fixture README first."), "The finished agent's window keeps its earlier work.")
        try assert(try query("conversation-tool-call-toolu_bg_sub_read") != nil, "The finished agent's window keeps its tool calls.")
        try attach("Claude background agent report opened")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))

        let history = try conversationHistory(taskID, provider: claudeEnvironment)
        let activities = try unwrap(history["activities"] as? [[String: Any]], "activities")
        let activity = try unwrap(activities.first { $0["childThreadID"] as? String == "toolu_background_agent" }, "background agent activity")
        try assert(activity["status"] as? String == "completed", "The background agent activity completes: \(activity)")
        try assert(activity["backgroundTaskID"] as? String == "bgtask-fixture-1", "The activity keeps its background task ID: \(activity)")
        let launchArguments = try unwrap(fixtureHistoryTurns(executable).first?["arguments"] as? [String], "launch arguments")
        let systemPromptIndex = try unwrap(launchArguments.firstIndex(of: "--append-system-prompt"), "--append-system-prompt")
        let systemPrompt = launchArguments[systemPromptIndex + 1]
        for guidance in [
            "Never detach a process with & or nohup",
            "in the foreground or with the Bash tool's run_in_background",
            "run Agent/Task calls in the foreground or in the background",
            "you can end your response instead of waiting",
            "Report the task outcome only after you have handled every background result",
        ] {
            try assert(systemPrompt.contains(guidance), "Claude should be told how Playhouse handles background agents: \(guidance)")
        }
        for contradiction in ["including long sleeps", "never end your turn while work you started is still running", "Never background a shell command"] {
            try assert(!systemPrompt.contains(contradiction), "Claude must not be told to block on background agents it launched: \(contradiction)")
        }

        try relaunchApp()
        try openTask(named: "Claude background agent")
        _ = try waitFor(reportIdentifier, timeout: .seconds(10))
        try assert(try queryAll(reportIdentifier).filter { $0.width > 0 }.count == 1, "Reopening should not duplicate the result message.")

        try backToBoard()
        let failedTaskID = try createLaunchTask(title: "Claude failed background agent", provider: "claude")
        try openTask(named: "Claude failed background agent")
        try typeAndSend("Launch a background agent failure case.")
        let failedSentAt = Date()
        try waitUntil(timeout: .seconds(15), "The parent's answer should remain visible for a failed agent turn.") {
            self.transcriptContains("The background check failed.")
        }
        // The section is open while the turn runs and folds into Worked for once the answer
        // lands, so expand only when it is actually collapsed.
        var failedExpandAttempts = 0
        try waitUntil(timeout: .seconds(15), "The failed agent row never appeared.") {
            if try self.query(subagentRowID) == nil { try self.expandCollapsedWorkedFor(attempts: &failedExpandAttempts) }
            return try self.query(subagentRowID, containing: "failed") != nil
        }
        try assert(try query(reportIdentifier) == nil, "A failed agent summary must not appear as a successful assistant result.")
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        // The GTK suite's accessibility reads above take longer than the macOS suite's, so the
        // time the send took is read from the daemon's own record of when its turns ended.
        let failedSendEnded = try sendSettledSeconds(taskID: failedTaskID)
        try assert(failedSendEnded < 10,
                   "A notification the running turn already consumed must not hold the turn open for a wake that never comes: \(failedSendEnded) s (observed \(Date().timeIntervalSince(failedSentAt)) s)")
        let failedHistory = try conversationHistory(failedTaskID, provider: claudeEnvironment)
        let failedActivities = try unwrap(failedHistory["activities"] as? [[String: Any]], "activities")
        let failedActivity = try unwrap(failedActivities.first { $0["childThreadID"] as? String == "toolu_background_agent" }, "failed activity")
        try assert(failedActivity["status"] as? String == "failed", "A failed background agent stays a failed activity: \(failedActivity)")
        try assert(!((failedHistory["messages"] as? [[String: Any]] ?? []).contains { $0["phase"] as? String == "subagent_report" }),
                   "A failed agent's error summary is not added as an assistant result.")

        try backToBoard()
        try writeMarker(executable, "background-wake-pause", "Pause after the last notification arrives mid-work.\n")
        defer { try? writeMarker(executable, "background-wake-release", "Release the woken parent's final answer.\n") }
        let wakeTaskID = try createLaunchTask(title: "Claude woken parent", provider: "claude")
        try openTask(named: "Claude woken parent")
        try typeAndSend("Launch background agents wake the parent.")
        try waitUntil(timeout: .seconds(15), "The fixture should pause after the last notification arrives mid-work.") {
            self.markerExists(executable, "background-wake-ready")
        }
        try waitUntil(timeout: .seconds(10), "The woken parent's first answer shows.") { self.transcriptContains("WAKE STARTED") }
        // A fast fixture can stream its first message before the composer swaps Send for Stop.
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        // Settling on the stale earlier result would end the turn right after the last
        // notification; give that regression time to show.
        try assert(!holdsWithin(.seconds(2)) { try self.query("pause-response-button") == nil },
                   "The woken parent's turn must stay active until its next result.")
        try assert(try query("pause-response-button") != nil, "The composer should keep its Stop control visible during resumed work.")
        try attach("Claude woken parent remains active with Stop available")
        try attach("Claude woken parent Stop control", elementID: "pause-response-button")
        try assert(taskStatus(wakeTaskID) == "In Progress", "The woken parent's task stays In Progress.")
        try assert(!transcriptContains("WAKE FINAL"), "The woken parent's final answer has not arrived yet.")
        try writeMarker(executable, "background-wake-release", "Release the woken parent's final answer.\n")
        try waitUntil(timeout: .seconds(15), "The woken parent's final answer should appear once it sends its next result.") {
            self.transcriptContains("WAKE FINAL")
        }
        // The final answer folds the turn's commentary into Worked for; expand it.
        var wakeExpandAttempts = 0
        try waitUntil(timeout: .seconds(10), "Work the woken parent does should be visible.") {
            if self.transcriptContains("WAKE RESUMED") { return true }
            try self.expandCollapsedWorkedFor(attempts: &wakeExpandAttempts)
            return false
        }
        let wakeMessages = try conversationHistory(wakeTaskID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? []
        try assert(wakeMessages.filter { $0["role"] as? String == "assistant" && $0["phase"] as? String != "subagent_report" }.last?["text"] as? String == "WAKE FINAL",
                   "The woken parent's answer is the final answer.")
        try assert(wakeMessages.filter { $0["phase"] as? String == "subagent_report" }.compactMap { $0["text"] as? String }.sorted()
                       == ["Reviewer A finished.", "Reviewer B finished."],
                   "Both agent reports are kept.")
    }

    // case-contract: test_claude_background_shell_keeps_turn_open_through_wake | A Claude Bash call launched with run_in_background stays an in-progress activity after its launch confirmation and keeps the turn open after Claude's result while the shell runs, and still after the shell's notification empties the background task list, until the parent turn Claude Code wakes to deliver that notification sends its own result. The woken turn's answer is the final answer, the outcome it reports moves the task to Review without private outcome reminders, and the shell's completion resolves its activity with the command status without becoming an agent report. When the shell finishes before Claude's first result, so the woken turn starts before that result arrives, the turn waits for both results.
    func test_claude_background_shell_keeps_turn_open_through_wake() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-background-shell")
        func stage(_ name: String) -> String { "background-shell-\(name)" }
        try writeMarker(executable, stage("running-pause"), "Pause while the shell runs.\n")
        try writeMarker(executable, stage("wake-pause"), "Pause before the woken turn.\n")
        defer {
            try? writeMarker(executable, stage("running-release"), "Release.\n")
            try? writeMarker(executable, stage("wake-release"), "Release.\n")
        }
        let taskID = try createLaunchTask(title: "Claude background shell", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude background shell")
        try typeAndSend("Launch a background shell for this turn.")
        try waitUntil(timeout: .seconds(15), "The fixture should pause after Claude's result while the shell runs.") {
            self.markerExists(executable, stage("running-ready"))
        }
        try waitUntil(timeout: .seconds(10), "Claude's first answer shows.") { self.transcriptContains("SHELL STARTED") }
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(taskStatus(taskID) == "In Progress", "The turn must stay active while a background shell runs.")
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path]
        let running = try conversationHistory(taskID, provider: claudeEnvironment)
        let runningShell = try unwrap((running["activities"] as? [[String: Any]])?.first { $0["id"] as? String == "toolu_background_shell" }, "running shell")
        try assert(runningShell["status"] as? String == "inProgress", "The launch confirmation must not resolve a background shell: \(runningShell)")

        try writeMarker(executable, stage("running-release"), "Finish the shell.\n")
        try waitUntil(timeout: .seconds(15), "The fixture should pause between the shell's notification and the woken turn.") {
            self.markerExists(executable, stage("wake-ready"))
        }
        // Settling when the background task list empties would end the turn here; give that regression time to show.
        try assert(!holdsWithin(.seconds(2)) { try self.query("pause-response-button") == nil },
                   "The turn must stay active until the woken turn that delivers the shell's notification reports.")
        try assert(taskStatus(taskID) == "In Progress", "The task stays In Progress until the woken turn reports.")
        try assert(!transcriptContains("SHELL HANDLED"), "The woken turn has not answered yet.")

        try writeMarker(executable, stage("wake-release"), "Start the woken turn.\n")
        try waitUntil(timeout: .seconds(15), "The woken turn's answer should appear as the final answer.") { self.transcriptContains("SHELL HANDLED") }
        try waitForStatus(taskID, "Review", timeout: .seconds(15))
        let history = try conversationHistory(taskID, provider: claudeEnvironment)
        let shell = try unwrap((history["activities"] as? [[String: Any]])?.first { $0["id"] as? String == "toolu_background_shell" }, "shell")
        try assert(shell["status"] as? String == "completed", "The shell resolves: \(shell)")
        try assert(shell["backgroundTaskID"] as? String == "bgshell-fixture-1", "The shell keeps its background task ID: \(shell)")
        try assert((shell["detail"] as? String ?? "").contains("completed (exit code 0)"), "The shell's detail carries its status: \(shell)")
        try assert(shell["backgroundTaskSummary"] as? String == nil, "A shell's status line is not an agent result.")
        let messages = history["messages"] as? [[String: Any]] ?? []
        try assert(!messages.contains { $0["phase"] as? String == "subagent_report" }, "A shell's completion is not an agent report.")
        try assert(messages.filter { $0["role"] as? String == "assistant" }.last?["text"] as? String == "SHELL HANDLED", "The woken turn's answer is final.")

        try backToBoard()
        try FileManager.default.removeItem(atPath: executable.path + ".\(stage("running-pause"))")
        try FileManager.default.removeItem(atPath: executable.path + ".\(stage("wake-pause"))")
        try writeMarker(executable, stage("second-result-pause"), "Pause between the first and the woken turn's results.\n")
        defer { try? writeMarker(executable, stage("second-result-release"), "Release.\n") }
        let earlyID = try createLaunchTask(title: "Claude early background shell", provider: "claude")
        try openTask(named: "Claude early background shell")
        try typeAndSend("Launch a background shell that finishes early.")
        try waitUntil(timeout: .seconds(15), "The fixture should pause between the first result and the woken turn's result.") {
            self.markerExists(executable, stage("second-result-ready"))
        }
        // The turn's running state reaches the window on the runtime feed, separately from the
        // streamed answer, so the answer can show a moment before Stop does.
        try waitUntil(timeout: .seconds(10), "Claude's first answer shows.") { self.transcriptContains("SHELL STARTED") }
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(!holdsWithin(.seconds(2)) { try self.query("pause-response-button") == nil },
                   "The first turn's result must not end the turn while the woken turn that started before it is unfinished.")
        try assert(taskStatus(earlyID) == "In Progress", "The early shell's task stays In Progress.")
        try writeMarker(executable, stage("second-result-release"), "Send the woken turn's result.\n")
        let secondResultSentAt = Date()
        try waitForStatus(earlyID, "Review", timeout: .seconds(20))
        try assert(Date().timeIntervalSince(secondResultSentAt) < 10, "The woken turn's result should settle the turn without waiting for the wake backstop.")
        try waitUntil(timeout: .seconds(10), "The woken turn's answer shows.") { self.transcriptContains("SHELL HANDLED") }
        let earlyMessages = try conversationHistory(earlyID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? []
        try assert(earlyMessages.filter { $0["role"] as? String == "assistant" }.last?["text"] as? String == "SHELL HANDLED", "The woken turn's answer is final.")
        try assert(!fixtureHistoryTurns(executable).contains { ($0["userText"] as? String)?.contains("previous request finished without reporting") == true },
                   "An outcome reported in the woken turn must not trigger private outcome reminders.")
    }

    // case-contract: test_claude_nudged_turn_work_stays_in_conversation | A Claude turn answers while a background review runs, the review's notification arrives right after that answer, and the woken turn adds nothing and reports no outcome; the review's report and the answer both stay in history, the answer once and as the final answer. Playhouse's private status nudge then starts a turn that keeps working, and a message the user steers into it is kept too: its commentary, its shell call, the background suite it launches, that suite's report delivered in a notification-driven woken turn, the screenshot it presents, and its final answer are streamed and recorded in order, and the completed outcome it reports moves the task to Review. Fresh history, a paged history read, and a later ordinary turn all keep that work, with the final report as the latest message before the later turn, while the nudge prompt Playhouse sent is shown once as its own message and no placeholder replaces it.
    func test_claude_nudged_turn_work_stays_in_conversation() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-nudged-work")
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path]
        let staleAnswer = "The task review is approved. Only the UI review is still pending."
        let finalReport = "All checks passed and the screenshot is attached. The work is complete."
        let nudgedCommentary = ["Every review is approved. Running the final check.", "Starting the final suite in the background."]
        try writeMarker(executable, "nudged-steer-pause", "Hold the nudged turn for a steer.\n")
        let taskID = try createLaunchTask(title: "Claude nudged work", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude nudged work")
        try typeAndSend("Wait for the pending UI review.")
        try waitUntil(timeout: .seconds(40), "The private nudge turn should start and wait for a steer.") { self.markerExists(executable, "nudged-steer-ready") }
        let steerResult = try runCLI(["conversation", "steer", taskID, "--message", "Also double check the docs."], extraEnvironment: claudeEnvironment)
        try assert((steerResult["result"] as? [String: Any])?["accepted"] as? Bool == true, "A user can steer the running nudge turn: \(steerResult)")

        try waitForStatus(taskID, "Review", timeout: .seconds(40))
        try waitUntil(timeout: .seconds(15), "The nudged turn's final report should appear in the visible transcript.") { self.transcriptContains(finalReport) }
        // The nudged turn's answer, with its screenshot, is taller than the viewport; read the
        // earlier rows by scrolling up.
        func scrollUpUntilShown(_ text: String) throws -> Bool {
            // The transcript reloads when the turn ends; the earlier rows are briefly absent while it re-renders.
            if holdsWithin(.seconds(5), { self.transcriptContains(text) }) { return true }
            for _ in 0..<20 {
                guard let transcript = try query("conversation-scroll-view") else { return false }
                try scroll(over: transcript, clicks: -6)
                if holdsWithin(.seconds(1), { self.transcriptContains(text) }) { return true }
            }
            return false
        }
        try assert(try scrollUpUntilShown(staleAnswer), "The earlier turn's answer should stay in the transcript.")
        let history = try conversationHistory(taskID, provider: claudeEnvironment)
        let messages = try unwrap(history["messages"] as? [[String: Any]], "messages")
        let assistant = messages.filter { $0["role"] as? String == "assistant" }.map { [($0["phase"] as? String) ?? "", ($0["text"] as? String) ?? ""] }
        try assert(assistant.contains(["subagent_report", "UI review approved."]), "The review report that arrived right after the answer should be kept.")
        try assert(messages.contains { $0["role"] as? String == "user" && $0["text"] as? String == "Also double check the docs." },
                   "The steered message that joined the nudge turn should stay in the conversation.")
        let expected: [[String]] = [
            ["final_answer", staleAnswer],
            ["commentary", nudgedCommentary[0]],
            ["commentary", "STEERED NUDGE: Also double check the docs."],
            ["commentary", nudgedCommentary[1]],
            ["subagent_report", "Final suite passed: all cases green."],
            ["agent_image", "Nudged turn screenshot"],
            ["final_answer", finalReport],
        ]
        let recorded = Array(assistant.filter { $0 != ["subagent_report", "UI review approved."] }.suffix(7))
        try assert(recorded == expected, "The nudged turn's work should be recorded in order after the stale answer: \(recorded)")
        try assert(assistant.filter { $0[1] == staleAnswer } == [["final_answer", staleAnswer]],
                   "The answer recorded before the review's report is kept once, as the final answer.")
        try assert(messages.last?["text"] as? String == finalReport, "The final report is the latest message.")
        let imageID = try unwrap(messages.first { $0["phase"] as? String == "agent_image" }?["id"] as? String, "image message")
        try assert(try scrollTranscriptUntilExists("chat-image-\(imageID)-0") != nil, "The screenshot the nudged turn presented should render.")
        let timeline = (history["timelineActivities"] as? [[String: Any]] ?? []).filter { $0["id"] as? String == "toolu_nudged_check" }
        try assert(timeline.first?["input"] as? String == "echo NUDGED CHECK PASSED", "The nudged turn's shell call should be a timeline row.")
        try assert(try scrollUpUntilShown("ended without reporting a task outcome"), "The nudge Playhouse sent is shown in the transcript.")
        try assertAutomaticMessageBubble(taskID: taskID, containing: "ended without reporting a task outcome")
        try assert(!transcriptContains("Playhouse private outcome"), "No placeholder replaces the nudge.")
        try attach("Claude nudged turn work follows the stale answer")
        try assert(expandLatestWorkedFor(), "The nudged turn's work should collapse into an expandable Worked for summary.")
        _ = try waitFor("codex-activity-row-toolu_nudged_check", timeout: .seconds(10))
        for text in nudgedCommentary {
            try waitUntil(timeout: .seconds(10), "Worked for should list the nudged turn's commentary: \(text)") { self.transcriptContains(text) }
        }
        _ = try waitFor("agent-report-row-toolu_nudged_suite", timeout: .seconds(10))
        try attach("Claude nudged turn Worked for shows its call and agent report")
        let page = try unwrap(try runCLI(["conversation", "history", taskID, "--limit", "3"], extraEnvironment: claudeEnvironment)["result"] as? [String: Any], "page")
        let pageTexts = (page["messages"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "" }
        try assert(pageTexts == ["Final suite passed: all cases green.", "Nudged turn screenshot", finalReport],
                   "A paged read should end on the nudged turn's work: \(pageTexts)")

        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Claude nudged work", inColumn: "Review")
        try attach("Claude nudged task in Review")
        try openTask(named: "Claude nudged work")
        try waitUntil(timeout: .seconds(15), "Reopening keeps the nudged turn's final report.") { self.transcriptContains(finalReport) }
        _ = try waitFor("chat-image-\(imageID)-0", timeout: .seconds(10))
        // The window reopens at the question that started the turn the steer joined; the nudged
        // turn's work sits further down, after the nudge and above the steer.
        try assert(try scrollTranscriptUntilExists("codex-activity-disclosure") != nil, "Reopening shows the nudged turn's work below the nudge.")
        try assert(expandLatestWorkedFor(), "Reopening keeps the nudged turn's Worked for summary.")
        try waitUntil(timeout: .seconds(10), "Reopening keeps the nudged turn's commentary.") { self.transcriptContains(nudgedCommentary[0]) }

        try sendLaterTurnAndAssertNudgedCallInline(taskID: taskID, callID: "toolu_nudged_check", visibleTexts: [finalReport] + nudgedCommentary)
        try assert(try scrollTranscriptUntilExists("chat-image-\(imageID)-0") != nil, "A later turn keeps the nudged turn's screenshot.")
        try attach("Claude nudged turn work after a later turn")
    }

    // case-contract: test_codex_nudged_turn_work_stays_in_conversation | A Codex turn that reports no outcome receives Playhouse's private status nudge, and the nudged turn keeps working, with a message the user steers into it kept too: its commentary, its shell command, and its final answer are streamed and appear in fresh history after the earlier answer, with the shell command as a timeline tool row, and the completed outcome it reports moves the task to Review. Fresh history shows the nudge prompt Playhouse sent exactly once as its own message, with no placeholder replacing it; after a later ordinary turn the earlier nudge stays shown, the later turn's own nudge appears after its message, and no placeholder replaces either. The steered message is recorded inside the nudge turn it joined rather than as a turn of its own, and the transcript shows the turn's work above it and the final answer below it. Commentary sent in the same stdout write as the steer acknowledgement streams after the steered message, renders below it while the turn still runs, and stays after it in fresh history.
    func test_codex_nudged_turn_work_stays_in_conversation() throws {
        let executable = dataDirectory.appendingPathComponent("codex-fixture-nudged-work-success")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: executable)
        codexFixtureExecutable = executable.path
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let codexEnvironment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        try writeMarker(executable, "nudged-steer-pause", "Hold the nudged turn for a steer.\n")
        try writeMarker(executable, "nudged-final-pause", "Hold the nudged turn's final answer.\n")
        let commentary = "Codex is finishing the remaining check after the nudge."
        let finalReport = "Codex finished the remaining check after the nudge. Everything is done."
        let steerText = "Also double check the docs."
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex nudged work", roots: [fixture.primary.path])
        let nudgedTaskID = try taskID(named: "Codex nudged work")
        try openTask(named: "Codex nudged work")
        try typeAndSend("Start the work.")
        try waitUntil(timeout: .seconds(40), "The private nudge turn should start and wait for a steer.") { self.markerExists(executable, "nudged-steer-ready") }
        let steerResult = try runCLI(["conversation", "steer", nudgedTaskID, "--message", steerText], extraEnvironment: codexEnvironment)
        try assert((steerResult["result"] as? [String: Any])?["accepted"] as? Bool == true, "A user can steer the running nudge turn: \(steerResult)")
        try waitUntil(timeout: .seconds(40), "The steered nudge turn keeps working before its final answer.") { self.markerExists(executable, "nudged-final-ready") }
        // The steer came from outside this window, which follows the running turn's stream: what
        // the turn streams after the steer renders below it while the turn still runs.
        _ = try waitFor("pause-response-button", timeout: .seconds(5))
        try assertWorkStaysAboveSteer(steerText, state: "while the steered nudge turn runs")
        var liveCommentary: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The work streamed after the steer shows while the turn runs.") {
            liveCommentary = try self.transcriptMessage(commentary)
            return liveCommentary != nil
        }
        let liveSteer = try unwrap(try transcriptMessage(steerText), "steer bubble")
        try assert(liveSteer.bottom <= (try unwrap(liveCommentary)).top, "Commentary sent with the acknowledgement renders below the steer while the turn runs: steer \(liveSteer.bounds), work \(String(describing: liveCommentary?.bounds))")
        // The earlier turn's answer already settled as a final answer; the work item streamed
        // after the steer must not take its place above the steer, nor repeat it.
        let heldHistory = try conversationHistory(nudgedTaskID, provider: codexEnvironment)
        let earlierAnswer = try unwrap((heldHistory["messages"] as? [[String: Any]])?.first { $0["role"] as? String == "assistant" }?["text"] as? String, "earlier answer")
        var earlierBubble: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The earlier answer stays shown while the steered turn runs.") {
            earlierBubble = try self.transcriptMessage(earlierAnswer)
            return earlierBubble != nil
        }
        try assert(try unwrap(earlierBubble).bottom <= (try unwrap(try transcriptMessage(steerText))).top,
                   "The earlier answer stays above the steer while the turn runs.")
        try assert(try assistantBubbles(labeled: earlierAnswer).count == 1, "The earlier answer is shown once while the steered turn runs.")
        try attach("Codex nudged turn: work after the steer streams below it")
        try writeMarker(executable, "nudged-final-release", "Finish the nudged turn.\n")

        try waitForStatus(nudgedTaskID, "Review", timeout: .seconds(40))
        try waitUntil(timeout: .seconds(15), "The nudged turn's final answer should appear in the visible transcript.") { self.transcriptContains(finalReport) }
        let history = try conversationHistory(nudgedTaskID, provider: codexEnvironment)
        let messages = try unwrap(history["messages"] as? [[String: Any]], "messages")
        let assistant = messages.filter { $0["role"] as? String == "assistant" }.map { [($0["phase"] as? String) ?? "", ($0["text"] as? String) ?? ""] }
        let steer = messages.first { $0["role"] as? String == "user" && $0["text"] as? String == steerText }
        try assert(steer != nil, "The steered message that joined the nudge turn should stay in the conversation.")
        let nudge = messages.first { $0["role"] as? String == "user" && (($0["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:") }
        let steerIndex = try unwrap(messages.firstIndex { $0["role"] as? String == "user" && $0["text"] as? String == steerText }, "recorded steer")
        let commentaryIndex = try unwrap(messages.firstIndex { $0["role"] as? String == "assistant" && $0["text"] as? String == commentary }, "recorded commentary")
        try assert(steerIndex < commentaryIndex, "The recorded commentary stays after the steer.")
        try assert(steer?["turnID"] as? String != nil, "The steer is recorded in a turn.")
        try assert(steer?["turnID"] as? String == nudge?["turnID"] as? String,
                   "The steered message is recorded inside the nudge turn it joined, not as a turn of its own.")
        var steerBubble: AccessibleElement?, finalBubble: AccessibleElement?, work: AccessibleElement?
        try waitUntil(timeout: .seconds(10), "The steer, the final answer and the turn's work are shown.") {
            steerBubble = try self.transcriptMessage(steerText)
            finalBubble = try self.transcriptMessage(finalReport)
            work = try self.query("codex-activity-disclosure")
            return steerBubble != nil && finalBubble != nil && work != nil
        }
        try assert(try unwrap(work).bottom <= (try unwrap(steerBubble)).top, "The turn's work stays above the message steered into it.")
        try assert(try unwrap(steerBubble).bottom <= (try unwrap(finalBubble)).top, "The answer that followed the steer renders below it.")
        try assert(assistant.count > 2, "The earlier answer should stay ahead of the nudged work.")
        try assert(Array(assistant[1...2]) == [["commentary", commentary], ["final_answer", finalReport]],
                   "The nudged work should follow the earlier answer in order: \(assistant)")
        try assert(messages.last?["text"] as? String == finalReport, "The nudged turn's final answer is the latest message.")
        let timeline = (history["timelineActivities"] as? [[String: Any]] ?? []).filter { $0["id"] as? String == "item_nudged_check_1" }
        try assert(timeline.first?["input"] as? String == "echo NUDGED CHECK PASSED", "The nudged shell command should be a timeline row.")
        try assert(messages.filter { $0["role"] as? String == "user" && (($0["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:") }.count == 1,
                   "Fresh history shows the nudge Playhouse sent exactly once.")
        try assert(transcriptContains("ended without reporting a task outcome"), "The nudge Playhouse sent is shown in the transcript.")
        try assertAutomaticMessageBubble(taskID: nudgedTaskID, containing: "ended without reporting a task outcome")
        try assert(!transcriptContains("Playhouse private outcome"), "No placeholder replaces the nudge.")
        try attach("Codex nudged turn work follows the earlier answer")
        try assert(expandLatestWorkedFor(), "The nudged turn's work should collapse into an expandable Worked for summary.")
        _ = try waitFor("codex-activity-row-item_nudged_check_1", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Worked for should list the nudged turn's commentary.") { self.transcriptContains(commentary) }
        try attach("Codex nudged turn Worked for shows its command")

        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Codex nudged work", inColumn: "Review")
        try attach("Codex nudged task in Review")
        try openTask(named: "Codex nudged work")
        try waitUntil(timeout: .seconds(15), "Reopening keeps the nudged turn's final answer.") { self.transcriptContains(finalReport) }
        try assert(expandLatestWorkedFor(), "Reopening keeps the nudged turn's Worked for summary.")
        try waitUntil(timeout: .seconds(10), "Reopening keeps the nudged turn's commentary.") { self.transcriptContains(commentary) }

        try sendLaterTurnAndAssertNudgedCallInline(taskID: nudgedTaskID, callID: "item_nudged_check_1", visibleTexts: [finalReport, commentary])
        try assert(taskStatus(nudgedTaskID) == "Review",
                   "The later turn's own nudge keeps working and reports completed instead of blocking the task.")
        let laterMessages = try unwrap(try conversationHistory(nudgedTaskID, provider: codexEnvironment)["messages"] as? [[String: Any]], "messages")
        let laterStart = try unwrap(laterMessages.lastIndex { $0["role"] as? String == "user" && $0["text"] as? String == "Thanks, that's all." }, "later turn")
        try assert(laterMessages[(laterStart + 1)...].contains { $0["role"] as? String == "user" && (($0["text"] as? String) ?? "").contains("Playhouse internal outcome nudge:") },
                   "The later turn's own nudge is shown after its message.")
        try attach("Codex nudged turn work after a later turn")
    }

    // case-contract: test_claude_steers_turn_parked_on_background_work | A Claude turn whose result is already out while a background shell keeps it open is still steerable: a queued follow-up's Steer reaches the running turn instead of silently staying queued, leaves the queue, appears in the conversation, and the turn waits for Claude's answer to it before the woken parent turn ends the send. The steered follow-up is recorded inside the turn it steered rather than as a turn of its own, so the transcript keeps it in order: while the turn runs and after it ends, the turn's work stays above its bubble, as does the answer given before it while it is shown, and what the turn said after it renders below it. Once Claude's answer to the steer has its own result while the shell still holds the turn open, that answer is already recorded in history exactly once, below the steered follow-up with the answer given before the steer above it, and stays shown rather than living only in the stream; after the turn ends both earlier answers are kept once as commentary and only the woken parent turn's answer is final.
    func test_claude_steers_turn_parked_on_background_work() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-parked-steer")
        // The checks between the answer's result and the release (history read, layout checks,
        // screenshot) can outlast the fixture's 30 s default pause under load.
        try writeMarker(executable, "steered-answer-pause", Self.linuxFixtureHoldSeconds)
        defer {
            try? writeMarker(executable, "steered-answer-release", "Release the steered-answer fixture pause.\n")
            for suffix in ["steered-answer-pause", "steered-answer-ready", "steered-answer-release"] {
                try? FileManager.default.removeItem(atPath: executable.path + ".\(suffix)")
            }
        }
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path]
        let taskID = try createLaunchTask(title: "Claude parked steer", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude parked steer")
        try typeAndSend("Launch a parked background shell for this turn.")
        try waitUntil(timeout: .seconds(15), "The fixture should park the turn after its result while the shell runs.") {
            self.markerExists(executable, "parked-shell-ready")
        }
        try waitUntil(timeout: .seconds(10), "The parked turn's answer shows.") { self.transcriptContains("PARKED STARTED") }
        _ = try waitFor("pause-response-button", timeout: .seconds(10))

        let followUp = "Check the other blocked tasks too."
        try click(waitFor("message-composer"))
        try type(followUp)
        try click(waitFor("composer-queue-message-button"))
        let queuedID = try waitForQueuedMessage(taskID, text: followUp, "The follow-up should be queued behind the parked turn.")
        let steerButton = try waitFor("steer-queued-message-\(queuedID)", timeout: .seconds(10))
        try attach("Parked turn with the queued follow-up ready to steer")

        try click(steerButton)
        try waitUntil(timeout: .seconds(15), "Steering a turn parked on background work must deliver the follow-up into that turn.") {
            try self.transcriptMessage(followUp) != nil
        }
        try waitUntil(timeout: .seconds(10), "An accepted steer must leave the queue.") { self.queuedMessages(taskID).isEmpty }
        try assert(try query("queued-message-text-\(queuedID)") == nil, "The steered row should no longer be queued.")
        try waitUntil(timeout: .seconds(10), "Claude should answer the steered follow-up while the shell still runs.") {
            self.markerExists(executable, "steered-answer-ready")
        }
        try waitUntil(timeout: .seconds(15), "Claude's answer to the steered follow-up stays shown after its result, while the turn is parked.") {
            self.transcriptContains("STEERED: \(followUp)")
        }
        try assert(try query("pause-response-button") != nil, "The parked turn remains active until its woken parent answer arrives.")
        // Nothing settles the turn yet, so the answer must already be recorded, in order, not only streamed.
        let parkedTexts = (try conversationHistory(taskID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        for text in ["PARKED STARTED", followUp, "STEERED: \(followUp)"] {
            try assert(parkedTexts.filter { $0 == text }.count == 1, "\(text) is recorded once while the turn is parked: \(parkedTexts)")
        }
        if let started = parkedTexts.firstIndex(of: "PARKED STARTED"), let steered = parkedTexts.firstIndex(of: followUp),
           let answer = parkedTexts.firstIndex(of: "STEERED: \(followUp)") {
            try assert(started < steered, "The answer given before the steer stays above it in history.")
            try assert(steered < answer, "Claude's answer to the steer follows it in history.")
        }
        try assertSteerFollowsEarlierWork(followUp, earlierAnswer: "PARKED STARTED", laterAnswer: "STEERED: \(followUp)", state: "while the turn runs")
        try attach("Steered follow-up answered inside the parked turn")

        try writeMarker(executable, "steered-answer-release", "Release after the same-turn answer is visible.\n")
        try waitUntil(timeout: .seconds(20), "The woken parent turn's answer still ends the turn.") { self.transcriptContains("PARKED HANDLED") }
        let messages = try conversationHistory(taskID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? []
        try assert(messages.contains { $0["role"] as? String == "user" && $0["text"] as? String == followUp },
                   "The steered follow-up belongs in the conversation it steered.")
        try assert(messages.filter { $0["role"] as? String == "assistant" }.last?["text"] as? String == "PARKED HANDLED", "The woken parent turn's answer is final.")
        let assistant = messages.filter { $0["role"] as? String == "assistant" }.map { "\($0["phase"] as? String ?? "") \($0["text"] as? String ?? "")" }
        try assert(Array(assistant.suffix(3)) == ["commentary PARKED STARTED", "commentary STEERED: \(followUp)", "final_answer PARKED HANDLED"],
                   "Answers recorded while the turn was parked are kept once, and only the turn's last answer is final: \(assistant)")
        let question = messages.first { $0["role"] as? String == "user" && $0["text"] as? String == "Launch a parked background shell for this turn." }
        let steer = messages.first { $0["role"] as? String == "user" && $0["text"] as? String == followUp }
        try assert(steer?["turnID"] as? String != nil, "The steer is recorded in a turn.")
        try assert(steer?["turnID"] as? String == question?["turnID"] as? String,
                   "The steered follow-up is recorded inside the turn it steered, not as a turn of its own.")
        // The outcome nudge that follows the turn scrolls the transcript; the order is read once
        // that private turn has settled the task, so both frames come from the same layout.
        try waitForStatus(taskID, "Waiting Response", timeout: .seconds(15))
        try assert(holdsWithin(.seconds(10)) {
            guard let bubble = try self.transcriptMessage(followUp) else { return false }
            Thread.sleep(forTimeInterval: 0.4)
            return try self.transcriptMessage(followUp)?.bounds == bubble.bounds
        }, "The transcript stops moving once the nudge turn is shown.")
        try assertSteerFollowsEarlierWork(followUp, earlierAnswer: nil, laterAnswer: "PARKED HANDLED", state: "after the turn ends")
        try assert(try assistantBubbles(labeled: "PARKED HANDLED").count == 1, "The woken parent turn's answer is shown once.")
        try attach("Parked turn finished after the steered follow-up")
    }

    // case-contract: test_claude_steer_keeps_answer_written_before_it_above | A Claude turn that answers, then publishes a Playhouse progress report, which leaves that answer open, takes a steer at the report's tool boundary: the answer written before the steer is recorded once, above the steered message, as soon as the steer reaches Claude, rather than after Claude's reply to it, and the reply streams below the steer and stays shown while it is still being written instead of being cleared when the earlier answer is closed. After the turn ends the earlier answer stays above the steer as commentary and the reply is the final answer below it, each once. Only Claude Code keeps an answer open across a progress report, so Claude is the representative provider for this Playhouse-owned transcript order.
    func test_claude_steer_keeps_answer_written_before_it_above() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-reported-steer")
        try writeMarker(executable, "steer-reply-pause", "")
        defer {
            try? writeMarker(executable, "steer-reply-release", "Release the steer-reply fixture pause.\n")
            for suffix in ["steer-reply-pause", "steer-reply-ready", "steer-reply-release"] {
                try? FileManager.default.removeItem(atPath: executable.path + ".\(suffix)")
            }
        }
        let claudeEnvironment = ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": executable.path]
        let taskID = try createLaunchTask(title: "Claude reported steer", provider: "claude")
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Claude reported steer")
        try typeAndSend("Please answer, report progress, await steering.")
        try waitUntil(timeout: .seconds(15), "The fixture should answer, report progress and wait for a steer.") {
            self.markerExists(executable, "reported-steer-ready")
        }
        try waitUntil(timeout: .seconds(10), "The answer before the steer shows.") { self.transcriptContains("REPORTED ANSWER") }

        let steer = "Also cover the docs."
        let reply = "STEER REPLY: \(steer)"
        try click(waitFor("message-composer"))
        try type(steer)
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(15), "Claude should reply to the steer.") { self.markerExists(executable, "steer-reply-ready") }
        // The reply has streamed and its message arrived, but not its result: closing the answer
        // written before the steer must not clear it.
        try waitUntil(timeout: .seconds(15), "The reply to the steer stays shown while it is still being written.") { self.transcriptContains(reply) }
        try assert(try query("pause-response-button") != nil, "The turn is still running.")
        try assertSteerFollowsEarlierWork(steer, earlierAnswer: "REPORTED ANSWER", laterAnswer: reply, state: "while the reply is written")
        let runningTexts = (try conversationHistory(taskID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(runningTexts.filter { $0 == "REPORTED ANSWER" }.count == 1, "The answer before the steer is recorded once.")
        try assert(runningTexts.filter { $0 == steer }.count == 1, "The steer is recorded once.")
        if let answer = runningTexts.firstIndex(of: "REPORTED ANSWER"), let steered = runningTexts.firstIndex(of: steer) {
            try assert(answer < steered, "The answer written before the steer is recorded above it.")
        }
        try attach("Reply to the steer shown below it while being written")

        try writeMarker(executable, "steer-reply-release", "Release after the reply is visible.\n")
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        // The finished turn folds its commentary into its work, which stays above the steer.
        try assertSteerFollowsEarlierWork(steer, earlierAnswer: nil, laterAnswer: reply, state: "after the turn ends")
        try assert(try assistantBubbles(labeled: reply).count == 1, "The reply is shown once after the turn ends.")
        let turn = (try conversationHistory(taskID, provider: claudeEnvironment)["messages"] as? [[String: Any]] ?? [])
            .filter { [("REPORTED ANSWER" as String), steer, reply].contains($0["text"] as? String ?? "") }
            .map { "\($0["role"] as? String ?? "") \($0["phase"] as? String ?? "-") \($0["text"] as? String ?? "")" }
        try assert(turn == ["assistant commentary REPORTED ANSWER", "user - \(steer)", "assistant final_answer \(reply)"],
                   "After the turn the answer before the steer stays above it and the reply is the final answer below it, each once: \(turn)")
        try attach("Turn finished with the reply below the steer")
    }
}

extension LinuxUIFixture {
    static let cases21: [String: LinuxUICase] = [
        "test_claude_pending_question_recovers_after_provider_process_restarts": { try $0.test_claude_pending_question_recovers_after_provider_process_restarts() },
        "test_claude_pending_plan_mode_question_recovers_in_plan_mode": { try $0.test_claude_pending_plan_mode_question_recovers_in_plan_mode() },
        "test_claude_background_agent_keeps_turn_open_until_resolved": { try $0.test_claude_background_agent_keeps_turn_open_until_resolved() },
        "test_claude_background_shell_keeps_turn_open_through_wake": { try $0.test_claude_background_shell_keeps_turn_open_through_wake() },
        "test_claude_nudged_turn_work_stays_in_conversation": { try $0.test_claude_nudged_turn_work_stays_in_conversation() },
        "test_codex_nudged_turn_work_stays_in_conversation": { try $0.test_codex_nudged_turn_work_stays_in_conversation() },
        "test_claude_steers_turn_parked_on_background_work": { try $0.test_claude_steers_turn_parked_on_background_work() },
        "test_claude_steer_keeps_answer_written_before_it_above": { try $0.test_claude_steer_keeps_answer_written_before_it_above() },
    ]
}
