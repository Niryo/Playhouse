import Foundation
#if canImport(Glibc)
import Glibc
#endif

extension LinuxUIFixture {
    // case-contract: test_task_repository_default_branch_from_uses_fresh_origin | With no branch-from given, adding a repository runs no Git: the pending record leaves its branch-from and merge target undecided until its chip's settings open (`task repository resolve`) or the task starts. Opening them saves and shows the defaults, and resolving again leaves them as saved, while resolving a repository the task lacks fails as not found. A repository without an origin remote keeps its local default branch, while a repository whose origin has the default branch resolves to origin's remote-tracking branch as the pending branch-from. Starting the task fetches origin first, so the worktree starts from origin's latest commit even when the local default branch and its remote-tracking ref are stale and the local branch holds unpushed commits, without making the remote branch the task branch's upstream. When origin can't be reached at start, the task still starts from the last fetched origin commit.
    func test_task_repository_default_branch_from_uses_fresh_origin() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        func showBranchFrom(taskTitle: String, expected: String, screenshot: String) throws {
            try openTask(named: taskTitle)
            try click(waitFor("conversation-repository-badge-primary", timeout: .seconds(5)))
            // Opening the chip's settings is what works the default out with Git.
            _ = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(10)) {
                self.accessibleLabelOrValue(of: $0) == expected
            }
            try attach(screenshot)
            try keys("Escape")
            try waitForAbsence("conversation-repository-branch-from-value", timeout: .seconds(10))
        }
        let primary = fixture.primary.path

        let localTitle = "Default branch-from without origin"
        let localTask = try runCLI([
            "task", "create", "--title", localTitle, "--prompt", "Fixture task description.", "--repo", primary,
        ])["result"] as? [String: Any]
        let localTaskID = try unwrap(localTask?["id"] as? String, "task ID")
        // Adding the repository runs no Git: its defaults wait until the chip opens or the task starts.
        let undecided = try unwrap(repositoryRecord(taskID: localTaskID, repositoryPath: primary), "repository record")
        try assert(undecided["branchFrom"] as? String == "", "branch-from starts undecided")
        try assert(undecided["mergeTarget"] as? String == nil, "the merge target starts undecided")
        try showBranchFrom(taskTitle: localTitle, expected: "main", screenshot: "without-origin-branch-from-stays-local")
        try assert(waitForRepositoryValue(taskID: localTaskID, repositoryPath: primary, key: "branchFrom", expected: "main"), "branch-from should save main")
        try assert(waitForRepositoryValue(taskID: localTaskID, repositoryPath: primary, key: "mergeTarget", expected: "main"), "the merge target should save main")
        // Reopening shows the saved defaults; a repository the task lacks has none to resolve.
        try showBranchFrom(taskTitle: localTitle, expected: "main", screenshot: "reopened-settings-keep-branch-from")
        let missing = try runCLI(["task", "repository", "resolve", localTaskID, "--repo", fixture.custom.path], expectedStatus: 3)
        try assert((missing["error"] as? [String: Any])?["code"] as? String == "not_found", "Resolving a missing repository: \(missing)")

        let remote = runDirectory.appendingPathComponent("default-branch-from-origin.git", isDirectory: true)
        try assert(!FileManager.default.fileExists(atPath: remote.path), "Each UI case should use a fresh owned bare remote.")
        try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
        try runGit(remote, "init", "--bare")
        try runGit(fixture.primary, "remote", "add", "origin", remote.path)
        defer { try? runGit(fixture.primary, "remote", "remove", "origin") }
        try runGit(fixture.primary, "push", "--quiet", "origin", "main")
        let staleTracking = try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main")

        let title = "Default branch-from from origin"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", primary,
        ])["result"] as? [String: Any]
        let taskID = try unwrap(created?["id"] as? String, "task ID")
        // Publishing on Review would set the branch's upstream itself and hide a tracked base.
        try setPullRequestMode("manual", taskID: taskID)
        let pending = try unwrap(repositoryRecord(taskID: taskID, repositoryPath: primary), "pending record")
        try assert(pending["isPending"] as? Bool == true, "The repository is pending")
        try assert(pending["branchFrom"] as? String == "", "branch-from starts undecided")
        try showBranchFrom(taskTitle: title, expected: "origin/main", screenshot: "with-origin-branch-from-is-origin")
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: primary, key: "branchFrom", expected: "origin/main"), "branch-from should save origin/main")

        // Origin moves ahead without this repository fetching, and local main gains an unpushed commit.
        let clone = runDirectory.appendingPathComponent("default-branch-from-clone", isDirectory: true)
        _ = try runGitOutput(runDirectory, "clone", "--quiet", "--branch", "main", remote.path, clone.path)
        // The container has no global Git identity (the fixture repositories carry their own).
        try runGit(clone, "config", "user.name", "Playhouse UI Test")
        try runGit(clone, "config", "user.email", "playhouse-ui-test@example.invalid")
        try "Landed on origin after the task was created.\n".write(to: clone.appendingPathComponent("origin-only.txt"), atomically: true, encoding: .utf8)
        try runGit(clone, "add", "origin-only.txt")
        try runGit(clone, "commit", "-m", "Origin-only commit")
        try runGit(clone, "push", "--quiet", "origin", "main")
        let originHead = try runGitOutput(clone, "rev-parse", "HEAD")
        try "Unpushed local commit.\n".write(to: fixture.primary.appendingPathComponent("local-only.txt"), atomically: true, encoding: .utf8)
        try runGit(fixture.primary, "add", "local-only.txt")
        try runGit(fixture.primary, "commit", "-m", "Local-only commit")
        let localHead = try runGitOutput(fixture.primary, "rev-parse", "main")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main") == staleTracking, "origin/main starts stale")

        try completeCurrentTaskWithFixtureAnswers(taskTitle: title)
        let started = try unwrap(repositoryRecord(taskID: taskID, repositoryPath: primary), "started record")
        try assert(started["isPending"] as? Bool == false, "Starting creates the worktree")
        try assert(started["branchFrom"] as? String == "origin/main", "branch-from stays origin/main")
        let worktree = URL(fileURLWithPath: try unwrap(started["worktreePath"] as? String, "worktree"), isDirectory: true)
        let taskBranch = try unwrap(started["branch"] as? String, "branch")
        try assert(try runGitOutput(worktree, "rev-parse", "HEAD") == originHead, "The worktree starts from origin's latest commit")
        try assert(FileManager.default.fileExists(atPath: worktree.appendingPathComponent("origin-only.txt").path), "origin-only.txt should be in the worktree")
        try assert(!FileManager.default.fileExists(atPath: worktree.appendingPathComponent("local-only.txt").path),
                   "The local-only commit must not be the task's base.")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "refs/remotes/origin/main") == originHead, "Starting fetches origin")
        try assert(try runGitOutput(fixture.primary, "rev-parse", "main") == localHead, "Starting must not move local main.")
        let upstream = try runGitOutput(worktree, "config", "--default", "", "--get", "branch.\(taskBranch).remote")
        try assert(upstream == "", "The origin base must not become the task branch's upstream.")
        try attach("task-started-from-origin-latest")

        let offlineTitle = "Default branch-from while offline"
        let offline = try runCLI([
            "task", "create", "--title", offlineTitle, "--prompt", "Fixture task description.", "--repo", primary,
        ])["result"] as? [String: Any]
        let offlineID = try unwrap(offline?["id"] as? String, "task ID")
        try setPullRequestMode("manual", taskID: offlineID)
        // Never opened, so the first send works the default out as the task starts.
        try assert(try repositoryRecord(taskID: offlineID, repositoryPath: primary)?["branchFrom"] as? String == "", "branch-from starts undecided")
        try runGit(fixture.primary, "remote", "set-url", "origin", runDirectory.appendingPathComponent("unreachable-origin.git").path)
        try openTask(named: offlineTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: offlineTitle)
        let offlineStarted = try unwrap(repositoryRecord(taskID: offlineID, repositoryPath: primary), "offline record")
        try assert(offlineStarted["isPending"] as? Bool == false, "The offline task starts")
        try assert(offlineStarted["branchFrom"] as? String == "origin/main", "Offline branch-from is origin/main")
        let offlineWorktree = URL(fileURLWithPath: try unwrap(offlineStarted["worktreePath"] as? String, "worktree"), isDirectory: true)
        try assert(try runGitOutput(offlineWorktree, "rev-parse", "HEAD") == originHead, "Offline start uses the last fetched origin commit")
        try attach("offline-start-uses-last-fetched-origin")
    }

    // case-contract: test_task_repository_edit_rejects_stale_validation_after_removal | If a pending repository is removed while its settings are being validated, the stale edit is rejected and the newer repository removal and context root remain saved.
    func test_task_repository_edit_rejects_stale_validation_after_removal() throws {
        // The window validates the edit with real Git; the staged wrapper parks that call
        // for this repository so the CLI removal can land first.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHoldEnvironment())
        let title = "Concurrent repository edit"
        let created = try runCLI([
            "task", "create", "--title", title, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let taskID = try unwrap(created?["id"] as? String, "task ID")
        try openTask(named: title)
        try click(waitFor("conversation-repository-badge-primary", timeout: .seconds(5)))
        // Opening the settings works the defaults out with Git; let that finish so the
        // barrier below holds the save's own Git call.
        try assert(waitForRepositoryValue(taskID: taskID, repositoryPath: fixture.primary.path, key: "branchFrom", expected: "main"), "branch-from should resolve")
        try click(waitFor("conversation-repository-branch-edit", timeout: .seconds(5)))
        try replaceText(in: waitFor("conversation-repository-branch", timeout: .seconds(5)), with: "stale-ui-edit")

        let barrier = try LinuxGitHoldBarrier(fixture: self, repositoryURL: fixture.primary)
        defer { try? barrier.release() }
        try click(waitFor("conversation-repository-branch-save"))
        try barrier.waitForHeldCall()
        let removed = try runCLI(["task", "repository", "remove", taskID, "--repo", fixture.primary.path])
        let removedTask = try unwrap(removed["result"] as? [String: Any], "removal result")
        try assert((removedTask["repositoryWorktrees"] as? [Any])?.count == 0, "The removal detaches the repository")
        try assert(removedTask["workspaceRoots"] as? [String] == [fixture.custom.path], "The custom root remains")
        try assert(removedTask["contextFolders"] as? [String] == [fixture.custom.path], "The custom context folder remains")

        try barrier.release()
        let error = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(error.label.lowercased().contains("settings changed"), error.label)
        let fresh = try unwrap(taskRecord(id: taskID), "task record")
        try assert((fresh["repositoryWorktrees"] as? [Any])?.count == 0, "No repository comes back")
        try assert(fresh["workspaceRoots"] as? [String] == [fixture.custom.path], "The custom root stays saved")
        try assert(fresh["contextFolders"] as? [String] == [fixture.custom.path], "The custom context folder stays saved")
        try attach("concurrent-removal-rejects-stale-save")
    }

    // case-contract: test_task_repository_removal_preserves_state_on_dirty_worktree | Removing one of two pending repositories leaves the remaining repository in task context and remembered settings, while preserving the removed source repository; the next task restores only the remaining remembered repository. Removing a pending repository preserves other context folders; removing a clean managed worktree through the GUI waits for an active turn, while the task repository API removes it from context immediately and defers clean worktree deletion until the turn releases; a bridge service restart preserves the cleanup intent and a fresh request completes removal, while a deferred cleanup whose worktree was deleted before the restart is cleared once, without a failure, and no later request retries it; if the active turn writes files before release, deferred cleanup preserves that worktree and its changes; a dirty worktree rejects removal and preserves its task record and files.
    func test_task_repository_removal_preserves_state_on_dirty_worktree() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Its own daemon, so killing it below leaves the UI runner's shared one alone.
        let serviceName = ProcessInfo.processInfo.environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] ?? "com.playhouse.app.e2e.linux.ui"
        let daemonEnvironment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(serviceName).repo-removal-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)
        func repositoriesAreEmpty(_ id: String) -> Bool {
            ((try? taskRecord(id: id))??["repositoryWorktrees"] as? [[String: Any]])?.isEmpty == true
        }

        let soleTitle = "Two repository removal through UI"
        let sole = try runCLI(["task", "create", "--title", soleTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--repo", fixture.secondary.path])["result"] as? [String: Any]
        let soleID = try unwrap(sole?["id"] as? String, "task ID")
        try openTask(named: soleTitle)
        try click(waitFor("remove-conversation-repository-primary"))
        try waitUntil(timeout: .seconds(10), "Removing one pending repository should preserve the other attachment.") {
            guard let records = (try? self.taskRecord(id: soleID))??["repositoryWorktrees"] as? [[String: Any]] else { return false }
            return records.count == 1 && records[0]["repositoryPath"] as? String == self.fixture.secondary.path
        }
        try assert(try taskRecord(id: soleID)?["workspaceRoots"] as? [String] == [fixture.secondary.path], "secondary stays the root")
        try assert(FileManager.default.fileExists(atPath: fixture.primary.path), "The removed source repository stays on disk")
        try assertLastSelectedRepositories([fixture.secondary.path])

        try click(waitFor("back-to-board-button"))
        try click(waitFor("new-task-button"))
        _ = try waitFor("empty-conversation-repository-title", timeout: .seconds(5))
        // The remembered selection loads after the empty conversation first renders.
        try waitUntil(timeout: .seconds(5), "A new task should restore the remaining remembered repository.") {
            self.accessibleLabelOrValue(of: try self.query("empty-conversation-repository-title")) == "secondary"
        }
        // The title names the saved repositories while they are still being attached, so the
        // header's chip, which shows once one is attached, can follow it a moment later.
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(5))
        try assert(try query("conversation-repository-badge-primary") == nil, "primary must not come back")
        try attach("new-task-restores-remaining-repository")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let pendingTitle = "Pending repository removal through UI"
        let pending = try runCLI([
            "task", "create", "--title", pendingTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let pendingID = try unwrap(pending?["id"] as? String, "task ID")
        try openTask(named: pendingTitle)
        try click(waitFor("remove-conversation-repository-primary"))
        try waitUntil(timeout: .seconds(10), "Removing a pending repository should update the persisted task.") { repositoriesAreEmpty(pendingID) }
        let pendingAfterRemoval = try unwrap(taskRecord(id: pendingID), "task record")
        try assert(pendingAfterRemoval["workspaceRoots"] as? [String] == [fixture.custom.path], "The custom root remains")
        try assert(pendingAfterRemoval["contextFolders"] as? [String] == [fixture.custom.path], "The custom context folder remains")
        try assert(FileManager.default.fileExists(atPath: fixture.primary.path), "The source repository must remain on disk.")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let cleanTitle = "Clean active repository removal through API"
        let cleanActive = try runCLI([
            "task", "create", "--title", cleanTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.alternate.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let cleanActiveID = try unwrap(cleanActive?["id"] as? String, "task ID")
        try openTask(named: cleanTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: cleanTitle)
        let cleanRecord = try unwrap(repositoryRecord(taskID: cleanActiveID, repositoryPath: fixture.alternate.path), "clean record")
        let cleanWorktreePath = try unwrap(cleanRecord["worktreePath"] as? String, "clean worktree")
        let cleanReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: cleanActiveID)
        defer { try? cleanReservation.release() }
        _ = try runCLI(["task", "repository", "remove", cleanActiveID, "--repo", fixture.alternate.path], extraEnvironment: daemonEnvironment)
        try assert(FileManager.default.fileExists(atPath: cleanWorktreePath), "The worktree waits for the turn")
        // A second deferred cleanup whose worktree is deleted while no daemon runs.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let goneTitle = "Missing worktree repository removal through API"
        let gone = try runCLI([
            "task", "create", "--title", goneTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.alternate.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let goneID = try unwrap(gone?["id"] as? String, "task ID")
        try openTask(named: goneTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: goneTitle)
        let goneWorktreePath = try unwrap(repositoryRecord(taskID: goneID, repositoryPath: fixture.alternate.path)?["worktreePath"] as? String, "missing worktree")
        let goneReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: goneID)
        defer { try? goneReservation.release() }
        _ = try runCLI(["task", "repository", "remove", goneID, "--repo", fixture.alternate.path], extraEnvironment: daemonEnvironment)
        let lockDirectory = dataDirectory.appendingPathComponent("conversation-turn-locks", isDirectory: true)
        let goneIntents = {
            ((try? FileManager.default.contentsOfDirectory(atPath: lockDirectory.path)) ?? [])
                .filter { $0.hasPrefix(goneID + ".") && $0.hasSuffix(".repository-removal.json") }
        }
        try assert(goneIntents().count == 1, "The removal waiting for the turn should leave its cleanup intent.")
        let cleanupScheduled = try unwrap(diagnosticEvents().first {
            $0["event"] as? String == "workspace.repository.deferred_removal_scheduled" && $0["taskID"] as? String == cleanActiveID
        }, "deferred_removal_scheduled event")
        let bridgePID = try unwrap(Int32(try unwrap(cleanupScheduled["processID"] as? String, "processID")), "pid")
        try assert(try daemonProcessID(environment: daemonEnvironment) == Int(bridgePID), "The case's own daemon should have scheduled the cleanup.")
        try assert(try daemonProcessID(environment: ["PLAYHOUSE_BRIDGE_SERVICE_NAME": serviceName]) != Int(bridgePID), "The daemon killed here must not be the runner's shared one.")
        if kill(bridgePID, SIGKILL) != 0 {
            try assert(errno == ESRCH, "The bridge service should either be killed here or already have exited.")
        }
        try waitUntil(timeout: .seconds(5), "The isolated bridge service should exit before recovery is tested.") {
            kill(bridgePID, 0) != 0 && errno == ESRCH
        }
        try FileManager.default.removeItem(atPath: goneWorktreePath)
        try cleanReservation.release()
        try goneReservation.release()
        // A fresh daemon on the same service recovers the cleanup the killed one scheduled.
        _ = try runCLI(["task", "get", cleanActiveID], extraEnvironment: daemonEnvironment)
        try waitUntil(timeout: .seconds(10), "Deferred cleanup should remove an unchanged managed worktree after the turn releases.") {
            !FileManager.default.fileExists(atPath: cleanWorktreePath)
        }
        // The cleanup whose worktree is gone drops its intent without running git, so no later request retries it.
        let goneEvents = { (name: String) in
            ((try? self.diagnosticEvents()) ?? []).filter { $0["event"] as? String == name && $0["taskID"] as? String == goneID }
        }
        try waitUntil(timeout: .seconds(10), "A deferred cleanup whose worktree is already gone should be cleared.") {
            !goneEvents("workspace.repository.deferred_removal_worktree_missing").isEmpty
        }
        try assert(goneIntents().isEmpty, "The cleared cleanup should leave no intent for later requests to retry.")
        _ = try runCLI(["task", "get", goneID], extraEnvironment: daemonEnvironment)
        try assert(goneEvents("workspace.repository.deferred_removal_failed").isEmpty, "A missing worktree is not a failed cleanup.")
        try assert(goneEvents("workspace.repository.deferred_removal_worktree_missing").count == 1,
                   "The cleanup is cleared once, and a later request does not retry it.")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let activeTitle = "Started repository removal through UI"
        let active = try runCLI([
            "task", "create", "--title", activeTitle, "--prompt", "Fixture task description.",
            "--repo", fixture.secondary.path,
            "--root", fixture.custom.path,
        ])["result"] as? [String: Any]
        let activeID = try unwrap(active?["id"] as? String, "task ID")
        try openTask(named: activeTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: activeTitle)
        let activeRecord = try unwrap(repositoryRecord(taskID: activeID, repositoryPath: fixture.secondary.path), "active record")
        let worktreePath = try unwrap(activeRecord["worktreePath"] as? String, "worktree")
        let worktreeURL = URL(fileURLWithPath: worktreePath, isDirectory: true)
        let dirtyFile = worktreeURL.appendingPathComponent("repository-removal-dirty.txt")
        try Data("keep this worktree intact\n".utf8).write(to: dirtyFile)

        try click(waitFor("remove-conversation-repository-secondary"))
        let dirtyError = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(dirtyError.label.contains("uncommitted changes"), dirtyError.label)
        try assert(try repositoryRecord(taskID: activeID, repositoryPath: fixture.secondary.path)?["worktreePath"] as? String == worktreePath, "The dirty worktree stays attached")
        try assert(FileManager.default.fileExists(atPath: dirtyFile.path), "The dirty file stays")

        try FileManager.default.removeItem(at: dirtyFile)
        let removeButton = try waitFor("remove-conversation-repository-secondary", timeout: .seconds(5))
        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: activeID)
        defer { try? conversationReservation.release() }
        try click(removeButton)
        // The reservation stays held throughout, so the detach can't be waiting for the turn; the
        // poll only allows for GTK's slower click-to-persist round trip than XCUITest's 0.25 s.
        try waitUntil(timeout: .seconds(5), "Active-conversation removal should detach the repository immediately while deferring worktree cleanup.") {
            try self.repositoryRecord(taskID: activeID, repositoryPath: self.fixture.secondary.path) == nil
        }
        try assert(FileManager.default.fileExists(atPath: worktreePath), "The worktree waits for the turn")
        let inFlightURL = worktreeURL.appendingPathComponent("written-during-removal.txt")
        try Data("preserve edits made before the turn ended\n".utf8).write(to: inFlightURL)
        try conversationReservation.release()
        try waitUntil(timeout: .seconds(10), "Repository removal should update the persisted task.") { repositoriesAreEmpty(activeID) }
        try waitUntil(timeout: .seconds(10), "Deferred cleanup should report that active-turn edits were preserved.") {
            (try? self.diagnosticEvents().contains {
                $0["event"] as? String == "workspace.repository.deferred_removal_kept_dirty" && $0["taskID"] as? String == activeID
            }) ?? false
        }
        try assert(FileManager.default.fileExists(atPath: inFlightURL.path), "Deferred cleanup must preserve active-turn edits.")
        let activeAfterRemoval = try unwrap(taskRecord(id: activeID), "task record")
        try assert(activeAfterRemoval["workspaceRoots"] as? [String] == [fixture.custom.path], "The custom root remains")
        try assert(activeAfterRemoval["contextFolders"] as? [String] == [fixture.custom.path], "The custom context folder remains")
        try assert(FileManager.default.fileExists(atPath: worktreePath), "Deferred cleanup must preserve the worktree containing active-turn edits.")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let apiTitle = "Active API repository removal through UI"
        let apiTask = try runCLI(["task", "create", "--title", apiTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])["result"] as? [String: Any]
        let apiTaskID = try unwrap(apiTask?["id"] as? String, "task ID")
        try openTask(named: apiTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: apiTitle)
        let apiRecord = try unwrap(repositoryRecord(taskID: apiTaskID, repositoryPath: fixture.primary.path), "api record")
        let apiWorktreePath = try unwrap(apiRecord["worktreePath"] as? String, "api worktree")
        let apiReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: apiTaskID)
        defer { try? apiReservation.release() }
        let removed = try runCLI(["task", "repository", "remove", apiTaskID, "--repo", fixture.primary.path])["result"] as? [String: Any]
        try assert((removed?["repositoryWorktrees"] as? [Any])?.count == 0, "The API removal detaches the repository")
        try assert(try query("conversation-repository-badge-primary") == nil, "API removal should immediately update the visible repository badges.")
        try assert(FileManager.default.fileExists(atPath: apiWorktreePath), "The active turn worktree must remain until its reservation releases.")
        try apiReservation.release()
        try waitUntil(timeout: .seconds(10), "API removal should clean up the worktree after the active reservation releases.") {
            !FileManager.default.fileExists(atPath: apiWorktreePath)
        }
    }

    /// The case's preferences suite file, as the macOS `isolatedPreferencesFile`: on Linux the
    /// suite is the plist file named after it.
    private var isolatedPreferencesFile: URL { URL(fileURLWithPath: preferencesSuiteName + ".plist") }

    private func isolatedPreferenceKeys() -> Set<String> {
        guard let data = try? Data(contentsOf: isolatedPreferencesFile),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        return Set(values.keys)
    }

    /// Opens the card's context menu and chooses Delete, as the macOS helper.
    /// A card re-rendered just before the press (a queued follow-up, a status change) can swallow
    /// the right-click, so a menu that doesn't open is asked for once more.
    fileprivate func deleteTaskFromContextMenu(_ title: String) throws {
        let id = try taskID(named: title)
        try rightClick(waitFor("task-card-\(id)", timeout: .seconds(5)))
        try click(waitFor("delete-task-menu-item", timeout: .seconds(10)))
    }

    private func taskCardIsShown(_ title: String) -> Bool {
        guard let id = try? taskID(named: title) else { return false }
        return (try? query("task-card-\(id)")) != nil
    }

    // case-contract: test_task_delete_removes_task_and_later_lookup_is_not_found | The task context menu offers deletion. Pending repository tasks delete without confirmation and preserve the source repository; confirmed deletion removes the card from the board at once and waits briefly for a conversation-turn reservation another process holds; when that reservation stays held past the stop timeout the delete fails with a clear error and the task and its card come back, and with no turn to stop a task lock another process keeps holding fails the delete the same way after the lock timeout, recording the lock it waited for; clean started worktrees can be deleted; dirty started worktrees require confirmation, and canceling preserves the task and worktree. CLI delete-check derives and reports the confirmation requirement from saved task and worktree state without resuming the Codex thread; confirmed deletion removes the managed worktree. Deleting a task also removes its per-task preferences and any left by already-deleted tasks, while another task's preferences remain.
    func test_task_delete_removes_task_and_later_lookup_is_not_found() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Left by a task deleted before per-task preference cleanup existed.
        let orphanedPreference = "playhouse.codex.goal-generation.\(UUID().uuidString)"
        try PropertyListSerialization.data(fromPropertyList: [orphanedPreference: "plan"], format: .xml, options: 0)
            .write(to: isolatedPreferencesFile)
        // The started task's reads look up its branch's pull request; keep that on the gh fixture.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHubStateFixture(expectedNumbers: []))

        let pendingTitle = "Pending delete"
        _ = try runCLI(["task", "create", "--title", pendingTitle, "--prompt", "Pending delete description.", "--repo", fixture.secondary.path])
        let pendingTask = try unwrap(taskRecord(named: pendingTitle), "pending task")
        let pendingID = try unwrap(pendingTask["id"] as? String, "pending ID")
        let pendingRecord = try unwrap((pendingTask["repositoryWorktrees"] as? [[String: Any]])?.first, "pending repository")
        try assert(pendingRecord["isPending"] as? Bool == true, "The repository is pending")
        try assert(pendingRecord["worktreePath"] as? String == fixture.secondary.path, "A pending repository keeps its source path")
        let promptedCheck = try runCLI(["task", "delete-check", pendingID])
        try assert((promptedCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool == true, "A task with a saved prompt holds user content, so deleting it must confirm.")
        _ = try runCLI(["task", "prompt", pendingID, "--text", ""])
        let pendingCheck = try runCLI(["task", "delete-check", pendingID])
        try assert((pendingCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool == false, "An empty pending task needs no confirmation")
        let keptTitle = "Kept preferences"
        try createTaskFixture(title: keptTitle, roots: [fixture.custom.path])
        let keptID = try taskID(named: keptTitle)
        let pendingPreference = "conversationMode.\(pendingID.uppercased())"
        let keptPreference = "conversationMode.\(keptID.uppercased())"
        for title in [pendingTitle, keptTitle] {
            try openTask(named: title)
            try setPlanMode(true)
            try click(waitFor("back-to-board-button"))
            _ = try waitFor("board-title")
        }
        try waitUntil(timeout: .seconds(10), "Choosing a conversation mode should save it in the isolated preferences.") {
            self.isolatedPreferenceKeys().isSuperset(of: [pendingPreference, keptPreference, orphanedPreference])
        }
        try deleteTaskFromContextMenu(pendingTitle)
        let pendingCard = "task-card-\(pendingID.uppercased())"
        let conversationReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: pendingID)
        defer { try? conversationReservation.release() }
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitForAbsence(pendingCard, timeout: .seconds(2))
        Thread.sleep(forTimeInterval: 0.25)
        try assert(try taskRecord(id: pendingID)?["id"] as? String == pendingID, "The delete waits for the reservation")
        try attach("deleted-card-leaves-board-while-delete-waits")
        try conversationReservation.release()
        var pendingDeleteEvent: [String: Any]?
        try waitUntil(timeout: .seconds(5), "Deleting a task through the visible menu should leave a persistent diagnostic event.") {
            pendingDeleteEvent = (try? self.diagnosticEvents())?.first {
                $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == pendingID
            }
            return pendingDeleteEvent != nil
        }
        let pendingDeleteEventValue = try unwrap(pendingDeleteEvent, "delete event")
        try assert(pendingDeleteEventValue["taskStatus"] as? String == "Backlog", "The delete event records the status")
        try assert(pendingDeleteEventValue["processID"] as? String != nil, "The delete event records the process")
        try assert(pendingDeleteEventValue["storePath"] as? String != nil, "The delete event records the store")
        try assertCLIError(try runCLI(["task", "get", pendingID], expectedStatus: 3), code: "not_found")
        try assert(FileManager.default.fileExists(atPath: fixture.secondary.path), "Deleting a pending task must preserve its source repository.")
        try waitUntil(timeout: .seconds(10), "Deleting a task must remove its preferences and those left by already-deleted tasks.") {
            let keys = self.isolatedPreferenceKeys()
            return !keys.contains(pendingPreference) && !keys.contains(orphanedPreference)
        }
        try assert(isolatedPreferenceKeys().contains(keptPreference), "Another task's preferences must survive a delete.")
        // A reservation another process keeps holding fails the delete after the stop timeout
        // with a visible error, and the card comes back.
        let keptCard = "task-card-\(keptID.uppercased())"
        let heldReservation = try ConversationTurnLockBarrier(dataDirectory: dataDirectory, taskID: keptID)
        defer { try? heldReservation.release() }
        try deleteTaskFromContextMenu(keptTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitForAbsence(keptCard, timeout: .seconds(2))
        let deleteError = try waitFor("dismiss-delete-error-button", timeout: .seconds(25))
        try assert(try query("alert-message", containing: "wasn't deleted") != nil, "The delete error should say the task wasn't deleted.")
        try attach("delete-that-couldnt-stop-turn-reports-error")
        try click(deleteError)
        _ = try waitFor(keptCard, timeout: .seconds(5))
        try attach("card-back-after-delete-failed")
        try assert(try taskRecord(id: keptID)?["id"] as? String == keptID, "The task stays after a failed delete")
        try heldReservation.release()
        // With no turn to stop, a task lock another process keeps holding fails the delete after
        // the lock timeout, again with a visible error and the card back.
        let heldOperation = try LinuxTaskOperationLockBarrier(fixture: self, taskID: keptID)
        defer { try? heldOperation.release() }
        try deleteTaskFromContextMenu(keptTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitForAbsence(keptCard, timeout: .seconds(2))
        let lockError = try waitFor("dismiss-delete-error-button", timeout: .seconds(25))
        try assert(try query("alert-message", containing: "didn't finish within") != nil, "The lock error should say the delete didn't finish in time.")
        try click(lockError)
        _ = try waitFor(keptCard, timeout: .seconds(5))
        try assert(try diagnosticEvents().contains {
            $0["event"] as? String == "task.delete.failed" && $0["taskID"] as? String == keptID
                && $0["phase"] as? String == "lock-wait" && $0["lock"] as? String == "task-operation"
        }, "A delete that timed out on a lock is recorded with the lock it waited for.")
        try heldOperation.release()
        try assert((try runCLI(["task", "delete", keptID])["result"] as? [String: Any])?["deleted"] as? Bool == true, "The CLI delete succeeds")
        try waitUntil(timeout: .seconds(10), "The kept task's preference goes with it") { !self.isolatedPreferenceKeys().contains(keptPreference) }

        let cleanTitle = "Clean delete \(String(UUID().uuidString.prefix(8)).lowercased())"
        _ = try runCLI(["task", "create", "--title", cleanTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try openTask(named: cleanTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: cleanTitle)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let cleanTask = try unwrap(taskRecord(named: cleanTitle), "clean task")
        let cleanID = try unwrap(cleanTask["id"] as? String, "clean ID")
        let cleanRecord = try unwrap((cleanTask["repositoryWorktrees"] as? [[String: Any]])?.first, "clean repository")
        let cleanPath = try unwrap(cleanRecord["worktreePath"] as? String, "clean worktree")
        try assert(cleanRecord["isPending"] as? Bool == false, "The clean task started")
        try assert(FileManager.default.fileExists(atPath: cleanPath), "The clean worktree exists")
        try assert(try runGitOutput(URL(fileURLWithPath: cleanPath), "status", "--porcelain") == "", "The worktree is clean")
        let cleanThreadID = try unwrap(cleanTask["codexThreadID"] as? String, "thread ID")
        func resumeCount() throws -> Int {
            try diagnosticEvents().filter { $0["event"] as? String == "codex.thread.resume_started" && $0["threadID"] as? String == cleanThreadID }.count
        }
        let resumeEventsBeforeDeleteCheck = try resumeCount()
        let cleanCheck = try runCLI(["task", "delete-check", cleanID])
        try assert((cleanCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool == true, "A started task requires confirmation")
        try assert(try resumeCount() == resumeEventsBeforeDeleteCheck, "Delete-check must not resume a conversation thread already owned by the app.")
        try deleteTaskFromContextMenu(cleanTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(20), "The app should finish the confirmed delete and record success before the worktree check.") {
            (try? self.diagnosticEvents().contains { $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == cleanID }) ?? false
        }
        try assertCLIError(try runCLI(["task", "get", cleanID], expectedStatus: 3), code: "not_found")
        try waitUntil(timeout: .seconds(10), "Deleting a clean started task must remove its managed worktree before the task record disappears.") {
            !FileManager.default.fileExists(atPath: cleanPath)
        }

        let dirtyTitle = "Dirty delete \(String(UUID().uuidString.prefix(8)).lowercased())"
        _ = try runCLI(["task", "create", "--title", dirtyTitle, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        let dirtyID = try taskID(named: dirtyTitle)
        try openTask(named: dirtyTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: dirtyTitle, prompt: "Prepare a task for deletion.")
        try assert(try taskRecord(id: dirtyID)?["status"] as? String == "Review", "The dirty task is in Review")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let dirtyTask = try unwrap(taskRecord(id: dirtyID), "dirty task")
        let dirtyRecord = try unwrap((dirtyTask["repositoryWorktrees"] as? [[String: Any]])?.first, "dirty repository")
        let dirtyPath = try unwrap(dirtyRecord["worktreePath"] as? String, "dirty worktree")
        try assert(FileManager.default.fileExists(atPath: dirtyPath), "The dirty worktree exists")
        try "unsaved work\n".write(to: URL(fileURLWithPath: dirtyPath).appendingPathComponent("trash-test.txt"), atomically: true, encoding: .utf8)
        let dirtyCheck = try runCLI(["task", "delete-check", dirtyID])
        try assert((dirtyCheck["result"] as? [String: Any])?["requiresConfirmation"] as? Bool == true, "Dirty work requires confirmation")

        try deleteTaskFromContextMenu(dirtyTitle)
        try click(waitFor("cancel-delete-task-button", timeout: .seconds(5)))
        try waitForAbsence("cancel-delete-task-button", timeout: .seconds(5))
        try assert(taskCardIsShown(dirtyTitle), "Canceling deletion must preserve the task.")
        try assert(FileManager.default.fileExists(atPath: dirtyPath), "Canceling deletion must preserve the worktree.")

        try deleteTaskFromContextMenu(dirtyTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(20), "The app should finish the confirmed delete and record success before the worktree check.") {
            (try? self.diagnosticEvents().contains { $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == dirtyID }) ?? false
        }
        try assert(!FileManager.default.fileExists(atPath: dirtyPath), "Confirmed deletion must remove the dirty managed worktree.")
        try assertCLIError(try runCLI(["task", "get", dirtyID], expectedStatus: 3), code: "not_found")
        try assert(try tasksFromBoardList().count == 0, "No task remains")
        try attach("deleted-task-removed-from-board")
    }

    // case-contract: test_claude_delete_stops_live_turn_immediately | Deleting a task whose Claude turn waits on an AskUserQuestion, and one whose Claude turn is running and ignores its interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Claude to interrupt a running turn, and force-stops the Claude Code process when the turn hasn't ended within the interrupt timeout, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the Claude process is gone, the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
    func test_claude_delete_stops_live_turn_immediately() throws {
        try exerciseDeleteDuringLiveTurns(provider: "claude")
    }

    // case-contract: test_codex_delete_stops_live_turn_immediately | Deleting a task whose Codex turn waits on a blocking question, and one whose Codex turn is running and ignores its turn/interrupt, removes the task within seconds instead of waiting for the agent: the delete declines the pending question, which ends that turn without force, asks Codex to interrupt a running turn, and, when the turn hasn't ended within the interrupt timeout, fails the turn in Playhouse without waiting for the shared app-server, and records task.delete.stopping_turn, task.delete.turn_force_killed and task.delete.turn_stopped. Afterwards the turn reservation is free, the task's worktree is removed, the daemon no longer reports the turn live, the stopped send ends, and no transcript rows come back, even after the app-server ends the stopped turn. A follow-up queued behind the running turn is removed with the task and never runs, and a send waiting for that turn fails with task_deleting instead of starting a turn. A second delete sent while the first runs shares its result and a later one reports not found. In the window the card leaves the board as soon as the delete is confirmed, and no error appears.
    func test_codex_delete_stops_live_turn_immediately() throws {
        try exerciseDeleteDuringLiveTurns(provider: "codex")
    }

    // case-contract: test_codex_app_server_that_never_listens_is_replaced_once | A Codex app-server Playhouse just started that keeps running but never listens on its socket within the connect window is stopped, its socket and manifest are removed, and one replacement is started: the send that hit it completes on the replacement, which is the one live Codex manifest and serves the next send without another launch, and the conversation shows the reply with no error. When the replacement never listens either, the send fails saying the app-server never started listening, both servers are stopped, and no Codex manifest is left behind.
    func test_codex_app_server_that_never_listens_is_replaced_once() throws {
        // Installs a fixture whose first socket server (or, for `-always`, every one) runs
        // without ever listening, and returns readers for its hung and recorded socket servers.
        func useStallingFixture(_ fixtureName: String) throws -> (stalled: () -> [Int], sockets: () -> [Int]) {
            codexFixtureExecutable = fixture.root.appendingPathComponent(fixtureName).path
            let stateDirectory = dataDirectory.appendingPathComponent("\(fixtureName)-state", isDirectory: true)
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            codexFixtureStateDirectory = stateDirectory
            let stalled = {
                ((try? String(contentsOf: stateDirectory.appendingPathComponent("\(fixtureName).stalled"), encoding: .utf8)) ?? "")
                    .split(whereSeparator: \.isNewline).compactMap { Int($0) }
            }
            let sockets = {
                ((try? self.jsonLines(stateDirectory.appendingPathComponent("\(fixtureName).app-servers"))) ?? [])
                    .filter { ($0["listen"] as? String)?.hasPrefix("unix://") == true }.compactMap { $0["pid"] as? Int }
            }
            return (stalled, sockets)
        }
        // Running and not a zombie: a stopped server is reaped by the daemon that started it.
        func isRunning(_ pid: Int) -> Bool {
            guard let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let nameEnd = line.lastIndex(of: ")") else { return false }
            return !["Z", "X"].contains(line[line.index(nameEnd, offsetBy: 2)])
        }
        func codexManifestPaths() -> [String] { agentManifests().filter { $0.kind == "codex" }.map(\.path.path).sorted() }
        func send(_ message: String) throws {
            try click(waitFor("message-composer", timeout: .seconds(10)))
            try type(message)
            try click(waitFor("send-message-button") { $0.enabled })
        }
        let environment = [
            "PLAYHOUSE_E2E_CODEX_SERVER_CONNECT_SECONDS": "5",
            "PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS": "3600",
        ]

        let (stalled, sockets) = try useStallingFixture("codex-fixture-single-server-stall-listen-success")
        _ = try runCLI(["task", "create", "--title", "Stalled Codex server", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "codex"], extraEnvironment: environment)
        let taskID = try taskID(named: "Stalled Codex server")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Stalled Codex server")
        try send("Reach a listening server.")
        try waitUntil(timeout: .seconds(40), "The window's send should finish on the replacement: \(sockets())") {
            sockets().count == 2 && (try? self.taskRecord(id: taskID)?["status"] as? String) != "In Progress"
        }
        try assert(try query("codex-chat-error") == nil, "The send that hit the hung server shows no error.")
        let servers = sockets()
        try assert(servers.count == 2, "The server that never listened is replaced once: \(servers)")
        let hung = try unwrap(servers.first, "hung server")
        let replacement = try unwrap(servers.last, "replacement server")
        try assert(stalled() == [hung], "The first server Playhouse started never listened: \(stalled())")
        try waitUntil(timeout: .seconds(10), "The server that never listened is stopped.") { !isRunning(hung) }
        try assert(isRunning(replacement), "The replacement keeps running.")
        let live = agentManifests().filter { $0.kind == "codex" && agentIsAlive($0.manifest["process"] as? [String: Any]) }
        try assert(live.compactMap { (($0.manifest["process"] as? [String: Any])?["pid"] as? NSNumber)?.intValue } == [replacement],
                   "The replacement is the one live Codex manifest.")
        let history = try cli(["conversation", "history", taskID], extraEnvironment: environment)
        let messages = history["messages"] as? [[String: Any]] ?? []
        try assert(messages.contains { $0["text"] as? String == "Reach a listening server." }, "The user's message is saved.")
        let reply = try unwrap(messages.last { $0["role"] as? String == "assistant" }?["text"] as? String, "The replacement answered.")
        try assert(!reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "The replacement's reply has text.")
        try waitUntil(timeout: .seconds(10), "The window shows the replacement's reply.") { try self.transcriptMessage(reply) != nil }
        try assert(try taskRecord(id: taskID)?["status"] as? String != "Blocked", "The send did not fail.")
        try attach("stalled-codex-server-1-window-send-on-replacement")

        func assistantReplies() throws -> Int {
            let messages = (try cli(["conversation", "history", taskID], extraEnvironment: environment))["messages"] as? [[String: Any]] ?? []
            return messages.filter { $0["role"] as? String == "assistant" }.count
        }
        // The first turn may also have answered Playhouse's outcome reminder, so the next send
        // is answered once the count grows past what it is now.
        let repliesBefore = try assistantReplies()
        try send("Reuse the replacement.")
        try waitUntil(timeout: .seconds(30), "The next send should be answered.") {
            try assistantReplies() > repliesBefore && (try? self.taskRecord(id: taskID)?["status"] as? String) != "In Progress"
        }
        try assert(try query("codex-chat-error") == nil, "The next send succeeds.")
        try assert(sockets().count == 2, "The next send reuses the replacement without another launch.")

        // Every server the next fixture starts hangs: the window shows why the send failed.
        terminateApp()
        let earlierManifests = codexManifestPaths()
        let (allStalled, allSockets) = try useStallingFixture("codex-fixture-single-server-stall-listen-always-success")
        _ = try runCLI(["task", "create", "--title", "Codex server that never listens", "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", "codex"])
        // The launch reads usage, then opening the task reads models. Let both requests finish
        // before counting the servers launched by the send.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try waitUntil(timeout: .seconds(40), "The launch usage read starts one replacement and stops both.") {
            let launched = allSockets()
            return launched.count == 2 && launched.allSatisfy { !isRunning($0) }
        }
        try openTask(named: "Codex server that never listens")
        try waitUntil(timeout: .seconds(40), "The model read starts one replacement and stops both.") {
            let launched = allSockets()
            return launched.count == 4 && launched.allSatisfy { !isRunning($0) }
        }
        let preparationServers = allSockets()
        try send("Never reaches a server.")
        let error = try waitFor("codex-chat-error", timeout: .seconds(40))
        let errorText = error.label + (error.value ?? "")
        try assert(errorText.contains("never started listening"), errorText)
        let failedServers = allSockets().filter { !preparationServers.contains($0) }
        try assert(failedServers.count == 2, "Playhouse starts one replacement and no more: \(failedServers)")
        try assert(allStalled() == preparationServers + failedServers, "Neither server ever listened.")
        for pid in failedServers {
            try waitUntil(timeout: .seconds(10), "Every server that never listened is stopped.") { !isRunning(pid) }
        }
        try assert(codexManifestPaths() == earlierManifests, "No Codex manifest is left behind.")
        try attach("stalled-codex-server-2-window-shows-never-listening-error")
        try attach("stalled-codex-server-3-never-listening-error-close-up", elementID: "codex-chat-error")
    }

    /// The visible half of the delete-during-live-turn cases, as the macOS `exerciseDeleteDuringLiveTurns`.
    private func exerciseDeleteDuringLiveTurns(provider: String) throws {
        let display = provider == "codex" ? "Codex" : "Claude"
        let scenarios: [(name: String, fixture: String, message: String)] = [
            ("question", provider == "codex" ? "codex-fixture-progress-question" : "claude-fixture-ui", "Ask a structured question."),
            ("running", provider == "codex" ? "codex-fixture-hold-interrupt" : "claude-fixture-ui", "Hold until stopped."),
        ]
        for (index, scenario) in scenarios.enumerated() {
            let executable = fixture.root.appendingPathComponent(scenario.fixture).path
            for suffix in [".interrupt-ready", ".interrupt-received", ".interrupt-release", ".turn-active", ".turn-release"] {
                try? FileManager.default.removeItem(atPath: executable + suffix)
            }
            if provider == "codex" {
                // Earlier cases share this fixture; its saved turns would renumber this turn's items.
                try? FileManager.default.removeItem(atPath: executable + ".history")
                // The Codex question fixture asks its question once this marker exists.
                if scenario.name == "question" { try Data("ask at once\n".utf8).write(to: URL(fileURLWithPath: executable + ".turn-release")) }
                codexFixtureExecutable = executable
            } else {
                // Under load the steps before the delete can outlast the fixture's default 30 s hold.
                try Data(Self.linuxFixtureHoldSeconds.utf8).write(to: URL(fileURLWithPath: executable + ".interrupt-hold-seconds"))
                claudeFixtureExecutable = executable
            }
            if index == 0 { try launchApp(defaultParent: fixture.parent.path) } else if provider == "codex" { try relaunchApp() }
            defer { try? Data("release\n".utf8).write(to: URL(fileURLWithPath: executable + ".interrupt-release")) }

            let title = "\(display) delete during \(scenario.name)"
            _ = try runCLI(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", fixture.primary.path, "--provider", provider])
            let taskID = try taskID(named: title)
            try openTask(named: title)
            try click(waitFor("message-composer", timeout: .seconds(10)))
            try type(scenario.message)
            try click(waitFor("send-message-button") { $0.enabled })
            if scenario.name == "question" {
                try waitUntil(timeout: .seconds(20), "The \(display) turn should wait on its question before the delete.") {
                    (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response"
                }
            } else {
                try waitUntil(timeout: .seconds(20), "The \(display) turn should be running before the delete.") {
                    FileManager.default.fileExists(atPath: executable + ".interrupt-ready")
                }
            }
            let live = try unwrap(try taskRecord(id: taskID), "live task")
            let worktreePath = try unwrap((live["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "worktree")
            try assert(FileManager.default.fileExists(atPath: worktreePath), "The turn should run in the task's own worktree.")
            try assert(conversationTurnLockIsHeld(taskID: taskID), "The live \(display) turn holds the task's turn reservation.")
            try attach("\(provider)-turn-live-\(scenario.name)-before-delete")
            try click(waitFor("back-to-board-button"))
            _ = try waitFor("board-title", timeout: .seconds(5))
            let card = "task-card-\(taskID.uppercased())"
            _ = try waitFor(card, timeout: .seconds(5))
            if scenario.name == "running" {
                // A follow-up queued behind the running turn is dropped with the task.
                _ = try runCLI(["conversation", "queue", taskID, "--message", "Queued before the delete."])
            }
            try deleteTaskFromContextMenu(title)
            let confirm = try waitFor("confirm-delete-task-button", timeout: .seconds(5))
            let confirmed = Date()
            try click(confirm)
            try waitForAbsence(card, timeout: .seconds(2))
            if scenario.name == "running" {
                // The daemon spends at least its interrupt timeout on a turn that ignores the
                // interrupt, so a card seen gone sooner left first, as does one seen gone while the
                // task still exists. Under load the accessibility reads alone can outlast both (a
                // batch run read the task only after the delete had ended): then the order can't be
                // told, and the 2 s absence wait above is what holds the card to leaving at once.
                let seen = Date().timeIntervalSince(confirmed)
                if seen >= Self.deleteInterruptTimeoutSeconds {
                    if (try? taskRecord(id: taskID)) == nil {
                        print("The card was seen gone \(String(format: "%.1f", seen)) s after the confirmation, after the delete ended; its order against the daemon's stop is not known.")
                    }
                }
            }
            try attach("\(provider)-card-leaves-board-\(scenario.name)")
            try waitUntil(timeout: .seconds(15), "Deleting a task with a live \(display) turn should finish within seconds instead of waiting for the agent.") {
                (try? self.diagnosticEvents().contains {
                    $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == taskID
                }) ?? false
            }
            try assertCLIError(try runCLI(["task", "get", taskID], expectedStatus: 3), code: "not_found")
            try waitUntil(timeout: .seconds(5), "The delete removes the turn's worktree.") { !FileManager.default.fileExists(atPath: worktreePath) }
            try assert(!conversationTurnLockIsHeld(taskID: taskID), "The stopped turn gives up the task's turn reservation.")
            let events = try diagnosticEvents().filter { $0["taskID"] as? String == taskID }.compactMap { $0["event"] as? String }
            try assert(events.contains("task.delete.stopping_turn"), "task.delete.stopping_turn should be recorded: \(events)")
            try assert(events.contains("task.delete.turn_stopped"), "task.delete.turn_stopped should be recorded: \(events)")
            if scenario.name == "running" {
                try assert(events.contains("task.delete.turn_force_killed"), "A turn that ignores its interrupt is force-stopped.")
            } else {
                try assert(!events.contains("task.delete.turn_force_killed"), "Declining the question ends the turn without force.")
            }
            try assert(!events.contains("task.delete.failed"), "The delete must not fail")
            if scenario.name == "running" {
                let queueFile = dataDirectory.appendingPathComponent("queued-conversation-messages.json")
                let queued = (try? JSONSerialization.jsonObject(with: Data(contentsOf: queueFile))) as? [String: Any] ?? [:]
                try assert(queued[taskID.uppercased()] == nil, "Deleting the task removes its queued follow-ups.")
                try assert(try diagnosticEvents().filter {
                    $0["event"] as? String == "conversation.send.accepted" && $0["taskID"] as? String == taskID
                }.count == 1, "The queued follow-up never runs as a turn of its own.")
            }
            // A spurious error from the stopped turn's teardown would arrive shortly after the delete.
            try assert(staysFalse(for: 2) { try query("dismiss-delete-error-button") != nil }, "A delete that stopped the turn should not show an error.")
            try assert(try query("name:OK") == nil, "A delete that stopped the turn should not show any error.")
            try assert(try query(card) == nil, "The deleted task's card stays off the board.")
            try attach("\(provider)-task-deleted-\(scenario.name)-no-error")
        }
    }

    // case-contract: test_task_delete_reports_real_worktree_failure_and_allows_retry | A real worktree-removal failure records the task title and task, thread, process, phase, and underlying error details, including bounded NSError user-info keys and values, without recording conversation text; the failed task and worktree remain available and deletion succeeds after the repository is restored.
    func test_task_delete_reports_real_worktree_failure_and_allows_retry() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)

        let brokenRepository = dataDirectory.appendingPathComponent("delete-failure-repository", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenRepository, withIntermediateDirectories: true)
        try runGit(brokenRepository, "init", "--initial-branch=main")
        try runGit(brokenRepository, "config", "user.name", "Playhouse UI Test")
        try runGit(brokenRepository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try "owned diagnostic fixture\n".write(to: brokenRepository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(brokenRepository, "add", "README.md")
        try runGit(brokenRepository, "commit", "-m", "Baseline")
        let failureTitle = "PRIVATE_DELETE_TITLE_\(String(UUID().uuidString.prefix(8)))"
        let failurePrompt = "PRIVATE_CONVERSATION_TEXT_\(String(UUID().uuidString.prefix(8)))"
        _ = try runCLI(["task", "create", "--title", failureTitle, "--prompt", "Fixture task description.", "--repo", brokenRepository.path])
        try openTask(named: failureTitle)
        try completeCurrentTaskWithFixtureAnswers(taskTitle: failureTitle, prompt: failurePrompt)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        let failureTask = try unwrap(taskRecord(named: failureTitle), "task")
        let failureID = try unwrap(failureTask["id"] as? String, "task ID")
        let failureRecord = try unwrap((failureTask["repositoryWorktrees"] as? [[String: Any]])?.first, "repository")
        let failureWorktree = try unwrap(failureRecord["worktreePath"] as? String, "worktree")
        let movedRepository = dataDirectory.appendingPathComponent("delete-failure-repository-restored-after-error", isDirectory: true)
        try FileManager.default.moveItem(at: brokenRepository, to: movedRepository)
        try deleteTaskFromContextMenu(failureTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        // The failure shows as the app's alert dialog naming the diagnostic log.
        let dismiss = try waitFor("dismiss-delete-error-button", timeout: .seconds(10))
        _ = try waitFor("alert-message", containing: "Diagnostics.jsonl", timeout: .seconds(5))
        let failureLog = try String(contentsOf: dataDirectory.appendingPathComponent("Diagnostics.jsonl"), encoding: .utf8)
        let failureEvents = try failureLog.split(whereSeparator: \.isNewline).compactMap {
            try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
        let failedDelete = try unwrap(failureEvents.first {
            $0["event"] as? String == "task.delete.failed" && $0["taskID"] as? String == failureID
        }, "task.delete.failed event")
        try assert(failedDelete["phase"] as? String == "worktree-removal", "phase: \(failedDelete)")
        try assert(failedDelete["taskStatus"] as? String == "Review", "taskStatus: \(failedDelete)")
        try assert((failedDelete["threadID"] as? String)?.isEmpty == false, "threadID: \(failedDelete)")
        for key in ["clientPID", "codexPID", "error0Domain", "error0Code", "error0UserInfoKeys", "error0UserInfoKeyCount", "error0UserInfo"] {
            try assert(failedDelete[key] as? String != nil, "\(key) should be recorded: \(failedDelete)")
        }
        try assert(failureLog.contains(failureTitle), "Diagnostics should record the task title to help identify the affected task.")
        try assert(!failureLog.contains(failurePrompt), "Diagnostics must not record conversation text.")
        try assert(FileManager.default.fileExists(atPath: failureWorktree), "A failed deletion must preserve the worktree for retry.")
        try assert(try taskRecord(id: failureID)?["id"] as? String == failureID, "A failed deletion must preserve the task for retry.")
        try click(dismiss)
        try waitForAbsence("dismiss-delete-error-button", timeout: .seconds(5))
        try FileManager.default.moveItem(at: movedRepository, to: brokenRepository)
        try deleteTaskFromContextMenu(failureTitle)
        try click(waitFor("confirm-delete-task-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(20), "Restoring the repository should allow the retry to complete and record success.") {
            (try? self.diagnosticEvents().contains { $0["event"] as? String == "task.delete.succeeded" && $0["taskID"] as? String == failureID }) ?? false
        }
        try assert(!FileManager.default.fileExists(atPath: failureWorktree), "Restoring the repository should allow deletion to be retried.")
        try assertCLIError(try runCLI(["task", "get", failureID], expectedStatus: 3), code: "not_found")
        try assert(try tasksFromBoardList().count == 0, "No task remains")
        try attach("failed-delete-retried-after-repository-recovery")
    }

    // case-contract: test_whole_screen_appearance | Dark and light appearance persist through the settings manager; an invalid appearance is refused without changing the saved theme, and an open window follows a saved change by itself. In both themes the app shows the same fixture on the board, in a task conversation and in standalone chat, and opens the Skills page, task repository popover, Settings, its Theme menu and its folder chooser; Settings labels its Theme pop-up from the far, leading edge of the pop-up's row and draws the on Sounds switch in the accent color. The Skills, Rules, and MCP tabs fit on one line. The board card has one 14-point inset. Text keeps macOS's line breaks, so the card title Document the export options and the sidebar's Monitors entry each fit on one line, and a card shows the creation date the CLI reports as a medium date in the user's locale, US English when none is set. In dark appearance it then seeds the shared board of the screen fixtures, a task in every column with an open epic, two labels and long titles, whose labels, open epic and daily and weekly schedules persist through the CLI, and shows that board, whose New Task bezel takes the board's tint (the workspace's #007ACC, not the system accent), the Done archive, the Scheduled Tasks popover empty and with both schedules, the Monitors popover, the task card menu, the Rename and Labels sheets, the Add to Epic picker, the Token Stats modal, the Plugins and Debug menus, the Chat row's hover hint Open the standalone chat (⇧⌘C, Shift+Ctrl+C on Linux), a Claude transcript's pending question and, once answered, the transcript from its first message with the markdown answer and inline tool calls, a running turn's Stop button with its glyph centered, New Task, whose closed provider pull-down is drawn in the board's tint, with its provider and model pickers, the Plugin Catalog and the Skills page's Rules and MCP tabs. Every menu, popover and hover hint is drawn with nothing black around its shape, the Scheduled Tasks popover points at its row with an arrow outlined like its border, the task card menu opens with its top leading corner at the pointer and each row leads with its icon before a title read from the leading edge; the Plugins and Debug menus open below their titles with their whole width on the screen (inside the window on Linux, which opens them from its app bar), the Plugins menu's Add Plugin Mode and Plugin Catalog titles start at one inset, and every built-in plugin row (Changes, Pull request mode, Pull requests, Agents info, Scheduled Tasks, Built-in Commands) leads with the icon plugin list reports, each one the app bundles a Linux glyph for; and the Chat row's hover hint opens just below the pointer with its leading edge a little before it, inside the window's leading edge. The desktop's own theme changes none of this: the Plugins and Debug menus' titles share one height, drawn in the appearance's label color on Linux, whose app bar draws them, and on Linux, under a desktop GTK theme unlike GTK's own, the board, Settings, its Theme menu and the repository popover show none of the theme's colors. The Done archive offers no pull request for a done task without a repository, a task given a repeating schedule leaves the board and its epic, and the Scheduled Tasks popover shows each next run on the 24-hour clock, as its rule does.
    func test_whole_screen_appearance() throws {
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-screens")
        // The desktop names a GTK theme unlike GTK's own; the app's colors must not take any of it.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: try installDesktopThemeProbe())
        let title = "Review import performance"
        try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--repo", fixture.primary.path])
        try createTaskFixture(title: "Document the export options", roots: [])
        let window = try mainWindowID()
        // Keep the right-aligned repository popover within the app capture. GTK slides it
        // inward at the display edge, which here is also the right edge of the main window.
        try command("/usr/bin/xdotool", ["windowsize", "--sync", window, "1680", "900"])
        try command("/usr/bin/xdotool", ["windowmove", "--sync", window, "240", "100"])

        /// Text keeps one line where macOS's system font gives it one (the bundled font with SF
        /// Pro's metrics), and a card shows its creation date as macOS's medium date: US English,
        /// as the test display sets no locale.
        func assertLineBreaksAndDate() throws {
            let documentID = try taskID(named: "Document the export options")
            let documentTitle = try waitForStableFrame("task-title-\(documentID)")
            try assert(documentTitle.height <= 24, "The card title Document the export options fits on one line: \(documentTitle.bounds)")
            let monitors = try waitFor("monitors-sidebar")
            try assert(monitors.height <= 40, "The sidebar's Monitors entry fits on one line: \(monitors.bounds)")
            let createdAt = try unwrap((try taskRecord(id: documentID)?["createdAt"] as? String)
                .flatMap { ISO8601DateFormatter().date(from: $0) }, "the task's creation date")
            let expected = createdAt.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "en_US")))
            let shown = pluginText(try waitFor("task-created-time-\(documentID)"))
            try assert(shown == expected, "The card shows its creation date as a medium date, \(expected): \(shown)")
        }

        for theme in ["dark", "light"] {
            func capture(_ surface: String) throws {
                try attach("screen-\(surface)-\(theme)", windowID: window)
            }

            try cli(["settings", "set-appearance", theme])
            try keys("ctrl+comma")
            _ = try waitFor("appearance-picker", timeout: .seconds(10)) {
                ($0.value ?? "").lowercased() == theme || self.pluginText($0).lowercased() == theme
            }
            try moveMouseAway()
            // The Theme row: its label at the leading edge, the pop-up at the trailing one, and the
            // on Sounds switch in the accent color.
            let picker = try waitFor("appearance-picker")
            let themeLabel = try unwrap(try queryAll("name:Theme").first { $0.width > 0 && $0.right <= picker.left },
                                        "the Theme row's label")
            try assert(abs(themeLabel.midY - picker.midY) <= 6, "Theme and its pop-up share a row: \(themeLabel.bounds) vs \(picker.bounds)")
            try assert(picker.left - themeLabel.right > 150, "Theme and its pop-up sit at the row's two edges: \(themeLabel.bounds) vs \(picker.bounds)")
            let soundsShare = try accentShare(of: waitFor("status-sounds-toggle"))
            try assert(soundsShare > 0.02, "The on Sounds switch is drawn in the accent color (\(soundsShare)).")
            try capture("settings")
            try click(waitFor("appearance-picker"))
            _ = try waitFor("name:\(theme == "dark" ? "Light" : "Dark")")
            try capture("theme-menu")
            try keys("Escape")
            try moveMouseAway()
            try click(revealInSettingsForm("choose-default-parent-folder-button"))
            _ = try waitForStableFrame("name:Cancel", timeout: .seconds(10))
            try capture("settings-folder-sheet")
            try click(waitFor("name:Cancel"))
            try click(waitFor("close-workspace-settings"))
            try waitForAbsence("appearance-picker")
            let taskID = try taskID(named: title)
            let card = try waitForStableFrame("task-card-\(taskID)")
            let cardTitle = try waitFor("task-title-\(taskID)")
            try assert(abs(cardTitle.left - card.left - 14) <= 2, "The task title has one card inset: \(cardTitle.bounds) vs \(card.bounds)")
            try moveMouseAway()
            let gray = theme == "dark" ? 30 : 255
            try assertPixel(of: waitFor("board-columns-scroll-view"), normalizedX: 0.02, normalizedY: 0.5,
                            rgb: (gray, gray, gray), accuracy: 8)
            try capture("board")
            try assertAppBarMenuTitles(theme: theme)
            for surface in ["settings", "theme-menu", "board"] { try assertNoDesktopThemeColors(in: "screen-\(surface)-\(theme)") }
            try assertLineBreaksAndDate()

            try openTask(named: title)
            _ = try waitForStableFrame("message-composer")
            try moveMouseAway()
            try capture("task-conversation")
            try click(waitFor("conversation-repository-badge-primary"))
            _ = try waitFor("conversation-repository-branch-from-value", timeout: .seconds(10)) {
                self.accessibleLabelOrValue(of: $0) == "main"
            }
            _ = try waitForStableFrame("conversation-repository-branch-from-value")
            try capture("repository-popover")
            try assertNoDesktopThemeColors(in: "screen-repository-popover-\(theme)")
            try keys("Escape")
            try waitForAbsence("conversation-repository-branch-from-value")
            try moveMouseAway()
            try openSkillsPage()
            let kinds = try waitForStableFrame("skills-kind-picker")
            try assert(kinds.height <= 34, "The Skills, Rules, and MCP labels fit on one line: \(kinds.bounds)")
            try moveMouseAway()
            try capture("skills")
            try click(waitFor("skills-back-button"))
            try waitForAbsence("skills-page")
            try click(waitFor("back-to-board-button"))
            _ = try waitFor("board-title")

            try openStandaloneChatSidebar()
            _ = try waitForStableFrame("chat-sidebar")
            try moveMouseAway()
            try capture("standalone-chat")
            try click(waitFor("chat-sidebar-button"))
            try waitForAbsence("chat-sidebar")
            try assert(try cli(["settings", "get"])["appearance"] as? String == theme, "The appearance persists across navigation.")
        }

        try cli(["settings", "set-appearance", "dark"])
        // The board's canvas shows the app is dark again before the dark-only captures.
        try waitUntil(timeout: .seconds(10), "The window turns dark again.") {
            (try? self.assertPixel(of: self.waitFor("board-columns-scroll-view"), normalizedX: 0.02, normalizedY: 0.5,
                                   rgb: (30, 30, 30), accuracy: 8)) != nil
        }
        try captureScreenFixtures(claude: claude, window: window)
    }

    /// The screens, modals and menus `test_whole_screen_appearance` shows in dark appearance only,
    /// on the shared board fixture of `scripts/screen-snapshots/fixtures.json`, as the macOS
    /// `captureScreenFixtures`, in the same order. Window captures take the main window and what
    /// is presented over it; element captures crop one element, menu or tooltip at its own size.
    private func captureScreenFixtures(claude: URL, window: String) throws {
        func capture(_ surface: String) throws { try attach("screen-\(surface)-dark", windowID: window) }
        func captureElement(_ name: String, _ id: String) throws { try attach("\(name)-dark", elementID: id) }
        /// Crops a screen rectangle (x, y, width, height): a GTK menu, popover or tooltip is a window of its own.
        func captureBounds(_ name: String, _ bounds: [Int]?) throws {
            try attachScreenRegion(try unwrap(bounds, "\(name) should be on screen"), named: "\(name)-dark")
        }
        func seed(_ title: String) throws -> String {
            try createTaskFixture(title: title, roots: [])
            return try taskID(named: title)
        }
        func rightClickCard(_ id: String, opening item: String) throws -> AccessibleElement {
            try moveMouseAway()
            try rightClick(waitFor("task-card-\(id)"))
            return try waitFor(item, timeout: .seconds(5))
        }
        func settle() throws {
            try moveMouseAway()
            Thread.sleep(forTimeInterval: 0.5)
        }
        // A board with a task in every column, an open epic, labels and long titles.
        let longTitle = try seed("Migrate the settings storage to the new schema and keep every saved preference readable by older builds")
        let shortcuts = try seed("Add keyboard shortcuts for column navigation")
        let illustration = try seed("Polish the empty board illustration")
        let profile = try seed("Profile the transcript renderer")
        let cache = try seed("Cache repository suggestions per folder")
        let wording = try seed("Confirm the release notes wording")
        let resize = try seed("Fix the flaky sidebar resize")
        let spacing = try seed("Tighten the composer's line height and spacing so long drafts scroll without jumping")
        let colors = try seed("Ship the label colors")
        try seedTaskStatus("In Progress", taskIDs: [profile, cache])
        try seedTaskStatus("Waiting Response", taskIDs: [wording])
        try seedTaskStatus("Review", taskIDs: [resize, spacing])
        try seedTaskStatus("Done", taskIDs: [colors])
        try cli(["label", "create", "--name", "Storage", "--task", longTitle, "--task", profile])
        try cli(["label", "create", "--name", "Needs design", "--task", illustration, "--task", spacing])
        let epic = try unwrap(try cli(["epic", "create", "--title", "Board polish", "--task", shortcuts, "--task", illustration])["id"] as? String, "epic")
        try cli(["epic", "expand", epic])
        _ = try waitFor("task-card-\(profile)", timeout: .seconds(10))
        _ = try waitFor("epic-progress-\(epic)", timeout: .seconds(10))
        _ = try waitFor("task-label-tag-\(spacing.uppercased())-0", timeout: .seconds(10))
        _ = try waitForStableFrame("task-card-\(profile)")
        try settle()
        try capture("board-busy")
        try captureElement("element-task-card", "task-card-\(profile)")
        try captureElement("element-new-task-button", "new-task-button")
        let newTaskShare = try accentShare(of: waitFor("new-task-button"))
        try assert(newTaskShare > 0.4, "New Task's bezel is the board's tint (\(newTaskShare)).")
        let newTaskBlue = try accentMean(of: waitFor("new-task-button"))?.2 ?? 0
        try assert(abs(newTaskBlue - 204) <= 15, "The board's tint is the workspace's blue (#007ACC), not the system accent (blue \(newTaskBlue)).")
        try captureElement("element-chat-row", "chat-sidebar-button")
        try captureElement("element-done-archive-icon", "done-archive-button")
        // A Backlog card, whose Send arrow keeps its place without heightening its time row; the
        // Waiting Response card, opaque over its column's tint; and the Codex account, shortened in the middle.
        try captureElement("element-backlog-card", "task-card-\(try taskID(named: "Document the export options"))")
        try captureElement("element-waiting-card", "task-card-\(wording)")
        try captureElement("element-agents-account", "agents-info-codex-account")

        // The task card's menu and the sheets it opens. As on macOS, it opens with its top leading
        // corner at the pointer, each row leads with its icon before a title read from the leading
        // edge, and nothing around it is drawn black.
        let rename = try rightClickCard(profile, opening: "rename-task-menu-item")
        let contextMenu = try unwrap(try popoverWindowBounds(containing: rename), "The task card menu should be on screen.")
        let pointer = try waitFor("task-card-\(profile)")
        try assert(abs(contextMenu[0] - pointer.midX) <= 10 && abs(contextMenu[1] - pointer.midY) <= 10,
                   "The card menu \(contextMenu) should open with its top leading corner at the pointer (\(pointer.midX), \(pointer.midY)).")
        let renameRow = try popupPixels(contextMenu, bands: [(rename.top, rename.bottom)])
        try assertNoBlackCorners(renameRow.corners, "The task card menu")
        let renameInk = try unwrap(renameRow.runs.first, "the Rename row's ink")
        try assert(renameInk.count >= 2 && (10...28).contains(renameInk[0]) && (32...48).contains(renameInk[1]),
                   "The Rename row should show its icon 10–28 points in, then its title 32–48 points in, as on macOS: \(renameInk)")
        try captureBounds("task-context-menu", contextMenu)
        try captureElement("element-menu-row", "rename-task-menu-item")
        try click(rename)
        _ = try waitFor("rename-task-title-field", timeout: .seconds(5))
        try settle()
        try capture("rename-sheet")
        try keys("Escape")
        try waitForAbsence("rename-task-title-field")
        try click(rightClickCard(profile, opening: "edit-task-labels-menu-item"))
        _ = try waitForStableFrame("task-labels")
        try settle()
        try capture("labels-sheet")
        try click(waitFor("task-labels-close"))
        try waitForAbsence("task-labels")
        try click(rightClickCard(profile, opening: "move-task-to-epic-menu-item"))
        _ = try waitForStableFrame("epic-picker")
        try settle()
        try capture("add-to-epic")
        try click(waitFor("epic-picker-close"))
        try waitForAbsence("epic-picker")
        try click(rightClickCard(profile, opening: "token-stats-task-menu-item"))
        _ = try waitForStableFrame("token-stats-empty", timeout: .seconds(10))
        try settle()
        try capture("token-stats")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-empty")

        // The board's panels and popovers.
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-task-\(colors.uppercased())", timeout: .seconds(10))
        _ = try waitForStableFrame("done-archive-panel")
        try settle()
        try capture("done-archive")
        try click(waitFor("close-done-archive-button"))
        try waitForAbsence("done-archive-panel")
        try openScheduledTasksPopover()
        let emptySchedules = try waitFor("scheduled-tasks-empty", timeout: .seconds(10))
        try settle()
        try capture("scheduled-popover-empty")
        let schedulesPopover = try unwrap(try popoverWindowBounds(containing: emptySchedules), "The Scheduled Tasks popover should be on screen.")
        // Its lower corners (its top rises past the window, over the screen's own background) and
        // the window beside its arrow show what lies under it, never black.
        try assertNoBlackCorners(Array(try popupPixels(schedulesPopover).corners.suffix(2)), "The Scheduled Tasks popover")
        // Its arrow points at the row, outlined like its border, just past the row's trailing edge.
        let entry = try waitFor("plugin-entry-scheduled-tasks")
        let arrow = try popupPixels([entry.right + 1, entry.midY - 4, 8, 9]).peak
        try assert(arrow >= 60, "The Scheduled Tasks popover's arrow should point at its row, outlined: brightest channel \(arrow)")
        // The arrow keeps the popover's body off the row; without it the body sits against the row.
        let schedulesSurface = try waitFor("plugin-surface-scheduled-tasks")
        try assert(schedulesSurface.left - entry.right >= 12,
                   "The Scheduled Tasks popover's arrow should keep its body off the row: \(schedulesSurface.bounds) beside \(entry.bounds)")
        let besideArrow = try [entry.midY - 13, entry.midY + 9].map { try popupPixels([entry.right + 2, $0, 4, 4]).peak }
        try assertNoBlackCorners(besideArrow, "The Scheduled Tasks popover beside its arrow")
        try closeScheduledTasksPopover()
        try cli(["schedule", "set", longTitle, "--prompt", "Summarize the day.", "--repeat", "daily", "--time", "09:00", "--title", "Daily summary"])
        try cli(["schedule", "set", shortcuts, "--prompt", "Write the weekly report.", "--repeat", "weekly", "--weekday", "fri", "--time", "17:15", "--title", "Weekly report"])
        try openScheduledTasksPopover()
        _ = try waitFor("scheduled-task-row-\(longTitle.uppercased())", timeout: .seconds(10))
        _ = try waitFor("scheduled-task-row-\(shortcuts.uppercased())", timeout: .seconds(10))
        _ = try waitForStableFrame("plugin-surface-scheduled-tasks")
        try settle()
        try capture("scheduled-popover")
        try closeScheduledTasksPopover()
        try click(waitFor("monitors-sidebar"))
        _ = try waitFor("monitor-new", timeout: .seconds(10))
        _ = try waitFor("monitors-empty", timeout: .seconds(5))
        try settle()
        try capture("monitors-popover")
        try keys("Escape")
        try waitForAbsence("monitor-new")

        // The app bar's Plugins and Debug menus, macOS's menu bar menus.
        for (title, button, row) in [("plugins", "plugins-menu", "open-plugin-catalog"), ("debug", "debug-menu", "debug-highlight-native-atoms")] {
            try movePointerOutsideWindow()
            try click(waitFor(button))
            let item = try waitFor(row, timeout: .seconds(5))
            let menu = try unwrap(try popoverWindowBounds(containing: item), "The \(title) menu should be on screen.")
            // It opens below its title with its whole width inside the window (macOS's menu bar
            // menus stay on the screen), and nothing around it is drawn black.
            let window = try windowBounds(), titleBottom = try waitFor(button).bottom
            try assert(menu[0] >= window[0] && menu[0] + menu[2] <= window[0] + window[2] && menu[1] >= titleBottom - 2,
                       "The \(title) menu \(menu) should open below its title inside the window \(window).")
            // Captured before the row checks below, so a failing row leaves the menu's picture.
            try captureBounds("\(title)-menu", menu)
            if title == "plugins" {
                // Add Plugin Mode and Plugin Catalog read from one inset, as on macOS.
                // Every built-in plugin's row leads with its icon, then its title: the plugins name SF
                // Symbols, each one the app bundles a glyph for.
                let plugins = ["changes", "pull-request-mode", "pull-requests", "agents-info", "scheduled-tasks", "built-in-commands"]
                let rows = try (["plugins-menu-add-mode", "open-plugin-catalog"] + plugins.map { "plugins-menu-plugin-\($0)" }).map { try waitFor($0) }
                let pixels = try popupPixels(menu, bands: rows.map { ($0.top, $0.bottom) })
                try assertNoBlackCorners(pixels.corners, "The Plugins menu")
                let insets = pixels.runs.prefix(2).map { $0.first ?? -1 }
                try assert(insets.allSatisfy { (12...22).contains($0) } && abs(insets[0] - insets[1]) <= 2,
                           "Add Plugin Mode and Plugin Catalog should start 12–22 points in, at one inset: \(insets)")
                for (index, id) in plugins.enumerated() {
                    let plugin = pixels.runs[index + 2]
                    try assert(plugin.count >= 2 && (12...22).contains(plugin[0]) && (32...44).contains(plugin[1]),
                               "The \(id) plugin row should show its icon 12–22 points in, then its title 32–44 points in: \(plugin)")
                }
            }
            try keys("Escape")
            try waitForAbsence(row, timeout: .seconds(5))
        }

        // The Chat row's tooltip.
        try assertNativeHelpText(for: "chat-sidebar-button", equals: "Open the standalone chat (Shift+Ctrl+C)")
        let chatRow = try waitFor("chat-sidebar-button")
        let tooltip = try unwrap(try visibleTooltipWindow(near: chatRow), "The Chat row's tooltip should be on screen.")
        // As a macOS help tag: just below the pointer with its leading edge a little before it
        // (GTK centers a tooltip under its widget), inside the window's leading edge.
        let windowLeft = try windowBounds()[0]
        var mouse: [String: Int] = [:]
        for line in String(decoding: try command("/usr/bin/xdotool", ["getmouselocation", "--shell"]), as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "=")
            if parts.count == 2 { mouse[String(parts[0])] = Int(parts[1]) }
        }
        let pointerX: Int = try unwrap(mouse["X"], "the pointer's x")
        let pointerY: Int = try unwrap(mouse["Y"], "the pointer's y")
        // The tooltip opens where the pointer was when its delay ran out, at any of the points
        // `assertNativeHelpText` moves through (35–65% across the row), not only the last one.
        let hoverSpan = (chatRow.left + chatRow.width * 35 / 100)...(chatRow.left + chatRow.width * 65 / 100)
        try assert(tooltip[0] >= windowLeft && (pointerY...pointerY + 32).contains(tooltip[1])
                   && (min(pointerX, hoverSpan.lowerBound) - 32...max(pointerX, hoverSpan.upperBound) + 4).contains(tooltip[0]),
                   "The Chat row's tooltip \(tooltip) should open just below and before the pointer (\(pointerX), \(pointerY)), inside the window's leading edge.")
        let tooltipPixels = try popupPixels(tooltip)
        try assertNoBlackCorners(tooltipPixels.corners, "The Chat row's tooltip")
        // Its text is near white on its dark gray, as a macOS help tag's.
        try assert(tooltipPixels.peak >= 225, "The Chat row's tooltip text should be near white: brightest channel \(tooltipPixels.peak)")
        try captureBounds("chat-tooltip", tooltip)
        try settle()

        // A transcript: a user message, the agent's markdown and tool calls, then its question.
        let transcript = try unwrap(try cli(["task", "create", "--title", "Summarize the release checklist", "--prompt", "Fixture task description.",
                                             "--root", fixture.primary.path, "--provider", "claude"])["id"] as? String, "transcript task")
        try openTask(named: "Summarize the release checklist")
        try sendTranscriptPrompt("Please show-tool-calls-inline.")
        try waitUntil(timeout: .seconds(40), "The tool-call turn should finish with its answer.") {
            let messages = try self.cli(["conversation", "history", transcript])["messages"] as? [[String: Any]] ?? []
            return messages.contains { $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer" }
        }
        _ = try waitFor("send-message-button", timeout: .seconds(20))
        try sendTranscriptPrompt("Ask a structured question.")
        _ = try waitForStableFrame("conversation-user-input-request", timeout: .seconds(20))
        try settle()
        try capture("transcript")
        // The short message's bubble spans the transcript's 620-point message column.
        let bubble = try waitFor("user-message-*", containing: "Ask a structured question.", timeout: .seconds(10))
        try captureElement("element-user-bubble", try unwrap(bubble.id, "the question's bubble"))
        // Answering ends the turn; then the whole conversation reads from its first message.
        try selectQuestionOption(identifier: "ai-question-option-question-1-Blue")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        try waitForAbsence("conversation-user-input-request", timeout: .seconds(10))
        // Stop is hidden while a question waits, so the provider's runtime tells when the turn ends.
        try waitUntil(timeout: .seconds(30), "The answered question ends the turn.") {
            guard let runtime = try? self.cli(["conversation", "runtime"]),
                  let session = (try? self.cli(["task", "get", transcript]))?["claudeSessionID"] as? String else { return false }
            return !(runtime["activeThreadIDs"] as? [String] ?? []).contains(session)
        }
        _ = try waitFor("send-message-button", timeout: .seconds(10))
        try waitForAbsence("pause-response-button", timeout: .seconds(10))
        try assert(try revealWholeTranscript(), "The whole transcript should load.")
        for _ in 0..<20 {
            guard try transcriptBubbles(containing: "Please show-tool-calls-inline.").isEmpty else { break }
            try scroll(over: waitFor("conversation-scroll-view"), clicks: -10)
            Thread.sleep(forTimeInterval: 0.2)
        }
        try scroll(over: waitFor("conversation-scroll-view"), clicks: -20)
        Thread.sleep(forTimeInterval: 0.3)
        try assert(try transcriptBubbles(containing: "Please show-tool-calls-inline.").first != nil, "The first user message should scroll into view.")
        try settle()
        try capture("transcript-history")
        try backToBoard()

        // The composer while a turn runs, with its Stop button.
        try Data("120".utf8).write(to: URL(fileURLWithPath: claude.path + ".interrupt-hold-seconds"))
        try cli(["task", "create", "--title", "Hold the screens turn", "--prompt", "Fixture task description.",
                 "--root", fixture.primary.path, "--provider", "claude"])
        try openTask(named: "Hold the screens turn")
        try sendTranscriptPrompt("Hold until stopped.")
        try waitUntil(timeout: .seconds(20), "The held turn starts.") {
            FileManager.default.fileExists(atPath: claude.path + ".interrupt-ready")
        }
        let stop = try waitForStableFrame("pause-response-button", timeout: .seconds(10))
        try settle()
        try capture("running-turn")
        try captureElement("element-stop-button", "pause-response-button")
        let glyph = try unwrap(try brightCentroid(of: stop), "the Stop button's glyph")
        try assert(abs(glyph.x - 0.5) <= 0.1 && abs(glyph.y - 0.5) <= 0.1, "The stop glyph is centered in its button: \(glyph)")
        try click(stop)
        try waitUntil(timeout: .seconds(10), "Stop reaches the held turn.") {
            FileManager.default.fileExists(atPath: claude.path + ".interrupt-received")
        }
        try Data().write(to: URL(fileURLWithPath: claude.path + ".interrupt-release"))
        _ = try waitFor("send-message-button", timeout: .seconds(15))
        try backToBoard()

        // New Task, with the composer's provider and model pickers.
        try openNewTaskConversation()
        try settle()
        try capture("new-task")
        // The closed provider pull-down's title and chevron take the board's tint.
        let providerShare = try accentShare(of: waitFor("conversation-provider-menu"))
        try assert(providerShare > 0.02, "The provider pull-down is drawn in the board's tint (\(providerShare)).")
        try click(waitFor("conversation-provider-menu"))
        try captureBounds("provider-picker", popoverWindowBounds(containing: waitFor("conversation-provider-claude", timeout: .seconds(5))))
        try keys("Escape")
        try waitForAbsence("conversation-provider-claude", timeout: .seconds(5))
        try click(waitFor("model-picker-menu"))
        let slider = try waitForStableFrame("model-effort-slider")
        try captureBounds("model-picker", popoverWindowBounds(containing: slider))
        try click(waitFor("model-picker-menu"))
        try waitForAbsence("model-effort-slider", timeout: .seconds(5))
        try backToBoard()

        // The Plugin Catalog: a page of the main window on GTK, its own window on macOS.
        try clickPluginsMenuItem("Plugin Catalog")
        _ = try waitFor("plugin-catalog-atom-Stack", timeout: .seconds(10))
        try settle()
        // An element crop: the page fills the main window here, and macOS crops the catalog's own window.
        try attach("plugin-catalog-dark", windowID: window)
        try click(waitFor("close-plugin-catalog"))
        try waitForAbsence("plugin-catalog-atom-Stack", timeout: .seconds(10))

        // The Skills page's Rules and MCP tabs, opened from a task as a person does.
        try openTask(named: "Review import performance")
        try openRulesPage()
        try settle()
        try capture("skills-rules")
        try selectSkillsTab("MCP", picker: "skills-kind-picker")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        try waitForAbsence("mcp-loading", timeout: .seconds(10))
        try settle()
        try capture("skills-mcp")
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page")
        try backToBoard()
    }

    // case-contract: test_default_parent_settings_read_write_clear_and_validation | The default parent can be read, changed, cleared, and an unavailable path is rejected; a fresh CLI read and repository discovery use the persisted parent. Dark and Light appearance choices persist, the removed PR conflict preference is absent from CLI/XPC and Settings, and appearance changes update the open Settings picker. Clearing the default parent does not change roots already saved on a task. Launching with no folder set opens the Suggestions from prompt, which asks for the folder that holds the user's Git repositories and can't be dismissed: it has no Not Now or close button and Escape leaves it open. Cancelling its folder panel returns to the prompt, and choosing a folder there saves it as the default parent and closes it. With the folder cleared again, no root notice sits above the composer, and a send or a schedule without a folder reopens the prompt, keeping the message as the draft and saving no schedule. Changing the suggestion folder from a conversation's repository picker reopens the picker on the new folder, and it never lists the previous folder's repositories, not even while the new list loads.
    func test_default_parent_settings_read_write_clear_and_validation() throws {
        keepsSuggestionsFolderPrompt = true
        try launchApp(defaultParent: nil)
        let initialSettings = try runCLI(["settings", "get"])["result"] as? [String: Any]
        try assert(initialSettings?["defaultParentFolder"] as? String == nil, "No folder is set at first")
        // A launch with no folder asks where the repositories are.
        let promptTitle = try waitFor("suggestions-folder-prompt-title", timeout: .seconds(10))
        func chooseFolderInPrompt() throws {
            try click(waitFor("suggestions-folder-prompt-choose-button"))
            try chooseFolder(fixture.parent, confirmationButton: "Use This Folder")
            try waitForAbsence("suggestions-folder-prompt-title", timeout: .seconds(10))
        }
        try assert(pluginText(promptTitle) == "Where do your repositories live?", "The prompt title: \(pluginText(promptTitle))")
        try assert(try query("name:Suggestions from") == nil, "The prompt's question is its only title.")
        let promptMessage = try waitFor("suggestions-folder-prompt-message")
        try assert(pluginText(promptMessage).contains("holds all of your Git repositories"), "The prompt should explain which folder to choose.")
        // The prompt can't be dismissed: it offers only Choose Folder…, and Escape leaves it open.
        try assert(try query("suggestions-folder-prompt-later-button") == nil, "The prompt has no Not Now button.")
        try assert(try query("suggestions-folder-prompt-close") == nil, "The prompt has no close button.")
        try assert(try query("suggestions-folder-prompt-choose-button") != nil, "The prompt offers Choose Folder…")
        let promptButtons = try queryInside("suggestions-folder-prompt", role: "button").filter { $0.width > 0 }
        try assert(promptButtons.count == 1, "Choose Folder… is the prompt's only button: \(promptButtons)")
        try attach("launch-asks-for-suggestions-folder")
        try attach("suggestions-folder-prompt-choose-only", elementID: "suggestions-folder-prompt")
        try keys("Escape")
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("suggestions-folder-prompt-title") != nil, "Escape should leave the prompt open.")
        // Cancelling the folder panel comes back to the prompt.
        try click(waitFor("suggestions-folder-prompt-choose-button"))
        _ = try waitFor("name:Use This Folder", timeout: .seconds(10))
        // A GTK button and its label both carry the name; one panel has one outermost match.
        let acceptMatches = try queryAll("name:Use This Folder").filter { $0.width > 0 }
        let panels = acceptMatches.filter { match in
            !acceptMatches.contains { $0.bounds != match.bounds && $0.left <= match.left && $0.top <= match.top && $0.right >= match.right && $0.bottom >= match.bottom }
        }
        try assert(Set(panels.map(\.bounds)).count == 1, "Choose Folder… opens one folder panel: \(acceptMatches)")
        try click(waitFor("name:Cancel"))
        try waitForAbsence("name:Use This Folder", timeout: .seconds(10))
        _ = try waitFor("suggestions-folder-prompt-title", timeout: .seconds(5))
        try chooseFolderInPrompt()
        try assert((try runCLI(["settings", "get"])["result"] as? [String: Any])?["defaultParentFolder"] as? String == fixture.parent.path,
                   "Choosing a folder in the prompt saves it as the default parent.")
        _ = try runCLI(["settings", "clear-parent"])
        try openNewTaskConversation()
        try assert(try tasksFromBoardList().count == 1, "New Task should create its pending conversation before folder discovery.")
        try assert(try query("repository-root-required-notice") == nil, "No root notice sits above the composer.")
        try assert(try query("set-conversation-repository-root-button") == nil, "No root button")
        // A send with no folder asks for one instead of sending.
        let draft = "Needs a suggestions folder first."
        try click(waitFor("message-composer"))
        try type(draft)
        _ = try waitFor("message-composer") { $0.label == draft }
        try assert(try waitFor("send-message-button").enabled, "Send stays available; it asks for the folder.")
        try click(waitFor("send-message-button"))
        _ = try waitFor("suggestions-folder-prompt-title", timeout: .seconds(5))
        try assert(try waitFor("message-composer").label == draft, "The message waits in the composer while the folder is chosen.")
        let draftTaskID = try unwrap(try tasksFromBoardList().first?["id"] as? String, "draft task")
        // Scheduling without a folder asks for it too, and saves no schedule.
        try chooseFolderInPrompt()
        _ = try runCLI(["settings", "clear-parent"])
        try click(waitFor("schedule-task-button", timeout: .seconds(10)))
        _ = try waitFor("schedule-hint", timeout: .seconds(5))
        try click(waitFor("schedule-done-button"))
        try waitForAbsence("schedule-hint", timeout: .seconds(10))
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.label == "Schedule task" || $0.name == "Schedule task" }
        try click(waitFor("send-message-button"))
        _ = try waitFor("suggestions-folder-prompt-title", timeout: .seconds(5))
        try assert(try taskRecord(id: draftTaskID)?["schedule"] as? [String: Any] == nil, "A schedule refused for want of a folder isn't saved.")
        try chooseFolderInPrompt()
        try click(waitFor("schedule-task-button", timeout: .seconds(10)))
        _ = try waitFor("schedule-hint", timeout: .seconds(5))
        try click(waitFor("schedule-remove-button"))
        try waitForAbsence("schedule-hint", timeout: .seconds(10))
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.label == "Send message" || $0.name == "Send message" }
        try assert(try query("conversation-repository-search") == nil, "Choosing the folder should leave the repo picker closed.")
        try click(waitFor("message-composer"))
        try keys("ctrl+a", "Delete")
        try click(waitFor("add-conversation-repository-button"))
        _ = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(5), "The selected parent folder should be visible through a fresh CLI/XPC read.") {
            ((try? self.runCLI(["settings", "get"]))?["result"] as? [String: Any])?["defaultParentFolder"] as? String == self.fixture.parent.path
        }
        let changeSuggestionParent = try waitFor("choose-repository-suggestion-parent-button", timeout: .seconds(5))
        try assert(changeSuggestionParent.label.lowercased().contains("change") || (changeSuggestionParent.value ?? "").lowercased().contains("change")
                   || pluginText(changeSuggestionParent).lowercased().contains("change"),
                   "The picker should keep a Change parent action: \(changeSuggestionParent)")
        try click(changeSuggestionParent)
        // The panel opens in the current folder, which holds alternate-parent: a path ending in
        // "/" would navigate into it and GTK would then pick its first subfolder, so the folder
        // itself is named.
        let accept = try waitFor("name:Use This Folder", timeout: .seconds(10))
        try setClipboard(fixture.alternateParent.standardizedFileURL.path)
        try keys("ctrl+l")
        Thread.sleep(forTimeInterval: 0.3)
        try keys("ctrl+a", "ctrl+v")
        Thread.sleep(forTimeInterval: 1)
        try click(accept)
        try waitForAbsence("name:Use This Folder", timeout: .seconds(10))
        // Change… closes the picker for the folder panel and reopens it on the new folder, so wait
        // for the reopened picker first: the closed picker lists nothing, which proves nothing. The
        // alternate parent sits inside the first parent, so `alternate` is listed for both; the
        // reopened list must never show the first parent's `primary`, not even while it loads.
        try waitUntil(timeout: .seconds(10), "The picker should reopen on the new suggestion folder.") {
            guard let parent = try self.query("conversation-repository-suggestion-parent") else { return false }
            return self.pluginText(parent).contains(self.fixture.alternateParent.lastPathComponent)
        }
        // Watch the whole reload, until the new folder's list arrives, not just one moment of it.
        var stalePrimaryShown = false
        try waitUntil(timeout: .seconds(5), "Changing the parent should refresh the repository suggestions.") {
            if try self.query("conversation-repository-suggestion-primary") != nil { stalePrimaryShown = true }
            return try self.query("conversation-repository-suggestion-alternate") != nil
        }
        try assert(!stalePrimaryShown, "Suggestions from the previous parent should be replaced, never listed under the new folder while it loads.")
        try assert(try query("conversation-repository-suggestion-primary") == nil, "The previous parent's suggestions stay gone once the list reloads.")
        var lastParent: String?
        try waitUntil(timeout: .seconds(5), "The changed parent folder should be visible through a fresh CLI/XPC read: \(String(describing: lastParent))") {
            lastParent = ((try? self.runCLI(["settings", "get"]))?["result"] as? [String: Any])?["defaultParentFolder"] as? String
            return lastParent == self.fixture.alternateParent.path
        }
        try closeConversationRepositoryPicker()
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assert(try tasksFromBoardList().count == 0, "Backing out should discard the empty pending conversation.")

        // Linux shows Settings as a page of the main window (macOS: the Settings window, Cmd-,).
        try keys("ctrl+comma")
        let appearancePicker = try waitFor("appearance-picker", timeout: .seconds(10))
        try assert(try query("pr-conflict-action-picker") == nil, "Workspace Settings should no longer expose automatic PR conflict behavior.")
        try assert((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String == "dark", "Dark is the default")
        try click(appearancePicker)
        try click(waitFor("name:Light", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(5), "Choosing Light should save it") {
            (try self.runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String == "light"
        }
        try attach("workspace-settings-light")
        try attach("workspace-settings-light-picker", elementID: "appearance-picker")
        _ = try runCLI(["settings", "set-appearance", "dark"])
        // The picker reports its visible title ("Dark") as its value.
        _ = try waitFor("appearance-picker", timeout: .seconds(5)) { ($0.value ?? "").lowercased() == "dark" || self.pluginText($0).lowercased() == "dark" }
        try assert((try runCLI(["settings", "get"])["result"] as? [String: Any])?["appearance"] as? String == "dark", "dark is saved")
        try click(waitFor("close-workspace-settings"))
        try waitForAbsence("appearance-picker", timeout: .seconds(5))
        let workspaceCanvas = try waitFor("board-columns-scroll-view", timeout: .seconds(5))
        try assertPixel(of: workspaceCanvas, normalizedX: 0.02, normalizedY: 0.5, rgb: (30, 30, 30), accuracy: 20)
        try keys("ctrl+comma")
        try click(revealInSettingsForm("choose-default-parent-folder-button"))
        try chooseFolder(fixture.parent, confirmationButton: "Use This Folder")
        _ = try waitFor("default-parent-folder-path", timeout: .seconds(5)) { $0.label == self.fixture.parent.path || $0.value == self.fixture.parent.path }
        let saved = try runCLI(["settings", "get"])["result"] as? [String: Any]
        try assert(saved?["defaultParentFolder"] as? String == fixture.parent.path, "The chosen parent is saved")

        try assertCLIError(try runCLI(["settings", "set-parent", fixture.missing.path], expectedStatus: 2), code: "invalid_argument")
        _ = try waitFor("default-parent-folder-path", timeout: .seconds(5)) { $0.label == self.fixture.parent.path || $0.value == self.fixture.parent.path }
        try createTaskFixture(title: "Roots survive settings", roots: [fixture.primary.path, fixture.secondary.path])
        try click(revealInSettingsForm("clear-default-parent-folder-button"))
        try waitUntil(timeout: .seconds(5), "Clearing should save no parent") {
            (try self.runCLI(["settings", "get"])["result"] as? [String: Any])?["defaultParentFolder"] as? String == nil
        }
        _ = try waitFor("default-parent-folder-path", timeout: .seconds(5)) { $0.label == "No folder selected" || $0.value == "No folder selected" }
        try assert(try query("name:Suggestions from") != nil, "Settings names the folder Suggestions from.")
        try assert(try query("name:Repository root") == nil, "Settings no longer says Repository root")
        try attach("workspace-settings-changed-and-cleared")
        try click(waitFor("close-workspace-settings"))
        try waitForAbsence("choose-default-parent-folder-button", timeout: .seconds(5))
        _ = try waitFor("board-title")
        // Roots already saved on a task survive clearing the default parent.
        try openTask(named: "Roots survive settings")
        try assertOrderedRoots([fixture.primary.path, fixture.secondary.path])
        let roots = try runCLI(["task", "roots", "get", try taskID(named: "Roots survive settings")])["result"] as? [String: Any]
        try assert(roots?["roots"] as? [String] == [fixture.primary.path, fixture.secondary.path], "The task keeps its roots")
        try click(waitFor("back-to-board-button"))
    }

    /// Scrolls Settings' General form (560 x 420, macOS's Form size) until `id` lies inside its
    /// visible area, as XCUITest scrolls an element into view before clicking it. The wheel turns
    /// in the form's left margin, outside its rows.
    private func revealInSettingsForm(_ id: String) throws -> AccessibleElement {
        let form = try waitFor("workspace-settings-general-form", timeout: .seconds(10))
        var target = try waitFor(id, timeout: .seconds(10))
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(form.left + 8), String(form.midY)])
        for _ in 0..<40 {
            guard target.top < form.top || target.bottom > form.bottom - 4 else { break }
            _ = try command("/usr/bin/xdotool", ["click", target.top < form.top ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.15)
            target = try waitFor(id)
        }
        try assert(target.top >= form.top && target.bottom <= form.bottom - 4, "\(id) should scroll into the Settings form: \(target.bounds) in \(form.bounds)")
        return target
    }

    /// A popup's pixels in the screen rectangle `bounds`, as the macOS `popupPixels`: the
    /// brightest channel at its corners (a point in, outside its rounded corners), and, for each band (a screen row range),
    /// where its runs of ink start, in points from the popup's leading edge, and its brightest
    /// channel anywhere. Ink is what differs from the popup's background inside its border.
    private func popupPixels(_ bounds: [Int], bands: [(Int, Int)] = []) throws -> (corners: [Int], runs: [[Int]], peak: Int) {
        let script = """
            import json, sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[1:5])
            image = ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB')
            corners = [max(image.getpixel(p)) for p in ((1, 1), (w - 2, 1), (1, h - 2), (w - 2, h - 2))]
            runs = []
            for top, bottom in json.loads(sys.argv[5]):
                top, bottom = max(0, top - y), min(h, bottom - y)
                # A composited popup's border and shadow can reach past the first three pixels.
                # Keep the leading sample inside the surface and before the first icon or label.
                margin = 8
                background = image.getpixel((margin, (top + bottom) // 2))
                ink = [margin <= cx < w - margin and any(max(abs(a - b) for a, b in zip(image.getpixel((cx, cy)), background)) > 48 for cy in range(top, bottom))
                       for cx in range(w)]
                runs.append([cx for cx in range(w) if ink[cx] and (cx == 0 or not ink[cx - 1])])
            peak = max(max(image.getpixel((cx, cy))) for cx in range(w) for cy in range(h))
            print(json.dumps({"corners": corners, "runs": runs, "peak": peak}))
            """
        let bandsJSON = "[" + bands.map { "[\($0.0),\($0.1)]" }.joined(separator: ",") + "]"
        let output = try command("/usr/bin/python3", ["-c", script] + bounds.map(String.init) + [bandsJSON])
        let result = try unwrap(try JSONSerialization.jsonObject(with: output) as? [String: Any], "popup pixels")
        return (result["corners"] as? [Int] ?? [], result["runs"] as? [[Int]] ?? [], result["peak"] as? Int ?? 0)
    }

    /// No corner of a popup is black: outside its rounded shape it shows what lies under it, as a
    /// macOS menu, popover or help tag does, where GTK without a compositor draws black unless the
    /// popup is cut to its outline.
    private func assertNoBlackCorners(_ corners: [Int], _ popup: String) throws {
        try assert(!corners.isEmpty && corners.allSatisfy { $0 >= 12 }, "\(popup) should draw nothing black around its shape: corners \(corners)")
    }

    /// A desktop GTK theme unlike GTK's own, which the desktop names as its theme in the case's
    /// own XDG folders (the desktop's settings.ini; GNOME's XSETTINGS name its theme over it): any
    /// of its colors, fonts or switch the app took would change what the case asserts. Returns
    /// the app's environment for it.
    private func installDesktopThemeProbe() throws -> [String: String] {
        let root = runDirectory.appendingPathComponent("desktop-theme", isDirectory: true)
        let name = "PlayhouseDesktopThemeProbe"
        let theme = root.appendingPathComponent("data/themes/\(name)/gtk-4.0", isDirectory: true)
        let settings = root.appendingPathComponent("config/gtk-4.0", isDirectory: true)
        try FileManager.default.createDirectory(at: theme, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try """
            * { color: #ff00ff; caret-color: #ff00ff; }
            window, box, scrolledwindow, viewport, label, button, menubutton > button, popover > contents, tooltip {
                background-color: #00ff00;
            }
            label, button, menubutton > button { font-size: 22px; }
            switch, switch:checked, switch > slider { background: #ff8000; }
            switch { min-width: 80px; min-height: 40px; }
            windowcontrols > button { min-width: 40px; min-height: 40px; background: #00ffff; }
            """.write(to: theme.appendingPathComponent("gtk.css"), atomically: true, encoding: .utf8)
        try "[Settings]\ngtk-theme-name=\(name)\n".write(to: settings.appendingPathComponent("settings.ini"), atomically: true, encoding: .utf8)
        // GTK looks for themes in XDG_DATA_DIRS too, which, unlike XDG_DATA_HOME, the bridge daemon
        // doesn't take from the app.
        let dataDirectories = ProcessInfo.processInfo.environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
        return ["XDG_DATA_DIRS": root.appendingPathComponent("data").path + ":" + dataDirectories,
                "XDG_CONFIG_HOME": root.appendingPathComponent("config").path]
    }

    /// The capture `name` shows none of the probe desktop theme's colors (`installDesktopThemeProbe`):
    /// nothing the app leaves unstyled (a window's or a view's background, a plain label, a
    /// switch, the window buttons, a popover) is drawn from the desktop's theme.
    private func assertNoDesktopThemeColors(in name: String) throws {
        let script = """
            import sys
            from PIL import Image
            probe = [(255, 0, 255), (0, 255, 0), (255, 128, 0), (0, 255, 255)]
            with Image.open(sys.argv[1]) as image:
                pixels = list(image.convert('RGB').getdata())
            print(sum(1 for p in pixels if any(all(abs(a - b) <= 12 for a, b in zip(p, c)) for c in probe)))
            """
        let path = artifacts.appendingPathComponent(name + ".png").path
        let count = Int(String(decoding: try command("/usr/bin/python3", ["-c", script, path]), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
        try assert(count >= 0 && count <= 4, "\(name) shows the desktop theme's colors in \(count) pixels.")
    }

    /// The app bar's Plugins and Debug titles are drawn alike, as macOS's menu bar draws its
    /// menus' titles: at one height, each in the appearance's label color (a light gray in dark,
    /// a dark gray in light), whatever color and font the desktop's theme gives a menu button.
    private func assertAppBarMenuTitles(theme: String) throws {
        let plugins = try waitForStableFrame("plugins-menu"), debug = try waitForStableFrame("debug-menu")
        var capitalHeights: [Int] = []
        for (name, anchor) in [("Plugins", plugins), ("Debug", debug)] {
            try attachRegionScreenshot([anchor], named: "app-bar-\(name.lowercased())-title-\(theme)", padding: 0)
            // The title's ink: the pixel farthest from the bar behind it.
            let script = """
                import sys
                from collections import Counter
                from PIL import Image
                with Image.open(sys.argv[1]) as image:
                    width, height = image.size
                    pixels = list(image.convert('RGB').getdata())
                bar = Counter(pixels).most_common(1)[0][0]
                def distance(pixel):
                    return sum((a - b) ** 2 for a, b in zip(pixel, bar))
                ink = max(pixels, key=distance)
                # Count pixels with at least 70% of the strongest ink contrast.
                threshold = distance(ink) * 0.49
                capital_rows = set()
                for x in range(width):
                    rows = {y for y in range(height) if distance(pixels[y * width + x]) > threshold}
                    if capital_rows and not rows:
                        break
                    capital_rows.update(rows)
                capital_height = max(capital_rows) - min(capital_rows) + 1 if capital_rows else 0
                print(*ink, capital_height)
                """
            let path = artifacts.appendingPathComponent("app-bar-\(name.lowercased())-title-\(theme).png").path
            let measurement = String(decoding: try command("/usr/bin/python3", ["-c", script, path]), as: UTF8.self)
                .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
            let ink = measurement.prefix(3)
            let gray = ink.count == 3 && (ink.max() ?? 0) - (ink.min() ?? 0) <= 40
            let label = theme == "dark" ? (ink.min() ?? 0) >= 170 : (ink.max() ?? 255) <= 90
            try assert(gray && label, "The \(name) title is drawn in the \(theme) label color: \(ink)")
            try assert(measurement.count == 4 && measurement[3] > 0, "The \(name) title has measurable lettering: \(measurement)")
            capitalHeights.append(measurement[3])
        }
        try assert(abs(capitalHeights[0] - capitalHeights[1]) <= 1,
                   "The rendered Plugins and Debug capitals share one height: \(capitalHeights)")
    }

    /// Samples the element's on-screen pixel at the normalized point, as the macOS `assertPixel`.
    private func assertPixel(of element: AccessibleElement, normalizedX: Double, normalizedY: Double,
                             rgb expected: (Int, Int, Int), accuracy: Int) throws {
        let x = element.left + min(element.width - 1, max(0, Int(Double(element.width) * normalizedX)))
        let y = element.top + min(element.height - 1, max(0, Int(Double(element.height) * normalizedY)))
        let script = "import sys\nfrom PIL import ImageGrab\nx, y = int(sys.argv[1]), int(sys.argv[2])\nprint(*ImageGrab.grab(bbox=(x, y, x + 1, y + 1)).convert('RGB').getpixel((0, 0)))\n"
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, String(x), String(y)]), as: UTF8.self)
        let values = output.split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        try assert(values.count == 3 && abs(values[0] - expected.0) <= accuracy && abs(values[1] - expected.1) <= accuracy
                   && abs(values[2] - expected.2) <= accuracy, "The pixel at \(x),\(y) is \(values), expected \(expected) ±\(accuracy)")
    }

    // case-contract: test_repository_suggestions_skip_nested_repositories_and_symlinks | The configured-root workspace repos list API returns top-level Git repositories while excluding nested repositories and symlink targets. The conversation picker shows those suggestions, filters by repository name or parent path, and reports no matches for non-repository folders.
    func test_repository_suggestions_skip_nested_repositories_and_symlinks() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let configuredRoot = fixture.parent
        _ = try runCLI(["settings", "set-parent", configuredRoot.path])
        let listed = try runCLI(["workspace", "repos", "list"])["result"] as? [String: Any]
        let expectedRepositories = [fixture.primary.path, fixture.secondary.path, fixture.alternate.path, fixture.changes.path].sorted()
        try assert(listed?["root"] as? String == configuredRoot.path, "The list uses the configured root")
        try assert(listed?["repositories"] as? [String] == expectedRepositories, "Listed: \(String(describing: listed?["repositories"]))")
        try assert(!(listed?["repositories"] as? [String] ?? []).contains(fixture.nested.path), "Nested repositories are excluded")
        try assert(!(listed?["repositories"] as? [String] ?? []).contains(fixture.linkedOutside.path), "Symlink targets are excluded")

        let result = try runCLI(["workspace", "suggest", "--parent", fixture.parent.path])["result"] as? [String: Any]
        try assert(result?["repositories"] as? [String] == expectedRepositories, "Suggested: \(String(describing: result?["repositories"]))")

        try openNewTaskConversation()
        try click(waitFor("add-conversation-repository-button"))
        let search = try waitFor("conversation-repository-search", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        try assert(try query("conversation-repository-suggestion-nested") == nil, "Nested Git folders should not be suggested.")
        try assert(try query("conversation-repository-suggestion-linked-outside") == nil, "Symlink targets should not be suggested.")
        try replaceText(in: search, with: "primary")
        _ = try waitFor("conversation-repository-suggestion-primary", timeout: .seconds(10))
        try waitForAbsence("conversation-repository-suggestion-secondary", timeout: .seconds(5))
        try replaceText(in: search, with: "linked-outside")
        _ = try waitFor("conversation-repository-empty", timeout: .seconds(5)) { $0.label == "No matching repositories." }
        try replaceText(in: search, with: "group")
        _ = try waitFor("conversation-repository-suggestion-secondary", timeout: .seconds(5))
        try assert(try query("conversation-repository-suggestion-primary") == nil, "A path-only query should not match primary")
        try replaceText(in: search, with: "changes")
        _ = try waitFor("conversation-repository-suggestion-changes", timeout: .seconds(5))
        try attach("repository-suggestions-exclude-nested-and-symlinked")
        try closeConversationRepositoryPicker()
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
    }

    // case-contract: test_new_task_remembers_last_selected_repositories | The CLI reads and writes ordered last-selected repositories across fresh XPC connections; repository batches prepare managed worktrees in order, use task-title-derived branches and main/main merge settings, and set the active task roots to those worktrees. The selected source repository list remains saved and applies to subsequent tasks. Invalid repository paths are rejected without changing the saved preference. In the UI, a new conversation automatically attaches saved repositories in order while the picker stays closed and the composer remains focused; while they are still attaching, its empty-state heading already names them and offers no add-repository prompt, and attaching them runs no Git, leaving their branch-from and merge target undecided. Opening the picker and choosing another suggestion adds it to the ordered context and saved selection for subsequent conversations. Each saved selection also feeds a newest-first recent repository history of up to twenty repositories that keeps repositories after they are removed from the selection; the task repository recent command lists those that still exist and are not attached to the task, and rejects an unknown task. In the UI, attached repositories appear as large chips carrying a remove badge and the header shows no suggestion chips; removing a repository through its badge makes the add-repository picker list it under Recent before anything is typed, clicking it adds it back to the task and saved selection, and typing a query replaces the recent list with the regular search suggestions.
    func test_new_task_remembers_last_selected_repositories() throws {
        try launchApp(defaultParent: fixture.parent.path)
        _ = try runCLI(["settings", "set-last-repositories", "--repo", fixture.secondary.path, "--repo", fixture.primary.path])

        // Holding the repository's allocation lock keeps the saved repositories attaching, so the
        // heading is seen while they are still on their way rather than after they landed.
        let allocationLock = try LinuxRecordLockBarrier.repositoryAllocation(dataDirectory: dataDirectory, repositoryURL: fixture.secondary)
        defer { try? allocationLock.release() }
        try openNewTaskConversation()
        try assert(try query("conversation-repository-search") == nil, "Saved repositories should apply without opening the picker.")
        let attachingTask = try unwrap(tasksFromBoardList().first, "attaching task")
        try assert((attachingTask["repositoryWorktrees"] as? [Any])?.count == 0, "The saved repositories should still be attaching.")
        let heading = try waitFor("empty-conversation-repository-title", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: heading) == "secondary · primary",
                   "While the saved repositories attach, the heading names them instead of No repository selected.")
        try assert(try query("empty-conversation-add-repository-button") == nil, "No add-repository prompt while the saved repositories attach.")
        try attach("new-task-names-saved-repositories-while-attaching")
        try allocationLock.release()
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(10))
        _ = try waitFor("conversation-repository-badge-primary", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try query("empty-conversation-repository-title")) == "secondary · primary", "The heading keeps naming them")
        let firstTask = try unwrap(tasksFromBoardList().first, "first task")
        let firstTaskID = try unwrap(firstTask["id"] as? String, "first task ID")
        let firstRoots = try unwrap(firstTask["workspaceRoots"] as? [String], "roots")
        let firstRepositories = try unwrap(firstTask["repositoryWorktrees"] as? [[String: Any]], "repositories")
        try assert(firstRoots == [fixture.secondary.path, fixture.primary.path], "Roots: \(firstRoots)")
        try assert(firstRepositories.map { $0["repositoryPath"] as? String } == [fixture.secondary.path, fixture.primary.path], "Repository order")
        try assert(firstRepositories.map { $0["branch"] as? String } == ["auto", "auto"], "Branches are auto")
        // Attaching ran no Git: the defaults wait until a chip opens or the task starts.
        try assert(firstRepositories.map { $0["branchFrom"] as? String } == ["", ""], "branch-from is undecided")
        try assert(firstRepositories.map { $0["mergeTarget"] as? String } == [nil, nil], "The merge target is undecided")
        try assertLastSelectedRepositories([fixture.secondary.path, fixture.primary.path])
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        try assertCLIError(try runCLI(["task", "get", firstTaskID], expectedStatus: 3), code: "not_found")

        try openNewTaskConversation()
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(10))
        try assert(try query("conversation-repository-badge-primary") != nil, "primary is attached too")
        try click(waitFor("add-conversation-repository-button"))
        let overrideSearch = try waitFor("conversation-repository-search", timeout: .seconds(5))
        try replaceText(in: overrideSearch, with: "alternate")
        _ = try waitFor("conversation-repository-suggestion-alternate", timeout: .seconds(10))
        try keys("Down")
        try keys("Return")
        _ = try waitFor("conversation-repository-badge-alternate", timeout: .seconds(10))
        let expandedSelection = [fixture.secondary.path, fixture.primary.path, fixture.alternate.path]
        try assertLastSelectedRepositories(expandedSelection)

        let quickAddTaskID = try unwrap(tasksFromBoardList().first?["id"] as? String, "task ID")
        let alternateBadge = try waitFor("conversation-repository-badge-alternate")
        let alternateRemove = try unwrap(try query("remove-conversation-repository-alternate"), "Each attached repository chip should carry its own remove badge.")
        try assert(try query("conversation-recent-repositories") == nil, "The header should not show recent suggestion chips.")
        try assert(alternateBadge.height >= 28, "Attached repository chips should be prominent: \(alternateBadge.bounds)")
        // #173 enlarged the badge to a 20 pt target; it is still a corner badge, not a full button.
        try assert(alternateRemove.width >= 20, "The remove badge should be an easy target: \(alternateRemove.bounds)")
        try assert(alternateRemove.width <= 22, "The remove badge should stay a small corner badge: \(alternateRemove.bounds)")
        try assert(alternateRemove.midX > alternateBadge.midX, "The remove badge should sit on the chip's trailing corner.")
        try assert(alternateRemove.midY < alternateBadge.midY, "The remove badge should sit on the chip's top corner.")
        try attach("attached-repositories-large-chips-with-remove-badges")
        try click(alternateRemove)
        try waitForAbsence("conversation-repository-badge-alternate", timeout: .seconds(10))
        try click(waitFor("remove-conversation-repository-primary"))
        try waitForAbsence("conversation-repository-badge-primary", timeout: .seconds(10))
        try assert(try query("conversation-recent-repositories") == nil, "Removed repositories should not reappear as header chips.")
        try assertLastSelectedRepositories([fixture.secondary.path])
        try assert((try runCLI(["task", "repository", "recent", quickAddTaskID])["result"] as? [String: Any])?["repositories"] as? [String]
                   == [fixture.primary.path, fixture.alternate.path], "The recent repositories are primary then alternate")

        try click(waitFor("add-conversation-repository-button"))
        let recentSearch = try waitFor("conversation-repository-search", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-recent-header", timeout: .seconds(5))
        let recentPrimary = try waitFor("conversation-repository-recent-primary")
        let recentAlternate = try waitFor("conversation-repository-recent-alternate")
        try assert(recentPrimary.top < recentAlternate.top, "Recent repositories should be ordered newest first.")
        try assert(try query("conversation-repository-recent-secondary") == nil, "An attached repository is not offered again.")
        try assert(try query("conversation-repository-suggestion-changes") == nil, "The search suggestions wait until something is typed.")
        try attach("picker-lists-recent-before-typing")
        try replaceText(in: recentSearch, with: "alt")
        _ = try waitFor("conversation-repository-suggestion-alternate", timeout: .seconds(5))
        try assert(try query("conversation-repository-recent-header") == nil, "Typing should replace the recent list.")
        try assert(try query("conversation-repository-recent-alternate") == nil, "Typing hides the recent alternate")
        try attach("typing-switches-picker-to-search")
        try keys("ctrl+a", "BackSpace")
        try click(waitFor("conversation-repository-recent-primary", timeout: .seconds(5)))
        _ = try waitFor("conversation-repository-badge-primary", timeout: .seconds(10))
        try waitForAbsence("conversation-repository-search", timeout: .seconds(10))
        try click(waitFor("add-conversation-repository-button"))
        let reAlternate = try waitFor("conversation-repository-recent-alternate", timeout: .seconds(5))
        try assert(try query("conversation-repository-recent-primary") == nil, "A re-added repository leaves the recent list.")
        try click(reAlternate)
        _ = try waitFor("conversation-repository-badge-alternate", timeout: .seconds(10))
        try attach("recent-repositories-re-added")
        // The badge appears before the saved selection is written, so wait for the write.
        try waitUntil(timeout: .seconds(10), "Re-adding recent repositories should restore the saved selection order.") {
            ((try? self.runCLI(["settings", "get"]))?["result"] as? [String: Any])?["lastSelectedRepositories"] as? [String] == expandedSelection
        }
        try assert(try unwrap(tasksFromBoardList().first?["workspaceRoots"] as? [String], "roots") == expandedSelection, "The roots follow the selection")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")

        try openNewTaskConversation()
        try assert(try query("conversation-repository-search") == nil, "The picker stays closed")
        _ = try waitFor("conversation-repository-badge-secondary", timeout: .seconds(10))
        try assert(try query("conversation-repository-badge-primary") != nil, "primary is restored")
        _ = try waitFor("conversation-repository-badge-alternate", timeout: .seconds(10))
        try assert(try unwrap(tasksFromBoardList().first?["workspaceRoots"] as? [String], "roots") == expandedSelection, "The new task restores the selection")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        try attach("new-conversation-restores-repository-choices")
    }

    // case-contract: test_new_task_repository_restore_is_atomic_on_invalid_default | Applying an ordered repository batch with a valid repository followed by an empty Git repository fails without mutation: the CLI reports invalid_argument and fresh reads show no repository attachments or workspace roots; New Task automatically applies saved repositories; an invalid batch shows an error, attaches neither repository, keeps roots empty, preserves the saved order, and leaves the picker closed by default.
    func test_new_task_repository_restore_is_atomic_on_invalid_default() throws {
        try launchApp(defaultParent: fixture.parent.path)
        let savedDefaults = [fixture.primary.path, fixture.emptyGitRepository.path]
        let preferenceUpdate = try runCLI([
            "settings", "set-last-repositories",
            "--repo", savedDefaults[0],
            "--repo", savedDefaults[1],
        ])
        try assert(preferenceUpdate["ok"] as? Bool == true, "The saved repositories are accepted")

        try openNewTaskConversation()
        _ = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert(try query("conversation-repository-search") == nil, "A failed default restore should not open the repository picker.")
        try assert(try query("conversation-repository-badge-primary") == nil, "The first valid repository must not remain attached after the batch fails.")
        try assert(try query("conversation-repository-badge-empty-git-repo") == nil, "The empty repository is not attached")

        let task = try unwrap(tasksFromBoardList().first, "New Task should create its empty conversation before restoring repositories.")
        let taskID = try unwrap(task["id"] as? String, "task ID")
        let freshTask = try unwrap(taskRecord(id: taskID), "task record")
        try assert(freshTask["workspaceRoots"] as? [String] == [], "The failed batch must leave the task without roots.")
        try assert((freshTask["repositoryWorktrees"] as? [[String: Any]])?.count == 0, "The failed batch must leave the task without repository attachments.")
        let settings = try runCLI(["settings", "get"])["result"] as? [String: Any]
        try assert(settings?["lastSelectedRepositories"] as? [String] == savedDefaults, "A failed restore must preserve the user's ordered repository defaults.")

        try attach("failed-repository-restore-leaves-conversation-unchanged")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
    }
}

extension LinuxUIFixture {
    static let cases08: [String: LinuxUICase] = [
        "test_task_repository_default_branch_from_uses_fresh_origin": { try $0.test_task_repository_default_branch_from_uses_fresh_origin() },
        "test_task_repository_edit_rejects_stale_validation_after_removal": { try $0.test_task_repository_edit_rejects_stale_validation_after_removal() },
        "test_task_repository_removal_preserves_state_on_dirty_worktree": { try $0.test_task_repository_removal_preserves_state_on_dirty_worktree() },
        "test_task_delete_removes_task_and_later_lookup_is_not_found": { try $0.test_task_delete_removes_task_and_later_lookup_is_not_found() },
        "test_claude_delete_stops_live_turn_immediately": { try $0.test_claude_delete_stops_live_turn_immediately() },
        "test_codex_delete_stops_live_turn_immediately": { try $0.test_codex_delete_stops_live_turn_immediately() },
        "test_codex_app_server_that_never_listens_is_replaced_once": { try $0.test_codex_app_server_that_never_listens_is_replaced_once() },
        "test_task_delete_reports_real_worktree_failure_and_allows_retry": { try $0.test_task_delete_reports_real_worktree_failure_and_allows_retry() },
        "test_whole_screen_appearance": { try $0.test_whole_screen_appearance() },
        "test_default_parent_settings_read_write_clear_and_validation": { try $0.test_default_parent_settings_read_write_clear_and_validation() },
        "test_repository_suggestions_skip_nested_repositories_and_symlinks": { try $0.test_repository_suggestions_skip_nested_repositories_and_symlinks() },
        "test_new_task_remembers_last_selected_repositories": { try $0.test_new_task_remembers_last_selected_repositories() },
        "test_new_task_repository_restore_is_atomic_on_invalid_default": { try $0.test_new_task_repository_restore_is_atomic_on_invalid_default() },
    ]
}
