import Foundation

// Linux ports of the Skills catalog cases in PlayhouseUITests/PlayhouseUITests+Cases26.swift.
extension LinuxUIFixture {
    // case-contract: test_skills_catalog_lists_repo_global_and_builtin_skills | The Skills page opens from the Skills button beside the terminal button at the bottom of the task sidebar (the composer has no Skills button there; with the sidebar collapsed, its rail keeps that one Skills button and it opens the page) as a modal card centered over the task, a narrow column 403 points wide and nearly as tall as the window, over a dimmed backdrop, and its close button returns to the conversation. Opened from the composer's Skills button in a standalone chat, which has no task sidebar, its backdrop covers the board beside the main sidebar, from the chat's leading edge to the window's, rather than only the chat, leaving the main sidebar uncovered, the card centers in that board, and closing it keeps the chat open. It lists, in one sectioned list whose Repo, Global and Built-in anchors scroll it to their sections, the task's repository skills per repository (from each worktree's .agents/skills and .claude/skills, keyed by the source repository), the user's global skills (~/.agents/skills, Claude's skills folder, and Codex's legacy skills folder), and built-in skills (Codex's bundled .system skills, claude.ai-synced skills, and Claude Code's built-ins read from a provider session), whose section starts collapsed until its header or anchor expands it. The header shows the Skills | Rules | MCP tabs after the page's icon. Every control on the page shows the pointing hand while the pointer rests on it, the ones AppKit draws included: the close button, the Skills | Rules | MCP tabs, the bordered New Skill button, the anchors, a section's header and a skill row that opens on click, which the rendered page marks with its pointer, while the page's title keeps the arrow. Each section's header has an info icon whose hover hint (not a tooltip) opens below it and explains the section. Each skill row shows only its name led by one icon for the agents that can use it (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), on the name's line left of the name and without hovering, and its other details show in a hint left of the row while the pointer rests on it, which carries no provider icon: each user skill's row shows it usable by both Claude and Codex and its hint shows its description; a skill linked into both layouts is one Linked entry, two different skills with the same name in one repository are flagged right of the name as a conflict, a SKILL.md without valid frontmatter is flagged invalid and usable by neither provider, a repository without skills shows an empty state, and built-ins name only the provider they ship with. Reading a skill returns its SKILL.md, and an unknown skill is not_found.
    func test_skills_catalog_lists_repo_global_and_builtin_skills() throws {
        let repository = try makeSkillRepository("skills-catalog-repo", skills: [
            ".agents/skills/repo-agents/SKILL.md": skillManifest("repo-agents", "Agents layout repository skill"),
            ".claude/skills/repo-claude/SKILL.md": skillManifest("repo-claude", "Claude layout repository skill"),
            ".agents/skills/repo-shared/SKILL.md": skillManifest("repo-shared", "Shared into both layouts by a link"),
            ".agents/skills/repo-dup/SKILL.md": skillManifest("repo-dup", "The agents copy"),
            ".claude/skills/repo-dup/SKILL.md": skillManifest("repo-dup", "A different Claude copy"),
            ".agents/skills/repo-broken/SKILL.md": "This skill has no frontmatter.\n",
        ], links: [".claude/skills/repo-shared": "../../.agents/skills/repo-shared"])
        let empty = try makeSkillRepository("skills-empty-repo", skills: [:])
        try writeSkill(in: skillsHome.appendingPathComponent(".agents/skills"), "global-agents", "Global agents skill")
        try writeSkill(in: skillsHome.appendingPathComponent(".claude/skills"), "global-claude", "Global Claude skill")
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills"), "codex-legacy", "Codex legacy user skill")
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "codex-system-skill", "Bundled with Codex")
        try writeSkill(in: skillsHome.appendingPathComponent(".claude/skills/synced/bucket-one"), "synced-skill", "Synced from claude.ai")
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-skills-catalog")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Skills catalog", repositories: [repository, empty])
        let taskID = try unwrap(task["id"] as? String)
        try openTask(named: "Skills catalog")
        _ = try waitFor("composer-attach-button", timeout: .seconds(15))
        let composer = try waitFor("message-composer")
        let skillsButton = try waitFor("open-skills-button", timeout: .seconds(15))
        let terminalButton = try waitFor("toggle-terminal-button")
        try assert(try queryAll("open-skills-button").count == 1, "With a task sidebar, the composer has no Skills button of its own.")
        try assert(abs(skillsButton.midY - terminalButton.midY) <= 2, "The Skills button shares the sidebar's bottom row with the terminal button.")
        try assert(skillsButton.right < terminalButton.left + 1, "The Skills button sits just before the terminal button.")
        try assert(terminalButton.left - skillsButton.right < 12, "The two buttons sit side by side.")
        try assert(skillsButton.top > composer.top - 100, "The Skills button sits at the sidebar's bottom.")
        try attach("The Skills button beside the terminal button", elementID: "sidebar-command-row")
        try openSkillsPage()
        let window = try windowBounds()
        let windowMidX = Double(window[0]) + Double(window[2]) / 2
        try waitUntil(timeout: .seconds(5), "The Skills page settles as a narrow modal card, centered over the task: page \(String(describing: try? self.query("skills-page")?.bounds)), window \(window), composer \(composer.bounds)") {
            guard let page = try self.query("skills-page") else { return false }
            // The card is a narrow 403pt column, well inside the composer's width; the composer sits
            // right of the Changes panel, so the card centers on the window, not on it.
            return abs(page.width - 403) < 2 && page.width < composer.width - 100 && abs(Double(page.left) + Double(page.width) / 2 - windowMidX) < 2
                && page.top > window[1] && page.bottom < window[1] + window[3] - 20
        }
        try assert(Double(try waitFor("skills-page").height) > min(760, Double(window[3]) * 0.7), "The modal is nearly as tall as the window.")
        try assertSkillsModalLayout(search: "skills-search", newButton: "new-skill-button", anchors: "skills-tab-picker")

        _ = try waitFor("skills-repo-section-skills-catalog-repo", timeout: .seconds(10))
        // Every control shows the pointing hand, a row's press area included; the title keeps the
        // arrow, read between controls so a probe that always read the hand could not pass.
        for (id, name) in [("skills-back-button", "The close button"), ("skills-kind-picker", "The Skills | Rules | MCP tabs"), ("new-skill-button", "The bordered New Skill button"),
                           ("skills-anchor-repo", "The Repo anchor"), ("skills-collapse-repo", "The Repo section's header"), ("skill-text-repo-agents", "A skill row that opens on click")] {
            try hover(waitFor(id))
            try waitUntil(timeout: .seconds(3), "\(name) should show the pointing hand: \((try? systemCursorName()) ?? "")") { try self.systemCursorName() == "pointer" }
            // A cursor the hosting view overrides shows the hand only briefly, so it is read again.
            Thread.sleep(forTimeInterval: 1.5)
            try assert(try systemCursorName() == "pointer", "\(name) should keep the pointing hand while the pointer rests on it: \(try systemCursorName())")
            try hover(waitFor("skills-title"))
            try waitUntil(timeout: .seconds(3), "The pointer should reach the title and leave the pointing hand behind after \(name): \((try? systemCursorName()) ?? "")") {
                let cursor = try self.systemCursorName()
                return !cursor.isEmpty && cursor != "pointer"
            }
        }
        try restPointerOffList(hints: "skill-hint-")
        try attach("The narrow 403-point Skills modal", elementID: "skills-page")
        try assert(exists("skills-repo-section-skills-empty-repo"), "The empty repository has its section.")
        try assert(exists("skills-empty-skills-empty-repo"), "A repository without skills shows an empty state.")
        for name in ["repo-agents", "repo-claude", "repo-shared"] {
            _ = try waitFor("skill-row-\(name)", timeout: .seconds(5))
            try assert(isListed("skill-row-\(name)", inSection: "skills-group-repo"), "\(name) is under Repo.")
        }
        try assert(!exists("skill-description-repo-agents"), "A row shows only its name until the pointer rests on it.")
        let agentsBadge = try unwrap(try skillBadge26S("repo-agents", "both"), "A skill both agents can use shows one green icon on its row without the hint.")
        try assert(agentsBadge.label == "Claude, Codex and OpenCode", "The icon names every agent: \(agentsBadge.label)")
        try assert(try skillBadge26S("repo-agents", "claude") == nil && skillBadge26S("repo-agents", "codex") == nil, "No separate Claude or Codex label.")
        let agentsIcon = try waitFor("skill-provider-repo-agents-both"), agentsName = try waitFor("skill-name-repo-agents")
        try assert(agentsIcon.right < agentsName.left, "The icon leads the name.")
        try assert(abs(agentsIcon.midY - agentsName.midY) < 4, "The icon shares the name's line.")
        try assert(agentsIcon.width < 16, "The provider icon is small: \(agentsIcon.bounds)")
        try assert(try waitFor("skills-collapse-builtin").value == "Collapsed", "Built-in starts collapsed.")
        try assert(!exists("skill-row-codex-system-skill"), "A collapsed section hides its skills.")
        try assert(try waitFor("skills-collapse-repo").value == "Expanded", "Repo starts expanded.")
        try restPointerOffList(hints: "skill-hint-")
        try attach("Skills modal lists every section in one compact list")
        // Each section's info icon explains it in a hover hint below the icon, not a tooltip.
        try assert(!exists("skills-intro-repo-hint"), "The Repo intro stays hidden until the pointer rests on its icon.")
        let introHint = try revealHint("skills-intro-repo-hint", row: "skills-intro-repo")
        try assert(accessibleLabelOrValue(of: introHint).hasPrefix("Skills in the task's repositories"), "The hint explains the Repo section: \(accessibleLabelOrValue(of: introHint))")
        try assert(introHint.top > (try waitFor("skills-intro-repo")).bottom - 1, "The hint opens below the icon.")
        try attach("Resting on Repo's info icon shows its intro")
        try attachRegionScreenshot([try waitFor("skills-collapse-repo"), try waitFor("skills-intro-repo"), introHint], named: "The Repo header's info icon and its intro hint")
        try hover(waitFor("skills-title"))
        try waitForAbsence("skills-intro-repo-hint", timeout: .seconds(3))
        for name in ["repo-agents", "repo-claude", "repo-shared"] {
            try revealSkillHint(name)
            try waitUntil(timeout: .seconds(3), "One hint at a time: resting on \(name) closes the last row's hint.") { try self.queryAll("skill-hint-*").count == 1 }
            try assert(try skillBadge26S(name, "both") != nil, "\(name) should be usable by Claude and Codex.")
            try assert(try queryInside("skill-hint-\(name)", id: "skill-provider-*").isEmpty, "\(name)'s agents show on its row, not in its hint.")
            if name == "repo-shared" {
                try assert(exists("skill-linked-repo-shared"), "A skill linked into both layouts is one Linked entry.")
            }
        }
        try assert(!exists("skill-hint-repo-agents") && !exists("skill-hint-repo-claude"), "Earlier rows' hints closed when the pointer moved on.")
        try assert(try waitFor("skill-hint-repo-shared").right < (try waitFor("skill-row-repo-shared")).midX, "The hint shows left of the row.")
        try attach("Moving to another row swaps the hint")
        try revealSkillHint("repo-agents")
        try assert(accessibleLabelOrValue(of: try query("skill-description-repo-agents")) == "Agents layout repository skill", "The hint shows the description.")
        try assert(!exists("skill-linked-repo-agents"), "An unlinked skill shows no Linked entry.")
        try attach("Resting on a skill shows its details in a hint")
        try revealSkillHint("repo-agents")
        try attach("The repo-agents skill's hint", elementID: "skill-hint-repo-agents")
        try hover(waitFor("skills-title"))
        try waitForAbsence("skill-hint-repo-agents", timeout: .seconds(3))
        try assert(try queryAll("skill-row-repo-shared").count == 1, "A skill in both layouts is listed once.")
        try assert(exists("skill-conflict-repo-dup"), "Two different skills with one name are a conflict.")
        try assert(try waitFor("skill-provider-repo-dup-both").right < (try waitFor("skill-name-repo-dup")).left, "The provider icon leads a conflicting skill's name.")
        try assert(try waitFor("skill-conflict-repo-dup").left > (try waitFor("skill-name-repo-dup")).right, "Its warning stays right of the name.")
        try assert(exists("skill-invalid-repo-broken"), "A SKILL.md without frontmatter is invalid.")
        // A broken skill's row carries the most controls: its icon, warning, Fix and menu.
        try assertRowFitsSkillsModal("skill-row-repo-dup", name: "skill-name-repo-dup")
        try assertRowFitsSkillsModal("skill-row-repo-broken", name: "skill-name-repo-broken")
        try revealSkillHint("repo-broken")
        try assert(exists("skill-location-repo-broken"), "The broken skill's hint shows its location.")
        try assert(try queryInside("skill-row-repo-broken", id: "skill-provider-*").isEmpty,
                   "An invalid skill is usable by neither provider, so it shows no provider icon.")
        try typeIntoField("skills-search", text: "layout repository")
        try waitForAbsence("skill-row-repo-shared", timeout: .seconds(5))
        try assert(exists("skill-row-repo-agents") && exists("skill-row-repo-claude"), "Search keeps skills whose description matches.")
        try keys("ctrl+a")
        try type("no-skill-matches-this")
        try waitUntil(timeout: .seconds(5), "A search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("skills-empty-skills-catalog-repo")) == "No matching skills."
        }
        try attach("Skills search with no matching skill")
        try keys("ctrl+a")
        try keys("BackSpace")
        _ = try waitFor("skill-row-repo-shared", timeout: .seconds(5))

        // Global sits near the list's end, so its anchor scrolls it as far up as the list goes.
        // With Built-in collapsed the whole list fits a full-height window, leaving nothing to
        // scroll, so shorten the window (and the modal with it) until the list overflows.
        let fullListHeight = try waitFor("skills-list").height
        try shortenWindowToMinimumHeight26S()
        try waitUntil(timeout: .seconds(5), "Shortening the window should shorten the skills list from \(fullListHeight).") {
            (try self.query("skills-list")?.height ?? .max) < fullListHeight - 120
        }
        // Throws unless the shortened list settles, as macOS asserts.
        _ = try waitForStableFrame("skills-group-global")
        try jumpToSection("Global", picker: "skills-tab-picker")
        try assert(exists("skill-row-repo-agents"), "Jumping keeps the other sections in the list.")
        for name in ["global-agents", "global-claude", "codex-legacy"] {
            _ = try waitFor("skill-row-\(name)", timeout: .seconds(5))
            try assert(isListed("skill-row-\(name)", inSection: "skills-group-global"), "\(name) is under Global.")
            try revealSkillHint(name)
            if name == "codex-legacy" {
                // OpenCode reads the home folder's .agents and .claude skills itself, not Codex's own folder.
                try assert(try skillBadge26S("codex-legacy", "claude-codex")?.label == "Claude and Codex", "A Codex-folder skill isn't OpenCode's.")
                try revealSkillHint(name)
                try assert(accessibleLabelOrValue(of: try query("skill-location-codex-legacy")).contains("Not on OpenCode: it doesn't read Codex's skill folder"),
                           "The hint says why OpenCode doesn't use it.")
                try attach("A Codex-folder skill is Claude's and Codex's only", elementID: "skill-hint-codex-legacy")
            } else {
                try assert(try skillBadge26S(name, "both") != nil, "OpenCode reads \(name) itself, so every agent uses it.")
            }
        }
        try assert(!isListed("skill-row-synced-skill", inSection: "skills-group-global"), "claude.ai's synced skills are built-in, not global.")
        try attach("The Global anchor scrolls to the Global section")

        // With Built-in collapsed the list is short, so its header still sits well below the top.
        try jumpToSection("Built-in", picker: "skills-tab-picker")
        _ = try waitFor("skill-row-codex-system-skill", timeout: .seconds(5))
        try assert(try waitFor("skills-collapse-builtin").value == "Expanded", "The Built-in anchor expands the collapsed section.")
        try assert(isListed("skill-row-codex-system-skill", inSection: "skills-group-builtin"), "The Codex system skill is built-in.")
        try assert(isListed("skill-row-global-agents", inSection: "skills-group-global"), "Jumping keeps the Global section in the list.")
        try assert(try queryAll("skill-hint-*").count <= 1, "Scrolling to a section never leaves stacked hints behind.")
        try revealSkillHint("codex-system-skill")
        try assert(try skillBadge26S("codex-system-skill", "codex")?.label == "Codex only", "A Codex-only skill shows the Codex logo.")
        try assert(try skillBadge26S("codex-system-skill", "both") == nil, "A built-in names only the provider it ships with.")
        try revealSkillHint("synced-skill")
        try assert(try skillBadge26S("synced-skill", "claude")?.label == "Claude only", "A Claude-only skill shows the Claude logo.")
        _ = try waitFor("skill-row-simplify", timeout: .seconds(20))
        try selectSkillsTab("Built-in")
        try revealSkillHint("simplify")
        try assert(try skillBadge26S("simplify", "claude") != nil, "Claude Code's built-ins are Claude's.")
        try attach("The Built-in section")
        try click(waitFor("skills-collapse-builtin"))
        try waitUntil(timeout: .seconds(5), "Built-in's header collapses it again.") {
            try self.query("skill-row-simplify") == nil && self.query("skills-collapse-builtin")?.value == "Collapsed"
        }
        try click(waitFor("skills-collapse-builtin"))
        _ = try waitFor("skill-row-simplify", timeout: .seconds(5))
        // Collapsing shrank the list back to its top, so jump down to the expanded Built-in again,
        // which makes the list long enough for the Repo anchor to scroll back up.
        try jumpToSection("Built-in", picker: "skills-tab-picker")
        try jumpToSection("Repo", picker: "skills-tab-picker")

        let catalog = try skillCatalog(taskID: taskID, includeBundled: true)
        let sections = try unwrap(catalog["repositories"] as? [[String: Any]])
        try assert(sections.map { $0["name"] as? String } == ["skills-catalog-repo", "skills-empty-repo"], "Each repository has its section.")
        try assert(sections[0]["repositoryPath"] as? String == repository.path, "Repository skills are keyed by the source repository.")
        try assert(realPath(URL(fileURLWithPath: sections[0]["rootPath"] as? String ?? "")) != realPath(repository), "Skills are read from the task worktree.")
        let repoSkills = skillsByName(sections[0]["skills"])
        try assert(repoSkills["repo-dup"]?["conflict"] as? Bool == true, "repo-dup is a conflict.")
        try assert(repoSkills["repo-shared"]?["availableOutsidePlayhouse"] as? Bool == true, "repo-shared is linked.")
        try assert(repoSkills["repo-broken"]?["providers"] as? [String] == [], "repo-broken reaches no provider.")
        try assert(skillsByName(catalog["builtin"])["simplify"]?["providers"] as? [String] == ["claude"], "simplify is Claude's.")
        let detail = try cli(["skills", "get", "--task", taskID, "--skill", "repo:\(repository.path)#repo-agents"])
        try assert(detail["content"] as? String == skillManifest("repo-agents", "Agents layout repository skill"), "Reading a skill returns its SKILL.md.")
        try assertCLIError(try runCLI(["skills", "get", "--task", taskID, "--skill", "global:no-such-skill"], expectedStatus: 3), code: "not_found")

        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        _ = try waitFor("message-composer", timeout: .seconds(5))

        // With the task sidebar collapsed, its rail keeps the Skills button.
        try click(waitFor("hide-task-sidebar-button"))
        _ = try waitFor("task-sidebar-collapsed", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The collapsed rail keeps the Skills button.") {
            !(try self.queryInside("task-sidebar-collapsed", id: "open-skills-button")).isEmpty
        }
        try assert(try queryAll("open-skills-button").count == 1, "The rail's Skills button is the only one.")
        try attach("The Skills button on the collapsed sidebar rail", elementID: "task-sidebar-collapsed")
        try openSkillsPage()
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try click(waitFor("show-task-sidebar-button"))
        _ = try waitFor("hide-task-sidebar-button", timeout: .seconds(5))

        // From the standalone chat sidebar, the backdrop covers the board beside the main sidebar,
        // not just the chat, and the card centers in it.
        try backToBoardIfNeeded()
        try click(waitFor("chat-sidebar-button", timeout: .seconds(10)))
        _ = try waitFor("chat-sidebar", timeout: .seconds(10))
        _ = try waitFor("chat-sidebar-resize-handle", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "A standalone chat has no task sidebar, so its composer keeps the Skills button.") {
            !(try self.queryInside("chat-sidebar", id: "open-skills-button")).isEmpty
        }
        // Opening the chat can grow the window to fit the sidebar beside the board; let it settle.
        var chatWindow = try windowBounds()
        try waitUntil(timeout: .seconds(10), "The window should settle after the chat opens.") {
            Thread.sleep(forTimeInterval: 0.3)
            let settled = try self.windowBounds()
            defer { chatWindow = settled }
            return settled == chatWindow
        }
        let screen = try screenSize26S()
        let sidebar = try waitFor("chat-sidebar")
        // GTK reports the chat's container wider than the chat; its right border is the resize
        // handle's first pixel, as the Cases09 chat cases measure its width.
        _ = try waitForStableFrame("chat-sidebar-resize-handle")
        let sidebarRight = try waitFor("chat-sidebar-resize-handle").left + 1
        let windowRight = chatWindow[0] + chatWindow[2]
        let stripe = [sidebarRight + 20, chatWindow[1] + chatWindow[3] * 3 / 10,
                      min(windowRight, screen.width) - sidebarRight - 40, chatWindow[3] / 2]
        try assert(stripe[2] > 40, "Part of the board should be visible beside the chat sidebar: \(stripe), sidebar \(sidebar.bounds), window \(chatWindow)")
        try assert(stripe[0] > sidebarRight, "The sampled board lies right of the chat sidebar.")
        let before = dataDirectory.appendingPathComponent("board-stripe-before.png")
        let after = dataDirectory.appendingPathComponent("board-stripe-after.png")
        try captureRegion26S(stripe, to: before)
        // The chat opens beside the main sidebar, so the page covers the board from the chat's leading edge, never the sidebar.
        let chatLeadingEdge = sidebar.left
        let boardWidth = windowRight - chatLeadingEdge
        let boardMidX = Double(chatLeadingEdge) + Double(boardWidth) / 2
        try assert(chatLeadingEdge >= (try waitFor("name:Kanban sidebar")).right, "The chat opens beside the main sidebar.")
        try openSkillsPage()
        try waitUntil(timeout: .seconds(5), "The chat's Skills modal centers in the board beside the main sidebar, not only the chat sidebar: page=\(String(describing: try? query("skills-page")?.bounds)), board=\(chatLeadingEdge)+\(boardWidth).") {
            guard let page = try self.query("skills-page") else { return false }
            return abs(page.width - min(403, boardWidth - 48)) < 2 && abs(Double(page.left) + Double(page.width) / 2 - boardMidX) < 2
        }
        try assert(exists("name:Kanban sidebar"), "The page leaves the main sidebar uncovered.")
        try waitForAbsence("chat-sidebar-resize-handle", timeout: .seconds(5))
        try captureRegion26S(stripe, to: after)
        let changed = try changedPixelCount26S(before, after, step: 4, threshold: 0.08)
        try assert(changed > 20, "The backdrop dims the board beside the sidebar, not only the sidebar: \(changed)")
        try attach("Skills modal opened from the standalone chat centers in the board beside the sidebar")
        // Esc is the Close button's shortcut.
        try keys("Escape")
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try assert(exists("chat-sidebar"), "Closing the page keeps the chat sidebar open.")
        _ = try waitFor("chat-sidebar-resize-handle", timeout: .seconds(5))
    }

    // case-contract: test_skills_create_update_move_and_delete_on_disk | Creating a skill writes SKILL.md with name and description frontmatter into the open Agent Skills layout, ~/.agents/skills for a global skill or the chosen task worktree's .agents/skills for a repository skill; invalid names, a missing description, a duplicate name, and the built-in scope are rejected with nothing written. Editing saves the new SKILL.md exactly as written, keeping frontmatter Playhouse does not parse, and rejects a renamed or description-less frontmatter while keeping the file. Clicking a skill row opens the editor modal straight on its whole SKILL.md, frontmatter included, with no structured header form, and its Preview tab shows that Markdown rendered with the frontmatter as a table; saving there with Command-S (Ctrl+S on Linux), which the Save button's hover hint names, writes the edited file, a description-less edit is rejected in the editor while keeping the file, and after the editor closes the page still answers clicks. A structured CLI edit rewrites the header (reading a YAML list as one field), removes an emptied field, keeps frontmatter Playhouse does not edit, and rejects an unknown field or an empty description while keeping the file. Clicking a built-in skill with a folder opens it read-only, without Save. New Skill asks only for a name, a description, and instructions it can preview, and a header field given to the CLI's create is written into the new SKILL.md. Moving a skill between a repository and the global gallery moves its folder and rejects a move onto an existing name. Deleting removes the folder from disk, built-in skills are read-only, and every change is visible to a fresh CLI process and on the Skills page.
    func test_skills_create_update_move_and_delete_on_disk() throws {
        let repository = try makeSkillRepository("skills-manage-repo", skills: [:])
        // The Skills page reads Claude Code's built-ins from a provider session.
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-skills-manage")
        try writeSkill(in: skillsCodexHome.appendingPathComponent("skills/.system"), "codex-system-skill", "Bundled with Codex")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Skills manage", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        let globalFolder = skillsHome.appendingPathComponent(".agents/skills")
        try openTask(named: "Skills manage")
        try openSkillsPage()

        try assert(try openPanel("new-skill-panel", with: waitFor("new-skill-button")), "New Skill should open its sheet.")
        _ = try waitFor("new-skill-name", timeout: .seconds(5))
        try assert(try waitFor("new-skill-panel").width <= (try waitFor("skills-page")).width + 1, "The New Skill panel fits the narrow modal.")
        try typeIntoField("new-skill-name", text: "Release Notes")
        try typeIntoField("new-skill-description", text: "Draft release notes")
        try click(waitFor("new-skill-create"))
        _ = try waitFor("new-skill-error", timeout: .seconds(5))
        try assert(!FileManager.default.fileExists(atPath: globalFolder.path), "A rejected skill writes nothing.")
        try attach("New Skill sheet rejects an invalid name")
        try click(waitFor("new-skill-name"))
        try keys("ctrl+a")
        try type("release-notes")
        try click(waitFor("new-skill-body"))
        try typeLines("Summarize merged changes.")
        try click(waitFor("new-skill-create"))
        try waitForAbsence("new-skill-name", timeout: .seconds(10))
        _ = try waitFor("skill-row-release-notes", timeout: .seconds(10))
        try assert(isListed("skill-row-release-notes", inSection: "skills-group-global"), "The new skill shows in the Global section.")
        try waitUntil(timeout: .seconds(5), "Creating a global skill leaves its Global section in view.") { try self.isInView26S(section: "skills-group-global", in: "skills-list") }
        let manifest = globalFolder.appendingPathComponent("release-notes/SKILL.md")
        let created = "---\nname: release-notes\ndescription: \"Draft release notes\"\n---\n\nSummarize merged changes.\n"
        try assert(try String(contentsOf: manifest, encoding: .utf8) == created, "Creating writes the frontmatter and instructions: \(try String(contentsOf: manifest, encoding: .utf8))")
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "global", "--name", "release-notes", "--description", "Again"], expectedStatus: 1), code: "already_exists")
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "global", "--name", "release-notes"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["skills", "create", "--task", taskID, "--scope", "builtin", "--name", "other", "--description", "Built-in"], expectedStatus: 2), code: "invalid_argument")

        try assert(try openPanel("skill-editor-panel", with: waitFor("skill-row-release-notes")), "Clicking a skill opens its editor modal.")
        try assert(accessibleLabelOrValue(of: try query("skill-editor-name")) == "release-notes", "The editor is titled with the skill's name.")
        try waitUntil(timeout: .seconds(5), "The editor opens the whole SKILL.md, frontmatter included: \(String(describing: textOf("skill-editor")))") { self.textOf("skill-editor") == created }
        for structured in ["skill-editor-description", "skill-editor-field-license", "skill-editor-field-compatibility", "skill-editor-field-allowed-tools"] {
            try assert(!exists(structured), "The editor has no structured header field \(structured).")
        }
        try attach("The skill editor opens SKILL.md for editing")
        try selectSkillsTab("Preview", picker: "skill-editor-tab-picker")
        _ = try waitFor("skill-editor-preview", timeout: .seconds(5))
        try assert(!exists("skill-editor"), "The Preview tab replaces the text editor.")
        try assert(try previewShows26S("skill-editor-preview-frontmatter", "release-notes"), "The preview shows the frontmatter as a table of its entries.")
        try assert(try previewShows26S("skill-editor-preview", "Summarize merged changes."), "The preview renders the instructions.")
        try assert(!(try previewShows26S("skill-editor-preview", "---")), "The preview does not show the raw frontmatter fences.")
        try attach("The skill editor's Preview tab renders the Markdown")
        try selectSkillsTab("Edit", picker: "skill-editor-tab-picker")
        try click(waitFor("skill-editor", timeout: .seconds(5)))
        try keys("ctrl+a")
        try typeLines("---\nname: release-notes\n---\n\nNo description.\n")
        try click(waitFor("skill-editor-save"))
        _ = try waitFor("skill-editor-error", timeout: .seconds(5))
        try attach("The skill editor rejects a SKILL.md without a description")
        try assert(try String(contentsOf: manifest, encoding: .utf8) == created, "A rejected edit keeps the file.")

        // Cancel discards the edit, and the page still answers clicks once the editor is gone.
        try click(waitFor("skill-editor-cancel"))
        try waitForAbsence("skill-editor-panel", timeout: .seconds(5))
        try assert(try String(contentsOf: manifest, encoding: .utf8) == created, "Cancel discards the edit.")
        try assert(try openPanel("skill-editor-panel", with: waitFor("skill-row-release-notes")), "A click on the skill row opens the editor again after it was closed.")
        try waitUntil(timeout: .seconds(5), "The reopened editor shows the file, not the discarded edit.") { self.textOf("skill-editor") == created }
        let edited = "---\nname: release-notes\ndescription: Draft concise release notes\nmetadata:\n  owner: docs\n---\n\n# Release notes\n\n- Group changes by area.\n"
        try click(waitFor("skill-editor"))
        try keys("ctrl+a")
        try typeLines(edited)
        try waitUntil(timeout: .seconds(5), "The editor holds the typed text: \(String(describing: textOf("skill-editor")))") { self.textOf("skill-editor") == edited }
        try selectSkillsTab("Preview", picker: "skill-editor-tab-picker")
        // GTK draws the rendered Markdown's blocks as lines of one prose label, where macOS reads
        // the heading as its own text: the heading line shows rendered, without its `#`.
        try waitUntil(timeout: .seconds(5), "The preview renders a heading.") { try self.previewLines26S("skill-editor-preview").contains("Release notes") }
        try assert(try previewLines26S("skill-editor-preview").contains { $0.hasSuffix("Group changes by area.") }, "The preview renders a list item: \(try previewLines26S("skill-editor-preview"))")
        try assert(!(try previewLines26S("skill-editor-preview")).contains("- Group changes by area."), "The list item is rendered, not shown as raw Markdown.")
        try attach("Previewing an edited skill before saving")
        // Save's shortcut, Command-S on macOS, is Ctrl+S here, and its hover hint names it so.
        try assert(try waitFor("skill-editor-save").help == "Save SKILL.md (Ctrl+S)", "Save names its shortcut: \(String(describing: try waitFor("skill-editor-save").help))")
        try keys("ctrl+s")
        try waitForAbsence("skill-editor-panel", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The hint shows the saved description.") {
            try self.revealSkillHint("release-notes")
            return self.accessibleLabelOrValue(of: try self.query("skill-description-release-notes")) == "Draft concise release notes"
        }
        try assert(try String(contentsOf: manifest, encoding: .utf8) == edited, "Saving writes the file exactly as edited, keeping frontmatter Playhouse does not parse.")
        let renamed = dataDirectory.appendingPathComponent("skill-edit-renamed.md")
        try skillManifest("other-name", "Renamed").write(to: renamed, atomically: true, encoding: .utf8)
        try assertCLIError(try runCLI(["skills", "update", "--task", taskID, "--skill", "global:release-notes", "--content-file", renamed.path], expectedStatus: 2), code: "invalid_argument")
        try assert(try String(contentsOf: manifest, encoding: .utf8) == edited, "A rejected edit keeps the file.")

        // The CLI's structured edit still reads and rewrites the header fields.
        try "---\nname: release-notes\ndescription: Draft concise release notes\nallowed-tools:\n  - Read\n  - Bash\nmetadata:\n  owner: docs\n---\n\nGroup changes by area.\n"
            .write(to: manifest, atomically: true, encoding: .utf8)
        let parsed = try cli(["skills", "get", "--task", taskID, "--skill", "global:release-notes"])
        try assert((parsed["manifest"] as? [String: Any])?["fields"] as? [String: String] == ["allowed-tools": "Read, Bash"], "A YAML list reads as one field.")
        _ = try cli(["skills", "update", "--task", taskID, "--skill", "global:release-notes", "--description", "Draft release notes by area",
                     "--field", "license=MIT", "--field", "allowed-tools=", "--body", "List each change under its area."])
        try assert(try String(contentsOf: manifest, encoding: .utf8)
                   == "---\nname: release-notes\ndescription: \"Draft release notes by area\"\nlicense: \"MIT\"\nmetadata:\n  owner: docs\n---\n\nList each change under its area.\n",
                   "A structured edit rewrites the header, removes an emptied field, and keeps unknown keys.")
        try assertCLIError(try runCLI(["skills", "update", "--task", taskID, "--skill", "global:release-notes", "--field", "model=opus"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["skills", "update", "--task", taskID, "--skill", "global:release-notes", "--description", "  "], expectedStatus: 2), code: "invalid_argument")
        try assert(try String(contentsOf: manifest, encoding: .utf8).contains("List each change under its area."), "A rejected structured edit keeps the file.")
        _ = try cli(["skills", "create", "--task", taskID, "--scope", "global", "--name", "fielded", "--description", "Has header fields",
                     "--field", "compatibility=Needs git", "--body", "Steps."])
        try assert(try String(contentsOf: globalFolder.appendingPathComponent("fielded/SKILL.md"), encoding: .utf8)
                   == "---\nname: fielded\ndescription: \"Has header fields\"\ncompatibility: \"Needs git\"\n---\n\nSteps.\n",
                   "A header field given to the CLI's create is written into SKILL.md.")
        _ = try cli(["skills", "delete", "--task", taskID, "--skill", "global:fielded"])
        try assert(!FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("fielded").path), "Deleting through the CLI removes the folder.")
        try assert(try openPanel("skill-editor-panel", with: waitFor("skill-row-release-notes")), "The skill row opens its editor again.")
        try waitUntil(timeout: .seconds(5), "The editor shows a CLI edit as it is on disk.") { self.textOf("skill-editor")?.contains("license: \"MIT\"") == true }
        _ = try waitForStableFrame("skill-editor-cancel")
        try click(waitFor("skill-editor-cancel"))
        try waitForAbsence("skill-editor-panel", timeout: .seconds(5))

        try assert(try openPanel("new-skill-panel", with: waitFor("new-skill-button")), "New Skill opens again.")
        _ = try waitFor("new-skill-name", timeout: .seconds(5))
        try typeIntoField("new-skill-name", text: "repo-new")
        try typeIntoField("new-skill-description", text: "Repository only")
        try assert(!exists("new-skill-field-compatibility") && !exists("new-skill-field-license"), "New Skill has no structured header fields.")
        try click(waitFor("new-skill-body"))
        try typeLines("## Steps\n\n1. Check the repository.")
        try selectSkillsTab("Preview", picker: "new-skill-tab-picker")
        try waitUntil(timeout: .seconds(5), "New Skill previews its instructions as Markdown.") { try self.previewLines26S("new-skill-preview").contains("Steps") }
        try attach("New Skill asks for a name, a description, and instructions")
        try click(waitFor("new-skill-scope"))
        try click(popupMenuItem("skills-manage-repo"))
        try moveMouseAway()
        try click(waitFor("new-skill-create"))
        try waitForAbsence("new-skill-name", timeout: .seconds(10))
        let repoManifest = worktree.appendingPathComponent(".agents/skills/repo-new/SKILL.md")
        try assert(FileManager.default.fileExists(atPath: repoManifest.path), "A repository skill is written into the chosen task worktree.")
        try assert(!FileManager.default.fileExists(atPath: repository.appendingPathComponent(".agents").path), "The source checkout is left alone.")
        try assert(try String(contentsOf: repoManifest, encoding: .utf8) == "---\nname: repo-new\ndescription: \"Repository only\"\n---\n\n## Steps\n\n1. Check the repository.\n",
                   "New Skill writes the name, description, and instructions into SKILL.md: \(try String(contentsOf: repoManifest, encoding: .utf8))")
        try selectSkillsTab("Repo")
        _ = try waitFor("skill-row-repo-new", timeout: .seconds(10))
        try clickSkillMenuItem(skill: "repo-new", item: "skill-move-global-repo-new", title: "Move to Global")
        try waitUntil(timeout: .seconds(10), "A moved skill leaves the Repo section for Global.") {
            !self.isListed("skill-row-repo-new", inSection: "skills-group-repo") && self.isListed("skill-row-repo-new", inSection: "skills-group-global")
        }
        try assert(FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("repo-new/SKILL.md").path), "The folder moved to the global gallery.")
        try assert(!FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".agents/skills/repo-new").path), "The worktree folder is gone.")
        try assertCLIError(try runCLI(["skills", "move", "--task", taskID, "--skill", "global:repo-new", "--scope", "global"], expectedStatus: 2), code: "invalid_argument")
        try selectSkillsTab("Global")
        try clickSkillMenuItem(skill: "repo-new", item: "skill-move-repo-repo-new-skills-manage-repo", title: "Move to skills-manage-repo")
        try waitUntil(timeout: .seconds(10), "A global skill moves into the chosen worktree.") {
            FileManager.default.fileExists(atPath: worktree.appendingPathComponent(".agents/skills/repo-new/SKILL.md").path)
        }
        try assert(!FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("repo-new").path), "The global folder is gone.")
        try selectSkillsTab("Repo")
        try clickSkillMenuItem(skill: "repo-new", item: "skill-move-global-repo-new", title: "Move to Global")
        try waitUntil(timeout: .seconds(10), "The skill moves back to Global.") {
            FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("repo-new/SKILL.md").path)
        }
        try writeSkill(in: worktree.appendingPathComponent(".claude/skills"), "release-notes", "A repository skill with the same name")
        try assertCLIError(try runCLI(["skills", "move", "--task", taskID, "--skill", "global:release-notes", "--scope", "repo", "--root", repository.path], expectedStatus: 1), code: "already_exists")
        try assert(FileManager.default.fileExists(atPath: manifest.path), "A rejected move leaves the skill in place.")

        try selectSkillsTab("Global")
        _ = try waitFor("skill-row-repo-new", timeout: .seconds(10))
        try clickSkillMenuItem(skill: "repo-new", item: "skill-delete-repo-new", title: "Delete…")
        try waitUntil(timeout: .seconds(5), "Delete asks for confirmation.") { try self.query("confirm-delete-skill") != nil || self.query("name:Delete") != nil }
        try attach("Delete skill confirmation")
        try clickDialogButton("confirm-delete-skill", title: "Delete")
        try waitForAbsence("skill-row-repo-new", timeout: .seconds(10))
        try assert(!FileManager.default.fileExists(atPath: globalFolder.appendingPathComponent("repo-new").path), "Deleting removes the folder from disk.")
        try attach("Global section after deleting a skill")
        let fresh = try skillCatalog(taskID: taskID)
        try assert(skillsByName(fresh["global"]).keys.sorted() == ["release-notes"], "A fresh CLI process lists only release-notes globally.")
        try assert(skillsByName(fresh["global"])["release-notes"]?["description"] as? String == "Draft release notes by area", "A fresh CLI process reads the saved description.")

        try selectSkillsTab("Built-in")
        _ = try waitFor("skill-row-codex-system-skill", timeout: .seconds(10))
        try hover(waitFor("skill-actions-codex-system-skill"))
        Thread.sleep(forTimeInterval: 0.3)
        try click(waitFor("skill-actions-codex-system-skill"))
        _ = try menuItem("skill-reveal-codex-system-skill", title: "Reveal in Finder")
        for title in ["Edit…", "Delete…", "Move to Global"] {
            try assert(!exists("name:\(title)"), "A built-in skill is read-only, so its menu has no \(title).")
        }
        try keys("Escape")
        try moveMouseAway()
        try waitForAbsence("skill-reveal-codex-system-skill", timeout: .seconds(5))
        try assert(try openPanel("skill-editor-panel", with: waitFor("skill-row-codex-system-skill")), "Clicking a built-in skill shows it.")
        let builtinText = textOf("skill-editor")
        try assert(builtinText?.contains("Bundled with Codex") == true, "A built-in skill shows its SKILL.md: \(String(describing: builtinText))")
        try click(waitFor("skill-editor"))
        try type("typed")
        try assert(textOf("skill-editor") == builtinText, "A built-in skill's SKILL.md cannot be edited.")
        try assert(!exists("skill-editor-save"), "A built-in skill cannot be saved.")
        try attach("A built-in skill opens read-only")
        try click(waitFor("skill-editor-cancel"))
        try waitForAbsence("skill-editor-panel", timeout: .seconds(5))
        try assertCLIError(try runCLI(["skills", "delete", "--task", taskID, "--skill", "builtin:codex:codex-system-skill"], expectedStatus: 2), code: "invalid_argument")
        try assert(FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("skills/.system/codex-system-skill").path), "The built-in skill stays on disk.")
    }
}

extension LinuxUIFixture {
    /// The provider badge `skill-provider-<name>-<providers>` inside `skill-row-<name>`, as the
    /// macOS `rowBadge`; the shared helper reads the row key off the badge's identifier, which
    /// fails for a skill whose own name ends in a provider (repo-claude).
    func skillBadge26S(_ name: String, _ providers: String) throws -> AccessibleElement? {
        let identifier = "skill-provider-\(name)-\(providers)"
        _ = try waitFor("skill-row-\(name)", timeout: .seconds(10))
        guard let badge = try queryInside("skill-row-\(name)", id: identifier).first else { return nil }
        guard badge.label.isEmpty else { return badge }
        return try queryInside(identifier).first { !$0.label.isEmpty } ?? badge
    }

    /// Whether a section shows at the top of the list or wholly inside it, as the macOS `isInView`.
    func isInView26S(section: String, in list: String) throws -> Bool {
        guard let section = try query(section), let list = try query(list) else { return false }
        return abs(section.top - list.top) < 40 || (section.top >= list.top - 1 && section.bottom <= list.bottom + 1)
    }

    /// The lines a rendered Markdown preview shows: GTK draws its blocks as lines of prose labels.
    func previewLines26S(_ id: String) throws -> [String] {
        let labels = try queryInside(id, role: "label").map { $0.label }
        return (labels + [try query(id)?.text ?? ""]).flatMap { $0.components(separatedBy: "\n") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Whether the rendered preview `id` shows a line reading `text`, as macOS `preview.staticTexts[text].exists`.
    func previewShows26S(_ id: String, _ text: String) throws -> Bool {
        try previewLines26S(id).contains(text)
    }

    /// Shrinks the window's height to the minimum GTK allows, as the macOS `shortenWindowToMinimumHeight`.
    func shortenWindowToMinimumHeight26S() throws {
        let window = try windowBounds(), id = try mainWindowID()
        try command("/usr/bin/xdotool", ["windowsize", "--sync", id, String(try xWindowSize(id)[0]), "200"], status: nil)
        var previous = try windowBounds()
        try waitUntil(timeout: .seconds(5), "The shortened window settles") {
            Thread.sleep(forTimeInterval: 0.3)
            let current = try windowBounds()
            defer { previous = current }
            return current == previous && current[3] < window[3]
        }
    }

    func screenSize26S() throws -> (width: Int, height: Int) {
        let words = String(decoding: try command("/usr/bin/xdotool", ["getdisplaygeometry"]), as: UTF8.self)
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        try assert(words.count == 2, "The display reports its size.")
        return (words[0], words[1])
    }

    /// Captures the screen region `[x, y, width, height]` into `url`.
    func captureRegion26S(_ region: [Int], to url: URL) throws {
        try command("/usr/bin/python3", ["-c", """
            import sys
            from PIL import ImageGrab
            x, y, w, h = (int(v) for v in sys.argv[2:6])
            ImageGrab.grab(bbox=(x, y, x + w, y + h)).convert('RGB').save(sys.argv[1])
            """, url.path] + region.map(String.init))
    }

    /// The number of sampled pixels (every `step`th in each direction) whose summed RGB change
    /// exceeds `threshold`, as the macOS `changedPixelCount`.
    func changedPixelCount26S(_ before: URL, _ after: URL, step: Int, threshold: Double) throws -> Int {
        let output = String(decoding: try command("/usr/bin/python3", ["-c", """
            import sys
            from PIL import Image
            a = Image.open(sys.argv[1]).convert('RGB'); b = Image.open(sys.argv[2]).convert('RGB')
            if a.size != b.size: print(-1); sys.exit()
            step, threshold = int(sys.argv[3]), float(sys.argv[4])
            changed = 0
            for x in range(0, a.size[0], step):
                for y in range(0, a.size[1], step):
                    p, q = a.getpixel((x, y)), b.getpixel((x, y))
                    if sum(abs(p[i] - q[i]) for i in range(3)) / 255 > threshold: changed += 1
            print(changed)
            """, before.path, after.path, String(step), String(threshold)]), as: UTF8.self)
        return Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }
}

extension LinuxUIFixture {
    static let cases26Skills: [String: LinuxUICase] = [
        "test_skills_catalog_lists_repo_global_and_builtin_skills": { try $0.test_skills_catalog_lists_repo_global_and_builtin_skills() },
        "test_skills_create_update_move_and_delete_on_disk": { try $0.test_skills_create_update_move_and_delete_on_disk() },
    ]
}
