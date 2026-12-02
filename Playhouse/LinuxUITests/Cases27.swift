import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases27.swift.
extension LinuxUIFixture {
    // case-contract: test_skills_enable_state_and_outside_links_persist | Turning a skill off is stored by Playhouse rather than in either provider's settings, survives fresh CLI processes and reopening the Skills page, and can be turned back on. The row's actions menu has Disable, or Enable for a skill that is off, which takes effect as soon as it is chosen; a skill that is off shows grayed out, its menu's Use is disabled, and the row still responds, and turning a skill on disk on or off never starts a Claude Code session. Making a skill available outside Playhouse writes a real symlink into the other provider's layout (an absolute link in Claude's global skills folder, a relative link inside the repository), after which the skill shows as Linked; an existing file at the link path is left untouched and the request fails with already_exists, removing the outside link deletes only the symlink and keeps the skill, and a skill without a link cannot be unlinked.
    func test_skills_enable_state_and_outside_links_persist() throws {
        let repository = try makeSkillRepository("skills-link-repo", skills: [
            ".agents/skills/repo-agents/SKILL.md": skillManifest("repo-agents", "Repository agents skill"),
        ])
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "global-agents", "Global agents skill")
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "blocked", "Its link path is taken")
        // The Skills page reads Claude Code's built-ins from a provider session.
        let claudeExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-skills-link")
        let sessionsURL = URL(fileURLWithPath: claudeExecutable.path + ".sessions")
        func claudeSessions() -> Int { ((try? String(contentsOf: sessionsURL, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let claudeSkills = skillsHome.appendingPathComponent(".claude/skills")
        try FileManager.default.createDirectory(at: claudeSkills, withIntermediateDirectories: true)
        try "Not a skill, just a file in the way.\n".write(to: claudeSkills.appendingPathComponent("blocked"), atomically: true, encoding: .utf8)
        // The daemon also re-reads Claude's plan usage every 30 seconds, each read in a Claude Code
        // session of its own; the slower Linux run would see one land in a 3-second window below,
        // so the periodic read waits out the case and only the launch read remains.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: ["PLAYHOUSE_E2E_USAGE_REFRESH_SECONDS": "3600"])
        // The window reads Claude's plan usage once at launch, in a session of its own; count from after it.
        let usageReadsURL = URL(fileURLWithPath: claudeExecutable.path + ".usage-reads")
        try waitUntil(timeout: .seconds(30), "Launch reads Claude's plan usage.") { FileManager.default.fileExists(atPath: usageReadsURL.path) }
        let sessionsAtLaunch = claudeSessions()
        let task = try createSkillsTask("Skills links", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        func globalSkill(_ name: String) throws -> [String: Any]? { skillsByName(try skillCatalog(taskID: taskID)["global"])[name] }
        try openTask(named: "Skills links")
        try openSkillsPage()
        try selectSkillsTab("Global")

        _ = try waitFor("skill-row-global-agents", timeout: .seconds(10))
        try assert(isSkillOn("global-agents"), "global-agents starts on.")
        try assert(try queryInside("skill-row-global-agents", role: "switch").isEmpty, "A row has no switch; its menu turns it on or off.")
        // The page reads Claude Code's built-ins once when it opens.
        try waitUntil(timeout: .seconds(20), "Opening the Skills page reads Claude Code's built-ins.") { claudeSessions() > sessionsAtLaunch }
        let sessionsBeforeToggle = claudeSessions()
        try toggleSkill("global-agents")
        try waitUntil(timeout: .milliseconds(750), "Disable takes effect as soon as it is chosen.") { self.isSkillOff("global-agents") }
        try waitUntil(timeout: .seconds(10), "Turning a skill off is saved where a fresh CLI process reads it.") {
            ((try? globalSkill("global-agents"))??["enabled"] as? Bool) == false
        }
        try assert(staysFalse(for: 3) { claudeSessions() > sessionsBeforeToggle },
                   "Turning a skill on disk off must not start a Claude Code session.")
        try assert(!FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("config.toml").path), "Codex's config is not written.")
        try assert(!FileManager.default.fileExists(atPath: skillsHome.appendingPathComponent(".claude/settings.json").path), "Claude's settings are not written.")
        try click(waitFor("skills-back-button"))
        try openSkillsPage()
        try selectSkillsTab("Global")
        try waitUntil(timeout: .seconds(10), "The off state survives reopening the Skills page.") {
            self.exists("skill-row-global-agents") && self.isSkillOff("global-agents")
        }
        try attach("A skill turned off in the Global section, grayed out")
        // A grayed-out skill still responds: its menu opens, with Use disabled and Enable offered.
        try click(waitFor("skill-actions-global-agents"))
        let disabledUse = try waitFor("skill-use-global-agents", timeout: .seconds(5))
        try assert(!disabledUse.enabled, "A skill that is off can't be used.")
        try assert(try query("name:Enable") != nil, "A skill that is off offers Enable.")
        try attach("The menu of a skill that is off: Use disabled, Enable offered")
        try keys("Escape")
        try waitForAbsence("skill-use-global-agents", timeout: .seconds(5))
        let sessionsBeforeTurningOn = claudeSessions()
        try toggleSkill("global-agents")
        try waitUntil(timeout: .milliseconds(750), "Enable takes effect at once.") { self.isSkillOn("global-agents") }
        try waitUntil(timeout: .seconds(10), "Turning the skill on is saved.") { ((try? globalSkill("global-agents"))??["enabled"] as? Bool) == true }
        try assert(staysFalse(for: 3) { claudeSessions() > sessionsBeforeTurningOn },
                   "Turning a skill on disk back on must not start a Claude Code session.")

        try clickSkillMenuItem(skill: "global-agents", item: "skill-link-global-agents", title: "Make Available Outside Playhouse…")
        try waitUntil(timeout: .seconds(5), "The link confirmation shows.") { self.exists("confirm-link-skill") || self.exists("name:Create Link") }
        try attach("Make available outside Playhouse confirmation")
        try clickDialogButton("confirm-link-skill", title: "Create Link")
        try waitUntil(timeout: .seconds(10), "Creating the link writes the symlink.") {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: claudeSkills.appendingPathComponent("global-agents").path)) != nil
        }
        try revealSkillHint("global-agents")
        _ = try waitFor("skill-linked-global-agents", timeout: .seconds(10))
        let link = claudeSkills.appendingPathComponent("global-agents")
        try assert(resolvedPath(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
                   == resolvedPath(skillsHome.appendingPathComponent(".agents/skills/global-agents").path),
                   "The global link points at the skill's folder.")
        try attach("A global skill linked for use outside Playhouse")

        try clickSkillMenuItem(skill: "blocked", item: "skill-link-blocked", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-skill", title: "Create Link")
        let error = try waitFor("skills-error", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: error).contains("already exists"), "The error names the existing file: \(accessibleLabelOrValue(of: error))")
        try attach("A blocked outside link shows its error")
        try assert(try String(contentsOf: claudeSkills.appendingPathComponent("blocked"), encoding: .utf8) == "Not a skill, just a file in the way.\n",
                   "The existing file is left untouched.")
        try assertCLIError(try runCLI(["skills", "link", "--task", taskID, "--skill", "global:blocked"], expectedStatus: 1), code: "already_exists")

        try selectSkillsTab("Repo")
        try clickSkillMenuItem(skill: "repo-agents", item: "skill-link-repo-agents", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-skill", title: "Create Link")
        try waitUntil(timeout: .seconds(10), "Linking a repository skill writes its symlink.") {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: worktree.appendingPathComponent(".claude/skills/repo-agents").path)) != nil
        }
        try revealSkillHint("repo-agents")
        _ = try waitFor("skill-linked-repo-agents", timeout: .seconds(10))
        try assert(try FileManager.default.destinationOfSymbolicLink(atPath: worktree.appendingPathComponent(".claude/skills/repo-agents").path)
                   == "../../.agents/skills/repo-agents", "A repository link is relative, so it can be committed.")

        try selectSkillsTab("Global")
        try clickSkillMenuItem(skill: "global-agents", item: "skill-unlink-global-agents", title: "Remove Outside Link")
        try waitUntil(timeout: .seconds(10), "Removing the outside link deletes the symlink.") {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil
        }
        try revealSkillHint("global-agents")
        try waitForAbsence("skill-linked-global-agents", timeout: .seconds(10))
        try assert((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == nil, "Removing the outside link deletes only the symlink.")
        try assert(FileManager.default.fileExists(atPath: skillsHome.appendingPathComponent(".agents/skills/global-agents/SKILL.md").path),
                   "The skill itself stays.")
        try assertCLIError(try runCLI(["skills", "unlink", "--task", taskID, "--skill", "global:global-agents"], expectedStatus: 2), code: "invalid_argument")
    }

    // case-contract: test_skills_select_many_and_delete_together | Pressing and holding a skill row starts selecting skills, with no separate Select button: each editable row shows a checkbox that a click toggles, built-in skills show none and cannot be selected, and the header shows how many are selected with Fix, Delete, and Done. Deleting the selection after one confirmation removes every selected skill folder, repository and global alike, from disk, leaves unselected skills in place, forgets a deleted skill's off state, and ends selecting. A batch that includes a read-only or unknown skill deletes nothing and fails with invalid_argument or not_found.
    func test_skills_select_many_and_delete_together() throws {
        let repository = try makeSkillRepository("skills-select-repo", skills: [
            ".agents/skills/repo-one/SKILL.md": skillManifest("repo-one", "First repository skill"),
            ".agents/skills/repo-keep/SKILL.md": skillManifest("repo-keep", "Stays after the bulk delete"),
        ])
        let globalFolder = skillsHome.appendingPathComponent(".agents/skills")
        for name in ["global-one", "global-two"] { try writeSkill(in: globalFolder, name, "Global skill \(name)") }
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "codex-system-skill", "Bundled with Codex")
        try installClaudeFixtureExecutable(named: "claude-fixture-skills-select")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Skills select", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        _ = try runCLI(["skills", "disable", "--task", taskID, "--skill", "global:global-two"])
        try openTask(named: "Skills select")
        try openSkillsPage()

        // There is no Select button: a press and hold is how selecting starts, and Done leaves it.
        _ = try waitFor("new-skill-button", timeout: .seconds(5))
        try assert(!exists("skills-select-button"), "The header has no Select button.")
        try click(waitFor("skill-actions-repo-one"))
        _ = try menuItem("skill-delete-repo-one", title: "Delete…")
        try assert(try query("name:Select") == nil, "The actions menu has no Select item.")
        try keys("Escape")
        try waitForAbsence("name:Delete…", timeout: .seconds(5))
        try press(waitFor("skill-row-repo-one"), duration: 1.0)
        _ = try waitFor("skill-select-repo-one", timeout: .seconds(5))
        try assert(!exists("skill-editor-panel"), "A press and hold selects rather than opening the editor.")
        try click(waitFor("skills-selection-done"))
        try waitForAbsence("skill-select-repo-one", timeout: .seconds(5))
        try assert(exists("skill-actions-repo-one"), "Rows show their controls again.")

        // Press and hold a row to start selecting with it.
        try press(waitFor("skill-row-repo-one"), duration: 1.0)
        try waitUntil(timeout: .seconds(5), "Pressing and holding a skill starts selecting.") { self.exists("skills-selection-count") }
        try assert(selectionCount() == "1 selected", "The pressed skill is selected: \(selectionCount())")
        try assert(try waitFor("skill-select-repo-one").label == "Selected", "The pressed skill's checkbox is checked.")
        try assert(try waitFor("skill-select-repo-keep").label == "Not selected", "An unpressed skill's checkbox is unchecked.")
        try assert(!exists("skill-actions-repo-one"), "Selecting hides a row's own controls.")
        let card = try waitFor("skills-page")
        try assert(try waitFor("skills-selection-count").left >= card.left, "The selection's row fits the narrow card.")
        try assert(try waitFor("skills-selection-done").right <= card.right, "The selection's row fits the narrow card.")
        try attach("Selecting in the narrow Skills modal", elementID: "skills-page")
        try selectSkillsTab("Global")
        try clickSkillRow("global-one")
        try clickSkillRow("global-two")
        try waitUntil(timeout: .seconds(5), "A click selects a skill, across sections.") { self.selectionCount() == "3 selected" }
        try attach("Several skills selected for one action")
        try selectSkillsTab("Built-in")
        _ = try waitFor("skill-row-codex-system-skill", timeout: .seconds(10))
        try assert(!exists("skill-select-codex-system-skill"), "A built-in skill shows no checkbox.")
        try clickSkillRow("codex-system-skill")
        try assert(selectionCount() == "3 selected", "A built-in skill cannot be selected.")
        try selectSkillsTab("Global")
        try clickSkillRow("global-two")
        try waitUntil(timeout: .seconds(5), "Clicking a selected skill deselects it.") { self.selectionCount() == "2 selected" }
        try assert(try waitFor("skill-select-global-two").label == "Not selected", "A deselected skill's checkbox is unchecked.")
        try clickSkillRow("global-two")
        try waitUntil(timeout: .seconds(5), "Clicking again selects it.") { self.selectionCount() == "3 selected" }

        try assertCLIError(try runCLI(["skills", "delete", "--task", taskID, "--skill", "global:global-one", "--skill", "builtin:codex:codex-system-skill"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["skills", "delete", "--task", taskID, "--skill", "global:global-one", "--skill", "global:no-such-skill"], expectedStatus: 3), code: "not_found")
        try assert(FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("global-one").path), "A rejected batch deletes nothing.")

        try click(waitFor("skills-delete-selected"))
        try waitUntil(timeout: .seconds(5), "Delete asks for confirmation.") { self.exists("confirm-delete-skill") || self.exists("name:Delete") }
        try attach("Delete several skills confirmation")
        try clickDialogButton("confirm-delete-skill", title: "Delete")
        try waitUntil(timeout: .seconds(10), "Deleted skills leave the page.") {
            !self.exists("skill-row-global-one") && !self.exists("skill-row-global-two")
        }
        _ = try waitFor("new-skill-button", timeout: .seconds(5))
        try attach("Global section after deleting several skills")
        try assert(!FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("global-one").path), "global-one is deleted.")
        try assert(!FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("global-two").path), "global-two is deleted.")
        try assert(!FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".agents/skills/repo-one").path),
                   "A repository skill in the selection is deleted from the worktree.")
        try assert(FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".agents/skills/repo-keep/SKILL.md").path), "Unselected skills stay.")
        try selectSkillsTab("Repo")
        _ = try waitFor("skill-row-repo-keep", timeout: .seconds(5))
        try assert(!exists("skill-row-repo-one"), "repo-one leaves the Repo section.")
        let fresh = try skillCatalog(taskID: taskID)
        try assert((fresh["global"] as? [Any])?.count == 0, "No global skills remain.")
        try assert(skillsByName((fresh["repositories"] as? [[String: Any]])?.first?["skills"]).keys.sorted() == ["repo-keep"], "Only repo-keep remains.")
        try writeSkill(in: globalFolder, "global-two", "Recreated with the same name")
        try assert(skillsByName(try skillCatalog(taskID: taskID)["global"])["global-two"]?["enabled"] as? Bool == true,
                   "Deleting a skill forgets that it was turned off.")
    }

    // case-contract: test_skills_fix_with_agent_starts_task_for_repo_and_global_skills | A conflicting or invalid skill offers a Fix button on its row (and in the selection bar while selecting), and several selected skills can be fixed in one task. Fixing creates a task, on the source task's provider, whose saved prompt teaches the agent the skill format and lists each skill with its problem: repository skills by repository-relative path, to be fixed in the new task's own worktree of the source repository and committed and pushed like any code change, and global skills by absolute path, to be fixed in place with nothing to commit; the global skill folders are opened to the agent as context folders, and fixing only global skills needs no repository. The view switches to the new task's conversation, which sends that prompt as its own composer draft, leaving the composer empty and no unsent draft behind, so the turn runs in the new task's worktree with the global folders reachable. A skill with no problem, a built-in skill, an unknown skill, and a request without a task are rejected without opening a task.
    func test_skills_fix_with_agent_starts_task_for_repo_and_global_skills() throws {
        let repository = try makeSkillRepository("skills-fix-repo", skills: [
            ".agents/skills/repo-dup/SKILL.md": skillManifest("repo-dup", "The agents copy"),
            ".claude/skills/repo-dup/SKILL.md": skillManifest("repo-dup", "A different Claude copy"),
            ".agents/skills/repo-ok/SKILL.md": skillManifest("repo-ok", "Nothing to fix"),
        ])
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "global-dup", "The global agents copy")
        try writeSkill(in: skillsHome.appendingPathComponent(".claude/skills"), "global-dup", "The global Claude copy")
        let broken = skillsHome.appendingPathComponent(".agents/skills/global-broken")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try "No frontmatter here.\n".write(to: broken.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "codex-system-skill", "Bundled with Codex")
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-skills-fix")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        func turns() -> [[String: Any]] { claudeTurns(historyURL) }
        try launchApp(defaultParent: fixture.parent.path)
        let source = try createSkillsTask("Skills fix source", repositories: [repository], provider: "claude")
        let sourceID = try unwrap(source["id"] as? String)
        let sourceWorktree = try unwrap((source["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String)
        let tasksBefore = try boardTaskRecords().count
        try assertCLIError(try runCLI(["skills", "fix", "--task", sourceID, "--skill", "repo:\(repository.path)#repo-ok"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["skills", "fix", "--task", sourceID, "--skill", "builtin:codex:codex-system-skill"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["skills", "fix", "--task", sourceID, "--skill", "global:no-such-skill"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["skills", "fix", "--skill", "global:global-dup"], expectedStatus: 2), code: "invalid_argument")
        try assert(try boardTaskRecords().count == tasksBefore, "A rejected fix opens no task.")

        try openTask(named: "Skills fix source")
        try openSkillsPage()
        _ = try waitFor("skill-fix-repo-dup", timeout: .seconds(10))
        try assert(!exists("skill-fix-repo-ok"), "A skill without a problem has nothing to fix.")
        try selectSkillsTab("Global")
        _ = try waitFor("skill-fix-global-dup", timeout: .seconds(5))
        try assert(exists("skill-fix-global-broken"), "An invalid skill offers Fix with Agent too.")
        try attach("Conflicting and invalid skills offer Fix with Agent")

        // One skill, from its row: a global skill is fixed in place, with no repository.
        try click(waitFor("skill-fix-global-dup"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        _ = try waitFor("task-view-title", timeout: .seconds(40)) { self.accessibleLabelOrValue(of: $0) == "Fix skill global-dup" }
        let single = try unwrap(try boardTaskRecords().first { $0["title"] as? String == "Fix skill global-dup" }, "the fixing task")
        try assert((single["repositoryWorktrees"] as? [Any])?.count == 0, "Fixing only global skills needs no repository.")
        try waitUntil(timeout: .seconds(20), "The fixing task sends its prompt as soon as it opens.") {
            turns().contains { ($0["userText"] as? String)?.contains("`global-dup`") == true }
        }
        try assert(!(try unwrap(single["savedPrompt"] as? String, "saved prompt")).contains("commit and push"), "A global-only fix has nothing to commit.")

        // Several skills, selected across sections, fixed in one task.
        try openTask(named: "Skills fix source")
        try openSkillsPage()
        try press(waitFor("skill-row-repo-dup", timeout: .seconds(10)), duration: 1.0)
        try waitUntil(timeout: .seconds(5), "Pressing and holding starts selecting.") { self.selectionCount() == "1 selected" }
        try selectSkillsTab("Global")
        try clickSkillRow("global-dup")
        try clickSkillRow("global-broken")
        try waitUntil(timeout: .seconds(5), "Three skills are selected.") { self.selectionCount() == "3 selected" }
        try attach("Several broken skills selected to fix in one task")
        try click(waitFor("skills-fix-selected"))
        // The selection is sent in the gallery's order: repositories, then global skills by name.
        let title = "Fix skills repo-dup, global-broken, global-dup"
        _ = try waitFor("task-view-title", timeout: .seconds(40)) { self.accessibleLabelOrValue(of: $0) == title }
        let fixing = try unwrap(try boardTaskRecords().first { $0["title"] as? String == title }, "the fixing task")
        let fixingID = try unwrap(fixing["id"] as? String)
        let prompt = try unwrap(fixing["savedPrompt"] as? String, "saved prompt")
        try assert(fixing["conversationProvider"] as? String == "claude", "The fixing task uses the source task's provider.")
        try assert(prompt.contains("commit and push"), "Repository skills are committed and pushed.")
        try assert(prompt.contains("`repo-dup` in skills-fix-repo: `.agents/skills/repo-dup`, `.claude/skills/repo-dup`"), "The prompt lists repo-dup's copies: \(prompt)")
        try assert(!prompt.contains(sourceWorktree), "Repository paths are relative, so they point into the fixing task's worktree.")
        try assert(prompt.contains("not tracked by Git: fix them directly in place"), "Global skills are fixed in place.")
        try assert(prompt.contains("`global-broken`"), "The prompt lists global-broken.")
        try assert(!prompt.contains("repo-ok"), "The prompt leaves out repo-ok.")
        try assert(Set(((fixing["contextFolders"] as? [String]) ?? []).map(resolvedPath))
                   == Set([".agents/skills", ".claude/skills"].map { resolvedPath(skillsHome.appendingPathComponent($0).path) }),
                   "Global skill folders are opened to the agent.")
        try waitUntil(timeout: .seconds(20), "The conversation sends the fixing prompt.") { turns().contains { $0["userText"] as? String == prompt } }
        _ = try waitFor("user-message-*", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The sent prompt leaves the composer, so it cannot be sent twice.") { self.composerText().isEmpty }
        try attach("The fixing task's conversation after Fix with Agent")
        let turn = try unwrap(turns().first { $0["userText"] as? String == prompt }, "the fixing turn")
        let started = try unwrap(try taskRecord(id: fixingID), "the fixing task record")
        try assert(started["hasUnsentDraft"] as? Bool == false, "The sent prompt leaves no unsent draft behind.")
        try assert(turns().filter { $0["userText"] as? String == prompt }.count == 1, "The fixing prompt is sent exactly once.")
        let worktree = try unwrap((started["repositoryWorktrees"] as? [[String: Any]])?.first, "the fixing worktree")
        try assert(worktree["repositoryPath"] as? String == repository.path, "The fixing task works on the source repository.")
        try assert(worktree["isPending"] as? Bool == false, "Starting the fix creates the task's own worktree.")
        let worktreePath = try unwrap(worktree["worktreePath"] as? String)
        try assert(resolvedPath(worktreePath) != resolvedPath(sourceWorktree), "The fixing task has its own worktree.")
        try assert(resolvedPath(turn["cwd"] as? String ?? "") == resolvedPath(worktreePath), "The turn runs in the fixing task's worktree.")
        let arguments = try unwrap(turn["arguments"] as? [String], "turn arguments")
        let directories = Set(arguments.indices.filter { arguments[$0] == "--add-dir" }.map { resolvedPath(arguments[$0 + 1]) })
        for folder in [".agents/skills", ".claude/skills"] {
            try assert(directories.contains(resolvedPath(skillsHome.appendingPathComponent(folder).path)), "Claude Code can reach the global \(folder) folder.")
        }
    }

    // case-contract: test_skills_bridge_claude_launch_sees_agents_skills | A Claude turn sees the skills Claude Code does not read natively: Playhouse passes a Playhouse-owned --add-dir wrapper whose .claude/skills links to the task worktree's and the global .agents/skills folders, leaves skills Claude already reads out of the wrapper, and turns disabled skills off for that run with --settings skillOverrides, without writing to the repository or Claude's settings. Using a skill from the Skills page puts /skill-name at the start of the composer and the message reaches Claude Code unchanged. The resumed second turn gets the same wrapper, and turning the skill back on drops the override.
    func test_skills_bridge_claude_launch_sees_agents_skills() throws {
        let repository = try makeSkillRepository("skills-claude-repo", skills: [
            ".agents/skills/repo-agents/SKILL.md": skillManifest("repo-agents", "Bridged to Claude"),
            ".claude/skills/repo-claude/SKILL.md": skillManifest("repo-claude", "Claude reads this natively"),
            ".claude/skills/repo-off/SKILL.md": skillManifest("repo-off", "Turned off in Playhouse"),
        ])
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "global-agents", "Global skill bridged to Claude")
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-skills-bridge")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Claude skills", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        func turns() -> [[String: Any]] { claudeTurns(historyURL) }
        try openTask(named: "Claude skills")
        try openSkillsPage()
        _ = try waitFor("skill-row-repo-off", timeout: .seconds(10))
        try toggleSkill("repo-off")
        try waitUntil(timeout: .seconds(10), "repo-off turns off.") { self.isSkillOff("repo-off") }
        try selectSkillsTab("Built-in")
        _ = try waitFor("skill-row-simplify", timeout: .seconds(20))
        try toggleSkill("simplify")
        try waitUntil(timeout: .seconds(10), "simplify turns off.") { self.isSkillOff("simplify") }
        try selectSkillsTab("Repo")
        try useSkill("repo-agents")
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "Use puts /skill-name at the start of the composer: \(composerText())") { self.composerText() == "/repo-agents " }
        try type("Tell me a story.")
        try attach("Composer with a skill inserted from the Skills page")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The skill invocation reaches Claude Code unchanged.") {
            turns().contains { $0["userText"] as? String == "/repo-agents Tell me a story." }
        }
        let first = try unwrap(turns().first { $0["userText"] as? String == "/repo-agents Tell me a story." })
        let arguments = try unwrap(first["arguments"] as? [String])
        let directories = arguments.indices.filter { arguments[$0] == "--add-dir" }.map { arguments[$0 + 1] }
        try assert(directories.count == 1, "One Playhouse wrapper should be added: \(arguments)")
        let wrapper = URL(fileURLWithPath: try unwrap(directories.first))
        try assert(resolvedPath(wrapper.deletingLastPathComponent().path) == resolvedPath(dataDirectory.appendingPathComponent("skill-bridge/claude").path),
                   "The wrapper is Playhouse's own: \(wrapper.path)")
        let links = wrapper.appendingPathComponent(".claude/skills")
        try assert(try FileManager.default.contentsOfDirectory(atPath: links.path).sorted() == ["global-agents", "repo-agents"],
                   "Only skills Claude does not read natively are bridged.")
        try assert(resolvedPath(links.appendingPathComponent("repo-agents").path) == resolvedPath(worktree.appendingPathComponent(".agents/skills/repo-agents").path),
                   "The bridged repository skill links into the task's worktree.")
        let settingsIndex = try unwrap(arguments.firstIndex(of: "--settings"), "--settings")
        let settings = try unwrap(try JSONSerialization.jsonObject(with: Data(arguments[settingsIndex + 1].utf8)) as? [String: [String: String]])
        try assert(settings == ["skillOverrides": ["repo-off": "off", "simplify": "off"]],
                   "Disabled repository and Claude built-in skills are turned off for this run: \(settings)")
        try assert((first["skills"] as? [String])?.sorted() == ["global-agents", "repo-agents", "repo-claude"], "Claude Code lists the skills: \(first["skills"] ?? "")")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "The worktree is not written to.")
        try waitUntil(timeout: .seconds(20), "The first turn finishes in Review.") { (try? self.taskRecord(id: taskID)?["status"] as? String) == "Review" }

        try openSkillsPage()
        try toggleSkill("repo-off")
        try waitUntil(timeout: .seconds(10), "repo-off turns back on.") { self.isSkillOn("repo-off") }
        try selectSkillsTab("Built-in")
        _ = try waitFor("skill-row-simplify", timeout: .seconds(20))
        try toggleSkill("simplify")
        try waitUntil(timeout: .seconds(10), "simplify turns back on.") { self.isSkillOn("simplify") }
        try click(waitFor("skills-back-button"))
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Tell me a story again.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The second message reaches Claude Code.") {
            turns().contains { $0["userText"] as? String == "Tell me a story again." }
        }
        let second = try unwrap(turns().last { $0["userText"] as? String == "Tell me a story again." })
        try assert(second["resumed"] as? Bool == true, "The second turn resumes the Claude session.")
        let resumedArguments = try unwrap(second["arguments"] as? [String])
        try assert(resumedArguments.indices.filter { resumedArguments[$0] == "--add-dir" }.map { resolvedPath(resumedArguments[$0 + 1]) }
                   == [resolvedPath(wrapper.path)], "A resumed turn gets the same wrapper.")
        try assert(!resumedArguments.contains("--settings"), "Turning the skill back on drops the override.")
        try assert((second["skills"] as? [String])?.contains("repo-off") == true, "repo-off is listed again.")
    }

    // case-contract: test_skills_bridge_codex_thread_sees_claude_skills | A Codex turn sees the skills Codex does not read natively: Playhouse gives the shared app-server extra skill roots made of Playhouse-owned wrapper folders that link to the task worktree's and the global .claude/skills folders, leaves the cwd repository's .agents/skills to Codex, and starts the thread with a per-thread skills config that disables both the task's disabled skills and other tasks' bridged skills, without writing Codex's config.toml. Using a skill from the Skills page puts /skill-name in the composer, and the turn sends Codex a structured skill input naming that skill's SKILL.md alongside the text; a later turn without a skill sends none.
    func test_skills_bridge_codex_thread_sees_claude_skills() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let historyURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let other = try makeSkillRepository("skills-other-repo", skills: [
            ".claude/skills/other-claude/SKILL.md": skillManifest("other-claude", "Belongs to another task"),
        ])
        let repository = try makeSkillRepository("skills-codex-repo", skills: [
            ".claude/skills/repo-claude/SKILL.md": skillManifest("repo-claude", "Bridged to Codex"),
            ".agents/skills/repo-agents/SKILL.md": skillManifest("repo-agents", "Codex reads this natively"),
            ".agents/skills/repo-off/SKILL.md": skillManifest("repo-off", "Turned off in Playhouse"),
        ])
        try writeSkill(in: skillsHome.appendingPathComponent(".claude/skills"), "global-claude", "Global skill bridged to Codex")
        // The Skills page reads Claude Code's built-ins from a provider session.
        try installClaudeFixtureExecutable(named: "claude-fixture-skills-codex")
        // Its own daemon, so restarting it below leaves the UI runner's shared one alone.
        let daemonEnvironment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).skills-codex-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)
        try createTaskFixture(title: "Other skills task", roots: [other.path])
        let otherBridge = try unwrap(try runCLI(["skills", "bridge", "--task", try taskID(named: "Other skills task")])["result"] as? [String: Any])
        let otherLink = try unwrap((otherBridge["codexLinks"] as? [[String: Any]])?.first?["link"] as? String, "the other task's link")
        let otherWrapper = URL(fileURLWithPath: otherLink).deletingLastPathComponent()
        let task = try createSkillsTask("Codex skills", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        func history() -> [String: Any] { codexFixtureHistory(historyURL) }

        try openTask(named: "Codex skills")
        try openSkillsPage()
        _ = try waitFor("skill-row-repo-off", timeout: .seconds(10))
        try toggleSkill("repo-off")
        try waitUntil(timeout: .seconds(10), "repo-off turns off.") { self.isSkillOff("repo-off") }
        try useSkill("repo-claude")
        try waitUntil(timeout: .seconds(5), "Use puts /skill-name in the composer: \(composerText())") { self.composerText() == "/repo-claude " }
        try type("Complete this task.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The message reaches Codex.") { history()["userMessage"] as? String == "/repo-claude Complete this task." }
        let sent = history()
        let skillInputs = try unwrap(sent["skillInputs"] as? [[String: String]], "skill inputs")
        try assert(skillInputs.count == 1, "One skill input is sent: \(skillInputs)")
        try assert(skillInputs.first?["type"] == "skill", "The input is a skill input.")
        try assert(skillInputs.first?["name"] == "repo-claude", "The input names repo-claude.")
        try assert(resolvedPath(skillInputs.first?["path"] ?? "") == resolvedPath(worktree.appendingPathComponent(".claude/skills/repo-claude/SKILL.md").path),
                   "Codex receives a structured skill input naming the skill's SKILL.md.")
        let bridge = try unwrap(try runCLI(["skills", "bridge", "--task", taskID])["result"] as? [String: Any])
        let ownWrapper = URL(fileURLWithPath: try unwrap((bridge["codexLinks"] as? [[String: Any]])?.first?["link"] as? String)).deletingLastPathComponent()
        try assert(try FileManager.default.contentsOfDirectory(atPath: ownWrapper.path).filter { !$0.hasPrefix(".") }.sorted() == ["global-claude", "repo-claude"],
                   "The cwd repository's .agents skills stay native to Codex.")
        try assert(Set((sent["skillExtraRoots"] as? [String] ?? []).map(resolvedPath)) == Set([ownWrapper.path, otherWrapper.path].map(resolvedPath)),
                   "The shared app-server gets every task's wrapper as an extra root: \(sent["skillExtraRoots"] ?? "")")
        let config = (((sent["threadStartConfig"] as? [String: Any])?["skills"] as? [String: Any])?["config"] as? [[String: Any]]) ?? []
        let disabled = Set(config.filter { $0["enabled"] as? Bool == false }.compactMap { $0["path"] as? String }.map(resolvedPath))
        try assert(disabled.contains(resolvedPath(otherWrapper.appendingPathComponent("other-claude/SKILL.md").path)), "Another task's bridged skill is hidden.")
        try assert(disabled.contains(resolvedPath(worktree.appendingPathComponent(".agents/skills/repo-off/SKILL.md").path)), "A disabled native skill is turned off.")
        try assert(!disabled.contains { $0.hasPrefix(resolvedPath(ownWrapper.path)) }, "The thread's own bridged skills stay on.")
        try assert(!FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("config.toml").path), "Codex's config.toml is not written.")
        try attach("Codex turn started with a skill from the Skills page")
        try answerFixtureQuestionIfAsked()
        try waitUntil(timeout: .seconds(30), "The first turn should settle before the next message.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }

        // A restarted app-server loads the thread again, and must get the bridge again.
        let callsBefore = history()["skillExtraRootsCalls"] as? Int ?? 0
        // Stopping the bridge daemon also ends its app-server; the next send starts both again.
        try killDaemon(environment: daemonEnvironment)
        try click(waitFor("message-composer", timeout: .seconds(20)))
        try type("Complete this task again.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The second message reaches Codex.") { history()["userMessage"] as? String == "Complete this task again." }
        let resumed = history()
        try assert((resumed["skillInputs"] as? [[String: String]])?.count == 0, "A turn that names no skill sends none.")
        try assert(resumed["skillExtraRootsCalls"] as? Int ?? 0 > callsBefore, "The fresh app-server gets the extra skill roots again.")
        let resumedConfig = (((resumed["threadResumeConfig"] as? [String: Any])?["skills"] as? [String: Any])?["config"] as? [[String: Any]]) ?? []
        try assert(Set(resumedConfig.filter { $0["enabled"] as? Bool == false }.compactMap { $0["path"] as? String }.map(resolvedPath)) == disabled,
                   "The resumed thread gets the same per-thread skill config.")
        try answerFixtureQuestionIfAsked()
    }

    // case-contract: test_skills_private_create_list_convert_and_delete | A repository skill created with Private on is written only to Playhouse's private skill store, in a folder keyed by the source repository and laid out as .claude/skills/<name>/SKILL.md, with nothing written to the repository or the task worktree, whose git status stays clean. It is listed under its repository with scope private and a Private badge, every task on that repository sees it from its own worktree, and a task on another repository does not. A private skill cannot take a name that the committed skills of any of the task's repositories, the global skills, or the built-in skills already use, and a committed skill of the same name that appears later in a worktree takes precedence there: the private one is shown as Shadowed and used by neither provider. Editing saves the store's SKILL.md, a private skill cannot be linked outside Playhouse, Convert to Repository Skill moves it into the worktree's .agents/skills as a repository skill ready to commit, Make Private moves a repository skill back into the store and out of the worktree, Make Private to a repository moves a global skill into that repository's store, and Delete removes only its store folder.
    func test_skills_private_create_list_convert_and_delete() throws {
        let repository = try makeSkillRepository("skills-private-repo", skills: [
            ".agents/skills/committed/SKILL.md": skillManifest("committed", "A committed repository skill"),
        ])
        let other = try makeSkillRepository("skills-private-other", skills: [:])
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "global-taken", "A global skill")
        // The Skills page reads Claude Code's built-ins from a provider session.
        try installClaudeFixtureExecutable(named: "claude-fixture-skills-private")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Private skills", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        let store = try privateSkillStore(repository)
        let folder = store.appendingPathComponent(".claude/skills/deploy-notes")
        let privateID = "private:\(repository.path)#deploy-notes"
        func section(_ id: String = taskID) throws -> [[String: Any]] {
            try unwrap((try skillCatalog(taskID: id)["repositories"] as? [[String: Any]])?.first?["skills"] as? [[String: Any]], "the repository section")
        }
        func privateRecord(_ id: String = taskID) throws -> [String: Any]? { try section(id).first { $0["id"] as? String == privateID } }
        try openTask(named: "Private skills")
        // Where the sidebar's Skills button sits, so a later step can click it while the
        // Skills page is still sliding out and covers it.
        let skillsButton = try waitFor("open-skills-button", timeout: .seconds(15))
        let skillsButtonPoint = (skillsButton.midX, skillsButton.midY)
        try openSkillsPage()

        func fillNewSkill(name: String, description: String, body: String?) throws {
            try click(waitFor("new-skill-button"))
            _ = try waitFor("new-skill-name", timeout: .seconds(5))
            try typeIntoField("new-skill-name", text: name)
            try typeIntoField("new-skill-description", text: description)
            if let body { try typeIntoField("new-skill-body", text: body) }
            try assert(!exists("new-skill-private"), "A global skill has no Private switch.")
            try click(waitFor("new-skill-scope"))
            // The option sits in Save to's dropdown (the task header's repository chip has the same name).
            var option: AccessibleElement?
            try waitUntil(timeout: .seconds(5), "Save to should offer the task's repository.") {
                option = try self.queryInside("new-skill-scope", id: "name:skills-private-repo").first
                return option != nil
            }
            try click(try unwrap(option))
            let privateSwitch = try waitFor("new-skill-private", timeout: .seconds(5))
            // The narrow modal fits the switch on its own row below Save to, inside the panel.
            let scopeFrame = try waitFor("new-skill-scope")
            let panel = try waitFor("new-skill-panel")
            try assert(privateSwitch.top >= scopeFrame.bottom - 1, "The Private switch sits below Save to.")
            try assert(privateSwitch.right <= panel.right + 1, "The Private switch fits inside the panel.")
            try assert(scopeFrame.right <= panel.right + 1, "Save to fits inside the panel.")
            if !isOn(privateSwitch) { try click(privateSwitch) }
            try waitUntil(timeout: .seconds(5), "The Private switch turns on.") { self.isOn(try self.waitFor("new-skill-private")) }
        }

        try fillNewSkill(name: "committed", description: "Taken", body: nil)
        try click(waitFor("new-skill-create"))
        _ = try waitFor("new-skill-error", timeout: .seconds(5))
        try assert(!FileManager.default.fileExists(atPath: store.path), "A rejected private skill writes nothing.")
        try click(waitFor("new-skill-cancel"))
        try waitForAbsence("new-skill-name", timeout: .seconds(5))
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "private", "--name", "global-taken", "--description", "Taken"], expectedStatus: 1), code: "already_exists")
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "codex-system-skill", "Bundled with Codex")
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "private", "--name", "codex-system-skill", "--description", "Taken"], expectedStatus: 1), code: "already_exists")
        let bothID = try unwrap(try createSkillsTask("Private skills two repositories", repositories: [repository, other])["id"] as? String)
        try assertCLIError(try runCLI(["skills", "create", "--task", bothID, "--scope", "private", "--root", other.path, "--name", "committed",
                                       "--description", "Taken in the other repository"], expectedStatus: 1), code: "already_exists")
        try assert(!FileManager.default.fileExists(atPath: store.path), "A rejected private skill writes nothing.")

        try fillNewSkill(name: "deploy-notes", description: "Write deploy notes", body: "List the deploy steps.")
        try assert(accessibleLabelOrValue(of: try waitFor("new-skill-destination-note")).hasPrefix("Private:"), "The panel explains that nothing is written to the repository.")
        try attach("New Skill with Private on for a repository skill")
        try attach("New Skill in the narrow modal: Save to above Private", elementID: "new-skill-panel")
        try click(waitFor("new-skill-create"))
        try waitForAbsence("new-skill-name", timeout: .seconds(10))
        _ = try waitFor("skill-row-deploy-notes", timeout: .seconds(10))
        try assert(isListed("skill-row-deploy-notes", inSection: "skills-group-repo"), "The private skill shows in the Repo section.")
        try assert(exists("skills-repo-section-skills-private-repo"), "The Repo section names its repository.")
        try revealSkillHint("committed")
        try assert(!exists("skill-private-committed"), "A committed skill's hint has no Private badge.")
        try revealSkillHint("deploy-notes")
        _ = try waitFor("skill-private-deploy-notes", timeout: .seconds(5))
        try assert(try rowBadge("skill-provider-deploy-notes-claude-codex")?.label == "Claude and Codex", "OpenCode reads only skills in the repository and the home folder.")
        let location = accessibleLabelOrValue(of: try waitFor("skill-location-deploy-notes"))
        try assert(location.hasPrefix("Private to skills-private-repo"), "The hint names the repository it belongs to: \(location)")
        try assert(location.contains("Not on OpenCode"), "The hint says OpenCode doesn't use it.")
        try attach("A private skill's hint with its Private badge")
        try assert(try String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8)
                   == "---\nname: deploy-notes\ndescription: \"Write deploy notes\"\n---\n\nList the deploy steps.\n", "The store holds the new SKILL.md.")
        try assert(try String(contentsOf: store.appendingPathComponent("repository"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) == repository.path,
                   "The store records its repository.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "Creating a private skill writes nothing into the worktree.")
        try assert(try runGitOutput(repository, "status", "--porcelain") == "", "Creating a private skill writes nothing into the repository.")
        let created = try unwrap(try privateRecord(), "the private skill record")
        try assert(created["scope"] as? String == "private", "The skill's scope is private.")
        try assert(resolvedPath(created["folderPath"] as? String ?? "") == resolvedPath(folder.path), "The skill lives in the store.")
        try assert(((created["locations"] as? [[String: Any]]) ?? []).map { $0["layout"] as? String } == ["playhousePrivate"], "Its layout is playhousePrivate.")
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "private", "--name", "deploy-notes", "--description", "Again"], expectedStatus: 1), code: "already_exists")

        let again = try createSkillsTask("Private skills again", repositories: [repository])
        let againID = try unwrap(again["id"] as? String)
        try assert(try privateRecord(againID) != nil, "Every task on the repository sees its private skills.")
        let otherTask = try createSkillsTask("Private skills elsewhere", repositories: [other])
        try assert(try section(try unwrap(otherTask["id"] as? String)).count == 0, "A task on another repository does not.")

        try assert(try openPanel("skill-editor-panel", with: waitFor("skill-row-deploy-notes")), "Clicking the private skill opens its editor.")
        try assert(accessibleLabelOrValue(of: try waitFor("skill-editor-location")).contains("private-skills"), "The editor shows the store's SKILL.md.")
        let edited = skillManifest("deploy-notes", "Write short deploy notes", body: "Name each deployed service.")
        try click(waitFor("skill-editor"))
        try keys("ctrl+a")
        try typeLiteral(edited)
        try click(waitFor("skill-editor-save"))
        try waitForAbsence("skill-editor-panel", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "Editing saves the store's SKILL.md.") {
            (try? String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8)) == edited
        }
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "Editing a private skill writes nothing into the worktree.")
        try click(waitFor("skill-actions-deploy-notes"))
        _ = try menuItem("skill-convert-repo-deploy-notes", title: "Convert to Repository Skill")
        try assert(try query("name:Make Available Outside Playhouse…") == nil, "A private skill cannot be linked outside Playhouse.")
        try assert(try query("name:Make Private") == nil, "A private skill is not offered a move into its own store.")
        try attach("A private skill's actions menu offers Convert to Repository Skill")
        try keys("Escape")
        try waitForAbsence("name:Convert to Repository Skill", timeout: .seconds(5))
        try assertCLIError(try runCLI(["skills", "link", "--task", taskID, "--skill", privateID], expectedStatus: 2), code: "invalid_argument")

        // A committed skill of the same name takes precedence in the worktree it appears in.
        try writeSkill(in: worktree.appendingPathComponent(".claude/skills"), "deploy-notes", "A committed copy")
        try click(waitFor("skills-back-button"))
        try openSkillsPage()
        _ = try waitFor("skill-shadowed-deploy-notes", timeout: .seconds(10))
        // Both copies are listed as deploy-notes; rest on the shadowed private one.
        try waitUntil(timeout: .seconds(10), "Resting on the shadowed private skill shows its hint.") {
            guard let shadowedRow = try self.row("skill-row-deploy-notes", containing: "skill-shadowed-deploy-notes") else { return false }
            try self.hover(shadowedRow)
            return (try? self.waitFor("skill-issue-deploy-notes", timeout: .seconds(2))) != nil
        }
        try assert(accessibleLabelOrValue(of: try waitFor("skill-issue-deploy-notes")).contains("takes precedence"), "The hint explains which skill takes precedence.")
        try attach("A private skill shadowed by a committed skill of the same name")
        let shadowed = try unwrap(try privateRecord(), "the shadowed private skill")
        try assert(shadowed["providers"] as? [String] == [], "A shadowed private skill is used by neither provider.")
        try assert(shadowed["shadowedBy"] as? String == "skills-private-repo's committed skills", "The record names what shadows it.")
        try assert(try privateRecord(againID)?["providers"] as? [String] == ["claude", "codex"], "Another worktree without the copy still uses the private skill.")
        try FileManager.default.removeItem(at: worktree.appendingPathComponent(".claude"))
        // Reopen straight away, through the Skills button's recorded position rather than a wait for
        // it to show again: the click lands while the closing page may still be sliding out, and the
        // page must then be a fresh one that reads the catalog again, not the closing page revived
        // with what it read before.
        try click(waitFor("skills-back-button"))
        try click(atScreenX: skillsButtonPoint.0, y: skillsButtonPoint.1)
        _ = try waitFor("skills-page", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "A Skills page reopened right after closing should show the catalog read after the committed copy was removed.") {
            !self.exists("skill-shadowed-deploy-notes") && self.exists("skill-row-deploy-notes")
        }
        try revealSkillHint("deploy-notes")
        _ = try waitFor("skill-private-deploy-notes", timeout: .seconds(5))
        try attach("Reopened Skills page shows the private skill no longer shadowed")

        try clickSkillMenuItem(skill: "deploy-notes", item: "skill-convert-repo-deploy-notes", title: "Convert to Repository Skill")
        let converted = worktree.appendingPathComponent(".agents/skills/deploy-notes/SKILL.md")
        try waitUntil(timeout: .seconds(10), "Converting moves the skill into the worktree's Agent Skills folder.") {
            FileManager.default.fileExists(atPath: converted.path)
        }
        _ = try waitFor("skill-row-deploy-notes", timeout: .seconds(10))
        try revealSkillHint("deploy-notes")
        try waitForAbsence("skill-private-deploy-notes", timeout: .seconds(10))
        try assert(try String(contentsOf: converted, encoding: .utf8) == edited, "The converted skill keeps its edits.")
        try assert(!FileManager.default.fileExists(atPath: folder.path), "Converting removes the skill from the store.")
        try assert(try runGitOutput(worktree, "status", "--porcelain").trimmingCharacters(in: .whitespacesAndNewlines) == "?? .agents/skills/deploy-notes/",
                   "The converted skill is ready to commit.")
        try assert(try section(taskID).first { $0["name"] as? String == "deploy-notes" }?["scope"] as? String == "repo", "The converted skill is a repository skill.")
        try assert(try privateRecord(againID) == nil, "A converted skill is no longer private to the repository's other tasks.")
        try attach("A private skill converted to a repository skill")

        try clickSkillMenuItem(skill: "deploy-notes", item: "skill-make-private-deploy-notes", title: "Make Private")
        try waitUntil(timeout: .seconds(10), "Make Private moves the skill into the store.") {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path)
        }
        try revealSkillHint("deploy-notes")
        try waitUntil(timeout: .seconds(10), "Make Private shows the Private badge again.") { self.exists("skill-private-deploy-notes") }
        try assert(try String(contentsOf: folder.appendingPathComponent("SKILL.md"), encoding: .utf8) == edited, "Make Private moves the skill back into the store.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "Make Private takes the skill out of the worktree.")
        try attach("A repository skill made private again")
        try assertCLIError(try runCLI(["skills", "move", "--task", taskID, "--skill", privateID, "--scope", "private"], expectedStatus: 2), code: "invalid_argument")

        try clickSkillMenuItem(skill: "deploy-notes", item: "skill-delete-deploy-notes", title: "Delete…")
        try clickDialogButton("confirm-delete-skill", title: "Delete")
        try waitForAbsence("skill-row-deploy-notes", timeout: .seconds(10))
        try assert(!FileManager.default.fileExists(atPath: folder.path), "Deleting removes the private skill's store folder.")
        try assert(exists("skill-row-committed"), "Deleting a private skill leaves committed skills alone.")
        try assert(try section().compactMap { $0["name"] as? String } == ["committed"], "Only the committed skill remains.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "Deleting writes nothing into the worktree.")

        // A global skill can be made private to one of the task's repositories.
        try selectSkillsTab("Global")
        _ = try waitFor("skill-row-global-taken", timeout: .seconds(10))
        try clickSkillMenuItem(skill: "global-taken", item: "skill-make-private-global-taken-skills-private-repo", title: "Make Private to skills-private-repo")
        try waitUntil(timeout: .seconds(10), "The skill leaves the Global section.") { !self.isListed("skill-row-global-taken", inSection: "skills-group-global") }
        try assert(FileManager.default.fileExists(atPath: store.appendingPathComponent(".claude/skills/global-taken/SKILL.md").path),
                   "The global skill moves into the repository's store.")
        try assert(!FileManager.default.fileExists(atPath: skillsHome.appendingPathComponent(".agents/skills/global-taken").path), "It leaves the global skills folder.")
        try selectSkillsTab("Repo")
        try waitUntil(timeout: .seconds(10), "It shows under its repository.") { self.isListed("skill-row-global-taken", inSection: "skills-group-repo") }
        try revealSkillHint("global-taken")
        _ = try waitFor("skill-private-global-taken", timeout: .seconds(10))
        try assert(try section().compactMap { $0["name"] as? String }.sorted() == ["committed", "global-taken"], "The repository lists both skills.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "Making a global skill private writes nothing into the worktree.")
        try attach("A global skill made private to a repository")
    }

    // case-contract: test_skills_private_bridge_reaches_claude_and_codex_for_its_repository | A turn on a repository with private skills gets them as native skills, and a task on any other repository gets no extra folder, flag, or skill. Claude Code gets one more --add-dir, a Playhouse-owned wrapper named after the repository whose .claude/skills links to the store, so it lists the private skill and a /skill message reaches it unchanged; the link shows later edits, and a turned-off private skill is left out of the next turn without a skillOverrides entry and hidden from Codex threads. In a task with two repositories whose private skills share a name, each repository's wrapper is passed, and the later one is listed and invoked as /<repository>:<name>. Codex gets the repository's private wrapper among the shared app-server's extra skill roots, with other repositories' private skills disabled for its thread, and a /skill message, plain or namespaced, sends a structured skill input naming the private SKILL.md.
    func test_skills_private_bridge_reaches_claude_and_codex_for_its_repository() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let codexHistoryURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let repository = try makeSkillRepository("skills-private-bridge", skills: [
            ".claude/skills/repo-claude/SKILL.md": skillManifest("repo-claude", "Claude reads this natively"),
        ])
        let second = try makeSkillRepository("skills-private-second", skills: [:])
        let plain = try makeSkillRepository("skills-private-plain", skills: [:])
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-private-bridge")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Private Claude skills", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        func create(_ target: String, _ root: URL, _ name: String, _ description: String) throws -> [String: Any] {
            try unwrap(try runCLI(["skills", "create", "--task", target, "--scope", "private", "--root", root.path, "--name", name, "--description", description])["result"] as? [String: Any])
        }
        let release = try create(taskID, repository, "release-check", "Check a release")
        let shared = try create(taskID, repository, "shared-name", "The first repository's copy")
        func turns() -> [[String: Any]] { claudeTurns(historyURL) }
        func turn(_ text: String) -> [String: Any]? { turns().last { $0["userText"] as? String == text } }
        func directories(_ entry: [String: Any]) -> [String] {
            let arguments = entry["arguments"] as? [String] ?? []
            return arguments.indices.filter { arguments[$0] == "--add-dir" }.map { arguments[$0 + 1] }
        }
        func send(_ text: String, typed: String? = nil) throws {
            // Use closes the Skills page and leaves the composer focused, so typing after Use
            // proves the focus by the text that reaches the provider.
            let composer = try waitFor("message-composer", timeout: .seconds(15))
            if typed == nil { try click(composer) }
            try type(typed ?? text)
            try click(waitFor("send-message-button"))
            try waitUntil(timeout: .seconds(20), "\(text) should reach Claude Code.") { turn(text) != nil }
        }
        func settle(_ id: String) throws {
            try waitUntil(timeout: .seconds(30), "The turn settles.") {
                (try? self.taskRecord(id: id)?["status"] as? String).map { $0 != "In Progress" } == true
            }
        }

        let plainID = try unwrap(try createSkillsTask("Plain Claude skills", repositories: [plain], provider: "claude")["id"] as? String)
        try openTask(named: "Plain Claude skills")
        try send("Hello plain.")
        let plainTurn = try unwrap(turn("Hello plain."))
        try assert(directories(plainTurn) == [], "A repository without private skills adds no folder.")
        try assert(!(plainTurn["arguments"] as? [String] ?? []).contains("--settings"), "A plain task gets no --settings.")
        try assert(!(plainTurn["skills"] as? [String] ?? []).contains("release-check"), "A task on another repository does not see the private skill.")
        try settle(plainID)

        try openTask(named: "Private Claude skills")
        try openSkillsPage()
        try revealSkillHint("release-check")
        _ = try waitFor("skill-private-release-check", timeout: .seconds(10))
        try useSkill("release-check")
        try waitUntil(timeout: .seconds(5), "Use puts /skill-name at the start of the composer: \(composerText())") { self.composerText() == "/release-check " }
        try send("/release-check Run it.", typed: "Run it.")
        let first = try unwrap(turn("/release-check Run it."))
        let added = directories(first)
        try assert(added.count == 1, "One private wrapper should be added: \(first["arguments"] ?? [])")
        let wrapper = URL(fileURLWithPath: try unwrap(added.first))
        try assert(wrapper.lastPathComponent == "skills-private-bridge", "The wrapper is named after the repository.")
        try assert(resolvedPath(wrapper.deletingLastPathComponent().deletingLastPathComponent().path)
                   == resolvedPath(dataDirectory.appendingPathComponent("skill-bridge/claude").path), "The wrapper is Playhouse's own: \(wrapper.path)")
        let links = wrapper.appendingPathComponent(".claude/skills")
        try assert(try FileManager.default.contentsOfDirectory(atPath: links.path).sorted() == ["release-check", "shared-name"], "The wrapper links both private skills.")
        try assert(resolvedPath(links.appendingPathComponent("release-check").path) == resolvedPath(release["folderPath"] as? String ?? ""), "The link points at the store.")
        try assert((first["skills"] as? [String] ?? []).contains("release-check"), "Claude Code lists the private skill natively.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "The worktree is not written to.")
        try attach("Claude turn invoking a private skill from the Skills page")
        try settle(taskID)

        let edited = skillManifest("release-check", "Check a release carefully", body: "Compare the changelog.")
        let editFile = dataDirectory.appendingPathComponent("private-skill-edit.md")
        try edited.write(to: editFile, atomically: true, encoding: .utf8)
        _ = try runCLI(["skills", "update", "--task", taskID, "--skill", try unwrap(release["id"] as? String), "--content-file", editFile.path])
        try assert(try String(contentsOf: links.appendingPathComponent("release-check/SKILL.md"), encoding: .utf8) == edited, "The wrapper shows the edited skill.")
        let enabledBridge = try unwrap(try runCLI(["skills", "bridge", "--task", taskID])["result"] as? [String: Any])
        let oldCodexRelease = URL(fileURLWithPath: try unwrap((enabledBridge["codexLinks"] as? [[String: String]])?.first { $0["name"] == "release-check" }?["link"]))
        try openSkillsPage()
        _ = try waitFor("skill-row-release-check", timeout: .seconds(10))
        try toggleSkill("release-check")
        try waitUntil(timeout: .seconds(10), "release-check turns off.") { self.isSkillOff("release-check") }
        try click(waitFor("skills-back-button"))
        try send("Run it again.")
        let resumed = try unwrap(turn("Run it again."))
        try assert(resumed["resumed"] as? Bool == true, "The second turn resumes the session.")
        let resumedSkills = resumed["skills"] as? [String] ?? []
        try assert(!resumedSkills.contains("release-check"), "A turned-off private skill is left out of the next turn.")
        try assert(resumedSkills.contains("shared-name") && resumedSkills.contains("repo-claude"), "Turning a private skill off leaves other skills alone.")
        try assert(!(resumed["arguments"] as? [String] ?? []).contains("--settings"), "A private skill is turned off without a skillOverrides entry.")
        try assert(try FileManager.default.contentsOfDirectory(atPath: URL(fileURLWithPath: try unwrap(directories(resumed).first)).appendingPathComponent(".claude/skills").path)
                   == ["shared-name"], "The wrapper leaves out the turned-off skill.")
        try settle(taskID)

        let both = try createSkillsTask("Two private repositories", repositories: [repository, second], provider: "claude")
        let bothID = try unwrap(both["id"] as? String)
        let namespaced = try create(bothID, second, "shared-name", "The second repository's copy")
        try openTask(named: "Two private repositories")
        try openSkillsPage()
        try waitUntil(timeout: .seconds(10), "Each repository lists its own shared-name.") { try self.rows("skill-row-shared-name").count == 2 }
        // The later repository's row is the second; resting on it shows its hint.
        try waitUntil(timeout: .seconds(10), "The later repository's private skill's hint shows its namespaced name.") {
            try self.hover(try self.rows("skill-row-shared-name")[1])
            return (try? self.waitFor("skill-namespaced-shared-name", timeout: .seconds(2))) != nil
        }
        let namespacedBadge = try waitFor("skill-namespaced-shared-name")
        try assert(accessibleLabelOrValue(of: namespacedBadge) == "/skills-private-second:shared-name",
                   "The badge shows the namespaced name to type: \(accessibleLabelOrValue(of: namespacedBadge))")
        try assert(namespacedBadge.height < 30, "The namespaced name sits on one line of its own instead of wrapping beside the chips.")
        try attach("Two repositories' private skills with the same name, the later one namespaced")
        let sharedNameMenus = try rows("skill-actions-shared-name")
        try assert(sharedNameMenus.count == 2, "Each repository lists its own shared-name.")
        try click(sharedNameMenus[1])
        try click(waitFor("skill-use-shared-name", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(5), "Use inserts the namespaced name: \(composerText())") { self.composerText() == "/skills-private-second:shared-name " }
        try send("/skills-private-second:shared-name Go.", typed: "Go.")
        let bothTurn = try unwrap(turn("/skills-private-second:shared-name Go."))
        try assert(directories(bothTurn).suffix(2).map { URL(fileURLWithPath: $0).lastPathComponent } == ["skills-private-bridge", "skills-private-second"],
                   "Each repository's private wrapper is passed.")
        try assert((bothTurn["skills"] as? [String] ?? []).contains("skills-private-second:shared-name"), "Claude Code namespaces the later repository's skill.")
        let bridged = try unwrap(try runCLI(["skills", "bridge", "--task", bothID, "--message", "/skills-private-second:shared-name Go."])["result"] as? [String: Any])
        let invocations = try unwrap(bridged["invocations"] as? [[String: String]])
        try assert(invocations.map { $0["name"] } == ["shared-name"], "The namespaced message invokes shared-name.")
        try assert(resolvedPath(invocations.first?["path"] ?? "") == resolvedPath((namespaced["folderPath"] as? String ?? "") + "/SKILL.md"), "It names the second repository's copy.")
        let secondLink = try unwrap((bridged["codexLinks"] as? [[String: String]])?.first { resolvedPath($0["source"] ?? "") == resolvedPath(namespaced["folderPath"] as? String ?? "") })
        let secondWrapper = URL(fileURLWithPath: try unwrap(secondLink["link"])).deletingLastPathComponent()
        try settle(bothID)

        let codexTask = try createSkillsTask("Private Codex skills", repositories: [repository])
        let codexID = try unwrap(codexTask["id"] as? String)
        func codexHistory() -> [String: Any] { codexFixtureHistory(codexHistoryURL) }
        try openTask(named: "Private Codex skills")
        try openSkillsPage()
        try revealSkillHint("shared-name")
        _ = try waitFor("skill-private-shared-name", timeout: .seconds(10))
        try useSkill("shared-name")
        try waitUntil(timeout: .seconds(5), "Use puts /shared-name in the composer: \(composerText())") { self.composerText() == "/shared-name " }
        try type("Complete this task.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The message reaches Codex.") { codexHistory()["userMessage"] as? String == "/shared-name Complete this task." }
        let sent = codexHistory()
        let skillInputs = try unwrap(sent["skillInputs"] as? [[String: String]])
        try assert(skillInputs.map { $0["name"] } == ["shared-name"], "One skill input names shared-name.")
        try assert(resolvedPath(skillInputs.first?["path"] ?? "") == resolvedPath((shared["folderPath"] as? String ?? "") + "/SKILL.md"),
                   "Codex receives a structured skill input naming the private SKILL.md.")
        let codexBridge = try unwrap(try runCLI(["skills", "bridge", "--task", codexID])["result"] as? [String: Any])
        let ownLink = try unwrap((codexBridge["codexLinks"] as? [[String: String]])?.first { $0["name"] == "shared-name" })
        let ownWrapper = URL(fileURLWithPath: try unwrap(ownLink["link"])).deletingLastPathComponent()
        try assert(Set((sent["skillExtraRoots"] as? [String] ?? []).map(resolvedPath)).contains(resolvedPath(ownWrapper.path)),
                   "The app-server gets the repository's private wrapper as an extra root.")
        let config = (((sent["threadStartConfig"] as? [String: Any])?["skills"] as? [String: Any])?["config"] as? [[String: Any]]) ?? []
        let disabled = Set(config.filter { $0["enabled"] as? Bool == false }.compactMap { $0["path"] as? String }.map(resolvedPath))
        try assert(disabled.contains(resolvedPath(secondWrapper.appendingPathComponent("shared-name/SKILL.md").path)), "Another repository's private skill is hidden from this thread.")
        try assert(disabled.contains(resolvedPath(oldCodexRelease.appendingPathComponent("SKILL.md").path)), "A turned-off private skill is hidden from the Codex thread.")
        try assert(!((codexBridge["codexLinks"] as? [[String: String]]) ?? []).contains { $0["name"] == "release-check" }, "A turned-off private skill is left out of the Codex wrapper.")
        try assert(!disabled.contains { $0.hasPrefix(resolvedPath(ownWrapper.path) + "/") }, "The thread's own private skills stay on.")
        try assert(!FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("config.toml").path), "Codex's config.toml is not written.")
        try attach("Codex turn invoking a private skill from the Skills page")
        try answerFixtureQuestionIfAsked()
        let plainBridge = try unwrap(try runCLI(["skills", "bridge", "--task", plainID, "--message", "/shared-name Go."])["result"] as? [String: Any])
        try assert((plainBridge["claudeAddDirectories"] as? [String])?.count == 0, "A repository without private skills adds no folder.")
        try assert((plainBridge["codexLinks"] as? [Any])?.count == 0, "A repository without private skills gets no Codex links.")
        try assert((plainBridge["invocations"] as? [Any])?.count == 0, "Another repository's private skill cannot be invoked.")
    }
}

extension LinuxUIFixture {
    static let cases27: [String: LinuxUICase] = [
        "test_skills_enable_state_and_outside_links_persist": { try $0.test_skills_enable_state_and_outside_links_persist() },
        "test_skills_select_many_and_delete_together": { try $0.test_skills_select_many_and_delete_together() },
        "test_skills_fix_with_agent_starts_task_for_repo_and_global_skills": { try $0.test_skills_fix_with_agent_starts_task_for_repo_and_global_skills() },
        "test_skills_bridge_claude_launch_sees_agents_skills": { try $0.test_skills_bridge_claude_launch_sees_agents_skills() },
        "test_skills_bridge_codex_thread_sees_claude_skills": { try $0.test_skills_bridge_codex_thread_sees_claude_skills() },
        "test_skills_private_create_list_convert_and_delete": { try $0.test_skills_private_create_list_convert_and_delete() },
        "test_skills_private_bridge_reaches_claude_and_codex_for_its_repository": { try $0.test_skills_private_bridge_reaches_claude_and_codex_for_its_repository() },
    ]
}
