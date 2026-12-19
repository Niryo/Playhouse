import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases03.swift.
extension LinuxUIFixture {
    // case-contract: test_task_done_removes_worktree_and_preserves_branch | Sending the first message derives an auto branch from the generated task title, with a prompt fallback when title generation fails. Every linked PR must be merged before the task can move to Done. App focus checks each linked PR no more than once per 20 seconds; rapid focus changes are coalesced into one refresh after the cooldown. An unmerged PR keeps its link and suppresses the completion button. PR links and the green completion button have hit targets of at least 30×30 points. After all PRs merge, a later focus check replaces their links with a green completion button; clicking it waits for the task lock and then trusts that already-confirmed merge state, moving the task to Done immediately without re-querying GitHub even if merge status changed while the lock was held. The CLI's task move command has no such cached state, so it always verifies merge status directly with GitHub before completing, including rechecking after waiting for a contended task lock, and reports unmerged pull requests instead of completing when a PR is not actually merged. Completion removes managed worktrees while preserving their branches, does not merge into the local target, retains conversation history, and exposes the task in the searchable archive, whose conversation keeps its composer for follow-up questions; the CLI and the visible archive search the task's stored transcript, matching both the user's prompts and the assistant's replies case-insensitively. Search returns matching titles first, followed by unique conversation matches, with substring matching even for two-character queries. The visible archive shows a search indicator while waiting for conversation results and clearing the query restores browsing; the visible archive loads the newest 40 first, and reveals older tasks as the user scrolls. While only some linked PRs are merged, each merged PR's number shows in merged purple and the task offers no completion checkmark until all are merged. The archive slides in from the board header's archive button as a 340-point SidePanel atom (done-archive-panel) along the window's trailing edge, and its close button slides it away until the button opens it again.
    func test_task_done_removes_worktree_and_preserves_branch() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [123, 456]).merging(Self.prCheckCooldownEnvironment) { $1 }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        try openNewTaskConversation()
        try chooseRepositorySuggestion("primary")
        _ = try waitFor("message-composer")
        let task = try unwrap(tasksFromBoardList().first, "the new task")
        let record = try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first, "the pending repository")
        var path = try unwrap(record["worktreePath"] as? String, "the worktree path")
        var branch = try unwrap(record["branch"] as? String, "the branch")
        let taskID = try unwrap(task["id"] as? String, "the task id")
        _ = try runCLI(["task", "repository", "add-batch", taskID, "--repo", fixture.secondary.path])
        try assert((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.count == 2, "The task has two repositories")
        try assert(branch == "auto", "A pending repository's branch is auto: \(branch)")
        try assert(record["isPending"] as? Bool == true, "The repository is pending")
        try assert(path == fixture.primary.path, "A pending repository points at its source: \(path)")
        let taskPrompt = "Please update the README and add concise setup steps for first time contributors tomorrow. Include the QX cafe workflow."
        let generatedBranch = "generated-fixture-title"
        try assert(record["mergeTarget"] == nil, "A pending repository's merge target is undecided until its settings open or the task starts.")
        _ = try waitFor("message-composer", timeout: .seconds(15)) { $0.enabled }
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Untitled task", prompt: taskPrompt)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task reaches Review")
        let startedRecord = try unwrap((taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the started repository")
        try assert(startedRecord["isPending"] as? Bool == false, "The started repository is no longer pending")
        path = try unwrap(startedRecord["worktreePath"] as? String, "the worktree path")
        branch = try unwrap(startedRecord["branch"] as? String, "the branch")
        try assert(path != fixture.primary.path, "The started task works in a managed worktree")
        let startedTask = try taskRecord(id: taskID) ?? [:]
        try assert(branch == generatedBranch || (branch.hasPrefix(generatedBranch + "-") && branch.count == generatedBranch.count + 5),
                   "Auto branch must use the generated title (plus a suffix when taken); task=\(startedTask)")
        let codexHistoryURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let codexHistory = try unwrap(JSONSerialization.jsonObject(with: Data(contentsOf: codexHistoryURL)) as? [String: Any], "the Codex history")
        try assert(codexHistory["threadStartCwd"] as? String == path, "Codex thread startup must use the managed worktree as cwd.")
        let turnHistory = try unwrap((codexHistory["turns"] as? [[String: Any]])?.first, "the first turn")
        try assert(turnHistory["cwd"] as? String == path, "The user turn must use the managed worktree as cwd.")
        let activeWorktreePaths = try unwrap(taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]], "worktrees").compactMap { $0["worktreePath"] as? String }
        try assert(turnHistory["runtimeWorkspaceRoots"] as? [String] == activeWorktreePaths, "The turn's roots are the task's worktrees: \(turnHistory)")
        let taskBranchHead = try runGitOutput(URL(fileURLWithPath: path), "rev-parse", "HEAD")
        let originalTargetHead = try runGitOutput(fixture.primary, "rev-parse", "main")
        try assert(taskBranchHead == originalTargetHead, "The task branch starts at the target")
        try "Master advanced after this task branch was created.\n".write(
            to: fixture.primary.appendingPathComponent("target-only.txt"), atomically: true, encoding: .utf8)
        try runGit(fixture.primary, "add", "target-only.txt")
        try runGit(fixture.primary, "commit", "-m", "Advance merge target while task is under review")
        let targetHead = try runGitOutput(fixture.primary, "rev-parse", "main")
        try click(waitFor("back-to-board-button"))
        var currentTitle = "Generating title…"
        try waitUntil(timeout: .seconds(20), "The title placeholder should eventually resolve.") {
            currentTitle = try unwrap(taskRecord(id: taskID)?["title"] as? String, "the title")
            return currentTitle != "Generating title…"
        }
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")
        try seedTaskPullRequest(taskID: taskID, number: 456, url: "https://github.com/playhouse-test/fixture/pull/456", repositoryIndex: 1)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let prLinkID = "task-pr-link-\(taskID)-123"
        let secondPRLinkID = "task-pr-link-\(taskID)-456"
        let prLink = try waitFor(prLinkID)
        let secondPRLink = try waitFor(secondPRLinkID)
        try assert(prLink.width >= 30 && prLink.height >= 30, "A PR link should have a comfortable hit target: \(prLink.bounds)")
        try assert(secondPRLink.width >= 30 && secondPRLink.height >= 30, "The second PR link should have a comfortable hit target: \(secondPRLink.bounds)")
        let completionID = "task-complete-merged-pr-\(taskID)"
        try assert(try query(completionID) == nil, "No completion button while PRs are open")
        func calls() -> [String] { ghCallLines(ghEnvironment) }
        try waitUntil("Opening the board should check the linked PR.") { calls().count >= 2 }
        try assert(Set(calls().suffix(2)) == Set(["123", "456"]), "The board checks both PRs: \(calls())")
        try assert(try query(prLinkID) != nil, "An unmerged PR should stay as a link.")
        try assert(try query(secondPRLinkID) != nil, "A second unmerged PR should stay as a link.")
        Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.1)
        let ghStateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        try "123=merged\n456=unmerged\n".write(to: ghStateURL, atomically: true, encoding: .utf8)
        let previousCheckCount = calls().count
        try activateOtherAppThenReturn()
        try waitUntil(timeout: .seconds(25), "Regaining focus should refresh the PR merge state.") { calls().count >= previousCheckCount + 2 }
        try assert(Set(calls().suffix(2)) == Set(["123", "456"]), "Focus checks both PRs: \(calls())")
        try assert(try query(completionID) == nil, "The task should remain incomplete while any linked PR is unmerged.")
        try assert(try query(prLinkID) != nil && query(secondPRLinkID) != nil, "Both PR links stay")
        _ = try waitFor(prLinkID) { $0.value == "merged" }
        try assert(try waitFor(secondPRLinkID).value == "green", "The open PR keeps its check colour.")
        try attach("One of two PRs merged: its number is purple, no checkmark yet")
        // Waiting for the link and the screenshot can outlast the cooldown on a slow runner, so
        // start a fresh one right before the rapid changes: they then all fall inside it.
        Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.1)
        let cooldownStartCount = calls().count
        try activateOtherAppThenReturn()
        try waitUntil(timeout: .seconds(25), "A focus change after the cooldown should check both PRs.") { calls().count >= cooldownStartCount + 2 }
        let rapidFocusCheckCount = calls().count
        for _ in 0..<4 { try activateOtherAppThenReturn() }
        Thread.sleep(forTimeInterval: 0.5)
        try assert(calls().count == rapidFocusCheckCount, "Rapid focus changes should not repeat GitHub checks: \(calls())")
        try waitUntil(timeout: .seconds(25), "A focus check suppressed during cooldown should run once after the cooldown.") {
            calls().count == rapidFocusCheckCount + 2
        }
        Thread.sleep(forTimeInterval: 0.5)
        try assert(calls().count == rapidFocusCheckCount + 2, "Multiple cooldown focus changes should produce exactly one trailing refresh.")
        Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.1)
        try "123=merged\n456=merged\n".write(to: ghStateURL, atomically: true, encoding: .utf8)
        let thirdCheckCount = calls().count
        try activateOtherAppThenReturn()
        try waitUntil("Regaining focus should refresh both PR merge states.") { calls().count >= thirdCheckCount + 2 }
        try assert(Set(calls().suffix(2)) == Set(["123", "456"]), "Focus checks both PRs: \(calls())")
        _ = try waitFor(completionID)
        let completionButton = try revealOnBoard(completionID)
        try assert(completionButton.width >= 30 && completionButton.height >= 30, "The completion action should have a comfortable hit target: \(completionButton.bounds)")
        try assert(completionButton.label == "Green checkmark. Complete task, all linked pull requests merged", "Completion label: \(completionButton.label)")
        try assertContainsGreenForeground(completionID)
        try assert(try query(prLinkID) == nil && query(secondPRLinkID) == nil, "The merged PR links give way to the completion button")
        let moveLock = try LinuxTaskOperationLockBarrier(fixture: self, taskID: taskID)
        _ = try waitFor("task-card-\(taskID)")
        try click(completionButton)
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The UI move should wait while another process owns the task operation lock.")
        try "123=merged\n456=unmerged\n".write(to: ghStateURL, atomically: true, encoding: .utf8)
        try moveLock.release()
        try waitForAbsence("task-card-\(taskID)", timeout: .seconds(15))
        try attach("after-completion-click")
        let completedRecord = try taskRecord(id: taskID)
        try assert(completedRecord?["status"] as? String == "Done", "[\(String(describing: completedRecord?["status"])) \(String(describing: completedRecord?["statusMessage"])) alert=\(String(describing: try? query("alert-message")))] Completion should trust the already-confirmed merge state and complete without rechecking GitHub, even though merge status changed to unmerged while the click waited for the task lock.")
        // The sent prompt is history, not a draft, and completion keeps the conversation.
        let completedHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
        try assert((completedHistory["messages"] as? [[String: Any]] ?? []).contains { $0["role"] as? String == "user" && $0["text"] as? String == taskPrompt },
                   "The completed task keeps its prompt in history")
        try assert(try runCLI(["task", "move", taskID, "Done"])["ok"] as? Bool == true, "Moving a Done task to Done succeeds")
        try assert(!FileManager.default.fileExists(atPath: path), "Moving a task to Done must remove its managed worktree.")
        try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "main") == targetHead, "Moving a task to Done must not merge into the local target.")
        try assert(try String(contentsOf: fixture.primary.appendingPathComponent("target-only.txt"), encoding: .utf8) == "Master advanced after this task branch was created.\n", "The target file is untouched")
        try assert(!FileManager.default.fileExists(atPath: fixture.primary.appendingPathComponent("task-result.txt").path), "No task result was merged")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Done", "The task is Done")

        let archiveFixtureExecutable = fixture.root.appendingPathComponent("codex-fixture-title-archive-ui").path
        try assert(FileManager.default.isExecutableFile(atPath: archiveFixtureExecutable), "The archive fixture is installed")
        var titleMatchID = ""
        var newestContentID = ""
        var longTranscriptID = ""
        for index in 1...39 {
            if index == 39 {
                let titleMatch = try unwrap(try runCLI(["task", "create", "--title", "fixture-secret title match QX", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.custom.path])["result"] as? [String: Any], "title match")
                titleMatchID = try unwrap(titleMatch["id"] as? String, "title match id")
                _ = try runCLI(
                    ["conversation", "send", titleMatchID, "--message", "Echo the outcome command for \(titleMatchID). Check QX.", "--answer", "color=Blue", "--answer", "token=fixture-secret"],
                    extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": archiveFixtureExecutable])
                try assert((try runCLI(["task", "move", titleMatchID, "Done"])["result"] as? [String: Any])?["status"] as? String == "Done", "The title match is Done")
            }
            let filler = try unwrap(try runCLI(["task", "create", "--title", "Archive page filler \(index)", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.custom.path])["result"] as? [String: Any], "filler")
            let fillerID = try unwrap(filler["id"] as? String, "filler id")
            let message = "Echo the outcome command for \(fillerID)." + (index == 39 ? " Check QX." : "")
            if index == 1 { longTranscriptID = fillerID }
            if index == 39 { newestContentID = fillerID }
            _ = try runCLI(
                ["conversation", "send", fillerID, "--message", message, "--answer", "color=Blue", "--answer", "token=fixture-secret"],
                extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": archiveFixtureExecutable])
            try assert((try runCLI(["task", "move", fillerID, "Done"])["result"] as? [String: Any])?["status"] as? String == "Done", "The filler is Done")
        }


        let archiveResultID = "done-archive-task-\(taskID)"
        let titleMatchResultID = "done-archive-task-\(titleMatchID)"
        try click(waitFor("done-archive-button"))
        _ = try waitFor(titleMatchResultID, timeout: .seconds(10))
        let archiveList = try waitFor("done-archive-list") { $0.value == "40 tasks loaded" }
        try assert(try query(archiveResultID) == nil, "Older tasks should not be loaded into the first archive page.")
        // The end of a list counts only once it stays in view, so a second page would come late.
        Thread.sleep(forTimeInterval: 0.5)
        try assert(try query("done-archive-list")?.value == "40 tasks loaded" && query(archiveResultID) == nil,
                   "The archive keeps one page until it is scrolled.")
        // A swipe moves the list a whole page; a wheel click only a few lines.
        try waitUntil(timeout: .seconds(30), "Scrolling should load older completed tasks into the archive viewport.") {
            if let result = try query(archiveResultID), result.top >= archiveList.top, result.bottom <= archiveList.bottom { return true }
            try scroll(over: archiveList, clicks: 20)
            Thread.sleep(forTimeInterval: 0.2)
            return false
        }
        // The archive is a SidePanel atom along the window's trailing edge; its close button slides it away.
        let archivePanel = try waitFor("done-archive-panel")
        let boardWindow = try windowBounds()
        try assert(abs(archivePanel.width - 340) <= 1, "The archive's side panel is 340 points wide: \(archivePanel.bounds)")
        try assert(abs(archivePanel.right - (boardWindow[0] + boardWindow[2])) <= 2, "The side panel slides in along the window's trailing edge: \(archivePanel.bounds) in \(boardWindow)")
        let listNow = try waitFor("done-archive-list")
        try assert(listNow.left >= archivePanel.left && listNow.right <= archivePanel.right && listNow.top >= archivePanel.top && listNow.bottom <= archivePanel.bottom,
                   "The list sits inside the side panel: \(listNow.bounds) in \(archivePanel.bounds)")
        try attach("Board Done archive in its SidePanel")
        try click(waitFor("close-done-archive-button"))
        try waitForAbsence("done-archive-panel", timeout: .seconds(5))
        try waitForAbsence("done-archive-list", timeout: .seconds(5))
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-panel", timeout: .seconds(5))
        _ = try waitFor(titleMatchResultID, timeout: .seconds(10))
        func searchArchive(_ text: String) throws {
            try click(waitFor("done-archive-search"))
            try type(text)
        }
        try searchArchive("no-such-archive-task")
        _ = try waitFor("done-archive-empty-state", timeout: .seconds(10))
        try click(waitFor("clear-archive-search-button"))
        _ = try waitFor("done-archive-list") { $0.value == "40 tasks loaded" }
        try waitForAbsence(archiveResultID)
        let newestContentResultID = "done-archive-task-\(newestContentID)"
        // Add a long, unmatched conversation to the real store so the
        // short-query scan stays visible through a full GTK accessibility read.
        try storedConversationExecute("""
            WITH RECURSIVE numbers(n) AS (VALUES(1) UNION ALL SELECT n + 1 FROM numbers WHERE n < 20),
            turn AS (SELECT task_id, id FROM conversation_turns WHERE task_id = '\(longTranscriptID)' LIMIT 1),
            content AS (SELECT replace(hex(zeroblob(512000)), '00', 'café ') AS text)
            INSERT INTO conversation_messages(task_id, turn_id, id, position, payload)
            SELECT task_id, id, 'archive-search-load-' || n, 1000 + n,
                   json_object('id', 'archive-search-load-' || n, 'role', 'assistant', 'text', text, 'imageDataURLs', json('[]'))
            FROM turn CROSS JOIN numbers CROSS JOIN content;
            """)
        let searchField = try waitFor("done-archive-search")
        try setClipboard("QX")
        try click(searchField)
        try keys("ctrl+v")
        try attach("Archive search loader")
        let loaderID = "done-archive-searching"
        let loaderLabel = "name:Searching conversations…"
        let titlePhaseIDs = [loaderID, loaderLabel, titleMatchResultID, newestContentResultID, "done-archive-empty-state"]
        try waitUntil(timeout: .seconds(5), "The title match is visible under the loader before any conversation matches.") {
            let snapshot = try queryEach(titlePhaseIDs)
            return (snapshot[loaderID] != nil || snapshot[loaderLabel] != nil) && snapshot[titleMatchResultID] != nil
                && snapshot[newestContentResultID] == nil && snapshot["done-archive-empty-state"] == nil
        }
        try attach("Archive search loader detail", elementID: "done-archive-panel")
        try waitUntil("The title match should precede the newer conversation match.") {
            let elements = try queryAll("done-archive-*")
            guard let title = elements.first(where: { $0.id == titleMatchResultID }),
                  let newest = elements.first(where: { $0.id == newestContentResultID }),
                  let oldest = elements.first(where: { $0.id == archiveResultID }) else { return false }
            return elements.contains { $0.id == "done-archive-list" && $0.value == "3 tasks loaded" }
                && !elements.contains { $0.id == "done-archive-searching" }
                && title.top < newest.top && newest.top < oldest.top
        }
        try attach("Title match above the conversation matches")
        try attach("Archive search ordered results detail", elementID: "done-archive-panel")
        try storedConversationExecute("""
            DELETE FROM conversation_messages WHERE task_id = '\(longTranscriptID)' AND id GLOB 'archive-search-load-*';
            """)
        try click(waitFor("clear-archive-search-button"))
        try waitForAbsence("clear-archive-search-button")
        try pasteText("answers RECEIVED: blue", into: waitFor("done-archive-search"))
        try waitUntil("Searching the assistant's stored reply should show its conversation match and filter out unrelated title matches.") {
            try query(archiveResultID) != nil && query(titleMatchResultID) == nil
        }
        try click(waitFor("clear-archive-search-button"))
        try pasteText("X CAFÉ", into: waitFor("done-archive-search"))
        try waitUntil("Searching the user's stored prompt should show its conversation match and filter out unrelated title matches.") {
            try query(archiveResultID) != nil && query(titleMatchResultID) == nil
        }
        try click(waitFor("clear-archive-search-button"))
        try searchArchive(currentTitle)
        let archiveResult = try waitFor(archiveResultID, timeout: .seconds(10))
        try assert(try query(titleMatchResultID) == nil, "The title search filters out the title match")
        try click(archiveResult)
        _ = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(10))
        _ = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(10))
        try assert(try query("message-composer") != nil, "Archived conversations keep the composer for follow-up questions.")
        try click(waitFor("back-to-board-button"))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Done", "Leaving the archived conversation must not alter the archived task.")
        try attach("Completed task opens from the searchable archive with its composer")
    }

    /// The element renders green foreground pixels, as the macOS `assertContainsGreenForeground`.
    fileprivate func assertContainsGreenForeground(_ id: String) throws {
        let name = "green-foreground-\(id)"
        try attach(name, elementID: id)
        let counting = """
            import sys
            from PIL import Image
            with Image.open(sys.argv[1]) as image:
                pixels = image.convert('RGB').getdata()
                print(sum(1 for r, g, b in pixels if g > 0.35*255 and r < 0.65*255 and b < 0.65*255 and g > r*1.15 and g > b*1.05))
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", counting, artifacts.appendingPathComponent(name + ".png").path]), as: UTF8.self)
        let greenPixels = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        try assert(greenPixels > 3, "The merged-PR completion checkmark should render green foreground pixels: \(greenPixels)")
    }

    // case-contract: test_review_pr_conflicts_probe_shows_red_link | Separate Review task cards probe their linked pull requests concurrently on app focus, with refreshes limited to one per 20 seconds, with focus events during cooldown coalesced into one trailing refresh. `task pr status` reports a conflicting pull request with hasConflicts and red health beside a mergeable green one, and a mergeable pull request whose remote head is not pushed locally with its differing remote and local heads and no conflict. The board colours the conflicting pull request's number red and the mergeable one's green, with no separate conflict action on either card (Green mode fixes conflicts), and gives each PR link a hit target of at least 30×30 points. `task pr verify` is no longer a command: it fails as invalid_argument pointing at help.
    func test_review_pr_conflicts_probe_shows_red_link() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [123, 456]).merging(Self.prCheckCooldownEnvironment) { $1 }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Review PR conflict UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Review PR conflict UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review PR conflict UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(taskID)")
        let secondCreated = try unwrap(try runCLI([
            "task", "create", "--title", "Second Review PR conflict UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.secondary.path,
            "--merge-target", "\(fixture.secondary.path)=main",
        ])["result"] as? [String: Any], "the second task")
        let secondTaskID = try unwrap(secondCreated["id"] as? String, "the second task id")
        try openTask(named: "Second Review PR conflict UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Second Review PR conflict UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(secondTaskID)")
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")
        try seedTaskPullRequest(taskID: secondTaskID, number: 456, url: "https://github.com/playhouse-test/fixture/pull/456")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)

        let linkID = "task-pr-link-\(taskID)-123"
        let secondLinkID = "task-pr-link-\(secondTaskID)-456"
        func conflictActionCount() throws -> Int { try queryAll("task-resolve-pr-conflicts-*").count }
        _ = try waitFor(linkID)
        let secondLink = try waitFor(secondLinkID)
        try assert(secondLink.width >= 30, "The second task's PR link should have a comfortable horizontal hit target: \(secondLink.bounds)")
        try assert(secondLink.height >= 30, "The second task's PR link should have a comfortable vertical hit target: \(secondLink.bounds)")
        let startedDirectory = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STARTED_DIRECTORY"]))
        try waitUntil("The launch probes PR 123") { FileManager.default.fileExists(atPath: startedDirectory.appendingPathComponent("123").path) }
        try waitUntil("Both Review task probes should overlap on focus.") {
            FileManager.default.fileExists(atPath: startedDirectory.appendingPathComponent("456").path)
        }
        _ = try waitFor(linkID) { $0.value == "green" }
        func ghCallCount() -> Int { ghCallLines(ghEnvironment).count }
        // The cooldown is timed from a probe the app starts once it is idle; the launch's probes
        // can trail the throttle's own start, so wait for the calls to settle first.
        var settledCalls = ghCallCount()
        var callsSettled = false
        for _ in 0..<8 {
            Thread.sleep(forTimeInterval: Self.prCheckCooldown + 0.1)
            let calls = ghCallCount()
            callsSettled = calls == settledCalls
            guard !callsSettled else { break }
            settledCalls = calls
        }
        try assert(callsSettled, "The launch's GitHub probes should stop within the cooldown before it is timed; calls=\(settledCalls).")
        for number in [123, 456] { try? FileManager.default.removeItem(at: startedDirectory.appendingPathComponent("\(number)")) }
        try activateOtherAppThenReturn()
        try waitUntil("Returning to the app after the cooldown probes both PRs at once: calls \(ghCallLines(ghEnvironment)) after \(settledCalls)") {
            [123, 456].allSatisfy { FileManager.default.fileExists(atPath: startedDirectory.appendingPathComponent("\($0)").path) }
                && ghCallCount() == settledCalls + 2
        }
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]))
        try "123=conflicting\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let probeMarkerURL = startedDirectory.appendingPathComponent("123")
        let lastProbeStart = try unwrap(try FileManager.default.attributesOfItem(atPath: probeMarkerURL.path)[.modificationDate] as? Date)
        for number in [123, 456] { try? FileManager.default.removeItem(at: startedDirectory.appendingPathComponent("\(number)")) }
        let callsBeforeCooldownFocus = ghCallCount()
        for _ in 0..<4 {
            try activateOtherAppThenReturn()
        }
        try waitUntil(timeout: .seconds(25), "Cooldown focus events should schedule a trailing GitHub probe.") {
            FileManager.default.fileExists(atPath: probeMarkerURL.path)
        }
        let trailingProbeStart = try unwrap(try FileManager.default.attributesOfItem(atPath: probeMarkerURL.path)[.modificationDate] as? Date)
        try assert(trailingProbeStart.timeIntervalSince(lastProbeStart) >= Self.prCheckCooldown - 0.25,
                   "Cooldown focus events should not start an immediate GitHub probe: \(trailingProbeStart.timeIntervalSince(lastProbeStart))s")
        try waitUntil(timeout: .seconds(25), "Cooldown focus events should coalesce into one trailing probe after 20 seconds.") {
            ghCallCount() == callsBeforeCooldownFocus + 2
        }
        Thread.sleep(forTimeInterval: 0.5)
        try assert(ghCallCount() == callsBeforeCooldownFocus + 2, "Four focus changes should produce exactly one probe per linked PR: \(ghCallCount() - callsBeforeCooldownFocus)")
        let link = try waitFor(linkID) { $0.value == "red" }
        try assert(try waitFor(secondLinkID).value == "green", "The mergeable PR stays green.")
        try assert(try conflictActionCount() == 0, "The card offers no separate conflict action; Green mode fixes conflicts.")
        try assert(link.width >= 30, "A PR link should have a comfortable horizontal hit target: \(link.bounds)")
        try assert(link.height >= 30, "A PR link should have a comfortable vertical hit target: \(link.bounds)")
        try assert(FileManager.default.fileExists(atPath: startedDirectory.appendingPathComponent("123").path), "Focus probes PR 123")
        try assert(FileManager.default.fileExists(atPath: startedDirectory.appendingPathComponent("456").path),
                   "Focus refresh should probe separate Review cards concurrently.")
        try attach("A conflicting PR's number shows red with no conflict action (card)", elementID: "task-card-\(taskID)")
        try attach("Review cards with a conflicting red PR and a mergeable green PR")

        // A remote head not pushed locally is reported, and is not a conflict.
        let states = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "PR states")
        try assert(states.first?["hasConflicts"] as? Bool == true, "The conflicting PR reports hasConflicts: \(states)")
        try assert(states.first?["health"] as? String == "red", "The conflicting PR is red: \(states)")
        try "123=unmerged\n456=head-mismatch\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let mismatch = try unwrap((try runCLI(["task", "pr", "status", secondTaskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]])?.first, "the mismatch state")
        try assert(mismatch["headRefOid"] as? String != mismatch["localHeadOid"] as? String, "A remote head not pushed locally is reported as such.")
        try assert(mismatch["hasConflicts"] as? Bool == false, "An unpushed head is not a conflict.")
        try assert(try conflictActionCount() == 0, "No conflict action appears")
        try assertCLIError(try runCLI(["task", "pr", "verify", taskID], expectedStatus: 2), code: "invalid_argument")
    }
    // case-contract: test_review_sync_pushes_unpushed_changes_on_completion | A completed turn outcome on a task with a PR-linked repository and a configured remote commits local work, merges new remote pull request commits, and pushes the branch before the task reaches Review, so the reviewed worktree holds no local-only changes. A linked repository without a publishing remote is left untouched and still reaches Review. When the sync cannot complete, the task moves to Blocked with the sync failure message instead of resting in Review, and a later successful sync pushes the stranded commits and returns the task to Review. While a provider turn holds the task's worktree, the sync command skips it untouched and reports turn-active. A worktree switched off its task branch fails the sync with a message naming both branches and blocks the task, leaving that other branch and the remote untouched; once switched back, a remote commit whose changes the branch already holds is concluded as a merge commit and pushed, the task returns to Review, and the next sync is up-to-date instead of failing on an unfinished merge. A merge Git refuses outright, such as one with unrelated history, blocks the task with Git's own error after the generic merge failure message, and restoring the remote branch heals it back to Review. A clean merge an earlier sync left unfinished on the task branch is concluded as a merge commit and pushed. A task branch deleted on a reachable remote is reported as no-remote-branch and leaves the task in Review.
    func test_review_sync_pushes_unpushed_changes_on_completion() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [123]).merging(Self.prCheckCooldownEnvironment) { $1 }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Review sync push UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Review sync push UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review sync push UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(taskID)")
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")

        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
        let branch = try unwrap(record["branch"] as? String, "the branch")
        let remote = runDirectory.appendingPathComponent("review-sync-push-origin.git", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remote.path), "Each UI case should use a fresh owned bare remote.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        _ = try runGitOutput(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        try runGit(worktree, "push", "--set-upstream", "origin", branch)

        // A reviewer commit on the remote PR branch the local branch has not seen.
        let clone = runDirectory.appendingPathComponent("review-sync-push-clone", isDirectory: true)
        _ = try runGitOutput(runDirectory, "clone", "--branch", branch, remote.path, clone.path)
        // The container's user has no global Git identity; the reviewer's clone gets its own.
        try runGit(clone, "config", "user.name", "Playhouse Reviewer")
        try runGit(clone, "config", "user.email", "reviewer@playhouse.invalid")
        try "Remote reviewer commit.\n".write(to: clone.appendingPathComponent("remote-side.txt"), atomically: true, encoding: .utf8)
        try runGit(clone, "add", "remote-side.txt")
        try runGit(clone, "commit", "-m", "Remote PR commit")
        try runGit(clone, "push", "origin", branch)
        let reviewerHead = try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)")

        // Local uncommitted work the completed turn leaves behind.
        try "Local turn output.\n".write(to: worktree.appendingPathComponent("local-side.txt"), atomically: true, encoding: .utf8)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        try openTask(named: "Review sync push UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review sync push UI", whileTurnHeld: {
            // While the provider turn owns the worktree, the sync skips it untouched.
            let skipped = try self.runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)
            let result = try self.unwrap(skipped["result"] as? [String: Any], "the skipped sync")
            try self.assert(result["skipped"] as? String == "turn-active", "The sync skips a turn-active task: \(result)")
            try self.assert((result["records"] as? [Any])?.isEmpty == true, "A skipped sync has no records: \(result)")
        })
        try assertTaskVisible("Review sync push UI", inColumn: "Review")
        try assert(try runGitOutput(worktree, "status", "--porcelain", "--untracked-files=all") == "", "A reviewed worktree must hold no local-only changes.")
        let localHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == localHead, "The local head is pushed")
        try assert(localHead != reviewerHead, "The sync should push a merge of the reviewer commit and the local work.")
        try assert(try String(contentsOf: worktree.appendingPathComponent("remote-side.txt"), encoding: .utf8) == "Remote reviewer commit.\n", "The reviewer commit is merged")
        try assert(try runGitOutput(remote, "show", "refs/heads/\(branch):local-side.txt") == "Local turn output.", "The local work is pushed")

        // A sync the daemon cannot complete blocks the task instead of resting in Review.
        // CLI syncs below pass the gh fixture: the daemon resolves gh from each request's own PATH.
        try runGit(fixture.primary, "remote", "set-url", "origin", runDirectory.appendingPathComponent("missing-remote.git").path)
        try "Unpushable local change.\n".write(to: worktree.appendingPathComponent("local-side.txt"), atomically: true, encoding: .utf8)
        try openTask(named: "Review sync push UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review sync push UI", expectedFinalStatus: "Blocked")
        try assertTaskVisible("Review sync push UI", inColumn: "Blocked")
        let blockedMessage = try taskRecord(id: taskID)?["statusMessage"] as? String
        try assert((blockedMessage ?? "").contains("couldn't sync this task's changes with its pull request"), blockedMessage ?? "nil")

        // A later successful sync pushes the stranded commit and returns the task to Review.
        try runGit(fixture.primary, "remote", "set-url", "origin", remote.path)
        _ = try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)
        try assertTaskVisible("Review sync push UI", inColumn: "Review")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The healed task is in Review")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == runGitOutput(worktree, "rev-parse", "HEAD"), "The stranded commit is pushed")

        // A remote commit whose changes the local branch already holds, as after a squash merge.
        try runGit(clone, "pull", "--ff-only", "origin", branch)
        for repository in [clone, worktree] {
            try "Same change on both sides.\n".write(to: repository.appendingPathComponent("duplicate-side.txt"), atomically: true, encoding: .utf8)
            try runGit(repository, "add", "duplicate-side.txt")
            try runGit(repository, "commit", "-m", "Duplicate change in \(repository.lastPathComponent)")
        }
        try runGit(clone, "push", "origin", branch)
        let duplicateRemoteHead = try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)")

        // A worktree switched off its task branch is never merged into, committed to, or pushed.
        // The board's pull request read records a branch switched by hand, so the app stays
        // closed while the worktree is off its branch: this step is the sync's own check.
        terminateApp()
        try runGit(worktree, "checkout", "-b", "agent-side-branch")
        let sideHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        let switched = try runCLI(["task", "pr", "sync", taskID], expectedStatus: 1, extraEnvironment: ghEnvironment)
        let switchedMessage = ((switched["error"] as? [String: Any])?["message"] as? String) ?? ""
        try assert(switchedMessage.contains("is on branch 'agent-side-branch', not its pull request branch"), switchedMessage)
        try assert(switchedMessage.contains("'\(branch)'"), switchedMessage)
        let switchedStatusMessage = try taskRecord(id: taskID)?["statusMessage"] as? String
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Blocked", "A switched branch blocks the task")
        try assert((switchedStatusMessage ?? "").contains("agent-side-branch"), switchedStatusMessage ?? "nil")
        try assert(try runGitOutput(worktree, "rev-parse", "HEAD") == sideHead, "The side branch is untouched")
        let mergeHead = URL(fileURLWithPath: try runGitOutput(worktree, "rev-parse", "--path-format=absolute", "--git-path", "MERGE_HEAD"), relativeTo: worktree)
        try assert(!FileManager.default.fileExists(atPath: mergeHead.path), "A sync on a switched branch must not start a merge.")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == duplicateRemoteHead, "The remote is untouched")

        // Back on the task branch, the Blocked card still shows why the sync stopped, and the
        // clean merge is committed and pushed rather than left in progress.
        try runGit(worktree, "checkout", branch)
        try runGit(worktree, "branch", "-D", "agent-side-branch")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        try assertTaskVisible("Review sync push UI", inColumn: "Blocked")
        let switchedCardMessage = try waitFor("task-status-message-\(taskID)", timeout: .seconds(10))
        let switchedCardText = accessibleLabelOrValue(of: switchedCardMessage)
        try assert(switchedCardText.contains("agent-side-branch") && switchedCardText.contains("not its pull request branch"), switchedCardText)
        try attach("review-sync-blocked-on-switched-branch")
        let mergedSync = try unwrap(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "the merged sync")
        try assert((mergedSync["records"] as? [[String: Any]])?.compactMap { $0["action"] as? String } == ["merged-and-pushed"], "The sync merges and pushes: \(mergedSync)")
        try assertTaskVisible("Review sync push UI", inColumn: "Review")
        try waitUntil("The healed Review card must not keep the stale branch-switch reason.") {
            guard let message = try query("task-status-message-\(taskID)") else { return true }
            return !accessibleLabelOrValue(of: message).contains("agent-side-branch")
        }
        try attach("review-sync-healed-after-branch-restored")
        try assert(!FileManager.default.fileExists(atPath: mergeHead.path), "A merge whose result matches HEAD must still be concluded.")
        let mergedHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        try assert(try runGitOutput(worktree, "rev-list", "--parents", "-n", "1", mergedHead).split(separator: " ").count == 3, "The head is a merge commit")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == mergedHead, "The merge is pushed")
        let againSync = try unwrap(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "the next sync")
        try assert((againSync["records"] as? [[String: Any]])?.compactMap { $0["action"] as? String } == ["up-to-date"], "The next sync is up to date: \(againSync)")

        // A fatal merge failure reports Git's own error instead of only a generic message.
        let unrelated = try runGitOutput(clone, "commit-tree", "4b825dc642cb6eb9a060e54bf8d69288fbee4904", "-m", "Unrelated history")
        try runGit(clone, "push", "--force", "origin", "\(unrelated):refs/heads/\(branch)")
        let fatal = try runCLI(["task", "pr", "sync", taskID], expectedStatus: 1, extraEnvironment: ghEnvironment)
        let fatalMessage = ((fatal["error"] as? [String: Any])?["message"] as? String) ?? ""
        try assert(fatalMessage.contains("Git couldn't merge the remote task branch.") && fatalMessage.contains("unrelated histories"), fatalMessage)
        try assertTaskVisible("Review sync push UI", inColumn: "Blocked")
        try assert((try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("unrelated histories"), "The block names Git's error")
        try runGit(worktree, "push", "--force", "origin", "\(mergedHead):refs/heads/\(branch)")
        let restoredSync = try unwrap(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "the restored sync")
        try assert((restoredSync["records"] as? [[String: Any]])?.compactMap { $0["action"] as? String } == ["up-to-date"], "The restored sync is up to date: \(restoredSync)")
        try assert(restoredSync["status"] as? String == "Review", "The restored task is in Review")

        // A clean merge an earlier sync left unfinished on the task branch is concluded and pushed.
        try runGit(clone, "pull", "--ff-only", "origin", branch)
        for repository in [clone, worktree] {
            try "Already merged change.\n".write(to: repository.appendingPathComponent("leftover-side.txt"), atomically: true, encoding: .utf8)
            try runGit(repository, "add", "leftover-side.txt")
            try runGit(repository, "commit", "-m", "Leftover change in \(repository.lastPathComponent)")
        }
        try runGit(clone, "push", "origin", branch)
        try runGit(worktree, "fetch", "--quiet", "origin", branch)
        try runGit(worktree, "merge", "--no-commit", "--no-ff", "FETCH_HEAD")
        try assert(FileManager.default.fileExists(atPath: mergeHead.path), "The fixture should leave a clean merge unfinished.")
        let leftoverSync = try unwrap(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "the leftover sync")
        try assert((leftoverSync["records"] as? [[String: Any]])?.compactMap { $0["action"] as? String } == ["pushed"], "The leftover merge is pushed: \(leftoverSync)")
        try assert(leftoverSync["status"] as? String == "Review", "The task stays in Review")
        try assertTaskVisible("Review sync push UI", inColumn: "Review")
        try assert(!FileManager.default.fileExists(atPath: mergeHead.path), "The sync should conclude a merge an earlier sync left unfinished.")
        let leftoverHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        try assert(try runGitOutput(worktree, "rev-list", "--parents", "-n", "1", leftoverHead).split(separator: " ").count == 3, "The leftover head is a merge commit")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == leftoverHead, "The leftover merge is pushed")

        // A branch deleted on a reachable remote is reported as missing, not as a fetch failure.
        try runGit(remote, "update-ref", "-d", "refs/heads/\(branch)")
        let deletedSync = try unwrap(try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "the deleted sync")
        try assert((deletedSync["records"] as? [[String: Any]])?.compactMap { $0["action"] as? String } == ["no-remote-branch"], "A deleted branch is reported: \(deletedSync)")
        try assert(deletedSync["status"] as? String == "Review", "The task stays in Review")
        try assertTaskVisible("Review sync push UI", inColumn: "Review")
    }

    // case-contract: test_review_sync_resolves_conflicts_with_provider_or_blocks | When the remote pull request branch conflicts with local task commits, the review sync merges the remote branch and instructs the task's provider to resolve every conflict; if conflicts remain after the provider turn, the sync fails, the task moves to Blocked with the sync failure message, the merge stays in progress for manual resolution, and the remote branch is unchanged. A rerun with the conflicts staged commits the resolution, pushes the merged branch, and returns the task to Review. The board triggers the same sync automatically when a mergeable pull request's remote head diverges from the local head. With the Merge conflict resolution prompt changed in Settings, that provider turn says the merge stopped on conflicts, carries the changed guidance instead of the default, and ends with Playhouse's rule to stage the resolved files without committing or pushing.
    func test_review_sync_resolves_conflicts_with_provider_or_blocks() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        var ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [123]).merging(Self.prCheckCooldownEnvironment) { $1 }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Review sync conflict UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        try openTask(named: "Review sync conflict UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Review sync conflict UI")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("task-card-\(taskID)")
        terminateApp()
        try seedTaskPullRequest(taskID: taskID, number: 123, url: "https://github.com/playhouse-test/fixture/pull/123")

        let record = try unwrap((try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree"), isDirectory: true)
        let branch = try unwrap(record["branch"] as? String, "the branch")
        let remote = runDirectory.appendingPathComponent("review-sync-conflict-origin.git", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remote.path), "Each UI case should use a fresh owned bare remote.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        _ = try runGitOutput(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        try runGit(worktree, "push", "--set-upstream", "origin", branch)
        try runGit(worktree, "push", "origin", "HEAD:refs/heads/pr-123")
        ghEnvironment["PLAYHOUSE_E2E_GH_REMOTE_REPOSITORY"] = remote.path

        // The board pushes a diverged local head automatically, with no conflict action.
        try "Local unpushed change.\n".write(to: worktree.appendingPathComponent("review-sync-local.txt"), atomically: true, encoding: .utf8)
        try runGit(worktree, "add", "review-sync-local.txt")
        try runGit(worktree, "commit", "-m", "Local unpushed commit")
        let localHead = try runGitOutput(worktree, "rev-parse", "HEAD")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") != localHead, "The local head is not pushed yet")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(30), "The board should push the diverged local head automatically.") {
            (try? self.runGitOutput(remote, "rev-parse", "refs/heads/\(branch)")) == localHead
        }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The task stays in Review")
        try runGit(worktree, "push", "origin", "HEAD:refs/heads/pr-123")
        terminateApp()

        // Conflicting local and remote PR commits: the provider turn resolves nothing,
        // so the sync fails closed and the task blocks instead of resting in Review.
        let conflictPath = "review-sync-conflict.txt"
        try "base version\n".write(to: worktree.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(worktree, "add", conflictPath)
        try runGit(worktree, "commit", "-m", "Base for sync conflict")
        try runGit(worktree, "push", "origin", branch)
        try runGit(worktree, "push", "origin", "HEAD:refs/heads/pr-123")
        let clone = runDirectory.appendingPathComponent("review-sync-conflict-clone", isDirectory: true)
        _ = try runGitOutput(runDirectory, "clone", "--branch", branch, remote.path, clone.path)
        // The container's user has no global Git identity; the reviewer's clone gets its own.
        try runGit(clone, "config", "user.name", "Playhouse Reviewer")
        try runGit(clone, "config", "user.email", "reviewer@playhouse.invalid")
        try "remote version\n".write(to: clone.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(clone, "add", conflictPath)
        try runGit(clone, "commit", "-m", "Remote conflicting commit")
        try runGit(clone, "push", "origin", branch)
        try runGit(clone, "push", "origin", "HEAD:refs/heads/pr-123")
        let remoteHead = try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)")
        try "local version\n".write(to: worktree.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(worktree, "add", conflictPath)
        try runGit(worktree, "commit", "-m", "Local conflicting commit")
        let conflictGuidance = "Keep the remote version of every conflicting line and note what the local commit wanted."
        _ = try runCLI(["settings", "set-prompt", "merge-conflicts", "--text", conflictGuidance])

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        try waitUntil(timeout: .seconds(30), "An unresolvable sync conflict should move the task to Blocked.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "Blocked"
        }
        let codexExecutable = try unwrap(codexFixtureExecutable)
        let turnPrompts = ((try? String(contentsOf: URL(fileURLWithPath: codexExecutable + ".turn-starts"), encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["text"] as? String }
        let resolutionPrompt = try unwrap(turnPrompts.last { $0.contains("stopped on conflicts") }, "The sync should ask the provider to resolve the conflicts.")
        try assert(resolutionPrompt.contains(conflictGuidance), "The changed conflict prompt reaches the provider: \(resolutionPrompt)")
        try assert(!resolutionPrompt.contains("Preserve the intended changes from both sides"), resolutionPrompt)
        try assert(resolutionPrompt.hasSuffix("Stage the resolved files. Do not commit or push. Report which conflicts you resolved."), resolutionPrompt)
        try assertTaskVisible("Review sync conflict UI", inColumn: "Blocked")
        let blockedMessage = try taskRecord(id: taskID)?["statusMessage"] as? String
        try assert((blockedMessage ?? "").contains("couldn't sync this task's changes with its pull request"), blockedMessage ?? "nil")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == remoteHead, "A failed sync must leave the remote branch unchanged.")
        try assert(try runGitOutput(worktree, "diff", "--name-only", "--diff-filter=U") == conflictPath, "The merge should stay in progress for manual resolution.")

        // Staging the resolution lets the shared sync command finish the merge,
        // push the merged branch, and return the task to Review.
        try "resolved local and remote versions\n".write(to: worktree.appendingPathComponent(conflictPath), atomically: true, encoding: .utf8)
        try runGit(worktree, "add", conflictPath)
        // The daemon resolves gh from each request's own PATH, so the CLI sync passes the fixture too.
        _ = try runCLI(["task", "pr", "sync", taskID], extraEnvironment: ghEnvironment)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "The resolved task returns to Review")
        try assertTaskVisible("Review sync conflict UI", inColumn: "Review")
        try assert(try runGitOutput(remote, "rev-parse", "refs/heads/\(branch)") == runGitOutput(worktree, "rev-parse", "HEAD"), "The merged branch is pushed")
        try assert(try runGitOutput(remote, "show", "refs/heads/\(branch):\(conflictPath)") == "resolved local and remote versions", "The resolution is pushed")
    }
    // case-contract: test_task_done_preserves_dirty_worktree | Moving a reviewed task to Done removes its managed worktree and keeps its branch and target commit without committing or merging. When the worktree holds uncommitted changes the move is refused until the user confirms discarding them: declining keeps the task in Review with its files intact, and confirming removes them. A reviewed task stays in Review until it is moved; in the UI the Done drawer rests as a thin sliver beside, not over, the board columns (once a board wider than its window is scrolled to its trailing end) and just left of the board scroller, which keeps the window edge, opens only while a reviewed card is dragged, and returns to rest both after a card is dropped on Done and when a card is dropped back in place without moving the task.
    func test_task_done_preserves_dirty_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["task", "create", "--title", "Dirty done UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path])
        try openTask(named: "Dirty done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Dirty done UI")
        try click(waitFor("back-to-board-button"))
        let record = try unwrap((taskRecord(named: "Dirty done UI")?["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        let path = try unwrap(record["worktreePath"] as? String, "the worktree")
        let branch = try unwrap(record["branch"] as? String, "the branch")
        try "Edited after review\n".write(to: URL(fileURLWithPath: path).appendingPathComponent("playhouse-primary.txt"), atomically: true, encoding: .utf8)
        try "New unsaved work\n".write(to: URL(fileURLWithPath: path).appendingPathComponent("unsaved.txt"), atomically: true, encoding: .utf8)
        let targetBefore = try runGitOutput(fixture.primary, "rev-parse", "main")
        let branchHead = try runGitOutput(URL(fileURLWithPath: path), "rev-parse", "HEAD")
        _ = try taskCard(named: "Dirty done UI", timeout: .seconds(5))
        try assertDoneDrawerResting("before any drag")
        try attach("Done drawer peeks at the board edge while resting")
        try attach("Done drawer resting affordance", elementID: "task-done-drop-target")
        // Dropping a card back in its own column hits no drop target; the drawer must still close.
        let reviewColumn = try waitFor("column-review", timeout: .seconds(5))
        try drag(taskCard(named: "Dirty done UI"), to: reviewColumn, targetX: 0.5, targetY: 0.92, press: 0.5, hold: 0.5)
        try assertDoneDrawerResting("after a card is dropped back in place")
        try assert(try taskRecord(named: "Dirty done UI")?["status"] as? String == "Review", "Dropping a card in place must not move the task.")
        try attach("Done drawer closes again after a drop in place")
        // The drawer is captured while the card is held over it, before the drop.
        let card = try taskCard(named: "Dirty done UI")
        _ = try waitFor("board-columns-scroll-view")
        let window = try windowBounds()
        let drop = (window[0] + window[2] - 48, window[1] + window[3] / 2)
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(card.midX), String(card.midY), "mousedown", "1"])
        Thread.sleep(forTimeInterval: 0.5)
        for step in 1...16 {
            try command("/usr/bin/xdotool", ["mousemove", "--sync", String(card.midX + (drop.0 - card.midX) * step / 16), String(card.midY + (drop.1 - card.midY) * step / 16)])
            Thread.sleep(forTimeInterval: 0.03)
        }
        Thread.sleep(forTimeInterval: 1.5)
        try attach("Done drawer slides open while a card is dragged")
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(drop.0 + 1), String(drop.1)])
        Thread.sleep(forTimeInterval: 0.1)
        try command("/usr/bin/xdotool", ["mouseup", "1"])
        let discardButton = "name:Discard Changes and Mark Done"
        _ = try waitFor(discardButton, timeout: .seconds(10))
        try attach("Done asks before discarding uncommitted changes")
        // Declining leaves the task and its files exactly as they were.
        try click(waitFor("name:Cancel"))
        try waitForAbsence(discardButton, timeout: .seconds(5))
        try assertDoneDrawerResting("after declining to discard changes")
        try assert(try taskRecord(named: "Dirty done UI")?["status"] as? String == "Review", "Declining must leave the task in Review.")
        try assert(FileManager.default.fileExists(atPath: path), "Declining must keep the task worktree.")
        try assert(try String(contentsOf: URL(fileURLWithPath: path).appendingPathComponent("unsaved.txt"), encoding: .utf8) == "New unsaved work\n", "Declining keeps the unsaved work")
        try dragTaskToDone(taskCard(named: "Dirty done UI"))
        try click(waitFor(discardButton, timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(15), "Confirming should persist the Done status.") {
            (try? taskRecord(named: "Dirty done UI")?["status"] as? String) == "Done"
        }
        try assertDoneDrawerResting("after a card is dropped on Done")
        try attach("Done drawer closes after a drop on Done")
        try assertTaskArchived("Dirty done UI")
        try assert(!FileManager.default.fileExists(atPath: path), "Confirmed Done must remove the task worktree with its uncommitted changes.")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "main") == targetBefore, "The target is unchanged")
        try assert(try runGitOutput(fixture.primary, "rev-parse", branch) == branchHead, "The branch keeps its commit")
        try runGit(fixture.primary, "show-ref", "--verify", "--quiet", "refs/heads/\(branch)")
        try attach("Done removes the worktree and keeps the branch")
    }
    // case-contract: test_task_pr_create_reports_real_gh_failure | The CLI confirms a new repository-backed task persists in Backlog; the UI shows no PR control there, then shows the active-card PR action after the conversation completes with a minimum 30-point hit target, on its own last row below the card title and time row and on the right, with that row absent while the task sits in Backlog. The active-card PR control visibly presents its native help on hover and keeps showing the pointing-hand cursor while its tooltip is up, with the arrow over the window's title bar, while hovering the card itself shows no tooltip and the card remains an openable control; the Done archive PR action remains available with its completed-task label and visibly presents its native help on hover with the pointing-hand cursor, then waits for the task lock before a real GitHub CLI or branch publication failure without saving a PR link or changing Done status. The card's PR button shows its full PR label with its hover capsule around it, not a truncated ellipsis; the button is the built-in pull requests plugin's, which `plugin list` reports as an enabled inline task card plugin.
    func test_task_pr_create_reports_real_gh_failure() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "PR failure UI", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "the created task")
        let taskID = try unwrap(created["id"] as? String, "the task id")
        // Manual, the default, kept explicit: this case drives the manual PR path.
        try setPullRequestMode("manual", taskID: taskID)
        try assert(created["status"] as? String == "Backlog", "The new task is in Backlog")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(5))
        try assert(try query("task-create-pr-\(taskID)") == nil, "Backlog cards must not expose a PR action.")
        let createdRecord = try unwrap((created["repositoryWorktrees"] as? [[String: Any]])?.first, "the repository")
        try assert(createdRecord["mergeTarget"] as? String == "main", "The merge target is main")
        try assert((try runCLI(["task", "pr", "conflicts", taskID])["result"] as? [String: Any])?["repositories"] as? [String] == [], "No conflicts")
        try openTask(named: "PR failure UI")
        try click(waitFor("conversation-repository-badge-primary"))
        let mergeTargetValue = try waitFor("conversation-repository-merge-target-value", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: mergeTargetValue) == "main", "The repository settings show main: \(mergeTargetValue)")
        try keys("Escape")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "PR failure UI")
        try click(waitFor("back-to-board-button"))
        let createID = "task-create-pr-\(taskID)"
        _ = try waitFor(createID, timeout: .seconds(5))
        var activeCreateButton = try revealOnBoard(createID)
        try assert(activeCreateButton.width >= 30 && activeCreateButton.height >= 30, "The PR action should have a comfortable hit target: \(activeCreateButton.bounds)")
        // A button framed outside its hover capsule left "PR" too little room and drew "…";
        // "PR" inks nearly its full typographic width.
        let window = try windowBounds()
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(window[0] + window[2] / 2), String(window[1] + window[3] * 97 / 100)])
        Thread.sleep(forTimeInterval: 0.3)
        try attach("pr-button-ink", elementID: createID)
        let prLabelWidth = try renderedTextWidth("PR", size: 10, weight: "Semi-Bold")
        let prInkWidth = try inkWidth(ofCapture: "pr-button-ink")
        try assert(Double(prInkWidth) >= prLabelWidth * 0.8, "The PR button should draw its full PR label, not a truncated ellipsis: \(prInkWidth) px of ink for \(prLabelWidth) px of text.")
        try attach("Active card shows the full PR button")
        // The button is the built-in pull requests plugin's, an inline task card plugin.
        let listedPlugins = try unwrap((try runCLI(["plugin", "list"])["result"] as? [String: Any])?["plugins"] as? [[String: Any]], "the plugins")
        let pullRequestsPlugin = try unwrap(listedPlugins.first { $0["id"] as? String == "pull-requests" }, "the pull requests plugin")
        try assert(pullRequestsPlugin["placement"] as? String == "taskItem", "The plugin is a task item plugin")
        try assert(pullRequestsPlugin["presentation"] as? String == "inline", "The plugin is inline")
        try assert(pullRequestsPlugin["builtIn"] as? Bool == true, "The plugin is built in")
        try assert(pullRequestsPlugin["enabled"] as? Bool == true, "The plugin is enabled")
        // The control sits on its own last row, below the title and the time row, on the right; Backlog had no such row.
        activeCreateButton = try waitFor(createID)
        let title = try waitFor("task-title-\(taskID)")
        let timeRow = try waitFor("task-token-usage-counter-\(taskID)")
        let card = try waitFor("task-card-\(taskID)")
        try assert(activeCreateButton.top >= title.bottom, "The pull-request row should sit below the title: \(activeCreateButton.bounds) vs \(title.bounds)")
        try assert(activeCreateButton.top >= timeRow.bottom, "The pull-request row should sit below the time row: \(activeCreateButton.bounds) vs \(timeRow.bounds)")
        try assert(activeCreateButton.bottom <= card.bottom + 1, "The pull-request row should be the card's last row: \(activeCreateButton.bounds) vs \(card.bounds)")
        try assert(activeCreateButton.midX > card.midX, "The pull-request control should sit on the right.")
        try assertHoverEmphasis(for: createID)
        try assert(try waitFor(createID).label == "PR. Create a pull request for each repository linked to this task", "The PR action's label: \(try waitFor(createID).label)")
        try assertNativeHelpText(for: createID, equals: "Create a pull request for each repository linked to this task")
        try attach("Active task PR control shows its help text")
        // The hand must survive the tooltip.
        try assertPointingHandCursor(whileShowingHelpOf: createID, "The active card's PR button")
        try dismissNativeHelpText(of: createID)
        try assertNoNativeHelpText(whileHovering: "task-title-\(taskID)")
        let cardAfter = try waitFor("task-card-\(taskID)")
        try assert(cardAfter.enabled && cardAfter.width > 0, "The card should still be a clickable control without its tooltip.")
        try assert(cardAfter.name == "PR failure UI", "The card keeps its accessibility label: \(cardAfter.name)")
        try attach("Hovering a task card shows no tooltip")
        try moveTaskToDone(taskID: taskID)
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Done", "The task is Done")
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-task-\(taskID)", timeout: .seconds(10))
        let archiveCreateID = "done-archive-create-pr-\(taskID)"
        _ = try waitFor(archiveCreateID, timeout: .seconds(5))
        try assertHoverEmphasis(for: archiveCreateID)
        try assert(try waitFor(archiveCreateID).label == "PR. Create a pull request for each repository linked to this completed task", "The archive PR action's label: \(try waitFor(archiveCreateID).label)")
        try assertNativeHelpText(for: archiveCreateID, equals: "Create a pull request for each repository linked to this completed task")
        try attach("Completed task PR action shows its help text in the archive")
        try attach("Completed task PR action help text", elementID: archiveCreateID)
        try assertPointingHandCursor(whileShowingHelpOf: archiveCreateID, "The archived task's PR action")
        try dismissNativeHelpText(of: archiveCreateID)
        let operationLock = try LinuxTaskOperationLockBarrier(fixture: self, taskID: taskID)
        try click(waitFor(archiveCreateID))
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try query("alert") == nil, "The UI should wait on the task operation lock before starting the real gh lookup.")
        let waitingTask = try unwrap(taskRecord(id: taskID), "the waiting task")
        let waitingRecord = try unwrap((waitingTask["repositoryWorktrees"] as? [[String: Any]])?.first, "its repository")
        try assert(waitingTask["status"] as? String == "Done", "The task stays Done while waiting")
        try assert(waitingRecord["pullRequestNumber"] == nil && waitingRecord["pullRequestURL"] == nil, "No PR is linked while waiting")
        try operationLock.release()
        _ = try waitFor("alert", timeout: .seconds(20))
        try waitUntil(timeout: .seconds(5), "The archived task should report gh's inability to create a PR.") {
            let message = (try query("alert-message"))?.label ?? ""
            return message.contains("gh auth login") || message.contains("publish the task branch")
        }
        try dismissAlert("OK")
        let current = try unwrap(taskRecord(id: taskID), "the task")
        let record = try unwrap((current["repositoryWorktrees"] as? [[String: Any]])?.first, "its repository")
        try assert(record["pullRequestNumber"] == nil && record["pullRequestURL"] == nil, "A failed creation links no PR")
        try assert(record["mergeTarget"] as? String == "main", "The merge target stays main")
        try assert(current["status"] as? String == "Done", "The task stays Done")
    }
}

extension LinuxUIFixture {
    static let cases03: [String: LinuxUICase] = [
        "test_task_pr_create_reports_real_gh_failure": { try $0.test_task_pr_create_reports_real_gh_failure() },
        "test_task_done_preserves_dirty_worktree": { try $0.test_task_done_preserves_dirty_worktree() },
        "test_review_sync_pushes_unpushed_changes_on_completion": { try $0.test_review_sync_pushes_unpushed_changes_on_completion() },
        "test_review_sync_resolves_conflicts_with_provider_or_blocks": { try $0.test_review_sync_resolves_conflicts_with_provider_or_blocks() },
        "test_task_done_removes_worktree_and_preserves_branch": { try $0.test_task_done_removes_worktree_and_preserves_branch() },
        "test_review_pr_conflicts_probe_shows_red_link": { try $0.test_review_pr_conflicts_probe_shows_red_link() },
    ]
}
