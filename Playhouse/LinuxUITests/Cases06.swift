import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases06.swift.
extension LinuxUIFixture {
    // case-contract: test_waiting_response_task_moves_to_review_manually | A task in Waiting Response moves to Review through the CLI and on the board, both from its card's Move to Review context-menu item, which Waiting Response and Blocked cards offer, and by dragging the card onto the Review column. The move runs the same review gate as a completed outcome: local changes on a PR-linked worktree are committed before the task reaches Review. It clears the waiting status, persists across a fresh CLI/XPC read, keeps the linked pull request, returns a task already in Review unchanged, and the moved task can still complete to Done. A Backlog task is rejected and keeps its status; a task whose turn is still running while it shows Waiting Response is rejected and keeps both its status and its uncommitted changes; and when the pull request sync fails, the move reports the error, shown on the board as an alert, and leaves the task in Waiting Response; once GitHub reports the pull request merged, a retry commits local work, skips syncing the merged branch even though its remote is unreachable, and moves the task to Review. Each transition into Waiting Response plays Ping and each transition into Review plays Glass; rejected and repeated moves play no sound.
    func test_waiting_response_task_moves_to_review_manually() throws {
        let questionFixture = codexFixture(named: "codex-fixture-status-transition-ui")
        try assert(FileManager.default.isExecutableFile(atPath: questionFixture.path), "The status-transition fixture is missing")
        codexFixtureExecutable = questionFixture.path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [321]).merging(Self.prCheckCooldownEnvironment) { $1 }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)

        // A PR-linked repository task that has already been worked on.
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Manual review menu", "--prompt", Self.fixtureTaskPrompt, "--repo", fixture.primary.path,
            "--merge-target", "\(fixture.primary.path)=main",
        ])["result"] as? [String: Any], "created task")
        let menuTaskID = try unwrap(created["id"] as? String, "task ID")
        try assert(try runCLI([
            "conversation", "send", menuTaskID, "--message", "Please ask your questions.", "--mode", "plan",
            "--answer", "color=Blue", "--answer", "token=fixture-secret",
        ])["ok"] as? Bool == true, "The answered plan turn succeeds")
        try assert(try taskRecord(id: menuTaskID)?["status"] as? String == "Waiting Response", "The plan turn waits for a response")
        terminateApp()
        try seedTaskPullRequest(taskID: menuTaskID, number: 321, url: "https://github.com/playhouse-test/fixture/pull/321")
        let record = try unwrap((try taskRecord(id: menuTaskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "worktree record")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "worktree path"), isDirectory: true)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)

        try createTaskFixture(title: "Manual review backlog", roots: [fixture.alternate.path])
        let backlogTaskID = try taskID(named: "Manual review backlog")
        try assertCLIError(try runCLI(["task", "move", backlogTaskID, "Review"], expectedStatus: 2), code: "invalid_argument")
        try assert(try taskRecord(id: backlogTaskID)?["status"] as? String == "Backlog", "A rejected Backlog move keeps its status")
        try rightClick(waitFor("task-card-\(backlogTaskID)"))
        _ = try waitFor("rename-task-menu-item", timeout: .seconds(5))
        try assert(try query("move-task-to-review-menu-item") == nil, "A Backlog card offers no Move to Review.")
        try keys("Escape")
        try waitForAbsence("rename-task-menu-item")

        // A pending blocking question shows Waiting Response while its turn still runs.
        try openTask(named: "Manual review menu")
        try setPlanMode(true)
        try click(waitFor("message-composer"))
        try type("Please share your plan.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 10 s. On Linux the send and the question each re-lay out the whole
        // transcript (SwiftCrossUI's nested bottom-up updates, debug build), which measured
        // 15-22 s on the shared test host while the daemon had the question within a second.
        _ = try waitFor("ai-question-form-title", timeout: .seconds(40))
        try assert(try taskRecord(id: menuTaskID)?["status"] as? String == "Waiting Response", "A pending question shows Waiting Response")
        try "Waiting turn output.\n".write(to: worktree.appendingPathComponent("manual-review.txt"), atomically: true, encoding: .utf8)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Manual review menu", inColumn: "Waiting Response")

        let menuCard = "task-card-\(menuTaskID)"
        let soundsBeforeRejection = try statusSounds(menuTaskID).count
        try rightClick(waitFor(menuCard))
        try click(waitFor("move-task-to-review-menu-item", timeout: .seconds(5)))
        let runningMessage = try waitForAlert(title: "Couldn't move task to Review")
        try assert(runningMessage.contains("still running"), "Moving a task whose turn is still running should explain the rejection: \(runningMessage)")
        try attach("move-to-review-is-rejected-while-the-questions-turn-still-runs")
        try dismissAlert()
        try assert(try taskRecord(id: menuTaskID)?["status"] as? String == "Waiting Response", "A rejected move keeps Waiting Response")
        try assert(try statusSounds(menuTaskID).count == soundsBeforeRejection, "A rejected move plays no sound")
        try assert(try runGitOutput(worktree, "status", "--porcelain", "--untracked-files=all").contains("manual-review.txt"),
                   "A rejected move must leave the running turn's files untouched.")
        try assertTaskVisible("Manual review menu", inColumn: "Waiting Response")

        try openTask(named: "Manual review menu")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(5))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        // macOS allows 10 s; the same whole-transcript relayout as above makes it 20-35 s here.
        _ = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(45))
        // The status reads Waiting Response before the turn releases the task, so wait for the daemon.
        let threadID = try unwrap(try taskRecord(id: menuTaskID)?["codexThreadID"] as? String, "Codex thread ID")
        try waitUntil(timeout: .seconds(30), "The answered turn should finish in Waiting Response.") {
            guard let runtime = try? cli(["conversation", "runtime"]) else { return false }
            return !((runtime["activeThreadIDs"] as? [String] ?? []).contains(threadID))
                && (try? taskRecord(id: menuTaskID)?["status"] as? String) == "Waiting Response"
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))

        // A pull request sync that fails reports the error and leaves the task waiting.
        let missingRemote = dataDirectory.appendingPathComponent("manual-review-missing-origin.git", isDirectory: true)
        try runGit(fixture.primary, "remote", "add", "origin", missingRemote.path)
        try rightClick(waitFor(menuCard))
        try click(waitFor("move-task-to-review-menu-item", timeout: .seconds(5)))
        let syncMessage = try waitForAlert(title: "Couldn't move task to Review", timeout: .seconds(15))
        try assert(!syncMessage.contains("still running"), "This alert should report the sync failure, not the finished turn: \(syncMessage)")
        try assert(syncMessage.contains("origin"), "The alert should carry the git error for the unreachable PR remote: \(syncMessage)")
        try attach("a-failed-pull-request-sync-keeps-the-task-in-waiting-response")
        try dismissAlert()
        try assert(try taskRecord(id: menuTaskID)?["status"] as? String == "Waiting Response", "A failed sync keeps Waiting Response")
        try assertTaskVisible("Manual review menu", inColumn: "Waiting Response")

        // Once GitHub reports the PR merged, its gone branch is not synced and the retry reaches Review.
        try "Work after the failed move.\n".write(to: worktree.appendingPathComponent("merged-retry.txt"), atomically: true, encoding: .utf8)
        try "321=merged\n".write(toFile: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"]), atomically: true, encoding: .utf8)
        try rightClick(waitFor(menuCard))
        let moveToReview = try waitFor("move-task-to-review-menu-item", timeout: .seconds(5))
        try attach("waiting-response-card-context-menu-offers-move-to-review")
        try click(moveToReview)
        try waitUntil(timeout: .seconds(15), "Move to Review should persist the Review status.") {
            (try? taskRecord(id: menuTaskID)?["status"] as? String) == "Review"
        }
        try assertTaskVisible("Manual review menu", inColumn: "Review")
        try assert(try taskRecord(id: menuTaskID)?["statusMessage"] as? String == nil, "Review clears the waiting status")
        try assert(try runGitOutput(worktree, "status", "--porcelain", "--untracked-files=all") == "",
                   "Moving to Review should commit the PR-linked worktree's local changes like a completed turn.")
        try assert(try runGitOutput(worktree, "show", "--name-only", "--format=%s", "HEAD").contains("merged-retry.txt"),
                   "The merged retry should commit the work left after the failed move.")
        try assert(try runGitOutput(worktree, "log", "--name-only", "--format=%s", "-2").contains("manual-review.txt"),
                   "The earlier turn's output is committed too")
        try assert((try taskRecord(id: menuTaskID)?["repositoryWorktrees"] as? [[String: Any]])?.first?["pullRequestNumber"] as? Int == 321,
                   "The move keeps the linked pull request")
        try assert(try query("alert") == nil, "A merged pull request should not raise a sync alert.")
        try attach("a-merged-pull-requests-task-moves-to-review")
        try runGit(fixture.primary, "remote", "remove", "origin")

        // Drag and drop: a Waiting Response card dropped on the Review column.
        try createTaskFixture(title: "Manual review drag", roots: [fixture.secondary.path])
        let dragTaskID = try taskID(named: "Manual review drag")
        try assert(try runCLI([
            "conversation", "send", dragTaskID, "--message", "Please ask your questions.", "--mode", "plan",
            "--answer", "color=Blue", "--answer", "token=fixture-secret",
        ])["ok"] as? Bool == true, "The drag task's plan turn succeeds")
        try assert(try taskRecord(id: dragTaskID)?["status"] as? String == "Waiting Response", "The drag task waits for a response")
        try assertTaskVisible("Manual review drag", inColumn: "Waiting Response")
        try attach("waiting-response-card-before-dragging-it-to-review")
        _ = try waitFor("column-review", timeout: .seconds(5))
        // The card has just moved columns; a drag that starts mid-animation grabs empty board.
        try dragCard(dragTaskID, toColumn: "column-review")
        try waitUntil(timeout: .seconds(15), "Dropping a Waiting Response card on Review should persist the Review status.") {
            (try? taskRecord(id: dragTaskID)?["status"] as? String) == "Review"
        }
        try assertDoneDrawerResting("after a Waiting Response card is dropped on Review")
        try assertTaskVisible("Manual review drag", inColumn: "Review")
        try assertTaskVisible("Manual review menu", inColumn: "Review")
        try waitForAbsence("column-heading-waiting-response")
        try attach("both-manually-moved-tasks-rest-in-review")

        try assert((try runCLI(["task", "move", dragTaskID, "Review"])["result"] as? [String: Any])?["status"] as? String == "Review",
                   "A task already in Review is returned unchanged.")
        let sounds = try statusSounds(dragTaskID)
        try assert(sounds == ["Ping", "Ping", "Glass"],
                   "The waiting and review transitions play distinct sounds; a repeated move is silent: \(sounds)")
        try moveTaskToDone(taskID: dragTaskID)
        try assertTaskVisible("Manual review menu", inColumn: "Review")
        try assert(try taskRecord(id: backlogTaskID)?["status"] as? String == "Backlog", "The Backlog task keeps its status")
    }
    // case-contract: test_waiting_and_blocked_tasks_move_directly_to_review_and_done | A task in Waiting Response moves straight to Done, and a Blocked task moves to Review or straight to Done, through the CLI and on the board: Waiting Response and Blocked cards offer Move to Done in their context menu, Blocked cards also offer Move to Review, a Blocked card dragged onto the Review column lands in Review, and a Blocked card dragged onto the Done drawer lands in Done; a Backlog card offers neither and a Backlog task is still rejected for both moves and keeps its status. Moving a Waiting Response task to Done while its blocking question's turn still runs is rejected as still running, shown on the board in a Couldn't move task to Done alert, and keeps the task in Waiting Response with its worktree in place; once the turn finishes, Move to Done reaches Done and removes the task's clean Playhouse worktree as a move from Review does. Moving a Blocked task to Review clears its blocked reason and plays Glass; moving one to Done clears it too. Each move persists across a fresh CLI/XPC read, and a task already in Done is returned unchanged.
    func test_waiting_and_blocked_tasks_move_directly_to_review_and_done() throws {
        let questionFixture = codexFixture(named: "codex-fixture-status-transition-ui")
        try assert(FileManager.default.isExecutableFile(atPath: questionFixture.path), "The status-transition fixture is missing")
        codexFixtureExecutable = questionFixture.path
        let emptyFixture = try makeCodexFixture(emptyQuestions: true)
        try launchApp(defaultParent: fixture.parent.path)

        func blockedTask(_ title: String) throws -> String {
            let created = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.secondary.path])
            let id = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "blocked task ID")
            try assertCLIError(
                try runCLI(
                    ["conversation", "send", id, "--message", "Please ask your questions."],
                    expectedStatus: 1,
                    extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": emptyFixture.path]
                ),
                code: "operation_failed"
            )
            try assert(try taskRecord(id: id)?["status"] as? String == "Blocked", "The failed turn blocks \(title)")
            try assert(try taskRecord(id: id)?["statusMessage"] as? String != nil, "A blocked task carries the reason it is blocked.")
            return id
        }
        func menuCloseUp(_ name: String) throws {
            let items = try ["rename-task-menu-item", "move-task-to-review-menu-item", "move-task-to-done-menu-item"].compactMap { try query($0) }
            try attachRegionScreenshot(items, named: name)
        }

        // Backlog still can't skip ahead to Done or Review.
        try createTaskFixture(title: "Direct move backlog", roots: [fixture.alternate.path])
        let backlogTaskID = try taskID(named: "Direct move backlog")
        try assertCLIError(try runCLI(["task", "move", backlogTaskID, "Done"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "move", backlogTaskID, "Review"], expectedStatus: 2), code: "invalid_argument")
        try assert(try taskRecord(id: backlogTaskID)?["status"] as? String == "Backlog", "Rejected moves keep Backlog")
        try rightClick(waitFor("task-card-\(backlogTaskID)"))
        _ = try waitFor("rename-task-menu-item", timeout: .seconds(5))
        try assert(try query("move-task-to-done-menu-item") == nil, "A Backlog card offers no Move to Done.")
        try assert(try query("move-task-to-review-menu-item") == nil, "A Backlog card offers no Move to Review.")
        try keys("Escape")
        try waitForAbsence("rename-task-menu-item")

        // Waiting Response -> Done, refused while the question's turn still runs.
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Direct waiting done", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "created task")
        let waitingTaskID = try unwrap(created["id"] as? String, "waiting task ID")
        try openTask(named: "Direct waiting done")
        try setPlanMode(true)
        try click(waitFor("message-composer"))
        try type("Please share your plan.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 10 s; see test_waiting_response_task_moves_to_review_manually for the
        // whole-transcript relayout that makes the question appear later on Linux.
        _ = try waitFor("ai-question-form-title", timeout: .seconds(40))
        try assert(try taskRecord(id: waitingTaskID)?["status"] as? String == "Waiting Response", "A pending question shows Waiting Response")
        let record = try unwrap((try taskRecord(id: waitingTaskID)?["repositoryWorktrees"] as? [[String: Any]])?.first, "worktree record")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "worktree path"), isDirectory: true)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Direct waiting done", inColumn: "Waiting Response")

        let waitingCard = "task-card-\(waitingTaskID)"
        try rightClick(waitFor(waitingCard))
        let moveToDone = try waitFor("move-task-to-done-menu-item", timeout: .seconds(5))
        try assert(try query("move-task-to-review-menu-item") != nil, "A Waiting Response card still offers Move to Review.")
        try click(moveToDone)
        let doneMessage = try waitForAlert(title: "Couldn't move task to Done")
        try assert(doneMessage.contains("still running"), "Moving a task whose turn is still running to Done should explain the rejection: \(doneMessage)")
        try attach("move-to-done-is-refused-while-the-questions-turn-still-runs")
        try dismissAlert()
        try assert(try taskRecord(id: waitingTaskID)?["status"] as? String == "Waiting Response", "A refused move keeps Waiting Response")
        try assert(FileManager.default.fileExists(atPath: worktree.path), "A refused move must leave the running turn's worktree in place.")
        try assertTaskVisible("Direct waiting done", inColumn: "Waiting Response")

        try openTask(named: "Direct waiting done")
        _ = try waitFor("ai-question-form-title", timeout: .seconds(5))
        try selectQuestionOption("Blue")
        try typeIntoField("ai-question-answer-token", text: "fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        // macOS allows 10 s; the same whole-transcript relayout makes it slower here.
        _ = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(45))
        let threadID = try unwrap(try taskRecord(id: waitingTaskID)?["codexThreadID"] as? String, "Codex thread ID")
        try waitUntil(timeout: .seconds(30), "The answered turn should finish in Waiting Response.") {
            guard let runtime = try? cli(["conversation", "runtime"]) else { return false }
            return !((runtime["activeThreadIDs"] as? [String] ?? []).contains(threadID))
                && (try? taskRecord(id: waitingTaskID)?["status"] as? String) == "Waiting Response"
        }
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        // The right-click lands on the card's token badge, and the pointer stays there.
        let finishedCard = try waitFor(waitingCard)
        let badge = try waitFor("task-token-usage-counter-\(waitingTaskID)")
        try assert(finishedCard.left <= badge.left && badge.right <= finishedCard.right && finishedCard.top <= badge.top && badge.bottom <= finishedCard.bottom,
                   "The token badge should sit on the card (badge \(badge.bounds), card \(finishedCard.bounds)).")
        try rightClick(badge)
        _ = try waitFor("move-task-to-done-menu-item", timeout: .seconds(5))
        try attach("a-waiting-response-card-offers-move-to-done")
        try menuCloseUp("waiting-response-card-menu-close-up-with-move-to-done")
        // A re-render of the card while its menu is open (here a rename) keeps the badge's tooltip
        // hidden too, and past GTK's tooltip delay nothing covers the menu's items, as on macOS: the
        // app shows only its window and the menu.
        _ = try runCLI(["task", "rename", waitingTaskID, "--title", "Direct waiting done, renamed"])
        try waitUntil(timeout: .seconds(10), "The card under the open menu should re-render with its new title.") {
            try query(waitingCard)?.name == "Direct waiting done, renamed"
        }
        Thread.sleep(forTimeInterval: 1.5)
        let menuItems = try ["rename-task-menu-item", "move-task-to-review-menu-item", "move-task-to-done-menu-item"].map { try waitFor($0) }
        let main = try mainWindowID()
        let windows = try String(decoding: command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { $0 != main }.compactMap { id -> [Int]? in
                let frame = try xWindowFrame(id)
                return frame[2] > 1 && frame[3] > 1 ? frame : nil
            }
        // The menu is the one window holding all of its items; a tooltip over an item holds only part of them.
        // An item counts by its middle, as `popoverWindowBounds` finds a popup: GTK reports a popup's rows
        // a few points off where it draws them, which a menu without a shadow margin no longer absorbs.
        let menuWindow = windows.filter { window in
            menuItems.allSatisfy { $0.midX >= window[0] && $0.midX <= window[0] + window[2] && $0.midY >= window[1] && $0.midY <= window[1] + window[3] }
        }.max { $0[2] * $0[3] < $1[2] * $1[3] }
        try assert(menuWindow != nil, "The open card menu's window should be found among \(windows).")
        let overlays = windows.filter { window in
            window != menuWindow &&
                max(0, badge.left - (window[0] + window[2]), window[0] - badge.right) <= 80 &&
                max(0, badge.top - (window[1] + window[3]), window[1] - badge.bottom) <= 80
        }
        try attach("open-card-menu-keeps-the-badge-tooltip-hidden")
        try assert(overlays.isEmpty, "An open card menu should keep the badge's tooltip hidden: \(overlays) beside the menu \(menuWindow ?? []).")
        try click(menuItems[2])
        try waitUntil(timeout: .seconds(15), "Move to Done should take a Waiting Response task straight to Done.") {
            (try? taskRecord(id: waitingTaskID)?["status"] as? String) == "Done"
        }
        try assert(try taskRecord(id: waitingTaskID)?["statusMessage"] as? String == nil, "Done clears the waiting status")
        try waitUntil(timeout: .seconds(10), "Done removes the task's clean Playhouse worktree as it does from Review.") {
            !FileManager.default.fileExists(atPath: worktree.path)
        }
        try waitForAbsence(waitingCard)
        try assert(try query("alert") == nil, "Moving the finished task to Done raises no alert")

        // Blocked -> Review clears the blocked reason and plays the Review sound.
        let reviewTaskID = try blockedTask("Direct blocked review")
        try assertTaskVisible("Direct blocked review", inColumn: "Blocked")
        let blockedSoundCount = try statusSounds(reviewTaskID).count
        try rightClick(waitFor("task-card-\(reviewTaskID)"))
        let moveToReview = try waitFor("move-task-to-review-menu-item", timeout: .seconds(5))
        try assert(try query("move-task-to-done-menu-item") != nil, "A Blocked card should offer Move to Done.")
        try attach("a-blocked-card-offers-move-to-review-and-move-to-done")
        try menuCloseUp("blocked-card-menu-close-up-with-move-to-review-and-move-to-done")
        try click(moveToReview)
        try waitUntil(timeout: .seconds(15), "Move to Review should take a Blocked task to Review.") {
            (try? taskRecord(id: reviewTaskID)?["status"] as? String) == "Review"
        }
        try assert(try taskRecord(id: reviewTaskID)?["statusMessage"] as? String == nil, "Review clears the blocked reason")
        try assertTaskVisible("Direct blocked review", inColumn: "Review")
        let reviewSounds = Array(try statusSounds(reviewTaskID).dropFirst(blockedSoundCount))
        try assert(reviewSounds == ["Glass"], "Moving a Blocked task to Review plays Glass: \(reviewSounds)")

        // Blocked -> Review by dragging the card onto the Review column.
        let dragReviewTaskID = try blockedTask("Direct blocked review drag")
        try assertTaskVisible("Direct blocked review drag", inColumn: "Blocked")
        _ = try waitFor("column-review", timeout: .seconds(5))
        try dragCard(dragReviewTaskID, toColumn: "column-review")
        try waitUntil(timeout: .seconds(15), "Dropping a Blocked card on Review should persist the Review status.") {
            (try? taskRecord(id: dragReviewTaskID)?["status"] as? String) == "Review"
        }
        try assert(try taskRecord(id: dragReviewTaskID)?["statusMessage"] as? String == nil, "The drop clears the blocked reason")
        try assertDoneDrawerResting("after a Blocked card is dropped on Review")
        try assertTaskVisible("Direct blocked review drag", inColumn: "Review")

        // Blocked -> Done by dragging the card onto the Done drawer.
        let doneTaskID = try blockedTask("Direct blocked done")
        try assertTaskVisible("Direct blocked done", inColumn: "Blocked")
        _ = try waitForStableFrame("task-card-\(doneTaskID)")
        try moveTaskToDone(taskID: doneTaskID)
        try assert(try taskRecord(id: doneTaskID)?["statusMessage"] as? String == nil, "Done clears the blocked reason")
        try assertDoneDrawerResting("after a Blocked card is dropped on Done")
        try waitForAbsence("column-heading-blocked")
        try assert((try runCLI(["task", "move", doneTaskID, "Done"])["result"] as? [String: Any])?["status"] as? String == "Done",
                   "A task already in Done is returned unchanged.")
        try assertTaskVisible("Direct blocked review", inColumn: "Review")
        try attach("blocked-and-waiting-response-tasks-moved-on-directly")
        try assert(try taskRecord(id: backlogTaskID)?["status"] as? String == "Backlog", "The Backlog task keeps its status")
    }
    // case-contract: test_task_progress_reports_publish_persist_and_clear | The CLI publishes standard and custom progress only during an active task turn, persists each report across fresh CLI/XPC connections, rejects invalid reports, and clears explicitly. During an active turn the CLI accepts completed and waiting-response outcomes, rejects invalid or inactive outcomes, and persists the selected status; provider processes started from the CLI/XPC service or the app's composer inherit that app's bridge service name and store directory, and an outcome reported with exactly that inherited environment reaches the task. A successful turn without an outcome and with nothing left running receives exactly one private recovery prompt that offers only the stopping outcomes; a completed report during it moves the task to Review, a waiting-response report during it leaves the task in Waiting Response, and no report by its end marks the task Blocked with the missing-outcome reason rather than Waiting Response, since the user was never asked anything. The board shows progress details and places completed tasks in Review and waiting outcomes in Waiting Response. New threads receive hidden progress and outcome instructions at thread start, and existing threads receive them on resume; turn requests do not repeat the instructions. Those instructions require updates at phase changes, around substantial tools, and at least every 30 seconds during long work; they offer no outcome for unfinished work and tell the agent to keep awaiting a required command within the turn. They tell the agent that while the conversation has an active goal its work continues on its own after a turn ends, so it reports waiting-response only when the goal truly cannot go on without the user. They place the outcome call, still the final CLI action, before the user-visible final reply, which ends the turn so it never ends on a tool call, and they tell the agent not to repeat an answer after a no-visible-output notice. Only an explicit completed outcome reaches Review. When a final answer ends with the outcome command written as text instead of run, the final answer, fresh history, and transcript hide that command, and it counts as the turn's outcome only when it names this task. A recovery prompt Playhouse sent shows its prompt and the agent's reply in history and the visible transcript, including after later ordinary turns. Fresh history after those prompts also retains the latest ordinary-turn diff while showing their replies. Completed and waiting-response outcomes start Glass and Ping respectively when their turns settle. Reading the Goal in a fresh Codex provider loads the task's thread with its instructions and model.
    func test_task_progress_reports_publish_persist_and_clear() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Progress reports", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Progress reports")
        let executable = codexFixture(named: "codex-fixture-unique-turns-progress-hold-release")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The progress hold fixture is missing")
        codexFixtureExecutable = executable.path
        let activeMarker = URL(fileURLWithPath: executable.path + ".turn-active")
        let releaseMarker = URL(fileURLWithPath: executable.path + ".turn-release")
        try? FileManager.default.removeItem(at: activeMarker)
        try? FileManager.default.removeItem(at: releaseMarker)
        func activeTurn() -> Bool { FileManager.default.fileExists(atPath: activeMarker.path) }
        func release(_ text: String) throws { try text.write(to: releaseMarker, atomically: true, encoding: .utf8) }

        let process = try startHeldCLI(["conversation", "send", taskID, "--message", "Work on this task."], name: "progress-first")
        defer {
            if process.process.isRunning {
                try? release("Release the active turn.\n")
                process.process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
        }
        try waitUntil(timeout: .seconds(10), "The Codex fixture should hold the conversation turn open.") { activeTurn() }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The held turn is In Progress")

        let built = try runCLI(["task", "progress", "publish", taskID, "--type", "building", "--detail", "Compiling the app"])
        try assert((built["result"] as? [String: Any])?["progressLabel"] as? String == "Building", "The Building report is published")
        let reportID = "task-progress-report-\(taskID.uppercased())"
        let labelID = "task-progress-label-\(taskID.uppercased())"
        let iconID = "task-progress-icon-\(taskID.uppercased())"
        func reportShows(_ parts: String...) throws -> Bool {
            guard let report = try query(reportID) else { return false }
            let text = [report.name, report.text ?? "", report.value ?? ""].joined(separator: " ")
            return parts.allSatisfy { text.contains($0) }
        }
        try waitUntil(timeout: .seconds(10), "The board card should expose the Building label and detail.") {
            try reportShows("Building", "Compiling the app")
        }
        try waitUntil(timeout: .seconds(10), "The Building SF Symbol should be exposed as a visible, accessible image.") {
            try query(iconID)?.label == "hammer"
        }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "Publishing progress must not change lifecycle state.")
        try assert(try taskRecord(id: taskID)?["progressDetail"] as? String == "Compiling the app", "A fresh CLI/XPC connection should read the persisted report.")

        let custom = try runCLI(["task", "progress", "custom", taskID, "--label", "Checking migration", "--detail", "Reading the stored task data"])
        let customRecord = try unwrap(custom["result"] as? [String: Any], "custom report")
        try assert(customRecord["progressType"] as? String == nil, "A custom report has no standard type")
        try assert(customRecord["progressLabel"] as? String == "Checking migration", "The custom label is published")
        try waitUntil(timeout: .seconds(10), "The task card should update to a custom report with its detail and generic icon.") {
            try reportShows("Checking migration", "Reading the stored task data")
        }
        try waitUntil(timeout: .seconds(10), "The custom report should expose its generic SF Symbol as a visible, accessible image.") {
            try query(iconID)?.label == "sparkle"
        }
        try assertCLIError(try runCLI(["task", "progress", "publish", taskID, "--type", "unknown"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["task", "progress", "custom", taskID, "--label", " "], expectedStatus: 2), code: "invalid_argument")

        let cleared = try runCLI(["task", "progress", "clear", taskID])
        try assert((cleared["result"] as? [String: Any])?["progressLabel"] == nil, "Clearing removes the report")
        try relaunchApp()
        try waitForAbsence(labelID, timeout: .seconds(5))
        _ = try runCLI(["task", "progress", "publish", taskID, "--type", "testing"])
        try relaunchApp()
        let completedOutcome = try runCLI(["task", "outcome", taskID, "completed"])
        let completedOutcomeRecord = try unwrap(completedOutcome["result"] as? [String: Any], "completed outcome")
        try assert(completedOutcomeRecord["outcome"] as? String == "completed", "The completed outcome is staged")
        try assert(completedOutcomeRecord["taskStatus"] as? String == "In Progress", "Outcome should be applied only after the turn completes.")
        try release("Release the active turn.\n")
        let response = try finishHeldCLI(process, "The fixture conversation should finish successfully")
        try assert(response["ok"] as? Bool == true, "The first turn succeeds: \(response)")
        try assertTaskVisible("Progress reports", inColumn: "Review")

        let resumedProcess = try startHeldCLI(["conversation", "send", taskID, "--message", "Continue on this task."], name: "progress-resumed")
        try waitUntil(timeout: .seconds(10), "The follow-up should resume the existing fixture thread.") { activeTurn() }
        let waitingOutcome = try runCLI(["task", "outcome", taskID, "waiting-response"])
        let waitingOutcomeRecord = try unwrap(waitingOutcome["result"] as? [String: Any], "waiting outcome")
        try assert(waitingOutcomeRecord["outcome"] as? String == "waiting-response", "The waiting outcome is staged")
        try assert(waitingOutcomeRecord["taskStatus"] as? String == "In Progress", "The waiting outcome waits for the turn")
        try release("Release the resumed turn.\n")
        let resumedResponse = try finishHeldCLI(resumedProcess, "The resumed fixture conversation should finish successfully")
        try assert(resumedResponse["ok"] as? Bool == true, "The resumed turn succeeds: \(resumedResponse)")
        try assertTaskVisible("Progress reports", inColumn: "Waiting Response")
        let sounds = try statusSounds(taskID)
        try assert(sounds == ["Glass", "Ping"], "Completed and waiting outcomes play Glass and Ping: \(sounds)")

        let omittedProcess = try startHeldCLI(["conversation", "send", taskID, "--message", "A turn without an outcome."], name: "progress-omitted")
        try waitUntil(timeout: .seconds(10), "The no-outcome turn should resume the existing fixture thread.") { activeTurn() }
        for nudgeIndex in 0...Self.outcomeRecoveryPrompts {
            try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The fallback status should be deferred until the recovery prompt finishes.")
            try release("Release turn \(nudgeIndex + 1).\n")
            if nudgeIndex < Self.outcomeRecoveryPrompts {
                try waitUntil(timeout: .seconds(10), "The fixture should finish the current unreported turn.") { !activeTurn() }
                try waitUntil(timeout: .seconds(10), "Playhouse should send its one private recovery prompt.") { activeTurn() }
            }
        }
        _ = try finishHeldCLI(omittedProcess, "The no-outcome fixture conversation should finish successfully")

        let finished = try unwrap(try taskRecord(id: taskID), "finished task")
        try assert(finished["status"] as? String == "Blocked", "An unanswered recovery prompt never asked the user anything, so the task is Blocked rather than Waiting Response.")
        try assert((finished["statusMessage"] as? String)?.contains("one recovery prompt went unanswered") == true, "The Blocked reason should say the recovery prompt went unanswered.")
        try assertTaskVisible("Progress reports", inColumn: "Blocked")
        try assertCLIError(try runCLI(["task", "progress", "publish", taskID, "--type", "testing"], expectedStatus: 1), code: "invalid_transition")
        try assertCLIError(try runCLI(["task", "outcome", taskID, "completed"], expectedStatus: 1), code: "invalid_transition")
        try assert(finished["progressLabel"] == nil, "Turn completion should clear the last live report.")
        try waitForAbsence(reportID, timeout: .seconds(5))
        let reminderHistoryRecord = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
        let reminderMessages = try unwrap(reminderHistoryRecord["messages"] as? [[String: Any]], "history messages")
        try assert(reminderMessages.contains { ($0["text"] as? String)?.contains("Fixture internal reminder reply.") == true }, "Replies to the nudges Playhouse sent stay in the refreshed history.")
        let reminderDiff = try unwrap(reminderHistoryRecord["diff"] as? [String: Any], "history diff")
        try assert((reminderDiff["unifiedDiff"] as? String)?.contains("ordinary-turn-diff-after-reminders") == true, "The latest ordinary-turn diff should remain available after private reminders.")
        try openTask(named: "Progress reports")
        try waitUntil(timeout: .seconds(10), "Replies to the nudges Playhouse sent appear in the visible transcript.") {
            transcriptContains("Fixture internal reminder reply.")
        }
        let recoveredProcess = try startHeldCLI(["conversation", "send", taskID, "--message", "Report the outcome after a reminder."], name: "progress-recovered")
        try waitUntil(timeout: .seconds(10), "The reminder recovery fixture turn should become active.") { activeTurn() }
        try release("Release the initial unreported turn.\n")
        try waitUntil(timeout: .seconds(10), "The initial unreported turn should finish before the reminder.") { !activeTurn() }
        try waitUntil(timeout: .seconds(10), "Playhouse should send a private reminder after the omitted outcome.") { activeTurn() }
        let bridgeEnvironmentURL = URL(fileURLWithPath: executable.path + ".bridge-environment")
        let bridgeEnvironment = try unwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: bridgeEnvironmentURL)) as? [String: String], "bridge environment")
        let reminderOutcome = try runCLI(["task", "outcome", taskID, "completed"], extraEnvironment: bridgeEnvironment)
        try assert((reminderOutcome["result"] as? [String: Any])?["outcome"] as? String == "completed", "The reminder's completed outcome is staged")
        try release("Release the reminder after its outcome is reported.\n")
        _ = try finishHeldCLI(recoveredProcess, "The reminder recovery fixture conversation should finish successfully")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "A completed CLI outcome reported during a private reminder should be honored.")
        waitForAppToSettle()
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Progress reports", inColumn: "Review")
        try openTask(named: "Progress reports")
        try waitUntil(timeout: .seconds(10), "The nudge Playhouse sent must appear in the visible transcript.") {
            transcriptContains("ended without reporting a task outcome")
        }
        try assertAutomaticMessageBubble(taskID: taskID, containing: "ended without reporting a task outcome")
        try assert(!transcriptContains("Playhouse internal outcome nudge:"), "The marker line that identifies a nudge is not shown.")
        try attach("playhouse-status-nudge-shown-as-an-automatic-message")
        try assert(!transcriptContains("Playhouse private outcome reminder hidden"), "Private reminder prompts should not be rendered in the transcript.")
        try assert(!transcriptContains("Playhouse private outcome response hidden"), "Private reminder replies should not be rendered in the transcript.")
        // Restart the provider so the next send resumes the existing thread on a fresh
        // app-server, which must hand the thread updated task instructions.
        try restartFixtureProvider(executable)
        let waitingReminderProcess = try startHeldCLI(["conversation", "send", taskID, "--message", "Report waiting after a reminder."], name: "progress-waiting-reminder")
        try waitUntil(timeout: .seconds(10), "The waiting outcome fixture turn should become active.") { activeTurn() }
        try release("Release the initial unreported turn.\n")
        try waitUntil(timeout: .seconds(10), "The initial turn should finish before asking for its outcome.") { !activeTurn() }
        try waitUntil(timeout: .seconds(10), "Playhouse should send a reminder before reporting a waiting outcome.") { activeTurn() }
        let waitingReminderOutcome = try runCLI(["task", "outcome", taskID, "waiting-response"], extraEnvironment: bridgeEnvironment)
        try assert((waitingReminderOutcome["result"] as? [String: Any])?["outcome"] as? String == "waiting-response", "The reminder's waiting outcome is staged")
        try release("Release the reminder after its outcome is reported.\n")
        _ = try finishHeldCLI(waitingReminderProcess, "The waiting reminder fixture conversation should finish successfully")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "A waiting-response outcome reported during a private reminder should stop retries and be honored.")
        // The task is still open: those turns re-laid out its transcript, and until that ends
        // the accessibility tree can't show its back button.
        waitForAppToSettle()
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible("Progress reports", inColumn: "Waiting Response")
        let turnData = try Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))
        let turn = try unwrap(try JSONSerialization.jsonObject(with: turnData) as? [String: Any], "fixture history")
        let hiddenTurns = try unwrap(turn["turns"] as? [[String: Any]], "fixture turns")
        try assert(hiddenTurns.count == 8, "Each missing-outcome send earns exactly one recovery prompt: \(hiddenTurns.count) turns")
        let nudgeTurns = hiddenTurns.filter { ($0["userMessage"] as? String)?.contains("ended without reporting a task outcome") == true }
        try assert(nudgeTurns.count == Self.outcomeRecoveryPrompts + 2, "Each missing-outcome send should receive exactly one private recovery prompt.")
        try assert(nudgeTurns.allSatisfy { ($0["userMessage"] as? String)?.contains("task outcome") == true }, "Each nudge should explicitly direct the agent to report an outcome.")
        try assert(nudgeTurns.allSatisfy { ($0["userMessage"] as? String)?.contains("in-progress") == false && ($0["userMessage"] as? String)?.contains("blocked --reason") == true && ($0["userMessage"] as? String)?.contains("This is the only recovery prompt") == true }, "The recovery prompt offers only stopping outcomes.")
        let visibleMessages = try unwrap((try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])?["messages"] as? [[String: Any]], "history messages")
        try assert(visibleMessages.contains { ($0["role"] as? String) == "user" && ($0["text"] as? String)?.contains("ended without reporting a task outcome") == true }, "The nudge Playhouse sent must appear in conversation history.")
        let instructions = try unwrap(turn["threadStartDeveloperInstructions"] as? String, "thread start instructions")
        for expected in [
            cliPath, "task progress publish", "\(cliPath)' help --for task", "hidden from the conversation", "at least every 30 seconds",
            "starting or finishing a substantial tool call", "active suite/case and position", "CLI/XPC 3/8", "under 80 characters",
            "task outcome", "<completed|waiting-response|blocked>", "There is no outcome for unfinished work",
            "While the conversation has an active goal, work toward it continues on its own after a turn ends, so report waiting-response only when the goal truly cannot go on without the user.",
            "keep awaiting or polling that same command session in this turn", "sends one private recovery prompt", "waiting-response",
            "final CLI action", "before you write your final reply, make exactly one stopping outcome call",
            "Write your user-visible final reply after the outcome call returns", "never end a turn on a tool call",
            "previous response had no visible output but you already answered in this turn, do not repeat the answer",
        ] {
            try assert(instructions.contains(expected), "The thread instructions contain: \(expected)")
        }
        try assert(!instructions.contains("Repository context commands for this task"), "The task agent finds every other command in its audience's help.")
        try assert(!instructions.contains("in-progress"), "The instructions offer no in-progress outcome")
        try assert(turn["threadStartCount"] as? Int == 1, "The follow-up should reuse the thread created with progress instructions.")
        // The window and the CLI sends each run their own app-server, and each new one
        // resumes the thread, so the count depends on that topology; history reads don't.
        try assert((turn["threadResumeCount"] as? Int ?? 0) >= 1, "The restarted provider resumes the thread.")
        let requestedMethods = try String(contentsOfFile: executable.path + ".methods", encoding: .utf8).split(separator: "\n").map(String.init)
        try assert(requestedMethods.contains("turn/start"), "The method log saw this case's turns.")
        for method in ["thread/read", "thread/turns/list", "thread/items/list"] {
            try assert(!requestedMethods.contains(method), "History is read from Playhouse's store, never from Codex's thread: \(method)")
        }
        let turns = try unwrap(turn["turns"] as? [[String: Any]], "fixture turns")
        try assert(turns.count == 8, "Eight turns reached the fixture")
        try assert(turns.allSatisfy { $0["developerInstructions"] == nil || $0["developerInstructions"] is NSNull }, "Thread-scoped task instructions should not be repeated in turn requests.")
        let resumeInstructions = try unwrap(turn["threadResumeDeveloperInstructions"] as? [Any], "resume instructions")
        try assert(!resumeInstructions.isEmpty, "Resumed task threads should receive updated task instructions.")
        try assert(resumeInstructions.allSatisfy { ($0 as? String)?.contains("task outcome") == true }, "Each resume carries the outcome instructions")
        // In a fresh provider, reading the Goal is what loads the thread; it gets the instructions and model too.
        _ = try runCLI(["conversation", "model", taskID, "set", "gpt-6-sol"])
        try restartFixtureProvider(executable)
        _ = try runCLI(["conversation", "goal", taskID, "get"])
        let goalData = try Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))
        let goalHistory = try unwrap(try JSONSerialization.jsonObject(with: goalData) as? [String: Any], "fixture history after the Goal read")
        let goalResumes = try unwrap(goalHistory["threadResumeDeveloperInstructions"] as? [Any], "resume instructions after the Goal read")
        try assert((goalHistory["threadResumeModels"] as? [Any])?.last as? String == "gpt-6-sol", "A thread a Goal call loads runs the task's model.")
        try assert(goalResumes.count > resumeInstructions.count, "Reading the Goal after a provider restart loads the thread.")
        try assert(goalResumes.allSatisfy { ($0 as? String)?.contains("task outcome") == true }, "A thread a Goal call loads receives the task's instructions.")

        // The bridge daemon starts every provider, including the one a composer turn
        // uses, and must hand it this app's bridge service and store for in-turn outcomes.
        try relaunchApp()
        try openTask(named: "Progress reports")
        waitForAppToSettle()
        try click(waitFor("message-composer", timeout: .seconds(15)) { $0.enabled })
        try type("Finish this task from the app.")
        try click(waitFor("send-message-button") { $0.enabled })
        // macOS allows 15 s; here the send waits behind the transcript's relayout (see
        // test_waiting_response_task_moves_to_review_manually).
        try waitUntil(timeout: .seconds(40), "The composer turn should hold the fixture turn open.") { activeTurn() }
        let composerBridgeEnvironment = try unwrap(
            try JSONSerialization.jsonObject(with: Data(contentsOf: bridgeEnvironmentURL)) as? [String: String],
            "The provider process should receive the bridge service name and store directory.")
        try assert(composerBridgeEnvironment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] == bridgeServiceName,
                   "The provider inherits the app's bridge service: \(composerBridgeEnvironment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] ?? "nil")")
        try assert(URL(fileURLWithPath: try unwrap(composerBridgeEnvironment["PLAYHOUSE_DATA_DIRECTORY"], "provider data directory")).resolvingSymlinksInPath().path
                   == dataDirectory.resolvingSymlinksInPath().path, "The provider inherits the app's store directory")
        let appOutcome = try runCLI(["task", "outcome", taskID, "completed"], extraEnvironment: composerBridgeEnvironment)
        try assert((appOutcome["result"] as? [String: Any])?["outcome"] as? String == "completed", "The composer turn's outcome is staged")
        try release("Release the composer turn.\n")
        try waitUntil(timeout: .seconds(15), "An outcome reported with the provider's inherited environment should move the app-started turn to Review.") {
            (try? taskRecord(id: taskID)?["status"] as? String) == "Review"
        }
        waitForAppToSettle()
        try openTask(named: "Progress reports")
        // The reopened window starts at the newest question, so earlier nudges sit above it: check the history that feeds it.
        let laterNudgeHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
        try assert((laterNudgeHistory["messages"] as? [[String: Any]] ?? []).contains {
            ($0["role"] as? String) == "user" && (($0["text"] as? String) ?? "").contains("ended without reporting a task outcome")
        }, "A later composer history refresh must keep earlier nudges shown.")
        try assert(!transcriptContains("Playhouse private outcome reminder hidden"), "Earlier private reminders should stay absent after a normal composer turn.")
        try assert(!transcriptContains("Playhouse private outcome response hidden"), "Earlier private reminder replies should stay absent after a normal composer turn.")

        // A model can write its outcome command as answer text instead of running
        // it. The echo is hidden, and it counts only when it names this task.
        // Scoped to message containers: a reply's paragraphs are labelled groups too.
        for (turnIndex, (echoedTaskID, expectedColumn)) in [(UUID().uuidString, "Blocked"), (taskID, "Review")].enumerated() {
            let beforeTurnHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
            let previousAnswerIDs = Set((beforeTurnHistory["messages"] as? [[String: Any]] ?? []).compactMap { message -> String? in
                guard message["role"] as? String == "assistant",
                      message["text"] as? String == "Fixture answer with an echoed outcome."
                else { return nil }
                return message["id"] as? String
            })
            try click(waitFor("message-composer", timeout: .seconds(15)) { $0.enabled })
            try type("Echo the outcome command for \(echoedTaskID).")
            try click(waitFor("send-message-button") { $0.enabled })
            // macOS allows 15 s; the send waits behind the transcript's relayout here.
            try waitUntil(timeout: .seconds(40), "The echoed-outcome turn should hold the fixture turn open.") { activeTurn() }
            let heldTurns = turnIndex == 0 ? Self.outcomeRecoveryPrompts + 1 : 1
            for heldTurnIndex in 0..<heldTurns {
                try release("Release echoed turn \(heldTurnIndex + 1).\n")
                if heldTurnIndex < heldTurns - 1 {
                    try waitUntil(timeout: .seconds(10), "The current echoed turn should finish before a private nudge.") { !activeTurn() }
                    try waitUntil(timeout: .seconds(10), "Playhouse should send a private nudge for an unreported echoed outcome.") { activeTurn() }
                }
            }
            try waitUntil(timeout: .seconds(15), "An echoed outcome for \(echoedTaskID) should leave the task in \(expectedColumn).") {
                (try? taskRecord(id: taskID)?["status"] as? String) == expectedColumn
            }
            waitForAppToSettle()
            let turnHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
            let turnMessages = try unwrap(turnHistory["messages"] as? [[String: Any]], "history messages")
            let visibleAnswer = try unwrap(turnMessages.last {
                $0["role"] as? String == "assistant"
                    && $0["text"] as? String == "Fixture answer with an echoed outcome."
                    && !previousAnswerIDs.contains($0["id"] as? String ?? "")
            }, "This turn should add its own saved answer without the echoed command.")
            // macOS allows 10 s; a finished turn re-lays out the whole transcript here (see
            // test_waiting_response_task_moves_to_review_manually).
            let answerBubble = try waitFor("assistant-message-\(try unwrap(visibleAnswer["id"] as? String, "answer ID"))", timeout: .seconds(40))
            try assert((answerBubble.text ?? answerBubble.name).contains("Fixture answer with an echoed outcome."), "The transcript shows this turn's own answer: \(answerBubble)")
            try assert(try queryAll("assistant-message-*", containing: "task outcome").isEmpty, "The transcript must not show the echoed outcome command.")
        }
        try relaunchApp()
        try assertTaskVisible("Progress reports", inColumn: "Review")
    }
    // case-contract: test_task_stopping_outcomes_and_single_recovery_prompt | A turn has three stopping outcomes and none for unfinished work. A blocked report needs a reason and settles the task in Blocked with that reason; a blocked report without one, or with one longer than 500 characters, is rejected, as is a reason on any other outcome; a completed report is rejected while any todo is pending or in progress, with an error that lists each open todo by number and title and says to complete or cancel them, and is accepted once every todo is completed or cancelled or when the task has none, while waiting-response and blocked reports are accepted with open todos, and each accepted report returns the task's todos; a legacy in-progress report is answered with guidance, records nothing, withdraws an outcome staged earlier in the turn, and leaves the task In Progress. A turn that ends with no stopping outcome and nothing running gets exactly one private recovery prompt, during which the task stays In Progress; a completed report in that turn settles the task in Review, and a recovery turn that also ends unsettled leaves the task Blocked with a missing-outcome reason and no further prompts. The recovery prompt and its reply appear in the conversation history as a Playhouse-sent message and its reply. The user taking the work back ends Playhouse's private driving: stopping the recovery turn keeps the Stop's Waiting Response with no failure reason, and a queued follow-up runs next instead of a recovery prompt.
    func test_task_stopping_outcomes_and_single_recovery_prompt() throws {
        let recoveryMarker = "ended without reporting a task outcome"
        func fixtureExecutable(_ name: String) throws -> URL {
            let executable = codexFixture(named: name)
            try assert(FileManager.default.isExecutableFile(atPath: executable.path), "\(name) should be installed.")
            return executable
        }
        func fixtureTurns(_ executable: URL) throws -> [[String: Any]] {
            let history = try unwrap(
                try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))) as? [String: Any],
                "fixture history")
            return try unwrap(history["turns"] as? [[String: Any]], "fixture turns")
        }
        func recoveryTurns(_ executable: URL) throws -> [[String: Any]] {
            try fixtureTurns(executable).filter { ($0["userMessage"] as? String)?.contains(recoveryMarker) == true }
        }
        func exists(_ marker: URL) -> Bool { FileManager.default.fileExists(atPath: marker.path) }
        func release(_ marker: URL, _ text: String) { try? (text + "\n").write(to: marker, atomically: true, encoding: .utf8) }
        /// The macOS `startProgressFixtureTurn`: a held CLI turn on `executable`.
        func startProgressFixtureTurn(taskID: String, executable: URL) throws -> (held: HeldCLI, activeMarker: URL, releaseMarker: URL) {
            let activeMarker = URL(fileURLWithPath: executable.path + ".turn-active")
            let releaseMarker = URL(fileURLWithPath: executable.path + ".turn-release")
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
            let held = try startHeldCLI(["conversation", "send", taskID, "--message", "Work on this task."], name: executable.lastPathComponent)
            return (held, activeMarker, releaseMarker)
        }
        func blockedCardMessage(_ id: String, contains text: String) throws {
            try waitUntil(timeout: .seconds(10), "The Blocked card should show: \(text)") {
                accessibleLabelOrValue(of: try query("task-status-message-\(id)")).contains(text)
            }
        }

        let executable = try fixtureExecutable("codex-fixture-outcome-recovery-hold-release")
        // The app reads each opened conversation through this fixture.
        codexFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Recovers once", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Recovers once")
        let turn = try startProgressFixtureTurn(taskID: taskID, executable: executable)
        defer {
            if turn.held.process.isRunning {
                release(turn.releaseMarker, "Release the turn.")
                turn.held.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(15), "The fixture should hold the first turn open.") { exists(turn.activeMarker) }
        // A legacy in-progress report withdraws an outcome staged earlier in the turn: the
        // recovery prompt below is only sent because nothing is left staged.
        let untracked = try unwrap(try runCLI(["task", "outcome", taskID, "completed"])["result"] as? [String: Any], "untracked outcome")
        try assert(untracked["recorded"] as? Bool == true, "A task with no todos can report completed.")
        try assert((untracked["todos"] as? [[String: Any]])?.isEmpty == true, "The report returns no todos")
        _ = try runCLI(["task", "todo", "add", taskID, "--title", "Write the fix", "--title", "Run the checks", "--title", "Update the docs"])
        func todoCount() -> String? { ((try? query("conversation-todos")) ?? nil)?.value }
        try openTask(named: "Recovers once")
        try waitUntil(timeout: .seconds(15), "The task's open todos float beside the conversation.") { todoCount() == "0/3" }
        let staged = try unwrap(try runCLI(["task", "outcome", taskID, "waiting-response"])["result"] as? [String: Any], "staged outcome")
        try assert(staged["recorded"] as? Bool == true, "Open todos don't hold back a waiting-response outcome.")
        try assert((staged["todos"] as? [[String: Any]])?.compactMap { $0["status"] as? String } == ["pending", "pending", "pending"], "A report returns the task's todos.")
        let unfinished = try unwrap(try runCLI(["task", "outcome", taskID, "completed"], expectedStatus: 2)["error"] as? [String: Any], "unfinished outcome")
        try assert(unfinished["code"] as? String == "invalid_argument", "Open todos reject a completed outcome")
        try assert((unfinished["message"] as? String)?.contains("3 todos are still open: #1 Write the fix, #2 Run the checks, #3 Update the docs.") == true, "The error lists the open todos: \(unfinished)")
        try assert((unfinished["message"] as? String)?.contains("Complete each one that is done, cancel each one that no longer applies") == true, "The error says how to resolve them")
        try attach("Open todos beside the conversation hold back a completed outcome", elementID: "conversation-todos")
        let legacy = try unwrap(try runCLI(["task", "outcome", taskID, "in-progress"])["result"] as? [String: Any], "legacy outcome")
        try assert(legacy["recorded"] as? Bool == false, "in-progress is no longer an outcome, so nothing is staged for it.")
        try assert(legacy["taskStatus"] as? String == "In Progress", "The legacy report leaves the task In Progress")
        try assert((legacy["message"] as? String)?.contains("no longer a turn outcome") == true, "The legacy report gets guidance: \(legacy)")
        try assert((legacy["message"] as? String)?.contains("blocked --reason") == true, "The guidance names blocked --reason")
        let unexplained = try runCLI(["task", "outcome", taskID, "blocked"], expectedStatus: 2)
        try assert(((unexplained["error"] as? [String: Any])?["message"] as? String)?.contains("--reason") == true, "A blocked report needs a reason")
        let overlong = try runCLI(["task", "outcome", taskID, "blocked", "--reason", String(repeating: "x", count: 501)], expectedStatus: 2)
        try assert(((overlong["error"] as? [String: Any])?["message"] as? String)?.contains("1 to 500 characters") == true, "An overlong reason is rejected")
        let misplaced = try runCLI(["task", "outcome", taskID, "completed", "--reason", "Not a blocker."], expectedStatus: 2)
        try assert(((misplaced["error"] as? [String: Any])?["message"] as? String)?.contains("Only a blocked outcome takes --reason") == true, "Only blocked takes a reason")
        release(turn.releaseMarker, "Release the unsettled turn.")
        try waitUntil(timeout: .seconds(15), "The first turn should end without a stopping outcome.") { !exists(turn.activeMarker) }
        try waitUntil(timeout: .seconds(15), "Playhouse should send one recovery prompt for a turn that ended unsettled.") { exists(turn.activeMarker) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The task stays In Progress while the recovery turn is running.")
        try assertTaskVisible("Recovers once", inColumn: "In Progress")
        try attach("task-stays-in-progress-while-its-recovery-turn-runs")
        try openTask(named: "Recovers once")
        _ = try runCLI(["task", "todo", "complete", taskID, "1"])
        _ = try runCLI(["task", "todo", "start", taskID, "2"])
        _ = try runCLI(["task", "todo", "cancel", taskID, "3"])
        let inProgress = try unwrap(try runCLI(["task", "outcome", taskID, "completed"], expectedStatus: 2)["error"] as? [String: Any], "in-progress outcome")
        try assert((inProgress["message"] as? String)?.contains("1 todo is still open: #2 Run the checks.") == true,
                   "An in-progress todo is still open; completed and cancelled ones are not.")
        _ = try runCLI(["task", "todo", "complete", taskID, "2"])
        try waitUntil(timeout: .seconds(15), "Every todo shows as done.") { todoCount() == "3/3" }
        try attach("Completed outcome accepted once every todo is done", elementID: "conversation-todos")
        let completed = try unwrap(try runCLI(["task", "outcome", taskID, "completed"])["result"] as? [String: Any], "completed outcome")
        try assert(completed["outcome"] as? String == "completed", "The completed outcome is reported")
        try assert(completed["recorded"] as? Bool == true, "Completed succeeds once every todo is completed or cancelled.")
        try assert((completed["todos"] as? [[String: Any]])?.compactMap { $0["status"] as? String } == ["completed", "completed", "cancelled"], "The report returns the done todos")
        try assert(completed["taskStatus"] as? String == "In Progress", "The outcome is staged until the turn completes.")
        release(turn.releaseMarker, "Release the recovery turn.")
        _ = try finishHeldCLI(turn.held, "The recovery conversation should finish successfully.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Review", "A completed report during the recovery turn settles the task in Review.")
        try assertTaskVisible("Recovers once", inColumn: "Review")
        try assert(try recoveryTurns(executable).count == 1, "An unsettled turn earns exactly one recovery prompt.")
        try assert((try recoveryTurns(executable)[0]["userMessage"] as? String)?.contains("This is the only recovery prompt") == true, "The prompt says it is the only one")

        try createTaskFixture(title: "Blocked with a reason", roots: [fixture.primary.path])
        let blockedID = try self.taskID(named: "Blocked with a reason")
        let blockedExecutable = try fixtureExecutable("codex-fixture-outcome-blocked-hold-release")
        codexFixtureExecutable = blockedExecutable.path
        let blocked = try startProgressFixtureTurn(taskID: blockedID, executable: blockedExecutable)
        defer {
            if blocked.held.process.isRunning {
                release(blocked.releaseMarker, "Release the blocked turn.")
                blocked.held.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(15), "The blocked fixture should hold its turn open.") { exists(blocked.activeMarker) }
        _ = try runCLI(["task", "todo", "add", blockedID, "--title", "Sign the build"])
        let reported = try unwrap(
            try runCLI(["task", "outcome", blockedID, "blocked", "--reason", "The signing certificate expired."])["result"] as? [String: Any], "blocked outcome")
        try assert(reported["recorded"] as? Bool == true, "Open todos don't hold back a blocked outcome.")
        try assert(reported["outcome"] as? String == "blocked", "The blocked outcome is reported")
        try assert(reported["taskStatus"] as? String == "In Progress", "A blocked outcome is staged until the turn completes.")
        release(blocked.releaseMarker, "Release the blocked turn.")
        _ = try finishHeldCLI(blocked.held, "The blocked conversation should finish successfully.")
        let blockedRecord = try unwrap(try taskRecord(id: blockedID), "blocked task")
        try assert(blockedRecord["status"] as? String == "Blocked", "The blocked outcome settles in Blocked")
        try assert(blockedRecord["statusMessage"] as? String == "The signing certificate expired.", "The reason is the status message")
        try assert(try recoveryTurns(blockedExecutable).count == 0, "A reported stopping outcome needs no recovery prompt.")
        try assertTaskVisible("Blocked with a reason", inColumn: "Blocked")
        try blockedCardMessage(blockedID, contains: "The signing certificate expired.")
        try attach("blocked-card-shows-the-reason-the-agent-reported")

        try createTaskFixture(title: "Never settles", roots: [fixture.primary.path])
        let unansweredID = try self.taskID(named: "Never settles")
        let unansweredExecutable = try fixtureExecutable("codex-fixture-outcome-unanswered-hold-release")
        codexFixtureExecutable = unansweredExecutable.path
        let unanswered = try startProgressFixtureTurn(taskID: unansweredID, executable: unansweredExecutable)
        defer {
            if unanswered.held.process.isRunning {
                release(unanswered.releaseMarker, "Release the recovery turn.")
                unanswered.held.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(15), "The unanswered fixture should hold its first turn open.") { exists(unanswered.activeMarker) }
        release(unanswered.releaseMarker, "Release the unsettled turn.")
        try waitUntil(timeout: .seconds(15), "The first turn should end without a stopping outcome.") { !exists(unanswered.activeMarker) }
        try waitUntil(timeout: .seconds(15), "Playhouse should send its one recovery prompt.") { exists(unanswered.activeMarker) }
        try assert(try taskRecord(id: unansweredID)?["status"] as? String == "In Progress", "A recovery turn that is running keeps the task In Progress.")
        release(unanswered.releaseMarker, "Release the recovery turn.")
        _ = try finishHeldCLI(unanswered.held, "The unanswered recovery conversation should finish successfully.")
        let unansweredRecord = try unwrap(try taskRecord(id: unansweredID), "unanswered task")
        try assert(unansweredRecord["status"] as? String == "Blocked", "An unanswered recovery prompt is Blocked, not Waiting Response.")
        try assert((unansweredRecord["statusMessage"] as? String)?.contains("one recovery prompt went unanswered") == true, "The reason names the unanswered prompt")
        try assert(try recoveryTurns(unansweredExecutable).count == 1, "Playhouse sends no second recovery prompt.")
        try assertTaskVisible("Never settles", inColumn: "Blocked")
        try blockedCardMessage(unansweredID, contains: "one recovery prompt went unanswered")
        try attach("blocked-card-explains-the-missing-stopping-outcome")

        // Stopping the recovery turn is the user taking the work back.
        try createTaskFixture(title: "Stopped mid recovery", roots: [fixture.primary.path])
        let stopID = try self.taskID(named: "Stopped mid recovery")
        let stopExecutable = try fixtureExecutable("codex-fixture-outcome-stop-hold-release")
        codexFixtureExecutable = stopExecutable.path
        let stopped = try startProgressFixtureTurn(taskID: stopID, executable: stopExecutable)
        defer {
            if stopped.held.process.isRunning {
                release(stopped.releaseMarker, "Release the stopped recovery turn.")
                stopped.held.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(15), "The stop fixture should hold its first turn open.") { exists(stopped.activeMarker) }
        release(stopped.releaseMarker, "Release the unsettled turn.")
        try waitUntil(timeout: .seconds(15), "The first turn should end without a stopping outcome.") { !exists(stopped.activeMarker) }
        try waitUntil(timeout: .seconds(15), "Playhouse should send its recovery prompt before the Stop.") { exists(stopped.activeMarker) }
        // Stop persists the paused state before the provider answers, and the
        // held fixture turn only replies once released, so the Stop has to run
        // alongside the release rather than before it.
        let stopper = try startCLIProcess(["conversation", "stop", stopID])
        try waitUntil(timeout: .seconds(20), "Stop should persist the paused state before the provider acknowledges it.") {
            (try? taskRecord(id: stopID)?["status"] as? String) == "Waiting Response"
        }
        release(stopped.releaseMarker, "Release the stopped recovery turn.")
        _ = try finishCLIProcess(stopper)
        stopped.held.process.waitUntilExit()
        try waitUntil(timeout: .seconds(30), "A Stop during the recovery turn keeps the user's paused state.") {
            (try? taskRecord(id: stopID)?["status"] as? String) == "Waiting Response"
        }
        try assert(try taskRecord(id: stopID)?["statusMessage"] as? String == nil, "A user-requested Stop must not be reported as a Playhouse failure.")
        try assertTaskVisible("Stopped mid recovery", inColumn: "Waiting Response")
        try assert(try recoveryTurns(stopExecutable).count == 1, "Playhouse must not restart the work once the user stops it.")

        // A queued follow-up is the other way the user takes over.
        try createTaskFixture(title: "Queued over recovery", roots: [fixture.primary.path])
        let queuedID = try self.taskID(named: "Queued over recovery")
        let queuedExecutable = try fixtureExecutable("codex-fixture-outcome-queue-hold-release")
        codexFixtureExecutable = queuedExecutable.path
        let queued = try startProgressFixtureTurn(taskID: queuedID, executable: queuedExecutable)
        defer {
            if queued.held.process.isRunning {
                release(queued.releaseMarker, "Release the next turn.")
                queued.held.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(15), "The queue fixture should hold its first turn open.") { exists(queued.activeMarker) }
        _ = try runCLI(["conversation", "queue", queuedID, "--message", "Follow-up from the user."])
        try waitUntil(timeout: .seconds(60), "The queued follow-up should run instead of a recovery prompt.") {
            release(queued.releaseMarker, "Release the next turn.")
            return !queued.held.process.isRunning
        }
        queued.held.process.waitUntilExit()
        let queuedTurns = try fixtureTurns(queuedExecutable)
        try assert(queuedTurns.count >= 2, "The queued follow-up reached the provider: \(queuedTurns.count) turns")
        try assert((queuedTurns[1]["userMessage"] as? String)?.contains("Follow-up from the user.") == true,
                   "A queued follow-up must be the next turn the provider receives, ahead of any recovery prompt.")

        // The recovery prompt and its reply stay visible in the conversation they ran in.
        codexFixtureExecutable = unansweredExecutable.path
        try relaunchApp()
        try assertTaskVisible("Never settles", inColumn: "Blocked")
        try openTask(named: "Never settles")
        try waitUntil(timeout: .seconds(10), "The recovery prompt Playhouse sent must appear in the visible transcript.") {
            transcriptContains(recoveryMarker)
        }
        try assertAutomaticMessageBubble(taskID: unansweredID, containing: recoveryMarker)
        try assert(transcriptContains("Fixture internal reminder reply."), "The reply to the recovery prompt must appear in the visible transcript.")
        try attach("recovery-prompt-shown-as-an-automatic-message")
        for hidden in ["Playhouse private outcome reminder hidden", "Playhouse private outcome response hidden"] {
            try assert(!transcriptContains(hidden), "No placeholder replaces the recovery prompt or its reply.")
        }
    }
    // case-contract: test_codex_background_command_holds_task_in_progress_until_its_result | A Codex turn that ends without a stopping outcome while a required command it started is still running keeps the task In Progress, with no private prompt, for as long as the command runs, across many more reconciliations of the provider's background terminals than the old five-continuation allowance. When the command ends, Playhouse delivers its real exit status and output to Codex in exactly one private results turn, and the outcome Codex reports there settles the task: Review after a passing command; after a failing command either In Progress again while the agent's rerun is running and Review once the rerun passes, or Blocked with the agent's reason. A command that disappears without a result is reported to the agent as unknown, never as successful. A command still running when Playhouse's wait ceiling passes is reported as still running in the one results turn, is neither terminated nor waited for again, and a turn that ends unsettled after it leaves the task Blocked with the missing-outcome reason. The runtime reports the background wait active and interruptible, so the conversation exposes Stop and asks for confirmation. Declining leaves the command running. Confirming terminates the command, leaves the task in Waiting Response with no failure reason, and starts no further turn. A turn that reports completed while leaving a command running, as with a dev server, settles in Review at once with no wait, no termination, and no results turn.
    func test_codex_background_command_holds_task_in_progress_until_its_result() throws {
        let resultsMarker = "background work results"
        func fixtureExecutable(_ name: String) throws -> URL {
            let executable = codexFixture(named: name)
            try assert(FileManager.default.isExecutableFile(atPath: executable.path), "\(name) should be installed.")
            for suffix in [".background-state", ".background-release", ".history"] {
                try? FileManager.default.removeItem(atPath: executable.path + suffix)
            }
            return executable
        }
        func backgroundState(_ executable: URL) -> [String: Any] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable.path + ".background-state")),
                  let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ["running": [String: Any](), "started": 0, "listCalls": 0, "terminated": [String]()]
            }
            return state
        }
        func running(_ state: [String: Any]) -> Int { (state["running"] as? [String: Any])?.count ?? 0 }
        func count(_ state: [String: Any], _ key: String) -> Int { state[key] as? Int ?? 0 }
        func terminated(_ state: [String: Any]) -> [String] { (state["terminated"] as? [String]) ?? [] }
        func releaseCommand(_ executable: URL, _ result: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: result)
                .write(to: URL(fileURLWithPath: executable.path + ".background-release"), options: .atomic)
        }
        func fixtureTurns(_ executable: URL) throws -> [String] {
            let history = try unwrap(
                try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))) as? [String: Any],
                "fixture history")
            return try unwrap(history["turns"] as? [[String: Any]], "fixture turns").map { $0["userMessage"] as? String ?? "" }
        }
        func startTurn(_ taskID: String, _ executable: URL, _ extraEnvironment: [String: String] = [:]) throws -> RunningCLIProcess {
            codexFixtureExecutable = executable.path
            return try startCLIProcess(
                ["conversation", "send", taskID, "--message", "Run the required UI test."],
                extraEnvironment: [
                    "PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path,
                    "PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS": "0.2"
                ].merging(extraEnvironment) { _, new in new }
            )
        }
        func status(_ taskID: String) throws -> String? { try taskRecord(id: taskID)?["status"] as? String }
        func cardMessage(_ id: String, contains text: String, _ message: String) throws {
            try waitUntil(timeout: .seconds(10), message) {
                accessibleLabelOrValue(of: try query("task-status-message-\(id)")).contains(text)
            }
        }

        let passingExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-pass")
        codexFixtureExecutable = passingExecutable.path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Waits for the UI test", roots: [fixture.primary.path])
        let passingID = try taskID(named: "Waits for the UI test")
        let passing = try startTurn(passingID, passingExecutable)
        defer {
            if passing.process.isRunning {
                try? releaseCommand(passingExecutable, ["exitCode": 0, "output": ""])
                passing.process.waitUntilExit()
            }
        }
        // Far more reconciliations than the five continuation turns that used to end in Blocked.
        try waitUntil(timeout: .seconds(30), "Playhouse should keep reconciling the running command through the app-server.") {
            running(backgroundState(passingExecutable)) == 1 && count(backgroundState(passingExecutable), "listCalls") >= 12
        }
        try assert(try status(passingID) == "In Progress", "A required command still running keeps the task In Progress.")
        try assert(passing.process.isRunning, "The send stays open while the command it waits for runs.")
        try assert(try fixtureTurns(passingExecutable).count == 1, "Waiting for a command sends the model no prompts.")
        try assertTaskVisible("Waits for the UI test", inColumn: "In Progress")
        try attach("task-stays-in-progress-while-its-background-command-runs")
        try releaseCommand(passingExecutable, ["exitCode": 0, "output": "Executed 1 test, with 0 failures\n"])
        _ = try finishCLIProcess(passing)
        try assert(try status(passingID) == "Review", "The outcome reported from the command's result settles the task.")
        try assertTaskVisible("Waits for the UI test", inColumn: "Review")
        let passingTurns = try fixtureTurns(passingExecutable)
        try assert(passingTurns.count == 2, "The command's result is delivered in exactly one private turn: \(passingTurns.count)")
        for expected in [resultsMarker, "scripts/test-ui-tart.sh --case fixture", "completed, exit code 0", "Executed 1 test, with 0 failures"] {
            try assert(passingTurns[1].contains(expected), "The results turn should carry \(expected).")
        }
        try assert(terminated(backgroundState(passingExecutable)).isEmpty, "A command that ends on its own is never terminated.")
        try openTask(named: "Waits for the UI test")
        try waitUntil(timeout: .seconds(10), "The delivered result must appear in the visible transcript.") {
            transcriptContains("completed, exit code 0")
        }
        try assertAutomaticMessageBubble(taskID: passingID, containing: "completed, exit code 0")
        try attach("background-command-result-delivered-as-an-automatic-message")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))

        try createTaskFixture(title: "Fixes the failing UI test", roots: [fixture.primary.path])
        let retryID = try self.taskID(named: "Fixes the failing UI test")
        let retryExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-retry")
        let retry = try startTurn(retryID, retryExecutable)
        defer {
            if retry.process.isRunning {
                try? releaseCommand(retryExecutable, ["exitCode": 0, "output": ""])
                retry.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(30), "The first run should be waited for.") {
            running(backgroundState(retryExecutable)) == 1 && count(backgroundState(retryExecutable), "listCalls") >= 2
        }
        try releaseCommand(retryExecutable, ["exitCode": 1, "output": "XCTAssertEqual failed: fixture regression\n"])
        try waitUntil(timeout: .seconds(30), "The agent should rerun the command after reading its failure.") {
            count(backgroundState(retryExecutable), "started") == 2 && running(backgroundState(retryExecutable)) == 1
        }
        try assert(try status(retryID) == "In Progress", "A rerun that is running keeps the task In Progress.")
        try releaseCommand(retryExecutable, ["exitCode": 0, "output": "Executed 1 test, with 0 failures\n"])
        _ = try finishCLIProcess(retry)
        try assert(try status(retryID) == "Review", "The passing rerun settles in Review")
        try assertTaskVisible("Fixes the failing UI test", inColumn: "Review")
        let retryTurns = try fixtureTurns(retryExecutable)
        try assert(retryTurns.count == 3, "Each command result is delivered once: the failure, then the passing rerun.")
        try assert(retryTurns[1].contains("failed, exit code 1"), "The failure's exit code is delivered")
        try assert(retryTurns[1].contains("XCTAssertEqual failed: fixture regression"), "The failure's output is delivered")
        try assert(retryTurns[2].contains("completed, exit code 0"), "The rerun's result is delivered")
        try assert(!retryTurns[2].contains("XCTAssertEqual failed"), "A delivered result is not delivered again.")

        try createTaskFixture(title: "Cannot fix the UI test", roots: [fixture.primary.path])
        let failingID = try self.taskID(named: "Cannot fix the UI test")
        let failingExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-fail")
        let failing = try startTurn(failingID, failingExecutable)
        defer {
            if failing.process.isRunning {
                try? releaseCommand(failingExecutable, ["exitCode": 1, "output": ""])
                failing.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(30), "The failing run should be waited for.") {
            running(backgroundState(failingExecutable)) == 1 && count(backgroundState(failingExecutable), "listCalls") >= 2
        }
        try releaseCommand(failingExecutable, ["exitCode": 1, "output": "XCTAssertEqual failed: fixture regression\n"])
        _ = try finishCLIProcess(failing, expectedStatus: nil)
        let failingRecord = try unwrap(try taskRecord(id: failingID), "failing task")
        try assert(failingRecord["status"] as? String == "Blocked", "The unfixable failure ends Blocked")
        try assert((failingRecord["statusMessage"] as? String)?.contains("The required UI test failed") == true, "The agent's reason is kept")
        try assert(try fixtureTurns(failingExecutable).count == 2, "One results turn for the failure")
        try assertTaskVisible("Cannot fix the UI test", inColumn: "Blocked")
        try cardMessage(failingID, contains: "The required UI test failed", "The Blocked card should show the agent's reason.")
        try attach("failed-background-command-ends-in-blocked-with-the-agents-reason")

        try createTaskFixture(title: "Loses the UI test", roots: [fixture.primary.path])
        let vanishedID = try self.taskID(named: "Loses the UI test")
        let vanishedExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-vanish")
        let vanished = try startTurn(vanishedID, vanishedExecutable)
        defer {
            if vanished.process.isRunning {
                try? releaseCommand(vanishedExecutable, ["vanish": true])
                vanished.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(30), "The vanishing run should be waited for.") {
            running(backgroundState(vanishedExecutable)) == 1 && count(backgroundState(vanishedExecutable), "listCalls") >= 2
        }
        try releaseCommand(vanishedExecutable, ["vanish": true])
        _ = try finishCLIProcess(vanished, expectedStatus: nil)
        let vanishedTurns = try fixtureTurns(vanishedExecutable)
        try assert(vanishedTurns.count == 2, "One results turn for the vanished command")
        try assert(vanishedTurns[1].contains("Playhouse did not see its result"), "The command is reported as unknown")
        try assert(!vanishedTurns[1].contains("exit code 0"), "A command gone from the list is not assumed to have passed.")
        let vanishedRecord = try unwrap(try taskRecord(id: vanishedID), "vanished task")
        try assert(vanishedRecord["status"] as? String == "Blocked", "The vanished command ends Blocked")
        try assert((vanishedRecord["statusMessage"] as? String)?.contains("without a result") == true, "The reason names the missing result")
        try assertTaskVisible("Loses the UI test", inColumn: "Blocked")

        try createTaskFixture(title: "Stopped while waiting", roots: [fixture.primary.path])
        let stoppedID = try self.taskID(named: "Stopped while waiting")
        let stoppedExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-stop")
        let stopped = try startTurn(stoppedID, stoppedExecutable)
        defer {
            if stopped.process.isRunning {
                try? releaseCommand(stoppedExecutable, ["exitCode": 0, "output": ""])
                stopped.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(30), "The run should be waited for before the Stop.") {
            running(backgroundState(stoppedExecutable)) == 1 && count(backgroundState(stoppedExecutable), "listCalls") >= 2
        }
        try openTask(named: "Stopped while waiting")
        let stop = try waitFor("pause-response-button", timeout: .seconds(10))
        try assert(stop.enabled, "The conversation should expose an enabled Stop during its background wait.")
        try click(stop)
        // macOS allows 5 s; the click waits behind the opened transcript's relayout here.
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try attach("codex-background-work-confirmation")
        try attach("codex-confirmation-in-context")
        try attach("codex-confirmation-choices", elementID: "alert")
        try dismissAlert("Keep Running")
        try assert(try status(stoppedID) == "In Progress", "Keep Running leaves the turn running")
        try assert(running(backgroundState(stoppedExecutable)) == 1, "Keep Running leaves the command running")
        try click(waitFor("pause-response-button"))
        _ = try waitForAlert(title: "Stop background work?", timeout: .seconds(20))
        try dismissAlert("Stop All")
        _ = try finishCLIProcess(stopped, expectedStatus: nil)
        try assert(try status(stoppedID) == "Waiting Response", "A Stop during the wait keeps the user's paused state.")
        try assert(try taskRecord(id: stoppedID)?["statusMessage"] as? String == nil, "A user-requested Stop must not be reported as a failure.")
        try assert(terminated(backgroundState(stoppedExecutable)) == ["49264"], "Stop ends the command the task was waiting for.")
        try assert(try fixtureTurns(stoppedExecutable).count == 1, "Nothing restarts the work after a Stop.")
        Thread.sleep(forTimeInterval: 1.5)
        try assert(try fixtureTurns(stoppedExecutable).count == 1, "Nothing restarts the work after a Stop.")
        try assert(try status(stoppedID) == "Waiting Response", "The task stays in Waiting Response")
        try click(waitFor("back-to-board-button"))
        try assertTaskVisible("Stopped while waiting", inColumn: "Waiting Response")

        try createTaskFixture(title: "Leaves a dev server running", roots: [fixture.primary.path])
        let serverID = try self.taskID(named: "Leaves a dev server running")
        let serverExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-server")
        let server = try startTurn(serverID, serverExecutable)
        defer {
            if server.process.isRunning {
                try? releaseCommand(serverExecutable, ["exitCode": 0, "output": ""])
                server.process.waitUntilExit()
            }
        }
        _ = try finishCLIProcess(server)
        try assert(try status(serverID) == "Review", "A completed outcome settles the task even with a command left running.")
        let serverState = backgroundState(serverExecutable)
        try assert(running(serverState) == 1, "The dev server keeps running.")
        try assert(terminated(serverState).isEmpty, "The dev server is not terminated")
        try assert(try fixtureTurns(serverExecutable).count == 1, "A settled task gets no results turn.")
        try assertTaskVisible("Leaves a dev server running", inColumn: "Review")

        try createTaskFixture(title: "Outlasts the wait", roots: [fixture.primary.path])
        let outlastingID = try self.taskID(named: "Outlasts the wait")
        let outlastingExecutable = try fixtureExecutable("codex-fixture-unique-turns-background-timeout")
        let outlasting = try startTurn(outlastingID, outlastingExecutable, ["PLAYHOUSE_E2E_BACKGROUND_JOB_WAIT_SECONDS": "1.5"])
        defer {
            if outlasting.process.isRunning {
                try? releaseCommand(outlastingExecutable, ["exitCode": 0, "output": ""])
                outlasting.process.waitUntilExit()
            }
        }
        _ = try finishCLIProcess(outlasting, expectedStatus: nil)
        let outlastingTurns = try fixtureTurns(outlastingExecutable)
        try assert(outlastingTurns.count == 2, "A command that outlasts the wait earns one prompt and is not waited for again.")
        for expected in [resultsMarker, "still running. Playhouse stopped waiting for it.", "ran longer than Playhouse waits for a command"] {
            try assert(outlastingTurns[1].contains(expected), "The results turn should carry \(expected).")
        }
        try assert(!outlastingTurns[1].contains("exit code"), "A command still running has no result to report.")
        let outlastingRecord = try unwrap(try taskRecord(id: outlastingID), "outlasting task")
        try assert(outlastingRecord["status"] as? String == "Blocked", "An unsettled turn after the wait ran out is not left In Progress.")
        try assert((outlastingRecord["statusMessage"] as? String)?.contains("stopped without reporting a stopping outcome") == true, "The reason names the missing outcome")
        let outlastingState = backgroundState(outlastingExecutable)
        try assert(running(outlastingState) == 1, "Playhouse does not end a command it merely stopped waiting for.")
        try assert(terminated(outlastingState).isEmpty, "The outlasting command is not terminated")
        try assertTaskVisible("Outlasts the wait", inColumn: "Blocked")
        try cardMessage(outlastingID, contains: "stopped without reporting a stopping outcome", "The Blocked card should say no outcome was reported.")
        try attach("board-after-background-command-outcomes-settle")
    }
    // case-contract: test_codex_follow_up_queued_during_background_wait_runs_next | A completed answer shows a suggestion while the command runs. Only an explicit click or --send queues it. A follow-up the user queues while a task waits for a command its Codex turn left running ends the wait at once: the follow-up is the next turn the provider receives, ahead of any results or recovery prompt, and the command is neither terminated nor forgotten. When the follow-up's turn ends without a stopping outcome the task stays In Progress and Playhouse waits for the same command again, with no further prompt. When the command ends, its real exit status and output are delivered once in one private results turn, and the outcome Codex reports there settles the task in Review. The follow-up appears once in history.
    func test_codex_follow_up_queued_during_background_wait_runs_next() throws {
        let resultsMarker = "background work results"
        let recoveryMarker = "ended without reporting a task outcome"
        let followUp = Self.nativePromptSuggestion
        let executable = codexFixture(named: "codex-fixture-unique-turns-background-queue")
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The background queue fixture should be installed.")
        for suffix in [".background-state", ".background-release", ".history"] {
            try? FileManager.default.removeItem(atPath: executable.path + suffix)
        }
        func backgroundState() -> [String: Any] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable.path + ".background-state")),
                  let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return state
        }
        func running() -> Int { (backgroundState()["running"] as? [String: Any])?.count ?? 0 }
        func count(_ key: String) -> Int { backgroundState()[key] as? Int ?? 0 }
        func terminated() -> [String] { (backgroundState()["terminated"] as? [String]) ?? [] }
        func releaseCommand(_ result: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: result)
                .write(to: URL(fileURLWithPath: executable.path + ".background-release"), options: .atomic)
        }
        func fixtureTurns() -> [String] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable.path + ".history")),
                  let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
            return (history["turns"] as? [[String: Any]] ?? []).map { $0["userMessage"] as? String ?? "" }
        }

        codexFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Follow-up while waiting", roots: [fixture.primary.path])
        let taskID = try self.taskID(named: "Follow-up while waiting")
        let turn = try startCLIProcess(
            ["conversation", "send", taskID, "--message", "Run the required UI test."],
            extraEnvironment: [
                "PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path,
                "PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS": "0.2"
            ]
        )
        // The CLI streams the turn's events to pipes nobody reads until it exits, and the wait
        // polls every 0.2 s, so it is always finished through `finishCLIProcess`, which drains them.
        defer {
            if turn.process.isRunning {
                try? releaseCommand(["exitCode": 0, "output": ""])
                _ = try? finishCLIProcess(turn, expectedStatus: nil)
            }
        }
        try waitUntil(timeout: .seconds(30), "The command should be waited for before the follow-up.") { running() == 1 && count("listCalls") >= 2 }
        try assert(fixtureTurns().count == 1, "Only the first turn has run")
        try assertTaskVisible("Follow-up while waiting", inColumn: "In Progress")
        try openTask(named: "Follow-up while waiting")
        let chip = try waitForPromptSuggestionChip37(followUp)
        try assert(storedPromptSuggestion37(taskID)?["source"] as? String == "native", "Native suggestion during the wait")
        // An automatic send would queue the suggestion or start a second turn; give it time to show.
        Thread.sleep(forTimeInterval: 1)
        let queued = try runCLI(["conversation", "queue-list", taskID])["result"] as? [[String: Any]]
        try assert(queued?.isEmpty == true, "Nothing is queued before the click.")
        try assert(fixtureTurns().count == 1 && running() == 1, "No automatic send")
        try attach("Suggested reply while the command runs")
        try click(chip)
        try waitUntil(timeout: .seconds(30), "The queued follow-up should end the wait and run as the next turn.") { fixtureTurns().count >= 2 }
        var turns = fixtureTurns()
        try assert(turns[1].contains(followUp), "The follow-up is the next turn the provider receives.")
        try assert(!turns[1].contains(resultsMarker), "The follow-up turn is not a results turn")
        try assert(!turns[1].contains(recoveryMarker), "The follow-up turn is not a recovery prompt")
        let callsAfterFollowUp = count("listCalls")
        try waitUntil(timeout: .seconds(30), "The same command should be waited for again after the follow-up's turn.") {
            running() == 1 && count("listCalls") >= callsAfterFollowUp + 3
        }
        try assert(count("started") == 1, "The follow-up starts no second command.")
        try assert(terminated().isEmpty, "A queued follow-up does not terminate the command.")
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The command still running keeps the task In Progress after the follow-up.")
        try assert(fixtureTurns().count == 2, "Waiting again sends the model no prompt.")
        try waitUntil(timeout: .seconds(15), "The follow-up must appear in the visible transcript.") { transcriptContains(followUp) }
        try attach("follow-up-answered-while-the-command-is-still-waited-for")

        try releaseCommand(["exitCode": 0, "output": "Executed 1 test, with 0 failures\n"])
        try waitForStatus(taskID, "Review", timeout: .seconds(60))
        _ = try finishCLIProcess(turn)
        turns = fixtureTurns()
        try assert(turns.count == 3, "The command's result is delivered in exactly one private turn after the follow-up.")
        try assert(turns.filter { $0.contains(resultsMarker) }.count == 1, "One results turn")
        try assert(turns[2].contains("completed, exit code 0"), "The real exit status is delivered")
        try assert(turns[2].contains("Executed 1 test, with 0 failures"), "The real output is delivered")
        try assert(!turns.contains { $0.contains(recoveryMarker) }, "No recovery prompt is sent while a command is waited for.")
        try assert(terminated().isEmpty, "The command was never terminated")
        let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "history")
        let texts = (history["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        try assert(texts.filter { $0.contains(followUp) }.count == 1, "The follow-up appears once in history.")
        // macOS allows 15 s; the finished turns re-lay out the open transcript here (see
        // test_waiting_response_task_moves_to_review_manually).
        try waitUntil(timeout: .seconds(40), "The delivered result must appear in the visible transcript.") { transcriptContains("completed, exit code 0") }
        try attach("command-result-delivered-once-after-the-follow-up")
        try assertTaskVisible("Follow-up while waiting", inColumn: "Review")
        try attach("review-card-after-the-follow-up-and-the-command-result")
    }
}

extension LinuxUIFixture {
    static let cases06: [String: LinuxUICase] = [
        "test_waiting_response_task_moves_to_review_manually": { try $0.test_waiting_response_task_moves_to_review_manually() },
        "test_waiting_and_blocked_tasks_move_directly_to_review_and_done": { try $0.test_waiting_and_blocked_tasks_move_directly_to_review_and_done() },
        "test_task_progress_reports_publish_persist_and_clear": { try $0.test_task_progress_reports_publish_persist_and_clear() },
        "test_task_stopping_outcomes_and_single_recovery_prompt": { try $0.test_task_stopping_outcomes_and_single_recovery_prompt() },
        "test_codex_background_command_holds_task_in_progress_until_its_result": { try $0.test_codex_background_command_holds_task_in_progress_until_its_result() },
        "test_codex_follow_up_queued_during_background_wait_runs_next": { try $0.test_codex_follow_up_queued_during_background_wait_runs_next() },
    ]
}

/// A CLI turn the case holds open through a fixture's markers: its output goes to files so a
/// long event stream never fills a pipe while the case waits.
fileprivate struct HeldCLI {
    let process: Process
    let stdout: URL
    let stderr: URL
}

extension LinuxUIFixture {
    fileprivate static let outcomeRecoveryPrompts = 1

    fileprivate var bridgeServiceName: String {
        ProcessInfo.processInfo.environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] ?? "com.playhouse.app.e2e.linux.ui"
    }

    fileprivate func startHeldCLI(_ arguments: [String], name: String) throws -> HeldCLI {
        let stdout = artifacts.appendingPathComponent("\(name).stdout"), stderr = artifacts.appendingPathComponent("\(name).stderr")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = arguments
        process.environment = baseEnvironment()
        process.standardOutput = try FileHandle(forWritingTo: stdout)
        process.standardError = try FileHandle(forWritingTo: stderr)
        try process.run()
        return HeldCLI(process: process, stdout: stdout, stderr: stderr)
    }

    /// Waits for the held CLI, requires exit status 0 and returns its last JSON line.
    @discardableResult
    fileprivate func finishHeldCLI(_ held: HeldCLI, _ message: String) throws -> [String: Any] {
        held.process.waitUntilExit()
        let output = (try? String(contentsOf: held.stdout, encoding: .utf8)) ?? ""
        let errorOutput = (try? String(contentsOf: held.stderr, encoding: .utf8)) ?? ""
        try assert(held.process.terminationStatus == 0, "\(message): \(output) \(errorOutput)")
        guard let line = output.split(whereSeparator: \.isNewline).last,
              let response = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw LinuxUITestFailure(message: "\(message): no JSON response: \(output) \(errorOutput)")
        }
        return response
    }

    /// Stops the fixture's Codex app-server so the next turn starts a fresh one, as the macOS
    /// `restartProvider` (the fixture path is unique to this run).
    func restartFixtureProvider(_ executable: URL) throws {
        _ = try command("/usr/bin/pkill", ["-f", executable.path], status: nil)
        try waitUntil(timeout: .seconds(10), "The fixture provider did not stop: \(executable.path)") {
            (try? command("/usr/bin/pgrep", ["-f", executable.path], status: nil))?.isEmpty ?? false
        }
    }
}
