import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases30.swift. The plugin
// catalog cases are in Cases30Renderer.swift and Cases30Composites.swift.
extension LinuxUIFixture {
    // case-contract: test_settings_cpu_usage_color_max_round_trip | The CPU usage color maximum defaults to one fully busy core per logical CPU, round-trips through the CLI/XPC settings commands, and rejects a non-positive value as invalid_argument without changing the stored setting.
    func test_settings_cpu_usage_color_max_round_trip() throws {
        try launchApp(defaultParent: fixture.parent.path)
        func stored() -> Int? { (try? runCLI(["settings", "get"]))?["result"].flatMap { $0 as? [String: Any] }?["cpuUsageColorMax"] as? Int }
        let expectedDefault = ProcessInfo.processInfo.activeProcessorCount * 100
        try assert(stored() == expectedDefault, "The bar's scale tops out at one busy core per logical CPU by default: \(String(describing: stored()))")

        // Linux shows Settings as a page of the main window (macOS: the Settings window, Cmd-,).
        try keys("ctrl+comma")
        let maxField = try settingsControl30("cpu-usage-color-max-field")
        // Linux shows the plain number (macOS: the locale's grouping, as `formatted()`).
        try assert(fieldText30(maxField) == String(expectedDefault), "The field should show the stored maximum: \(fieldText30(maxField))")
        try attach("Workspace Settings exposes the CPU usage color maximum")
        try replaceText(in: maxField, with: "250")
        try keys("Return")
        try waitUntil(timeout: .seconds(10), "An edited maximum should save through the same settings manager the CLI reads.") { stored() == 250 }
        try click(waitFor("close-workspace-settings"))
        try waitForAbsence("cpu-usage-color-max-field", timeout: .seconds(5))

        try assertCLIError(try runCLI(["settings", "set-cpu-usage-color-max", "0"], expectedStatus: 2), code: "invalid_argument")
        try assert(stored() == 250, "A rejected maximum should leave the stored one alone.")
    }

    // case-contract: test_settings_system_prompts_customize_and_reset | `settings prompts` lists the five prompts Playhouse sends on its own, in order pr-description, green, merge-conflicts, task-title and prompt-suggestion, each with its title, when it is used, its default text and its current text, all at their defaults. `settings set-prompt` saves a changed prompt from --text or from a --file (trimmed), which is reported as custom and persists across fresh reads; text equal to the default is stored as no change; blank text, text over 8,000 characters and an unknown prompt are invalid_argument and leave the stored prompt alone, and resetting an unknown prompt is invalid_argument too. A changed task title prompt is what the next title generation sends to the task's provider, followed by the task's request, and `settings reset-prompt` returns a prompt to its default, which the next title generation sends again. In the visible UI, Workspace Settings opens on General, whose grouped rows put a row's label at its leading inset and its control at its trailing one (the Theme label before the appearance picker, a toggle's label on one line before its switch), with a System Prompts tab beside General in one row of tabs; each tab's form scrolls inside the height its host gives it, the 420-point Settings window on macOS and the whole page below the tab row on Linux; choosing System Prompts shows, in place of General's form, each prompt in an editor with a Default status; editing the task title prompt and clicking Save stores it where the bridge reads it and shows Custom, a prompt changed through the CLI shows in the open tab, and Reset to Default returns a prompt to its default.
    func test_settings_system_prompts_customize_and_reset() throws {
        let executable = try makeCodexFixture(emptyQuestions: false)
        codexFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path)
        func prompts() throws -> [[String: Any]] {
            try unwrap((try runCLI(["settings", "prompts"])["result"] as? [String: Any])?["prompts"] as? [[String: Any]], "prompts")
        }
        func prompt(_ id: String) throws -> [String: Any] {
            try unwrap(try prompts().first { $0["id"] as? String == id }, "prompt \(id)")
        }
        let ids = try prompts().compactMap { $0["id"] as? String }
        try assert(ids == ["pr-description", "green", "merge-conflicts", "task-title", "prompt-suggestion"], "The five prompts in order: \(ids)")
        let defaults = Dictionary(uniqueKeysWithValues: try prompts().compactMap { item in
            (item["id"] as? String).flatMap { id in (item["defaultText"] as? String).map { (id, $0) } }
        })
        let defaultTitle = try unwrap(defaults["task-title"], "default title prompt")

        // Linux shows Settings as a page of the main window (macOS: the Settings window), with the
        // same General and System Prompts tabs in a row above the chosen tab's form.
        try keys("ctrl+comma")
        _ = try waitFor("close-workspace-settings", timeout: .seconds(10))
        let general = try waitFor("workspace-settings-tab-general", timeout: .seconds(10))
        let promptsTab = try waitFor("workspace-settings-tab-system-prompts")
        try assert(general.name == "General" && promptsTab.name == "System Prompts", "The tabs are General and System Prompts: \(general.name) \(promptsTab.name)")
        try assert(abs(promptsTab.midY - general.midY) <= 2 && promptsTab.left >= general.right,
                   "The System Prompts tab sits beside General, after it in the tab row: \(promptsTab.bounds) vs \(general.bounds)")
        try assert(general.value == "selected" && promptsTab.value != "selected", "Settings opens on General: \(general.value ?? "") \(promptsTab.value ?? "")")
        // General's rows are grouped as macOS's form rows: a row's label at its leading inset and
        // its control at its trailing one, so the Theme label leads the appearance picker's row and
        // a toggle's label runs on one line to its switch.
        let generalForm = try waitFor("workspace-settings-general-form")
        // Each tab's form scrolls inside the height its host gives it: here the page below the tab
        // row, down to the window's bottom (macOS: the 420-point Settings window).
        let window = try windowBounds()
        try assert(generalForm.top >= general.bottom && abs(window[1] + window[3] - generalForm.bottom) <= 4 && generalForm.height > 420,
                   "General's form fills the page below the tabs to the window's bottom: \(generalForm.bounds) in \(window)")
        let picker = try waitFor("appearance-picker")
        let themeLabel = try unwrap(try queryAll("name:Theme").filter { $0.right <= picker.left }.min { $0.left < $1.left }, "Theme label")
        try assert(abs(themeLabel.midY - picker.midY) <= 4 && themeLabel.left - generalForm.left <= 40 && generalForm.right - picker.right <= 40,
                   "The Theme label leads the picker's row, the picker at its trailing edge: \(themeLabel.bounds) \(picker.bounds) in \(generalForm.bounds)")
        let soundsToggle = try waitFor("status-sounds-toggle")
        let soundsLabel = try waitFor("name:Play a sound when a task needs attention")
        try assert(generalForm.right - soundsToggle.right <= 40 && soundsLabel.left - generalForm.left <= 40
                   && abs(soundsLabel.midY - soundsToggle.midY) <= 4 && soundsLabel.height <= 24,
                   "A toggle's label runs on one line from the row's leading edge to its switch at the trailing edge: \(soundsLabel.bounds) \(soundsToggle.bounds) in \(generalForm.bounds)")
        try attach("General tab with grouped rows")
        try attach("Settings tab row", elementID: "workspace-settings-bar")
        try click(promptsTab)
        _ = try waitFor("workspace-settings-tab-system-prompts", timeout: .seconds(5)) { $0.value == "selected" }
        _ = try waitFor("workspace-settings-system-prompts-form", timeout: .seconds(5))
        try waitForAbsence("workspace-settings-general-form", timeout: .seconds(5))
        let promptsForm = try waitFor("workspace-settings-system-prompts-form")
        try assert(abs(window[1] + window[3] - promptsForm.bottom) <= 4 && promptsForm.height > 420,
                   "The System Prompts form fills the page to the window's bottom: \(promptsForm.bounds) in \(window)")
        func editorText(_ id: String) -> String { ((try? query("system-prompt-editor-\(id)")) ?? nil).map(fieldText30) ?? "" }
        func status(_ id: String) -> String { accessibleLabelOrValue(of: (try? query("system-prompt-status-\(id)")) ?? nil) }
        for id in ids {
            _ = try waitFor("system-prompt-editor-\(id)", timeout: .seconds(5))
            try assert(editorText(id) == defaults[id], "The \(id) editor shows its default: \(editorText(id))")
            try assert(status(id) == "Default", "The \(id) prompt reads Default: \(status(id))")
        }
        _ = try revealInSettingsPage30("system-prompt-editor-pr-description")
        try attach("System Prompts tab with every prompt at its default")

        // Editing the task title prompt and saving it stores it where the bridge reads it.
        let customTitle = "Write a concise task title of at most 8 words, in the imperative mood, for this request. Return only the title:"
        try replaceText(in: revealInSettingsPage30("system-prompt-editor-task-title"), with: customTitle)
        _ = try waitFor("system-prompt-save-task-title", timeout: .seconds(5)) { $0.enabled }
        let saveTitle = try revealInSettingsPage30("system-prompt-save-task-title")
        try click(saveTitle)
        do {
            try waitUntil(timeout: .seconds(10), "Saving should store the prompt through the settings the CLI reads.") {
                (try? prompt("task-title"))?["text"] as? String == customTitle
            }
        } catch {
            let now = (try? query("system-prompt-save-task-title")) ?? nil
            throw LinuxUITestFailure(message: "Saving should store the prompt through the settings the CLI reads. Save clicked at "
                + "\(saveTitle.bounds), now \(now.map { "\($0.bounds) enabled \($0.enabled)" } ?? "gone") in window \(try windowBounds()); "
                + "status \(status("task-title")), editor \(editorText("task-title").prefix(40))")
        }
        try assert(try prompt("task-title")["custom"] as? Bool == true, "The saved title prompt is custom")
        try waitUntil(timeout: .seconds(5), "A saved change shows Custom.") { status("task-title") == "Custom" }
        _ = try waitFor("system-prompt-save-task-title", timeout: .seconds(5)) { !$0.enabled }
        try attach("Task title prompt edited in the System Prompts tab", elementID: "system-prompt-editor-task-title")
        // The editor draws macOS's dark text background (the Skills and Rules editors share it).
        try assertPixel(revealInSettingsPage30("system-prompt-editor-task-title"), normalizedX: 0.97, normalizedY: 0.85, rgb: (30, 30, 30), accuracy: 6)

        // A blank prompt is refused, and the saved one stays.
        try replaceText(in: revealInSettingsPage30("system-prompt-editor-task-title"), with: "")
        try click(revealInSettingsPage30("system-prompt-save-task-title"))
        _ = try waitFor("alert", timeout: .seconds(5))
        let alertTitle = try waitFor("alert-title", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: alertTitle).contains("Couldn't save system prompt"), "A blank prompt should be refused with an alert: \(accessibleLabelOrValue(of: alertTitle))")
        try attach("A blank system prompt is refused", elementID: "alert")
        try dismissAlert("OK")
        try assert(try prompt("task-title")["text"] as? String == customTitle, "A refused prompt leaves the saved one alone.")
        try click(revealInSettingsPage30("system-prompt-editor-task-title"))
        try type(customTitle)

        // The saved prompt is what title generation sends, followed by the request.
        try createTaskFixture(title: "System prompt title", roots: [fixture.primary.path])
        let taskID = try taskID(named: "System prompt title")
        func generatedTitlePrompt(_ request: String) throws -> String {
            let generated = try unwrap(try runCLI(["task", "title", taskID, "--prompt", request])["result"] as? [String: Any], "generated title")
            try assert(generated["title"] as? String == "Generated fixture title", "The fixture names the task: \(generated)")
            // The fixture logs every turn/start, helper turns such as title generation included.
            let texts = ((try? String(contentsOf: URL(fileURLWithPath: executable.path + ".turn-starts"), encoding: .utf8)) ?? "").split(separator: "\n")
                .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])?["text"] as? String }
            return try unwrap(texts.last { $0.hasPrefix("Write a concise task title") }, "title prompt")
        }
        try assert(try generatedTitlePrompt("Fix the flaky login test") == "\(customTitle)\n\nFix the flaky login test",
                   "Title generation sends the changed prompt, then the task's request.")

        // A prompt changed through the CLI shows in the open tab.
        let changelog = "Write the pull request description as a short changelog."
        _ = try runCLI(["settings", "set-prompt", "pr-description", "--text", changelog])
        try waitUntil(timeout: .seconds(5), "The open tab follows a change made through the CLI: \(editorText("pr-description"))") {
            editorText("pr-description") == changelog && status("pr-description") == "Custom"
        }
        _ = try revealInSettingsPage30("system-prompt-status-pr-description")
        try attach("System Prompts tab showing two changed prompts")

        // Reset to Default returns each prompt to its default.
        for id in ["pr-description", "task-title"] {
            try click(revealInSettingsPage30("system-prompt-reset-\(id)"))
            try waitUntil(timeout: .seconds(5), "Reset to Default clears the \(id) change.") { (try? prompt(id))?["custom"] as? Bool == false }
            try waitUntil(timeout: .seconds(5), "The \(id) editor returns to its default: \(editorText(id))") {
                editorText(id) == defaults[id] && status(id) == "Default"
            }
        }
        try assert(try generatedTitlePrompt("Add dark mode") == "\(defaultTitle)\n\nAdd dark mode", "A reset prompt sends the default again.")
        try assertCLIError(try runCLI(["settings", "set-prompt", "unknown", "--text", "Anything"], expectedStatus: 2), code: "invalid_argument")
        try attach("System Prompts tab after Reset to Default")
        try click(waitFor("close-workspace-settings"))
    }

    // case-contract: test_task_repository_add_worktree_keeps_several_worktrees_per_repository | `task repository add-worktree` gives a task another worktree of a repository it already has, created at once on its own new branch (the given name, or a fresh one from the task title), and adding an already attached repository again does the same, so one repository can hold several worktrees, each listed with its own path and branch and persisted across fresh reads. A second worktree on a branch the task already uses is rejected and leaves the task unchanged. While a repository has several worktrees, `--repo` alone no longer picks one: remove, renew, edit and pr link fail with an error naming each worktree path and asking for `--worktree`, and `--worktree <path>`, like the Remove worktree button in the repository chip's settings, removes just that worktree and its folder, while `--repo <path> --all-worktrees` (taken with --repo alone), like the chip's remove badge, removes every worktree of the repository, pending or started, and their folders as one change that a worktree with uncommitted changes refuses whole, removing nothing. The task header shows one chip per repository, naming no branch however many worktrees it has: the chip opens the settings of the repository's active worktree (the newest whose pull request is neither merged nor closed, else the newest), and while the repository has several worktrees a branch menu in those settings lists each and shows the chosen one's settings, editable only while it is pending. Past three repositories the header shows a +N button whose popover lists the other chips, each opening its settings from the button or removed by its badge. The next agent turn lists every worktree mapping and is told to open pull requests with task pr create or register them with task pr link, never to switch a worktree's branch, and to use add-worktree for another branch. `task create` can list a repository more than once: each entry is its own pending worktree, chosen from its chip's branch menu, the further automatic ones waiting as auto 2, auto 3 and so on, so each can be edited or removed on its own (with `--worktree-branch` naming it on the CLI), and starting the task gives each its own branch; giving two of them the same branch is rejected as invalid_argument and creates no task.
    func test_task_repository_add_worktree_keeps_several_worktrees_per_repository() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        // Started worktrees without a pull request are looked up on GitHub by the card's probe.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: try makeGitHubStateFixture(expectedNumbers: []))
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Several worktrees UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Several worktrees UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Several worktrees UI")
        let first = try unwrap(try worktreeRecords30(taskID).first, "first worktree")
        let firstBranch = try unwrap(first["branch"] as? String, "first branch")
        let firstPath = try unwrap(first["worktreePath"] as? String, "first path")

        // The chip's settings add another worktree of the same repository on a typed branch.
        let badgeID = "conversation-repository-badge-primary"
        let menuID = "conversation-repository-worktree-menu"
        func branchValue() -> String { self.accessibleLabelOrValue(of: (try? self.query("conversation-repository-branch-value")) ?? nil) }
        func openWorktreeMenu(listing item: String) throws -> AccessibleElement {
            // A renamed branch widens the menu button, which re-lays out after its label changes.
            try click(waitForStableFrame(menuID))
            return try waitFor(item, timeout: .seconds(5))
        }
        try click(waitFor(badgeID, timeout: .seconds(10)))
        let branchField = try waitFor("conversation-repository-new-worktree-branch", timeout: .seconds(5))
        try assert(try query(menuID) == nil, "A repository with one worktree has no branch menu.")
        try replaceText(in: branchField, with: "second-line")
        try attach("Repository settings offer another worktree on its own branch")
        if let popover = try popoverWindowBounds(containing: branchField) {
            try attachBounds30(popover, named: "The repository settings' Add worktree section")
        }
        try click(waitFor("conversation-repository-add-worktree-button"))
        try waitUntil(timeout: .seconds(20), "The second worktree is added.") { (try? self.worktreeRecords30(taskID).count) == 2 }
        let records = try worktreeRecords30(taskID)
        let second = try unwrap(records.last, "second worktree")
        let secondPath = try unwrap(second["worktreePath"] as? String, "second path")
        try assert(second["branch"] as? String == "second-line", "The added worktree is on the typed branch")
        try assert(second["isPending"] as? Bool == false, "An added worktree is created at once.")
        try assert(second["repositoryPath"] as? String == first["repositoryPath"] as? String, "Both worktrees are of one repository")
        try assert(secondPath != firstPath, "Each worktree has its own path")
        try assert(try runGitOutput(URL(fileURLWithPath: secondPath), "branch", "--show-current") == "second-line", "The second worktree checks out its branch")
        // Both worktrees share the repository's one chip, which names no branch.
        _ = try waitFor(badgeID, timeout: .seconds(5))
        let primaryChips = try queryAll(badgeID)
        try assert(primaryChips.count == 1, "One chip for the repository: \(primaryChips.count)")
        try assert(primaryChips[0].name == "primary", "The chip names its repository and no branch: \(primaryChips[0].name)")
        try assert(try query("conversation-repository-badge-primary-second-line") == nil, "No chip per worktree.")
        try assert(try query("conversation-repository-badge-primary-\(firstBranch)") == nil, "No chip per worktree.")
        try attach("Two worktrees of one repository share one chip", elementID: "conversation-repository-chip-primary")

        // The chip opens its active (newest) worktree, and the branch menu shows any other.
        try click(waitForStableFrame(badgeID))
        try waitUntil(timeout: .seconds(5), "The chip opens the newest worktree's settings") { branchValue().contains("second-line") }
        let menu = try waitFor(menuID, timeout: .seconds(5))
        _ = try waitFor("conversation-repository-remove-worktree-button")
        try attach("The repository's settings with its branch menu")
        try click(menu)
        let firstChoice = try waitFor("conversation-repository-worktree-\(firstBranch)", timeout: .seconds(5))
        _ = try waitFor("conversation-repository-worktree-second-line")
        try attach("The branch menu lists every worktree of the repository")
        try click(firstChoice)
        try waitUntil(timeout: .seconds(5), "Choosing the first branch shows its settings") { branchValue().contains(firstBranch) }
        _ = try waitFor("conversation-repository-settings-locked")

        // The same branch again is rejected in the window and leaves the task unchanged.
        let firstBranchField = try waitFor("conversation-repository-new-worktree-branch", timeout: .seconds(5))
        try replaceText(in: firstBranchField, with: "second-line")
        try click(waitForStableFrame("conversation-repository-add-worktree-button", timeout: .seconds(5)))
        let error = try waitFor("codex-chat-error", timeout: .seconds(10))
        let errorText = accessibleLabelOrValue(of: error) + (error.value ?? "")
        try assert(errorText.contains("already has a worktree on branch 'second-line'"), errorText)
        try assert(try worktreeRecords30(taskID).count == 2, "A rejected worktree changes nothing")
        try keys("Escape")
        try waitForAbsence("conversation-repository-new-worktree-branch", timeout: .seconds(5))
        let duplicate = try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "second-line"], expectedStatus: 2)
        try assertCLIError(duplicate, code: "invalid_argument")

        // Adding the attached repository again is one more worktree, on a fresh branch.
        let third = try unwrap(((try runCLI(["task", "repository", "add", taskID, "--repo", fixture.primary.path])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last, "third worktree")
        let thirdBranch = try unwrap(third["branch"] as? String, "third branch")
        let thirdPath = try unwrap(third["worktreePath"] as? String, "third path")
        try assert(thirdBranch != firstBranch, "The third worktree is on a fresh branch")
        try assert(thirdBranch.hasPrefix("several-worktrees-ui"), thirdBranch)
        try assert(try worktreeRecords30(taskID).compactMap { $0["worktreePath"] as? String } == [firstPath, secondPath, thirdPath], "Every worktree persists.")

        for command in [
            ["task", "repository", "remove", taskID, "--repo", fixture.primary.path],
            ["task", "repository", "renew", taskID, "--repo", fixture.primary.path],
            ["task", "repository", "edit", taskID, "--repo", fixture.primary.path, "--branch", "x", "--branch-from", "main"],
            ["task", "pr", "link", taskID, "--repo", fixture.primary.path, "--url", "https://github.com/playhouse-test/fixture/pull/1"],
        ] {
            let ambiguous = try runCLI(command, expectedStatus: 2)
            try assertCLIError(ambiguous, code: "invalid_argument")
            let message = cliErrorMessage30(ambiguous)
            try assert(message.contains("has 3 worktrees on this task") && message.contains("--worktree"), message)
            for path in [firstPath, secondPath, thirdPath] { try assert(message.contains(path), message) }
        }
        try assert(try worktreeRecords30(taskID).count == 3, "Ambiguous commands change nothing.")

        // The settings' Remove worktree removes just the worktree shown: the newest, third one.
        try moveMouseAway()
        try click(waitForStableFrame(badgeID))
        try waitUntil(timeout: .seconds(5), "The chip opens the third worktree") { branchValue().contains(thirdBranch) }
        try click(waitFor("conversation-repository-remove-worktree-button", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "Remove worktree removes only the worktree shown.") {
            (try? self.worktreeRecords30(taskID).compactMap { $0["worktreePath"] as? String }) == [firstPath, secondPath]
        }
        try waitUntil(timeout: .seconds(10), "The settings move to the remaining active worktree") { branchValue().contains("second-line") }
        try waitUntil(timeout: .seconds(20), "Removing a worktree removes its folder.") { !FileManager.default.fileExists(atPath: thirdPath) }
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(5))

        // Past three repositories the header shows a +N button listing the rest.
        for repository in [fixture.secondary, fixture.changes, fixture.alternate] {
            _ = try runCLI(["task", "repository", "add", taskID, "--repo", repository.path])
        }
        let overflow = try waitFor("conversation-repository-overflow-button", timeout: .seconds(10))
        try assert(overflow.label == "1 more repository", overflow.label)
        try assert(abs(overflow.height - 28) <= 1 && overflow.width < 60, "The +1 capsule is as tall as a chip and hugs its count: \(overflow.bounds)")
        _ = try waitFor("conversation-repository-badge-changes")
        try assert(try query("conversation-repository-badge-alternate") == nil, "The fourth repository waits behind +1.")
        try assert(try waitFor("task-view-title").width > 100, "The title keeps room beside the chips.")
        try attach("Four repositories: three chips and a +1 button")
        try attachRegionScreenshot([try waitFor(badgeID), try waitFor("conversation-repository-badge-secondary"),
                                    try waitFor("conversation-repository-badge-changes"), try waitFor("conversation-repository-overflow-button")],
                                   named: "The header's chip row: three chips and +1")
        try moveMouseAway()
        try click(waitForStableFrame("conversation-repository-overflow-button"))
        let alternateBadge = try waitFor("conversation-repository-badge-alternate", timeout: .seconds(5))
        _ = try waitFor("remove-conversation-repository-alternate")
        try attach("The +1 button lists the other repository's chip")
        try click(alternateBadge)
        try waitUntil(timeout: .seconds(5), "A listed chip opens its settings") {
            self.accessibleLabelOrValue(of: try self.query("conversation-repository-settings-title")) == "alternate"
        }
        try assert(try query("conversation-repository-badge-alternate") == nil, "Opening its settings closes the list.")
        try attach("A listed chip's settings open from the +1 button")
        try keys("Escape")
        try waitForAbsence("conversation-repository-settings-title", timeout: .seconds(5))
        try moveMouseAway()
        try click(waitForStableFrame("conversation-repository-overflow-button"))
        try click(waitForStableFrame("remove-conversation-repository-alternate"))
        try waitForAbsence("conversation-repository-overflow-button", timeout: .seconds(10))
        for repository in [fixture.secondary, fixture.changes] {
            _ = try runCLI(["task", "repository", "remove", taskID, "--repo", repository.path])
        }
        try waitUntil(timeout: .seconds(10), "Only the primary worktrees remain.") {
            (try? self.worktreeRecords30(taskID).compactMap { $0["worktreePath"] as? String }) == [firstPath, secondPath]
        }

        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Several worktrees UI", prompt: "Keep going on both lines.")
        let history = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: try unwrap(codexFixtureExecutable, "fixture") + ".history"))) as? [String: Any]
        let instructions = ([history?["threadStartDeveloperInstructions"]] + ((history?["threadResumeDeveloperInstructions"] as? [Any]) ?? []))
            .compactMap { $0 as? String }.joined(separator: "\n")
        let repositoryPath = try unwrap(first["repositoryPath"] as? String, "repository path")
        try assert(instructions.contains("\(repositoryPath) -> \(firstPath)"), "The turn lists the first mapping")
        try assert(instructions.contains("\(repositoryPath) -> \(secondPath)"), "The turn lists the second mapping")
        // The rules name the commands; their usage is in the task agent's help, with this task's ID given.
        try assert(instructions.contains("create one with task repository add-worktree and work in its returned worktreePath"), "The turn is told to use add-worktree")
        try assert(instructions.contains("register it right away with task pr link from that worktree's branch"), "The turn is told to use pr link")
        try assert(instructions.contains("This task's ID is \(taskID)."), "The turn is given its task ID")
        try assert(instructions.contains("\(cliPath)' help --for task"), "The turn is pointed at the task help")
        try assert(instructions.contains("Never switch the branch checked out in a task worktree"), "The turn is told never to switch branches")

        // A new task can list one repository twice: each gets its own chip and, once started, its own branch.
        let repeated = try unwrap(try runCLI([
            "task", "create", "--title", "Repeated repository UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--repo", fixture.primary.path, "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "repeated task")
        let repeatedID = try unwrap(repeated["id"] as? String, "repeated task ID")
        let pending = try worktreeRecords30(repeatedID).map { "\($0["branch"] as? String ?? "") \($0["isPending"] as? Bool ?? false)" }
        try assert(pending == ["auto true", "auto 2 true", "auto 3 true"], "Each repeated entry waits as its own automatic worktree: \(pending)")
        try openTask(named: "Repeated repository UI")
        _ = try waitFor(badgeID, timeout: .seconds(10))
        try assert(try query("conversation-repository-badge-primary-auto 2") == nil, "The three pending worktrees share one chip.")
        try attach("A new task lists one repository three times, in one chip")

        // Each pending worktree is chosen from the branch menu, then edited or removed on its own.
        try click(waitForStableFrame(badgeID))
        try waitUntil(timeout: .seconds(5), "The newest pending worktree is the active one.") { branchValue() == "auto 3" }
        _ = try openWorktreeMenu(listing: "conversation-repository-worktree-auto")
        try click(waitFor("conversation-repository-worktree-auto 2"))
        try waitUntil(timeout: .seconds(5), "Choosing auto 2 shows its settings.") { branchValue() == "auto 2" }
        try click(waitFor("conversation-repository-branch-edit", timeout: .seconds(5)))
        try replaceText(in: waitFor("conversation-repository-branch", timeout: .seconds(5)), with: "repeated-second-ui")
        try click(waitFor("conversation-repository-branch-save"))
        try waitUntil(timeout: .seconds(10), "Saving the chosen worktree's branch changes only that worktree.") {
            (try? self.worktreeRecords30(repeatedID).compactMap { $0["branch"] as? String }) == ["auto", "repeated-second-ui", "auto 3"]
        }
        try waitUntil(timeout: .seconds(5), "The menu names the edited branch.") {
            ((try? self.query(menuID)) ?? nil).map { self.accessibleLabelOrValue(of: $0) + ($0.value ?? "") }?.contains("repeated-second-ui") == true
        }
        try click(openWorktreeMenu(listing: "conversation-repository-worktree-auto 3"))
        try waitUntil(timeout: .seconds(5), "Choosing auto 3 shows its settings.") { branchValue() == "auto 3" }
        try click(waitForStableFrame("conversation-repository-remove-worktree-button"))
        try waitUntil(timeout: .seconds(10), "Remove worktree removes only the chosen worktree.") {
            (try? self.worktreeRecords30(repeatedID).compactMap { $0["branch"] as? String }) == ["auto", "repeated-second-ui"]
        }
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(5))
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Repeated repository UI")
        let started = try worktreeRecords30(repeatedID)
        let startedBranches = started.compactMap { $0["branch"] as? String }
        try assert(Set(startedBranches).count == 2, "Each worktree starts on its own branch: \(startedBranches)")
        try assert(Set(started.compactMap { $0["worktreePath"] as? String }).count == 2, "Each worktree has its own path")
        for record in started {
            let path = try unwrap(record["worktreePath"] as? String, "started path")
            try assert(try runGitOutput(URL(fileURLWithPath: path), "branch", "--show-current") == record["branch"] as? String, "\(path) checks out its branch")
        }
        try moveMouseAway()
        try click(waitForStableFrame(badgeID))
        try click(waitFor(menuID, timeout: .seconds(5)))
        for branch in startedBranches {
            _ = try waitFor("conversation-repository-worktree-\(branch)", timeout: .seconds(10))
        }
        try attach("Both started worktrees of the repeated repository in its branch menu")
        // The first Escape closes the menu and the second the settings. Pressed before the menu
        // has closed, the second goes to the closing menu and the settings stay open.
        try keys("Escape")
        try waitForAbsence("conversation-repository-worktree-\(startedBranches[0])", timeout: .seconds(5))
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(5))

        // The chip's remove badge removes every worktree of the repository as one change,
        // refused whole while any of them has uncommitted changes.
        let startedPaths = try started.map { try unwrap($0["worktreePath"] as? String, "started path") }
        let dirty = URL(fileURLWithPath: startedPaths[1]).appendingPathComponent("uncommitted.txt")
        try "keep me\n".write(to: dirty, atomically: true, encoding: .utf8)
        try moveMouseAway()
        try hover(waitForStableFrame("remove-conversation-repository-primary"))
        Thread.sleep(forTimeInterval: 0.2)
        try click(waitForStableFrame("remove-conversation-repository-primary"))
        let removeError = try waitFor("codex-chat-error", timeout: .seconds(15))
        let removeErrorText = accessibleLabelOrValue(of: removeError) + (removeError.value ?? "")
        try assert(removeErrorText.contains("uncommitted changes"), removeErrorText)
        try assert(try worktreeRecords30(repeatedID).compactMap { $0["worktreePath"] as? String } == startedPaths, "A refused removal removes no worktree.")
        try assert(startedPaths.allSatisfy { FileManager.default.fileExists(atPath: $0) }, "Every worktree folder stays.")
        try attach("Removing the repository is refused while a worktree has uncommitted changes")
        try FileManager.default.removeItem(at: dirty)
        try click(waitForStableFrame("remove-conversation-repository-primary"))
        try waitUntil(timeout: .seconds(15), "The badge removes both worktrees.") { (try? self.worktreeRecords30(repeatedID).count) == 0 }
        try waitForAbsence(badgeID, timeout: .seconds(10))
        try waitUntil(timeout: .seconds(20), "Both worktree folders are removed.") { startedPaths.allSatisfy { !FileManager.default.fileExists(atPath: $0) } }
        try attach("The remove badge removed both worktrees of the repository")
        let tasksBefore = try tasksFromBoardList().count
        let sameBranch = try runCLI([
            "task", "create", "--title", "Same branch twice UI", "--prompt", "Fixture task description.",
            "--repo", fixture.primary.path, "--repo", fixture.primary.path, "--branch", "\(fixture.primary.path)=twice",
        ], expectedStatus: 2)
        try assertCLIError(sameBranch, code: "invalid_argument")
        try assert(cliErrorMessage30(sameBranch).contains("needs its own branch"), cliErrorMessage30(sameBranch))
        try assert(try tasksFromBoardList().count == tasksBefore, "A rejected create adds no task.")
    }

    // case-contract: test_task_pr_status_detects_branch_pull_requests_and_switched_branches | A pull request status read looks up the pull request GitHub has for each started worktree's checked-out branch, so one opened outside Playhouse (for example with gh pr create) is recorded with its number and URL and listed by `task get` and `task pr status` with the worktree it belongs to. Two worktrees of one repository each get their own. When a worktree's branch was switched by hand, the read records the branch actually checked out, keeps the earlier pull request listed with the task's past pull requests, and finds the new branch's pull request; a closed pull request is recorded as closed, and `task pr status` lists it with closed health beside the open one and the earlier one marked past; a later one for that branch replaces it. After one worktree's pull request merges, `task repository renew --worktree <path>` gives just that worktree a fresh branch, lists the merged pull request once with the past ones, and leaves the other worktree and its pull request as they were. Once that one merges too, the repository's single chip opens the renewed worktree, the one whose pull request isn't merged, and its branch menu lists the other with its merged pull request, whose settings show read-only. A read that finds nothing leaves the task unchanged, and a Done task is never probed: its status read lists only its recorded pull requests. The task card has room for two pull request numbers: up to two show on it as they are; with more, a single open one stays on the card beside an "N past" button whose popover lists the merged, closed and earlier ones, and with several open ones every pull request moves into the popover of an "N PRs" button, open ones first and each group oldest first.
    func test_task_pr_status_detects_branch_pull_requests_and_switched_branches() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        let detectLogURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_DETECT_LOG"], "gh detect log"))
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Detect pull requests UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Detect pull requests UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Detect pull requests UI")
        try click(waitFor("back-to-board-button"))
        let first = try unwrap(try worktreeRecords30(taskID).first, "first worktree")
        let firstBranch = try unwrap(first["branch"] as? String, "first branch")
        let firstPath = try unwrap(first["worktreePath"] as? String, "first path")
        let second = try unwrap(((try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "detect-second"])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last, "second worktree")
        let secondPath = try unwrap(second["worktreePath"] as? String, "second path")

        let nothing = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        try assert(nothing?.count == 0, "No pull request exists yet.")
        let probes = (try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? ""
        try assert(probes.contains("--head \(firstBranch) --state all") && probes.contains("--head detect-second --state all"), probes)
        try assert(try worktreeRecords30(taskID).compactMap { $0["pullRequestNumber"] as? Int } == [], "A read that finds nothing records nothing")

        // Both PRs were opened with gh pr create, outside Playhouse. The card's own probe finds them:
        // a third worktree changes its branches, so it looks again without any CLI status read.
        try "head.\(firstBranch)=611\nhead.detect-second=612\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let probe = try unwrap(((try runCLI(["task", "repository", "add-worktree", taskID, "--repo", fixture.primary.path, "--branch", "detect-probe"])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.last, "probe worktree")
        let link611 = "task-pr-link-\(taskID)-611", link612 = "task-pr-link-\(taskID)-612"
        _ = try waitFor(link611, timeout: .seconds(30))
        _ = try waitFor(link612, timeout: .seconds(15))
        try assert(try worktreeRecords30(taskID).compactMap { $0["pullRequestNumber"] as? Int } == [611, 612], "The card's probe records both PRs")
        _ = try runCLI(["task", "repository", "remove", taskID, "--worktree", try unwrap(probe["worktreePath"] as? String, "probe path")])
        let status = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "status")
        try assert(Set(status.compactMap { item in (item["number"] as? Int).map { "\($0) \(item["worktreePath"] as? String ?? "")" } })
                   == ["611 \(firstPath)", "612 \(secondPath)"], "Each PR is listed with its worktree: \(status)")
        try assert(try query("task-pr-list-button-\(taskID)") == nil, "Two PRs fit on the card, so no list button shows.")
        _ = try revealOnBoard(link612)
        try attach("Card lists both detected pull requests")
        try attach("The card's pull request links, one per worktree", elementID: "task-card-\(taskID)")

        // Someone switches the second worktree to another branch by hand and opens a PR there, later closed.
        try runGit(URL(fileURLWithPath: secondPath), "checkout", "-q", "-b", "detect-switched")
        try "head.\(firstBranch)=611\nhead.detect-second=612\nhead.detect-switched=613\n613.closed=true\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let switchedStatus = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "switched status")
        let listed = switchedStatus.map { "\($0["number"] as? Int ?? 0) closed=\($0["closed"] as? Bool ?? false) past=\($0["past"] as? Bool ?? false)" }.sorted()
        try assert(listed == ["611 closed=false past=false", "612 closed=false past=true", "613 closed=true past=false"],
                   "The status read lists the open PR, the closed one and the earlier branch's PR, marked past: \(listed)")
        try assert(switchedStatus.first { $0["number"] as? Int == 613 }?["health"] as? String == "closed", "The closed PR has closed health")
        let switched = try unwrap(try worktreeRecords30(taskID).last, "switched worktree")
        try assert(switched["branch"] as? String == "detect-switched", "The checked-out branch replaces the recorded one.")
        try assert(switched["pullRequestNumber"] as? Int == 613, "The switched branch's PR is recorded")
        try assert(switched["isPullRequestClosed"] as? Bool == true, "The switched branch's PR is closed")
        try assert(try pastPullRequestNumbers30(taskID) == [612], "The earlier branch's PR stays listed.")
        try assert(try worktreeRecords30(taskID).first?["pullRequestNumber"] as? Int == 611, "The other worktree keeps its PR.")
        // Three PRs don't fit on the card: the open one stays and the earlier and closed ones
        // move behind a button listing them.
        let listButton = "task-pr-list-button-\(taskID)", link613 = "task-pr-link-\(taskID)-613"
        let pastButton = try waitFor(listButton, timeout: .seconds(15)) { $0.value == "past" }
        try assert(pastButton.name == "2 past. Show past pull requests", "The button counts the past PRs: \(pastButton.name)")
        try assert(try query(link611) != nil, "The open PR stays on the card.")
        try assert(try query(link612) == nil && query(link613) == nil, "The past PRs leave the card for the list.")
        _ = try revealOnBoard(listButton)
        try attach("The open PR stays on the card beside the past PRs button", elementID: "task-card-\(taskID)")
        try click(waitFor(listButton))
        let closed613 = try waitFor(link613, timeout: .seconds(10)) { $0.value == "closed" }
        let earlier612 = try waitFor(link612, timeout: .seconds(5))
        try assert(earlier612.top < closed613.top, "The list is oldest first.")
        try attach("Switched branch: earlier and closed PRs listed")
        try attach("The past PRs list: the earlier PR above the closed one", elementID: "task-pr-list-\(taskID)")
        try keys("Escape")
        try waitForAbsence(link613, timeout: .seconds(5))

        // The closed PR is replaced by a fresh one for the same branch.
        try "head.\(firstBranch)=611\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        try assert(try worktreeRecords30(taskID).last?["pullRequestNumber"] as? Int == 614, "A later PR replaces the closed one")
        try assert(try pastPullRequestNumbers30(taskID) == [612, 613], "The closed PR joins the past ones")
        // With two open PRs, every PR moves into the list: the open ones first, then the past ones.
        let allButton = try waitFor(listButton, timeout: .seconds(15)) { $0.value == "all" }
        try assert(allButton.name == "4 PRs. Show pull requests", "The button counts every PR: \(allButton.name)")
        try assert(try query(link611) == nil, "Several open PRs leave the card for the list.")
        _ = try revealOnBoard(listButton)
        try click(waitFor(listButton))
        _ = try waitFor("task-pr-link-\(taskID)-614", timeout: .seconds(5))
        let listedOrder = try [611, 614, 612, 613].map { try waitFor("task-pr-link-\(taskID)-\($0)").top }
        try assert(listedOrder == listedOrder.sorted(), "Open PRs come first, then the past ones, each oldest first: \(listedOrder)")
        try attach("Two open PRs: every PR listed, open ones first")
        try attach("The pull request list, open ones above the past ones", elementID: "task-pr-list-\(taskID)")
        try keys("Escape")
        try waitForAbsence("task-pr-link-\(taskID)-614", timeout: .seconds(5))

        // The first worktree's PR merges; renewing just that worktree gives it a fresh branch.
        try "611=merged\nhead.\(firstBranch)=611\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        try assert(try worktreeRecords30(taskID).first?["isPullRequestMerged"] as? Bool == true, "The status read records the merge")
        let renewed = try unwrap((try runCLI(["task", "repository", "renew", taskID, "--worktree", firstPath])["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]], "renewed")
        try assert(renewed.count == 2, "Both worktrees stay")
        try assert(renewed[0]["branch"] as? String != firstBranch, "The renewed worktree is on a fresh branch.")
        try assert(renewed[0]["pullRequestNumber"] as? Int == nil, "The renewed worktree has no PR yet")
        try assert(renewed[1]["worktreePath"] as? String == secondPath, "The other worktree keeps its path")
        try assert(renewed[1]["branch"] as? String == "detect-switched", "The other worktree keeps its branch")
        try assert(renewed[1]["pullRequestNumber"] as? Int == 614, "The other worktree and its PR are unchanged.")
        try assert(try pastPullRequestNumbers30(taskID).sorted() == [611, 612, 613], "The merged PR is listed once with the past ones.")
        // One open PR is left: it shows on the card again, and the merged one joins the past ones.
        _ = try waitFor("task-pr-link-\(taskID)-614", timeout: .seconds(15))
        let mergedButton = try waitFor(listButton, timeout: .seconds(15)) { $0.value == "past" }
        try assert(mergedButton.name == "3 past. Show past pull requests", "The button counts the past PRs: \(mergedButton.name)")
        _ = try revealOnBoard(listButton)
        try click(waitFor(listButton))
        _ = try waitFor("task-pr-link-\(taskID)-611", timeout: .seconds(15)) { $0.value == "merged" }
        try attach("Renewed worktree: merged PR listed, sibling on the card")
        try keys("Escape")
        try waitForAbsence("task-pr-link-\(taskID)-611", timeout: .seconds(5))

        try "611=merged\n614=merged\nhead.detect-switched=614\n".write(to: stateURL, atomically: true, encoding: .utf8)
        // Once the sibling's PR merges too, the repository's one chip opens the renewed worktree,
        // the active one, and its branch menu shows the merged worktree's locked settings.
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        try waitUntil(timeout: .seconds(15), "The status read records the sibling's merge") {
            (try? self.worktreeRecords30(taskID).last?["isPullRequestMerged"] as? Bool) == true
        }
        let renewedBranch = try unwrap(renewed[0]["branch"] as? String, "renewed branch")
        try openTask(named: "Detect pull requests UI")
        try click(waitForStableFrame("conversation-repository-badge-primary", timeout: .seconds(10)))
        try assert(try query("conversation-repository-badge-primary-detect-switched") == nil, "One chip for the repository's two worktrees.")
        let chipCapsule = try waitFor("conversation-repository-chip-primary")
        for number in [611, 614] {
            let links = try queryAll("task-header-pr-link-\(number)")
            try assert(links.count == 1, "#\(number) is linked once in the header: \(links.count)")
            let link = links[0]
            try assert(link.left >= chipCapsule.left - 1 && link.right <= chipCapsule.right + 1
                       && link.top >= chipCapsule.top - 1 && link.bottom <= chipCapsule.bottom + 1,
                       "#\(number) sits inside the repository's one chip: \(link.bounds) in \(chipCapsule.bounds)")
        }
        try attach("One chip links the pull requests of both worktrees", elementID: "conversation-repository-chip-primary")
        func branchValue() -> String { self.accessibleLabelOrValue(of: (try? self.query("conversation-repository-branch-value")) ?? nil) }
        try waitUntil(timeout: .seconds(5), "The chip opens the worktree whose pull request isn't merged: \(branchValue())") { branchValue() == renewedBranch }
        try click(waitFor("conversation-repository-worktree-menu", timeout: .seconds(5)))
        let mergedChoice = try waitFor("conversation-repository-worktree-detect-switched", timeout: .seconds(5))
        try assert(mergedChoice.label.contains("#614 merged"), "The menu marks the merged worktree: \(mergedChoice.label)")
        try attach("The branch menu lists the merged worktree")
        try click(mergedChoice)
        try waitUntil(timeout: .seconds(5), "Choosing it shows the merged worktree") { branchValue() == "detect-switched" }
        _ = try waitFor("conversation-repository-settings-locked")
        try assert(try query("conversation-repository-branch-edit") == nil, "A merged worktree's settings are read-only.")
        try attach("The merged worktree's read-only settings")
        try keys("Escape")
        try waitForAbsence("conversation-repository-branch-value", timeout: .seconds(5))
        try click(waitFor("back-to-board-button"))
        try assert((try runCLI(["task", "move", taskID, "Done"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String == "Done", "The task moves to Done")
        let probesAtDone = (try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? ""
        let doneStatus = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]]
        let doneListed = (doneStatus ?? []).map { "\($0["number"] as? Int ?? 0) past=\($0["past"] as? Bool ?? false)" }.sorted()
        try assert(doneListed == ["611 past=true", "612 past=true", "613 past=true", "614 past=false"],
                   "A Done task lists its recorded pull requests without probing: \(doneListed)")
        try assert(((try? String(contentsOf: detectLogURL, encoding: .utf8)) ?? "") == probesAtDone, "A Done task is never probed.")
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-task-\(taskID)", timeout: .seconds(10))
        for number in [611, 612, 613, 614] {
            let link = try waitFor("done-archive-pr-link-\(taskID)-\(number)", timeout: .seconds(10))
            // Four links beside the title keep each number on one line: a wrapped
            // number would shrink its link to the 30 pt minimum.
            try assert(link.width > 31, "PR #\(number) isn't wrapped: \(link.bounds)")
        }
        try assert(try query("done-archive-pr-link-\(taskID)-613")?.value == "closed", "The archive reads #613 as closed")
        try assert(try query("done-archive-pr-link-\(taskID)-614")?.value == "merged", "The archive reads #614 as merged")
        try attach("The Done archive row's pull request links", elementID: "done-archive-task-\(taskID)")
        try attach("Done archive lists every pull request of the task")
    }

    // case-contract: test_task_pr_link_registers_pull_request_for_worktree_branch | `task pr link <task-id> --worktree <path> --url <pr-url>` reads the pull request from GitHub and records it on that worktree when its head branch is the worktree's checked-out branch, so `task get` and `task pr status` list it. A pull request for another branch is rejected with an error naming both branches, an invalid URL and a pull request GitHub can't find are rejected, and each failure leaves the task unchanged. With one worktree of the repository `--repo` selects it; a pull request GitHub later closes is recorded as closed on the next read, and the worktree's chip settings in the task header show it as #N · closed, linking to it; the task header links every pull request inside its repository's chip, right of the repository name, as a #N link valued its recorded state, and no separate pull request link stands outside the chips; the earlier pull request comes first. Linking again replaces the link and keeps the earlier pull request listed with the task's past pull requests, and the header then links both in that worktree's chip (the retired record keeps the worktree's path), the new one valued open and the earlier one closed. A worktree switched by hand to a branch that can't be a task branch (the repository's default branch) keeps its recorded branch and pull request on a read, and linking that branch's pull request is rejected. Linking is rejected on a Done task.
    func test_task_pr_link_registers_pull_request_for_worktree_branch() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let ghEnvironment = try makeGitHubStateFixture(expectedNumbers: [])
        let stateURL = URL(fileURLWithPath: try unwrap(ghEnvironment["PLAYHOUSE_E2E_GH_STATE_PATH"], "gh state"))
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ghEnvironment)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Link pull requests UI", "--prompt", "Fixture task description.", "--repo", fixture.primary.path,
        ])["result"] as? [String: Any], "created task")
        let taskID = try unwrap(created["id"] as? String, "task ID")
        try openTask(named: "Link pull requests UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Link pull requests UI")
        try click(waitFor("back-to-board-button"))
        let record = try unwrap(try worktreeRecords30(taskID).first, "worktree")
        let branch = try unwrap(record["branch"] as? String, "branch")
        let worktreePath = try unwrap(record["worktreePath"] as? String, "worktree path")
        // Only the other branch's PR exists yet, so the card's own probe has nothing to detect.
        try "head.someone-else=622\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let link = ["task", "pr", "link", taskID, "--worktree", worktreePath, "--url"]

        try assertCLIError(try runCLI(link + ["not a url"], expectedStatus: 2, extraEnvironment: ghEnvironment), code: "invalid_argument")
        let mismatch = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/622"], expectedStatus: 2, extraEnvironment: ghEnvironment)
        try assertCLIError(mismatch, code: "invalid_argument")
        try assert(cliErrorMessage30(mismatch).contains("is for branch 'someone-else'"), cliErrorMessage30(mismatch))
        try assert(cliErrorMessage30(mismatch).contains("is on branch '\(branch)'"), cliErrorMessage30(mismatch))
        let missing = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/699"], expectedStatus: 1, extraEnvironment: ghEnvironment)
        try assert(missing["ok"] as? Bool == false, "A PR GitHub can't find is rejected")
        try assert(try worktreeRecords30(taskID).first?["pullRequestNumber"] as? Int == nil, "Failed links change nothing.")
        try assert(try query("task-pr-link-\(taskID)-622") == nil, "The other branch's PR never reaches the card")

        try "head.\(branch)=621\nhead.someone-else=622\nhead.\(branch)-later=623\n".write(to: stateURL, atomically: true, encoding: .utf8)
        let linked = try unwrap(((try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/621"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["repositoryWorktrees"] as? [[String: Any]])?.first, "linked worktree")
        try assert(linked["pullRequestNumber"] as? Int == 621, "The link records #621")
        try assert(linked["pullRequestURL"] as? String == "https://github.com/playhouse-test/fixture/pull/621", "The link records its URL")
        let status = try unwrap(try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)["result"] as? [[String: Any]], "status")
        try assert(status.compactMap { $0["number"] as? Int } == [621], "The status lists the linked PR")
        try assert(status.first?["worktreePath"] as? String == worktreePath, "The status names its worktree")
        let link621 = "task-pr-link-\(taskID)-621"
        _ = try waitFor(link621, timeout: .seconds(15))
        _ = try revealOnBoard(link621)
        try attach("Linked pull request on the card")

        // GitHub closes the linked PR: the next read records it as closed.
        try "head.\(branch)=621\n621.closed=true\nhead.someone-else=622\nhead.\(branch)-later=623\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        let closed = try unwrap(try worktreeRecords30(taskID).first, "closed worktree")
        try assert(closed["pullRequestNumber"] as? Int == 621, "The closed PR stays recorded")
        try assert(closed["isPullRequestClosed"] as? Bool == true, "A PR closed on GitHub is recorded as closed.")
        try assert(closed["isPullRequestMerged"] as? Bool == false, "A closed PR isn't merged")
        _ = try waitFor(link621, timeout: .seconds(15)) { $0.value == "closed" }
        // The task header's chip settings show the worktree's pull request and its state.
        try openTask(named: "Link pull requests UI")
        // The repository chip itself links the pull request, right of the repository name.
        let headerLink621 = try waitFor("task-header-pr-link-621", timeout: .seconds(10)) { $0.value == "closed" }
        let chip = try waitFor("conversation-repository-badge-primary", timeout: .seconds(10))
        let capsule = try waitFor("conversation-repository-chip-primary", timeout: .seconds(10))
        try assert(headerLink621.label == "Pull request #621", "The header link names its pull request: \(headerLink621.label)")
        try assert(headerLink621.left >= chip.left + chip.width - 1, "The link sits right of the repository name")
        try assert(holds30(capsule, headerLink621) && holds30(capsule, chip), "The link sits inside the repository chip: \(capsule.bounds) \(headerLink621.bounds)")
        try assert(try queryAll("task-header-pr-link-621").count == 1, "No separate link stands outside the chip")
        try assertPullRequestNumberColor(headerLink621, state: "closed", name: "pr-link-621-closed-ink")
        try attach("Task header links its closed pull request inside the repository chip")
        try attach("The repository chip with its closed pull request link", elementID: "conversation-repository-chip-primary")
        try click(chip)
        // A recorded URL makes the row a link to the pull request on GitHub.
        let headerPullRequest = try waitFor("conversation-repository-pull-request", timeout: .seconds(5))
        try assert(headerPullRequest.label == "#621 · closed", "The worktree's settings name its pull request and state: \(headerPullRequest.label)")
        try assert(headerPullRequest.value == "closed", "The row reads closed: \(String(describing: headerPullRequest.value))")
        try attach("Worktree settings list its closed pull request")
        if let popover = try popoverWindowBounds(containing: headerPullRequest) {
            try attachBounds30(popover, named: "The worktree settings' pull request row")
        }
        try keys("Escape")
        try waitForAbsence("conversation-repository-pull-request", timeout: .seconds(5))
        try click(waitFor("back-to-board-button"))

        // With a single worktree of the repository, --repo selects it.
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "-b", "\(branch)-later")
        let relinked = try unwrap(try runCLI([
            "task", "pr", "link", taskID, "--repo", fixture.primary.path, "--url", "https://github.com/playhouse-test/fixture/pull/623",
        ], extraEnvironment: ghEnvironment)["result"] as? [String: Any], "relinked")
        let relinkedRecord = try unwrap((relinked["repositoryWorktrees"] as? [[String: Any]])?.first, "relinked worktree")
        try assert(relinkedRecord["pullRequestNumber"] as? Int == 623, "Relinking records #623")
        try assert(relinkedRecord["branch"] as? String == "\(branch)-later", "Linking records the branch the PR is for.")
        try assert(try pastPullRequestNumbers30(taskID) == [621], "The earlier link is kept with the past PRs")
        _ = try waitFor("task-pr-link-\(taskID)-623", timeout: .seconds(15))
        try assert(try query(link621) != nil, "The earlier linked PR stays on the card.")
        try attach("Relinked pull request beside the earlier one")
        // The chip links the relinked PR beside the earlier, closed one.
        try openTask(named: "Link pull requests UI")
        let headerLink623 = try waitFor("task-header-pr-link-623", timeout: .seconds(10)) { $0.value == "open" }
        let earlierHeaderLink = try waitFor("task-header-pr-link-621", timeout: .seconds(5)) { $0.value == "closed" }
        try assert(headerLink623.label == "Pull request #623", "The header link names its pull request: \(headerLink623.label)")
        try assert(earlierHeaderLink.left + earlierHeaderLink.width <= headerLink623.left, "The earlier PR comes first")
        try assertPullRequestNumberColor(headerLink623, state: "open", name: "pr-link-623-open-ink")
        try assertPullRequestNumberColor(earlierHeaderLink, state: "closed", name: "pr-link-621-earlier-ink")
        let relinkedChip = try waitFor("conversation-repository-badge-primary", timeout: .seconds(5))
        let relinkedCapsule = try waitFor("conversation-repository-chip-primary", timeout: .seconds(5))
        try assert(earlierHeaderLink.left >= relinkedChip.left + relinkedChip.width - 1, "Both links sit right of the repository name")
        try assert(holds30(relinkedCapsule, headerLink623) && holds30(relinkedCapsule, earlierHeaderLink), "Both PRs sit in the worktree's chip")
        try attach("Task header links the relinked and earlier pull requests inside the repository chip")
        try attach("The repository chip with its open and closed pull request links", elementID: "conversation-repository-chip-primary")
        try click(waitFor("back-to-board-button"))

        // A worktree switched to a branch that can't be a task branch (the default branch) keeps its record.
        let defaultBranch = try runGitOutput(fixture.primary, "branch", "--show-current")
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "--ignore-other-worktrees", defaultBranch)
        try "head.\(branch)-later=623\nhead.\(defaultBranch)=624\n".write(to: stateURL, atomically: true, encoding: .utf8)
        _ = try runCLI(["task", "pr", "status", taskID], extraEnvironment: ghEnvironment)
        let guarded = try unwrap(try worktreeRecords30(taskID).first, "guarded worktree")
        try assert(guarded["branch"] as? String == "\(branch)-later", "A read doesn't adopt the default branch.")
        try assert(guarded["pullRequestNumber"] as? Int == 623, "The recorded PR stays")
        let refused = try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/624"], expectedStatus: 2, extraEnvironment: ghEnvironment)
        try assertCLIError(refused, code: "invalid_argument")
        try assert(cliErrorMessage30(refused).contains("is on branch '\(defaultBranch)', which can't be a task branch"), cliErrorMessage30(refused))
        Thread.sleep(forTimeInterval: 3)
        try assert(try query("task-pr-link-\(taskID)-624") == nil, "The default branch's PR never reaches the card.")
        try runGit(URL(fileURLWithPath: worktreePath), "checkout", "-q", "\(branch)-later")

        try "623=merged\n".write(to: stateURL, atomically: true, encoding: .utf8)
        try assert((try runCLI(["task", "move", taskID, "Done"], extraEnvironment: ghEnvironment)["result"] as? [String: Any])?["status"] as? String == "Done", "The task moves to Done")
        try assertCLIError(try runCLI(link + ["https://github.com/playhouse-test/fixture/pull/621"], expectedStatus: 1, extraEnvironment: ghEnvironment), code: "invalid_transition")
    }

    private func worktreeRecords30(_ taskID: String) throws -> [[String: Any]] {
        try unwrap(try taskRecord(id: taskID)?["repositoryWorktrees"] as? [[String: Any]], "worktrees of \(taskID)")
    }

    private func pastPullRequestNumbers30(_ taskID: String) throws -> [Int] {
        ((try taskRecord(id: taskID)?["pastRepositoryWorktrees"] as? [[String: Any]]) ?? []).compactMap { $0["pullRequestNumber"] as? Int }
    }

    private func cliErrorMessage30(_ response: [String: Any]) -> String {
        (response["error"] as? [String: Any])?["message"] as? String ?? ""
    }

    /// A text control's contents: GTK exposes an entry's or a text view's text as its text.
    private func fieldText30(_ element: AccessibleElement) -> String {
        element.text ?? element.value ?? ""
    }

    /// Scrolls a Settings tab's form until `id` lies inside its visible part, as XCUITest scrolls
    /// an element into view (each tab's form is its own scroll view under the tab row). The wheel
    /// turns in the form's left margin, outside the prompt editors, which scroll on their own.
    private func settingsControl30(_ id: String, form formID: String = "workspace-settings-general-form") throws -> AccessibleElement {
        let form = try waitFor(formID, timeout: .seconds(10))
        func inside(_ element: AccessibleElement) -> Bool { element.top >= form.top && element.bottom <= form.bottom }
        var target = try waitFor(id, timeout: .seconds(10))
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(form.left + 8), String(form.midY)])
        for _ in 0..<60 {
            guard !inside(target) else { break }
            _ = try command("/usr/bin/xdotool", ["click", target.top < form.top ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.15)
            target = try waitFor(id)
        }
        try assert(inside(target), "\(id) should scroll into the Settings form's visible part: \(target.bounds) in \(form.bounds)")
        return target
    }

    /// Scrolls the System Prompts tab until `id` is fully visible, as XCUITest scrolls an element
    /// into view before clicking it.
    @discardableResult
    private func revealInSettingsPage30(_ id: String) throws -> AccessibleElement {
        try settingsControl30(id, form: "workspace-settings-system-prompts-form")
    }

    private func attachBounds30(_ bounds: [Int], named name: String) throws {
        let url = artifacts.appendingPathComponent(name + ".png")
        let script = "import sys\nfrom PIL import ImageGrab\nx, y, w, h = map(int, sys.argv[2:6])\nImageGrab.grab(bbox=(max(0, x), max(0, y), x + w, y + h)).save(sys.argv[1])\n"
        _ = try command("/usr/bin/python3", ["-c", script, url.path] + bounds.map(String.init))
    }
}

extension LinuxUIFixture {
    static let cases30: [String: LinuxUICase] = [
        "test_settings_cpu_usage_color_max_round_trip": { try $0.test_settings_cpu_usage_color_max_round_trip() },
        "test_settings_system_prompts_customize_and_reset": { try $0.test_settings_system_prompts_customize_and_reset() },
        "test_task_repository_add_worktree_keeps_several_worktrees_per_repository": { try $0.test_task_repository_add_worktree_keeps_several_worktrees_per_repository() },
        "test_task_pr_status_detects_branch_pull_requests_and_switched_branches": { try $0.test_task_pr_status_detects_branch_pull_requests_and_switched_branches() },
        "test_task_pr_link_registers_pull_request_for_worktree_branch": { try $0.test_task_pr_link_registers_pull_request_for_worktree_branch() },
    ]
}

/// The outer element's bounds hold the inner one's, within a point.
private func holds30(_ outer: AccessibleElement, _ inner: AccessibleElement) -> Bool {
    inner.left >= outer.left - 1 && inner.top >= outer.top - 1
        && inner.left + inner.width <= outer.left + outer.width + 1 && inner.top + inner.height <= outer.top + outer.height + 1
}
