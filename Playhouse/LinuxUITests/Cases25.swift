import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases25.swift.
extension LinuxUIFixture {
    /// The macOS `assertText`: waits for the element's label or value to read `expected`.
    @discardableResult
    func assertTokenText(_ id: String, equals expected: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        do {
            return try waitFor(id, timeout: timeout) { $0.label == expected || $0.value == expected || $0.name == expected }
        } catch {
            let current = try? query(id)
            throw LinuxUITestFailure(message: "Unexpected text for \(id): expected \(expected), found \(String(describing: current))")
        }
    }

    func openTokenStats(ofTaskID taskID: String) throws {
        try rightClick(waitFor("task-card-\(taskID)"))
        try click(waitFor("token-stats-task-menu-item", timeout: .seconds(5)))
        _ = try waitFor("token-stats-section-overview", timeout: .seconds(10))
    }

    func showTokenStatsSection(_ section: String) throws {
        try click(waitFor("token-stats-section-\(section)", timeout: .seconds(5)))
    }

    /// The number of characters of the token-waste fixture's 1,000-line log, as `WasteFixture.logLength`.
    var tokenWasteLogLength: String {
        var length = 0
        for index in 1...1000 {
            let time = String(format: "2026-11-03T10:%02d:%02dZ", index / 60 % 60, index % 60)
            let marker = index == 900 ? "NEEDLE-42 " : ""
            let line = "\(time) INFO fixture log line \(String(format: "%04d", index)) \(marker)request ok path=/api/orc/builds/\(String(format: "%04d", index))\n"
            length += line.unicodeScalars.count
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: length)) ?? String(length)
    }

    func groupedNumber(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    func runClaudeTokenWasteTurn(title: String) throws -> (taskID: String, environment: [String: String]) {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-token-waste")
        // The CLI forwards CLAUDE_CONFIG_DIR with its requests; the window's own
        // bridge requests take the same directory from PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR.
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let taskID = try unwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        _ = try runCLI(["conversation", "send", taskID, "--message", "Show token waste."], extraEnvironment: environment)
        return (taskID, environment)
    }

    /// Scrolls the raw input's list until the row sits inside it, as the macOS `revealRawInputRow`.
    @discardableResult
    func revealRawInputRow(_ id: String) throws -> AccessibleElement {
        let list = try waitFor("raw-input-list", timeout: .seconds(10))
        for _ in 0..<30 {
            if let row = try query(id), row.top >= list.top, row.bottom <= list.bottom { break }
            let row = try query(id)
            try scroll(over: list, clicks: row.map { $0.top < list.top } == true ? -3 : 3)
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try waitFor(id, timeout: .seconds(5)) { $0.top >= list.top && $0.bottom <= list.bottom }
    }

    /// Holds a Codex fixture turn open until its outcome is reported through the CLI, then
    /// releases it, as the macOS token cases drive `complete_fixture_turn`.
    func runHeldCodexTurn(taskID: String, fixtureName: String, message: String, extraEnvironment: [String: String] = [:]) throws {
        let executable = dataDirectory.appendingPathComponent(fixtureName)
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let holdMarker = URL(fileURLWithPath: executable.path + ".hold-release")
        let activeMarker = URL(fileURLWithPath: executable.path + ".turn-active")
        let releaseMarker = URL(fileURLWithPath: executable.path + ".turn-release")
        try Data().write(to: holdMarker)
        try? FileManager.default.removeItem(at: activeMarker)
        try? FileManager.default.removeItem(at: releaseMarker)
        var environment = extraEnvironment
        environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] = executable.path
        let process = try startCLIProcess(
            ["conversation", "send", taskID, "--message", message, "--answer", "color=Blue", "--answer", "token=fixture-secret"],
            extraEnvironment: environment
        )
        defer {
            if process.process.isRunning {
                try? "Release the active turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
                process.process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: activeMarker)
            try? FileManager.default.removeItem(at: releaseMarker)
            try? FileManager.default.removeItem(at: holdMarker)
        }
        try waitUntil(timeout: .seconds(10), "The fixture should hold the turn open for a CLI outcome report.") {
            FileManager.default.fileExists(atPath: activeMarker.path)
        }
        let outcome = try runCLI(["task", "outcome", taskID, "completed"])
        try assert((outcome["result"] as? [String: Any])?["outcome"] as? String == "completed", "The outcome is recorded: \(outcome)")
        try "Release the completed fixture turn.\n".write(to: releaseMarker, atomically: true, encoding: .utf8)
        _ = try finishCLIProcess(process)
    }

    func compactionList(_ taskID: String) throws -> [[String: Any]] {
        (try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any])?["contextCompactions"] as? [[String: Any]] ?? []
    }

    // case-contract: test_task_token_usage_records_claude_turn_breakdown | A task starts with no recorded tokens, and its Token Stats modal says so plainly with no totals shown. Running a real Claude Code fixture turn parses that turn's reported usage into Playhouse's four buckets, adds them to the task's running totals, and records a per-turn row naming the provider and the tools, skills and MCP servers that ran in it. A second turn adds to the totals and appends its own row rather than replacing the first, and the per-tool rollup counts the turns each tool took part in. Call-level accounting spans the main agent and its subagents: an empty task's `callUsage` reports itself unavailable, and after a turn it reports exact model-call, total-sent, output and final-transcript figures read from the session files (counting each message ID once, ignoring repeated and zero-usage lines, and including the subagent's own file), which a second turn adds to rather than replaces. A Claude turn whose session files cannot be read still counts its calls live from the stream. The task card replaces its old dot with a compact live counter of total sent, which is hidden while that total is still zero, whose tooltip names the sent total, call count and final transcript size, and both the Token Stats context-menu item and a click on the counter itself, a button that highlights on hover, open a modal labelling 'Final transcript size' and 'Total sent (incl. subagents)' beside the call and output counts, the per-tool rollup and the per-turn breakdown. Excluding cache reads (uncached input + cache write + output, subagent included) is 855 per turn, doubling after a second turn, and also reaches the live stream when the session files cannot be read; an empty task reports it unavailable. A task saved before the cache split existed (call usage without the split, plus turn-level buckets) still loads, reports its call counts and total sent, omits the per-call excluding-cache figures, and falls back to the turn buckets minus cache reads (170 for 100 input, 50 output, 400 cache read and 20 cache write); its modal hides the Excluding cache reads headline. The modal also labels 'Excluding cache reads (incl. subagents)' with its main-agent and subagent split.
    func test_task_token_usage_records_claude_turn_breakdown() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-token-usage")
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap((try runCLI([
            "task", "create", "--title", "Token usage task", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        let card = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        let counterID = "task-token-usage-counter-\(taskID)"
        try assert(try query(counterID) == nil, "A task with no recorded tokens should hide its card counter.")
        try attach("Task card hides its counter before any tokens are recorded")
        let emptySummary = try unwrap(try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any], "the empty summary")
        try assert((emptySummary["callUsage"] as? [String: Any])?["available"] as? Bool == false, "Call usage is unavailable: \(emptySummary)")
        try assert((emptySummary["callUsage"] as? [String: Any])?["totalTokensExcludingCacheReads"] == nil, "No excluding-cache figure yet")
        try assert(emptySummary["tokensExcludingCacheReads"] as? Int == 0, "Nothing excluding cache reads yet: \(emptySummary)")

        try rightClick(card)
        try click(waitFor("token-stats-task-menu-item", timeout: .seconds(5)))
        _ = try waitFor("token-stats-empty", timeout: .seconds(10))
        try assert(try query("token-stats-total") == nil, "An empty task should show no totals.")
        try attach("Token Stats modal before any turns have run")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-empty", timeout: .seconds(5))

        // "Tell me a story." is one of the fixture's few branches that reports a task outcome,
        // ending in exactly one Claude result message.
        _ = try runCLI(["conversation", "send", taskID, "--message", "Tell me a story."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Tell me a story."], extraEnvironment: environment)
        // Two fixture turns, each with two main-agent calls (sending 550 and 650)
        // and two subagent calls (300 and 340): 8 calls, 3,680 sent, final context 650.
        let counterText = "3.7K tokens sent · 8 calls · 650 final transcript"
        let counter = try waitFor(counterID, timeout: .seconds(15)) {
            $0.name == counterText || $0.label == counterText || $0.help == counterText
        }
        try attach("Task card shows its live token counter beside the time")

        // The counter is a button: its hit area is padded well past the 10pt text,
        // hovering highlights it, and clicking its edge (not the text) opens Token Stats.
        try assert(counter.height >= 20, "The counter's hit area should be taller than its small text: \(counter.bounds)")
        try assertHoverEmphasis(for: counterID)
        try attach("Token counter highlights on hover")
        try click(waitFor(counterID), atX: 0.06, y: 0.5)

        try assertTokenText("token-stats-total", equals: "3,200")
        try assertTokenText("token-stats-final-transcript", equals: "650")
        try assertTokenText("token-stats-total-sent", equals: "3,680")
        // Per turn, uncached input + cache write + output: 360 main + 495 subagent.
        try assertTokenText("token-stats-excluding-cache", equals: "1,710")
        try assertTokenText("token-stats-excluding-cache-split", equals: "Excluding cache reads: 720 main agent · 990 subagents")
        try assertTokenText("token-stats-total-calls", equals: "8 model calls · 4 main, 4 across 2 subagents")
        try assertTokenText("token-stats-output", equals: "Output 170")
        try assert(try query("token-stats-tool-Bash") != nil, "The rollup should name the tool the turns ran.")
        try assert(try queryAll("token-stats-turn-*").count == 2, "Each recorded turn should have its own row: \(try queryAll("token-stats-turn-*").map(\.id))")
        try attach("Token Stats modal breaks usage down by tool and by turn")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-total", timeout: .seconds(5))

        let summary = try unwrap(try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any], "the summary")
        try assert(summary["totalTokens"] as? Int == 3_200, "Total tokens: \(summary)")
        try assert((summary["turns"] as? [[String: Any]])?.count == 2, "Two turn rows: \(summary)")
        let calls = try unwrap(summary["callUsage"] as? [String: Any], "the call usage")
        try assert(calls["totalCalls"] as? Int == 8 && calls["totalSentTokens"] as? Int == 3_680 &&
                   calls["totalTokensExcludingCacheReads"] as? Int == 1_710, "Call totals: \(calls)")
        try assert(summary["tokensExcludingCacheReads"] as? Int == 1_710, "Excluding cache reads: \(summary)")

        // A task saved before the cache split existed: call usage without the split plus turn buckets.
        let legacyTitle = "Legacy token usage task"
        let legacyID = try unwrap((try runCLI([
            "task", "create", "--title", legacyTitle, "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the legacy task id")
        let legacySnapshots = #"{"claude:legacy":{"provider":"claude","updatedAt":800000000,"main":{"calls":2,"sentTokens":1200,"outputTokens":60,"lastContextTokens":650},"subagents":{"old":{"calls":1,"sentTokens":300,"outputTokens":10,"lastContextTokens":300}}}}"#
        // The app holds its store open, so close it before seeding the store.
        terminateApp()
        // The image has no sqlite3 shell; Python's sqlite3 module runs the same statement on the store.
        try command("/usr/bin/python3", ["-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2]); c.commit(); c.close()",
                                         dataDirectory.appendingPathComponent("Playhouse-v3.sqlite").path,
                                         "UPDATE board_tasks SET callUsageSnapshotsData = CAST('\(legacySnapshots)' AS BLOB), totalInputTokens = 100, totalOutputTokens = 50, totalCacheReadTokens = 400, totalCacheCreationTokens = 20 WHERE title = '\(legacyTitle)'"])
        // A fresh bridge daemon (its own service name, started by the relaunched app) reads the seeded row instead of a cached task.
        let freshDaemon = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).legacy-\(UUID().uuidString.prefix(8))"]
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: freshDaemon)
        defer { _ = try? cliEnvelope(["daemon", "shutdown"], status: nil, extraEnvironment: freshDaemon) }
        let legacySummary = try unwrap(try runCLI(["task", "token-usage", legacyID], extraEnvironment: freshDaemon)["result"] as? [String: Any], "the legacy summary")
        let legacyCalls = try unwrap(legacySummary["callUsage"] as? [String: Any], "the legacy call usage")
        try assert(legacyCalls["available"] as? Bool == true && legacyCalls["totalSentTokens"] as? Int == 1_500, "Legacy call usage: \(legacyCalls)")
        try assert(legacyCalls["totalTokensExcludingCacheReads"] == nil, "Without the split there is no per-call figure.")
        try assert(legacySummary["tokensExcludingCacheReads"] as? Int == 170, "The fallback is the turn buckets minus cache reads: \(legacySummary)")
        try rightClick(waitFor("task-card-\(legacyID)", timeout: .seconds(10)))
        try click(waitFor("token-stats-task-menu-item", timeout: .seconds(5)))
        try assertTokenText("token-stats-total-sent", equals: "1,500")
        try assert(try query("token-stats-excluding-cache") == nil, "A pre-split task hides the Excluding cache reads headline.")
        try attach("Token Stats modal for a task saved before the cache split")
        // Done is the modal's default button, so Return closes it.
        try keys("Return")
        try waitForAbsence("token-stats-total-sent", timeout: .seconds(10))
        try assert(calls["finalTranscriptTokens"] as? Int == 650, "Final transcript: \(calls)")
        try assert((calls["subagents"] as? [String: Any])?["count"] as? Int == 2, "Two subagents: \(calls)")
    }

    // case-contract: test_task_token_usage_records_codex_turn_breakdown | A Codex app-server fixture turn's usage reaches the same per-task totals and per-turn breakdown through Codex's own wire shape, mapping its cached-input bucket onto Playhouse's cache-read bucket and leaving cache-write at zero. The recorded turn row names Codex as its provider, Codex's input count includes its cached tokens, so the input bucket excludes them rather than counting them twice. Per-call usage notifications streamed before the turn ends, including those of a subagent thread that names its parent, reach the same call-level accounting once each (a repeated notification is ignored), and the Token Stats modal shows those Codex totals, call counts and final transcript size in the app. Excluding cache reads, the figure counts each call's uncached input plus cache write plus output, main thread and subagent alike (780), and the modal shows it with its main-agent and subagent split.
    func test_task_token_usage_records_codex_turn_breakdown() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex token usage", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Codex token usage")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        try runHeldCodexTurn(taskID: taskID, fixtureName: "codex-fixture-token-usage", message: "Complete this task.")

        // One Codex fixture turn: 3 calls (two main sending 700 and 900, one subagent
        // sending 300), 1,900 sent, and a final transcript of 900.
        let counterText = "1.9K tokens sent · 3 calls · 900 final transcript"
        _ = try waitFor("task-token-usage-counter-\(taskID)", timeout: .seconds(15)) {
            $0.name == counterText || $0.label == counterText || $0.help == counterText
        }

        try rightClick(waitFor("task-card-\(taskID)"))
        try click(waitFor("token-stats-task-menu-item", timeout: .seconds(5)))
        try assertTokenText("token-stats-total", equals: "1,050")
        try assertTokenText("token-stats-final-transcript", equals: "900")
        try assertTokenText("token-stats-total-sent", equals: "1,900")
        // Codex's input includes cached tokens: main (200+30)+(300+40), subagent 200+10.
        try assertTokenText("token-stats-excluding-cache", equals: "780")
        try assertTokenText("token-stats-excluding-cache-split", equals: "Excluding cache reads: 570 main agent · 210 subagents")
        try assertTokenText("token-stats-total-calls", equals: "3 model calls · 2 main, 1 across 1 subagent")
        try attach("Token Stats modal shows a Codex turn's usage")
        try click(waitFor("close-token-stats-button"))

        let summary = try unwrap(try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any], "the summary")
        let usage = try unwrap(summary["usage"] as? [String: Any], "the usage")
        try assert(usage["cacheReadTokens"] as? Int == 250, "Codex's cached input maps onto the cache-read bucket: \(usage)")
        try assert(usage["cacheCreationTokens"] as? Int == 0, "Codex reports no cache-write bucket: \(usage)")
        try assert((summary["turns"] as? [[String: Any]])?.first?["provider"] as? String == "codex", "The turn names Codex: \(summary)")
        try assert(usage["inputTokens"] as? Int == 650, "Codex's input count includes its cached tokens, which are not counted twice: \(usage)")
        let calls = try unwrap(summary["callUsage"] as? [String: Any], "the call usage")
        try assert(calls["totalCalls"] as? Int == 3 && calls["totalSentTokens"] as? Int == 1_900 &&
                   calls["totalTokensExcludingCacheReads"] as? Int == 780 && calls["totalOutputTokens"] as? Int == 80 &&
                   calls["finalTranscriptTokens"] as? Int == 900, "Codex call totals: \(calls)")
        try assert(summary["tokensExcludingCacheReads"] as? Int == 780, "Excluding cache reads: \(summary)")
        try assert((calls["subagents"] as? [String: Any])?["calls"] as? Int == 1, "One subagent call: \(calls)")
    }

    // case-contract: test_task_token_waste_ranks_claude_items_by_size | A task with no conversation reports its token map unavailable, with no wasters, tools or agents. After a Claude Code fixture turn whose session file logs every request (a shape, blobs, and transcript lines referenced by hash, including a parallel tool call sent as one message), the map reads the main agent and its subagent, and the main agent's final transcript tokens equal its last request's context exactly. The largest item is the MCP tool's 1,000-line log, ranked by the tokens it added, flagged as removed by the compaction, and sharing the tokens of the request it arrived in with its call by characters. The tools rollup ranks that MCP tool first by tokens added, the MCP server rollup counts its defined and called tools and what its definitions cost, the overhead lists the system prompt, each built-in tool definition and the server's definitions as sent with every request, the README read twice is one repeated result, the request that re-sent its context without the prompt cache is the one cache miss, and the compaction is counted. The Token Stats modal shows these in its Wasters, Tools & MCP and Overhead sections.
    func test_task_token_waste_ranks_claude_items_by_size() throws {
        let (taskID, environment) = try runClaudeTokenWasteTurn(title: "Claude token waste")
        let emptyID = try unwrap((try runCLI(["task", "create", "--title", "No conversation yet", "--prompt", Self.fixtureTaskPrompt,
                                              "--root", fixture.primary.path, "--provider", "claude"])["result"] as? [String: Any])?["id"] as? String, "the empty task id")
        _ = try waitFor("task-card-\(emptyID)", timeout: .seconds(10))
        try openTokenStats(ofTaskID: emptyID)
        try showTokenStatsSection("wasters")
        _ = try waitFor("token-stats-map-unavailable", timeout: .seconds(10))
        try assert(try waitFor("token-stats-raw-input-button").enabled == false, "There is no raw input to open yet.")
        try attach("A task with no conversation has no token map yet")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-map-unavailable")

        try openTokenStats(ofTaskID: taskID)
        try showTokenStatsSection("wasters")
        try assertTokenText("token-stats-waster-0-label", equals: "fixturelogs/query_logs")
        _ = try waitFor("token-stats-waster-0-removed", timeout: .seconds(5))
        try assertTokenText("token-stats-waster-0-requests", equals: "×63")
        let report = try unwrap(try runCLI(["task", "token-waste", taskID], extraEnvironment: environment)["result"] as? [String: Any], "the waste report")
        let tokensPerCopy = try unwrap((report["duplicates"] as? [[String: Any]])?.first?["tokensPerCopy"] as? Int, "the duplicate's tokens")
        try assertTokenText("token-stats-duplicate-0-copies", equals: "2 copies of \(groupedNumber(tokensPerCopy))")
        try assertTokenText("token-stats-cache-miss-0-request", equals: "Request 34")
        try attach("Wasters rank the MCP log first, then show the repeated read and the cache miss")

        try showTokenStatsSection("tools")
        try assertTokenText("token-stats-measured-tool-fixturelogs/query_logs-total", equals: "18,000")
        _ = try waitFor("token-stats-measured-tool-Bash", timeout: .seconds(5))
        try assertTokenText("token-stats-server-fixturelogs-total", equals: "18,000")
        try attach("Tools and MCP servers by the tokens they added")

        try showTokenStatsSection("overhead")
        _ = try waitFor("*", containing: "MCP server fixturelogs · 2 tool definitions", timeout: .seconds(5))
        try assert(try query("*", containing: "System prompt (part 1)") != nil, "The overhead lists the system prompt")
        try assert(try query("token-stats-agent-claude/fxw") != nil, "The subagent's file is its own agent.")
        try attach("Overhead sent with every request, and each agent")
        try click(waitFor("close-token-stats-button"))

        let top = try unwrap((report["wasters"] as? [[String: Any]])?.first, "the top waster")
        try assert(top["label"] as? String == "fixturelogs/query_logs", "The log is the largest waster: \(top)")
        try assert((report["tools"] as? [[String: Any]])?.first?["totalTokens"] as? Int == 18_000, "The MCP tool tops the tools: \(String(describing: report["tools"]))")
    }

    // case-contract: test_task_token_waste_ranks_codex_items_by_size | A Codex fixture turn whose thread and subagent have rollout files gives the same map from Codex's own format: a request was sent the instructions plus every item before its own output, the final transcript's tokens equal the last request's input exactly after a compaction replaced the history, Codex's unsaved tool definitions appear as one hidden-overhead item sent with every request, encrypted reasoning is shown by its size, the MCP tool's log is the largest item and was removed by the compaction, the repeated README read and the cache miss are reported, and the subagent's thread is its own agent. With --turn, the turn's map places each request in the turn by the rollout's own timestamps: its five main requests with the compaction, its subagent's one request, the log still the largest item, and a summary listing only that turn with its 6 model calls. The raw input's final transcript lists the hidden overhead, the instructions and the replacement history once each without the removed log, and an item's full text, from a tool output or from the replacement history, reads back exactly as Codex saved it, in chunks, with its call named. The single-request scope rebuilds each Codex request from the rollout and labels it reconstructed: the latest request is the final transcript in order, request 4 flags both README reads and both of their outputs as exact duplicates, each request's items add up to the input Codex reported with its cached share as cache read and no cache write, and the JSON export holds the base instructions and the input items exactly as saved. The Token Stats modal shows the Codex wasters, the hidden overhead and the subagent, showing the log opens its full text, and the raw input's single request reads as reconstructed, with request 4's duplicates flagged.
    func test_task_token_waste_ranks_codex_items_by_size() throws {
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex token waste", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Codex token waste")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        // The fixture writes its rollout under the Codex home the CLI forwards,
        // which must be the one the window reads its session files from.
        try runHeldCodexTurn(taskID: taskID, fixtureName: "codex-fixture-token-waste", message: "Show token waste.",
                             extraEnvironment: ["CODEX_HOME": dataDirectory.appendingPathComponent("codex-home").path])
        let threadID = try unwrap((try runCLI(["task", "get", taskID])["result"] as? [String: Any])?["codexThreadID"] as? String, "the thread id")

        try openTokenStats(ofTaskID: taskID)
        try showTokenStatsSection("wasters")
        try assertTokenText("token-stats-waster-0-label", equals: "fixturelogs/query_logs")
        _ = try waitFor("token-stats-waster-0-removed", timeout: .seconds(5))
        try assertTokenText("token-stats-cache-miss-0-request", equals: "Request 4")
        try attach("Codex wasters rank the MCP log first")
        try click(waitFor("token-stats-waster-0-show"))
        try assertTokenText("raw-input-text-label", equals: "fixturelogs/query_logs")
        let firstLine = try waitFor("raw-input-text-line-1", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: firstLine).contains("2026-11-03T10:00:01Z INFO fixture log line 0001"),
                   "The first line is the log exactly as Codex saved it: \(firstLine)")
        try attach("Showing the Codex waster opens the log as Codex saved it")
        try click(waitFor("close-raw-input-button"))
        try showTokenStatsSection("overhead")
        _ = try waitFor("*", containing: "Tool definitions and other context Codex does not save", timeout: .seconds(5))
        try assert(try query("token-stats-agent-codex/\(threadID)-subagent") != nil, "The subagent thread is its own agent.")
        try attach("Codex overhead includes the hidden tool definitions and the subagent")

        try click(waitFor("token-stats-raw-input-button"))
        try click(waitFor("raw-input-scope-request", timeout: .seconds(10)))
        try assertTokenText("raw-input-request-number", equals: "Request 5 of 5")
        try assertTokenText("raw-input-request-exactness", equals: "Reconstructed")
        try waitUntil(timeout: .seconds(5), "The view says how the Codex request was rebuilt.") {
            self.accessibleLabelOrValue(of: try self.query("raw-input-request-note")).hasPrefix("Reconstructed: Codex resends the whole history")
        }
        try assertTokenText("raw-input-request-usage", equals: "Reported input 4,400 (uncached 500 · cache read 3,900) · items add up to 4,400 · 0 repeated")
        try click(waitFor("raw-input-request-previous"))
        try assertTokenText("raw-input-request-number", equals: "Request 4 of 5")
        try revealRawInputRow("raw-input-request-row-11")
        try assertTokenText("raw-input-request-row-9-repeat", equals: "Duplicate 1 of 2")
        try assertTokenText("raw-input-request-row-11-repeat", equals: "Duplicate 2 of 2 · first at #10")
        try attach("A reconstructed Codex request flags the README read sent twice")
        try click(waitFor("close-raw-input-button"))
        try click(waitFor("close-token-stats-button"))

        let report = try unwrap(try runCLI(["task", "token-waste", taskID])["result"] as? [String: Any], "the waste report")
        let overhead = try unwrap(report["overhead"] as? [[String: Any]], "the overhead")
        try assert(overhead.contains { $0["kind"] as? String == "hiddenOverhead" && $0["everyRequest"] as? Bool == true }, "Hidden overhead: \(overhead)")
        try assert((report["agents"] as? [[String: Any]])?.first?["finalTranscriptTokens"] as? Int == 4_400, "Final transcript: \(String(describing: report["agents"]))")

        // The turn's own Token Stats place each Codex request in it by the rollout's own timestamps.
        let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
        let turnID = try unwrap((history["messages"] as? [[String: Any]])?.first {
            $0["role"] as? String == "user" && $0["text"] as? String == "Show token waste."
        }?["turnID"] as? String, "the turn id")
        let scoped = try unwrap(try runCLI(["task", "token-waste", taskID, "--turn", turnID])["result"] as? [String: Any], "the turn's map")
        let scopedAgents = try unwrap(scoped["agents"] as? [[String: Any]], "the turn's agents")
        try assert(scopedAgents.map { $0["requests"] as? Int } == [5, 1], "The turn made five main requests and its subagent's one: \(scopedAgents)")
        try assert(scopedAgents.map { $0["compactions"] as? Int } == [1, 0], "One compaction: \(scopedAgents)")
        try assert((scoped["wasters"] as? [[String: Any]])?.first?["label"] as? String == "fixturelogs/query_logs", "The log stays the largest")
        let turnUsage = try unwrap(try runCLI(["task", "token-usage", taskID, "--turn", turnID])["result"] as? [String: Any], "the turn usage")
        try assert((turnUsage["turns"] as? [[String: Any]])?.map { $0["id"] as? String } == [turnID], "Only that turn: \(turnUsage)")
        try assert((turnUsage["callUsage"] as? [String: Any])?["totalCalls"] as? Int == 6, "Six model calls: \(turnUsage)")
    }

    // case-contract: test_task_raw_input_pages_final_transcript_without_duplicates | A task with no conversation has no raw input: its page is empty and reading an item's text is not_found. After a Claude Code fixture turn, the raw input lists the final transcript with each item once across pages and without the log a compaction removed; the everything-sent scope adds what was removed, ordering by size lists the largest first, a search finds the log by a word only its full text contains, and a focus item reports its position. An item's full text reads back in chunks that end on a line break and join to the exact text, with the call that produced it named. An unknown agent or item is not_found, and an unknown order or a limit of zero is invalid_argument. In the app, View raw input opens the final transcript, scrolling loads the next page of rows, showing the largest waster opens it in the everything-sent scope with its full text, and scrolling that text reaches its last line.
    func test_task_raw_input_pages_final_transcript_without_duplicates() throws {
        let (taskID, environment) = try runClaudeTokenWasteTurn(title: "Claude raw input")
        let everything = try unwrap(try runCLI(["task", "raw-input", taskID, "--scope", "all", "--limit", "1000"],
                                               extraEnvironment: environment)["result"] as? [String: Any], "every row")
        let allRows = try unwrap(everything["rows"] as? [[String: Any]], "the rows")
        let lastRowID = try unwrap(allRows.last?["id"] as? Int, "the last row id")
        try assert(allRows.count > 100, "Enough items that the list needs a second page: \(allRows.count)")

        try openTokenStats(ofTaskID: taskID)
        try click(waitFor("token-stats-raw-input-button", timeout: .seconds(10)) { $0.enabled })
        try assertTokenText("raw-input-summary", equals: "10 items · 3,160 tokens")
        try assert(try query("raw-input-no-selection") != nil, "Nothing is selected yet")
        try attach("Raw input opens on the final transcript, each item once")

        try click(waitFor("raw-input-scope-all"))
        try waitUntil(timeout: .seconds(10), "Everything sent adds what the compaction removed.") {
            self.accessibleLabelOrValue(of: try self.query("raw-input-summary")).hasPrefix("\(allRows.count) items")
        }
        try assertTokenText("raw-input-loaded-rows", equals: "100 of \(allRows.count) loaded")
        try assert(try query("raw-input-row-\(lastRowID)") == nil, "Rows past the first page are not loaded yet.")
        let list = try waitFor("raw-input-list")
        // The loaded count, read near the top of the tree, tells when the second page arrived: a
        // query for a row that isn't there yet walks every row's accessible (seconds each).
        func loadedRows() -> String { (try? query("raw-input-loaded-rows")).flatMap { $0 }.map(accessibleLabelOrValue) ?? "" }
        for _ in 0..<20 {
            if loadedRows() == "\(allRows.count) of \(allRows.count) loaded" { break }
            try scroll(over: list, clicks: 40)
        }
        try scroll(over: list, clicks: 30)
        _ = try waitFor("raw-input-row-\(lastRowID)", timeout: .seconds(30))
        try waitUntil(timeout: .seconds(10), "The second page is fetched only once the list scrolls to its end.") {
            self.accessibleLabelOrValue(of: try self.query("raw-input-loaded-rows")) == "\(allRows.count) of \(allRows.count) loaded"
        }
        try attach("Scrolling the list loads the next page")
        try click(waitFor("close-raw-input-button"))

        try showTokenStatsSection("wasters")
        try click(waitFor("token-stats-waster-0-show", timeout: .seconds(5)))
        try assertTokenText("raw-input-text-label", equals: "fixturelogs/query_logs")
        let call = try waitFor("raw-input-text-call", timeout: .seconds(5))
        let callText = accessibleLabelOrValue(of: call)
        try assert(callText.contains("fixturelogs/query_logs") && callText.contains("5000"), "The call names the tool and its arguments: \(callText)")
        _ = try waitFor("raw-input-text-line-1", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(10), "A removed waster opens in the everything-sent scope.") {
            self.accessibleLabelOrValue(of: try self.query("raw-input-summary")).hasPrefix("\(allRows.count) items")
        }
        try attach("Showing the largest waster opens its full text")
        let logLength = tokenWasteLogLength
        try waitUntil(timeout: .seconds(10), "The loaded-characters note names the log's length") {
            self.accessibleLabelOrValue(of: try self.query("raw-input-text-loaded")).hasSuffix("of \(logLength) characters loaded")
        }
        try assert(!accessibleLabelOrValue(of: try query("raw-input-text-loaded")).hasPrefix("\(logLength) of"),
                   "Only the first chunk of the log is loaded before the text scrolls.")
        let text = try waitFor("raw-input-text")
        // As the list above: the loaded note tells when the last chunk arrived.
        for _ in 0..<30 {
            if accessibleLabelOrValue(of: try query("raw-input-text-loaded")).hasPrefix("\(logLength) of") { break }
            try scroll(over: text, clicks: 100)
        }
        // The final chunk is loaded before the reader reaches its end. Keep sending wheel
        // input until the last line is in the viewport instead of assuming a wheel distance.
        try waitUntil(timeout: .seconds(90), "Scrolling the log reaches line 1000.") {
            try scroll(over: text, clicks: 100)
            guard let line = try query("raw-input-text-line-1000", subtree: text.accessibilityPath) else { return false }
            return line.bottom > text.top && line.top < text.bottom
        }
        try assertTokenText("raw-input-text-loaded", equals: "\(logLength) of \(logLength) characters loaded")
        try attach("Scrolling the log reaches its last line")
        try click(waitFor("close-raw-input-button"))
        try click(waitFor("close-token-stats-button"))
    }

    // case-contract: test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order | After a Claude Code fixture session that resumes once its AGENTS.md changed, the raw input's single-request scope lists every item one request sent, in order and with nothing merged, and shows the latest request by default. A request after the resume carries both instruction copies in order, which differ and so are not flagged, while the date reminder sent twice word for word is flagged as a duplicate; a request before the resume carries one copy and no duplicates, and a search keeps each row's position. Each request reports Claude's input with its cache-read and cache-write split, and its items' sizes add up to that input. The request is labelled exact; its text export gives every item's full text under a header naming any duplicate, and its JSON export is the request body with the logged parameters, cache markers, system prompt, tools and messages verbatim, an earlier request's messages being a prefix of a later one's. A request number past the last is not_found, and zero or an unknown export format is invalid_argument. In the app, choosing Single request shows the latest request with its usage, both instruction copies unflagged and the repeated date reminder flagged, stepping back to a request before the resume shows one copy and no flags, Latest returns to the last request, and Copy all copies the whole request as JSON.
    func test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-instruction-resume")
        let claudeConfig = dataDirectory.appendingPathComponent("claude-config").path
        environment["CLAUDE_CONFIG_DIR"] = claudeConfig
        environment["PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR"] = claudeConfig
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let title = "Claude instruction resume"
        let taskID = try unwrap((try runCLI([
            "task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        _ = try runCLI(["conversation", "send", taskID, "--message", "Show instruction resume."], extraEnvironment: environment)

        try openTokenStats(ofTaskID: taskID)
        try click(waitFor("token-stats-raw-input-button", timeout: .seconds(10)) { $0.enabled })
        try click(waitFor("raw-input-scope-request", timeout: .seconds(10)))
        try assertTokenText("raw-input-request-number", equals: "Request 5 of 5")
        try assertTokenText("raw-input-summary", equals: "16 items · 9,100 tokens")
        try assertTokenText("raw-input-request-exactness", equals: "Exact")
        try assertTokenText("raw-input-request-usage",
                            equals: "Reported input 9,100 (uncached 2 · cache read 9,000 · cache write 98) · items add up to 9,100 · 2 repeated · source sdk")
        try assert(try waitFor("raw-input-request-next").enabled == false, "The latest request is the last one.")
        try assert(try waitFor("raw-input-request-latest").enabled == false, "Latest is already shown.")
        try assert(try query("raw-input-request-time") != nil, "The request shows when it was sent.")
        try assert(try query("raw-input-request-row-3") != nil, "The first instruction copy is listed")
        try assert(try query("raw-input-request-row-3-repeat") == nil, "The two AGENTS.md copies differ, so neither is flagged.")
        try assertTokenText("raw-input-request-row-4-repeat", equals: "Duplicate 1 of 2")
        try revealRawInputRow("raw-input-request-row-13")
        try assert(try query("raw-input-request-row-11") != nil, "The second instruction copy is listed")
        try assert(try query("raw-input-request-row-11-repeat") == nil, "The second copy differs from the first")
        try assertTokenText("raw-input-request-row-12-repeat", equals: "Duplicate 2 of 2 · first at #5")
        try assert(try query("raw-input-request-row-13-repeat") == nil, "The resumed prompt itself is not a repeat.")
        try attach("The latest request lists both AGENTS.md copies in order and flags the date reminder sent twice")

        try click(revealRawInputRow("raw-input-request-row-11"))
        let secondLine = try waitFor("raw-input-text-line-2", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: secondLine).contains("Instruction files were re-read when this session started"),
                   "The second copy is the instructions re-read on resume: \(secondLine)")
        try attach("The re-read AGENTS.md copy, selected in the request")

        try click(waitFor("raw-input-request-previous"))
        try assertTokenText("raw-input-request-number", equals: "Request 4 of 5")
        try click(waitFor("raw-input-request-previous"))
        try assertTokenText("raw-input-request-number", equals: "Request 3 of 5")
        try assertTokenText("raw-input-summary", equals: "10 items · 4,400 tokens")
        _ = try waitFor("raw-input-request-row-3", timeout: .seconds(5))
        try assert(try query("raw-input-request-row-3-repeat") == nil, "Before the resume the instructions were sent once.")
        try assert(try query("raw-input-request-row-11") == nil, "Request 3 sent only ten items.")
        try assert(accessibleLabelOrValue(of: try query("raw-input-request-usage")).contains("items add up to 4,400 · 0 repeated"),
                   "Request 3's usage adds up with no repeats")
        try attach("A request before the resume carries one AGENTS.md copy and no repeats")

        try click(waitFor("raw-input-request-latest") { $0.enabled })
        try assertTokenText("raw-input-request-number", equals: "Request 5 of 5")
        try click(waitFor("raw-input-export-format-json"))
        try setClipboard("")
        try click(waitFor("raw-input-request-copy-button"))
        try assertTokenText("raw-input-request-export-status", equals: "Copied request 5 as JSON: 16 items")
        let copied = try clipboard
        let body = try unwrap(try JSONSerialization.jsonObject(with: Data(copied.utf8)) as? [String: Any], "the copied JSON")
        let messages = try unwrap(body["messages"] as? [[String: Any]], "the copied messages")
        try assert(messages.count == 9, "The whole request, every message it sent: \(messages.count)")
        let resumed = try unwrap((messages[6]["content"] as? [[String: Any]])?.first?["text"] as? String, "the resumed text")
        try assert(resumed.contains("Instruction files were re-read"), "Message 7 is the re-read instructions")
        let original = try unwrap((messages[0]["content"] as? [[String: Any]])?.first?["text"] as? String, "the original text")
        try assert(original.contains("Codebase and user instructions are shown below"), "Message 1 is the original instructions")
        try assert(body["model"] as? String == "claude-fixture", "The request's model: \(String(describing: body["model"]))")
        try attach("Copy all copies the whole request as JSON")
        try click(waitFor("close-raw-input-button"))
        try click(waitFor("close-token-stats-button"))

        let page = try unwrap(try runCLI(["task", "raw-input", taskID, "--scope", "request", "--request", "3"],
                                         extraEnvironment: environment)["result"] as? [String: Any], "request 3")
        try assert((page["request"] as? [String: Any])?["repeatedItems"] as? Int == 0, "Request 3 has no repeats: \(page)")
    }

    // case-contract: test_claude_native_auto_compaction_and_warm_idle | Claude task launches never set CLAUDE_CODE_AUTO_COMPACT_WINDOW or any other value that shrinks or disables Claude Code's native auto-compaction, whether Playhouse's compaction triggers are on or off, and the settings no longer have a threshold: a threshold saved by an earlier build is ignored and settings load with their other values, the CLI rejects --threshold and saved settings stay unchanged. For an In Progress Claude task whose fixture session has 180,000 context tokens and has been idle 51 minutes, a scheduler tick runs one warm-idle /compact before the cache expires, records its trigger and before/after sizes in token usage, and a second tick does not compact again. Maintenance API token usage contributes to the task total. The conversation labels the maintenance activity as automatic without adding an empty assistant turn. Claude Code's own auto-compaction at its native window emits a provider auto-compaction boundary visible in the conversation and labelled Provider auto-compaction in Token Stats. The settings window shows and saves the enabled toggle, idle wait and minimum context with no threshold field, and its invalid-value alert leaves the saved value unchanged; negative and malformed integers are rejected without changing saved settings. Idle checks skip Done and Backlog tasks, contexts below the minimum, pending user-input requests, an active Claude turn, and an outstanding background task; eligible In Progress, Waiting Response, and Review tasks compact.
    func test_claude_native_auto_compaction_and_warm_idle() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-auto-compaction")
        environment["CLAUDE_CONFIG_DIR"] = dataDirectory.appendingPathComponent("claude-config").path
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        // Earlier builds saved a threshold; it must not break or leak into the loaded settings.
        try writeLegacyIntegerPreference("autoCompactionThresholdTokens", 100_000)
        let legacySettings = try unwrap((try runCLI(["settings", "get"])["result"] as? [String: Any])?["autoCompaction"] as? [String: Any], "the settings")
        try assert(legacySettings as NSDictionary == ["enabled": true, "idleMinutes": 50, "minimumTokens": 150000] as NSDictionary,
                   "A saved threshold from an earlier build is ignored: \(legacySettings)")
        let taskID = try unwrap((try runCLI([
            "task", "create", "--title", "Warm compaction", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the task id")
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        _ = try runCLI(["conversation", "send", taskID, "--message", "Hello."], extraEnvironment: environment)
        let fixtureHistory = dataDirectory.appendingPathComponent("claude-fixture-ui-auto-compaction.history")
        func fixtureTurns() throws -> [[String: Any]] {
            (try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureHistory)) as? [String: Any])?["turns"] as? [[String: Any]] ?? []
        }
        let firstTurn = try unwrap(try fixtureTurns().first, "the first fixture turn")
        try assert(firstTurn["autoCompactWindow"] == nil || firstTurn["autoCompactWindow"] is NSNull, "Claude Code must keep its native auto-compact window.")
        try assert((firstTurn["autoCompactOverrides"] as? [String: Any])?.isEmpty == true,
                   "Nothing at launch may shrink or disable Claude Code's native auto-compaction: \(firstTurn)")
        let rejectedThreshold = try runCLI(["settings", "set-auto-compaction", "--threshold", "200000"], expectedStatus: 2)
        try assertCLIError(rejectedThreshold, code: "invalid_argument")
        let savedSettings = try unwrap((try runCLI(["settings", "get"])["result"] as? [String: Any])?["autoCompaction"] as? [String: Any], "the settings")
        try assert(savedSettings["thresholdTokens"] == nil && savedSettings["idleMinutes"] as? Int == 50, "The settings no longer have a threshold: \(savedSettings)")
        _ = try runCLI(["conversation", "send", taskID, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["task", "prompt", taskID, "--text", Self.fixtureTaskPrompt, "--status", "In Progress"])
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The task is In Progress")
        let beforeUsage = try unwrap((try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any])?["totalTokens"] as? Int, "the usage")
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        let usage = try unwrap(try runCLI(["task", "token-usage", taskID])["result"] as? [String: Any], "the usage")
        try assert((usage["totalTokens"] as? Int ?? 0) - beforeUsage == 180060, "Maintenance usage counts toward the total: \(usage)")
        let compactions = try unwrap(usage["contextCompactions"] as? [[String: Any]], "the compactions")
        try assert(compactions.count == 1 && compactions.first?["trigger"] as? String == "warm-idle" &&
                   compactions.first?["preTokens"] as? Int == 180000 && compactions.first?["postTokens"] as? Int == 6000,
                   "One warm-idle compaction: \(compactions)")
        let history = try unwrap((try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])?["messages"] as? [[String: Any]], "the history")
        try assert(!history.contains { ($0["role"] as? String) == "assistant" && (($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) },
                   "A maintenance compaction must not leave an empty assistant turn.")
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(taskID).count == 1, "A second tick does not compact again")

        try openTask(id: taskID)
        let automaticActivity = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: "Context compacted automatically"),
                                           "The maintenance turn should have a labelled timeline activity.")
        try attach("Warm idle compaction is labelled in the conversation")
        try attachRegionScreenshot([automaticActivity], named: "Automatic compaction timeline row")

        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        try click(waitFor("task-token-usage-counter-\(taskID)"))
        let compactionStat = try waitFor("token-stats-compaction-0", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: compactionStat).contains("Idle, before the cache expired"),
                   "Token Stats should expose the warm-idle trigger: \(compactionStat)")
        try attach("Token Stats lists the warm-idle compaction")
        try attach("Token Stats shows the warm-idle compaction trigger", elementID: "token-stats-compaction-0")
        try click(waitFor("close-token-stats-button"))

        try openCompactionSettings()
        for identifier in ["auto-compaction-enabled-toggle", "auto-compaction-idle-minutes-field", "auto-compaction-minimum-field"] {
            _ = try waitFor(identifier, timeout: .seconds(5))
        }
        try assert(try query("auto-compaction-threshold-field") == nil,
                   "Settings must not offer a compaction threshold; each provider's native auto-compaction decides.")
        // The whole section in view, for its screenshot: the minimum field is its last row.
        _ = try revealCompactionSetting("auto-compaction-minimum-field")
        let triggersToggle = try waitFor("auto-compaction-enabled-toggle")
        try assert(triggersToggle.checked == true || triggersToggle.value == "1", "The triggers toggle is on: \(triggersToggle)")
        try assert(accessibleLabelOrValue(of: triggersToggle).contains("Playhouse compaction triggers") ||
                   (try query("*", containing: "Playhouse compaction triggers")) != nil,
                   "The toggle should name only Playhouse's own compaction triggers.")
        try assert(try waitFor("auto-compaction-idle-minutes-field").text == "50", "The idle wait reads 50")
        try assert(try waitFor("auto-compaction-minimum-field").text == "150,000", "The minimum reads 150,000")
        _ = try waitFor("*", containing: "always auto-compact a full context themselves", timeout: .seconds(5))
        // The text itself: the smallest element showing it (its containers' text includes it too).
        let nativeExplanation = try unwrap(try queryAll("*", containing: "always auto-compact a full context themselves")
            .filter { $0.bounds.count == 4 && $0.width > 0 && $0.height > 0 }
            .min { $0.width * $0.height < $1.width * $1.height }, "the native auto-compaction explanation")
        let form = try waitFor("workspace-settings-general-form")
        try assert(nativeExplanation.top >= form.top && nativeExplanation.bottom <= form.bottom,
                   "The native auto-compaction explanation should be on screen for its screenshot: \(nativeExplanation.bounds) in \(form.bounds)")
        try attach("Context compaction settings without a threshold")
        try attachRegionScreenshot([nativeExplanation], named: "Native auto-compaction stays on explanation")
        try closeCompactionSettings()

        try runCLI(["settings", "set-auto-compaction", "--enabled", "false"])
        let disabledTask = try unwrap((try runCLI([
            "task", "create", "--title", "Compaction disabled", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the disabled task id")
        _ = try runCLI(["conversation", "send", disabledTask, "--message", "Hello."], extraEnvironment: environment)
        let disabledLast = try fixtureTurns().last
        try assert(disabledLast?["autoCompactWindow"] == nil || disabledLast?["autoCompactWindow"] is NSNull,
                   "Disabling Playhouse's triggers must not set Claude's auto-compact window.")
        try assert((disabledLast?["autoCompactOverrides"] as? [String: Any])?.isEmpty == true,
                   "Disabling Playhouse's triggers must not turn off Claude Code's native auto-compaction.")

        try runCLI(["settings", "set-auto-compaction", "--enabled", "true"])
        let nativeTask = try unwrap((try runCLI([
            "task", "create", "--title", "Native compaction", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])?["id"] as? String, "the native task id")
        _ = try runCLI(["conversation", "send", nativeTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", nativeTask, "--message", "fill context to 210000 tokens"], extraEnvironment: environment)
        let nativeUsage = try compactionList(nativeTask)
        try assert(nativeUsage.last?["trigger"] as? String == "threshold" && nativeUsage.last?["preTokens"] as? Int == 210000,
                   "The provider's own compaction is recorded: \(nativeUsage)")
        try openTask(id: nativeTask)
        let nativeRow = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: "Context compacted automatically"),
                                   "Claude Code's native auto-compaction boundary should be visible as automatic compaction.")
        try assert(accessibleLabelOrValue(of: nativeRow).contains("Provider auto-compaction") || nativeRow.name.contains("Provider auto-compaction"),
                   "The row should credit the provider's own auto-compaction: \(nativeRow)")
        try attach("Claude native auto-compaction in the conversation")
        try attachRegionScreenshot([nativeRow], named: "Claude native auto-compaction row")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        try click(waitFor("task-token-usage-counter-\(nativeTask)"))
        let nativeStat = try waitFor("token-stats-compaction-0", timeout: .seconds(10))
        try assert(pluginText(nativeStat).contains("Provider auto-compaction") || accessibleLabelOrValue(of: nativeStat).contains("Provider auto-compaction"),
                   "Token Stats labels the provider's own auto-compaction: \(nativeStat)")
        try attach("Token Stats records provider auto-compaction")
        try attach("Token Stats shows provider auto-compaction", elementID: "token-stats-compaction-0")
        try click(waitFor("close-token-stats-button"))

        try openCompactionSettings()
        try click(revealCompactionSetting("auto-compaction-enabled-toggle"))
        try waitUntil(timeout: .seconds(10), "The visible toggle should disable automatic compaction in persisted settings.") {
            (((try? self.runCLI(["settings", "get"])["result"] as? [String: Any])?["autoCompaction"] as? [String: Any])?["enabled"] as? Bool) == false
        }
        try click(revealCompactionSetting("auto-compaction-enabled-toggle"))
        func enter(_ id: String, _ text: String) throws {
            if text.hasPrefix("-") {
                // xdotool type would read a leading minus as one of its options, so it is a key press.
                try replaceText(in: revealCompactionSetting(id), with: "")
                try keys("minus")
                try type(String(text.dropFirst()))
            } else {
                try replaceText(in: revealCompactionSetting(id), with: text)
            }
            try keys("Return")
        }
        try enter("auto-compaction-idle-minutes-field", "49")
        try enter("auto-compaction-minimum-field", "160000")
        try waitUntil(timeout: .seconds(10), "The visible idle and minimum fields should persist through the shared settings manager.") {
            guard let compaction = (try? self.runCLI(["settings", "get"])["result"] as? [String: Any])?["autoCompaction"] as? [String: Any] else { return false }
            return compaction["idleMinutes"] as? Int == 49 && compaction["minimumTokens"] as? Int == 160000 && compaction["enabled"] as? Bool == true
        }
        try runCLI(["settings", "set-auto-compaction", "--idle-minutes", "50", "--minimum", "150000"])
        try enter("auto-compaction-idle-minutes-field", "60")
        let alert = try waitForSaveErrorAlert()
        try assert(alert.contains("Couldn't save"), "The validation alert should identify the failed context compaction setting: \(alert)")
        let savedAfterRejection = try unwrap(try runCLI(["settings", "get"])["result"] as? [String: Any], "the settings")
        try assert((savedAfterRejection["autoCompaction"] as? [String: Any])?["idleMinutes"] as? Int == 50,
                   "A rejected visible value must leave persisted settings unchanged: \(savedAfterRejection)")
        try attach("Context compaction setting validation alert")
        try attach("Invalid context compaction setting shows a save error", elementID: "alert")
        try dismissAlert("OK")
        for (identifier, invalid, key, expected) in [
            ("auto-compaction-minimum-field", "-100000", "minimumTokens", 150000),
            ("auto-compaction-minimum-field", "200000x", "minimumTokens", 150000),
            ("auto-compaction-idle-minutes-field", "5.5", "idleMinutes", 50),
        ] {
            try enter(identifier, invalid)
            _ = try waitForSaveErrorAlert()
            try dismissAlert("OK")
            let saved = try unwrap((try runCLI(["settings", "get"])["result"] as? [String: Any])?["autoCompaction"] as? [String: Any], "the settings")
            try assert(saved[key] as? Int == expected, "Malformed \(invalid) leaves \(key) at \(expected): \(saved)")
        }
        try closeCompactionSettings()

        func makeIdleTask(_ title: String, root: String) throws -> String {
            try unwrap((try runCLI(["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt, "--provider", "claude", "--root", root])["result"]
                        as? [String: Any])?["id"] as? String, "the \(title) id")
        }
        let backlogTask = try makeIdleTask("Backlog compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", backlogTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", backlogTask, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["task", "prompt", backlogTask, "--text", "Saved in Backlog", "--status", "Backlog"])
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try taskRecord(id: backlogTask)?["status"] as? String == "Backlog", "The Backlog task stays in Backlog")
        try assert(try compactionList(backlogTask).isEmpty, "A Backlog task is not compacted")

        let pendingTask = try makeIdleTask("Pending question compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", pendingTask, "--message", "finish while a structured question remains pending; fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        try assert((try runCLI(["conversation", "history", pendingTask], extraEnvironment: environment)["result"] as? [String: Any])?["pendingUserInputRequest"] != nil,
                   "The fixture must leave a real user-input request pending before the idle tick.")
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert((try runCLI(["conversation", "history", pendingTask], extraEnvironment: environment)["result"] as? [String: Any])?["pendingUserInputRequest"] != nil,
                   "The idle tick must preserve the pending user-input request.")
        try assert(try compactionList(pendingTask).isEmpty, "A pending question blocks compaction")

        let waitingTask = try makeIdleTask("Waiting response compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", waitingTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", waitingTask, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        try assert(try taskRecord(id: waitingTask)?["status"] as? String == "Waiting Response", "The task waits for a response")
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(waitingTask).first?["trigger"] as? String == "warm-idle", "A Waiting Response task compacts")

        let reviewTask = try makeIdleTask("Review compaction", root: fixture.custom.path)
        _ = try runCLI(["conversation", "send", reviewTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", reviewTask, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["task", "move", reviewTask, "Review"])
        try assert(try taskRecord(id: reviewTask)?["status"] as? String == "Review", "The task is in Review")
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(reviewTask).first?["trigger"] as? String == "warm-idle", "A Review task compacts")

        let smallTask = try makeIdleTask("Small context compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", smallTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", smallTask, "--message", "fill context to 100000 tokens 51 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(smallTask).isEmpty, "A context below the minimum is not compacted")

        let doneTask = try makeIdleTask("Done compaction", root: fixture.custom.path)
        _ = try runCLI(["conversation", "send", doneTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", doneTask, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["task", "move", doneTask, "Review"])
        _ = try runCLI(["task", "move", doneTask, "Done"])
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try taskRecord(id: doneTask)?["status"] as? String == "Done", "The task stays Done")
        try assert(try compactionList(doneTask).isEmpty, "A Done task is not compacted")

        let executable = try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"], "the fixture path")
        let backgroundTask = try makeIdleTask("Background task compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", backgroundTask, "--message", "Hello."], extraEnvironment: environment)
        let backgroundReady = URL(fileURLWithPath: executable + ".compaction-background-ready")
        let backgroundRelease = URL(fileURLWithPath: executable + ".compaction-background-release")
        try? FileManager.default.removeItem(at: backgroundReady)
        try? FileManager.default.removeItem(at: backgroundRelease)
        let background = try startCLIProcess(["conversation", "send", backgroundTask, "--message",
                                              "hold background task for compaction; fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(15), "Claude should report the outstanding background task before the scheduler tick.") {
            FileManager.default.fileExists(atPath: backgroundReady.path)
        }
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(backgroundTask).isEmpty, "An outstanding background task blocks compaction")
        try Data().write(to: backgroundRelease)
        _ = try finishCLIProcess(background)

        let busyTask = try makeIdleTask("Busy compaction", root: fixture.primary.path)
        _ = try runCLI(["conversation", "send", busyTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", busyTask, "--message", "fill context to 180000 tokens 51 minutes ago"], extraEnvironment: environment)
        let readyURL = URL(fileURLWithPath: executable + ".concurrent-turn-ready")
        let releaseURL = URL(fileURLWithPath: executable + ".concurrent-turn-release")
        try? FileManager.default.removeItem(at: readyURL)
        try? FileManager.default.removeItem(at: releaseURL)
        let busy = try startCLIProcess(["conversation", "send", busyTask, "--message", "hold-claude-turn-for-concurrency"], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(15), "The Claude provider turn should be active before scheduler evaluation.") {
            FileManager.default.fileExists(atPath: readyURL.path)
        }
        _ = try runCLI(["schedule", "tick"], extraEnvironment: environment)
        try assert(try compactionList(busyTask).isEmpty, "An active turn blocks compaction")
        try Data().write(to: releaseURL)
        _ = try finishCLIProcess(busy)
    }

    /// An earlier build's integer preference, written straight into the preferences suite the app
    /// and daemon read, as the macOS case's `defaults write`.
    func writeLegacyIntegerPreference(_ key: String, _ value: Int) throws {
        let script = """
            import plistlib, sys, os
            path = sys.argv[1]
            data = {}
            if os.path.exists(path):
                with open(path, 'rb') as f:
                    try: data = plistlib.load(f)
                    except Exception: data = {}
            data[sys.argv[2]] = int(sys.argv[3])
            with open(path, 'wb') as f: plistlib.dump(data, f)
            """
        try command("/usr/bin/python3", ["-c", script, preferencesSuiteName.hasSuffix(".plist") ? preferencesSuiteName : preferencesSuiteName + ".plist", key, String(value)])
    }

    func openCompactionSettings() throws {
        // A closing Token Stats sheet keeps the keyboard until its window is gone, and Ctrl+,
        // belongs to the main window, which gets the keyboard back as the sheet closes.
        try waitForAbsence("close-token-stats-button", timeout: .seconds(10))
        let main = try mainWindowID()
        func activeWindow() -> String {
            String(decoding: (try? command("/usr/bin/xdotool", ["getactivewindow"])) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        try waitUntil(timeout: .seconds(10), "The main window gets the keyboard back once the sheet closes: \(activeWindow()) vs \(main)") {
            activeWindow() == main
        }
        try keys("ctrl+comma")
        _ = try waitFor("auto-compaction-enabled-toggle", timeout: .seconds(10))
    }

    /// The settings form's validation alert, whose title names the failed setting ("Couldn't save
    /// context compaction setting"); returns its title, as macOS finds a text containing "Couldn't save".
    func waitForSaveErrorAlert() throws -> String {
        _ = try waitFor("alert", timeout: .seconds(10))
        return accessibleLabelOrValue(of: try waitFor("alert-title", timeout: .seconds(10)) { self.accessibleLabelOrValue(of: $0).contains("Couldn't save") })
    }

    /// Scrolls the Settings form until `id` lies inside the form's visible bounds, as macOS's
    /// `scrollFullyIntoView` (Linux shows the form in a 420-point scroll view).
    @discardableResult
    func revealCompactionSetting(_ id: String) throws -> AccessibleElement {
        let form = try waitFor("workspace-settings-general-form", timeout: .seconds(10))
        func inside(_ element: AccessibleElement) -> Bool { element.top >= form.top && element.bottom <= form.bottom }
        var target = try waitFor(id, timeout: .seconds(10))
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(form.midX), String(form.midY)])
        for _ in 0..<40 {
            guard !inside(target) else { break }
            _ = try command("/usr/bin/xdotool", ["click", target.top < form.top ? "4" : "5"])
            Thread.sleep(forTimeInterval: 0.15)
            target = try waitFor(id)
        }
        try assert(inside(target), "\(id) should scroll into the Settings form's visible part: \(target.bounds) in \(form.bounds)")
        return target
    }

    /// Linux shows Settings as a page of the main window, closed by its Back button (macOS: Cmd-W
    /// closes the Settings window).
    func closeCompactionSettings() throws {
        try click(waitFor("close-workspace-settings"))
        try waitForAbsence("auto-compaction-enabled-toggle", timeout: .seconds(10))
    }
}

extension LinuxUIFixture {
    static let cases25: [String: LinuxUICase] = [
        "test_task_token_usage_records_claude_turn_breakdown": { try $0.test_task_token_usage_records_claude_turn_breakdown() },
        "test_task_token_usage_records_codex_turn_breakdown": { try $0.test_task_token_usage_records_codex_turn_breakdown() },
        "test_task_token_waste_ranks_claude_items_by_size": { try $0.test_task_token_waste_ranks_claude_items_by_size() },
        "test_task_token_waste_ranks_codex_items_by_size": { try $0.test_task_token_waste_ranks_codex_items_by_size() },
        "test_task_raw_input_pages_final_transcript_without_duplicates": { try $0.test_task_raw_input_pages_final_transcript_without_duplicates() },
        "test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order": { try $0.test_task_raw_input_single_request_lists_resumed_instruction_copies_in_order() },
        "test_claude_native_auto_compaction_and_warm_idle": { try $0.test_claude_native_auto_compaction_and_warm_idle() },
    ]
}
