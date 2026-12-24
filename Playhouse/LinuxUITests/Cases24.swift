import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases24.swift.
extension LinuxUIFixture {
    /// A fresh one-commit `main` repository under the run directory, as the macOS cases build.
    func makeBaselineRepository(_ name: String) throws -> URL {
        let repository = runDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try "Baseline.\n".write(to: repository.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "init", "--initial-branch=main")
        try runGit(repository, "config", "user.name", "Playhouse UI Test")
        try runGit(repository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try runGit(repository, "add", "tracked.txt")
        try runGit(repository, "commit", "-m", "Baseline")
        return repository
    }

    func changePaths(_ inventory: [String: Any]?, _ section: String = "unviewed") -> [String?] {
        (inventory?[section] as? [[String: Any]] ?? []).map { $0["path"] as? String }
    }

    // case-contract: test_external_git_edits_and_commit_refresh_workspace_changes | A newly created task branch with no branch or worktree changes starts with empty Viewed and Changes sections. External Git commits unique to the task branch and staged, unstaged, or untracked edits update the open task's Changes sidebar automatically; commits unique to the base branch are excluded. Fresh CLI connections report the same per-file inventory. When the base branch's local copy is stale behind its origin remote-tracking branch and the task branch has merged the newer upstream commits, those commits are excluded as well, so the inventory matches the pull request instead of the stale local branch. A local base branch that is ahead of its remote-tracking branch stays the base, so unpushed base commits merged into the task branch are not listed as task changes. While a merge is still open in the task's worktree, its files are held back and the sidebar shows a 'Merge in progress' notice naming the repository instead of the files the merge staged; the CLI reports the repository under mergingRepositories with empty sections, and aborting the merge lists the task's changes again.
    func test_external_git_edits_and_commit_refresh_workspace_changes() throws {
        let repository = try makeBaselineRepository("external-git")
        let created = try runCLI(["task", "create", "--title", "External Git", "--prompt", Self.fixtureTaskPrompt])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "the task id")
        let added = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
        let record = try unwrap(((added["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.first, "the worktree record")
        try assert(record["branchFrom"] as? String == "main", "The task branch starts from main: \(record)")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"), isDirectory: true)

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "External Git")
        _ = try waitFor("workspace-changes-empty", timeout: .seconds(10))
        let initialInventory = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(initialInventory).isEmpty && changePaths(initialInventory, "viewed").isEmpty,
                   "A fresh task branch has no changes: \(String(describing: initialInventory))")

        let branchFile = worktree.appendingPathComponent("tracked.txt")
        try "Branch commit.\n".write(to: branchFile, atomically: true, encoding: .utf8)
        try runGit(worktree, "add", "tracked.txt")
        try runGit(worktree, "commit", "-m", "Task branch commit")
        try "Base-only commit.\n".write(to: repository.appendingPathComponent("base-only.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", "base-only.txt")
        try runGit(repository, "commit", "-m", "Base-only commit")

        _ = try waitFor("workspace-change-unviewed-tracked.txt", timeout: .seconds(10))
        try assert(try query("workspace-change-unviewed-base-only.txt") == nil, "A base-only commit is not a task change")
        let branchInventory = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        let branchEntries = branchInventory?["unviewed"] as? [[String: Any]] ?? []
        try assert(changePaths(branchInventory) == ["tracked.txt"], "Only the task commit is listed: \(branchEntries)")
        try assert(branchEntries.first?["isUncommitted"] as? Bool == false, "The task commit is committed: \(branchEntries)")
        try waitUntil(timeout: .seconds(10), "The committed row reads Committed, primary") {
            try self.query("workspace-change-unviewed-tracked.txt")?.value == "Committed, primary"
        }

        try "Edited externally.\n".write(to: branchFile, atomically: true, encoding: .utf8)
        try "Untracked external file.\n".write(to: worktree.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        _ = try waitFor("workspace-change-unviewed-untracked.txt", timeout: .seconds(10))
        _ = try waitFor("workspace-change-unviewed-tracked.txt", timeout: .seconds(10))
        let dirty = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(dirty) == ["tracked.txt", "untracked.txt"], "Both edits are listed: \(String(describing: dirty))")
        try assert((dirty?["unviewed"] as? [[String: Any]])?.allSatisfy { $0["isUncommitted"] as? Bool == true } ?? false,
                   "Both edits are uncommitted: \(String(describing: dirty))")
        try waitUntil(timeout: .seconds(10), "The edited row reads Uncommitted, green") {
            try self.query("workspace-change-unviewed-tracked.txt")?.value == "Uncommitted, green"
        }

        try runGit(worktree, "add", "tracked.txt", "untracked.txt")
        try runGit(worktree, "commit", "-m", "Second task branch commit")
        let committed = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        let committedEntries = committed?["unviewed"] as? [[String: Any]] ?? []
        try assert(changePaths(committed) == ["tracked.txt", "untracked.txt"], "Both commits are listed: \(committedEntries)")
        try assert(committedEntries.allSatisfy { $0["isUncommitted"] as? Bool == false }, "Both are committed: \(committedEntries)")
        try waitUntil(timeout: .seconds(10), "The committed row reads Committed, primary again") {
            try self.query("workspace-change-unviewed-tracked.txt")?.value == "Committed, primary"
        }
        try assert(!committedEntries.contains { $0["path"] as? String == "base-only.txt" }, "Base-only commits stay excluded")
        try attach("Branch changes exclude base-only commits and retain task commits")

        // Upstream moves ahead of a stale local base branch, and the task branch merges it.
        let origin = runDirectory.appendingPathComponent("external-git-origin.git", isDirectory: true)
        try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
        try runGit(origin, "init", "--bare", "--initial-branch=main")
        try runGit(repository, "remote", "add", "origin", origin.path)
        try runGit(repository, "push", "origin", "main")
        try "Upstream commit.\n".write(to: repository.appendingPathComponent("upstream-only.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", "upstream-only.txt")
        try runGit(repository, "commit", "-m", "Upstream commit")
        try runGit(repository, "push", "origin", "main")
        try runGit(repository, "reset", "--hard", "HEAD~1")
        try runGit(worktree, "merge", "--no-edit", "origin/main")
        // A file written after the merge only appears once the sidebar has rescanned the merged
        // branch, so waiting for its row proves the absence check below runs against fresh state.
        try "Written after the merge.\n".write(to: worktree.appendingPathComponent("post-merge.txt"), atomically: true, encoding: .utf8)
        _ = try waitFor("workspace-change-unviewed-post-merge.txt", timeout: .seconds(10))
        let staleBase = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(staleBase) == ["post-merge.txt", "tracked.txt", "untracked.txt"],
                   "Merged upstream commits are excluded: \(String(describing: staleBase))")
        try assert(try query("workspace-change-unviewed-upstream-only.txt") == nil, "The upstream commit is not a task change")

        // A local base branch that is ahead of origin holds work the task was started from, so it stays the base.
        try runGit(repository, "merge", "--ff-only", "origin/main")
        try "Local only.\n".write(to: repository.appendingPathComponent("local-ahead.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", "local-ahead.txt")
        try runGit(repository, "commit", "-m", "Unpushed local base commit")
        try runGit(worktree, "merge", "--no-edit", "main")
        try "Written after the local merge.\n".write(to: worktree.appendingPathComponent("post-ahead.txt"), atomically: true, encoding: .utf8)
        _ = try waitFor("workspace-change-unviewed-post-ahead.txt", timeout: .seconds(10))
        let aheadBase = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        let aheadBaseEntries = aheadBase?["unviewed"] as? [[String: Any]] ?? []
        try assert(changePaths(aheadBase) == ["post-ahead.txt", "post-merge.txt", "tracked.txt", "untracked.txt"],
                   "An ahead local base stays the base: \(aheadBaseEntries)")
        try assert(try query("workspace-change-unviewed-local-ahead.txt") == nil, "The unpushed base commit is not a task change")
        try assert(try query("workspace-change-unviewed-tracked.txt") != nil, "The task's own change is still listed")
        try attach("Merged upstream commits are excluded when the local base branch is stale")

        // An open merge stages everything the merged branch brings in, so the repository's files are
        // held back until the merge is concluded rather than listed as task changes.
        let taskRepository = try unwrap(aheadBaseEntries.first?["repository"] as? String, "the change's repository")
        try "Merged with the merge still open.\n".write(to: repository.appendingPathComponent("merging-in.txt"), atomically: true, encoding: .utf8)
        try runGit(repository, "add", "merging-in.txt")
        try runGit(repository, "commit", "-m", "Base commit merged without committing")
        try runGit(worktree, "merge", "--no-commit", "--no-ff", "main")
        let mergingRepositoryLabel = URL(fileURLWithPath: taskRepository).pathComponents.suffix(2).joined(separator: "/")
        let mergeNotice = try waitFor("workspace-changes-merge-in-progress", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: mergeNotice).contains(mergingRepositoryLabel) || mergeNotice.label.contains(mergingRepositoryLabel),
                   "The merge notice should name the merging repository \(mergingRepositoryLabel): \(mergeNotice)")
        try waitForAbsence("workspace-change-unviewed-tracked.txt", timeout: .seconds(5))
        try assert(try query("workspace-change-unviewed-merging-in.txt") == nil, "The merge's staged files are held back")
        let merging = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(merging).isEmpty && changePaths(merging, "viewed").isEmpty,
                   "An open merge holds back every file: \(String(describing: merging))")
        try assert(merging?["mergingRepositories"] as? [String] == [taskRepository],
                   "The CLI names the merging repository: \(String(describing: merging))")
        try attach("An open merge hides the files it staged")

        try runGit(worktree, "merge", "--abort")
        _ = try waitFor("workspace-change-unviewed-tracked.txt", timeout: .seconds(10))
        try waitForAbsence("workspace-changes-merge-in-progress", timeout: .seconds(10))
        let aborted = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(aborted?["mergingRepositories"] as? [String] == [], "No merge is open: \(String(describing: aborted))")
        try assert(Set(changePaths(aborted).compactMap { $0 }) == ["post-ahead.txt", "post-merge.txt", "tracked.txt", "untracked.txt"],
                   "Aborting the merge lists the task's changes again: \(String(describing: aborted))")
    }

    // case-contract: test_task_workspace_changes_over_limit_show_notice | A task whose worktree holds more than 1000 changed files still reports every one of them through fresh CLI connections, while the open task's Changes sidebar shows a 'Too many changes to list' notice naming the count instead of rendering the file list, so the window stays responsive. Bringing the count back under the limit lists the files again.
    func test_task_workspace_changes_over_limit_show_notice() throws {
        let repository = try makeBaselineRepository("many-changes")
        let created = try runCLI(["task", "create", "--title", "Many changes", "--prompt", Self.fixtureTaskPrompt])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "the task id")
        let added = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
        let record = try unwrap(((added["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.first, "the worktree record")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"), isDirectory: true)
        let generated = worktree.appendingPathComponent("generated", isDirectory: true)
        try FileManager.default.createDirectory(at: generated, withIntermediateDirectories: true)
        for index in 0..<1001 {
            try "Generated \(index).\n".write(to: generated.appendingPathComponent(String(format: "file-%04d.txt", index)), atomically: true, encoding: .utf8)
        }

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Many changes")
        let notice = try waitFor("workspace-changes-too-many", timeout: .seconds(15))
        try assert(notice.label.contains("1001 changed files") || accessibleLabelOrValue(of: notice).contains("1001 changed files"),
                   "The notice should name the count: \(notice)")
        try assert(try query("workspace-changes-list") == nil, "The file list must not render over the limit.")
        let inventory = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(inventory).count == 1001, "The limit only affects the sidebar; the CLI still reports every file.")
        try assert(changePaths(inventory, "viewed").isEmpty, "Nothing is viewed yet")
        try attach("Over 1000 changed files shows a notice instead of the list")

        try FileManager.default.removeItem(at: generated.appendingPathComponent("file-1000.txt"))
        // GTK builds all 1000 rows at once (it ignores the list's `lazy`). In a debug build beside
        // another case, reads during the build run into their 30-second D-Bus timeout, and each read
        // of the finished tree takes 15 to 40 seconds; the list needs two matching reads.
        _ = try waitFor("workspace-changes-list", timeout: .seconds(180))
        try waitForAbsence("workspace-changes-too-many", timeout: .seconds(10))
        let underLimit = try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]
        try assert(changePaths(underLimit).count == 1000, "At the limit every file is listed: \(changePaths(underLimit).count)")
        try attach("At the limit the files are listed again")
    }

    // case-contract: test_task_changes_reads_in_parallel_keep_the_daemon_responsive | Four times as many change reads at once as the machine has CPUs, as a window opening several task views together sends, all complete with the same full list of the task's changes across its repositories, and the bridge then still answers other requests at once, so an open task view still gets its list of changes.
    func test_task_changes_reads_in_parallel_keep_the_daemon_responsive() throws {
        // The shared fixture holds no changes, so this case changes a repository of its own.
        let changed = try makeBaselineRepository("parallel-changes")
        try "Untracked change.\n".write(to: changed.appendingPathComponent("shared.txt"), atomically: true, encoding: .utf8)
        // Four repositories make each read several Git runs long, so the reads overlap.
        _ = try runCLI(["task", "create", "--title", "Parallel change reads", "--prompt", Self.fixtureTaskPrompt]
            + [changed, fixture.primary, fixture.secondary, fixture.alternate].flatMap { ["--root", $0.path] })
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Parallel change reads")
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(15))
        let taskID = try unwrap(try taskRecord(named: "Parallel change reads")?["id"] as? String, "the task id")
        let expected = changePaths(try runCLI(["task", "changes", "list", taskID])["result"] as? [String: Any]).compactMap { $0 }.sorted()
        try assert(expected.contains("shared.txt"), "The task lists its changes: \(expected)")

        let count = 4 * ProcessInfo.processInfo.activeProcessorCount
        final class Reads: @unchecked Sendable {
            private let lock = NSLock()
            private var paths: [[String]] = []
            func add(_ read: [String]) { lock.lock(); paths.append(read); lock.unlock() }
            var all: [[String]] { lock.lock(); defer { lock.unlock() }; return paths }
        }
        let together = DispatchGroup()
        let reads = Reads()
        for _ in 0..<count {
            together.enter()
            Thread {
                let inventory = (try? self.runCLI(["task", "changes", "list", taskID]))?["result"] as? [String: Any]
                reads.add(self.changePaths(inventory).compactMap { $0 }.sorted())
                together.leave()
            }.start()
        }
        try assert(together.wait(timeout: .now() + 60) == .success, "Every one of \(count) parallel change reads completes.")
        try assert(reads.all == Array(repeating: expected, count: count), "Every read lists the same changes: \(reads.all)")
        // The window's own requests are answered too: reopening the task lists its changes again.
        try click(waitFor("back-to-board-button"))
        try openTask(named: "Parallel change reads")
        _ = try waitFor("workspace-change-unviewed-shared.txt", timeout: .seconds(15))
        try assert(try runCLI(["status"])["ok"] as? Bool == true, "The bridge still answers.")
        try attach("Changes still listed after parallel change reads")
    }

    // MARK: - Task terminal

    /// The number printed right after `marker` and ended by `;` in a terminal's text, as the
    /// macOS `terminalNumber(after:in:)`: the terminal's description carries its screen text.
    func terminalNumber(after marker: String, in terminal: AccessibleElement?) -> String? {
        guard let text = terminal?.value?.replacingOccurrences(of: "\n", with: ""),
              let range = text.range(of: marker, options: .backwards) else { return nil }
        let digits = text[range.upperBound...].prefix(while: \.isNumber)
        guard !digits.isEmpty, text[digits.endIndex...].first == ";" else { return nil }
        return String(digits)
    }

    /// Whether a capture of `element` holds a pixel within `tolerance` of `rgb`, as the macOS
    /// `screenshotContains(srgb:in:tolerance:)`.
    func captureContains(_ rgb: (Int, Int, Int), in element: AccessibleElement, tolerance: Int = 10, name: String = "terminal-colors") throws -> Bool {
        try attachRegionScreenshot([element], named: name, padding: 0)
        let script = """
            import sys
            from PIL import Image
            r, g, b, tolerance = (int(value) for value in sys.argv[2:6])
            with Image.open(sys.argv[1]) as image:
                image = image.convert('RGB')
                step = max(1, min(image.width, image.height) // 120)
                for y in range(0, image.height, step):
                    for x in range(0, image.width, step):
                        pr, pg, pb = image.getpixel((x, y))
                        if abs(pr - r) <= tolerance and abs(pg - g) <= tolerance and abs(pb - b) <= tolerance:
                            print('yes'); sys.exit(0)
            print('no')
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, artifacts.appendingPathComponent(name + ".png").path,
                                                                        String(rgb.0), String(rgb.1), String(rgb.2), String(tolerance)]), as: UTF8.self)
        return output.trimmingCharacters(in: .whitespacesAndNewlines) == "yes"
    }

    /// The average color (0...1) of the saturated pixels in a capture of `element`, as the macOS
    /// `inkColor(of:)`: tinted text without the surface behind it; nil when none are saturated.
    func captureInkColor(of element: AccessibleElement, name: String) throws -> (red: Double, green: Double, blue: Double)? {
        try attachRegionScreenshot([element], named: name, padding: 0)
        let script = """
            import sys, colorsys
            from PIL import Image
            total, count = [0.0, 0.0, 0.0], 0
            with Image.open(sys.argv[1]) as image:
                for r, g, b in image.convert('RGB').getdata():
                    h, s, v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
                    if s > 0.35 and v > 0.25:
                        total = [total[0] + r / 255, total[1] + g / 255, total[2] + b / 255]; count += 1
            print(' '.join(str(value / count) for value in total) if count >= 8 else 'none')
            """
        let output = String(decoding: try command("/usr/bin/python3", ["-c", script, artifacts.appendingPathComponent(name + ".png").path]), as: UTF8.self)
        let values = output.split(separator: " ").compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return values.count == 3 ? (values[0], values[1], values[2]) : nil
    }

    /// A pull request link's number is colored by its state, as the macOS
    /// `assertPullRequestNumberColor`: green open, purple merged, grey closed.
    func assertPullRequestNumberColor(_ link: AccessibleElement, state: String, name: String) throws {
        let color = try captureInkColor(of: link, name: name)
        switch state {
        case "closed":
            try assert(color == nil, "A closed pull request's number is grey: \(String(describing: color))")
        case "merged":
            let ink = color ?? (0, 1, 0)
            try assert(ink.red > ink.green && ink.blue > ink.green, "A merged pull request's number is purple: \(String(describing: color))")
        default:
            let ink = color ?? (1, 0, 1)
            try assert(ink.green > ink.red + 0.1 && ink.green > ink.blue + 0.1, "An open pull request's number is green: \(String(describing: color))")
        }
    }

    /// Types a command line into a terminal and presses Return.
    func typeInTerminal(_ terminal: AccessibleElement, _ line: String) throws {
        try click(terminal)
        try type(line)
        try keys("Return")
    }

    /// The X cursor GTK shows for a left-right resize ("col-resize"), under whichever name the
    /// cursor theme gives it.
    func cursorIsColumnResize() throws -> Bool {
        ["col-resize", "ew-resize", "sb_h_double_arrow", "h_double_arrow", "e-resize"].contains(try systemCursorName())
    }

    func makeReadmeRepository(_ name: String, contents: String) throws -> URL {
        let repository = runDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try contents.write(to: repository.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try runGit(repository, "init", "--initial-branch=main")
        try runGit(repository, "config", "user.name", "Playhouse UI Test")
        try runGit(repository, "config", "user.email", "playhouse-ui-test@example.invalid")
        try runGit(repository, "add", "README.md")
        try runGit(repository, "commit", "-m", "Baseline")
        return repository
    }

    // case-contract: test_task_terminal_opens_shell_in_task_worktree | Each task's sidebar ends in a command row whose buttons sit at its right edge; it holds a terminal button. Above the row, the Changes section fills the column, so its empty notice sits centred between the section's header and the row. The terminal only ever opens in the task's created repository worktree, never in its source repository or a context folder, and never creates a worktree itself: while the task's worktree is still pending, or the task has no repository, the button is disabled and the CLI reports terminal_unavailable without creating the worktree, and the button enables in the open conversation once the worktree is created. The CLI reports how the terminal starts: the account's executable login shell with -l in that worktree, with TERM=xterm-256color and PLAYHOUSE_TASK_ID set, and the same answer on a fresh CLI/XPC connection; running that shell in that folder prints the worktree path and the task ID. Clicking the button slides a terminal panel in from the window's right edge, floating over the conversation's right side without moving or resizing the conversation, whose shell runs in the task's worktree with the task ID in its environment and which uses macOS Terminal's Clear Dark ANSI palette (such as its blue, distinct from the emulator's own default) on a solid black background, switching to the Clear Light profile's white background and blue when the app's appearance turns light and back when it returns to dark; hiding the panel keeps the same shell, so reopening it reaches the same process. Hovering the panel's left border shows the left-right resize cursor, and dragging it resizes the panel against the right edge, between a 320-point minimum and leaving 260 points of conversation uncovered, without resizing the conversation, and reopening the panel keeps the dragged width. Typing exit shows that the shell exited, and Restart starts a new shell, with a different process, in the same worktree. A task whose worktree no longer exists reports terminal_unavailable from the CLI, and the panel shows that error with a Try Again action that opens the shell once the worktree is back; an unknown task ID and the standalone chat's ID are not_found, and the standalone chat offers no terminal button.
    func test_task_terminal_opens_shell_in_task_worktree() throws {
        let repository = try makeReadmeRepository("terminal-repository", contents: "Terminal fixture.\n")
        let secondRepository = try makeReadmeRepository("terminal-second-repository", contents: "Second fixture.\n")

        // A task whose worktree is created: a titled task prepares it as soon as its repository is added.
        let created = try runCLI(["task", "create", "--title", "Terminal Task", "--prompt", Self.fixtureTaskPrompt])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "the task id")
        let added = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
        let record = try unwrap(((added["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.first, "the worktree record")
        try assert(record["isPending"] as? Bool == false, "A titled task creates its worktree: \(record)")
        let worktree = URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"), isDirectory: true)
        let launch = try unwrap(try runCLI(["task", "terminal", taskID])["result"] as? [String: Any], "the launch")
        try assert(launch["directory"] as? String == worktree.standardizedFileURL.path, "The terminal opens in the worktree: \(launch)")
        try assert((launch["environment"] as? [String: String])?["PLAYHOUSE_TASK_ID"] == taskID, "The task ID is in the environment: \(launch)")

        // A task whose worktree is still pending: named and created only when the task starts.
        let pendingCreated = try runCLI(["task", "create", "--title", "Pending Terminal Task", "--prompt", Self.fixtureTaskPrompt, "--repo", repository.path])
        let pendingTaskID = try unwrap((pendingCreated["result"] as? [String: Any])?["id"] as? String, "the pending task id")
        let folder = runDirectory.appendingPathComponent("terminal-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try runCLI(["task", "create", "--title", "No Repository Terminal", "--prompt", Self.fixtureTaskPrompt, "--root", folder.path])

        try launchApp(defaultParent: fixture.parent.path)
        let toggleID = "toggle-terminal-button"
        func worktreeRecord(_ id: String) throws -> [String: Any] {
            try unwrap(((try taskRecord(id: id))?["repositoryWorktrees"] as? [[String: Any]])?.first, "the worktree record")
        }

        try openTask(named: "Pending Terminal Task")
        let disabledToggle = try waitFor(toggleID, timeout: .seconds(10))
        try assert(!disabledToggle.enabled, "The terminal button stays disabled until the task's worktree is created.")
        try click(disabledToggle)
        Thread.sleep(forTimeInterval: 0.5)
        try assert(try query("task-terminal-panel") == nil, "A disabled button opens no panel.")
        try assert(try worktreeRecord(pendingTaskID)["isPending"] as? Bool == true, "Clicking it does not create the worktree.")
        try attach("Terminal button disabled until the task's worktree exists")
        // Creating the worktree, as a task's start does, enables the button in the open conversation.
        _ = try runCLI(["task", "repository", "add", pendingTaskID, "--repo", secondRepository.path])
        try assert(try worktreeRecord(pendingTaskID)["isPending"] as? Bool == false, "The added repository creates the worktree")
        _ = try waitFor(toggleID, timeout: .seconds(10)) { $0.enabled }

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "No Repository Terminal")
        try assert(!(try waitFor(toggleID, timeout: .seconds(10))).enabled, "A task with no repository has no worktree, so no terminal.")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Terminal Task")
        let toggle = try waitFor(toggleID, timeout: .seconds(10)) { $0.enabled }
        let sidebar = try waitFor("task-sidebar")
        _ = try waitFor("sidebar-command-row")
        try assert(toggle.value == "Hidden", "The terminal starts hidden: \(toggle)")
        try assert(try query("task-terminal-panel") == nil, "The terminal stays hidden until the button opens it.")
        try assert(try queryInside("sidebar-command-row", id: toggleID).count == 1, "The terminal button belongs to the command row.")
        let emptyChanges = try waitFor("workspace-changes-empty", timeout: .seconds(10))
        try assert(toggle.top > emptyChanges.bottom, "The command row sits below the Changes list: \(toggle.bounds) vs \(emptyChanges.bounds)")
        // The section fills the column down to the command row, so its notice sits in the middle of that room.
        let changesHeader = try waitFor("workspace-changes-section-header")
        try assert(abs(emptyChanges.midY - (changesHeader.bottom + toggle.top) / 2) <= 30,
                   "The Changes notice is centred between the section header and the command row: \(emptyChanges.bounds) between \(changesHeader.bounds) and \(toggle.bounds)")
        try assert(abs(toggle.bottom - sidebar.bottom) <= 10, "The command row is the sidebar's bottom row: \(toggle.bounds) vs \(sidebar.bounds)")
        try assert(abs(toggle.right - sidebar.right) <= 14, "Command row buttons align to the right: \(toggle.bounds) vs \(sidebar.bounds)")
        try assert(toggle.left > sidebar.midX, "The terminal button sits on the right half of the sidebar.")
        try attach("Sidebar command row with the terminal button on the right")

        let window = try windowBounds()
        let windowRight = window[0] + window[2]
        // The whole conversation area, not its centered empty state, whose edges move with the window's width.
        let conversationBefore = try waitFor("conversation-scroll-view")
        _ = try waitFor("empty-conversation")
        try assert(conversationBefore.right > windowRight - 470, "Before the panel opens, the conversation reaches into the space the panel will take.")
        try click(toggle)
        _ = try waitFor("task-terminal-panel", timeout: .seconds(5))
        var terminal = try waitFor("task-terminal-view", timeout: .seconds(10))
        try assert(try query("task-terminal-split") == nil, "A single-repository task opens one shell, not a split.")
        try assert(try query("task-terminal-pane-name") == nil, "A lone shell has no per-repository header.")
        try waitUntil(timeout: .seconds(5), "The panel settles against the window's right edge: \((try? query("task-terminal-panel"))??.bounds ?? []) in \(window)") {
            try self.query("task-terminal-panel").map { abs($0.right - windowRight) <= 2 } ?? false
        }
        let panel = try waitFor("task-terminal-panel")
        try assert(panel.left > sidebar.right, "The panel opens on the right, leaving the sidebar in place.")
        let conversation = try waitFor("conversation-scroll-view")
        try assert(panel.left < conversation.right, "The panel floats over the conversation's right side.")
        try assert(abs(conversation.left - conversationBefore.left) <= 1, "Opening the terminal does not move the conversation.")
        try assert(abs(conversation.width - conversationBefore.width) <= 1, "Opening the terminal does not resize the conversation.")
        _ = try waitFor(toggleID) { $0.value == "Shown" }
        try assertTokenText("task-terminal-title", equals: "Terminal")

        try assert(worktree.standardizedFileURL.path != repository.standardizedFileURL.path, "The terminal never opens in the source repository.")
        let resolvedWorktree = realPath(worktree)
        let expectedPrefix = "dir=\(resolvedWorktree) task=\(taskID) pid="
        try typeInTerminal(terminal, #"cd . && printf 'dir=%s task=%s pid=%s;\n' "$(pwd -P)" "$PLAYHOUSE_TASK_ID" "$$""#)
        var shellPID = ""
        try waitUntil(timeout: .seconds(20), "The shell runs in the task worktree with the task ID: \(String(reflecting: (try? query("task-terminal-view"))??.value))") {
            guard let pid = self.terminalNumber(after: expectedPrefix, in: try self.query("task-terminal-view")) else { return false }
            shellPID = pid
            return true
        }
        // Clear Dark's ANSI blue #6D96B4 (the emulator's own is different) on a solid black
        // background. Clear Light: blue #5685A8 on 93%-opaque white, within the pixel tolerance.
        try typeInTerminal(terminal, #"printf '\033[44m%24s\033[0m\n' ''"#)
        terminal = try waitFor("task-terminal-view")
        try waitUntil(timeout: .seconds(10), "ANSI blue renders in Clear Dark's blue.") {
            try self.captureContains((0x6D, 0x96, 0xB4), in: terminal)
        }
        // VTE's own default ANSI blue (#0000C0: its built-in palette's 0xC000 levels) is replaced.
        try assert(!(try captureContains((0x00, 0x00, 0xC0), in: terminal)), "The emulator's own default blue is replaced.")
        try assert(try captureContains((0x00, 0x00, 0x00), in: terminal, tolerance: 3), "The terminal uses a black background.")
        try attach("Terminal slid in from the right, running in the task worktree")

        // An appearance change reaches the window through the settings watch, which a loaded
        // machine (another case's app beside this one) can hold for more than ten seconds.
        _ = try runCLI(["settings", "set-appearance", "light"])
        try waitUntil(timeout: .seconds(30), "Light appearance switches the terminal to Clear Light's colors.") {
            try self.captureContains((0x56, 0x85, 0xA8), in: terminal) && !(try self.captureContains((0x00, 0x00, 0x00), in: terminal, tolerance: 3))
        }
        try assert(try captureContains((0xFF, 0xFF, 0xFF), in: terminal), "Clear Light uses a white background.")
        try attach("Terminal in light appearance uses the Clear Light profile")
        _ = try runCLI(["settings", "set-appearance", "dark"])
        try waitUntil(timeout: .seconds(30), "Returning to dark appearance restores the black background.") {
            try self.captureContains((0x00, 0x00, 0x00), in: terminal, tolerance: 3)
        }

        try click(waitFor("close-terminal-button"))
        try waitForAbsence("task-terminal-panel", timeout: .seconds(5))
        _ = try waitFor(toggleID) { $0.value == "Hidden" }
        try click(waitFor(toggleID))
        terminal = try waitFor("task-terminal-view", timeout: .seconds(5))
        try typeInTerminal(terminal, #"printf 'again=%s;\n' "$$""#)
        try waitUntil(timeout: .seconds(20), "Reopening the panel reaches the same shell.") {
            self.terminalNumber(after: "again=", in: try self.query("task-terminal-view")) == shellPID
        }
        try attach("Reopened terminal keeps the same shell session")

        // Dragging the left border resizes the panel, within limits, and the width is remembered.
        let openPanel = try waitFor("task-terminal-panel")
        let handle = try waitFor("terminal-resize-handle", timeout: .seconds(5))
        try assert(abs(handle.midX - openPanel.left) <= 6, "The resize handle is the panel's left border: \(handle.bounds) vs \(openPanel.bounds)")
        try hover(handle)
        try waitUntil(timeout: .seconds(3), "Hovering the terminal's border should show the resize cursor: \((try? systemCursorName()) ?? "")") {
            try self.cursorIsColumnResize()
        }
        let widthBefore = openPanel.width
        let conversationBeforeResize = try waitFor("conversation-scroll-view")
        try drag(from: (handle.midX, handle.midY), to: (handle.midX - 50, handle.midY), press: 0.2, hold: 0.3)
        let widened = try waitFor("task-terminal-panel", timeout: .seconds(5)) { abs($0.width - (widthBefore + 50)) <= 6 }
        try assert(abs(widened.right - windowRight) <= 2, "The panel stays against the right edge.")
        try assert(abs((try waitFor("conversation-scroll-view")).width - conversationBeforeResize.width) <= 1, "Resizing does not resize the conversation.")
        try attach("Terminal widened by dragging its left border")
        try click(waitFor("close-terminal-button"))
        try waitForAbsence("task-terminal-panel", timeout: .seconds(5))
        try click(waitFor(toggleID))
        _ = try waitFor("task-terminal-panel", timeout: .seconds(5)) { abs($0.width - widened.width) <= 2 }
        var resize = try waitFor("terminal-resize-handle")
        try drag(from: (resize.midX, resize.midY), to: (resize.midX + 900, resize.midY), press: 0.2, hold: 0.3)
        _ = try waitFor("task-terminal-panel", timeout: .seconds(5)) { abs($0.width - 320) <= 3 }
        resize = try waitFor("terminal-resize-handle")
        try drag(from: (resize.midX, resize.midY), to: (max(1, resize.midX - 3000), resize.midY), press: 0.2, hold: 0.3)
        _ = try waitFor("task-terminal-panel", timeout: .seconds(5)) { abs($0.left - (sidebar.right + 1 + 260)) <= 4 }
        terminal = try waitFor("task-terminal-view")

        try typeInTerminal(terminal, "exit")
        let exitStatus = try waitFor("task-terminal-exit-status", timeout: .seconds(10))
        let exitText = accessibleLabelOrValue(of: exitStatus)
        try assert(exitText.hasPrefix("Shell exited"), exitText)
        try attach("Terminal reports the shell exited and offers Restart")
        try click(waitFor("restart-terminal-button"))
        try waitForAbsence("task-terminal-exit-status", timeout: .seconds(5))
        terminal = try waitFor("task-terminal-view", timeout: .seconds(5))
        try typeInTerminal(terminal, #"printf 'dir=%s task=%s pid=%s;\n' "$(pwd -P)" "$PLAYHOUSE_TASK_ID" "$$""#)
        var restartedPID = ""
        try waitUntil(timeout: .seconds(20), "The restarted shell runs in the task worktree.") {
            guard let pid = self.terminalNumber(after: expectedPrefix, in: try self.query("task-terminal-view")) else { return false }
            restartedPID = pid
            return true
        }
        try assert(restartedPID != shellPID, "Restart starts a new shell process.")
        try click(waitFor(toggleID))
        try waitForAbsence("task-terminal-panel", timeout: .seconds(5))

        // A worktree that is missing shows an error with Try Again, which recovers once it is back.
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        // The terminal falls back to a task's next existing worktree, so every one is moved aside.
        let pendingWorktrees = try unwrap((try taskRecord(id: pendingTaskID))?["repositoryWorktrees"] as? [[String: Any]], "the worktrees")
            .compactMap { $0["worktreePath"] as? String }
        try assert(pendingWorktrees.count == 2, "The pending task has two worktrees: \(pendingWorktrees)")
        let pendingWorktree = try unwrap(pendingWorktrees.first, "the first worktree")
        for path in pendingWorktrees {
            try FileManager.default.moveItem(at: URL(fileURLWithPath: path, isDirectory: true), to: URL(fileURLWithPath: path + "-moved", isDirectory: true))
        }
        try openTask(named: "Pending Terminal Task")
        try click(waitFor(toggleID, timeout: .seconds(10)) { $0.enabled })
        _ = try waitFor("task-terminal-error", timeout: .seconds(10))
        let errorText = accessibleLabelOrValue(of: try waitFor("task-terminal-error-message"))
        try assert(errorText.contains("no longer exists"), errorText)
        try assert(try query("task-terminal-view") == nil, "No shell starts without the worktree.")
        try attach("Terminal panel reports a missing worktree and offers Try Again")
        for path in pendingWorktrees {
            try FileManager.default.moveItem(at: URL(fileURLWithPath: path + "-moved", isDirectory: true), to: URL(fileURLWithPath: path, isDirectory: true))
        }
        try click(waitFor("retry-terminal-button"))
        terminal = try waitFor("task-terminal-view", timeout: .seconds(10))
        try assert(try query("task-terminal-error") == nil, "Try Again clears the error")
        try assert(pendingWorktree != repository.standardizedFileURL.path, "The pending task's worktree is not the source repository")
        let resolvedPendingWorktree = realPath(URL(fileURLWithPath: pendingWorktree))
        try typeInTerminal(terminal, #"printf 'dir=%s pid=%s;\n' "$(pwd -P)" "$$""#)
        try waitUntil(timeout: .seconds(20), "The retried shell runs in the task's worktree.") {
            self.terminalNumber(after: "dir=\(resolvedPendingWorktree) pid=", in: try self.query("task-terminal-view")) != nil
        }
        try attach("Try Again opens the shell once the worktree is back")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try click(waitFor("chat-sidebar-button"))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try query(toggleID) == nil, "The standalone chat has no task sidebar, so no terminal button.")
    }

    // case-contract: test_task_terminal_splits_per_repository_worktree | A task with more than one created repository worktree opens its terminal as a split view with one shell per worktree. The CLI reports one pane per created worktree, in the task's repository order, each naming its source repository's folder and opening in that repository's worktree, never in a source repository, and the launch's directory is the first pane's; a single-repository task reports exactly one pane, and a worktree that no longer exists is left out while the others still open. In the app, opening the terminal for a two-repository task stacks one terminal pane per worktree in the panel, the first above the second, each headed by its repository's name and each shell running in its own worktree as a different process; hiding and reopening the panel keeps both shells. Exiting one pane's shell offers Restart only in that pane while the other shell keeps running, and Restart starts a new shell in that pane's worktree. A repository added to the task while its shells run gets its own pane when the panel is next opened, while the existing shells keep running.
    func test_task_terminal_splits_per_repository_worktree() throws {
        let repositories = try ["split-web", "split-api", "split-docs"].map { try makeReadmeRepository($0, contents: "\($0)\n") }
        let created = try runCLI(["task", "create", "--title", "Split Terminal Task", "--prompt", Self.fixtureTaskPrompt])
        let taskID = try unwrap((created["result"] as? [String: Any])?["id"] as? String, "the task id")
        var worktrees: [String] = []
        for repository in repositories.prefix(2) {
            let added = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
            let records = try unwrap((added["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]], "the worktrees")
            let record = try unwrap(records.first { $0["repositoryPath"] as? String == repository.path }, "the worktree record")
            try assert(record["isPending"] as? Bool == false, "The worktree is created: \(record)")
            worktrees.append(realPath(URL(fileURLWithPath: try unwrap(record["worktreePath"] as? String, "the worktree path"))))
        }
        let launch = try unwrap(try runCLI(["task", "terminal", taskID])["result"] as? [String: Any], "the launch")
        try assert((launch["panes"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["split-web", "split-api"], "One pane per worktree: \(launch)")

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Split Terminal Task")
        let toggleID = "toggle-terminal-button"
        try click(waitFor(toggleID, timeout: .seconds(10)) { $0.enabled })
        _ = try waitFor("task-terminal-panel", timeout: .seconds(5))
        _ = try waitFor("task-terminal-split", timeout: .seconds(10))
        func panes() throws -> [AccessibleElement] { try queryAll("task-terminal-pane").sorted { $0.top < $1.top } }
        func paneElements(_ id: String) throws -> [AccessibleElement] { try queryAll(id).sorted { $0.top < $1.top } }
        try waitUntil(timeout: .seconds(10), "One pane per worktree: \((try? panes().count) ?? 0)") { try panes().count == 2 }
        let titles = try paneElements("task-terminal-pane-name")
        try assert(titles.map { accessibleLabelOrValue(of: $0) } == ["split-web", "split-api"], "Each pane is headed by its repository's name: \(titles)")
        var split = try panes()
        try assert(split[0].bottom <= split[1].top + 2, "The first worktree's shell sits above the second's: \(split.map(\.bounds))")
        try assert(abs(split[0].width - split[1].width) <= 2, "The panes share the panel's width.")
        try assert(split[0].height >= 80 && split[1].height >= 80, "Each pane keeps room for its shell: \(split.map(\.bounds))")

        func shellPID(in index: Int, worktree: String, tag: String) throws -> String? {
            var terminals = try paneElements("task-terminal-view")
            guard terminals.count > index else { return nil }
            try typeInTerminal(terminals[index], "printf '\(tag)=%s pid=%s;\\n' \"$(pwd -P)\" \"$$\"")
            var pid: String?
            _ = try? waitUntil(timeout: .seconds(20)) {
                terminals = try paneElements("task-terminal-view")
                pid = terminals.count > index ? self.terminalNumber(after: "\(tag)=\(worktree) pid=", in: terminals[index]) : nil
                return pid != nil
            }
            return pid
        }
        let webPID = try unwrap(try shellPID(in: 0, worktree: worktrees[0], tag: "web"), "The first pane's shell runs in the first worktree.")
        let apiPID = try unwrap(try shellPID(in: 1, worktree: worktrees[1], tag: "api"), "The second pane's shell runs in the second worktree.")
        try assert(webPID != apiPID, "Each pane runs its own shell.")
        try attach("Two-repository task opens a split terminal, one shell per worktree")

        try click(waitFor("close-terminal-button"))
        try waitForAbsence("task-terminal-panel", timeout: .seconds(5))
        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(10), "Both panes come back") { try panes().count == 2 }
        try assert(try shellPID(in: 0, worktree: worktrees[0], tag: "webagain") == webPID, "Reopening keeps the first shell.")
        try assert(try shellPID(in: 1, worktree: worktrees[1], tag: "apiagain") == apiPID, "Reopening keeps the second shell.")

        // Exiting one shell offers Restart only in its own pane; the other keeps running.
        try typeInTerminal(try paneElements("task-terminal-view")[1], "exit")
        _ = try waitFor("task-terminal-exit-status", timeout: .seconds(10))
        split = try panes()
        let exitReports = try queryAll("task-terminal-exit-status")
        let restartButtons = try queryAll("restart-terminal-button")
        func contains(_ outer: AccessibleElement, _ inner: AccessibleElement) -> Bool {
            inner.left >= outer.left && inner.right <= outer.right && inner.top >= outer.top && inner.bottom <= outer.bottom
        }
        try assert(exitReports.count == 1, "The other pane's shell is unaffected: \(exitReports.count)")
        try assert(restartButtons.count == 1, "Only the exited pane offers Restart: \(restartButtons.count)")
        try assert(contains(split[1], exitReports[0]), "The exit report sits in the exited pane.")
        try assert(contains(split[1], restartButtons[0]), "Restart sits in the exited pane.")
        try assert(!contains(split[0], restartButtons[0]), "The running pane offers no Restart.")
        try assert(try shellPID(in: 0, worktree: worktrees[0], tag: "webstill") == webPID, "The first shell keeps running.")
        try attach("One pane's shell exited; Restart is offered only there")
        try click(restartButtons[0])
        try waitForAbsence("task-terminal-exit-status", timeout: .seconds(5))
        let restartedPID = try unwrap(try shellPID(in: 1, worktree: worktrees[1], tag: "apinew"), "Restart opens a shell in that pane's worktree.")
        try assert(restartedPID != apiPID, "Restart starts a new shell process.")
        try assert(try shellPID(in: 0, worktree: worktrees[0], tag: "webafter") == webPID, "Restarting one pane leaves the other shell running.")

        // A repository added while the shells run gets its own pane the next time the panel opens.
        let added = try runCLI(["task", "repository", "add", taskID, "--repo", repositories[2].path])
        let docsRecord = try unwrap(((added["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?
            .first { $0["repositoryPath"] as? String == repositories[2].path }, "the docs worktree")
        let docsWorktree = realPath(URL(fileURLWithPath: try unwrap(docsRecord["worktreePath"] as? String, "the docs worktree path")))
        try click(waitFor("close-terminal-button"))
        try waitForAbsence("task-terminal-panel", timeout: .seconds(5))
        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(10), "The added repository's worktree gets a pane: \((try? panes().count) ?? 0)") { try panes().count == 3 }
        try assert(accessibleLabelOrValue(of: try paneElements("task-terminal-pane-name").last) == "split-docs", "The new pane names its repository")
        try assert(try shellPID(in: 2, worktree: docsWorktree, tag: "docs") != nil, "The new pane's shell runs in the added worktree.")
        try assert(try shellPID(in: 0, worktree: worktrees[0], tag: "webkept") == webPID, "Existing shells keep running.")
        try assert(try shellPID(in: 1, worktree: worktrees[1], tag: "apikept") == restartedPID, "The restarted shell keeps running.")
        try attach("A repository added later gets its own pane in the split")
    }

    // MARK: - Scheduled tasks

    func replaceComposerText(with text: String) throws {
        try replaceText(in: waitFor("message-composer", timeout: .seconds(15)), with: text)
        _ = try waitFor("message-composer") { $0.text == text }
    }

    @discardableResult
    func openScheduleHint() throws -> AccessibleElement {
        try click(waitFor("schedule-task-button", timeout: .seconds(10)))
        return try waitFor("schedule-hint", timeout: .seconds(5))
    }

    /// Opens a scheduled task row's actions menu and chooses an item, by its identifier or title.
    func clickScheduledTaskMenuItem(taskID: String, item identifier: String, title: String) throws {
        try click(waitFor("scheduled-task-actions-\(taskID)", timeout: .seconds(10)))
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if let item = try query(identifier) ?? query("name:\(title)") {
                try click(item)
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        try? attach("failure-window")
        throw LinuxUITestFailure(message: "\(title) should be in the row's menu.")
    }

    func closeScheduledTasksPopover() throws {
        guard try query("plugin-surface-scheduled-tasks") != nil else { return }
        try keys("Escape")
        try waitForAbsence("plugin-surface-scheduled-tasks", timeout: .seconds(5))
    }

    func closeScheduleHintAndReturnToPage() throws {
        if try query("schedule-hint") != nil {
            try keys("Escape")
            try waitForAbsence("schedule-hint", timeout: .seconds(5))
        }
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("back-to-board-button", timeout: .seconds(10))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "The Scheduled Tasks popover closed for the task.")
        try openScheduledTasksPopover()
        _ = try waitFor("scheduled-tasks-empty", timeout: .seconds(10))
    }

    /// Steps the hint's date field a step later, as the macOS helper steps its date picker's first
    /// field up with the arrow key; the GTK field steps by a minute. Returns the hint's new summary.
    func moveScheduledTimeInHint() throws -> String {
        try openScheduleHint()
        let original = accessibleLabelOrValue(of: try waitFor("schedule-summary"))
        try click(waitFor("schedule-date-picker", timeout: .seconds(5)))
        try keys("Up")
        try waitUntil(timeout: .seconds(5), "Stepping the date field changes the hint's time.") {
            self.accessibleLabelOrValue(of: try self.query("schedule-summary")) != original
        }
        try assert(try query("schedule-hint") != nil, "Stepping keeps the hint open.")
        try assert(try waitFor("schedule-done-button").enabled, "The stepped time can be saved.")
        return accessibleLabelOrValue(of: try waitFor("schedule-summary"))
    }

    func stepSafeScheduleDate() -> Date {
        let calendar = Calendar.current
        let year = calendar.component(.year, from: Date()) + 1
        return calendar.date(from: DateComponents(year: year, month: 6, day: 15, hour: 10)) ?? Date().addingTimeInterval(86_400 * 30)
    }

    func scheduledAt(taskID: String) -> Date? {
        scheduleDate(((try? taskRecord(id: taskID))?["schedule"] as? [String: Any])?["scheduledAt"] as? String)
    }

    func claudeFixturePrompts() -> [String] {
        guard let executable = claudeFixtureExecutable,
              let data = FileManager.default.contents(atPath: executable + ".history"),
              let history = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let turns = history["turns"] as? [[String: Any]] else { return [] }
        return turns.compactMap { $0["userText"] as? String }
    }

    func taskSchedule(_ id: String) -> [String: Any]? {
        (try? taskRecord(id: id))??["schedule"] as? [String: Any]
    }

    // case-contract: test_schedule_recurring_template_hidden_and_spawns_runs | A recurring schedule needs a title, and a weekday when it repeats weekly; once confirmed, its template is absent from the board and task list but listed by schedule list and in the Scheduled Tasks popover. A due tick creates a new board task with the schedule's title and context folders, linked by scheduleSourceTaskID, sends the prompt, records the run on the template and advances its next run by one day. The popover reflects pause and resume while the store write is blocked, and separate CLI reads see the new state after each save. A paused schedule doesn't fire, Run now starts a run immediately, and clearing the schedule turns the template into an ordinary Backlog task. A run saves no pull request mode of its own: it takes the one the pull-request-mode plugin keeps for its schedule (a Manual schedule's run reaches Review in Manual mode), and once that is changed to PR a later run reaches Review in PR mode. Saving PR for the tasks saved while PR was the default (once, at a first launch since Manual became the default) leaves such a run with no mode of its own, still inheriting its schedule's, while a run whose schedule was deleted gets PR saved as its own. `task pr mode` reads a run with no mode of its own through its schedule's (a schedule set to green reads green on its run), and `task pr mode <run> set manual` saves Manual as the run's own, overriding its schedule's. The template's last run is the latest run, and the Scheduled Tasks popover's Open Last Run closes the popover and opens that run, so going back from it returns to the board.
    func test_schedule_recurring_template_hidden_and_spawns_runs() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-schedule-recurring")
        try launchApp(defaultParent: fixture.parent.path)
        let templateID = try unwrap((try runCLI([
            "task", "create", "--title", "Recurring template", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the template id")
        try openTask(named: "Recurring template")
        try replaceComposerText(with: "Tell me a story.")
        try openScheduleHint()
        try click(waitFor("schedule-kind-picker-1", timeout: .seconds(5)) { $0.name == "Recurring" || $0.label == "Recurring" })
        let title = try waitFor("schedule-title-field", timeout: .seconds(5))
        _ = try waitFor("schedule-repeat-picker")
        try replaceText(in: title, with: "")
        _ = try waitFor("schedule-done-button") { !$0.enabled }
        try type("Daily standup")
        _ = try waitFor("schedule-done-button", timeout: .seconds(5)) { $0.enabled }
        try attach("Schedule hint for a recurring task with its title")
        try click(waitFor("schedule-done-button"))
        try click(waitFor("send-message-button", timeout: .seconds(5)) { $0.name == "Schedule task" })
        _ = try waitFor("board-title", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The recurring schedule is saved") { self.taskSchedule(templateID)?["kind"] as? String == "recurring" }
        Thread.sleep(forTimeInterval: 1)
        try assert(try query("task-card-\(templateID)") == nil, "A recurring template isn't a board task.")
        let boardTasks = (try runCLI(["task", "list"])["result"] as? [String: Any])?["tasks"] as? [[String: Any]] ?? []
        try assert(!boardTasks.contains { $0["id"] as? String == templateID }, "A recurring template isn't in task list.")
        try attach("Board after scheduling a recurring task shows no template card")
        try assertCLIError(try runCLI(["schedule", "set", templateID, "--prompt", "Tell me a story.", "--repeat", "weekly", "--title", "Standup"], expectedStatus: 2),
                           code: "invalid_argument")

        try openScheduledTasksPopover()
        let surface = try waitFor("plugin-surface-scheduled-tasks")
        try assert(abs(surface.width - 400) <= 30, "Scheduled Tasks is a popover, not a page over the board: \(surface.bounds)")
        try assert(try query("board-title") != nil, "The board stays in view behind the popover.")
        _ = try waitFor("scheduled-task-row-\(templateID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: try waitFor("scheduled-task-title-\(templateID)")) == "Daily standup", "The row shows the title")
        try assert(accessibleLabelOrValue(of: try waitFor("scheduled-task-summary-\(templateID)")).hasPrefix("Every day at 09:00"), "The row shows the repeat")
        try attach("Scheduled Tasks popover lists the recurring task")
        try attach("Scheduled Tasks popover detail", elementID: "plugin-surface-scheduled-tasks")

        let firstRun = try unwrap(scheduleDate(taskSchedule(templateID)?["scheduledAt"] as? String), "the first run")
        // A run has no mode of its own: the pull-request-mode plugin gives it the one its schedule was given.
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", templateID, "--value", #""manual""#])
        func reviewModes(_ taskID: String) -> [String] {
            ((try? diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == "plugin.pull_request_mode.review" && $0["taskID"] as? String == taskID
            }.compactMap { $0["mode"] as? String }
        }
        func savedMode(_ taskID: String) -> Any? {
            ((try? runCLI(["plugin", "state", "--id", "pull-request-mode"])["result"] as? [String: Any])?["state"] as? [String: Any])?[taskID]
        }
        let fired = try unwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(firstRun.addingTimeInterval(600))], extraEnvironment: environment)["result"] as? [String: Any], "the tick")
        let runID = try unwrap((fired["fired"] as? [[String: Any]])?.first?["taskID"] as? String, "the run id")
        try assert(runID != templateID, "Each run is a new task.")
        try waitForStatus(runID, "Review", timeout: .seconds(60))
        let run = try unwrap(try taskRecord(id: runID), "the run")
        try assert(run["title"] as? String == "Daily standup" && run["scheduleSourceTaskID"] as? String == templateID, "The run is linked: \(run)")
        try assert(run["contextFolders"] as? [String] == (try taskRecord(id: templateID))?["contextFolders"] as? [String], "A run takes the schedule's context folders.")
        try assert(claudeFixturePrompts().contains("Tell me a story."), "The run sent the prompt")
        try assert(savedMode(runID) == nil, "A run saves no mode of its own.")
        try waitUntil(timeout: .seconds(15), "The run reached Review in its schedule's Manual mode: \(reviewModes(runID))") { reviewModes(runID) == ["manual"] }
        // Saving PR for the tasks saved while PR was the default leaves a run whose schedule exists
        // inheriting its schedule's mode.
        func pinPasses() -> Int { ((try? diagnosticEvents()) ?? []).filter { $0["event"] as? String == "plugin.pull_request_mode.pinned" }.count }
        let pinPassesBefore = pinPasses()
        try deletePreference("existingTaskPullRequestModesPinned")
        try assert(savedMode(runID) == nil, "A run whose schedule exists keeps no mode of its own.")
        try assert(savedMode(templateID) as? String == "manual", "A schedule's chosen mode is kept.")
        try waitUntil(timeout: .seconds(5), "Saving PR for existing tasks ran again once its flag was forgotten: \(pinPasses() - pinPassesBefore)") {
            pinPasses() == pinPassesBefore + 1
        }
        // task pr mode reads a run's mode through its schedule's, and saves a choice for the run, Manual
        // included, as the run's own, so it overrides its schedule's.
        func cliMode(_ taskID: String) throws -> String? { (try runCLI(["task", "pr", "mode", taskID])["result"] as? [String: Any])?["mode"] as? String }
        try assert(try cliMode(runID) == "manual", "A run reads its schedule's Manual mode")
        _ = try runCLI(["task", "pr", "mode", templateID, "set", "green"])
        try assert(try cliMode(runID) == "green", "A run with no mode of its own reads its schedule's.")
        _ = try runCLI(["task", "pr", "mode", runID, "set", "manual"])
        try assert(savedMode(runID) as? String == "manual", "A run keeps Manual as its own, overriding its schedule's.")
        try assert(try cliMode(runID) == "manual", "task pr mode reads the run's own Manual")
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", runID, "--value", "null"])
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", templateID, "--value", #""manual""#])
        let advanced = try unwrap(scheduleDate(taskSchedule(templateID)?["scheduledAt"] as? String), "the next run")
        try assert(abs(advanced.timeIntervalSince(firstRun) - 86400) <= 3600, "A daily schedule advances by one day.")

        let activeID = "scheduled-task-active-\(templateID)"
        let summaryID = "scheduled-task-summary-\(templateID)"
        do {
            let barrier = try LinuxRecordLockBarrier.taskStoreWrite(dataDirectory: dataDirectory)
            try click(waitFor(activeID, timeout: .seconds(5)))
            try waitUntil(timeout: .seconds(5), "Pausing updates the row while the store write is blocked.") {
                try self.query(activeID)?.checked == false
                    && self.accessibleLabelOrValue(of: self.query(summaryID)).hasSuffix("Paused")
            }
            try barrier.release()
        }
        try waitUntil(timeout: .seconds(10), "The row's switch pauses the schedule.") { self.taskSchedule(templateID)?["paused"] as? Bool == true }
        try attach("Scheduled Tasks popover with schedule paused")
        let nextRun = try unwrap(scheduleDate(taskSchedule(templateID)?["scheduledAt"] as? String), "the next run")
        let quiet = try unwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(nextRun.addingTimeInterval(600))], extraEnvironment: environment)["result"] as? [String: Any], "the tick")
        try assert((quiet["fired"] as? [Any])?.count == 0, "A paused schedule doesn't fire.")
        do {
            let barrier = try LinuxRecordLockBarrier.taskStoreWrite(dataDirectory: dataDirectory)
            try click(waitFor(activeID))
            try waitUntil(timeout: .seconds(5), "Resuming updates the row while the store write is blocked.") {
                try self.query(activeID)?.checked == true
                    && self.accessibleLabelOrValue(of: self.query(summaryID)).contains(" · Next ")
            }
            try barrier.release()
        }
        try waitUntil(timeout: .seconds(10), "The switch resumes the schedule.") { self.taskSchedule(templateID)?["paused"] as? Bool == false }
        try attach("Scheduled Tasks popover with schedule active")

        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", templateID, "--value", #""pr""#])
        try clickScheduledTaskMenuItem(taskID: templateID, item: "scheduled-task-run-now-\(templateID)", title: "Run Now")
        var nowRunID: String?
        try waitUntil(timeout: .seconds(20), "Run Now starts another run.") {
            let runs = (try self.runCLI(["task", "list"])["result"] as? [String: Any])?["tasks"] as? [[String: Any]] ?? []
            nowRunID = runs.first { $0["scheduleSourceTaskID"] as? String == templateID && $0["id"] as? String != runID }?["id"] as? String
            return runs.filter { $0["scheduleSourceTaskID"] as? String == templateID }.count == 2
        }
        let secondRunID = try unwrap(nowRunID, "the second run")
        try waitUntil(timeout: .seconds(60), "With the schedule set to PR, a run is in PR mode: \(reviewModes(secondRunID))") { reviewModes(secondRunID) == ["pr"] }

        try closeScheduledTasksPopover()
        _ = try waitFor("task-card-\(runID)", timeout: .seconds(10))
        try attach("Recurring runs appear on the board as ordinary tasks")

        // Open Last Run closes the popover for the run, an ordinary task.
        try waitUntil(timeout: .seconds(10), "The template's last run is the latest run") { self.taskSchedule(templateID)?["lastRunTaskID"] as? String == secondRunID }
        try openScheduledTasksPopover()
        try clickScheduledTaskMenuItem(taskID: templateID, item: "scheduled-task-last-run-\(templateID)", title: "Open Last Run")
        try waitUntil(timeout: .seconds(40), "Open Last Run opens the run.") {
            self.accessibleLabelOrValue(of: try self.query("task-view-title")) == "Daily standup"
        }
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "The popover closed for the run.")
        try attach("Open Last Run opens the schedule's latest run")
        try click(waitFor("back-to-board-button"))
        try waitForAbsence("back-to-board-button", timeout: .seconds(10))
        _ = try waitFor("task-card-\(secondRunID)", timeout: .seconds(10))
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "The popover stays closed after the run.")
        _ = try runCLI(["schedule", "clear", templateID])
        _ = try waitFor("task-card-\(templateID)", timeout: .seconds(10))
        // A run whose schedule is gone was in PR mode while PR was the default, so it gets PR saved as its own.
        try assert((try runCLI(["task", "delete", templateID])["result"] as? [String: Any])?["deleted"] as? Bool == true, "The template is deleted")
        try waitForAbsence("task-card-\(templateID)", timeout: .seconds(10))
        try deletePreference("existingTaskPullRequestModesPinned")
        try waitUntil(timeout: .seconds(5), "A run whose schedule was deleted gets PR saved as its own.") { savedMode(runID) as? String == "pr" }
        try waitUntil(timeout: .seconds(5), "Saving PR for existing tasks ran again once its flag was forgotten: \(pinPasses() - pinPassesBefore)") {
            pinPasses() == pinPassesBefore + 2
        }
    }

    // case-contract: test_scheduled_task_edit_and_page_management | At launch the board's first frame already shows the Scheduled Tasks sidebar button: the window reads the plugins, and the usage the sidebar's bottom sections show, before it builds the board, and the sidebar records what it showed when it first appeared (board.sidebar.shown lists the main sidebar's plugins, Scheduled Tasks among them); plugin list from a freshly started daemon reports the Scheduled Tasks plugin, enabled, at the main sidebar as a popover. The Scheduled Tasks sidebar button opens the Scheduled Tasks popover beside it, over the board, with its content in the popover's first frame and the window staying active while it shows, whose New Task (header, or the button in the empty popover) closes the popover and opens a task conversation with the schedule hint already open on Recurring; opening a scheduled task from it closes it too, so going back returns to the bare board. Opening a scheduled task shows its confirmed prompt with the schedule button on and Send in schedule mode, and its hint shows the saved repeat, day and time; changing its title and repeat in the hint and confirming with Send persists across fresh CLI reads, keeps the time, and starts no turn. Deleting a schedule removes it from schedule list and from the popover. Done in the hint of a task that is already scheduled once saves the moved time at once, without Send, keeping its prompt, Backlog state and Send's schedule mode, starting no turn, and the hint reopens on that time; schedule set without --prompt likewise moves a scheduled task while keeping its prompt and mode, and still rejects a task with no schedule with invalid_argument. Remove in the hint clears a saved schedule as well, turning the clock off and keeping the prompt in the composer, and schedule set rejects --mode, --model or --image without --prompt with invalid_argument. An existing conversation's scheduled message is moved the same way, keeping its prompt, the composer draft and the task's Review state; after it is scheduled, and after the conversation is reopened, the message stays in the composer as its draft and Send sends again while the clock stays on and the hint shows the saved time. Clearing an existing conversation's scheduled message sends nothing; in the hint, Remove leaves the message in the composer, and a composer draft already there is kept. Sending a one-time scheduled task by hand ends its schedule, so a later tick sends nothing more; a recurring template rejects a send with invalid_transition; and clearing a schedule keeps its prompt as the task's draft.
    func test_scheduled_task_edit_and_page_management() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-schedule-edit")
        // The app's frame log says which controls each painted frame showed.
        let frameLog = artifacts.appendingPathComponent("painted-frames.log")
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: [
            "PLAYHOUSE_LINUX_PERF": frameLog.path,
            "PLAYHOUSE_LINUX_PERF_WATCH": "board-title,plugin-entry-scheduled-tasks,plugin-surface-scheduled-tasks",
        ])
        // The window read the plugins before it built the board, so the sidebar had the button when it appeared.
        var shown: [String: Any]?
        try waitUntil(timeout: .seconds(10), "The board's sidebar records what it showed when it appeared.") {
            shown = try self.diagnosticEvents().first { $0["event"] as? String == "board.sidebar.shown" }
            return shown != nil
        }
        try assert(((shown?["mainSidebarPlugins"] as? String) ?? "").split(separator: ",").contains("scheduled-tasks"),
                   "The board's sidebar has the Scheduled Tasks button when it first appears: \(shown ?? [:])")
        let launch = paintedFrames(frameLog)
        let board = try unwrap(launch.firstIndex { $0.shown.contains("board-title") }, "a frame showing the board: \(launch)")
        try assert(launch.firstIndex { $0.shown.contains("plugin-entry-scheduled-tasks") } == board,
                   "The Scheduled Tasks button comes with the board's first frame, not after it: \(launch)")
        try waitUntil(timeout: .seconds(10), "The window is active before the popover opens") {
            self.perfMarks(frameLog).last { $0.hasPrefix("window-") } == "window-active"
        }
        let beforeOpening = (frames: paintedFrames(frameLog).count, marks: perfMarks(frameLog).count)
        try openScheduledTasksPopover()
        // The popover's first frame already shows its content, and the window stays active while it
        // shows: on X11 its keyboard grab reached the window as a focus loss, and the window was laid
        // out again before the popover could draw.
        let opened = Array(paintedFrames(frameLog).dropFirst(beforeOpening.frames))
        let firstPopupFrame = try unwrap(opened.firstIndex { $0.popup }, "a frame drawing the popover: \(opened)")
        try assert(opened.firstIndex { $0.shown.contains("plugin-surface-scheduled-tasks") } == firstPopupFrame,
                   "The popover's first frame shows its content: \(opened)")
        let marksWhileOpen = Array(perfMarks(frameLog).dropFirst(beforeOpening.marks))
        try assert(!marksWhileOpen.contains("window-inactive"), "Opening the popover leaves the window active: \(marksWhileOpen)")
        _ = try waitFor("scheduled-tasks-empty", timeout: .seconds(5))
        _ = try waitFor("scheduled-tasks-empty-new-task-button")
        try attach("Scheduled Tasks popover with no schedules")

        // The empty-state button and the header button both open the same conversation with the hint on Recurring.
        try click(waitFor("scheduled-tasks-empty-new-task-button"))
        _ = try waitFor("schedule-hint", timeout: .seconds(40))
        _ = try waitFor("schedule-title-field", timeout: .seconds(5))
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "New Task closes the popover.")
        try attach("Empty-state New Task opens the schedule hint")
        try closeScheduleHintAndReturnToPage()

        try click(waitFor("scheduled-new-task-button"))
        _ = try waitFor("schedule-hint", timeout: .seconds(40))
        let title = try waitFor("schedule-title-field", timeout: .seconds(5))
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "The header New Task closes the popover.")
        try attach("New Task from the popover opens with the schedule hint")
        try click(title)
        try type("Morning summary")
        try click(waitFor("schedule-done-button") { $0.enabled })
        try waitForAbsence("schedule-hint")
        try replaceComposerText(with: "Summarize the week.")
        try click(waitFor("send-message-button", timeout: .seconds(5)) { $0.name == "Schedule task" })

        _ = try waitFor("board-title", timeout: .seconds(10))
        try openScheduledTasksPopover()
        _ = try waitFor("scheduled-task-row-*", timeout: .seconds(10))
        let listed = try unwrap((try runCLI(["schedule", "list"])["result"] as? [String: Any])?["tasks"] as? [[String: Any]], "the schedules")
        try assert(listed.count == 1, "One schedule: \(listed)")
        let taskID = try unwrap(listed.first?["id"] as? String, "the schedule id")
        try assert(listed.first?["title"] as? String == "Morning summary", "The schedule's title: \(listed)")

        // A non-default schedule, so reopening proves the hint loads what was saved.
        _ = try runCLI(["schedule", "set", taskID, "--prompt", "Summarize the week.", "--repeat", "weekly", "--weekday", "fri", "--time", "17:15", "--title", "Morning summary"])
        try waitUntil(timeout: .seconds(10), "The row shows the saved repeat") {
            self.accessibleLabelOrValue(of: try self.query("scheduled-task-summary-\(taskID)")).hasPrefix("Fridays at 17:15")
        }
        try click(waitFor("scheduled-task-open-\(taskID)"))
        _ = try waitFor("message-composer", timeout: .seconds(40)) { $0.text == "Summarize the week." }
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "Opening a schedule closes the popover.")
        try assert(try waitFor("schedule-task-button").value == "On", "The clock is on")
        try assert(try waitFor("send-message-button").name == "Schedule task", "Send stays in schedule mode while editing.")
        try attach("Editing a scheduled task keeps Send in schedule mode")
        try openScheduleHint()
        try assert(try waitFor("schedule-title-field").text == "Morning summary", "The hint shows the saved title")
        try assert(accessibleLabelOrValue(of: try waitFor("schedule-summary")).hasPrefix("Fridays at 17:15"), "The hint shows the saved repeat, day and time.")
        try replaceText(in: waitFor("schedule-title-field"), with: "Weekday summary")
        try click(waitFor("schedule-repeat-picker"))
        try click(waitFor("name:Weekdays", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(5), "The hint shows the new repeat") {
            self.accessibleLabelOrValue(of: try self.query("schedule-summary")).hasPrefix("Weekdays at 17:15")
        }
        try attach("Hint edited to a new title and repeat")
        try click(waitFor("schedule-done-button"))
        try waitForAbsence("schedule-hint")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(10), "Confirming with Send saves the edit.") { (try? self.taskRecord(id: taskID))??["title"] as? String == "Weekday summary" }
        let edited = try unwrap(try taskRecord(id: taskID), "the edited task")
        let recurrence = try unwrap((edited["schedule"] as? [String: Any])?["recurrence"] as? [String: Any], "the recurrence")
        try assert(recurrence["preset"] as? String == "weekdays" && recurrence["hour"] as? Int == 17 && recurrence["minute"] as? Int == 15,
                   "The edit keeps the time: \(recurrence)")
        try assert(edited["claudeSessionID"] as? String == nil && edited["codexThreadID"] as? String == nil, "Editing a schedule starts no turn.")
        if let back = try query("back-to-board-button") { try click(back) }
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openScheduledTasksPopover()
        try waitUntil(timeout: .seconds(10), "The row shows the edited title") {
            self.accessibleLabelOrValue(of: try self.query("scheduled-task-title-\(taskID)")) == "Weekday summary"
        }
        try attach("Scheduled Tasks popover after editing the title and repeat")

        try assertCLIError(try runCLI(["conversation", "send", taskID, "--message", "Run the template."], expectedStatus: 1, extraEnvironment: environment),
                           code: "invalid_transition")
        try assert(claudeFixturePrompts().isEmpty, "A recurring template never runs itself.")

        try clickScheduledTaskMenuItem(taskID: taskID, item: "scheduled-task-delete-\(taskID)", title: "Delete…")
        // The built-in plugin asks with `ui.confirm`, shown inside the popover.
        let confirm = try waitFor("plugin-confirm-button", timeout: .seconds(5))
        try assert(try query("plugin-surface-scheduled-tasks") != nil, "The popover stays open while Delete asks.")
        try attach("Delete asks inside the Scheduled Tasks popover")
        try click(confirm)
        try waitForAbsence("scheduled-task-row-\(taskID)", timeout: .seconds(10))
        try assert(try query("plugin-surface-scheduled-tasks") != nil, "The popover stays open through the confirmation dialog.")
        try assert(((try runCLI(["schedule", "list"])["result"] as? [String: Any])?["tasks"] as? [Any])?.count == 0, "Deleting removes it from schedule list")
        _ = try waitFor("scheduled-tasks-empty", timeout: .seconds(5))
        try attach("Scheduled Tasks popover after deleting the schedule")
        try click(waitFor("scheduled-tasks-empty-new-task-button"))
        _ = try waitFor("schedule-hint", timeout: .seconds(40))
        _ = try waitFor("schedule-title-field", timeout: .seconds(5))
        try attach("Empty popover New Task after deleting the schedule")
        try closeScheduleHintAndReturnToPage()
        try click(waitFor("scheduled-new-task-button"))
        _ = try waitFor("schedule-hint", timeout: .seconds(40))
        _ = try waitFor("schedule-title-field", timeout: .seconds(5))
        try attach("Header New Task after deleting the schedule opens the schedule hint")
        try closeScheduleHintAndReturnToPage()

        // A one-time schedule removed in the hint: Send runs the task now and ends the schedule.
        let onceID = try unwrap((try runCLI([
            "task", "create", "--title", "Sent by hand", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the one-time task id")
        let onceAt = Date().addingTimeInterval(3600)
        // A mid-month date, so stepping a date field in the hint can't wrap to an earlier time.
        _ = try runCLI(["schedule", "set", onceID, "--prompt", "Tell me a story.", "--once", scheduleISO(stepSafeScheduleDate())])
        try click(waitFor("scheduled-task-open-\(onceID)", timeout: .seconds(10)))
        _ = try waitFor("message-composer", timeout: .seconds(40)) { $0.text == "Tell me a story." }
        // Done on an already scheduled task saves the edited time at once, without Send.
        let savedAt = try unwrap(scheduledAt(taskID: onceID), "the saved time")
        let movedAt = try moveScheduledTimeInHint()
        try attach("Hint edited to a later time for a scheduled task")
        try attach("Edited schedule hint detail", elementID: "schedule-hint")
        try click(waitFor("schedule-done-button"))
        try waitForAbsence("schedule-hint")
        try waitUntil(timeout: .seconds(10), "Done saves the edited time without Send.") { self.scheduledAt(taskID: onceID).map { $0 > savedAt } == true }
        let moved = try unwrap(try taskRecord(id: onceID), "the moved task")
        try assert((moved["schedule"] as? [String: Any])?["prompt"] as? String == "Tell me a story.", "Rescheduling keeps the scheduled prompt.")
        try assert(moved["status"] as? String == "Backlog", "The task stays in Backlog")
        try assert(claudeFixturePrompts().isEmpty, "Rescheduling starts no turn.")
        try assert(try waitFor("send-message-button").name == "Schedule task", "Send stays in schedule mode after Done.")
        try openScheduleHint()
        try assert(accessibleLabelOrValue(of: try waitFor("schedule-summary")) == movedAt, "The hint reopens on the saved time.")
        try attach("Reopened hint shows the rescheduled time")
        // Remove clears the saved schedule too, so the clock goes off with Send.
        try click(waitFor("schedule-remove-button"))
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.name == "Send message" }
        try waitUntil(timeout: .seconds(10), "Remove clears the saved schedule.") { (try? self.taskRecord(id: onceID)).map { $0?["schedule"] == nil } == true }
        try assert(try waitFor("schedule-task-button").value == "Off", "Removing a saved schedule turns the clock off.")
        try assert(try waitFor("message-composer").text == "Tell me a story.", "Removing keeps the prompt in the composer.")
        try click(waitFor("send-message-button") { $0.enabled })
        try waitForStatus(onceID, "Review", timeout: .seconds(60))
        // Remove already cleared the schedule; sending by hand ending one is proven through the CLI
        // send in the paired bridge case.
        try assert(taskSchedule(onceID) == nil, "A task run after Remove has no schedule.")
        let sent = claudeFixturePrompts().count
        let later = try unwrap(try runCLI(["schedule", "tick", "--now", scheduleISO(onceAt.addingTimeInterval(300))], extraEnvironment: environment)["result"] as? [String: Any], "the tick")
        try assert((later["fired"] as? [Any])?.count == 0, "A removed schedule sends nothing on a later tick.")
        try assert(claudeFixturePrompts().count == sent, "Nothing more is sent")

        // An existing conversation's scheduled message waits in the composer as its draft, is
        // moved from the hint without restating it, and Send sends again.
        try replaceComposerText(with: "Send a scheduled follow-up.")
        try openScheduleHint()
        try click(waitFor("schedule-done-button"))
        try click(waitFor("send-message-button", timeout: .seconds(5)) { $0.name == "Schedule message" })
        try waitUntil(timeout: .seconds(10), "The follow-up is scheduled") { self.taskSchedule(onceID)?["prompt"] as? String == "Send a scheduled follow-up." }
        _ = try waitFor("send-message-button", timeout: .seconds(5)) { $0.name == "Send message" }
        try assert(try waitFor("message-composer").text == "Send a scheduled follow-up.", "The scheduled message stays in the composer.")
        // A mid-month time again, then reopen so the conversation loads the saved schedule.
        _ = try runCLI(["schedule", "set", onceID, "--prompt", "Send a scheduled follow-up.", "--once", scheduleISO(stepSafeScheduleDate())])
        let followUpAt = try unwrap(scheduledAt(taskID: onceID), "the follow-up time")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Sent by hand")
        _ = try waitFor("send-message-button", timeout: .seconds(10)) { $0.name == "Send message" }
        _ = try waitFor("schedule-task-button") { $0.value == "On" }
        _ = try waitFor("message-composer", timeout: .seconds(10)) { $0.text == "Send a scheduled follow-up." }
        try attach("Reopened conversation with a scheduled message still sends")
        try attach("Clock on for the scheduled message", elementID: "schedule-task-button")
        try attach("Scheduled message waits in the reopened composer", elementID: "message-composer")
        try attach("Send still sends", elementID: "send-message-button")
        let movedFollowUp = try moveScheduledTimeInHint()
        try click(waitFor("schedule-done-button"))
        try waitForAbsence("schedule-hint")
        try waitUntil(timeout: .seconds(10), "Done moves the scheduled message.") { self.scheduledAt(taskID: onceID).map { $0 > followUpAt } == true }
        let movedTask = try unwrap(try taskRecord(id: onceID), "the moved task")
        try assert((movedTask["schedule"] as? [String: Any])?["prompt"] as? String == "Send a scheduled follow-up.", "Moving a scheduled message keeps its prompt.")
        try assert(movedTask["status"] as? String == "Review", "The task stays in Review")
        try assert(movedTask["savedPrompt"] as? String == "Send a scheduled follow-up.", "Moving a scheduled message keeps it as the draft.")
        try assert(try waitFor("message-composer").text == "Send a scheduled follow-up.", "The composer keeps the message")
        try assert(try waitFor("send-message-button").name == "Send message", "Moving a scheduled message leaves Send sending.")
        try assert(try waitFor("schedule-task-button").value == "On", "The clock stays on")
        try assert(claudeFixturePrompts().count == sent, "Moving a scheduled message sends nothing.")
        try openScheduleHint()
        try assert(accessibleLabelOrValue(of: try waitFor("schedule-summary")) == movedFollowUp, "The hint shows the scheduled message's saved time.")
        try attach("Existing conversation hint shows the moved scheduled message")
        try attach("Moved scheduled message hint detail", elementID: "schedule-hint")
        // Remove cancels the scheduled message and leaves it in the composer.
        try click(waitFor("schedule-remove-button"))
        try waitUntil(timeout: .seconds(10), "Remove cancels the scheduled message.") { (try? self.taskRecord(id: onceID)).map { $0?["schedule"] == nil } == true }
        _ = try waitFor("message-composer", timeout: .seconds(5)) { $0.text == "Send a scheduled follow-up." }
        try assert(try waitFor("schedule-task-button").value == "Off", "The clock goes off")
        try assert(claudeFixturePrompts().count == sent, "Cancelling a scheduled message sends nothing.")
        // With a draft typed in the composer, Remove keeps that draft rather than restoring the
        // cancelled message, both on screen and in storage.
        try replaceComposerText(with: "A typed draft to keep.")
        _ = try runCLI(["schedule", "set", onceID, "--prompt", "Send a scheduled follow-up.", "--once", scheduleISO(stepSafeScheduleDate())])
        _ = try waitFor("schedule-task-button", timeout: .seconds(10)) { $0.value == "On" }
        try openScheduleHint()
        try click(waitFor("schedule-remove-button"))
        try waitUntil(timeout: .seconds(10), "Remove cancels the scheduled message.") { (try? self.taskRecord(id: onceID)).map { $0?["schedule"] == nil } == true }
        try assert(try waitFor("message-composer").text == "A typed draft to keep.", "Remove keeps a typed draft in the composer.")
        try waitUntil(timeout: .seconds(10), "Remove keeps a typed draft as the saved draft.") {
            (try? self.taskRecord(id: onceID))??["savedPrompt"] as? String == "A typed draft to keep."
        }
        try assert(claudeFixturePrompts().count == sent, "Cancelling a scheduled message sends nothing.")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Sent by hand")
        _ = try waitFor("message-composer", timeout: .seconds(10)) { $0.text == "A typed draft to keep." }
        try attach("Remove kept the typed draft", elementID: "message-composer")

        let clearedID = try unwrap((try runCLI([
            "task", "create", "--title", "Cleared schedule", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path,
        ])["result"] as? [String: Any])?["id"] as? String, "the cleared task id")
        _ = try runCLI(["schedule", "set", clearedID, "--prompt", "Keep this prompt.", "--once", scheduleISO(onceAt)])
        let cleared = try unwrap(try runCLI(["schedule", "clear", clearedID])["result"] as? [String: Any], "the cleared task")
        try assert(cleared["savedPrompt"] as? String == "Keep this prompt." && cleared["hasUnsentDraft"] as? Bool == true,
                   "Clearing a schedule keeps its prompt as the draft: \(cleared)")
        if let back = try query("back-to-board-button") { try click(back) }
        try assert(try query("plugin-surface-scheduled-tasks") == nil, "A task opened from the Scheduled Tasks popover returns to the bare board.")
        _ = try waitFor("board-title", timeout: .seconds(10))
        try openTask(named: "Cleared schedule")
        _ = try waitFor("message-composer", timeout: .seconds(10)) { $0.text == "Keep this prompt." }
        try attach("Cleared schedule keeps its prompt as the composer draft")
        try click(waitFor("back-to-board-button"))
    }
}

extension LinuxUIFixture {
    static let cases24: [String: LinuxUICase] = [
        "test_external_git_edits_and_commit_refresh_workspace_changes": { try $0.test_external_git_edits_and_commit_refresh_workspace_changes() },
        "test_task_workspace_changes_over_limit_show_notice": { try $0.test_task_workspace_changes_over_limit_show_notice() },
        "test_task_changes_reads_in_parallel_keep_the_daemon_responsive": { try $0.test_task_changes_reads_in_parallel_keep_the_daemon_responsive() },
        "test_task_terminal_opens_shell_in_task_worktree": { try $0.test_task_terminal_opens_shell_in_task_worktree() },
        "test_task_terminal_splits_per_repository_worktree": { try $0.test_task_terminal_splits_per_repository_worktree() },
        "test_schedule_recurring_template_hidden_and_spawns_runs": { try $0.test_schedule_recurring_template_hidden_and_spawns_runs() },
        "test_scheduled_task_edit_and_page_management": { try $0.test_scheduled_task_edit_and_page_management() },
    ]
}
