import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases28.swift.
extension LinuxUIFixture {
    // case-contract: test_mentions_menu_lists_expands_and_remembers_recent | Typing @ in the composer opens a mention menu that lists, in order, the task's enabled skills, MCP servers, agents (Claude Code's .claude/agents and Codex's .codex/agents, an agent both define being one item that names both files, the running provider's first), repositories (the task's own and those under the repository root), then the other tasks on the board, never Done ones, and never rule files; before anything was mentioned, an empty query shows that whole list, grouped under a header per kind. Typing after the @ filters it, items whose handle starts with the query first, and a query nothing matches shows an empty state. The arrow keys move the highlight, Return or Tab inserts the highlighted item, and a click inserts the clicked one, as @handle drawn in the accent color; Escape closes the menu while keeping the typed text. Sending appends a <playhouse-mentions> block naming each mentioned item with its full path or details (for the task's repository, also its worktree), only for known handles that start a word, and the provider receives it while the transcript shows only the typed message, once, with its mentions drawn in the accent color, and the task's saved prompt keeps the typed text. Steering an active Codex turn expands its mentions the same way, exactly once, and shows the steer once, while a steer that misses its turn is queued as typed. The sent mentions become the recent mentions, most recent first and ten at most, which an empty query then shows instead, and they persist across fresh CLI processes. A task moved to Done leaves the list, its query matches and the recent mentions, and a mention of it is sent as typed. Listing mentions without a task is a usage error, and for an unknown task is not_found.
    func test_mentions_menu_lists_expands_and_remembers_recent() throws {
        let repository = try makeSkillRepository("mention-repo", skills: [
            "AGENTS.md": "# Mention repo rules\nKeep it tidy.\n",
            ".agents/skills/mention-skill/SKILL.md": skillManifest("mention-skill", "A skill to mention"),
            ".agents/skills/mention-extra-1/SKILL.md": skillManifest("mention-extra-1", "Another skill to mention"),
            ".agents/skills/mention-extra-2/SKILL.md": skillManifest("mention-extra-2", "Another skill to mention"),
            ".agents/skills/mention-extra-3/SKILL.md": skillManifest("mention-extra-3", "Another skill to mention"),
            ".agents/skills/mention-extra-4/SKILL.md": skillManifest("mention-extra-4", "Another skill to mention"),
            ".mcp.json": #"{"mcpServers": {"docs-server": {"type": "stdio", "command": "node", "args": ["docs.js"]}}}"#,
            ".claude/agents/reviewer.md": "---\nname: reviewer\ndescription: Reviews changes\n---\n\nReview the diff.\n",
            ".codex/agents/reviewer.toml": "name = \"reviewer\"\ndescription = \"Reviews changes\"\n",
            ".codex/agents/helper.toml": "name = \"helper\"\ndescription = \"Codex-only helper\"\n",
        ])
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-mentions")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        // A held Codex turn for the steer at the end; the fixture's name selects its hold mode.
        let codex = dataDirectory.appendingPathComponent("codex-fixture-mention-steer-serial-success-wait")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        codexFixtureExecutable = codex.path
        try launchApp(defaultParent: fixture.parent.path)
        // A Claude task, so its send below reaches the Claude fixture rather than the held Codex one.
        let otherID = try unwrap(try cli(["task", "create", "--title", "Other mention task", "--prompt", "Fixture task description.",
                                          "--provider", "claude"])["id"] as? String)
        // A task mentioned while on the board, then moved to Done, leaves the menu and the recent mentions.
        let reviewedID = try unwrap(try cli(["task", "create", "--title", "Reviewed mention task", "--prompt", "Fixture task description.",
                                             "--provider", "claude"])["id"] as? String)
        _ = try runCLI(["conversation", "send", otherID, "--message", "Look at @Reviewed-mention-task."])
        try assert(try cli(["mentions", "list", "--task", otherID])["recentIDs"] as? [String] == ["task:\(reviewedID)"],
                   "A board task's mention becomes recent.")
        // A turn leaves it Waiting Response, from which it can move to Done.
        _ = try runCLI(["conversation", "send", reviewedID, "--message", "Review it."])
        try assert(try cli(["task", "move", reviewedID, "Done"])["status"] as? String == "Done", "The reviewed task moves to Done.")
        let task = try createSkillsTask("Mention task", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String)
        let worktree = try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String)
        _ = try createSkillsTask("Mention steer task", repositories: [repository], provider: "codex")
        func mentions() throws -> [String: Any] { try cli(["mentions", "list", "--task", taskID]) }
        func menuRowElements() -> [AccessibleElement] {
            ((try? queryAll("mention-item-*")) ?? []).sorted { $0.top < $1.top }
        }
        /// The menu's rows, top to bottom.
        func menuRows() -> [String] { menuRowElements().map { String(($0.id ?? "").dropFirst("mention-item-".count)) } }
        func highlightedRow() -> String? {
            menuRowElements().first(where: \.selected).map { String(($0.id ?? "").dropFirst("mention-item-".count)) }
        }
        func composerText() -> String { textOf("message-composer") ?? "" }
        let items = try unwrap(try mentions()["items"] as? [[String: Any]])
        let handles = items.compactMap { $0["handle"] as? String }
        try assert(items.first?["kind"] as? String == "skill", "Skills come first.")
        try assert(!items.contains { ($0["id"] as? String ?? "").hasPrefix("rule:") }, "Rules are not mentionable.")
        try assert(!items.contains { $0["id"] as? String == "task:\(reviewedID)" }, "A Done task is off the board and not listed.")
        try assert(try mentions()["recentIDs"] as? [String] == [], "A recent mention of a task now Done is dropped.")

        try openTask(named: "Mention task")
        var composer = try waitFor("message-composer", timeout: .seconds(10))
        try click(composer)
        try type("@")
        let menu = try waitFor("mention-menu", timeout: .seconds(10))
        composer = try waitFor("message-composer")
        try assert(menu.bottom <= composer.top, "The menu opens above the composer, leaving the typed text visible.")
        _ = try waitFor("mention-item-mention-skill", timeout: .seconds(10))
        try assert(!exists("mention-item-mention-repo/AGENTS.md"), "The repository's rule file is not listed.")
        let rows = menuRows()
        try assert(rows.first == handles.first, "Before anything was mentioned, the whole list shows, a skill first: \(rows)")
        try assert(rows == Array(handles.prefix(rows.count)), "The menu keeps the catalog's order: skills, MCP servers, agents, repositories, tasks: \(rows) vs \(handles)")
        // Browsing groups the rows under one header per kind, each between its kind's rows and the previous kind's.
        let sectionTitles = [("skill", "Skills"), ("mcp", "MCP servers"), ("agent", "Agents"), ("repository", "Repositories"), ("task", "Tasks")]
        try assert(try queryAll("mention-section-*").count == sectionTitles.count, "Each kind has exactly one header.")
        var previousLastRow: AccessibleElement?
        for (kind, sectionTitle) in sectionTitles {
            let header = try waitFor("mention-section-\(kind)")
            try assert(accessibleLabelOrValue(of: header) == sectionTitle || header.value == sectionTitle, "The \(kind) header reads \(sectionTitle): \(header)")
            let kindHandles = items.filter { $0["kind"] as? String == kind }.compactMap { $0["handle"] as? String }
            let firstRow = try waitFor("mention-item-\(try unwrap(kindHandles.first))")
            try assert(header.midY < firstRow.midY, "The \(sectionTitle) header sits above its rows.")
            if let previousLastRow {
                try assert(previousLastRow.midY < header.midY, "The \(sectionTitle) header sits below the previous kind's rows.")
            }
            previousLastRow = try waitFor("mention-item-\(try unwrap(kindHandles.last))")
        }
        try assert(try waitFor("mention-item-mention-skill").value == "Skill: mention-skill — A skill to mention",
                   "A row shows the item's title and its detail.")
        let otherRow = try waitFor("mention-item-Other-mention-task")
        try assert((otherRow.value ?? "").hasPrefix("Task: Other mention task — "),
                   "A task's row shows its title, not its handle: \(String(describing: otherRow.value))")
        try assert(!exists("mention-menu-title"), "Browsing shows the kind headers instead of one title.")
        for row in ["mention-skill", "docs-server", "reviewer", "mention-repo", "Other-mention-task"] {
            try assert(rows.contains(row), "The menu lists \(row).")
        }
        try assert(!exists("mention-item-Reviewed-mention-task"), "The Done task is not listed, though the board's tasks are.")
        try assert(highlightedRow() == rows.first, "The first row is highlighted: \(String(describing: highlightedRow()))")
        try keys("Down")
        try waitUntil(timeout: .seconds(5), "Down moves the highlight to the next row.") { highlightedRow() == rows[1] }
        try keys("Down")
        try keys("Up")
        try waitUntil(timeout: .seconds(5), "Up moves it back.") { highlightedRow() == rows[1] }
        try assert(menuRowElements().filter(\.selected).count == 1, "Only the highlighted row is selected.")
        try attach("Mention menu listing skills, MCP servers and agents under kind headers")
        try attach("Mention menu, full list", elementID: "mention-menu")

        try type("rev")
        try waitUntil(timeout: .seconds(5), "Typing after @ filters, handle prefixes first, and highlights the first match.") {
            menuRows().first == "reviewer" && highlightedRow() == "reviewer"
        }
        try assert(!exists("mention-item-mention-skill"), "Rows that don't match the query are filtered out.")
        try assert(!exists("mention-item-Reviewed-mention-task"), "A Done task matching the query is not suggested.")
        try assert(accessibleLabelOrValue(of: try waitFor("mention-menu-title")) == "Mention matching “rev”", "The filtered menu's title names the query.")
        try assert(!exists("mention-section-agent"), "A query's matches are one list under one header.")
        try attach("Mention menu filtered by the typed query", elementID: "mention-menu")
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return inserts the highlighted mention: \(composerText())") { composerText() == "@reviewer " }
        try waitForAbsence("mention-menu", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "The inserted mention is drawn in the accent color.") {
            try query("message-composer")?.help == "Mentions @reviewer"
        }

        try type("check @zzz-nothing")
        let empty = try waitFor("mention-menu-empty", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: empty).contains("Nothing to mention matches"), "A query nothing matches shows an empty state: \(accessibleLabelOrValue(of: empty))")
        for _ in 0..<"@zzz-nothing".count { try keys("BackSpace") }
        try type("@mention-re")
        _ = try waitFor("mention-item-mention-repo", timeout: .seconds(5))
        // The query's last keys still re-lay out the list; click the row where it settles.
        try waitUntil(timeout: .seconds(5), "The filtered menu settles on the repository: \(menuRows())") {
            highlightedRow() == "mention-repo"
        }
        let repositoryRow = try waitFor("mention-item-mention-repo", timeout: .seconds(5))
        // A real click at the row's center must choose it. The pointer arrives before the press,
        // as a person's does: a press in the same instant as the pointer's entry never reaches GTK.
        try hover(repositoryRow)
        Thread.sleep(forTimeInterval: 0.2)
        try click(repositoryRow)
        try waitUntil(timeout: .seconds(5), "A click inserts the clicked mention: \(composerText())") { composerText() == "@reviewer check @mention-repo " }
        try type("and @docs")
        try waitUntil(timeout: .seconds(5), "@docs highlights docs-server.") { highlightedRow() == "docs-server" }
        try keys("Tab")
        try waitUntil(timeout: .seconds(5), "Tab inserts the highlighted mention: \(composerText())") {
            composerText() == "@reviewer check @mention-repo and @docs-server "
        }

        try type("then @")
        _ = try waitFor("mention-menu", timeout: .seconds(5))
        try keys("Escape")
        try waitForAbsence("mention-menu", timeout: .seconds(5))
        try assert(composerText() == "@reviewer check @mention-repo and @docs-server then @", "Escape keeps the typed text: \(composerText())")
        try keys("BackSpace")
        try type("report back.")
        try waitUntil(timeout: .seconds(5), "The composer draws its three mentions in the accent color.") {
            try query("message-composer")?.help == "Mentions @reviewer, @mention-repo, @docs-server"
        }
        try attach("Composer with mentions in the accent color")
        try attach("Composer mentions close up", elementID: "message-composer")

        let typed = "@reviewer check @mention-repo and @docs-server then report back."
        try click(waitFor("send-message-button"))
        func sentText() -> String? {
            claudeTurns(historyURL).compactMap { $0["userText"] as? String }.first { $0.hasPrefix(typed) }
        }
        try waitUntil(timeout: .seconds(20), "The message reaches Claude Code.") { sentText() != nil }
        let sent = try unwrap(sentText())
        try assert(sent.hasPrefix(typed + "\n\n<playhouse-mentions>\n"), sent)
        try assert(sent.components(separatedBy: "\n").filter { $0.hasPrefix("- @") }.count == 3, sent)
        try assert(sent.contains("- @reviewer (agent): the Claude Code subagent `reviewer` defined in `"), sent)
        try assert(sent.contains(".codex/agents/reviewer.toml`"), sent)
        try assert(sent.contains("- @mention-repo (repository): the Git repository at `\(repository.path)`; this task works on it in its worktree `\(worktree)`"), sent)
        try assert(sent.contains("- @docs-server (mcp): the MCP server `docs-server`"), sent)
        let bubble = try waitFor("user-message-*", containing: typed, timeout: .seconds(10))
        try assert(!bubble.label.contains("playhouse-mentions") && !(bubble.text ?? "").contains("playhouse-mentions"), "The transcript hides the mention block.")
        try waitUntil(timeout: .seconds(10), "The sent message draws its mentions in the accent color.") {
            try queryInside(bubble.id ?? "user-message-*").contains { $0.help == "Mentions @reviewer, @mention-repo, @docs-server" }
        }
        // The fixture turn reports no outcome, so Playhouse nudges it once it completes.
        _ = try waitFor("playhouse-message-*", timeout: .seconds(30))
        // The persisted message's bubble ends in -user; once it shows, the live copy must be gone.
        func sentBubbles() throws -> [AccessibleElement] {
            try queryAll("user-message-*", containing: typed).filter { !($0.id ?? "").hasPrefix("user-message-text") }
        }
        try waitUntil(timeout: .seconds(10), "The persisted message shows.") {
            try sentBubbles().filter { ($0.id ?? "").hasSuffix("-user") }.count == 1
        }
        try assert(try sentBubbles().count == 1, "The live message and the one persisted with its mention block are one bubble: \(try sentBubbles().map { $0.id ?? "" })")
        try assert(try taskRecord(id: taskID)?["savedPrompt"] as? String == typed, "The task's saved prompt keeps the typed text.")
        try attach("Sent message with its mentions colored")
        if let bubbleID = try sentBubbles().first?.id { try attach("Sent message mentions close up", elementID: bubbleID) }

        let recentIDs = try unwrap(try mentions()["recentIDs"] as? [String])
        try assert(Array(recentIDs.prefix(2)) == ["agent:reviewer", "repository:\(repository.path)"], "Sent mentions become recent, in order: \(recentIDs)")
        try assert(recentIDs.count == 3, "Three mentions are recent: \(recentIDs)")
        try click(waitFor("message-composer"))
        try type("@")
        _ = try waitFor("mention-menu", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "An empty query now shows the recent mentions, most recent first: \(menuRows())") {
            menuRows() == ["reviewer", "mention-repo", "docs-server"]
        }
        try assert(accessibleLabelOrValue(of: try waitFor("mention-menu-title")) == "Recent mentions", "The recent list is titled Recent mentions.")
        try assert(try queryAll("mention-section-*").isEmpty, "Recent mentions are one list under one header, without kind headers.")
        try attach("Mention menu showing recent mentions", elementID: "mention-menu")
        // Moving the keyboard out of the composer closes the menu; typing there again reopens it.
        // The nudge can push the sent message above the viewport, so click whichever
        // transcript message is in view, selectable text first. As on macOS, which clicks only a
        // text view, it has to take the keyboard: a collapsed automatic message shows a preview
        // that can't, and `playhouse-message-*` also matches its header label.
        let viewport = try waitFor("conversation-scroll-view")
        let inView = try unwrap((try queryAll("assistant-message-*") + queryAll("user-message-*") + queryAll("playhouse-message-*")).first { message in
            guard message.midY > viewport.top, message.midY < viewport.bottom, message.midX > viewport.left, message.midX < viewport.right else { return false }
            guard let id = message.id else { return true }
            guard !id.hasPrefix("playhouse-message-label-") else { return false }
            return try queryInside(id, id: "automatic-message-preview-*").isEmpty
        }, "A transcript message with selectable text is in view.")
        try click(inView)
        try waitForAbsence("mention-menu", timeout: .seconds(5))
        try click(waitFor("message-composer"))
        try keys("BackSpace")
        try type("@")
        _ = try waitFor("mention-menu", timeout: .seconds(5))
        try keys("Escape")
        try keys("BackSpace")

        // Steering a held Codex turn from the composer expands its mentions, Codex's agent file first.
        try openTask(named: "Mention steer task")
        try click(waitFor("message-composer", timeout: .seconds(15)))
        try type("Hold this turn for a steer.")
        try click(waitFor("send-message-button"))
        let ready = URL(fileURLWithPath: codex.path + ".resolve-ready")
        let release = URL(fileURLWithPath: codex.path + ".resolve-continue")
        defer { try? Data("Release the active turn.\n".utf8).write(to: release) }
        try waitUntil(timeout: .seconds(20), "The fixture holds the Codex turn.") { FileManager.default.fileExists(atPath: ready.path) }
        // A steer that misses its turn is queued as typed; it is expanded only when it is sent.
        try "The expected turn ID is stale.\n".write(to: URL(fileURLWithPath: codex.path + ".reject-next-steer"), atomically: true, encoding: .utf8)
        let steerTaskID = try self.taskID(named: "Mention steer task")
        _ = try waitFor("pause-response-button")
        try click(waitFor("message-composer"))
        try type("@helper later")
        try waitUntil(timeout: .seconds(10), "The held turn's composer contains the full mention and follow-up text.") {
            self.composerText() == "@helper later"
        }
        try waitForAbsence("mention-menu", timeout: .seconds(5))
        try keys("ctrl+Return")
        func queuedTexts() -> [String] {
            ((try? runCLI(["conversation", "queue-list", steerTaskID]))?["result"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
        }
        try waitUntil(timeout: .seconds(10), "A missed steer is queued as typed, not expanded: \(queuedTexts())") { queuedTexts() == ["@helper later"] }
        let queuedID = try unwrap(((try runCLI(["conversation", "queue-list", steerTaskID]))["result"] as? [[String: Any]])?.first?["id"] as? String)
        let queuedText = try waitFor("queued-message-text-\(queuedID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: queuedText) == "@helper later" || queuedText.value == "@helper later",
                   "The queued follow-up shows only the typed text: \(queuedText)")
        _ = try runCLI(["conversation", "queue-remove", steerTaskID, queuedID])
        try waitUntil(timeout: .seconds(10), "The composer is empty.") { composerText().isEmpty }
        try click(waitFor("message-composer"))
        try type("Hurry, @rev")
        _ = try waitFor("mention-item-reviewer", timeout: .seconds(10))
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Return inserts @reviewer: \(composerText())") { composerText() == "Hurry, @reviewer " }
        try keys("ctrl+Return")
        try waitUntil(timeout: .seconds(10), "The steer is accepted and clears the draft.") { composerText().isEmpty }
        func steerBubbles() throws -> [AccessibleElement] {
            try queryAll("user-message-*", containing: "Hurry, @reviewer").filter { !($0.id ?? "").hasPrefix("user-message-text") }
        }
        try waitUntil(timeout: .seconds(10), "The steer shows in the transcript.") { try !steerBubbles().isEmpty }
        // The provider echoes the steer with its mention block; it must still match the local copy.
        try assert(try staysFalse(for: 3) { try steerBubbles().count > 1 }, "The steer shows once: \(try steerBubbles().count)")
        try assert(!(try steerBubbles().first?.text ?? "").contains("playhouse-mentions"), "The steered message hides its mention block.")
        try Data("Release the active turn.\n".utf8).write(to: release)
        func steerText() -> String? {
            guard let requests = codexFixtureHistory(URL(fileURLWithPath: codex.path + ".history"))["steerRequests"] as? [[String: Any]],
                  !requests.isEmpty else { return nil }
            return requests.flatMap { ($0["input"] as? [[String: Any]]) ?? [] }.compactMap { $0["text"] as? String }.joined()
        }
        try waitUntil(timeout: .seconds(20), "Codex receives the steer.") { steerText() != nil }
        let steered = try unwrap(steerText())
        try assert(steered.hasPrefix("Hurry, @reviewer\n\n<playhouse-mentions>\n"), steered)
        try assert(steered.components(separatedBy: "<playhouse-mentions>").count == 2, "The steer is expanded exactly once.")
        let agentLine = try unwrap(steered.components(separatedBy: "\n").first { $0.hasPrefix("- @reviewer (agent): ") })
        try assert(try unwrap(agentLine.range(of: "Codex agent `reviewer`")).lowerBound < unwrap(agentLine.range(of: "Claude Code subagent")).lowerBound,
                   "A Codex task names Codex's agent file first.")

        let doneMessage = "Ping @Reviewed-mention-task again."
        _ = try runCLI(["conversation", "send", taskID, "--message", doneMessage])
        func doneSent() -> String? {
            claudeTurns(historyURL).compactMap { $0["userText"] as? String }.first { $0.hasPrefix(doneMessage) }
        }
        try waitUntil(timeout: .seconds(20), "The message about the Done task is sent.") { doneSent() != nil }
        try assert(doneSent() == doneMessage, "A mention of a Done task is sent as typed, without a mention block.")

        try assert((try runCLI(["mentions", "list", "--task", UUID().uuidString], expectedStatus: 3)["error"] as? [String: Any])?["code"] as? String == "not_found",
                   "An unknown task is not_found.")
        try assert((try runCLI(["mentions", "list"], expectedStatus: 2)["error"] as? [String: Any])?["code"] as? String == "invalid_argument",
                   "Listing mentions without a task is a usage error.")
    }

    // case-contract: test_rules_catalog_lists_repo_global_and_managed_rules | The Skills page, titled Skills, Rules & MCP, switches to its Rules list with a Skills | Rules | MCP picker. Rules lists, in one sectioned list whose Repo, Global and Managed anchors scroll it to their sections, each task repository's instruction files from its worktree (AGENTS.override.md, AGENTS.md, CLAUDE.md, .claude/CLAUDE.md, CLAUDE.local.md, and every .md file under .claude/rules, keyed by the source repository and the file's path), the user's global rules (~/.agents/AGENTS.md, Codex's AGENTS.md, and Claude's CLAUDE.md and rules folder), and the organization's managed CLAUDE.md. Each rule row shows only its name led by one icon for the agents that follow it (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), without hovering, and its other details show in a hint while the pointer rests on it, which carries no provider icon: each rule names the agents that follow it in Playhouse sessions and the ones that read it natively: a repository AGENTS.md beside a CLAUDE.md is followed by both but read natively only by Codex, ~/.agents/AGENTS.md is read natively by neither yet shared with both, a CLAUDE.md symlinked to AGENTS.md is one Linked rule read natively by both, AGENTS.override.md is Codex's own and leaves the AGENTS.md beside it to Claude, a .claude/rules file shows its paths globs, the managed CLAUDE.md is Claude's only and read-only, and an @import of a missing file is flagged as a problem. A repository without rules shows an empty state. Reading a rule returns its file exactly, and an unknown rule is not_found.
    func test_rules_catalog_lists_repo_global_and_managed_rules() throws {
        let working = try makeSkillRepository("rules-catalog-repo", skills: [
            "AGENTS.md": "# Repository conventions\nUse tabs.\n",
            "CLAUDE.md": "# Claude notes\n@docs/missing.md\n",
            ".claude/CLAUDE.md": "Claude folder notes.\n",
            "CLAUDE.local.md": "My sandbox URL.\n",
            ".claude/rules/api.md": "---\npaths:\n  - \"src/api/**\"\n---\n\n# API rules\nValidate input.\n",
            ".claude/rules/style/naming.md": "Name things plainly.\n",
        ])
        let linked = try makeSkillRepository("rules-linked-repo", skills: ["AGENTS.md": "# Linked rules\nShared by both.\n"], links: ["CLAUDE.md": "AGENTS.md"])
        let override = try makeSkillRepository("rules-override-repo", skills: ["AGENTS.md": "# Team rules\n", "AGENTS.override.md": "# Codex override\n"])
        let empty = try makeSkillRepository("rules-empty-repo", skills: [:])
        try writeRuleFile(skillsHome.appendingPathComponent(".agents/AGENTS.md"), "# Personal rules\nBe brief.\n")
        try writeRuleFile(skillsCodexHome.appendingPathComponent("AGENTS.md"), "# Codex home rules\n")
        try writeRuleFile(rulesClaudeConfig.appendingPathComponent("CLAUDE.md"), "# Claude home rules\n")
        try writeRuleFile(rulesClaudeConfig.appendingPathComponent("rules/global-style.md"), "Prefer small functions.\n")
        try writeRuleFile(rulesManaged.appendingPathComponent("CLAUDE.md"), "# Company policy\n")
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-rules-catalog")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Rules catalog", repositories: [working, linked, override, empty])
        let taskID = try unwrap(task["id"] as? String)
        try openTask(named: "Rules catalog")
        try openRulesPage()

        for name in ["rules-catalog-repo", "rules-linked-repo", "rules-override-repo", "rules-empty-repo"] {
            _ = try waitFor("rules-repo-section-\(name)", timeout: .seconds(10))
        }
        try assert(exists("rules-empty-rules-empty-repo"), "A repository without rules shows an empty state.")
        for name in ["AGENTS.md", "CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md", ".claude/rules/api.md", ".claude/rules/style/naming.md"] {
            try assert(exists("rule-row-rules-catalog-repo:\(name)"), "\(name) is listed.")
        }
        let agents = "rules-catalog-repo:AGENTS.md"
        for detail in ["rule-summary-\(agents)", "rule-shared-\(agents)", "rule-paths-rules-catalog-repo:.claude/rules/api.md"] {
            try assert(!exists(detail), "A rule row shows only its name and agents until the pointer rests on it (\(detail)).")
        }
        try assert(!exists("name:Repository conventions"), "The rule's summary waits for its hint.")
        try assert(try rowProviders("rule-provider-\(agents)") == ["claude", "codex", "opencode"],
                   "Both agents follow the repository's AGENTS.md, marked on its row.")
        try revealRuleHint(agents)
        try assert(try queryInside("rule-hint-\(agents)", id: "rule-provider-*").isEmpty, "The agents show on the row, not in the hint.")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-shared-\(agents)")) == "Playhouse shares it with Claude.",
                   "Claude Code skips AGENTS.md beside a CLAUDE.md on its own, so Playhouse shares it.")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-summary-\(agents)")) == "Repository conventions", "The hint shows the rule's summary.")
        try revealRuleHint(agents)
        try attach("Resting on a rule shows its details in a hint", elementID: "rule-hint-\(agents)")
        try assert(exists("rule-problem-rules-catalog-repo:CLAUDE.md"), "An import of a missing file is a problem.")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-issue-rules-catalog-repo:CLAUDE.md")).contains("@docs/missing.md"), "The hint names the missing import.")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-paths-rules-catalog-repo:.claude/rules/api.md")) == "src/api/**",
                   "A .claude/rules file shows its paths globs.")
        try assert(try hintDetail("rule-linked-rules-linked-repo:AGENTS.md") != nil, "A CLAUDE.md symlinked to AGENTS.md is one Linked rule.")
        try assert(!exists("rule-row-rules-linked-repo:CLAUDE.md"), "The symlink is not listed separately.")
        try assert(try rowProviders("rule-provider-rules-override-repo:AGENTS.override.md") == ["codex"], "AGENTS.override.md is Codex's own.")
        try assert(accessibleLabelOrValue(of: try rowBadge("rule-provider-rules-override-repo:AGENTS.override.md-codex")) == "Codex only", "A Codex-only rule shows the Codex logo.")
        try assert(try rowProviders("rule-provider-rules-override-repo:AGENTS.md") == ["claude"],
                   "Codex reads the override instead of AGENTS.md, and OpenCode reads only the working folder's rules.")
        try assert(accessibleLabelOrValue(of: try rowBadge("rule-provider-rules-override-repo:AGENTS.md-claude")) == "Claude only", "A Claude-only rule shows the Claude logo.")
        try assert(try rowProviders("rule-provider-rules-catalog-repo:CLAUDE.md") == ["claude", "codex"],
                   "OpenCode reads AGENTS.md instead of the CLAUDE.md beside it.")
        try assert(accessibleLabelOrValue(of: try rowBadge("rule-provider-rules-catalog-repo:CLAUDE.md-claude-codex")) == "Claude and Codex",
                   "A rule some agents follow names them on an outlined check.")
        try assertSkillsModalLayout(search: "rules-search", newButton: "new-rule-button", anchors: "rules-tab-picker")
        // A broken rule's row carries the most controls: its icon, problem mark, Fix, switch and menu.
        try assertRowFitsSkillsModal("rule-row-rules-catalog-repo:CLAUDE.md", name: "rule-name-rules-catalog-repo:CLAUDE.md")
        try assertRowFitsSkillsModal("rule-row-\(agents)", name: "rule-name-\(agents)")
        try restPointerOffList(hints: "rule-hint-")
        try attach("Rules list with each repository's rule files")
        try attach("Rules rows led by one provider icon in the narrow modal", elementID: "skills-page")
        try typeIntoField("rules-search", text: "CONVENTIONS")
        try waitForAbsence("rule-row-rules-catalog-repo:CLAUDE.md", timeout: .seconds(5))
        try assert(exists("rule-row-\(agents)"), "Search keeps a rule whose summary matches, ignoring case.")
        try assert(accessibleLabelOrValue(of: try query("rules-empty-rules-linked-repo")) == "No matching rules.",
                   "A repository with rules but no match shows its empty state.")
        try assert(accessibleLabelOrValue(of: try query("rules-empty-rules-empty-repo")) == "No rules in rules-empty-repo.",
                   "A repository without rules still says so while searching.")
        try attach("Rules search keeps the matching rule")
        try keys("ctrl+a")
        try type("naming")
        _ = try waitFor("rule-row-rules-catalog-repo:.claude/rules/style/naming.md", timeout: .seconds(5))
        try waitForAbsence("rule-row-\(agents)", timeout: .seconds(5))
        try keys("ctrl+a")
        try type("no-rule-matches-this")
        try waitUntil(timeout: .seconds(5), "A search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("rules-empty-rules-catalog-repo")) == "No matching rules."
        }
        try attach("Rules search with no matching rule")
        try keys("ctrl+a")
        try keys("BackSpace")
        _ = try waitFor("rule-row-rules-catalog-repo:CLAUDE.md", timeout: .seconds(5))
        try assert(!exists("rules-empty-rules-linked-repo"), "Clearing the search drops the empty state.")

        try jumpToSection("Global", picker: "rules-tab-picker")
        let shared = "~/.agents/AGENTS.md"
        _ = try waitFor("rule-row-\(shared)", timeout: .seconds(5))
        try assert(isListed("rule-row-\(shared)", inSection: "rules-group-global"), "The Global anchor's section lists the global rules.")
        try assert(!isListed("rule-row-\(agents)", inSection: "rules-group-global"), "Repository rules stay in the Repo section.")
        try assert(isListed("rule-row-\(agents)", inSection: "rules-group-repo"), "Jumping keeps the Repo section in the list.")
        try typeIntoField("rules-search", text: "personal")
        try waitForAbsence("rule-row-~/.claude/CLAUDE.md", timeout: .seconds(5))
        try assert(exists("rule-row-\(shared)"), "The global rule whose summary matches stays.")
        try keys("ctrl+a")
        try type("no-rule-matches-this")
        try waitUntil(timeout: .seconds(5), "A Global search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("rules-empty-global")) == "No matching rules."
        }
        try keys("ctrl+a")
        try keys("BackSpace")
        _ = try waitFor("rule-row-~/.claude/CLAUDE.md", timeout: .seconds(5))
        // Clearing the search scrolls the list back to the top; jump back to the Global rules.
        try jumpToSection("Global", picker: "rules-tab-picker")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-shared-\(shared)")) == "Playhouse shares it with Claude and Codex.",
                   "Neither CLI reads ~/.agents/AGENTS.md on its own, and Playhouse passes OpenCode nothing.")
        for (name, providers) in [("~/.claude/CLAUDE.md", ["claude", "codex", "opencode"]), ("~/.claude/rules/global-style.md", ["claude", "codex"])] {
            try assert(exists("rule-row-\(name)"), "\(name) is a global rule.")
            try assert(try rowProviders("rule-provider-\(name)") == Set(providers), "OpenCode reads Claude Code's global CLAUDE.md itself, not its rules folder.")
        }
        let codexName = realPath(skillsCodexHome.appendingPathComponent("AGENTS.md"))
        try assert(exists("rule-row-global:codex/AGENTS.md"), "Codex's global AGENTS.md is listed (\(codexName)).")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-shared-global:codex/AGENTS.md")) == "Playhouse shares it with Claude.",
                   "Playhouse shares Codex's global AGENTS.md with Claude.")
        try attach("Rules Global section")

        // Back to the top first, so the Managed anchor has to move the list.
        try jumpToSection("Repo", picker: "rules-tab-picker")
        try jumpToSection("Managed", picker: "rules-tab-picker")
        let managed = realPath(rulesManaged.appendingPathComponent("CLAUDE.md"))
        let managedKey = "managed:claude/CLAUDE.md"
        _ = try waitFor("rule-row-\(managedKey)", timeout: .seconds(5))
        try assert(isListed("rule-row-\(managedKey)", inSection: "rules-group-managed"), "The managed CLAUDE.md is in the Managed section (\(managed)).")
        try assert(!isListed("rule-row-\(shared)", inSection: "rules-group-managed"), "Global rules stay in their own section.")
        try assert(isListed("rule-row-\(shared)", inSection: "rules-group-global") && isListed("rule-row-\(agents)", inSection: "rules-group-repo"),
                   "Every section stays in the list.")
        try assert(try queryInside("rule-row-\(managedKey)", id: "rule-toggle-*").isEmpty, "The managed CLAUDE.md can't be turned off.")
        let managedBadges = try queryInside("rule-row-\(managedKey)", id: "rule-provider-*").compactMap(\.id)
        try assert(!managedBadges.contains { $0.hasSuffix("-codex") || $0.hasSuffix("-opencode") || $0.hasSuffix("-both") },
                   "The managed CLAUDE.md is Claude's only: \(managedBadges)")
        try assert(managedBadges.contains { $0.hasSuffix("-claude") }, "Claude follows the managed CLAUDE.md: \(managedBadges)")
        try attach("Rules Managed section with the managed rule's hint")
        try revealRuleHint(managedKey)
        try attach("The managed rule's hint", elementID: "rule-hint-\(managedKey)")

        let catalog = try ruleCatalog(taskID: taskID)
        let byID = rulesByID(catalog)
        try assert(byID["repo:\(working.path)#AGENTS.md"]?["nativeProviders"] as? [String] == ["codex", "opencode"], "Codex and OpenCode read the AGENTS.md natively.")
        try assert(byID["global:agents/AGENTS.md"]?["nativeProviders"] as? [String] == [], "No agent reads ~/.agents/AGENTS.md natively.")
        try assert(byID["global:agents/AGENTS.md"]?["providers"] as? [String] == ["claude", "codex"], "Claude and Codex follow ~/.agents/AGENTS.md.")
        try assert(byID["repo:\(linked.path)#AGENTS.md"]?["availableOutsidePlayhouse"] as? Bool == true, "The linked rule is available outside Playhouse.")
        try assert(byID["managed:claude/CLAUDE.md"]?["editable"] as? Bool == false, "The managed rule is read-only.")
        let detail = try cli(["rules", "get", "--task", taskID, "--rule", "repo:\(working.path)#AGENTS.md"])
        try assert(detail["content"] as? String == "# Repository conventions\nUse tabs.\n", "Reading a rule returns its file exactly.")
        try assertCLIError(try runCLI(["rules", "get", "--task", taskID, "--rule", "global:no-such-rule"], expectedStatus: 3), code: "not_found")

        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
    }

    // case-contract: test_rules_create_update_and_delete_on_disk | New Rule writes the shared AGENTS.md (the chosen task worktree's, or ~/.agents/AGENTS.md for a global rule) or, given a name, a topic file in .claude/rules (the worktree's, or Claude's global rules folder) whose paths frontmatter lists the globs given; empty instructions, an invalid name, globs without a name, the managed scope, and an existing file are rejected with nothing written, and the source checkout is left alone. Clicking a rule opens its editor on the whole file with a Markdown preview, and saving writes the file exactly as typed; empty instructions and a rules-folder file whose frontmatter never closes are rejected while keeping the file. The managed CLAUDE.md opens read-only without Save and can be neither edited nor deleted. Deleting a rule removes its file from disk, and every change is visible to a fresh CLI process and on the page.
    func test_rules_create_update_and_delete_on_disk() throws {
        let repository = try makeSkillRepository("rules-manage-repo", skills: [:])
        try writeRuleFile(rulesManaged.appendingPathComponent("CLAUDE.md"), "# Company policy\n")
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-rules-manage")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Rules manage", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        let sharedFile = skillsHome.appendingPathComponent(".agents/AGENTS.md")
        try openTask(named: "Rules manage")
        try openRulesPage()

        try assert(try openPanel("new-rule-panel", with: waitFor("new-rule-button")), "New Rule opens its panel.")
        try assert(try waitFor("new-rule-panel").width <= waitFor("skills-page").width + 1, "The New Rule panel fits the narrow modal.")
        try click(waitFor("new-rule-create"))
        _ = try waitFor("new-rule-error", timeout: .seconds(5))
        try assert(!FileManager.default.fileExists(atPath: sharedFile.path), "A rejected rule writes nothing.")
        try attach("New Rule rejects empty instructions")
        try typeIntoField("new-rule-body", text: "Answer briefly.")
        try click(waitFor("new-rule-create"))
        try waitForAbsence("new-rule-panel", timeout: .seconds(10))
        _ = try waitFor("rule-row-~/.agents/AGENTS.md", timeout: .seconds(10))
        try assert(try String(contentsOf: sharedFile, encoding: .utf8) == "Answer briefly.\n", "A global rule is ~/.agents/AGENTS.md.")

        try typeIntoField("rules-search", text: "no-rule-matches-this")
        try waitForAbsence("rule-row-~/.agents/AGENTS.md", timeout: .seconds(5))
        try assert(try openPanel("new-rule-panel", with: waitFor("new-rule-button")), "New Rule opens its panel again.")
        try click(waitFor("new-rule-scope"))
        try click(popupMenuItem("rules-manage-repo"))
        try waitForAbsence("new-rule-name", timeout: .seconds(3))
        try typeIntoField("new-rule-body", text: "Run the linter.")
        try click(waitFor("new-rule-create"))
        try waitForAbsence("new-rule-panel", timeout: .seconds(10))
        _ = try waitFor("rule-row-rules-manage-repo:AGENTS.md", timeout: .seconds(10))
        try assert(try String(contentsOf: worktree.appendingPathComponent("AGENTS.md"), encoding: .utf8) == "Run the linter.\n",
                   "Shared instructions in a repository are its worktree's AGENTS.md.")

        try assert(try openPanel("new-rule-panel", with: waitFor("new-rule-button")), "New Rule opens its panel for a topic rule.")
        try selectSkillsTab("Topic rule", picker: "new-rule-form")
        try click(waitFor("new-rule-scope"))
        try click(popupMenuItem("rules-manage-repo"))
        try typeIntoField("new-rule-name", text: "api-style")
        try typeIntoField("new-rule-paths", text: "src/**/*.ts, lib/**")
        try typeIntoField("new-rule-body", text: "Validate every input.")
        try attach("New Rule panel for a path-scoped topic rule")
        try click(waitFor("new-rule-create"))
        try waitForAbsence("new-rule-panel", timeout: .seconds(10))
        let topicKey = "rules-manage-repo:.claude/rules/api-style.md"
        _ = try waitFor("rule-row-\(topicKey)", timeout: .seconds(10))
        try assert(isListed("rule-row-\(topicKey)", inSection: "rules-group-repo"), "The topic rule shows in the Repo section.")
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-paths-\(topicKey)")) == "src/**/*.ts, lib/**", "The topic rule shows its globs.")
        try attach("A new path-scoped topic rule shows its globs")
        let topicFile = worktree.appendingPathComponent(".claude/rules/api-style.md")
        try assert(try String(contentsOf: topicFile, encoding: .utf8) == "---\npaths:\n  - \"src/**/*.ts\"\n  - \"lib/**\"\n---\n\nValidate every input.\n",
                   "The topic file's frontmatter lists the globs.")
        try assert(!FileManager.default.fileExists(atPath: repository.appendingPathComponent(".claude").path), "The source checkout is left alone.")

        try assert(try openPanel("new-rule-panel", with: waitFor("new-rule-button")), "New Rule opens its panel for a global topic rule.")
        try selectSkillsTab("Topic rule", picker: "new-rule-form")
        try typeIntoField("new-rule-name", text: "global-topic")
        try typeIntoField("new-rule-body", text: "Global topic.")
        try click(waitFor("new-rule-create"))
        try waitForAbsence("new-rule-panel", timeout: .seconds(10))
        _ = try waitFor("rule-row-~/.claude/rules/global-topic.md", timeout: .seconds(10))
        try assert(isListed("rule-row-~/.claude/rules/global-topic.md", inSection: "rules-group-global"), "A global topic rule shows in the Global section.")
        try assert(try String(contentsOf: rulesClaudeConfig.appendingPathComponent("rules/global-topic.md"), encoding: .utf8) == "Global topic.\n",
                   "A named global rule goes in Claude's rules folder.")
        try assert(try hintDetail("rule-paths-~/.claude/rules/global-topic.md") == nil, "A topic rule without globs always loads.")
        try selectSkillsTab("Repo", picker: "rules-tab-picker")
        for arguments in [
            ["--scope", "repo", "--root", repository.path, "--name", "Bad Name", "--body", "Text."],
            ["--scope", "repo", "--root", repository.path, "--path", "src/**", "--body", "Scoped without a name."],
            ["--scope", "managed", "--body", "Not allowed."],
        ] {
            try assertCLIError(try runCLI(["rules", "create", "--task", taskID] + arguments, expectedStatus: 2), code: "invalid_argument")
        }
        try assertCLIError(try runCLI(["rules", "create", "--task", taskID, "--scope", "global", "--body", "Again."], expectedStatus: 1), code: "already_exists")
        try assert(try String(contentsOf: sharedFile, encoding: .utf8) == "Answer briefly.\n", "An existing rule file is left alone.")

        try selectSkillsTab("Global", picker: "rules-tab-picker")
        try assert(try openPanel("rule-editor-panel", with: waitFor("rule-row-~/.agents/AGENTS.md")), "Clicking a rule opens its editor.")
        try assert(textOf("rule-editor") == "Answer briefly.\n", "The editor opens the whole file: \(String(describing: textOf("rule-editor")))")
        try click(waitFor("rule-editor"))
        try keys("ctrl+a")
        try typeLines("  \n")
        try click(waitFor("rule-editor-save"))
        _ = try waitFor("rule-editor-error", timeout: .seconds(5))
        try assert(try String(contentsOf: sharedFile, encoding: .utf8) == "Answer briefly.\n", "A rejected edit keeps the file.")
        let edited = "# Personal rules\n\n- Answer briefly.\n- Cite files.\n"
        try click(waitFor("rule-editor"))
        try keys("ctrl+a")
        try typeLines(edited)
        try waitUntil(timeout: .seconds(5), "The editor holds the typed text: \(String(describing: textOf("rule-editor")))") { textOf("rule-editor") == edited }
        try selectSkillsTab("Preview", picker: "rule-editor-tab-picker")
        // GTK draws the rendered Markdown's blocks as lines of one prose label, where macOS reads
        // the heading as its own text: the heading line shows rendered, without its `#`.
        try waitUntil(timeout: .seconds(5), "The preview renders the heading.") {
            let text = try query("rule-editor-preview")?.text ?? ""
            return text.components(separatedBy: "\n").contains("Personal rules") && !text.contains("# Personal rules")
        }
        try attach("Rule editor previews the edited Markdown")
        try click(waitFor("rule-editor-save"))
        try waitForAbsence("rule-editor-panel", timeout: .seconds(10))
        try assert(try String(contentsOf: sharedFile, encoding: .utf8) == edited, "Saving writes the file exactly as typed.")
        try waitUntil(timeout: .seconds(10), "The page shows the saved summary.") {
            self.accessibleLabelOrValue(of: try self.hintDetail("rule-summary-~/.agents/AGENTS.md")) == "Personal rules"
        }
        let unclosed = dataDirectory.appendingPathComponent("rule-unclosed.md")
        try "---\npaths:\n  - src/**\nNo closing line.\n".write(to: unclosed, atomically: true, encoding: .utf8)
        try assertCLIError(try runCLI(["rules", "update", "--task", taskID, "--rule", "repo:\(repository.path)#.claude/rules/api-style.md", "--content-file", unclosed.path], expectedStatus: 2), code: "invalid_argument")
        try assert(try String(contentsOf: topicFile, encoding: .utf8).contains("Validate every input."), "A rejected edit keeps the file.")

        try selectSkillsTab("Managed", picker: "rules-tab-picker")
        let managedRow = try waitFor("rule-row-managed:claude/CLAUDE.md", timeout: .seconds(5))
        try assert(try openPanel("rule-editor-panel", with: managedRow), "The managed CLAUDE.md opens to read.")
        try assert(!exists("rule-editor-save"), "The managed CLAUDE.md opens read-only, without Save.")
        try click(waitFor("rule-editor"))
        try type("Typed into a read-only file.")
        try assert(textOf("rule-editor") == "# Company policy\n", "The managed CLAUDE.md can't be edited: \(String(describing: textOf("rule-editor")))")
        try attach("The managed CLAUDE.md opens read-only")
        try click(waitFor("rule-editor-cancel"))
        try waitForAbsence("rule-editor-panel", timeout: .seconds(5))
        let managedKey = "managed:claude/CLAUDE.md"
        try openRuleActions(managedKey)
        try assert(!menuOffers("rule-delete-\(managedKey)", title: "Delete…"), "The managed CLAUDE.md offers no Delete.")
        try assert(!menuOffers("rule-link-\(managedKey)", title: "Make Available Outside Playhouse…"), "The managed CLAUDE.md offers no link.")
        try keys("Escape")
        try assertCLIError(try runCLI(["rules", "delete", "--task", taskID, "--rule", "managed:claude/CLAUDE.md"], expectedStatus: 2), code: "invalid_argument")
        try assert(try String(contentsOf: rulesManaged.appendingPathComponent("CLAUDE.md"), encoding: .utf8) == "# Company policy\n", "The managed file is kept.")

        try selectSkillsTab("Repo", picker: "rules-tab-picker")
        try clickRuleMenuItem(rule: topicKey, item: "rule-delete-\(topicKey)", title: "Delete…")
        try clickDialogButton("confirm-delete-rule", title: "Delete")
        try waitForAbsence("rule-row-\(topicKey)", timeout: .seconds(10))
        try assert(!FileManager.default.fileExists(atPath: topicFile.path), "Deleting removes the rule file from disk.")
        try assert(exists("rule-row-rules-manage-repo:AGENTS.md"), "Other rules stay.")
        let fresh = rulesByID(try ruleCatalog(taskID: taskID))
        try assert(fresh["repo:\(repository.path)#.claude/rules/api-style.md"] == nil, "A fresh CLI process no longer lists the deleted rule.")
        try assert(fresh["global:agents/AGENTS.md"] != nil, "A fresh CLI process still lists the global rule.")
    }

    // case-contract: test_rules_enable_state_and_outside_links_persist | A lone AGENTS.md that both CLIs already read on their own shows Both CLIs rather than Linked, since nothing links to it. Turning a rule off is stored by Playhouse rather than in either provider's settings, survives fresh CLI processes and reopening the page, and can be turned back on; the managed CLAUDE.md can't be turned off. A turned-off rule Codex reads itself, such as the working repository's AGENTS.md, still lists Codex and the page says Codex still reads it, while a rule only Playhouse shares, such as ~/.agents/AGENTS.md, reaches neither agent. Making ~/.agents/AGENTS.md available outside Playhouse writes absolute symlinks as Codex's AGENTS.md and Claude's CLAUDE.md, after which it is one Linked rule read natively by both; a repository CLAUDE.md gets a relative AGENTS.md symlink beside it. An existing file at a link path is left untouched and the request fails with already_exists without writing any link, a rule Codex has no place for can't be linked, and removing the outside link deletes only the symlinks.
    func test_rules_enable_state_and_outside_links_persist() throws {
        let working = try makeSkillRepository("rules-link-repo", skills: ["AGENTS.md": "# Working rules\n"])
        let other = try makeSkillRepository("rules-link-claude-repo", skills: ["CLAUDE.md": "# Claude-only rules\n", ".claude/rules/topic.md": "A topic rule.\n"])
        let sharedFile = skillsHome.appendingPathComponent(".agents/AGENTS.md")
        try writeRuleFile(sharedFile, "# Personal rules\n")
        try writeRuleFile(rulesManaged.appendingPathComponent("CLAUDE.md"), "# Company policy\n")
        let claudeFile = rulesClaudeConfig.appendingPathComponent("CLAUDE.md")
        try writeRuleFile(claudeFile, "Mine, in the way.\n")
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-rules-link")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Rules links", repositories: [working, other])
        let taskID = try unwrap(task["id"] as? String)
        let otherWorktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first { $0["repositoryPath"] as? String == other.path }?["worktreePath"] as? String))
        func rule(_ id: String) throws -> [String: Any]? { rulesByID(try ruleCatalog(taskID: taskID))[id] }
        try openTask(named: "Rules links")
        try openRulesPage()

        let agents = "rules-link-repo:AGENTS.md"
        _ = try waitFor("rule-toggle-\(agents)", timeout: .seconds(10))
        try assert(try hintDetail("rule-native-\(agents)") != nil, "An AGENTS.md with no CLAUDE.md beside it is read by both CLIs on their own.")
        try assert(try hintDetail("rule-linked-\(agents)") == nil, "A file nothing links to is not shown as Linked.")
        try assert(isOn(try waitFor("rule-toggle-\(agents)")), "The rule starts on.")
        try click(waitFor("rule-toggle-\(agents)"))
        try waitUntil(timeout: .milliseconds(750), "The switch flips as soon as it is clicked.") { !self.isOn(try self.waitFor("rule-toggle-\(agents)")) }
        try waitUntil(timeout: .seconds(10), "Turning a rule off is saved where a fresh CLI process reads it.") {
            ((try? rule("repo:\(working.path)#AGENTS.md")) ?? nil)?["enabled"] as? Bool == false
        }
        _ = try waitUntil(timeout: .seconds(5), "The page says Codex still reads the file itself.") { try self.hintDetail("rule-always-on-\(agents)") != nil }
        try assert(try rowProviders("rule-provider-\(agents)") == ["codex", "opencode"], "Turning it off stops Claude following it.")
        try assert(accessibleLabelOrValue(of: try rowBadge("rule-provider-\(agents)-codex-opencode")) == "Codex and OpenCode", "Codex and OpenCode still read it themselves.")
        try assert(!FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("config.toml").path), "Codex's config is not written.")
        try assert(!FileManager.default.fileExists(atPath: rulesClaudeConfig.appendingPathComponent("settings.json").path), "Claude's settings are not written.")
        try attach("A rule Codex reads itself, turned off")
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try openRulesPage()
        try waitUntil(timeout: .seconds(10), "The off state survives reopening the page.") {
            guard let toggle = try self.query("rule-toggle-\(agents)") else { return false }
            return !self.isOn(toggle)
        }
        try click(waitFor("rule-toggle-\(agents)"))
        try waitUntil(timeout: .seconds(10), "Turning it back on is saved.") {
            ((try? rule("repo:\(working.path)#AGENTS.md")) ?? nil)?["enabled"] as? Bool == true
        }

        try selectSkillsTab("Global", picker: "rules-tab-picker")
        let shared = "~/.agents/AGENTS.md"
        try click(waitFor("rule-toggle-\(shared)", timeout: .seconds(5)))
        try waitUntil(timeout: .seconds(10), "A rule only Playhouse shares reaches neither agent once off.") {
            try self.rowProviders("rule-provider-\(shared)").isEmpty
        }
        try assert(try hintDetail("rule-always-on-\(shared)") == nil, "No agent reads ~/.agents/AGENTS.md itself.")
        try click(waitFor("rule-toggle-\(shared)"))
        try waitUntil(timeout: .seconds(10), "Turning it back on shares it with Codex again.") {
            try self.rowProviders("rule-provider-\(shared)").contains("codex")
        }
        try assertCLIError(try runCLI(["rules", "disable", "--task", taskID, "--rule", "managed:claude/CLAUDE.md"], expectedStatus: 2), code: "invalid_argument")

        try clickRuleMenuItem(rule: shared, item: "rule-link-\(shared)", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-rule", title: "Create Link")
        let error = try waitFor("rules-error", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: error).contains("already exists"), "A link onto an existing file shows an error: \(accessibleLabelOrValue(of: error))")
        try attach("A blocked outside link shows its error")
        try assert(try String(contentsOf: claudeFile, encoding: .utf8) == "Mine, in the way.\n", "An existing file is left untouched.")
        let codexLink = skillsCodexHome.appendingPathComponent("AGENTS.md")
        try assert(!FileManager.default.fileExists(atPath: codexLink.path), "A blocked link writes no link at all.")
        _ = try runCLI(["rules", "delete", "--task", taskID, "--rule", "global:claude/CLAUDE.md"])

        try clickRuleMenuItem(rule: shared, item: "rule-link-\(shared)", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-rule", title: "Create Link")
        try waitUntil(timeout: .seconds(10), "A linked rule shows as Linked.") { try self.hintDetail("rule-linked-\(shared)") != nil }
        for link in [codexLink, claudeFile] {
            let destination = try FileManager.default.destinationOfSymbolicLink(atPath: link.path)
            try assert(destination.hasPrefix("/"), "A global link is absolute.")
            try assert(realPath28(destination) == realPath(sharedFile), "The link points at ~/.agents/AGENTS.md.")
        }
        try assert(try queryInside("rules-group-global", id: "rule-row-*").count == 1, "The linked files are one rule in the Global section.")
        try assert(try hintDetail("rule-shared-\(shared)") == nil,
                   "Every agent reads the linked rule itself (OpenCode reads Claude Code's global CLAUDE.md link), so Playhouse shares it with none.")
        try attach("~/.agents/AGENTS.md linked for both CLIs")

        try selectSkillsTab("Repo", picker: "rules-tab-picker")
        let otherClaude = "rules-link-claude-repo:CLAUDE.md"
        try clickRuleMenuItem(rule: otherClaude, item: "rule-link-\(otherClaude)", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-rule", title: "Create Link")
        try waitUntil(timeout: .seconds(10), "The repository CLAUDE.md shows as Linked.") { try self.hintDetail("rule-linked-\(otherClaude)") != nil }
        try assert(try FileManager.default.destinationOfSymbolicLink(atPath: otherWorktree.appendingPathComponent("AGENTS.md").path) == "CLAUDE.md",
                   "A repository link is relative, so it can be committed.")
        try attach("A repository CLAUDE.md linked as AGENTS.md")
        let topic = "rules-link-claude-repo:.claude/rules/topic.md"
        try openRuleActions(topic)
        try assert(!menuOffers("rule-link-\(topic)", title: "Make Available Outside Playhouse…"), "A rule Codex has no place for offers no link.")
        try keys("Escape")
        try assert(!FileManager.default.fileExists(atPath: otherWorktree.appendingPathComponent(".agents").path), "No link is written for it.")
        try assertCLIError(try runCLI(["rules", "link", "--task", taskID, "--rule", "repo:\(other.path)#.claude/rules/topic.md"], expectedStatus: 2), code: "invalid_argument")

        try selectSkillsTab("Global", picker: "rules-tab-picker")
        try clickRuleMenuItem(rule: shared, item: "rule-unlink-\(shared)", title: "Remove Outside Link")
        try waitUntil(timeout: .seconds(10), "Removing the link drops Linked.") { try self.hintDetail("rule-linked-\(shared)") == nil }
        try assert((try? FileManager.default.destinationOfSymbolicLink(atPath: codexLink.path)) == nil, "Removing the outside link deletes the symlinks.")
        try assert((try? FileManager.default.destinationOfSymbolicLink(atPath: claudeFile.path)) == nil, "Removing the outside link deletes Claude's symlink.")
        try assert(try String(contentsOf: sharedFile, encoding: .utf8) == "# Personal rules\n", "The rule itself stays.")
        try assertCLIError(try runCLI(["rules", "unlink", "--task", taskID, "--rule", "global:agents/AGENTS.md"], expectedStatus: 2), code: "invalid_argument")
    }

    // case-contract: test_rules_fix_with_agent_starts_task_for_problem_rules | A rule with a problem offers a Fix button on its row, which creates a task on the source task's provider whose saved prompt explains how both agents read rules and lists each rule with its problem: repository rules by repository-relative path, to be fixed in the new task's own worktree and committed and pushed, and global rules by absolute path, to be fixed in place with their folder opened as a context folder, and fixing only global rules needs no repository. The view switches to the new task's conversation, which sends that prompt once and leaves no unsent draft. A rule with no problem, the managed rule, an unknown rule, and a request without a task are rejected without opening a task.
    func test_rules_fix_with_agent_starts_task_for_problem_rules() throws {
        let repository = try makeSkillRepository("rules-fix-repo", skills: ["AGENTS.md": "# Fine rules\n", "CLAUDE.md": "# Claude notes\n@docs/missing.md\n"])
        let broken = rulesClaudeConfig.appendingPathComponent("rules/broken.md")
        try writeRuleFile(broken, "---\npaths:\n  - src/**\nThe frontmatter never closes.\n")
        try writeRuleFile(rulesManaged.appendingPathComponent("CLAUDE.md"), "# Company policy\n")
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-rules-fix")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let source = try createSkillsTask("Rules fix source", repositories: [repository], provider: "claude")
        let sourceID = try unwrap(source["id"] as? String)
        let sourceWorktree = try unwrap((source["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String)
        let tasksBefore = try boardTaskRecords().count
        try assertCLIError(try runCLI(["rules", "fix", "--task", sourceID, "--rule", "repo:\(repository.path)#AGENTS.md"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["rules", "fix", "--task", sourceID, "--rule", "managed:claude/CLAUDE.md"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["rules", "fix", "--task", sourceID, "--rule", "global:no-such-rule"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["rules", "fix", "--rule", "global:claude/rules/broken.md"], expectedStatus: 2), code: "invalid_argument")
        try assert(try boardTaskRecords().count == tasksBefore, "A rejected fix opens no task.")

        try openTask(named: "Rules fix source")
        try openRulesPage()
        _ = try waitFor("rule-fix-rules-fix-repo:CLAUDE.md", timeout: .seconds(10))
        try assert(!exists("rule-fix-rules-fix-repo:AGENTS.md"), "A rule without a problem has nothing to fix.")
        try selectSkillsTab("Global", picker: "rules-tab-picker")
        _ = try waitFor("rule-fix-~/.claude/rules/broken.md", timeout: .seconds(5))
        try attach("A broken global rule offers Fix")

        try click(waitFor("rule-fix-~/.claude/rules/broken.md"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        // A turn starts as the view switches, which slows GTK's accessibility reads (see the porting doc).
        var shownTitle = ""
        try waitUntil(timeout: .seconds(45), "The view switches to the fixing task's conversation. (\(shownTitle))") {
            shownTitle = self.accessibleLabelOrValue(of: try self.query("task-view-title"))
            return shownTitle == "Fix rule ~/.claude/rules/broken.md"
        }
        let single = try unwrap(try boardTaskRecords().first { $0["title"] as? String == "Fix rule ~/.claude/rules/broken.md" })
        try assert((single["repositoryWorktrees"] as? [Any])?.count == 0, "Fixing only global rules needs no repository.")
        try assert(((single["contextFolders"] as? [String]) ?? []).map(realPath28) == [realPath(broken.deletingLastPathComponent())],
                   "The global rule's folder is opened to the agent.")
        let singlePrompt = try unwrap(single["savedPrompt"] as? String)
        try assert(singlePrompt.contains("not tracked by Git"), "The prompt says global rules are not tracked by Git.")
        try assert(singlePrompt.contains(broken.path) || singlePrompt.contains(realPath(broken)), "A global rule is named by its absolute path.")
        try waitUntil(timeout: .seconds(20), "The fixing task sends its prompt as soon as it opens.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == singlePrompt }
        }

        try openTask(named: "Rules fix source")
        try openRulesPage()
        try click(waitFor("rule-fix-rules-fix-repo:CLAUDE.md", timeout: .seconds(10)))
        // A turn starts as the view switches, which slows GTK's accessibility reads (see the porting doc).
        shownTitle = ""
        try waitUntil(timeout: .seconds(45), "The view switches to the repository rule's fixing task. (\(shownTitle))") {
            shownTitle = self.accessibleLabelOrValue(of: try self.query("task-view-title"))
            return shownTitle == "Fix rule CLAUDE.md"
        }
        let fixing = try unwrap(try boardTaskRecords().first { $0["title"] as? String == "Fix rule CLAUDE.md" })
        let fixingID = try unwrap(fixing["id"] as? String)
        let prompt = try unwrap(fixing["savedPrompt"] as? String)
        try assert(fixing["conversationProvider"] as? String == "claude", "The fixing task uses the source task's provider.")
        try assert(prompt.contains("Codex reads AGENTS.md"), "The prompt explains how both agents read rules.")
        try assert(prompt.contains("commit and push"), "The prompt asks to commit and push.")
        try assert(prompt.contains("`CLAUDE.md` in rules-fix-repo"), "The prompt names the repository rule by its relative path.")
        try assert(prompt.contains("@docs/missing.md"), "The prompt names the problem.")
        try assert(!prompt.contains(sourceWorktree), "Repository paths are relative, so they point into the fixing task's worktree.")
        try waitUntil(timeout: .seconds(20), "The conversation sends the fixing prompt.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == prompt }
        }
        try waitUntil(timeout: .seconds(10), "The sent prompt leaves the composer, so it cannot be sent twice.") {
            (self.textOf("message-composer") ?? "").isEmpty
        }
        try attach("The rule-fixing task's conversation")
        try assert(claudeTurns(historyURL).filter { $0["userText"] as? String == prompt }.count == 1, "The fixing prompt is sent exactly once.")
        let started = try unwrap(try taskRecord(id: fixingID))
        try assert(started["hasUnsentDraft"] as? Bool == false, "The fixing task leaves no unsent draft.")
        let worktree = try unwrap((started["repositoryWorktrees"] as? [[String: Any]])?.first)
        try assert(worktree["repositoryPath"] as? String == repository.path, "The fixing task works on the rule's repository.")
        let turn = try unwrap(claudeTurns(historyURL).first { $0["userText"] as? String == prompt })
        try assert(realPath28(turn["cwd"] as? String ?? "") == realPath28(worktree["worktreePath"] as? String ?? ""), "The turn runs in the fixing task's worktree.")
        try assert(realPath28(worktree["worktreePath"] as? String ?? "") != realPath28(sourceWorktree), "The fixing task has its own worktree.")
    }

    // case-contract: test_rules_bridge_claude_launch_follows_shared_rules | A Claude turn follows the rules Claude Code does not read itself: after the task instructions, its appended system prompt carries ~/.agents/AGENTS.md with its @import of another file expanded inline, Codex's global AGENTS.md, and the AGENTS.md of the task's other repository, plus a pointer naming the globs and file of that repository's path-scoped rule; rules Claude reads itself, such as Claude's global CLAUDE.md and the working repository's CLAUDE.md and AGENTS.md, are not repeated. Because the working repository has both AGENTS.md and CLAUDE.md, --settings tells Claude Code to read both, and a rule turned off on the page is excluded for that run with claudeMdExcludes, without writing to the repository or Claude's settings. The resumed second turn carries the same rules, and turning the rule back on drops the exclusion. An untitled task's title turn is bare: its message is only the title prompt and the request, and Claude Code launches with Playhouse's one-line system prompt in place of its own (--system-prompt), no setting sources, MCP servers, slash commands or tools, in default permission mode, with no --append-system-prompt, --settings, --add-dir or --mcp-config and none of the shared rules, while that task's own turn still carries them.
    func test_rules_bridge_claude_launch_follows_shared_rules() throws {
        let repository = try makeSkillRepository("rules-claude-repo", skills: [
            "AGENTS.md": "# Repo agents\nRepo AGENTS text.\n",
            "CLAUDE.md": "# Claude repo notes\nClaude repo text.\n",
            "CLAUDE.local.md": "Local text turned off.\n",
        ])
        let extra = try makeSkillRepository("rules-claude-extra", skills: [
            "AGENTS.md": "Extra repo agents text.\n",
            ".claude/rules/extra.md": "---\npaths:\n  - \"lib/**\"\n---\n\nExtra scoped text.\n",
        ])
        try writeRuleFile(skillsHome.appendingPathComponent(".agents/AGENTS.md"), "# Personal rules\nShared global text.\n@~/notes/imported.md\n")
        try writeRuleFile(skillsHome.appendingPathComponent("notes/imported.md"), "Imported text.\n")
        try writeRuleFile(skillsCodexHome.appendingPathComponent("AGENTS.md"), "Codex global text.\n")
        try writeRuleFile(rulesClaudeConfig.appendingPathComponent("CLAUDE.md"), "Claude global text.\n")
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-rules-bridge")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Claude rules", repositories: [repository, extra], provider: "claude")
        let taskID = try unwrap(task["id"] as? String)
        let records = try unwrap(task["repositoryWorktrees"] as? [[String: Any]])
        let worktree = URL(fileURLWithPath: try unwrap(records.first { $0["repositoryPath"] as? String == repository.path }?["worktreePath"] as? String))
        let extraWorktree = URL(fileURLWithPath: try unwrap(records.first { $0["repositoryPath"] as? String == extra.path }?["worktreePath"] as? String))
        try openTask(named: "Claude rules")
        try openRulesPage()
        let local = "rules-claude-repo:CLAUDE.local.md"
        try click(waitFor("rule-toggle-\(local)", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "The local rule turns off.") { !self.isOn(try self.waitFor("rule-toggle-\(local)")) }
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-shared-rules-claude-extra:AGENTS.md")) == "Playhouse shares it with Claude and Codex.",
                   "Neither agent loads another task repository's rules on its own.")
        try attach("Rules a Claude turn will follow, with one turned off")
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try sendFromComposer("Follow the rules.")
        try waitUntil(timeout: .seconds(20), "The first message reaches Claude.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == "Follow the rules." }
        }
        let first = try unwrap(claudeTurns(historyURL).first { $0["userText"] as? String == "Follow the rules." })
        let arguments = try unwrap(first["arguments"] as? [String])
        let prompt = arguments[try unwrap(arguments.firstIndex(of: "--append-system-prompt")) + 1]
        for text in ["Shared global text.", "Imported text.", "Codex global text.", "Extra repo agents text.", "`lib/**` in rules-claude-extra:"] {
            try assert(prompt.contains(text), "\(text) reaches Claude through the system prompt.")
        }
        let extraRule = extraWorktree.appendingPathComponent(".claude/rules/extra.md")
        try assert(prompt.contains(extraRule.path) || prompt.contains(realPath(extraRule)), "The pointer names the path-scoped rule's file.")
        for text in ["Extra scoped text.", "Claude global text.", "Claude repo text.", "Repo AGENTS text.", "Local text turned off.", "@~/notes/imported.md"] {
            try assert(!prompt.contains(text), "\(text) should not be added to Claude's system prompt.")
        }
        try assert(try unwrap(prompt.range(of: "# Rules Playhouse shares with you")).lowerBound > prompt.startIndex, "Rules follow the task instructions.")
        let settings = try unwrap(try JSONSerialization.jsonObject(with: Data(arguments[try unwrap(arguments.firstIndex(of: "--settings")) + 1].utf8)) as? [String: Any])
        try assert(Set(((settings["claudeMdExcludes"] as? [String]) ?? []).map(realPath28)) == [realPath(worktree.appendingPathComponent("CLAUDE.local.md"))],
                   "The turned-off rule is excluded for this run.")
        let plugin = ((settings["pluginConfigs"] as? [String: Any])?["cc-plugin-agents-md@builtin"] as? [String: Any])?["options"] as? [String: String]
        try assert(plugin == ["instructionFiles": "claude-md-and-agents-md"], "Claude Code reads AGENTS.md alongside CLAUDE.md.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "The worktree is not written to.")
        try assert(!FileManager.default.fileExists(atPath: rulesClaudeConfig.appendingPathComponent("settings.json").path), "Claude's settings are not written.")
        try waitUntil(timeout: .seconds(30), "The first turn should settle before the next message.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }

        try openRulesPage()
        try click(waitFor("rule-toggle-\(local)"))
        try waitUntil(timeout: .seconds(10), "The local rule turns back on.") { self.isOn(try self.waitFor("rule-toggle-\(local)")) }
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try sendFromComposer("Follow them again.")
        try waitUntil(timeout: .seconds(20), "The second message reaches Claude.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == "Follow them again." }
        }
        let second = try unwrap(claudeTurns(historyURL).last { $0["userText"] as? String == "Follow them again." })
        try assert(second["resumed"] as? Bool == true, "The second turn resumes the Claude session.")
        let resumed = try unwrap(second["arguments"] as? [String])
        try assert(resumed[try unwrap(resumed.firstIndex(of: "--append-system-prompt")) + 1].contains("Shared global text."), "A resumed turn carries the same rules.")
        let resumedSettings = try unwrap(try JSONSerialization.jsonObject(with: Data(resumed[try unwrap(resumed.firstIndex(of: "--settings")) + 1].utf8)) as? [String: Any])
        try assert(resumedSettings["claudeMdExcludes"] == nil, "Turning the rule back on drops the exclusion.")

        // An untitled task's title turn is bare: only a one-line system prompt, the title prompt and the request.
        try waitUntil(timeout: .seconds(30), "The second turn should settle before the next task.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }
        try click(waitFor("back-to-board-button"))
        // A task with explicit roots names itself from its launch workspace, which carries the shared rules.
        let untitled = try cli([
            "task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.",
            "--root", repository.path, "--root", extra.path, "--provider", "claude",
        ])
        let untitledID = try unwrap(untitled["id"] as? String)
        try openTask(named: "Untitled task")
        try sendFromComposer("Name this task.")
        try waitUntil(timeout: .seconds(20), "The untitled task is named by its title turn.") {
            (try? self.taskRecord(id: untitledID)?["title"] as? String) == "Generated Claude title"
        }
        var turns: [[String: Any]] = []
        try waitUntil(timeout: .seconds(20), "The task's own message reaches Claude.") {
            turns = self.claudeTurns(historyURL)
            return turns.contains { $0["userText"] as? String == "Name this task." }
        }
        let titleTurn = try unwrap(turns.last { ($0["userText"] as? String)?.hasPrefix("Write a concise task title") == true }, "title turn")
        try assert(titleTurn["userText"] as? String == "Write a concise task title of at most 8 words for this request. Return only the title:\n\nName this task.",
                   "The title turn's message is only the title prompt and the request.")
        let titleArguments = try unwrap(titleTurn["arguments"] as? [String], "title turn arguments")
        func value(_ flag: String) -> String? {
            titleArguments.firstIndex(of: flag).flatMap { titleArguments.indices.contains($0 + 1) ? titleArguments[$0 + 1] : nil }
        }
        try assert(value("--system-prompt") == "Follow the instruction in the user's message.", "Playhouse's one-line system prompt replaces Claude Code's own.")
        try assert(value("--setting-sources") == "", "No setting sources load.")
        try assert(value("--tools") == "", "No tools load.")
        try assert(value("--permission-mode") == "default", "Plan mode would add its own instructions.")
        for flag in ["--strict-mcp-config", "--disable-slash-commands"] { try assert(titleArguments.contains(flag), "The title turn passes \(flag).") }
        for flag in ["--append-system-prompt", "--settings", "--add-dir", "--mcp-config"] {
            try assert(!titleArguments.contains(flag), "The title turn carries no \(flag).")
        }
        for text in ["Shared global text.", "Imported text.", "Codex global text.", "Extra repo agents text.", "# Rules Playhouse shares with you"] {
            try assert(!titleArguments.contains { $0.contains(text) }, "\(text) stays out of the title turn.")
        }
        let named = try unwrap(turns.last { $0["userText"] as? String == "Name this task." }?["arguments"] as? [String], "task turn arguments")
        try assert(named[try unwrap(named.firstIndex(of: "--append-system-prompt")) + 1].contains("Shared global text."),
                   "The task's own turn still follows the rules.")
    }

    // case-contract: test_rules_bridge_codex_thread_follows_claude_rules | A Codex turn follows the rules Codex does not read itself: after the task instructions, the thread starts with developer instructions carrying ~/.agents/AGENTS.md, Claude's global CLAUDE.md, and the working repository's CLAUDE.md and always-on .claude/rules files, with CLAUDE.md's @AGENTS.md import left out because Codex already reads that file, and each path-scoped rule as a pointer naming its globs and file rather than its text. The working repository's AGENTS.md and Codex's global AGENTS.md are not repeated, a rule turned off on the page is left out, and Codex's config.toml is not written. A thread resumed on a fresh app-server gets the same rules. An untitled task's title thread is bare: Codex starts it with Playhouse's one-line system prompt as its base instructions, none of the shared rules or any developer instructions, a read-only sandbox, and a config that turns off AGENTS.md project docs, the skills list, the permission, apps, environment and collaboration-mode instructions, and the shell, exec, multi-agent, apps, plugins and hooks features, with no MCP servers passed, while that task's own thread still carries the rules.
    func test_rules_bridge_codex_thread_follows_claude_rules() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let historyURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable) + ".history")
        let repository = try makeSkillRepository("rules-codex-repo", skills: [
            "AGENTS.md": "Repo AGENTS text for Codex.\n",
            "CLAUDE.md": "# Claude repo notes\n@AGENTS.md\nClaude repo text for Codex.\n",
            ".claude/rules/testing.md": "Always run tests.\n",
            ".claude/rules/api.md": "---\npaths:\n  - \"src/api/**\"\n---\n\nAPI rule text.\n",
            ".claude/rules/off.md": "Turned off text.\n",
        ])
        try writeRuleFile(skillsHome.appendingPathComponent(".agents/AGENTS.md"), "Shared global text for Codex.\n")
        try writeRuleFile(rulesClaudeConfig.appendingPathComponent("CLAUDE.md"), "Claude global text for Codex.\n")
        try writeRuleFile(skillsCodexHome.appendingPathComponent("AGENTS.md"), "Codex global native text.\n")
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-rules-codex")
        // Its own daemon, so restarting it below leaves the UI runner's shared one alone.
        let daemonEnvironment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).rules-codex-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)
        let task = try createSkillsTask("Codex rules", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String)
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String))
        func history() -> [String: Any] { codexFixtureHistory(historyURL) }
        func answerQuestionIfAsked() throws {
            guard (try? waitFor("ai-question-form-title", timeout: .seconds(10))) != nil else { return }
            try selectQuestionOption("Blue")
            try typeIntoField("ai-question-answer-token", text: "fixture-secret")
            try click(waitFor("submit-ai-answers-button"))
        }

        try openTask(named: "Codex rules")
        try openRulesPage()
        let off = "rules-codex-repo:.claude/rules/off.md"
        try click(waitFor("rule-toggle-\(off)", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(10), "The rule turns off.") { !self.isOn(try self.waitFor("rule-toggle-\(off)")) }
        try assert(accessibleLabelOrValue(of: try hintDetail("rule-shared-rules-codex-repo:CLAUDE.md")) == "Playhouse shares it with Codex.",
                   "Codex doesn't read CLAUDE.md on its own, so Playhouse shares it.")
        try attach("Rules a Codex turn will follow, with one turned off")
        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
        try sendFromComposer("Follow the rules.")
        try waitUntil(timeout: .seconds(20), "The first message reaches Codex.") { history()["userMessage"] as? String == "Follow the rules." }
        let instructions = try unwrap(history()["threadStartDeveloperInstructions"] as? String)
        for text in ["Shared global text for Codex.", "Claude global text for Codex.", "Claude repo text for Codex.", "Always run tests.", "`src/api/**` in rules-codex-repo:"] {
            try assert(instructions.contains(text), "\(text) reaches Codex through the thread's developer instructions.")
        }
        let apiRule = worktree.appendingPathComponent(".claude/rules/api.md")
        try assert(instructions.contains(apiRule.path) || instructions.contains(realPath(apiRule)), "The pointer names the path-scoped rule's file.")
        for text in ["API rule text.", "Repo AGENTS text for Codex.", "Codex global native text.", "Turned off text.", "@AGENTS.md"] {
            try assert(!instructions.contains(text), "\(text) should not be added to Codex's instructions.")
        }
        let rulesStart = try unwrap(instructions.range(of: "# Rules Playhouse shares with you"))
        try assert(rulesStart.lowerBound > instructions.startIndex, "Rules follow the task instructions.")
        try assert(!FileManager.default.fileExists(atPath: skillsCodexHome.appendingPathComponent("config.toml").path), "Codex's config.toml is not written.")
        try answerQuestionIfAsked()
        try waitUntil(timeout: .seconds(30), "The first turn should settle before the next message.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }

        // Stopping the bridge daemon also ends its app-server; the next send resumes the thread on a fresh one.
        let daemonPID = try unwrap(try cli(["status"], extraEnvironment: daemonEnvironment)["processID"] as? Int)
        try assert(kill(pid_t(daemonPID), SIGKILL) == 0, "The bridge daemon should stop so its Codex app-server restarts.")
        try waitUntil(timeout: .seconds(10), "The stopped daemon should exit.") { kill(pid_t(daemonPID), 0) != 0 }
        try sendFromComposer("Follow them again.")
        try waitUntil(timeout: .seconds(20), "The second message reaches Codex.") { history()["userMessage"] as? String == "Follow them again." }
        let resumedAll = try unwrap(history()["threadResumeDeveloperInstructions"] as? [Any])
        let resumed = try unwrap(resumedAll.last as? String)
        let resumedStart = try unwrap(resumed.range(of: "# Rules Playhouse shares with you"))
        try assert(String(resumed[resumedStart.lowerBound...]) == String(instructions[rulesStart.lowerBound...]), "The resumed thread gets the same rules.")
        try answerQuestionIfAsked()

        // An untitled task's title thread is bare: a one-line system prompt in place of Codex's base
        // instructions, none of these rules, and AGENTS.md, skills and tools turned off.
        try waitUntil(timeout: .seconds(30), "The second turn should settle before the next task.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }
        // A `-title-` fixture gives each app-server process its own thread ID, as Codex does, since
        // the title thread runs in its own process beside the task's.
        let titleFixture = dataDirectory.appendingPathComponent("codex-fixture-rules-title-success")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: titleFixture)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: titleFixture.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let threadStartsURL = URL(fileURLWithPath: titleFixture.path + ".thread-starts")
        func threadStarts() -> [[String: Any]] {
            ((try? String(contentsOf: threadStartsURL, encoding: .utf8)) ?? "").split(separator: "\n")
                .compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        }
        let startsBefore = threadStarts().count
        try click(waitFor("back-to-board-button"))
        // A task with explicit roots names itself from its launch workspace, which carries the shared rules.
        let untitled = try cli([
            "task", "create", "--title", "Untitled task", "--prompt", "Fixture task description.", "--root", repository.path,
        ])
        let untitledID = try unwrap(untitled["id"] as? String)
        _ = try cli(["conversation", "send", untitledID, "--message", "Name this task."],
                    extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": titleFixture.path])
        try waitUntil(timeout: .seconds(20), "The untitled task is named by its title thread.") {
            (try? self.taskRecord(id: untitledID)?["title"] as? String) == "Generated fixture title"
        }
        // The task's own thread starts after its title, so wait for it past the earlier tasks' threads.
        var starts: [[String: Any]] = []
        try waitUntil(timeout: .seconds(20), "The untitled task starts its own thread.") {
            starts = Array(threadStarts().dropFirst(startsBefore))
            return starts.contains { $0["baseInstructions"] is NSNull }
        }
        let barePrompt = "Follow the instruction in the user's message."
        let titleThread = try unwrap(starts.last { $0["baseInstructions"] as? String == barePrompt }, "The title thread starts with the bare system prompt.")
        try assert(titleThread["developerInstructions"] is NSNull, "No Playhouse instructions or shared rules reach the title thread.")
        try assert(titleThread["sandbox"] as? String == "read-only", "The title thread is read-only.")
        let titleConfig = try unwrap(titleThread["config"] as? [String: Any], "title thread config")
        try assert(titleConfig["project_doc_max_bytes"] as? Int == 0, "AGENTS.md project docs are off.")
        try assert((titleConfig["skills"] as? [String: Any])?["include_instructions"] as? Bool == false, "The skills list is off.")
        try assert(titleConfig["mcp_servers"] == nil, "No MCP servers are passed.")
        for key in ["include_permissions_instructions", "include_apps_instructions", "include_environment_context", "include_collaboration_mode_instructions"] {
            try assert(titleConfig[key] as? Bool == false, "\(key) is off.")
        }
        let titleFeatures = try unwrap(titleConfig["features"] as? [String: Any], "title thread features")
        for feature in ["shell_tool", "unified_exec", "multi_agent", "apps", "plugins", "hooks"] {
            try assert(titleFeatures[feature] as? Bool == false, "The \(feature) feature is off.")
        }
        let taskThread = try unwrap(starts.last { $0["baseInstructions"] is NSNull }, "task thread start")
        try assert((taskThread["developerInstructions"] as? String)?.contains("Shared global text for Codex.") == true,
                   "The task's own thread still follows the rules.")
    }
}

extension LinuxUIFixture {
    static let cases28: [String: LinuxUICase] = [
        "test_mentions_menu_lists_expands_and_remembers_recent": { try $0.test_mentions_menu_lists_expands_and_remembers_recent() },
        "test_rules_catalog_lists_repo_global_and_managed_rules": { try $0.test_rules_catalog_lists_repo_global_and_managed_rules() },
        "test_rules_create_update_and_delete_on_disk": { try $0.test_rules_create_update_and_delete_on_disk() },
        "test_rules_enable_state_and_outside_links_persist": { try $0.test_rules_enable_state_and_outside_links_persist() },
        "test_rules_fix_with_agent_starts_task_for_problem_rules": { try $0.test_rules_fix_with_agent_starts_task_for_problem_rules() },
        "test_rules_bridge_claude_launch_follows_shared_rules": { try $0.test_rules_bridge_claude_launch_follows_shared_rules() },
        "test_rules_bridge_codex_thread_follows_claude_rules": { try $0.test_rules_bridge_codex_thread_follows_claude_rules() },
    ]
}
