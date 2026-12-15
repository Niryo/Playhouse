import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases29.swift.
extension LinuxUIFixture {
    // case-contract: test_mcp_catalog_lists_repo_global_and_managed_servers | The Skills page, titled Skills, Rules & MCP, switches to its MCP list with a Skills | Rules | MCP picker. MCP lists, in one sectioned list whose Repo, Global and Managed anchors scroll it to their sections, each task repository's servers from its worktree's .mcp.json and .codex/config.toml (keyed by the source repository and the server's name), the user's global servers from Claude Code's ~/.claude.json and Codex's config.toml, and the organization's managed-mcp.json. Each server row shows only its name led by one icon for the agents that start it in Playhouse sessions (the Claude logo for Claude only, the Codex logo for Codex only, a green check for every agent, and an outlined check naming the agents for some, such as Codex and OpenCode, which Playhouse passes nothing and which uses only the skills, rules and MCP servers it finds itself in the task's working folder and home folder), without hovering, and its other details show in a hint left of the row while the pointer rests on it, which carries no provider icon: each server shows its command or URL and only the names of its environment variables and headers, never their values, and names the agents that start it on their own and the ones Playhouse passes it to: a .mcp.json server is Claude's own and passed to Codex, a server defined the same way in both global files is one entry both CLIs start, a server only one CLI defines is passed to the other, an SSE server or one with a working folder reaches only the agent that can run it with the reason shown, a server Codex's config.toml turns off reaches neither, a server written inline in config.toml is listed but not editable, two global definitions that differ are flagged as a conflict, and the managed server is Claude's only and read-only. A repository without servers shows an empty state and an unreadable configuration file is reported. Reading a server returns its full definition, and an unknown server is not_found.
    func test_mcp_catalog_lists_repo_global_and_managed_servers() throws {
        let working = try makeSkillRepository("mcp-catalog-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"repo-docs": {"type": "stdio", "command": "node", "args": ["docs.js"], "env": {"DOCS_TOKEN": "${DOCS_TOKEN}", "DOCS_MODE": "secret-mode-value"}}, "repo-sse": {"type": "sse", "url": "https://sse.example.com/mcp"}}}"#,
            ".codex/config.toml": "[mcp_servers.repo-codex]\ncommand = \"python3\"\nargs = [\"serve.py\"]\n",
        ])
        let other = try makeSkillRepository("mcp-other-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"other-api": {"type": "http", "url": "https://api.example.com/mcp", "headers": {"Authorization": "Bearer ${API_TOKEN}"}}}}"#,
            ".codex/config.toml": "[mcp_servers.broken\ncommand = \n",
        ])
        let empty = try makeSkillRepository("mcp-empty-repo", skills: [:])
        try writeMcpJSON(mcpClaudeState, ["numStartups": 5, "mcpServers": [
            "shared": ["type": "stdio", "command": "npx", "args": ["-y", "shared-server"], "env": [:]],
            "claude-only": ["type": "http", "url": "https://claude.example.com/mcp", "headers": ["X-Team": "core-secret-team"]],
            "clash": ["type": "stdio", "command": "clash-a", "args": [], "env": [:]],
        ]])
        try writeRuleFile(mcpCodexConfig, [
            "model = \"gpt-6-luna\"", "",
            "[mcp_servers]", "inline-tool = { command = \"inline-tool\" }", "",
            "[mcp_servers.shared]", "command = \"npx\"", "args = [\"-y\", \"shared-server\"]", "",
            "[mcp_servers.codex-only]", "command = \"uvx\"", "args = [\"codex-tool\"]", "env_vars = [\"CODEX_TOOL_KEY\"]", "",
            "[mcp_servers.clash]", "command = \"clash-b\"", "",
            "[mcp_servers.folder-tool]", "command = \"./tool\"", "cwd = \".\"", "",
            "[mcp_servers.off-tool]", "command = \"off-tool\"", "enabled = false", "",
        ].joined(separator: "\n"))
        try writeMcpJSON(mcpManaged, ["mcpServers": ["company": ["type": "http", "url": "https://mcp.company.example/mcp"]]])
        try installClaudeFixtureExecutable(named: "claude-fixture-mcp-catalog")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("MCP catalog", repositories: [working, other, empty])
        let taskID = try unwrap(task["id"] as? String, "task ID")
        try openTask(named: "MCP catalog")
        try openMcpPage()

        for name in ["mcp-catalog-repo", "mcp-other-repo", "mcp-empty-repo"] {
            _ = try waitFor("mcp-repo-section-\(name)", timeout: .seconds(10))
        }
        try assert(exists("mcp-empty-mcp-empty-repo"), "A repository without servers shows an empty state.")
        try assert(exists("mcp-file-problem"), "An unreadable config file is reported.")
        try assert(accessibleLabelOrValue(of: try query("mcp-file-problem")).contains(".codex/config.toml"), "The problem names .codex/config.toml.")
        let docs = "mcp-catalog-repo:repo-docs"
        try assert(exists("mcp-row-\(docs)"), "\(docs) is listed.")
        for detail in ["mcp-summary-\(docs)", "mcp-env-\(docs)", "mcp-shared-\(docs)"] {
            try assert(!exists(detail), "A server row shows only its name and agents until the pointer rests on it (\(detail)).")
        }
        try assert(!exists("name:node docs.js"), "The server's command waits for its hint.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-summary-\(docs)")) == "node docs.js", "A server shows its command.")
        try revealMcpHint(docs)
        try attach("Resting on a server shows its details in a hint", elementID: "mcp-hint-\(docs)")
        try assert(try revealMcpHint(docs).right < (try waitFor("mcp-row-\(docs)")).midX, "The hint shows left of the row.")
        try attach("Resting on a server shows its details in a hint left of the modal")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-env-\(docs)")) == "Environment: DOCS_MODE, DOCS_TOKEN",
                   "Only the names of its environment variables are shown.")
        try assert(!(try showsText(containing: "secret-mode-value")), "Values are never shown.")
        try assert(try rowProviders("mcp-provider-\(docs)") == ["claude", "codex"], "The agents that start it show on its row; OpenCode reads only its own opencode.json.")
        try assert(try rowBadge("mcp-provider-\(docs)-claude-codex")?.label == "Claude and Codex", "An outlined check names the agents that start it.")
        try revealMcpHint(docs)
        try assert(try queryInside("mcp-hint-\(docs)", id: "mcp-provider-*").isEmpty, "The agents show on the row, not in the hint.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-\(docs)")) == "Playhouse passes it to Codex.", ".mcp.json is Claude's own.")
        let sse = "mcp-catalog-repo:repo-sse"
        try assert(try rowProviders("mcp-provider-\(sse)") == ["claude"], "Codex can't run an SSE server.")
        try assert(try rowBadge("mcp-provider-\(sse)-claude")?.label == "Claude only", "A Claude-only server shows the Claude logo.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-limitation-\(sse)")).contains("SSE"), "The SSE limitation is explained.")
        try assert(exists("mcp-row-mcp-catalog-repo:repo-codex"), "The worktree's .codex/config.toml servers are listed.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-mcp-other-repo:other-api")) == "Playhouse passes it to Claude and Codex.",
                   "Neither agent reads another task repository's servers on its own.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-env-mcp-other-repo:other-api")) == "Headers: Authorization", "Only header names show.")
        try assertSkillsModalLayout(search: "mcp-search", newButton: "new-mcp-server-button", anchors: "mcp-tab-picker")
        try assertRowFitsSkillsModal("mcp-row-\(docs)", name: "mcp-name-\(docs)")
        try restPointerOffList(hints: "mcp-hint-")
        try attach("MCP list with each repository's servers")
        try attach("MCP rows led by one provider icon in the narrow modal", elementID: "skills-page")
        try typeIntoField("mcp-search", text: "docs.js")
        try waitForAbsence("mcp-row-\(sse)", timeout: .seconds(5))
        try assert(exists("mcp-row-\(docs)"), "Search keeps a server whose command matches.")
        try assert(accessibleLabelOrValue(of: try query("mcp-empty-mcp-other-repo")) == "No matching servers.",
                   "A repository with servers but no match shows its empty state.")
        try assert(accessibleLabelOrValue(of: try query("mcp-empty-mcp-empty-repo")) == "No MCP servers in mcp-empty-repo.",
                   "A repository without servers still says so while searching.")
        try attach("MCP search keeps the matching server")
        try replaceText(in: waitFor("mcp-search"), with: "REPO-CODEX")
        _ = try waitFor("mcp-row-mcp-catalog-repo:repo-codex", timeout: .seconds(5))
        try waitForAbsence("mcp-row-\(docs)", timeout: .seconds(5))
        try replaceText(in: waitFor("mcp-search"), with: "no-server-matches-this")
        try waitUntil(timeout: .seconds(5), "A search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-empty-mcp-catalog-repo")) == "No matching servers."
        }
        try attach("MCP search with no matching server")
        try replaceText(in: waitFor("mcp-search"), with: "")
        _ = try waitFor("mcp-row-\(sse)", timeout: .seconds(5))
        try assert(!exists("mcp-empty-mcp-other-repo"), "Clearing the search removes the empty state.")

        try jumpToSection("Global", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-row-shared", timeout: .seconds(5))
        try assert(isListed("mcp-row-shared", inSection: "mcp-group-global"), "The Global anchor's section lists the global servers.")
        try assert(!isListed("mcp-row-\(docs)", inSection: "mcp-group-global"), "Repository servers stay in the Repo section.")
        try assert(isListed("mcp-row-\(docs)", inSection: "mcp-group-repo"), "Jumping keeps the Repo section in the list.")
        try typeIntoField("mcp-search", text: "shared-server")
        try waitForAbsence("mcp-row-claude-only", timeout: .seconds(5))
        try assert(exists("mcp-row-shared"), "The global server whose command matches stays.")
        try replaceText(in: waitFor("mcp-search"), with: "no-server-matches-this")
        try waitUntil(timeout: .seconds(5), "A Global search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-empty-global")) == "No matching servers."
        }
        try replaceText(in: waitFor("mcp-search"), with: "")
        _ = try waitFor("mcp-row-claude-only", timeout: .seconds(5))
        try assert(try hintDetail("mcp-native-shared") != nil, "A server both global files define the same way is one entry both CLIs start.")
        // The same hint, still open, names the agent Playhouse passes it to.
        try assert(!exists("mcp-shared-shared"), "Claude Code and Codex each read it themselves, and Playhouse passes OpenCode nothing.")
        try assert(exists("mcp-conflict-clash"), "Two global definitions that differ are a conflict.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-issue-clash")).contains("differently"), "The conflict is explained.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-claude-only")) == "Playhouse passes it to Codex.", "claude-only is passed to Codex.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-codex-only")) == "Playhouse passes it to Claude.", "codex-only is passed to Claude.")
        try assert(!(try rowProviders("mcp-provider-folder-tool")).contains("claude"), "Claude Code can't run a server with a working folder.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-limitation-folder-tool")).contains("working folder"), "The working folder limitation is explained.")
        try assert(try rowProviders("mcp-provider-off-tool") == [], "A server Codex's config turns off reaches neither agent.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-limitation-off-tool")).contains("enabled = false"), "The off limitation is explained.")
        try assert(exists("mcp-row-inline-tool"), "An inline config.toml server is listed.")
        try attach("MCP Global section")
        // The inline server is last on a long list, below the visible part of the page.
        try assert(try scrollFullyIntoView("mcp-row-inline-tool", in: "mcp-list"), "The inline server scrolls into view.")
        try assert(try openPanel("mcp-editor-panel", with: waitFor("mcp-row-inline-tool")), "An inline server opens to read.")
        try assert(!exists("mcp-editor-save"), "An inline config.toml server opens without Save.")
        try assert(accessibleLabelOrValue(of: try query("mcp-editor-read-only")).contains("inline"), "The editor says why it is read-only.")
        try attach("An inline config.toml server opens read-only")
        try click(waitFor("mcp-editor-cancel"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(5))
        try pointAndClick("mcp-actions-inline-tool", timeout: .seconds(5))
        let view = try menuItem("mcp-edit-inline-tool", title: "View…")
        try assert(view.name == "View…" || view.label == "View…", "An inline server offers View rather than Edit: \(view)")
        try assert(!exists("name:Delete…") && !exists("name:Make Available Outside Playhouse…"), "An inline server offers no Delete or link.")
        try keys("Escape")

        try selectSkillsTab("Managed", picker: "mcp-tab-picker")
        let managed = "managed:company"
        _ = try waitFor("mcp-row-\(managed)", timeout: .seconds(5))
        try assert(isListed("mcp-row-\(managed)", inSection: "mcp-group-managed"), "The managed server is in the Managed section.")
        try assert(try rowProviders("mcp-provider-\(managed)") == ["claude"], "The managed server is Claude's only.")
        try assert(!exists("mcp-toggle-\(managed)"), "The managed server can't be turned off.")
        try attach("MCP Managed section")

        let byID = mcpServersByID(try mcpCatalog(taskID: taskID))
        try assert(byID["repo:\(working.path)#repo-docs"]?["nativeProviders"] as? [String] == ["claude"], "repo-docs is Claude's own.")
        try assert(byID["global:shared"]?["availableOutsidePlayhouse"] as? Bool == true, "shared is available outside Playhouse.")
        try assert(((byID["global:inline-tool"]?["locations"] as? [[String: Any]])?.first)?["editable"] as? Bool == false,
                   "An inline config.toml server is not editable.")
        try assert(byID["managed:company"]?["editable"] as? Bool == false, "The managed server is not editable.")
        let detail = try unwrap(try runCLI(["mcp", "get", "--task", taskID, "--server", "global:claude-only"])["result"] as? [String: Any], "mcp get result")
        try assert((detail["config"] as? [String: Any])?["headers"] as? [String: String] == ["X-Team": "core-secret-team"], "Reading a server returns its full definition.")
        try assertCLIError(try runCLI(["mcp", "get", "--task", taskID, "--server", "global:no-such-server"], expectedStatus: 3), code: "not_found")

        try click(waitFor("skills-back-button"))
        try waitForAbsence("skills-page", timeout: .seconds(5))
    }

    // case-contract: test_mcp_create_update_and_delete_in_both_configs | New Server writes a global server straight into both Claude Code's ~/.claude.json mcpServers and Codex's config.toml [mcp_servers] table, with ${NAME} environment references written as Codex env_vars and every other setting, comment and server in both files kept; a repository server goes into the chosen task worktree's .mcp.json and the source checkout is left alone. An invalid name, a missing command, an SSE server, a URL that is not http, an environment reference Codex can't pass through, the managed scope, and an existing name are rejected with nothing written. Clicking a server opens its editor, and saving rewrites it in every file that defines it while keeping each provider's own keys, such as Codex's startup_timeout_sec and Claude's oauth; an invalid edit and an edit to a server written inline in config.toml are rejected while keeping the files. Deleting a server removes it from every file that defines it, and every change is visible to a fresh CLI process and on the page. Right after a create closes its panel, one click on New Server opens it again.
    func test_mcp_create_update_and_delete_in_both_configs() throws {
        let repository = try makeSkillRepository("mcp-manage-repo", skills: [:])
        try writeMcpJSON(mcpClaudeState, ["numStartups": 7, "mcpServers": [
            "legacy": ["type": "http", "url": "https://legacy.example.com/mcp", "oauth": ["clientId": "abc"]],
        ]])
        try writeRuleFile(mcpCodexConfig, [
            "# my settings", "model = \"gpt-6-luna\"", "",
            "[mcp_servers]", "inline-tool = { command = \"inline-tool\" }", "",
            "[mcp_servers.legacy]", "url = \"https://legacy.example.com/mcp\"", "startup_timeout_sec = 45", "",
            "[profiles.fast]", "model = \"gpt-6-mini\"", "",
        ].joined(separator: "\n"))
        try writeMcpJSON(mcpManaged, ["mcpServers": ["company": ["type": "http", "url": "https://mcp.company.example/mcp"]]])
        try installClaudeFixtureExecutable(named: "claude-fixture-mcp-manage")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("MCP manage", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String, "task ID")
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "worktree"))
        try openTask(named: "MCP manage")
        try openMcpPage()
        func claudeServers() throws -> [String: Any]? { try readMcpJSON(mcpClaudeState)["mcpServers"] as? [String: Any] }

        try assert(try openPanel("mcp-editor-panel", with: waitFor("new-mcp-server-button")), "New Server opens its panel.")
        try assert(try waitFor("mcp-editor-panel").width <= (try waitFor("skills-page")).width + 1, "The New Server panel fits the narrow modal.")
        try typeIntoField("mcp-editor-name", text: "bad name")
        try typeIntoField("mcp-editor-command", text: "npx")
        try click(waitFor("mcp-editor-save"))
        _ = try waitFor("mcp-editor-error", timeout: .seconds(5))
        try assert(try claudeServers()?["bad name"] == nil, "A rejected server writes nothing.")
        try attach("New Server rejects an invalid name")
        try replaceText(in: waitFor("mcp-editor-name"), with: "notes")
        try replaceText(in: waitFor("mcp-editor-command"), with: "")
        try click(waitFor("mcp-editor-save"))
        try waitUntil(timeout: .seconds(5), "A missing command is rejected in the panel.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-editor-error")).contains("command")
        }
        try assert(try claudeServers()?["notes"] == nil, "A rejected server writes nothing.")
        try replaceText(in: waitFor("mcp-editor-command"), with: "npx")
        try typeEditorLines(into: "mcp-editor-args", text: "-y\nnotes-server")
        try typeEditorLines(into: "mcp-editor-env", text: "NOTES_TOKEN=${NOTES_TOKEN}\nMODE=fast")
        try assert(accessibleLabelOrValue(of: try query("mcp-editor-target")).contains("config.toml"), "A global server is saved for both CLIs.")
        try attach("New Server panel for a global local command")
        try click(waitFor("mcp-editor-save"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(10))
        _ = try waitFor("mcp-row-notes", timeout: .seconds(10))
        try assert(isListed("mcp-row-notes", inSection: "mcp-group-global"), "The new global server shows in the Global section.")
        try assert(try hintDetail("mcp-native-notes") != nil, "A new global server is in both CLIs' configuration.")
        let state = try readMcpJSON(mcpClaudeState)
        let notes = try unwrap((state["mcpServers"] as? [String: Any])?["notes"] as? [String: Any], "notes in ~/.claude.json")
        try assert(notes["command"] as? String == "npx", "The command is written.")
        try assert(notes["args"] as? [String] == ["-y", "notes-server"], "The arguments are written: \(notes)")
        try assert(notes["env"] as? [String: String] == ["NOTES_TOKEN": "${NOTES_TOKEN}", "MODE": "fast"], "The environment is written: \(notes)")
        try assert(state["numStartups"] as? Int == 7, "Claude Code's other state is kept.")
        let codexText = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        for line in ["# my settings", "[mcp_servers.notes]", "command = \"npx\"", "args = [\"-y\", \"notes-server\"]", "env_vars = [\"NOTES_TOKEN\"]",
                     "[mcp_servers.notes.env]", "MODE = \"fast\"", "[profiles.fast]"] {
            try assert(codexText.contains(line), "Codex's config.toml has \(line).")
        }
        try attach("A new global server both CLIs start")

        try typeIntoField("mcp-search", text: "no-server-matches-this")
        try waitUntil(timeout: .seconds(5), "A search with no match shows its empty state.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-empty-global")) == "No matching servers."
        }
        try assert(try openPanel("mcp-editor-panel", with: waitFor("new-mcp-server-button")), "One click on New Server opens it again.")
        try click(waitFor("mcp-editor-scope"))
        try hover(openMenuItem("mcp-manage-repo"))
        try click(openMenuItem("mcp-manage-repo"))
        try waitUntil(timeout: .seconds(5), "Choosing the repository changes the save destination.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-editor-target")).contains(".mcp.json")
        }
        try moveMouseAway()
        try selectSkillsTab("Remote HTTP", picker: "mcp-editor-kind")
        try typeIntoField("mcp-editor-name", text: "repo-search")
        try typeIntoField("mcp-editor-url", text: "https://search.example.com/mcp")
        try assert(accessibleLabelOrValue(of: try query("mcp-editor-target")).contains(".mcp.json"), "A repository server is saved in .mcp.json.")
        try click(waitFor("mcp-editor-save"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(10))
        _ = try waitFor("mcp-row-mcp-manage-repo:repo-search", timeout: .seconds(10))
        try assert(isListed("mcp-row-mcp-manage-repo:repo-search", inSection: "mcp-group-repo"),
                   "The repository server shows in the Repo section: creating a server clears a search that would hide it.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-mcp-manage-repo:repo-search")) == "Playhouse passes it to Codex.", "A .mcp.json server is passed to Codex.")
        let projectJSON = try readMcpJSON(worktree.appendingPathComponent(".mcp.json"))
        try assert(((projectJSON["mcpServers"] as? [String: Any])?["repo-search"] as? [String: Any])?["url"] as? String == "https://search.example.com/mcp",
                   "The worktree's .mcp.json has the server.")
        try assert(!FileManager.default.fileExists(atPath: repository.appendingPathComponent(".mcp.json").path), "The source checkout is left alone.")

        let beforeRejected = (try String(contentsOf: mcpClaudeState, encoding: .utf8), try String(contentsOf: mcpCodexConfig, encoding: .utf8))
        for arguments in [
            ["--scope", "global", "--name", "no-command", "--command", ""],
            ["--scope", "global", "--name", "events", "--config-json", #"{"transport": "sse", "url": "https://sse.example.com"}"#],
            ["--scope", "global", "--name", "ftp-server", "--url", "ftp://files.example.com"],
            ["--scope", "global", "--name", "renamed-env", "--command", "npx", "--env", "TOKEN=${OTHER_TOKEN}"],
            ["--scope", "managed", "--name", "company-two", "--command", "npx"],
        ] {
            try assertCLIError(try runCLI(["mcp", "create", "--task", taskID] + arguments, expectedStatus: 2), code: "invalid_argument")
        }
        try assertCLIError(try runCLI(["mcp", "create", "--task", taskID, "--scope", "global", "--name", "notes", "--command", "npx"], expectedStatus: 1), code: "already_exists")
        try assert(try String(contentsOf: mcpClaudeState, encoding: .utf8) == beforeRejected.0, "A rejected server writes nothing to Claude Code's file.")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeRejected.1, "A rejected server writes nothing to Codex's file.")

        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try assert(try openPanel("mcp-editor-panel", with: waitFor("mcp-row-legacy")), "Clicking a server opens its editor.")
        try assert(try waitFor("mcp-editor-url").text == "https://legacy.example.com/mcp", "The editor opens the server's definition.")
        try replaceText(in: waitFor("mcp-editor-url"), with: "ftp://legacy.example.com")
        try click(waitFor("mcp-editor-save"))
        _ = try waitFor("mcp-editor-error", timeout: .seconds(5))
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8).contains("url = \"https://legacy.example.com/mcp\""), "A rejected edit keeps the files.")
        try replaceText(in: waitFor("mcp-editor-url"), with: "https://legacy.example.com/v2")
        try attach("Editing a global server")
        try click(waitFor("mcp-editor-save"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The page shows the edited URL.") {
            self.accessibleLabelOrValue(of: try self.hintDetail("mcp-summary-legacy")) == "https://legacy.example.com/v2"
        }
        let legacy = try unwrap(try claudeServers()?["legacy"] as? [String: Any], "legacy in ~/.claude.json")
        try assert(legacy["url"] as? String == "https://legacy.example.com/v2", "An edit reaches Claude Code's file.")
        try assert(legacy["oauth"] as? [String: String] == ["clientId": "abc"], "Claude's own keys are kept.")
        let editedCodex = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        try assert(editedCodex.contains("url = \"https://legacy.example.com/v2\""), "An edit reaches Codex's config.toml.")
        try assert(editedCodex.contains("startup_timeout_sec = 45"), "Codex's own keys are kept.")
        let beforeInline = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        let inline = try runCLI(["mcp", "update", "--task", taskID, "--server", "global:inline-tool", "--command", "inline-tool-2"], expectedStatus: 2)
        try assertCLIError(inline, code: "invalid_argument")
        try assert(((inline["error"] as? [String: Any])?["message"] as? String ?? "").contains("inline"), "The rejection names the inline definition.")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeInline, "An edit to an inline server keeps the file.")

        try selectSkillsTab("Managed", picker: "mcp-tab-picker")
        try assert(try openPanel("mcp-editor-panel", with: waitFor("mcp-row-managed:company")), "The managed server opens to read.")
        try assert(!exists("mcp-editor-save"), "The managed server opens read-only, without Save.")
        try click(waitFor("mcp-editor-cancel"))
        try waitForAbsence("mcp-editor-panel", timeout: .seconds(5))

        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try clickMcpMenuItem(server: "notes", item: "mcp-delete-notes", title: "Delete…")
        try clickDialogButton("confirm-delete-mcp", title: "Delete")
        try waitForAbsence("mcp-row-notes", timeout: .seconds(10))
        try assert(try claudeServers()?["notes"] == nil, "Deleting removes the server from Claude Code's file.")
        let afterDelete = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        try assert(!afterDelete.contains("[mcp_servers.notes"), "Deleting removes the server from Codex's file.")
        try assert(afterDelete.contains("# my settings"), "Codex's comments are kept.")
        try attach("A deleted server is gone from both files")
        let fresh = mcpServersByID(try mcpCatalog(taskID: taskID))
        try assert(fresh["global:notes"] == nil, "A fresh CLI no longer lists the deleted server.")
        try assert(fresh["repo:\(repository.path)#repo-search"] != nil, "A fresh CLI lists the repository server.")
    }

    // case-contract: test_mcp_enable_state_and_link_persist | Turning a server off is stored by Playhouse rather than in either provider's configuration, survives fresh CLI processes and reopening the page, and can be turned back on; the managed server can't be turned off. A turned-off server in Claude Code's own configuration still lists Claude and the page says Claude still starts it, so turning it off applies to Codex only, while a turned-off server only Codex defines reaches neither agent. Make Available Outside Playhouse writes a Claude-only global server into Codex's config.toml, a Codex-only one into Claude Code's ~/.claude.json, and a repository .mcp.json server into the worktree's .codex/config.toml, after which each is one entry both CLIs start; a conflicting server can't be linked and nothing is written.
    func test_mcp_enable_state_and_link_persist() throws {
        let repository = try makeSkillRepository("mcp-link-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": [], "env": {}}}}"#,
        ])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": [
            "claude-tool": ["type": "stdio", "command": "claude-tool", "args": ["--serve"], "env": [:]],
            "clash": ["type": "stdio", "command": "clash-a", "args": [], "env": [:]],
        ]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.codex-tool]\ncommand = \"codex-tool\"\nenv_vars = [\"CODEX_KEY\"]\n\n[mcp_servers.clash]\ncommand = \"clash-b\"\n")
        try writeMcpJSON(mcpManaged, ["mcpServers": ["company": ["type": "http", "url": "https://mcp.company.example/mcp"]]])
        let beforeClaude = try String(contentsOf: mcpClaudeState, encoding: .utf8)
        let beforeCodex = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        try installClaudeFixtureExecutable(named: "claude-fixture-mcp-link")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("MCP links", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String, "task ID")
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "worktree"))
        func server(_ id: String) throws -> [String: Any]? { mcpServersByID(try mcpCatalog(taskID: taskID))[id] }
        func toggleIsOn(_ id: String) throws -> Bool? { try query(id).map(isOn) }
        try openTask(named: "MCP links")
        try openMcpPage()
        try selectSkillsTab("Global", picker: "mcp-tab-picker")

        let toggle = try waitFor("mcp-toggle-claude-tool", timeout: .seconds(10))
        try assert(isOn(toggle), "The server starts on.")
        try pointAndClick("mcp-toggle-claude-tool")
        try waitUntil(timeout: .milliseconds(750), "The switch flips as soon as it is clicked.") { try toggleIsOn("mcp-toggle-claude-tool") == false }
        try waitUntil(timeout: .seconds(10), "Turning a server off is saved where a fresh CLI process reads it.") {
            ((try? server("global:claude-tool"))??["enabled"] as? Bool) == false
        }
        try waitUntil(timeout: .seconds(5), "The page says Claude still starts it itself.") { try self.hintDetail("mcp-always-on-claude-tool") != nil }
        try assert(try rowProviders("mcp-provider-claude-tool") == ["claude"], "Turning it off stops Codex getting it.")
        try assert(try String(contentsOf: mcpClaudeState, encoding: .utf8) == beforeClaude, "Claude Code's configuration is not written.")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeCodex, "Codex's configuration is not written.")
        try attach("A server Claude starts itself, turned off")
        try click(waitFor("skills-back-button"))
        try openMcpPage()
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try waitUntil(timeout: .seconds(10), "The off state survives reopening the page.") { try toggleIsOn("mcp-toggle-claude-tool") == false }
        try pointAndClick("mcp-toggle-claude-tool")
        try waitUntil(timeout: .seconds(10), "Turning it back on is saved.") { ((try? server("global:claude-tool"))??["enabled"] as? Bool) == true }

        try pointAndClick("mcp-toggle-codex-tool")
        try waitUntil(timeout: .seconds(10), "A server only Codex defines reaches neither agent once off.") { try self.rowProviders("mcp-provider-codex-tool").isEmpty }
        try assert(try hintDetail("mcp-always-on-codex-tool") == nil, "Nothing starts a turned-off Codex-only server.")
        try pointAndClick("mcp-toggle-codex-tool")
        try waitUntil(timeout: .seconds(10), "Turning it on passes it to Claude again.") { try self.rowProviders("mcp-provider-codex-tool").contains("claude") }
        try assertCLIError(try runCLI(["mcp", "disable", "--task", taskID, "--server", "managed:company"], expectedStatus: 2), code: "invalid_argument")

        try pointAndClick("mcp-actions-clash", timeout: .seconds(10))
        _ = try menuItem("mcp-reveal-clash", title: "Reveal in Finder")
        try assert(!exists("name:Make Available Outside Playhouse…"), "A conflicting server can't be linked.")
        try keys("Escape")
        try assertCLIError(try runCLI(["mcp", "link", "--task", taskID, "--server", "global:clash"], expectedStatus: 2), code: "invalid_argument")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeCodex, "Nothing is written for it.")

        try clickMcpMenuItem(server: "claude-tool", item: "mcp-link-claude-tool", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-mcp", title: "Add to Both CLIs")
        try waitUntil(timeout: .seconds(10), "A linked server is one entry both CLIs start.") { try self.hintDetail("mcp-native-claude-tool") != nil }
        let linkedCodex = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        try assert(linkedCodex.contains("[mcp_servers.claude-tool]") && linkedCodex.contains("args = [\"--serve\"]"),
                   "A Claude-only server is written into Codex's config.toml.")
        try attach("A Claude server linked into Codex's config")
        try clickMcpMenuItem(server: "codex-tool", item: "mcp-link-codex-tool", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-mcp", title: "Add to Both CLIs")
        try waitUntil(timeout: .seconds(10), "A linked Codex server is one entry both CLIs start.") { try self.hintDetail("mcp-native-codex-tool") != nil }
        let codexTool = try unwrap((try readMcpJSON(mcpClaudeState)["mcpServers"] as? [String: Any])?["codex-tool"] as? [String: Any], "codex-tool in ~/.claude.json")
        try assert(codexTool["env"] as? [String: String] == ["CODEX_KEY": "${CODEX_KEY}"], "A Codex-only server is written into Claude Code's file.")

        try selectSkillsTab("Repo", picker: "mcp-tab-picker")
        let repoTool = "mcp-link-repo:repo-tool"
        try clickMcpMenuItem(server: repoTool, item: "mcp-link-\(repoTool)", title: "Make Available Outside Playhouse…")
        try clickDialogButton("confirm-link-mcp", title: "Add to Both CLIs")
        try waitUntil(timeout: .seconds(10), "A linked repository server is one entry both CLIs start.") { try self.hintDetail("mcp-native-\(repoTool)") != nil }
        try assert(((try? String(contentsOf: worktree.appendingPathComponent(".codex/config.toml"), encoding: .utf8)) ?? "").contains("[mcp_servers.repo-tool]"),
                   "A repository server is written into the worktree's .codex/config.toml.")
        try assert(!FileManager.default.fileExists(atPath: repository.appendingPathComponent(".codex").path), "The source checkout is left alone.")
        try attach("A repository server linked for both CLIs")
    }

    // case-contract: test_mcp_fix_with_agent_starts_task_for_conflicting_servers | A server whose definitions conflict offers a Fix button on its row, which creates a task on the source task's provider whose saved prompt explains how both agents configure MCP servers and lists each server with its problem: repository servers by repository-relative file, to be fixed in the new task's own worktree and committed and pushed, and global servers by absolute file path, to be fixed in place with their folders opened as context folders. The view switches to the new task's conversation, which sends that prompt once and leaves no unsent draft. A server with no problem, a managed server, an unknown server, and a request without a task are rejected without opening a task.
    func test_mcp_fix_with_agent_starts_task_for_conflicting_servers() throws {
        let repository = try makeSkillRepository("mcp-fix-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"repo-clash": {"type": "stdio", "command": "clash-json", "args": [], "env": {}}, "fine": {"type": "stdio", "command": "fine", "args": [], "env": {}}}}"#,
            ".codex/config.toml": "[mcp_servers.repo-clash]\ncommand = \"clash-toml\"\n",
        ])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": ["clash": ["type": "stdio", "command": "clash-a", "args": [], "env": [:]]]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.clash]\ncommand = \"clash-b\"\n")
        try writeMcpJSON(mcpManaged, ["mcpServers": ["company": ["type": "http", "url": "https://mcp.company.example/mcp"]]])
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-mcp-fix")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let source = try createSkillsTask("MCP fix source", repositories: [repository], provider: "claude")
        let sourceID = try unwrap(source["id"] as? String, "source task ID")
        let sourceWorktree = try unwrap((source["repositoryWorktrees"] as? [[String: Any]])?.first?["worktreePath"] as? String, "source worktree")
        func realPath(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
        let tasksBefore = try boardTaskRecords().count
        try assertCLIError(try runCLI(["mcp", "fix", "--task", sourceID, "--server", "repo:\(repository.path)#fine"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["mcp", "fix", "--task", sourceID, "--server", "managed:company"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["mcp", "fix", "--task", sourceID, "--server", "global:no-such-server"], expectedStatus: 3), code: "not_found")
        try assertCLIError(try runCLI(["mcp", "fix", "--server", "global:clash"], expectedStatus: 2), code: "invalid_argument")
        try assert(try boardTaskRecords().count == tasksBefore, "A rejected fix opens no task.")

        try openTask(named: "MCP fix source")
        try openMcpPage()
        _ = try waitFor("mcp-fix-mcp-fix-repo:repo-clash", timeout: .seconds(10))
        try assert(exists("mcp-conflict-mcp-fix-repo:repo-clash"), "The conflicting repository server is flagged.")
        try assert(!exists("mcp-fix-mcp-fix-repo:fine"), "A server without a problem has nothing to fix.")
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-fix-clash", timeout: .seconds(5))
        try attach("A conflicting global server offers Fix")

        try click(waitFor("mcp-fix-clash"))
        try waitForAbsence("skills-page", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(15), "The view switches to the fixing task's conversation.") {
            self.accessibleLabelOrValue(of: try self.query("task-view-title")) == "Fix MCP server clash"
        }
        let single = try unwrap(try boardTaskRecords().first { $0["title"] as? String == "Fix MCP server clash" }, "the clash fixing task")
        try assert((single["repositoryWorktrees"] as? [Any])?.count == 0, "Fixing only global servers needs no repository.")
        try assert(Set(((single["contextFolders"] as? [String]) ?? []).map(realPath)) == [realPath(skillsHome.path), realPath(skillsCodexHome.path)],
                   "The folders of the global files are opened to the agent: \(single["contextFolders"] ?? "nil")")
        let singlePrompt = try unwrap(single["savedPrompt"] as? String, "saved prompt")
        try assert(singlePrompt.contains("not tracked by Git"), "The prompt says the global files are not tracked by Git.")
        try assert(singlePrompt.contains(mcpClaudeState.path) || singlePrompt.contains(realPath(mcpClaudeState.path)), "A global server is named by its file's absolute path.")
        try waitUntil(timeout: .seconds(20), "The fixing task sends its prompt as soon as it opens.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == singlePrompt }
        }

        try openTask(named: "MCP fix source")
        try openMcpPage()
        try click(waitFor("mcp-fix-mcp-fix-repo:repo-clash", timeout: .seconds(10)))
        try waitUntil(timeout: .seconds(15), "The view switches to the repository fixing task.") {
            self.accessibleLabelOrValue(of: try self.query("task-view-title")) == "Fix MCP server repo-clash"
        }
        let fixing = try unwrap(try boardTaskRecords().first { $0["title"] as? String == "Fix MCP server repo-clash" }, "the repo-clash fixing task")
        let fixingID = try unwrap(fixing["id"] as? String, "fixing task ID")
        let prompt = try unwrap(fixing["savedPrompt"] as? String, "saved prompt")
        try assert(fixing["conversationProvider"] as? String == "claude", "The fixing task uses the source task's provider.")
        try assert(prompt.contains("Claude Code reads `mcpServers`"), "The prompt explains how both agents configure servers.")
        try assert(prompt.contains("[mcp_servers.<name>]"), "The prompt explains Codex's table.")
        try assert(prompt.contains("commit and push"), "The prompt asks to commit and push.")
        try assert(prompt.contains("`repo-clash` in mcp-fix-repo: `.mcp.json`, `.codex/config.toml`"), "The prompt lists the repository files.")
        try assert(!prompt.contains(sourceWorktree), "Repository files are relative, so they point into the fixing task's worktree.")
        try waitUntil(timeout: .seconds(20), "The conversation sends the fixing prompt.") {
            self.claudeTurns(historyURL).contains { $0["userText"] as? String == prompt }
        }
        try waitUntil(timeout: .seconds(10), "The sent prompt leaves the composer, so it cannot be sent twice.") {
            (try self.query("message-composer")?.text ?? "").isEmpty
        }
        try attach("The server-fixing task's conversation")
        try assert(claudeTurns(historyURL).filter { $0["userText"] as? String == prompt }.count == 1, "The fixing prompt is sent exactly once.")
        let started = try unwrap(try taskRecord(id: fixingID), "fixing task record")
        try assert(started["hasUnsentDraft"] as? Bool == false, "The fixing task has no unsent draft.")
        let worktree = try unwrap((started["repositoryWorktrees"] as? [[String: Any]])?.first, "fixing worktree")
        try assert(worktree["repositoryPath"] as? String == repository.path, "The fixing task works in the repository.")
        try assert(realPath(worktree["worktreePath"] as? String ?? "") != realPath(sourceWorktree), "The fixing task has its own worktree.")
    }

    // case-contract: test_mcp_bridge_claude_launch_passes_shared_servers | A Claude turn starts the servers Claude Code does not read itself: its --mcp-config carries Codex's own global servers (with env_vars passed as ${NAME}), the working repository's .codex/config.toml servers, and the other task repository's .mcp.json servers, but not the servers Claude Code already reads or ones turned off on the page. Its --settings starts the working repository's .mcp.json servers that are on with enabledMcpjsonServers and skips turned-off ones with disabledMcpjsonServers, without writing to the repository or either provider's configuration. The resumed second turn carries the same servers, and turning a server back on adds it.
    func test_mcp_bridge_claude_launch_passes_shared_servers() throws {
        let repository = try makeSkillRepository("mcp-claude-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": [], "env": {}}, "repo-off": {"type": "stdio", "command": "repo-off", "args": [], "env": {}}}}"#,
            ".codex/config.toml": "[mcp_servers.repo-codex]\ncommand = \"repo-codex\"\nargs = [\"--serve\"]\n",
        ])
        let extra = try makeSkillRepository("mcp-claude-extra", skills: [
            ".mcp.json": #"{"mcpServers": {"extra-api": {"type": "http", "url": "https://extra.example.com/mcp"}}}"#,
        ])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": ["claude-tool": ["type": "stdio", "command": "claude-tool", "args": [], "env": [:]]]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.codex-tool]\ncommand = \"codex-tool\"\nenv_vars = [\"CODEX_KEY\"]\n\n[mcp_servers.codex-off]\ncommand = \"codex-off\"\n")
        let beforeClaude = try String(contentsOf: mcpClaudeState, encoding: .utf8)
        let beforeCodex = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-mcp-bridge")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Claude MCP", repositories: [repository, extra], provider: "claude")
        let taskID = try unwrap(task["id"] as? String, "task ID")
        let worktree = URL(fileURLWithPath: try unwrap((task["repositoryWorktrees"] as? [[String: Any]])?.first { $0["repositoryPath"] as? String == repository.path }?["worktreePath"] as? String, "worktree"))
        func toggleIsOn(_ id: String) throws -> Bool? { try query(id).map(isOn) }
        func jsonArgument(_ arguments: [String], _ flag: String) throws -> [String: Any] {
            let index = try unwrap(arguments.firstIndex(of: flag), flag)
            return try unwrap(try JSONSerialization.jsonObject(with: Data(arguments[index + 1].utf8)) as? [String: Any], "\(flag) JSON")
        }
        try openTask(named: "Claude MCP")
        try openMcpPage()
        let repoOff = "mcp-claude-repo:repo-off"
        try pointAndClick("mcp-toggle-\(repoOff)", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "repo-off turns off.") { try toggleIsOn("mcp-toggle-\(repoOff)") == false }
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-mcp-claude-extra:extra-api")) == "Playhouse passes it to Claude and Codex.", "extra-api is passed to both.")
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-mcp-claude-repo:repo-codex")) == "Playhouse passes it to Claude and Codex.", "repo-codex is passed to both.")
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try pointAndClick("mcp-toggle-codex-off", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "codex-off turns off.") { try toggleIsOn("mcp-toggle-codex-off") == false }
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-codex-tool")) == "Playhouse passes it to Claude.", "codex-tool is passed to Claude.")
        try attach("Servers a Claude turn will start, with one turned off")
        try click(waitFor("skills-back-button"))
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        try click(composer)
        try type("Use the tools.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The first Claude turn runs.") { self.claudeTurns(historyURL).contains { $0["userText"] as? String == "Use the tools." } }
        let first = try unwrap(claudeTurns(historyURL).first { $0["userText"] as? String == "Use the tools." }, "first turn")
        let arguments = try unwrap(first["arguments"] as? [String], "first turn arguments")
        let servers = try unwrap(try jsonArgument(arguments, "--mcp-config")["mcpServers"] as? [String: Any], "mcpServers")
        try assert(Set(servers.keys) == ["codex-tool", "extra-api", "repo-codex"],
                   "Claude gets the servers it does not read itself, without the ones it reads or ones turned off: \(servers.keys.sorted())")
        try assert((servers["codex-tool"] as? [String: Any])?["env"] as? [String: String] == ["CODEX_KEY": "${CODEX_KEY}"], "env_vars pass as ${NAME}.")
        try assert((servers["extra-api"] as? [String: Any])?["url"] as? String == "https://extra.example.com/mcp", "extra-api keeps its URL.")
        let settings = try jsonArgument(arguments, "--settings")
        try assert(settings["enabledMcpjsonServers"] as? [String] == ["repo-tool"], "The working repository's .mcp.json server that is on starts.")
        try assert(settings["disabledMcpjsonServers"] as? [String] == ["repo-off"], "A turned-off .mcp.json server is skipped for this run.")
        try assert(try String(contentsOf: mcpClaudeState, encoding: .utf8) == beforeClaude, "Claude Code's configuration is not written.")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeCodex, "Codex's configuration is not written.")
        try assert(try runGitOutput(worktree, "status", "--porcelain") == "", "The worktree is not written to.")
        try waitUntil(timeout: .seconds(30), "The first turn should settle before the next message.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }

        try openMcpPage()
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try pointAndClick("mcp-toggle-codex-off", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "codex-off turns back on.") { try toggleIsOn("mcp-toggle-codex-off") == true }
        try click(waitFor("skills-back-button"))
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Use them again.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The second Claude turn runs.") { self.claudeTurns(historyURL).contains { $0["userText"] as? String == "Use them again." } }
        let second = try unwrap(claudeTurns(historyURL).last { $0["userText"] as? String == "Use them again." }, "second turn")
        try assert(second["resumed"] as? Bool == true, "The second turn resumes the Claude session.")
        let resumed = try unwrap(second["arguments"] as? [String], "second turn arguments")
        try assert(Set(((try jsonArgument(resumed, "--mcp-config")["mcpServers"] as? [String: Any]) ?? [:]).keys) == ["codex-off", "codex-tool", "extra-api", "repo-codex"],
                   "Turning a server back on adds it.")
    }

    // case-contract: test_mcp_bridge_codex_thread_gets_shared_servers | A Codex turn starts the servers Codex does not read itself: the thread's mcp_servers config carries the working repository's .mcp.json servers and Claude Code's own global servers, translated so ${NAME} environment references become env_vars and an Authorization bearer token becomes bearer_token_env_var, leaves out an SSE server Codex can't run and the servers Codex already reads, and turns off a server Codex may read itself (from its config.toml or the working repository's .codex/config.toml) that is turned off on the page with enabled = false, without writing Codex's config.toml. Turning servers on or off on the page resumes the thread on its next turn with the new mcp_servers config.
    func test_mcp_bridge_codex_thread_gets_shared_servers() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let historyURL = URL(fileURLWithPath: try unwrap(codexFixtureExecutable, "Codex fixture") + ".history")
        let repository = try makeSkillRepository("mcp-codex-repo", skills: [
            ".mcp.json": #"{"mcpServers": {"repo-tool": {"type": "stdio", "command": "repo-tool", "args": ["--serve"], "env": {"REPO_TOKEN": "${REPO_TOKEN}", "MODE": "fast"}}, "repo-sse": {"type": "sse", "url": "https://sse.example.com/mcp"}}}"#,
            ".codex/config.toml": "[mcp_servers.repo-codex-off]\ncommand = \"repo-codex-off\"\n",
        ])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": [
            "claude-remote": ["type": "http", "url": "https://remote.example.com/mcp", "headers": ["Authorization": "Bearer ${REMOTE_TOKEN}", "X-Team": "core"]],
        ]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.codex-tool]\ncommand = \"codex-tool\"\n\n[mcp_servers.codex-off]\ncommand = \"codex-off\"\n")
        let beforeCodex = try String(contentsOf: mcpCodexConfig, encoding: .utf8)
        try installClaudeFixtureExecutable(named: "claude-fixture-mcp-codex")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("Codex MCP", repositories: [repository])
        let taskID = try unwrap(task["id"] as? String, "task ID")
        func history() -> [String: Any] { codexFixtureHistory(historyURL) }
        func toggleIsOn(_ id: String) throws -> Bool? { try query(id).map(isOn) }
        func answerQuestionIfAsked() throws {
            guard (try? waitFor("ai-question-form-title", timeout: .seconds(10))) != nil else { return }
            try selectQuestionOption("Blue")
            try typeIntoField("ai-question-answer-token", text: "fixture-secret")
            try click(waitFor("submit-ai-answers-button"))
        }

        try openTask(named: "Codex MCP")
        try openMcpPage()
        let sse = "mcp-codex-repo:repo-sse"
        _ = try waitFor("mcp-row-\(sse)", timeout: .seconds(10))
        try assert(!(try rowProviders("mcp-provider-\(sse)")).contains("codex"), "Codex can't run an SSE server.")
        let repoCodexOff = "mcp-codex-repo:repo-codex-off"
        try pointAndClick("mcp-toggle-\(repoCodexOff)")
        try waitUntil(timeout: .seconds(10), "repo-codex-off turns off.") { try toggleIsOn("mcp-toggle-\(repoCodexOff)") == false }
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try pointAndClick("mcp-toggle-codex-off", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "codex-off turns off.") { try toggleIsOn("mcp-toggle-codex-off") == false }
        try assert(accessibleLabelOrValue(of: try hintDetail("mcp-shared-claude-remote")) == "Playhouse passes it to Codex.", "claude-remote is passed to Codex.")
        try attach("Servers a Codex turn will start, with one turned off")
        try click(waitFor("skills-back-button"))
        try click(waitFor("message-composer", timeout: .seconds(10)))
        try type("Use the tools.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The first Codex turn runs.") { history()["userMessage"] as? String == "Use the tools." }
        let servers = try unwrap((history()["threadStartConfig"] as? [String: Any])?["mcp_servers"] as? [String: Any], "thread mcp_servers")
        try assert(Set(servers.keys) == ["repo-tool", "claude-remote", "codex-off", "repo-codex-off"],
                   "Codex gets the servers it does not read itself, without an SSE server or the ones it reads: \(servers.keys.sorted())")
        let repoTool = try unwrap(servers["repo-tool"] as? [String: Any], "repo-tool")
        try assert(repoTool["env_vars"] as? [String] == ["REPO_TOKEN"], "${NAME} references become env_vars.")
        try assert(repoTool["env"] as? [String: String] == ["MODE": "fast"], "Other environment values stay env.")
        let remote = try unwrap(servers["claude-remote"] as? [String: Any], "claude-remote")
        try assert(remote["bearer_token_env_var"] as? String == "REMOTE_TOKEN", "A bearer token becomes bearer_token_env_var.")
        try assert(remote["http_headers"] as? [String: String] == ["X-Team": "core"], "Other headers stay http_headers.")
        let off = try unwrap(servers["codex-off"] as? [String: Any], "codex-off")
        try assert(off["enabled"] as? Bool == false, "A Codex server turned off on the page is turned off for the thread.")
        try assert(off["command"] as? String == "codex-off", "The turned-off server keeps its command.")
        try assert((servers["repo-codex-off"] as? [String: Any])?["enabled"] as? Bool == false,
                   "A turned-off server in the working repository's .codex/config.toml is turned off for the thread.")
        try assert(try String(contentsOf: mcpCodexConfig, encoding: .utf8) == beforeCodex, "Codex's config.toml is not written.")
        try answerQuestionIfAsked()
        try waitUntil(timeout: .seconds(30), "The first turn should settle before the next message.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String).map { $0 != "In Progress" } == true
        }

        let resumesBefore = history()["threadResumeCount"] as? Int ?? 0
        try openMcpPage()
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try pointAndClick("mcp-toggle-codex-off", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "codex-off turns back on.") { try toggleIsOn("mcp-toggle-codex-off") == true }
        try selectSkillsTab("Repo", picker: "mcp-tab-picker")
        try pointAndClick("mcp-toggle-mcp-codex-repo:repo-tool", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "repo-tool turns off.") { try toggleIsOn("mcp-toggle-mcp-codex-repo:repo-tool") == false }
        try click(waitFor("skills-back-button"))
        try click(waitFor("message-composer", timeout: .seconds(20)))
        try type("Use them again.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(20), "The second Codex turn runs.") { history()["userMessage"] as? String == "Use them again." }
        try assert(history()["threadResumeCount"] as? Int ?? 0 > resumesBefore, "Changing the servers resumes the thread.")
        let resumed = try unwrap((history()["threadResumeConfig"] as? [String: Any])?["mcp_servers"] as? [String: Any], "resumed mcp_servers")
        try assert(Set(resumed.keys) == ["claude-remote", "repo-codex-off"], "The resumed thread gets the new servers: \(resumed.keys.sorted())")
        try answerQuestionIfAsked()
    }

    // case-contract: test_mcp_status_reports_sign_in_per_provider | Opening the MCP page asks both agents on its own, with no button to press, which servers they start and which need a sign-in, showing Checking sign-in… while they answer and asking again whenever the page is opened, with their last answer shown at once until the new one arrives: Claude Code, asked with the task's own MCP bridge, reports each server including the ones Playhouse passes it, and Codex reports its own; a server that needs a sign-in shows a Sign in badge with the Claude or Codex logo on its row (labelled Sign in for Claude or Sign in for Codex), and the claude.ai connectors and plugin servers Claude Code starts that no file defines are listed under Also started by Claude Code in the Managed section, a connector that needs a sign-in with the same badge. Asking for one provider only asks that provider. An agent that can't be asked is reported by name on the page while the other agent's answer is still shown. The agents are asked at the same time and each server on its own, and each server's status shows as soon as it is known (mcp status --progress true streams each answer as an mcp_status_provider event naming the servers still being probed), while a server still being probed shows a loader on its row labelled Checking <server> with <agent>: Codex probes each server its configuration defines with its own request, four at a time, so a fifth starts only when one answers, and codex-tool's answer shows while slow codex-remote is still probed; Claude Code answers at once, reporting a server that is still connecting as pending, connects four servers at a time and is asked again until the pending one has settled, which keeps a loader on its row until then; Claude Code's badges appear while Codex is still checking. A Codex server that can't be checked is named in the page's error while the other servers' statuses still show, and a Codex that can't list its servers is asked for all of them at once. A check asked for while the same one is running, such as the page reopened before Codex answered, joins it and gets what already arrived, so Claude Code and each Codex server are asked once, and a check after it finished asks again.
    func test_mcp_status_reports_sign_in_per_provider() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let codexPath = try unwrap(codexFixtureExecutable, "Codex fixture")
        let codexStatus = URL(fileURLWithPath: codexPath + ".mcp-status")
        let codexStatusFail = URL(fileURLWithPath: codexPath + ".mcp-status-fail-codex-remote")
        let codexConfigReadFail = URL(fileURLWithPath: codexPath + ".config-read-fail")
        let codexHold = URL(fileURLWithPath: codexPath + ".mcp-status-hold")
        let codexRemoteHold = URL(fileURLWithPath: codexPath + ".mcp-status-hold-codex-remote")
        let codexLog = URL(fileURLWithPath: codexPath + ".mcp-status-log")
        [codexStatusFail, codexConfigReadFail, codexHold, codexRemoteHold, codexLog].forEach { try? FileManager.default.removeItem(at: $0) }
        defer {
            [codexStatus, codexStatusFail, codexConfigReadFail, codexHold, codexRemoteHold, codexLog].forEach { try? FileManager.default.removeItem(at: $0) }
        }
        let repository = try makeSkillRepository("mcp-status-repo", skills: [:])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": ["claude-remote": ["type": "http", "url": "https://remote.example.com/mcp"]]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.codex-remote]\nurl = \"https://codex.example.com/mcp\"\n\n[mcp_servers.codex-tool]\ncommand = \"codex-tool\"\n")
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-mcp-status")
        try writeMcpJSON(URL(fileURLWithPath: claude.path + ".mcp-status"), [
            ["name": "claude-remote", "status": "needs-auth"],
            ["name": "claude.ai Notes", "status": "needs-auth"],
            ["name": "plugin:kit:helper", "status": "connected"],
        ])
        try writeMcpJSON(codexStatus, [
            ["name": "codex-remote", "authStatus": "notLoggedIn", "tools": [:]],
            ["name": "codex-tool", "authStatus": "unsupported", "tools": [:]],
        ])
        // Claude Code answers slowly, so the page can be seen while it is still checking. macOS has it
        // wait 4 seconds; GTK's accessibility reads take seconds each and opening the page takes
        // several of them, so the Linux fixture holds its answer until the checking state was seen.
        let claudeHold = URL(fileURLWithPath: claude.path + ".mcp-status-hold")
        try "Hold the sign-in status.\n".write(to: claudeHold, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: claudeHold) }
        // Codex answers codex-tool at once while codex-remote, slow to start, holds its answer until
        // the page was reopened. Playhouse waits 90 seconds for a server and each GTK read takes
        // seconds, so only what needs codex-remote held runs before it is released; a server Claude
        // Code is still connecting is checked on the later reopen, when nothing is held.
        let claudePending = URL(fileURLWithPath: claude.path + ".mcp-status-pending-plugin:kit:helper")
        defer { try? FileManager.default.removeItem(at: claudePending) }
        try "Hold codex-remote.\n".write(to: codexRemoteHold, atomically: true, encoding: .utf8)
        func logged(_ log: URL) -> [[String: Any]] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
            }
        }
        /// Each Codex server probed, and each Claude Code process asked (its first answer).
        func asked(_ log: URL) -> Int { logged(log).filter { ($0["answer"] as? Int ?? 1) == 1 }.count }
        let claudeLog = URL(fileURLWithPath: claude.path + ".mcp-status-log")
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("MCP status", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String, "task ID")
        try openTask(named: "MCP status")
        try openMcpPage()
        let checking = try waitFor("mcp-checking-status", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: checking) == "Checking sign-in…", "The page shows it is checking as soon as it opens: \(checking)")
        try assert(!exists("mcp-signin-claude-remote-claude"), "No badge shows before the agents have answered.")
        try attach("Checking sign-in while the agents answer")
        try assert(!exists("mcp-check-status"), "There is no button to press: the page checks on its own.")
        try FileManager.default.removeItem(at: claudeHold)
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-row-claude-remote", timeout: .seconds(10))
        // Each server is probed on its own: codex-tool's answer shows while codex-remote still has a loader.
        let probing = try waitFor("mcp-probing-codex-remote", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: probing).contains("Checking codex-remote with Codex"), "The loader names the server and agent: \(probing)")
        try waitForAbsence("mcp-probing-codex-tool", timeout: .seconds(10))
        _ = try waitFor("mcp-signin-claude-remote-claude", timeout: .seconds(30))
        try assert(exists("mcp-checking-status"), "Claude Code's answer shows while Codex is still checking.")
        try assert(exists("mcp-probing-codex-remote") && !exists("mcp-signin-codex-remote-codex"), "Codex hasn't answered for codex-remote yet.")
        try attach("Each server shows its status as it answers")
        try attach("A loader on the server Codex is still probing", elementID: "skills-page")
        // Leaving the page and coming back while Codex is still answering shows what has
        // arrived at once and joins the check that is running instead of asking Codex again.
        try selectSkillsTab("Skills", picker: "skills-kind-picker")
        try selectSkillsTab("MCP", picker: "skills-kind-picker")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-signin-claude-remote-claude", timeout: .seconds(10))
        try assert(exists("mcp-checking-status"), "Coming back shows Claude Code's answer while the page is still checking.")
        try assert(exists("mcp-probing-codex-remote"), "Coming back joins the probe of codex-remote that is still running.")
        try FileManager.default.removeItem(at: codexRemoteHold)
        _ = try waitFor("mcp-signin-codex-remote-codex", timeout: .seconds(30))
        try waitForAbsence("mcp-probing-codex-remote", timeout: .seconds(10))
        try assert(asked(codexLog) == 2, "Codex probed each server once: coming back while it was answering didn't ask again: \(asked(codexLog))")
        try waitUntil(timeout: .seconds(10), "Claude Code, which had answered, is asked again: \(asked(claudeLog))") { asked(claudeLog) == 2 }
        try assert(!exists("mcp-signin-codex-tool-codex"), "A server that needs no sign-in is not marked.")
        // The narrow card keeps a row's sign-in badge, a provider logo and "Sign in", inside it beside the name.
        for (server, provider) in [("claude-remote", "Claude"), ("codex-remote", "Codex")] {
            let badge = try waitFor("mcp-signin-\(server)-\(provider.lowercased())")
            try assert(badge.right <= (try waitFor("mcp-row-\(server)")).right + 1, "\(server)'s sign-in badge fits inside its row.")
            try assert(accessibleLabelOrValue(of: badge).contains("Sign in for \(provider)") || (badge.value ?? "").contains("Sign in for \(provider)"),
                       "The short badge still names its agent to assistive tech: \(badge)")
            try assertRowFitsSkillsModal("mcp-row-\(server)", name: "mcp-name-\(server)")
        }
        try attach("Sign-in badges in the narrow MCP modal", elementID: "skills-page")
        try waitForAbsence("mcp-checking-status", timeout: .seconds(30))
        try assert(!exists("mcp-error"), "Both agents answered.")
        try attach("Opening the page marks servers that need a sign-in")
        try selectSkillsTab("Managed", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-connector-claude.ai Notes", timeout: .seconds(5))
        try assert(isListed("mcp-connector-claude.ai Notes", inSection: "mcp-group-managed"), "Connectors are listed in the Managed section.")
        let connectorSignIn = try waitFor("mcp-connector-signin-claude.ai Notes", timeout: .seconds(3))
        try assert(connectorSignIn.enabled, "The badge is a button, not a label.")
        // As macOS's isHittable: the badge shows inside the visible list, where a click lands on it.
        let visibleList = try waitFor("mcp-list")
        try assert(connectorSignIn.width > 0 && connectorSignIn.height > 0
                   && (visibleList.left...visibleList.right).contains(connectorSignIn.midX)
                   && (visibleList.top...visibleList.bottom).contains(connectorSignIn.midY),
                   "The badge can be clicked: \(connectorSignIn) in \(visibleList)")
        // A claude.ai connector is signed in to on claude.ai: the click opens its settings (a test build never opens a browser).
        try click(connectorSignIn)
        try assert(!exists("mcp-error"), "Clicking a connector's badge starts no sign-in that could fail.")
        try assert(try query("mcp-connector-signin-claude.ai Notes")?.enabled == true, "The badge stays: it signs in on claude.ai, not here.")
        try assert(exists("mcp-connector-plugin:kit:helper"), "A plugin server is listed.")
        try assert(!exists("mcp-connector-signin-plugin:kit:helper"), "A signed-in plugin server has no sign-in badge.")
        try assert(!exists("mcp-connector-claude-remote"), "A server a file defines is not repeated.")
        try attach("Servers Claude Code starts on its own")
        try typeIntoField("mcp-search", text: "notes")
        try waitForAbsence("mcp-connector-plugin:kit:helper", timeout: .seconds(5))
        try assert(exists("mcp-connector-claude.ai Notes"), "A connector whose name matches stays, ignoring case.")
        try replaceText(in: waitFor("mcp-search"), with: "")
        _ = try waitFor("mcp-connector-plugin:kit:helper", timeout: .seconds(5))

        // Opening the page again asks again, now with Codex unable to check codex-remote and
        // plugin:kit:helper still connecting in Claude Code.
        try "Fail the status request.\n".write(to: codexStatusFail, atomically: true, encoding: .utf8)
        try "Still connecting.\n".write(to: claudePending, atomically: true, encoding: .utf8)
        try "Hold the sign-in status.\n".write(to: claudeHold, atomically: true, encoding: .utf8)
        try "Hold the sign-in status.\n".write(to: codexHold, atomically: true, encoding: .utf8)
        try selectSkillsTab("Skills", picker: "skills-kind-picker")
        try selectSkillsTab("MCP", picker: "skills-kind-picker")
        _ = try waitFor("mcp-page", timeout: .seconds(10))
        _ = try waitFor("mcp-checking-status", timeout: .seconds(10))
        try selectSkillsTab("Global", picker: "mcp-tab-picker")
        try assert(exists("mcp-signin-codex-remote-codex") && exists("mcp-signin-claude-remote-claude"),
                   "The last answer shows at once while the page checks again.")
        try attach("Opening the page again shows the last answer while it checks")
        try FileManager.default.removeItem(at: claudeHold)
        try FileManager.default.removeItem(at: codexHold)
        try waitUntil(timeout: .seconds(30), "An agent that can't be asked is reported by name.") {
            self.accessibleLabelOrValue(of: try self.query("mcp-error")).contains("Codex")
        }
        try assert(exists("mcp-signin-claude-remote-claude"), "The other agent's answer is still shown.")
        try assert(!exists("mcp-signin-codex-remote-codex"), "Codex's earlier answer is not kept as if it were current.")
        try assert(accessibleLabelOrValue(of: try query("mcp-error")).contains("Couldn't check codex-remote"), "The server that couldn't be checked is named.")
        try assert(!exists("mcp-probing-codex-tool") && !exists("mcp-probing-codex-remote"), "Nothing is still being probed.")
        try attach("Opening the page when Codex can't be asked")
        try FileManager.default.removeItem(at: codexStatusFail)
        // A server Claude Code is still connecting shows a loader until it has settled.
        try selectSkillsTab("Managed", picker: "mcp-tab-picker")
        _ = try waitFor("mcp-connector-probing-plugin:kit:helper", timeout: .seconds(10))
        try assert(exists("mcp-connector-signin-claude.ai Notes"), "The connectors that have settled already show.")
        try attach("A server Claude Code is still connecting")
        try attach("A loader on the server Claude Code is still connecting", elementID: "skills-page")
        try FileManager.default.removeItem(at: claudePending)
        try waitForAbsence("mcp-connector-probing-plugin:kit:helper", timeout: .seconds(20))
        try assert(exists("mcp-connector-plugin:kit:helper"), "The settled server is still listed.")

        let report = try unwrap(try runCLI(["mcp", "status", "--task", taskID])["result"] as? [String: Any], "status report")
        try assert((report["errors"] as? [String: Any])?.count == 0, "Both agents answer: \(report["errors"] ?? "nil")")
        let codexOnly = try unwrap(try runCLI(["mcp", "status", "--task", taskID, "--provider", "codex"])["result"] as? [String: Any], "Codex report")
        try assert((codexOnly["claude"] as? [Any])?.count == 0, "Asking for Codex alone doesn't ask Claude Code.")
        try assert(((codexOnly["codex"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "codex-remote" && $0["needsSignIn"] as? Bool == true },
                   "Codex reports codex-remote needs a sign-in.")
        let claudeOnly = try unwrap(try runCLI(["mcp", "status", "--task", taskID, "--provider", "claude"])["result"] as? [String: Any], "Claude report")
        try assert((claudeOnly["codex"] as? [Any])?.count == 0, "Asking for Claude alone doesn't ask Codex.")
        try assert(((claudeOnly["claude"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "claude-remote" && $0["needsSignIn"] as? Bool == true },
                   "Claude reports claude-remote needs a sign-in.")
        try assertCLIError(try runCLI(["mcp", "status", "--provider", "gemini"], expectedStatus: 2), code: "invalid_argument")
        try assertCLIError(try runCLI(["mcp", "status", "--task", taskID, "--progress", "maybe"], expectedStatus: 2), code: "invalid_argument")
        try assert(((report["claude"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "codex-tool" && $0["status"] as? String == "connected" },
                   "Claude is asked with the servers Playhouse passes it.")
        try "Can't list servers.\n".write(to: codexConfigReadFail, atomically: true, encoding: .utf8)
        let whole = try unwrap(try runCLI(["mcp", "status", "--task", taskID, "--provider", "codex"])["result"] as? [String: Any], "report without a server list")
        try assert(Set(((whole["codex"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }) == ["codex-remote", "codex-tool"],
                   "A Codex that can't list its servers is asked for all of them at once: \(whole)")
        try FileManager.default.removeItem(at: codexConfigReadFail)
        try FileManager.default.removeItem(at: codexStatus)
        let noCodex = try unwrap(try runCLI(["mcp", "status", "--task", taskID], extraEnvironment: ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": "none"])["result"] as? [String: Any], "report without Codex")
        try assert((noCodex["errors"] as? [String: Any])?["codex"] != nil, "An agent that can't be asked is reported by name.")
        try assert(((noCodex["claude"] as? [[String: Any]]) ?? []).contains { $0["name"] as? String == "claude-remote" }, "The other agent's answer is still shown.")
    }

    // case-contract: test_mcp_authenticate_signs_in_each_provider | The Sign in badge with the Claude or Codex logo on a server (labelled Sign in for Claude or Sign in for Codex) is the button that signs in: it asks that agent to start the OAuth sign-in of that one server (Claude Code's mcp_authenticate, Codex's mcpServer/oauth/login) and returns the authorization link, which the page opens in the browser (a test build only records it, and never opens one) while the badge reads Waiting… (labelled Waiting for sign-in…). A server both agents have shows one Sign in button per agent on the same row, each just that agent's logo so the name keeps room in the narrow card (labelled the same way): each starts only its own agent's sign-in, waiting on one leaves the other clickable, and each badge clears on its own once that agent is signed in. The agent finishes the sign-in when the browser redirects back to it, and the page then checks again by itself and the badge goes away; waiting for it through the CLI keeps the bridge running and returns signed in. Starting one agent's sign-in never asks the other agent, a sign-in nobody finishes times out with a message that names the server, and waiting for a sign-in that was never started or was already reported with either agent, an unknown provider, and a blank server name are rejected or reported without starting anything.
    func test_mcp_authenticate_signs_in_each_provider() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        let codexPath = try unwrap(codexFixtureExecutable, "Codex fixture")
        let codexSidecars = [".mcp-status", ".mcp-callback", ".mcp-login"].map { URL(fileURLWithPath: codexPath + $0) }
        codexSidecars.forEach { try? FileManager.default.removeItem(at: $0) }
        defer { codexSidecars.forEach { try? FileManager.default.removeItem(at: $0) } }
        let repository = try makeSkillRepository("mcp-auth-repo", skills: [:])
        try writeMcpJSON(mcpClaudeState, ["mcpServers": [
            "shared-remote": ["type": "http", "url": "https://remote.example.com/mcp"],
            "claude-other": ["type": "http", "url": "https://other.example.com/mcp"],
        ]])
        try writeRuleFile(mcpCodexConfig, "[mcp_servers.shared-remote]\nurl = \"https://remote.example.com/mcp\"\n\n[mcp_servers.codex-remote]\nurl = \"https://codex.example.com/mcp\"\n\n[mcp_servers.codex-other]\nurl = \"https://codex-other.example.com/mcp\"\n")
        let claude = try installClaudeFixtureExecutable(named: "claude-fixture-mcp-auth")
        try writeMcpJSON(URL(fileURLWithPath: claude.path + ".mcp-status"), [
            ["name": "shared-remote", "status": "needs-auth"], ["name": "claude-other", "status": "needs-auth"],
        ])
        try writeMcpJSON(URL(fileURLWithPath: codexPath + ".mcp-status"), [
            ["name": "shared-remote", "authStatus": "notLoggedIn", "tools": [:]],
            ["name": "codex-remote", "authStatus": "notLoggedIn", "tools": [:]], ["name": "codex-other", "authStatus": "notLoggedIn", "tools": [:]],
        ])
        func logged(_ path: String) -> [[String: String]] {
            ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
                (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String]
            }
        }
        /// The browser's redirect back to the agent, which the fixture reads from a file of server names.
        func redirect(_ name: String, to path: String) throws {
            let existing = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            try (existing + name + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        func label(_ id: String) throws -> String {
            guard let element = try query(id) else { return "" }
            return [element.label, element.value ?? ""].joined(separator: " ")
        }
        try launchApp(defaultParent: fixture.parent.path)
        let task = try createSkillsTask("MCP authenticate", repositories: [repository], provider: "claude")
        let taskID = try unwrap(task["id"] as? String, "task ID")
        try openTask(named: "MCP authenticate")
        try openMcpPage()
        try selectSkillsTab("Global", picker: "mcp-tab-picker")

        let claudeBadge = try waitFor("mcp-signin-shared-remote-claude", timeout: .seconds(30))
        // Codex answers each server on its own, so its badges may follow Claude Code's.
        _ = try waitFor("mcp-signin-codex-remote-codex", timeout: .seconds(10))
        let sharedCodexBadge = try waitFor("mcp-signin-shared-remote-codex", timeout: .seconds(3))
        try assert(exists("mcp-row-shared-remote"), "A server both agents have gets a sign-in button for each of them on the same row.")
        try assert(sharedCodexBadge.width < (try waitFor("mcp-signin-codex-remote-codex")).width,
                   "A row with a badge for each agent shows just the logos, narrower than a lone Sign in badge.")
        // Two sign-in badges, a switch and a menu make this the most crowded row; it still fits the narrow card.
        try assertRowFitsSkillsModal("mcp-row-shared-remote", name: "mcp-name-shared-remote")
        try attach("A server both agents have needs a sign-in for each of them", elementID: "skills-page")

        // A real click at the badge's position: it starts the sign-in rather than opening the server's editor.
        try click(claudeBadge)
        try waitUntil(timeout: .seconds(15), "The badge reads Waiting for sign-in… while Claude Code waits for the browser.") {
            try label("mcp-signin-shared-remote-claude").contains("Waiting for sign-in")
        }
        try assert(!exists("mcp-editor-panel"), "Clicking the badge doesn't open the server's editor.")
        try assert(try query("mcp-signin-shared-remote-codex")?.enabled == true && (try label("mcp-signin-shared-remote-codex")).contains("Sign in for Codex"),
                   "Codex's button on the same server stays available while Claude's waits.")
        try waitUntil(timeout: .seconds(20), "Claude Code is asked to sign in to that server only.") {
            logged(claude.path + ".mcp-authenticate") == [["serverName": "shared-remote"]]
        }
        try assert(logged(codexPath + ".mcp-login").isEmpty, "Claude's sign-in doesn't ask Codex.")
        try assert(exists("mcp-signin-codex-remote-codex"), "The other agent's badge is unchanged.")
        try assert(try query("mcp-signin-shared-remote-claude")?.enabled == false, "A sign-in that is waiting can't be started twice.")
        try assertRowFitsSkillsModal("mcp-row-shared-remote", name: "mcp-name-shared-remote")
        try attach("Claude sign-in waiting for the browser")
        try redirect("shared-remote", to: claude.path + ".mcp-callback")
        try waitForAbsence("mcp-signin-shared-remote-claude", timeout: .seconds(30))
        try assert(!exists("mcp-error"), "The Claude sign-in reports no error.")
        try assert(exists("mcp-signin-codex-remote-codex"), "codex-remote still needs its sign-in.")
        try assert(exists("mcp-signin-shared-remote-codex"), "Signing in for Claude doesn't sign the same server in for Codex.")
        try attach("Claude sign-in finished; the same server still needs Codex's")

        try click(waitFor("mcp-signin-codex-remote-codex"))
        try waitUntil(timeout: .seconds(15), "The Codex badge reads Waiting for sign-in….") {
            try label("mcp-signin-codex-remote-codex").contains("Waiting for sign-in")
        }
        try waitUntil(timeout: .seconds(20), "Codex is asked to sign in to that server only.") { logged(codexPath + ".mcp-login") == [["name": "codex-remote"]] }
        try assert(logged(claude.path + ".mcp-authenticate") == [["serverName": "shared-remote"]], "Codex's sign-in doesn't ask Claude Code.")
        try attach("Codex sign-in waiting for the browser")
        try redirect("codex-remote", to: codexPath + ".mcp-callback")
        try waitForAbsence("mcp-signin-codex-remote-codex", timeout: .seconds(30))
        try assert(!exists("mcp-error"), "The Codex sign-in reports no error.")
        try assert(exists("mcp-signin-claude-other-claude") && exists("mcp-signin-codex-other-codex"), "Other servers still need theirs.")
        try attach("Both sign-ins finished")

        func mcp(_ command: [String], extra: [String: String] = [:], status: Int32 = 0) throws -> [String: Any] {
            try runCLI(["mcp"] + command + ["--task", taskID], expectedStatus: status, extraEnvironment: extra)
        }
        func result(_ response: [String: Any]) throws -> [String: Any] { try unwrap(response["result"] as? [String: Any], "result") }
        let started = try result(try mcp(["authenticate", "--provider", "claude", "--name", "claude-other"], extra: ["PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS": "2"]))
        try assert(started["authorizationUrl"] as? String == "https://auth.example.test/claude/authorize?server=claude-other", "Claude's link is returned: \(started)")
        let timedOut = try result(try mcp(["authenticate-wait", "--provider", "claude", "--name", "claude-other"], extra: ["PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS": "2"]))
        try assert(timedOut["signedIn"] as? Bool == false, "A sign-in nobody finishes doesn't sign in.")
        try assert((timedOut["error"] as? String ?? "").contains("claude-other") && (timedOut["error"] as? String ?? "").contains("in time"), "The timeout names the server: \(timedOut)")
        let codexStarted = try result(try mcp(["authenticate", "--provider", "codex", "--name", "codex-other"]))
        try assert(codexStarted["authorizationUrl"] as? String == "https://auth.example.test/codex/authorize?server=codex-other", "Codex's link is returned: \(codexStarted)")
        let codexTimedOut = try result(try mcp(["authenticate-wait", "--provider", "codex", "--name", "codex-other"], extra: ["PLAYHOUSE_E2E_MCP_LOGIN_TIMEOUT_SECONDS": "2"]))
        try assert(codexTimedOut["signedIn"] as? Bool == false, "Codex's unfinished sign-in doesn't sign in.")
        try assert((codexTimedOut["error"] as? String ?? "").contains("codex-other"), "Codex's timeout names the server: \(codexTimedOut)")
        let never = try result(try mcp(["authenticate-wait", "--provider", "claude", "--name", "never-started"]))
        try assert(never["signedIn"] as? Bool == false, "Waiting for a sign-in that was never started reports it.")
        try assert((never["error"] as? String ?? "").contains("No sign-in"), "It says no sign-in is in progress: \(never)")
        for (provider, name) in [("claude", "shared-remote"), ("codex", "codex-remote")] {
            let reported = try result(try mcp(["authenticate-wait", "--provider", provider, "--name", name]))
            try assert(reported["signedIn"] as? Bool == false, "A finished sign-in is reported once; waiting again finds none in progress.")
            try assert((reported["error"] as? String ?? "").contains("No sign-in"), "Waiting again finds none in progress: \(reported)")
        }
        try assertCLIError(try mcp(["authenticate", "--provider", "gemini", "--name", "shared-remote"], status: 2), code: "invalid_argument")
        try assertCLIError(try mcp(["authenticate", "--provider", "claude", "--name", ""], status: 2), code: "invalid_argument")
        try assert(logged(claude.path + ".mcp-authenticate").last == ["serverName": "claude-other"], "A rejected request starts nothing.")
    }
}

extension LinuxUIFixture {
    static let cases29: [String: LinuxUICase] = [
        "test_mcp_catalog_lists_repo_global_and_managed_servers": { try $0.test_mcp_catalog_lists_repo_global_and_managed_servers() },
        "test_mcp_create_update_and_delete_in_both_configs": { try $0.test_mcp_create_update_and_delete_in_both_configs() },
        "test_mcp_enable_state_and_link_persist": { try $0.test_mcp_enable_state_and_link_persist() },
        "test_mcp_fix_with_agent_starts_task_for_conflicting_servers": { try $0.test_mcp_fix_with_agent_starts_task_for_conflicting_servers() },
        "test_mcp_bridge_claude_launch_passes_shared_servers": { try $0.test_mcp_bridge_claude_launch_passes_shared_servers() },
        "test_mcp_bridge_codex_thread_gets_shared_servers": { try $0.test_mcp_bridge_codex_thread_gets_shared_servers() },
        "test_mcp_status_reports_sign_in_per_provider": { try $0.test_mcp_status_reports_sign_in_per_provider() },
        "test_mcp_authenticate_signs_in_each_provider": { try $0.test_mcp_authenticate_signs_in_each_provider() },
    ]
}
