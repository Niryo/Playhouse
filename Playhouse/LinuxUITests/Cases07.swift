import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases07.swift.
extension LinuxUIFixture {
    // case-contract: test_task_progress_reports_clear_on_failed_turns_and_questions | Progress reports clear when turns fail or are interrupted and when Codex requests user input; a staged completed outcome is discarded if its turn fails, leaving the task Blocked. The task card removes the report while lifecycle states remain Blocked or In Progress. A blocking structured question appears inline and moves the task to Waiting Response; its answer resumes the active turn in In Progress, and the answered turn finishes in Waiting Response. First-thread instructions distinguish source repository paths from active task worktree paths, allow read-only inspection without attaching a repo, and reserve repository add APIs for changes that need a worktree.
    func test_task_progress_reports_clear_on_failed_turns_and_questions() throws {
        try launchApp(defaultParent: fixture.parent.path)
        var heldTurns: [(RunningCLIProcess, URL, URL)] = []
        defer {
            for (running, activeMarker, releaseMarker) in heldTurns {
                if running.process.isRunning {
                    try? "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
                    running.process.waitUntilExit()
                }
                try? FileManager.default.removeItem(at: activeMarker)
                try? FileManager.default.removeItem(at: releaseMarker)
            }
        }
        for (fixtureName, expectedReason) in [
            ("codex-fixture-progress-hold-release-failed", "failed"),
            ("codex-fixture-progress-hold-release-interrupted", "interrupted"),
        ] {
            let title = "Progress \(expectedReason)"
            try createTaskFixture(title: title, roots: [fixture.primary.path])
            let taskID = try taskID(named: title)
            let executable = fixture.root.appendingPathComponent(fixtureName)
            let activeMarker = URL(fileURLWithPath: executable.path + ".turn-active")
            let releaseMarker = URL(fileURLWithPath: executable.path + ".turn-release")
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
            let turn = try startCLIProcess(["conversation", "send", taskID, "--message", "Work on this task."],
                                           extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path])
            heldTurns.append((turn, activeMarker, releaseMarker))
            try waitUntil(timeout: .seconds(10), "The progress fixture should hold its turn") {
                FileManager.default.fileExists(atPath: activeMarker.path)
            }
            let staged = try runCLI(["task", "outcome", taskID, "completed"])
            try assert((staged["result"] as? [String: Any])?["outcome"] as? String == "completed", "The staged outcome should be completed")
            try assert((staged["result"] as? [String: Any])?["taskStatus"] as? String == "In Progress", "Staging an outcome keeps the task In Progress")
            _ = try runCLI(["task", "progress", "publish", taskID, "--type", "testing", "--detail", "Waiting for the result"])
            try assert(try taskRecord(id: taskID)?["progressLabel"] as? String == "Testing", "The progress label should persist")
            try relaunchApp()
            _ = try waitFor("task-card-\(taskID)", timeout: .seconds(5))
            try assert(try taskRecord(id: taskID)?["progressLabel"] as? String == "Testing", "Progress should remain persisted after the app relaunches.")
            _ = try waitFor("task-progress-label-\(taskID)", timeout: .seconds(20)) {
                self.accessibleLabelOrValue(of: $0).contains("Testing") || ($0.value ?? "").contains("Testing")
            }
            try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The held task should be In Progress")

            try "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
            let final = try finishCLIProcess(turn, expectedStatus: nil)
            try assert(final["ok"] as? Bool == false, "The fixture turn should end as \(expectedReason): \(final)")
            guard let stopped = try taskRecord(id: taskID) else { throw LinuxUITestFailure(message: "The stopped task is missing") }
            try assert(stopped["status"] as? String == "Blocked", "A \(expectedReason) turn should leave the task Blocked: \(stopped)")
            try assert(stopped["progressLabel"] as? String == nil, "A \(expectedReason) turn should clear the progress label")
            try waitForAbsence("task-progress-report-\(taskID)")
            try assertTaskVisible(title, inColumn: "Blocked")
        }

        let questionFixture = fixture.root.appendingPathComponent("codex-fixture-progress-user-question")
        codexFixtureExecutable = questionFixture.path
        try relaunchApp()
        let questionTask = try runCLI([
            "task", "create", "--title", "Progress question", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--root", fixture.parent.path,
        ])["result"] as? [String: Any]
        let initialRepositories = questionTask?["repositoryWorktrees"] as? [[String: Any]] ?? []
        try assert(initialRepositories.map { $0["repositoryPath"] as? String } == [fixture.primary.path], "The question task should attach primary")
        try openTask(named: "Progress question")
        let questionTaskID = try taskID(named: "Progress question")
        let questionHistoryURL = URL(fileURLWithPath: questionFixture.path + ".history")
        let activeMarker = URL(fileURLWithPath: questionFixture.path + ".turn-active")
        let releaseMarker = URL(fileURLWithPath: questionFixture.path + ".turn-release")
        let outcomeHold = URL(fileURLWithPath: questionFixture.path + ".outcome-hold")
        let outcomeActive = URL(fileURLWithPath: questionFixture.path + ".outcome-active")
        let outcomeRelease = URL(fileURLWithPath: questionFixture.path + ".outcome-release")
        let markers = [activeMarker, releaseMarker, outcomeHold, outcomeActive, outcomeRelease]
        for marker in markers { try? FileManager.default.removeItem(at: marker) }
        defer {
            try? "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
            try? "Release final turn completion.\n".write(to: outcomeRelease, atomically: true, encoding: .utf8)
            for marker in markers { try? FileManager.default.removeItem(at: marker) }
        }
        try click(waitFor("message-composer"))
        try type("Please share your plan.")
        _ = try waitFor("message-composer") { $0.label == "Please share your plan." }
        try click(waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(10), "The question fixture should hold the turn before asking for input.") {
            FileManager.default.fileExists(atPath: activeMarker.path)
        }
        let waitingReport = try runCLI(["task", "progress", "publish", questionTaskID, "--type", "reviewing", "--detail", "Preparing a question"])
        try assert((waitingReport["result"] as? [String: Any])?["progressLabel"] as? String == "Reviewing", "The reviewing report should persist")
        try "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "The question fixture should record its history") {
            FileManager.default.fileExists(atPath: questionHistoryURL.path)
        }
        let questionHistory = try JSONSerialization.jsonObject(with: Data(contentsOf: questionHistoryURL)) as? [String: Any]
        guard let threadInstructions = questionHistory?["threadStartDeveloperInstructions"] as? String else {
            throw LinuxUITestFailure(message: "The question fixture recorded no thread instructions")
        }
        for phrase in [
            "Active task worktrees for edits", "workspace repos list", "task repository add",
            "read-only inspection of returned source paths",
            "Add a repository to this task only when you intend to create or commit changes in it",
            "Do not interrupt the user or ask them to confirm the selection merely because the task appears unrelated.",
        ] {
            try assert(threadInstructions.contains(phrase), "Thread instructions should contain: \(phrase)")
        }
        try assert(!FileManager.default.fileExists(atPath: questionFixture.path + ".assessment.history"),
                   "A question should not spawn a parallel repository-assessment thread.")
        _ = try waitFor("ai-question-form-title")
        try assert(try taskRecord(id: questionTaskID)?["status"] as? String == "Waiting Response", "A question moves the task to Waiting Response")
        try assert(try taskRecord(id: questionTaskID)?["progressLabel"] as? String == nil, "Progress should clear as soon as Codex requests user input.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try waitForAbsence("task-progress-label-\(questionTaskID)")
        try openTask(named: "Progress question")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(5))
        try selectQuestionOption("Continue")
        // The board round trip below reads the accessibility tree several times, which can take
        // longer than the fixture's default 30-second hold on GTK.
        try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: outcomeHold, options: .atomic)
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        try waitUntil(timeout: .seconds(10), "The fixture should acknowledge the answer and hold final completion.") {
            FileManager.default.fileExists(atPath: outcomeActive.path)
        }
        try waitUntil(timeout: .seconds(10), "Answering should leave the active turn In Progress until it finishes.") {
            try taskRecord(id: questionTaskID)?["status"] as? String == "In Progress"
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Progress question", inColumn: "In Progress")
        try openTask(named: "Progress question")
        try "Release final turn completion.\n".write(to: outcomeRelease, atomically: true, encoding: .utf8)
        try waitForAbsence("conversation-user-input-request", timeout: .seconds(5))
        _ = try waitFor("assistant-message-*", containing: "Answer received: Continue.", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "An answered turn without an explicit completion outcome should return to Waiting Response.") {
            try taskRecord(id: questionTaskID)?["status"] as? String == "Waiting Response"
        }
        try assert(try taskRecord(id: questionTaskID)?["progressLabel"] as? String == nil, "The answered turn keeps no progress label")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Progress question", inColumn: "Waiting Response")
        try attach("progress-question-waiting-response")
    }

    // case-contract: test_task_roots_set_get_order_deduplication_and_validation | Root editing preserves order, removes duplicates, rejects an empty list, and waits for an active conversation turn; a stale Git-folder validation is rejected after a newer folder edit, and the newer roots remain saved.
    func test_task_roots_set_get_order_deduplication_and_validation() throws {
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", "Edit roots", "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try openTask(named: "Edit roots")
        let taskID = try taskID(named: "Edit roots")

        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: taskID)
        defer { try? conversationReservation.release() }
        let rootsEditProcess = try startCLIProcess([
            "task", "roots", "set", taskID,
            "--root", fixture.secondary.path,
            "--root", fixture.custom.path,
            "--root", fixture.primary.path,
        ])
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try taskRecord(id: taskID)?["workspaceRoots"] as? [String] == [fixture.primary.path],
                   "Workspace roots should remain unchanged while a conversation turn holds its reservation.")
        try conversationReservation.release()
        let rootsEditResult = try finishCLIProcess(rootsEditProcess)
        guard let expectedRoots = (rootsEditResult["result"] as? [String: Any])?["workspaceRoots"] as? [String] else {
            throw LinuxUITestFailure(message: "The roots edit returned no workspace roots: \(rootsEditResult)")
        }
        try assert(try taskRecord(named: "Edit roots")?["workspaceRoots"] as? [String] == expectedRoots, "The saved roots should match the edit")
        try assertOrderedRoots(expectedRoots)

        let duplicateRoots = try runCLI([
            "task", "roots", "set", taskID,
            "--root", fixture.secondary.path,
            "--root", fixture.secondary.path,
            "--root", fixture.custom.path,
            "--root", fixture.primary.path,
        ])
        let rootsAfterCliEdit = (duplicateRoots["result"] as? [String: Any])?["workspaceRoots"] as? [String]
        try assert(rootsAfterCliEdit != nil, "The duplicate edit returned no roots")
        let result = try runCLI(["task", "roots", "get", taskID])["result"] as? [String: Any]
        try assert(result?["roots"] as? [String] == rootsAfterCliEdit, "roots get should match the deduplicated roots")
        try assertCLIError(try runCLI(["task", "roots", "set", taskID], expectedStatus: 2), code: "invalid_argument")
        let unchanged = try runCLI(["task", "roots", "get", taskID])["result"] as? [String: Any]
        try assert(unchanged?["roots"] as? [String] == rootsAfterCliEdit, "A rejected empty edit should leave the roots unchanged")

        let concurrentTitle = "Concurrent root edit"
        let concurrent = try runCLI([
            "task", "create", "--title", concurrentTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
        ])["result"] as? [String: Any]
        guard let concurrentID = concurrent?["id"] as? String else { throw LinuxUITestFailure(message: "Missing the concurrent task ID") }
        try relaunchApp()
        // A detached HEAD keeps the repository from being recognized without Git, so the
        // stale request is held inside Git while the newer one lands.
        let detached = fixture.root.appendingPathComponent("detached-head-\(UUID().uuidString)", isDirectory: true)
        try runGit(fixture.root, "clone", "--quiet", fixture.secondary.path, detached.path)
        try runGit(detached, "checkout", "--quiet", "--detach")
        let barrier = try GitConfigReadBarrier(repositoryURL: detached)
        var staleProcess: RunningCLIProcess?
        var continueStaleProcess = false
        defer {
            try? barrier.release()
            if !continueStaleProcess, let process = staleProcess?.process, process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
        }
        staleProcess = try startCLIProcess(["task", "roots", "set", concurrentID, "--root", detached.path])
        try barrier.waitForReader()

        try openTask(named: concurrentTitle)
        let newerRoots = try runCLI(["task", "roots", "set", concurrentID, "--root", fixture.custom.path])
        let newerRecord = newerRoots["result"] as? [String: Any]
        try assert(newerRecord?["workspaceRoots"] as? [String] == [fixture.custom.path], "The newer edit should save custom-folder")
        try assert(newerRecord?["contextFolders"] as? [String] == [fixture.custom.path], "The newer edit should make custom-folder a context folder")
        try assert((newerRecord?["repositoryWorktrees"] as? [Any])?.isEmpty == true, "The newer edit should leave no repositories")
        try assertOrderedRoots([fixture.custom.path])

        try barrier.release()
        continueStaleProcess = true
        guard let running = staleProcess else { throw LinuxUITestFailure(message: "The stale edit never started") }
        let stale = try finishCLIProcess(running, expectedStatus: 1)
        try assert((stale["error"] as? [String: Any])?["code"] as? String == "invalid_transition", "The stale edit should be rejected: \(stale)")
        let fresh = try taskRecord(id: concurrentID)
        try assert(fresh?["workspaceRoots"] as? [String] == [fixture.custom.path], "The newer roots should remain saved")
        try assert(fresh?["contextFolders"] as? [String] == [fixture.custom.path], "The newer context folder should remain saved")
        try assert((fresh?["repositoryWorktrees"] as? [Any])?.count == 0, "No repository should come back")
        try attach("edited-ordered-folders")
    }

    // case-contract: test_conversation_repository_picker_adds_repository_worktree | Repository suggestions can be filtered and navigated with Up/Down, and Enter selects the highlighted repository; UI selection during an active turn attaches the repository at once, so its chip shows while the turn runs, as a pending auto branch whose worktree waits for a later turn. While the conversation is empty, a prominent theme-colored heading names all selected repositories and updates as repository APIs add or replace context; compact repository labels remain in the header without a duplicate repository summary. Dark and light themes use distinct prominent title colors, the supporting model prompt sits below with generous spacing, and the generic Start a conversation heading is absent. Additional context folders remain identifiable. The task repository API remains available during an active turn, prepares a managed worktree inside the app data directory's task-worktrees folder, updates saved repository selection, replaces repository context safely, and the paired UI shows API additions/removals. The main assistant is instructed to list repositories through Playhouse, inspect listed source paths read-only without attaching them, and add repositories only when it needs a task worktree for changes or commits.
    func test_conversation_repository_picker_adds_repository_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let created = try runCLI(["task", "create", "--title", "Header repository picker", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["result"] as? [String: Any]
        guard let taskID = created?["id"] as? String else { throw LinuxUITestFailure(message: "Missing the created task ID") }
        try openTask(named: "Header repository picker")
        try click(waitFor("add-conversation-repository-button"))
        let search = try waitFor("conversation-repository-search", timeout: .seconds(5))
        try click(search)
        try type("suggested-parent")
        _ = try waitFor("conversation-repository-suggestion-alternate", timeout: .seconds(10))
        try assert(try query("conversation-repository-suggestion-changes") != nil, "changes should be suggested")
        try assert(try query("conversation-repository-suggestion-secondary") != nil, "secondary should be suggested")
        let suggestionResult = try runCLI(["workspace", "suggest", "--parent", fixture.parent.path])["result"] as? [String: Any]
        let suggestionPaths = suggestionResult?["repositories"] as? [String] ?? []
        guard let primarySuggestionIndex = suggestionPaths.firstIndex(of: fixture.primary.path) else {
            throw LinuxUITestFailure(message: "primary is not suggested: \(suggestionPaths)")
        }
        try assert(primarySuggestionIndex > 0, "The primary repository should follow another suggestion so both arrow directions can be tested.")
        for _ in 0..<primarySuggestionIndex { try keys("Down") }
        try keys("Up")
        try keys("Down")
        _ = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: taskID)
        defer { try? conversationReservation.release() }
        try keys("Return")
        let badge = try waitFor("conversation-repository-badge-primary", timeout: .seconds(5))
        try attach("repository-chip-while-turn-reservation-held")
        let attachedDuringTurn = try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]] ?? []
        try assert(attachedDuringTurn.count == 1, "The selected repository should be attached without waiting for the turn.")
        try assert(attachedDuringTurn.first?["isPending"] as? Bool == true,
                   "A repository added during a turn should wait as pending for a later turn's worktree.")
        try assert(attachedDuringTurn.first?["worktreePath"] as? String == fixture.primary.path,
                   "No worktree should be created while the turn runs.")
        try conversationReservation.release()
        let emptyTitle = try waitFor("empty-conversation-repository-title")
        try assert(accessibleLabelOrValue(of: emptyTitle) == "primary", "The prominent empty-conversation title should identify the selected repository.")
        try waitUntil(timeout: .seconds(5), "Dark appearance should render an orange repository title.") {
            try repositoryTitleHasColor(appearance: "dark")
        }
        let conversationIcon = try waitFor("name:Conversation", timeout: .seconds(5))
        try assert(conversationIcon.top - emptyTitle.bottom > 40, "The conversation prompt should have breathing room below the repository title.")
        try assert(try query("name:Start a conversation") == nil, "The redundant Start a conversation heading should be removed.")
        try assert(try query("working-folders-summary") == nil, "Selected repositories already appear in the title and compact header labels.")
        _ = try runCLI(["settings", "set-appearance", "light"])
        try waitUntil(timeout: .seconds(5), "Light appearance should render an indigo repository title.") {
            try repositoryTitleHasColor(appearance: "light")
        }
        _ = try runCLI(["settings", "set-appearance", "dark"])
        try waitUntil(timeout: .seconds(5), "Changing appearance should update the title color.") {
            try repositoryTitleHasColor(appearance: "dark")
        }
        let title = try waitFor("task-view-title", timeout: .seconds(5))
        try assert(badge.left > title.right, "Repository badges should appear to the right of the task title.")
        // The badges sit beside the title, centered on the header's title and status lines together.
        let status = try waitFor("task-header-status", timeout: .seconds(5))
        let headerMidY = (title.top + status.bottom) / 2
        try assert(abs(badge.midY - headerMidY) < 4, "Repository badges should be vertically centered in the task header: \(badge.bounds) \(title.bounds) \(status.bounds)")
        guard let record = try taskRecord(named: "Header repository picker"),
              let repositories = record["repositoryWorktrees"] as? [[String: Any]],
              let primary = repositories.first(where: { ($0["repositoryPath"] as? String) == fixture.primary.path }) else {
            throw LinuxUITestFailure(message: "primary was not attached")
        }
        try assert(primary["worktreePath"] as? String == fixture.primary.path, "A pending repository keeps its source path")
        try assert(primary["isPending"] as? Bool == true, "The repository should be pending")
        try assert(primary["branch"] as? String == "auto", "The pending branch should be auto")
        try assert(record["workspaceRoots"] as? [String] == [fixture.primary.path], "The roots should be primary")
        try assert(record["contextFolders"] as? [String] == [], "There should be no context folders")
        let branch = primary["branch"] as? String ?? ""
        // Selecting the repository ran no Git; opening its settings works the defaults out.
        try assert(primary["branchFrom"] as? String == "", "Selecting ran no Git, so branch-from is undecided")
        try assert(primary["mergeTarget"] == nil, "Selecting ran no Git, so the merge target is undecided")
        try click(badge)
        _ = try waitFor("conversation-repository-branch-value", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-merge-target-value", timeout: .seconds(5))
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: fixture.primary.path, key: "branchFrom", expected: "main"), "Opening settings should resolve branch-from")
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: fixture.primary.path, key: "mergeTarget", expected: "main"), "Opening settings should resolve the merge target")
        try assert(accessibleLabelOrValue(of: try query("conversation-repository-branch-value")) == branch, "The branch value should show \(branch)")
        _ = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(5)) { self.accessibleLabelOrValue(of: $0) == "main" }
        try assert(accessibleLabelOrValue(of: try query("conversation-repository-merge-target-value")) == "main", "The merge target should show main")
        for label in ["Branch name", "Branch from", "Merge to"] {
            try assert(try query("name:\(label)") != nil, "The settings should show \(label)")
        }
        for field in ["branch", "branch-from", "merge-target"] {
            try assert(try query("conversation-repository-\(field)-edit") != nil, "The \(field) pencil should show")
        }

        let apiReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: taskID)
        defer { try? apiReservation.release() }
        let apiAdded = try runCLI(["task", "repository", "add", taskID, "--repo", fixture.secondary.path])["result"] as? [String: Any]
        let apiRepositories = apiAdded?["repositoryWorktrees"] as? [[String: Any]] ?? []
        try assert(apiRepositories.count == 2, "The API should attach a second repository")
        guard let secondary = apiRepositories.first(where: { ($0["repositoryPath"] as? String) == fixture.secondary.path }),
              let managedWorktree = secondary["worktreePath"] as? String else {
            throw LinuxUITestFailure(message: "secondary was not attached by the API")
        }
        try assert(secondary["isPending"] as? Bool == false, "The AI-facing API should return an editable worktree.")
        try assert(managedWorktree != fixture.secondary.path, "The API should prepare a managed worktree")
        try assert(managedWorktree.hasPrefix(dataDirectory.appendingPathComponent("task-worktrees", isDirectory: true).path),
                   "The managed worktree should live in the data directory: \(managedWorktree)")
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(10))
        _ = try waitFor("empty-conversation-repository-title") { self.accessibleLabelOrValue(of: $0) == "primary · secondary" }
        try assert(try query("working-folders-summary") == nil, "Repository worktrees should not be repeated in a separate working-folders line.")
        let savedRepositories = try runCLI(["settings", "get"])["result"] as? [String: Any]
        try assert(savedRepositories?["lastSelectedRepositories"] as? [String] == [fixture.primary.path, fixture.secondary.path],
                   "The saved selection should follow the API addition")
        let replaced = try runCLI(["task", "repository", "replace", taskID, "--repo", fixture.secondary.path])["result"] as? [String: Any]
        try assert((replaced?["repositoryWorktrees"] as? [[String: Any]])?.compactMap { $0["repositoryPath"] as? String } == [fixture.secondary.path],
                   "Replacing should leave only secondary")
        _ = try waitFor("conversation-repository-badge-secondary")
        try waitForAbsence("conversation-repository-badge-primary", timeout: .seconds(5))
        _ = try waitFor("empty-conversation-repository-title") { self.accessibleLabelOrValue(of: $0) == "secondary" }
        try assert((try runCLI(["settings", "get"])["result"] as? [String: Any])?["lastSelectedRepositories"] as? [String] == [fixture.secondary.path],
                   "The saved selection should follow the replacement")
        try apiReservation.release()

        try click(waitFor("message-composer", timeout: .seconds(5)))
        try type("Start working in the selected repositories.")
        _ = try waitFor("message-composer") { $0.label == "Start working in the selected repositories." }
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("user-message-*", containing: "Start working in the selected repositories.", timeout: .seconds(10))
        try assert(try query("empty-conversation-repository-title") == nil, "The prominent repository title should leave the timeline once the conversation has messages.")
        try assert(try query("name:Start a conversation") == nil, "No Start a conversation heading")
        let badgeAfterSend = try waitFor("conversation-repository-badge-secondary")
        let titleAfterSend = try waitFor("task-view-title")
        let statusAfterSend = try waitFor("task-header-status")
        try assert(badgeAfterSend.left > titleAfterSend.right, "Repository badges should remain beside the task title after a message is sent.")
        try assert(abs(badgeAfterSend.midY - (titleAfterSend.top + statusAfterSend.bottom) / 2) < 4,
                   "Repository badges should stay vertically centered in the fixed task header after the timeline scrolls.")
        try attach("repository-picker-after-send")
    }

    // case-contract: test_conversation_repository_picker_add_and_replace_buttons | Each repository row in the header's Add repository picker adds the repository alongside the selected ones when the row or its plus button is clicked, and its Replace button removes every selected repository and attaches only that one; the task repository API reaches the same add and replace results, adding an attached repository again gives it another worktree on its own branch, and the saved repository selection follows. The catalog's shared Overlay atom contains both actions and reveals them on hover; the UI keeps them visible over the row and buttons and hides them on exit. Both buttons sit clear of the list's overlay scroller and each shows a hover highlight while the pointer is on it. From the keyboard, Up and Down highlight a row and show its buttons without the pointer, Right highlights its Replace button and then its Add button, Left steps back, and Return replaces while Replace is highlighted and adds otherwise. Right and Left reach the first row's buttons as soon as the picker lists rows, before any Up or Down.
    func test_conversation_repository_picker_add_and_replace_buttons() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let created = try runCLI(["task", "create", "--title", "Picker add and replace", "--prompt", "Fixture task description.", "--root", fixture.primary.path])["result"] as? [String: Any]
        guard let taskID = created?["id"] as? String else { throw LinuxUITestFailure(message: "Missing the created task ID") }
        try openTask(named: "Picker add and replace")
        func attachedPaths() throws -> [String] {
            ((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]]) ?? []).compactMap { $0["repositoryPath"] as? String }
        }
        func search(_ text: String) throws {
            try click(waitFor("add-conversation-repository-button"))
            try click(waitFor("conversation-repository-search", timeout: .seconds(5)))
            try type(text)
        }
        // The plus button adds the first repository.
        try search("primary")
        let primaryRow = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        try assert(try query("conversation-repository-suggestion-primary-add") == nil, "The row buttons show only while hovering it.")
        // Right reaches the first row's buttons right away, before any Up or Down. Without
        // attached repositories there is no Replace, so Right goes from the row to Add.
        try hover(waitFor("conversation-repository-search"))
        try keys("Right")
        try waitUntil(timeout: .seconds(5), "Right should highlight the first row's Add before any Up or Down.") {
            try query("conversation-repository-suggestion-primary-add")?.selected == true
        }
        try attach("right-highlights-add-right-after-searching", elementID: "conversation-repository-picker")
        _ = try waitFor("conversation-repository-search") { $0.text == "primary" }
        // Editing the search hides the row's buttons again.
        try keys("BackSpace")
        try type("y")
        _ = try waitFor("conversation-repository-search", timeout: .seconds(5)) { $0.text == "primary" }
        _ = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "Editing the search leaves the row's buttons hidden.") {
            try query("conversation-repository-suggestion-primary-add") == nil
        }
        // Without attached repositories there is no Replace, so Right goes from the row to Add.
        try keys("Down")
        _ = try waitFor("conversation-repository-suggestion-primary-add", timeout: .seconds(5))
        try assert(try query("conversation-repository-suggestion-primary-add")?.selected != true, "Down highlights the row itself.")
        try keys("Right")
        try waitUntil(timeout: .seconds(5), "Right should highlight Add when there is no Replace.") {
            try query("conversation-repository-suggestion-primary-add")?.selected == true
        }
        try assert(try query("conversation-repository-suggestion-primary-replace") == nil, "Replace is offered only once the task has repositories.")
        try attach("keyboard-without-repositories-highlights-add", elementID: "conversation-repository-picker")
        try keys("Left")
        try waitUntil(timeout: .seconds(5), "Left should step back to the row.") {
            try query("conversation-repository-suggestion-primary-add")?.selected != true
        }
        try hover(primaryRow)
        let primaryAdd = try waitFor("conversation-repository-suggestion-primary-add", timeout: .seconds(5))
        // The row's text stops 64 points (plus its 7-point padding) before its trailing edge, where the hover buttons sit.
        try assert(primaryRow.right - primaryAdd.left <= 71, "The plus button should sit in the space the row's text leaves clear: \(primaryRow.bounds) \(primaryAdd.bounds)")
        // The list's overlay scroller covers about the last 15 points of each row.
        try assert(primaryRow.right - primaryAdd.right >= 15, "The plus button should sit clear of the list's scroller: \(primaryRow.bounds) \(primaryAdd.bounds)")
        try attach("hovered-row-shows-plus")
        try assert(try query("conversation-repository-suggestion-primary-replace") == nil, "Replace is offered only once the task has repositories.")
        try click(primaryAdd)
        _ = try waitFor("conversation-repository-badge-primary", timeout: .seconds(10))
        // The row itself adds alongside.
        try search("secondary")
        let secondaryRow = try waitFor("conversation-repository-suggestion-secondary", timeout: .seconds(10))
        try hover(secondaryRow)
        let secondaryReplace = try waitFor("conversation-repository-suggestion-secondary-replace", timeout: .seconds(5))
        let secondaryAdd = try waitFor("conversation-repository-suggestion-secondary-add")
        // Moving onto the revealed controls must not cause the row to lose hover.
        for target in [secondaryRow, secondaryAdd, secondaryReplace] {
            try hover(target)
            for _ in 0..<5 {
                Thread.sleep(forTimeInterval: 0.2)
                try assert(try query("conversation-repository-suggestion-secondary-replace") != nil
                           && query("conversation-repository-suggestion-secondary-add") != nil,
                           "Row actions must remain visible while the pointer is stationary.")
            }
        }
        try attach("hovered-row-shows-replace-and-add")
        try attach("repository-picker-hover-actions", elementID: "conversation-repository-picker")
        // Each button draws a highlight behind its icon only while the pointer is on it.
        for (button, other) in [(secondaryAdd, secondaryReplace), (secondaryReplace, secondaryAdd)] {
            let name = button.id ?? "button"
            try hover(other)
            Thread.sleep(forTimeInterval: 0.4)
            let resting = try captureRegion(button, named: "\(name)-resting")
            try hover(button)
            Thread.sleep(forTimeInterval: 0.4)
            let hovered = try captureRegion(button, named: "\(name)-hovered")
            try assert(try meanImageDifference(resting, hovered) > 0.02, "\(name) should show a hover highlight.")
            try attach("hovering-\(name)", elementID: "conversation-repository-list")
        }
        try hover(waitFor("conversation-repository-search"))
        try waitUntil(timeout: .seconds(5), "Actions should disappear after leaving the row.") {
            try query("conversation-repository-suggestion-secondary-add") == nil
                && query("conversation-repository-suggestion-secondary-replace") == nil
        }
        try hover(secondaryRow)
        _ = try waitFor("conversation-repository-suggestion-secondary-add", timeout: .seconds(5))
        try click(secondaryRow)
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(10))
        try assert(try query("conversation-repository-badge-primary") != nil, "Adding keeps the other selected repositories.")
        try assert(Set(try attachedPaths()) == Set([fixture.primary.path, fixture.secondary.path]), "primary and secondary should both be attached")
        try attach("row-click-added-secondary")
        // Adding an attached repository again gives it another worktree, which shares the repository's one chip.
        let again = (try runCLI(["task", "repository", "add", taskID, "--repo", fixture.secondary.path])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]] ?? []
        try assert(again.compactMap { $0["repositoryPath"] as? String }.filter { $0 == fixture.secondary.path }.count == 2, "secondary should have two worktrees")
        let secondaryBranches = again.filter { $0["repositoryPath"] as? String == fixture.secondary.path }.compactMap { $0["branch"] as? String }
        try assert(Set(secondaryBranches).count == 2, "Each worktree of a repository has its own branch.")
        // The secondary chip's settings gain a branch menu once the header holds both worktrees.
        try click(waitForStableFrame("conversation-repository-badge-secondary"))
        _ = try waitFor("conversation-repository-worktree-menu", timeout: .seconds(10))
        try keys("Escape")
        try waitForAbsence("conversation-repository-worktree-menu", timeout: .seconds(5))
        let secondaryChips = try queryAll("conversation-repository-badge-secondary")
        try assert(secondaryChips.count == 1, "Both secondary worktrees share one chip: \(secondaryChips.count)")
        try assert(secondaryChips[0].name == "secondary", "The chip names no branch: \(secondaryChips[0].name)")
        for branch in secondaryBranches {
            try assert(try query("conversation-repository-badge-secondary-\(branch)") == nil, "No chip per worktree.")
        }
        try attach("two-secondary-worktrees-share-one-chip")
        try attach("the-secondary-chip-for-both-worktrees", elementID: "conversation-repository-chip-secondary")
        // From the keyboard: Down shows the row's buttons without the pointer, Right and Left step
        // through Replace and Add, and Return on Replace removes every selected repository.
        try search("alternate")
        let alternateRow = try waitFor("conversation-repository-suggestion-alternate", timeout: .seconds(10))
        try hover(waitFor("conversation-repository-search"))
        try assert(try query("conversation-repository-suggestion-alternate-replace") == nil, "The row buttons stay hidden until the keyboard or the pointer reaches the row.")
        // Right reaches Replace as soon as the picker opens, before any Up or Down.
        try keys("Right")
        try waitUntil(timeout: .seconds(5), "Right should highlight the first row's Replace before any Up or Down.") {
            let replace = try query("conversation-repository-suggestion-alternate-replace")?.selected == true
            let add = try query("conversation-repository-suggestion-alternate-add")?.selected == true
            return replace && !add
        }
        try attach("right-highlights-replace-right-after-opening", elementID: "conversation-repository-picker")
        try keys("Left")
        try waitUntil(timeout: .seconds(5), "Left should step back to the row.") {
            try query("conversation-repository-suggestion-alternate-replace")?.selected != true
        }
        try keys("Down")
        let alternateReplace = try waitFor("conversation-repository-suggestion-alternate-replace", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-suggestion-alternate-add")
        try assert(alternateRow.right - alternateReplace.left <= 71, "Replace and plus should both sit in the space the row's text leaves clear: \(alternateRow.bounds) \(alternateReplace.bounds)")
        func keyboardSelection() throws -> [Bool] {
            [try query("conversation-repository-suggestion-alternate-replace")?.selected ?? false,
             try query("conversation-repository-suggestion-alternate-add")?.selected ?? false]
        }
        try assert(try keyboardSelection() == [false, false], "Down highlights the row itself.")
        try attach("keyboard-row-shows-replace-and-add", elementID: "conversation-repository-picker")
        for (key, expected, message) in [
            ("Right", [true, false], "Right should highlight Replace."), ("Right", [false, true], "Right again should highlight Add."),
            ("Left", [true, false], "Left should step back to Replace."), ("Left", [false, false], "Left from Replace should highlight the row."),
            ("Right", [true, false], "Right should highlight Replace again."),
        ] {
            try keys(key)
            try waitUntil(timeout: .seconds(5), message) { try keyboardSelection() == expected }
        }
        try attach("keyboard-highlights-replace", elementID: "conversation-repository-picker")
        try keys("Return")
        _ = try waitFor("conversation-repository-badge-alternate", timeout: .seconds(10))
        // Replace removes the worktrees one by one.
        try waitUntil(timeout: .seconds(15), "Replace should leave only alternate attached") {
            try attachedPaths().map { URL(fileURLWithPath: $0).lastPathComponent } == ["alternate"]
        }
        try waitUntil(timeout: .seconds(10), "Replace should remove the previous repository badges.") {
            try query("conversation-repository-badge-primary") == nil
                && query("conversation-repository-badge-secondary") == nil
        }
        try attach("replace-left-only-alternate")
        // Clicking a hovered row's Replace removes every selected repository too.
        try search("primary")
        try hover(waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10)))
        let primaryReplace = try waitFor("conversation-repository-suggestion-primary-replace", timeout: .seconds(5))
        try hover(primaryReplace)
        try attach("hovering-replace-on-primary")
        try click(primaryReplace)
        try waitUntil(timeout: .seconds(15), "Replace should leave only primary attached") {
            try attachedPaths() == [fixture.primary.path]
        }
        // Up and Down move the keyboard highlight between rows, each showing its buttons in turn.
        try search("suggested-parent")
        func suggestionRowIDs() throws -> [String] {
            try queryAll("conversation-repository-suggestion-*")
                .filter { element in !["-add", "-replace", "-parent"].contains { (element.id ?? "").hasSuffix($0) } }
                .sorted { $0.top < $1.top }
                .compactMap(\.id)
        }
        try waitUntil(timeout: .seconds(10), "The folder's path should match several repositories.") { try suggestionRowIDs().count >= 2 }
        let rowIDs = Array(try suggestionRowIDs().prefix(2))
        func showsButtons(_ id: String) throws -> Bool { try query("\(id)-replace") != nil && query("\(id)-add") != nil }
        try hover(waitFor("conversation-repository-search"))
        try keys("Down")
        try waitUntil(timeout: .seconds(5), "Down should show the next row's buttons and hide the first row's.") {
            try showsButtons(rowIDs[1]) && query("\(rowIDs[0])-add") == nil
        }
        try keys("Up")
        try waitUntil(timeout: .seconds(5), "Up should move the buttons back to the first row.") {
            try showsButtons(rowIDs[0]) && query("\(rowIDs[1])-add") == nil
        }
        // Up highlights the row again rather than a button, and Return on a highlighted Add
        // attaches the repository alongside the selected ones.
        try replaceText(in: waitFor("conversation-repository-search"), with: "changes")
        _ = try waitFor("conversation-repository-suggestion-changes", timeout: .seconds(10))
        try hover(waitFor("conversation-repository-search"))
        func changesSelection() throws -> [Bool] {
            [try query("conversation-repository-suggestion-changes-replace")?.selected ?? false,
             try query("conversation-repository-suggestion-changes-add")?.selected ?? false]
        }
        try keys("Down")
        _ = try waitFor("conversation-repository-suggestion-changes-add", timeout: .seconds(5))
        try keys("Right")
        try waitUntil(timeout: .seconds(5), "Right should highlight Replace.") { try changesSelection() == [true, false] }
        try keys("Up")
        try waitUntil(timeout: .seconds(5), "Up should highlight the row itself and keep its buttons.") {
            try changesSelection() == [false, false] && query("conversation-repository-suggestion-changes-add") != nil
        }
        try keys("Right")
        try keys("Right")
        try waitUntil(timeout: .seconds(5), "Right twice should highlight Add.") { try changesSelection() == [false, true] }
        try keys("Return")
        _ = try waitFor("conversation-repository-badge-changes", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(15), "Return on Add should attach changes alongside primary") {
            Set(try attachedPaths()) == Set([fixture.primary.path, fixture.changes.path])
        }
    }

    // case-contract: test_task_repository_settings_validate_persist_and_lock_after_start | Pending repository branch, merge-from, and merge-to settings wait for an active conversation turn, then persist across fresh CLI/XPC reads; a field saved while the repository's default branch-from and merge target are still being worked out waits for them and saves the typed value alongside the resolved defaults; invalid settings leave prior values intact, and settings are locked after worktree creation. Each setting is edited in place: the pencil beside a value opens an inline field with a checkmark that saves only that field and keeps the editor open on the saved value, and clicking outside the field or pressing Escape dismisses the edit without saving. The settings popover is wider than before with a larger title, and the repository chip's remove button is a larger target.
    func test_task_repository_settings_validate_persist_and_lock_after_start() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Repository settings through UI"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
        ])["result"] as? [String: Any]
        let taskID = try unwrap(created?["id"] as? String, "task ID")
        let path = fixture.primary.path
        try openTask(named: title)
        let badge = try waitFor("conversation-repository-badge-primary", timeout: .seconds(5))
        let removeBadgeButton = try waitFor("remove-conversation-repository-primary")
        try assert(removeBadgeButton.width >= 20, "The repository chip's remove button should be an easy target: \(removeBadgeButton.bounds)")
        try assert(removeBadgeButton.height >= 20, "The repository chip's remove button should be an easy target: \(removeBadgeButton.bounds)")
        try attach("repository-chip-enlarged-remove-button")

        // Opening the settings works the defaults out; holding the task's operation lock keeps
        // them from being saved, so a field saved meanwhile has to wait for them.
        let undecided = try unwrap(repositoryRecord(taskID: taskID, repositoryPath: path), "repository record")
        try assert(undecided["branchFrom"] as? String == "", "branch-from starts undecided")
        try assert(undecided["mergeTarget"] == nil, "the merge target starts undecided")
        let operationLock = try LinuxTaskOperationLockBarrier(fixture: self, taskID: taskID)
        defer { try? operationLock.release() }
        try click(badge)
        let initialBranchValue = try waitFor("conversation-repository-branch-value", timeout: .seconds(5))
        try assert(try query("conversation-repository-branch-edit") != nil, "The branch pencil should show")
        Thread.sleep(forTimeInterval: 0.5)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branchFrom"] as? String == "",
                   "The defaults can't be saved while the task's operation lock is held.")
        try click(waitFor("conversation-repository-branch-edit"))
        try replaceText(in: waitFor("conversation-repository-branch", timeout: .seconds(5)), with: "saved-before-defaults")
        try click(waitFor("conversation-repository-branch-save"))
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branch"] as? String == "auto", "The branch should wait for the lock")
        try assert(try query("codex-chat-error") == nil, "A field saved before the defaults are known must wait for them, not fail.")
        try operationLock.release()
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "branch", expected: "saved-before-defaults"), "The branch should be saved")
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "branchFrom", expected: "main"), "branch-from should resolve to main")
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "mergeTarget", expected: "main"), "The merge target should resolve to main")
        try waitUntil(timeout: .seconds(5), "The popover should show the resolved branch-from once it is saved.") {
            self.accessibleLabelOrValue(of: try self.query("conversation-repository-branch-from-value")) == "main"
        }
        try assert(accessibleLabelOrValue(of: try query("conversation-repository-branch-value")) == "saved-before-defaults", "The branch value should show the saved branch")
        try assert(try query("codex-chat-error") == nil, "No error should show")
        try attach("branch-saved-before-defaults-keeps-them")
        let initialBranch = "saved-before-defaults"
        let initialBranchFrom = "main"
        let settingsTitle = try waitFor("conversation-repository-settings-title")
        let branchValue = try waitFor("conversation-repository-branch-value")
        let branchEdit = try waitFor("conversation-repository-branch-edit")
        let popover = try unwrap(popoverWindowBounds(containing: settingsTitle), "the settings popover window")
        try assert(popover[2] >= 340, "The repository settings popover should be roomier than before: \(popover)")
        try assert(settingsTitle.height >= 17, "The repository settings title should use a larger font: \(settingsTitle.bounds)")
        try assert(branchEdit.left - branchValue.right < 6, "The edit pencil should sit right beside its value: \(branchValue.bounds) \(branchEdit.bounds)")
        try assert(branchEdit.width >= 20, "The edit pencil should be an easy target: \(branchEdit.bounds)")
        try assert(try query("save-conversation-repository-button") == nil, "Per-field checkmarks replace the popover-wide Save button.")
        try assert(try query("remove-conversation-repository-button") == nil, "Removal moved from the popover to the repository chip badge.")
        try attach("repository-settings-popover-pencils")
        try attachRegionScreenshot([branchValue, branchEdit], named: "repository-branch-value-and-pencil")
        _ = initialBranchValue
        try click(branchEdit)
        let branchField = try waitFor("conversation-repository-branch", timeout: .seconds(5))
        let branchSave = try unwrap(try query("conversation-repository-branch-save"), "Editing a value should show a confirmation checkmark.")
        try assert(branchSave.left > branchField.left, "The checkmark should sit inside the field's trailing edge.")
        try assert(abs(branchSave.midY - branchField.midY) < 6, "The checkmark should be inside the field: \(branchSave.bounds) \(branchField.bounds)")
        try assert(try query("conversation-repository-branch-from-save") == nil, "Only the field being edited shows a checkmark.")
        try replaceText(in: branchField, with: "invalid branch")
        try attach("inline-branch-edit-checkmark")
        try attachRegionScreenshot([branchField, branchSave], named: "inline-branch-field-and-checkmark")
        try click(waitFor("conversation-repository-branch-save"))
        _ = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branch"] as? String == initialBranch, "An invalid branch must keep the saved one")
        try assert(try query("conversation-repository-branch") != nil, "A rejected value should stay open for correction.")

        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: taskID)
        defer { try? conversationReservation.release() }
        try replaceText(in: waitFor("conversation-repository-branch"), with: "conversation-edited")
        try click(waitFor("conversation-repository-branch-save"))
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branch"] as? String == initialBranch,
                   "Repository settings should remain unchanged while a conversation turn holds its reservation.")
        try conversationReservation.release()
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "branch", expected: "conversation-edited"), "The branch should save after the turn")
        try waitForAbsence("conversation-repository-branch", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try waitFor("conversation-repository-branch-value")) == "conversation-edited", "The editor should stay open on the saved value.")

        try click(waitFor("conversation-repository-branch-from-edit"))
        try replaceText(in: waitFor("conversation-repository-branch-from", timeout: .seconds(5)), with: "discarded-edit")
        try click(waitFor("conversation-repository-settings-title"))
        try waitForAbsence("conversation-repository-branch-from", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try waitFor("conversation-repository-branch-from-value")) == initialBranchFrom, "A dismissed edit must not change the shown value.")
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branchFrom"] as? String == initialBranchFrom, "A dismissed edit must not be saved.")
        try attach("click-outside-dismisses-edit")

        try click(waitFor("conversation-repository-branch-from-edit"))
        try replaceText(in: waitFor("conversation-repository-branch-from", timeout: .seconds(5)), with: "escaped-edit")
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-from", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try waitFor("conversation-repository-branch-from-value")) == initialBranchFrom, "An escaped edit must not change the shown value.")
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branchFrom"] as? String == initialBranchFrom, "An escaped edit must not be saved.")
        try attach("escape-dismisses-edit")

        try click(waitFor("conversation-repository-branch-from-edit"))
        try replaceText(in: waitFor("conversation-repository-branch-from", timeout: .seconds(5)), with: "branch-source")
        try click(waitFor("conversation-repository-branch-from-save"))
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "branchFrom", expected: "branch-source"), "branch-from should save")
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branch"] as? String == "conversation-edited", "Saving one field must keep the others.")

        try waitForAbsence("conversation-repository-branch-from", timeout: .seconds(10))
        try click(waitFor("conversation-repository-merge-target-edit"))
        try replaceText(in: waitFor("conversation-repository-merge-target", timeout: .seconds(5)), with: "branch-source")
        try click(waitFor("conversation-repository-merge-target-save"))
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "mergeTarget", expected: "branch-source"), "The merge target should save")
        try waitForAbsence("conversation-repository-merge-target", timeout: .seconds(10))
        try click(waitFor("conversation-repository-merge-target-edit"))
        try replaceText(in: waitFor("conversation-repository-merge-target", timeout: .seconds(5)), with: "missing-local-branch")
        try click(waitFor("conversation-repository-merge-target-save"))
        _ = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["mergeTarget"] as? String == "branch-source",
                   "Rejecting an invalid merge target must preserve the saved value.")
        try replaceText(in: waitFor("conversation-repository-merge-target"), with: "branch-source")
        try click(waitFor("conversation-repository-merge-target-save"))
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "mergeTarget", expected: "branch-source"), "The merge target should stay saved")
        try waitForAbsence("conversation-repository-merge-target", timeout: .seconds(10))
        try attach("saved-settings-stay-visible")
        // Reopen the popover so the values come from the saved record.
        try click(waitFor("task-view-title"))
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(10))
        try click(waitFor("conversation-repository-badge-primary"))
        let reopenedBranch = try waitFor("conversation-repository-branch-value", timeout: .seconds(5))
        let reopenedBranchFrom = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(5))
        let reopenedMergeTarget = try waitFor("conversation-repository-merge-target-value", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: reopenedBranch) == "conversation-edited", "The reopened branch should be saved")
        try assert(accessibleLabelOrValue(of: reopenedBranchFrom) == "branch-source", "The reopened branch-from should be saved")
        try assert(accessibleLabelOrValue(of: reopenedMergeTarget) == "branch-source", "The reopened merge target should be saved")
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["isPending"] as? Bool == true, "The repository is still pending")
        // Close the popover first: on a virtual screen the prompt typed right after the click that
        // dismisses it can reach the closing popover instead of the composer.
        try click(waitFor("task-view-title"))
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(10))

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
        try click(waitFor("conversation-repository-badge-primary"))
        _ = try waitFor("conversation-repository-settings-locked", timeout: .seconds(5))
        try assert(try query("conversation-repository-branch-edit") == nil, "Locked settings have no pencil")
        try assert(try query("conversation-repository-branch-save") == nil, "Locked settings have no checkmark")
        try assertCLIError(
            try runCLI([
                "task", "repository", "edit", taskID,
                "--repo", path,
                "--branch", "changed-after-start",
                "--branch-from", "branch-source",
                "--merge-target", "branch-source",
            ], expectedStatus: 1),
            code: "invalid_transition"
        )
        let final = try unwrap(repositoryRecord(taskID: taskID, repositoryPath: path), "final repository record")
        try assert(final["branch"] as? String == "conversation-edited", "The final branch")
        try assert(final["branchFrom"] as? String == "branch-source", "The final branch-from")
        try assert(final["mergeTarget"] as? String == "branch-source", "The final merge target")
        try assert(final["isPending"] as? Bool == false, "The repository is no longer pending")
    }

    // case-contract: test_task_repository_branch_from_fetches_remote_branch | A branch-from that exists only on a Git remote and was never fetched is fetched when repository settings are saved, and the pending record stores its remote-tracking branch; a branch-from missing locally and on every remote is rejected without changing the saved settings; a remote that can't be reached reports the fetch failure instead of a missing branch and also keeps the saved settings; starting the task fetches the remote branch again, so its worktree starts from the remote's latest commit even after the remote branch moved ahead, without making the remote branch the task branch's upstream.
    func test_task_repository_branch_from_fetches_remote_branch() throws {
        let remoteBranch = "remote-only/branch-from"
        let trackingRef = "refs/remotes/origin/\(remoteBranch)"
        let remote = runDirectory.appendingPathComponent("branch-from-origin.git", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remote.path), "Each UI case should use a fresh owned bare remote.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try runGit(remote, "init", "--bare")
        let remoteCommit = try runGitOutput(
            fixture.primary, "commit-tree", "main^{tree}", "-p", "main", "-m", "Create remote-only branch-from fixture commit"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        defer { try? runGit(fixture.primary, "remote", "remove", "origin") }
        try runGit(fixture.primary, "push", "--quiet", "origin", "main", "\(remoteCommit):refs/heads/\(remoteBranch)")
        // Pushing records the remote-tracking ref; drop it so the branch exists only on the remote.
        try runGit(fixture.primary, "update-ref", "-d", trackingRef)
        let trackingRefs = try runGitOutput(fixture.primary, "for-each-ref", "--format=%(refname)", trackingRef)
        try assert(trackingRefs.trimmingCharacters(in: .whitespacesAndNewlines) == "", "The remote branch must start unfetched.")

        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let title = "Remote branch-from through UI"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any]
        let taskID = try unwrap(created?["id"] as? String, "task ID")
        let path = fixture.primary.path
        // This case is about the task's base. Manual mode keeps Review from publishing the task
        // branch to the fixture origin and opening a pull request through an unfixtured gh.
        try setPullRequestMode("manual", taskID: taskID)
        try openTask(named: title)
        try click(waitFor("conversation-repository-badge-primary", timeout: .seconds(5)))
        try click(waitFor("conversation-repository-branch-from-edit", timeout: .seconds(5)))
        try replaceText(in: waitFor("conversation-repository-branch-from", timeout: .seconds(5)), with: remoteBranch)
        try attach("branch-from-names-remote-only-branch")
        try click(waitFor("conversation-repository-branch-from-save"))
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: path, key: "branchFrom", expected: "origin/\(remoteBranch)"),
                   "The remote branch-from should be saved as its remote-tracking branch")
        try assert(try runGitOutput(fixture.primary, "rev-parse", trackingRef).trimmingCharacters(in: .whitespacesAndNewlines) == remoteCommit,
                   "Saving should fetch the remote branch")
        let localBranches = try runGitOutput(fixture.primary, "for-each-ref", "--format=%(refname)", "refs/heads/\(remoteBranch)")
        try assert(localBranches.trimmingCharacters(in: .whitespacesAndNewlines) == "", "Fetching must not create a local branch.")
        try waitForAbsence("conversation-repository-branch-from", timeout: .seconds(10))

        let branchFromValue = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: branchFromValue) == "origin/\(remoteBranch)", "The popover should show the remote-tracking branch")
        try attach("remote-branch-from-fetched-and-saved")

        try click(waitFor("conversation-repository-branch-from-edit"))
        try replaceText(in: waitFor("conversation-repository-branch-from", timeout: .seconds(5)), with: "missing-everywhere/branch")
        try click(waitFor("conversation-repository-branch-from-save"))
        let error = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(error.label.contains("missing-everywhere/branch"), error.label)
        try attach("branch-from-missing-everywhere-rejected")
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branchFrom"] as? String == "origin/\(remoteBranch)",
                   "Rejecting a missing branch-from must preserve the saved value.")
        try assert(try query("conversation-repository-branch-from") != nil, "A rejected value should stay open for correction.")

        try runGit(fixture.primary, "remote", "set-url", "origin", runDirectory.appendingPathComponent("unreachable-origin.git").path)
        try replaceText(in: waitFor("conversation-repository-branch-from"), with: "unfetched/branch")
        try click(waitFor("conversation-repository-branch-from-save"))
        try waitUntil(timeout: .seconds(10), "A fetch failure should be reported as such, not as a missing branch: \(String(describing: try? query("codex-chat-error")?.label))") {
            (try query("codex-chat-error"))?.label.contains("couldn't fetch 'unfetched/branch' from origin") == true
        }
        try attach("unreachable-remote-reports-fetch-failure")
        try runGit(fixture.primary, "remote", "set-url", "origin", remote.path)
        try assert(try repositoryRecord(taskID: taskID, repositoryPath: path)?["branchFrom"] as? String == "origin/\(remoteBranch)",
                   "A failed fetch must preserve the saved value.")
        // Escape first cancels the open field edit (#173), then a second Escape closes the editor.
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-from", timeout: .seconds(10))
        try assert(try query("conversation-repository-branch-from-value") != nil, "Cancelling the field edit should leave the editor open.")
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-from-value", timeout: .seconds(10))

        // The remote branch moves ahead after it was fetched; starting must use the newer commit.
        let newerCommit = try runGitOutput(
            fixture.primary, "commit-tree", "main^{tree}", "-p", remoteCommit, "-m", "Advance remote-only branch-from fixture"
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        try runGit(fixture.primary, "push", "--quiet", "origin", "\(newerCommit):refs/heads/\(remoteBranch)")
        try runGit(fixture.primary, "update-ref", trackingRef, remoteCommit)

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
        let started = try unwrap(repositoryRecord(taskID: taskID, repositoryPath: path), "started repository record")
        try assert(started["isPending"] as? Bool == false, "Starting should create the worktree")
        try assert(started["branchFrom"] as? String == "origin/\(remoteBranch)", "branch-from stays the remote-tracking branch")
        let worktree = URL(fileURLWithPath: try unwrap(started["worktreePath"] as? String, "worktree path"), isDirectory: true)
        let taskBranch = try unwrap(started["branch"] as? String, "task branch")
        try assert(try runGitOutput(worktree, "rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines) == newerCommit,
                   "The worktree should start from the remote's latest commit")
        let upstream = try runGitOutput(worktree, "config", "--default", "", "--get", "branch.\(taskBranch).remote")
        try assert(upstream.trimmingCharacters(in: .whitespacesAndNewlines) == "", "The remote branch-from must not become the task branch's upstream.")
    }

    /// A screen capture of the element's frame, as XCUITest's `element.screenshot()`.
    private func captureRegion(_ element: AccessibleElement, named name: String) throws -> URL {
        let url = artifacts.appendingPathComponent(name + ".png")
        let script = "import sys\nfrom PIL import ImageGrab\nx, y, w, h = map(int, sys.argv[2:6])\nImageGrab.grab(bbox=(x, y, x + w, y + h)).save(sys.argv[1])\n"
        try command("/usr/bin/python3", ["-c", script, url.path] + element.bounds.map(String.init))
        return url
    }

    /// The mean absolute per-channel difference of two captures, from 0 to 1.
    private func meanImageDifference(_ first: URL, _ second: URL) throws -> Double {
        let script = """
        import sys
        from PIL import Image, ImageChops
        a = Image.open(sys.argv[1]).convert("RGB")
        b = Image.open(sys.argv[2]).convert("RGB")
        w, h = min(a.width, b.width), min(a.height, b.height)
        diff = ImageChops.difference(a.crop((0, 0, w, h)), b.crop((0, 0, w, h)))
        print(sum(sum(pixel) for pixel in diff.getdata()) / (255.0 * 3 * max(1, w * h)))
        """
        let output = try command("/usr/bin/python3", ["-c", script, first.path, second.path])
        return Double(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// Whether the empty conversation's repository title shows the appearance's accent: orange
    /// in dark, indigo in light, with the macOS case's pixel thresholds.
    private func repositoryTitleHasColor(appearance: String) throws -> Bool {
        let name = "repository-title-\(appearance)"
        guard (try? attach(name, elementID: "empty-conversation-repository-title")) != nil else { return false }
        let script = """
        import sys
        from PIL import Image
        image = Image.open(sys.argv[1]).convert("RGB")
        count = 0
        for r, g, b in image.getdata():
            r, g, b = r / 255, g / 255, b / 255
            if sys.argv[2] == "dark":
                match = r > 0.65 and g > 0.25 and r > g * 1.3 and b < 0.25
            else:
                match = b > r * 1.5 and b > g * 1.2 and g > 0.18
            count += match
        print(count)
        """
        let output = try command("/usr/bin/python3", ["-c", script, artifacts.appendingPathComponent(name + ".png").path, appearance])
        return (Int(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) > 3
    }
}

extension LinuxUIFixture {
    static let cases07: [String: LinuxUICase] = [
        "test_task_progress_reports_clear_on_failed_turns_and_questions": { try $0.test_task_progress_reports_clear_on_failed_turns_and_questions() },
        "test_task_roots_set_get_order_deduplication_and_validation": { try $0.test_task_roots_set_get_order_deduplication_and_validation() },
        "test_conversation_repository_picker_adds_repository_worktree": { try $0.test_conversation_repository_picker_adds_repository_worktree() },
        "test_conversation_repository_picker_add_and_replace_buttons": { try $0.test_conversation_repository_picker_add_and_replace_buttons() },
        "test_task_repository_settings_validate_persist_and_lock_after_start": { try $0.test_task_repository_settings_validate_persist_and_lock_after_start() },
        "test_task_repository_branch_from_fetches_remote_branch": { try $0.test_task_repository_branch_from_fetches_remote_branch() },
    ]
}
