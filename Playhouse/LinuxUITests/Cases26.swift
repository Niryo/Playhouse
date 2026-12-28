import Foundation
import Glibc

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases26.swift.
extension LinuxUIFixture {
    // case-contract: test_claude_cold_resume_and_model_switch_compaction | A Claude session with more than the minimum context is compacted before the next real prompt after its cache has been idle for over 60 minutes, and again before a model switch. The cold-resume and model-switch triggers are persisted with context sizes, each `/compact` fixture turn precedes the real prompt, the visible maintenance rows precede their corresponding prompts, and a model switch runs `/compact` with the old model before the requested model starts. When the cache is expired and automatic compaction is disabled, the first resumed response with near-zero cache reads and a large cache write records one cache miss, visible in Token Stats. If Claude reports a failed maintenance turn without a compaction result, the failed maintenance row is recorded, the event is marked unsuccessful, and the user's prompt still runs and appears in history. Failed attempts are labelled as failures in the conversation and Token Stats. Stopping during compaction prevents the submitted work from starting.
    func test_claude_cold_resume_and_model_switch_compaction() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-resume-compaction")
        environment["CLAUDE_CONFIG_DIR"] = dataDirectory.appendingPathComponent("claude-config").path
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_REPORT_OUTCOME"] = "1"
        let executable = URL(fileURLWithPath: try unwrap(environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]))
        claudeFixtureExecutable = executable.path
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        let historyURL = executable.appendingPathExtension("history")
        func fixtureTurns() throws -> [[String: Any]] {
            try unwrap((try JSONSerialization.jsonObject(with: Data(contentsOf: historyURL)) as? [String: Any])?["turns"] as? [[String: Any]], "the fixture turns")
        }

        let coldTask = try unwrap(try cli([
            "task", "create", "--title", "Cold resume", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try waitFor("task-card-\(coldTask)", timeout: .seconds(10))
        _ = try runCLI(["conversation", "send", coldTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", coldTask, "--message", "fill context to 180000 tokens 61 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", coldTask, "--message", "Resume after cache expiry."], extraEnvironment: environment)
        let coldUsage = try unwrap(try cli(["task", "token-usage", coldTask])["contextCompactions"] as? [[String: Any]])
        try assert(coldUsage.last?["trigger"] as? String == "cold-resume", "The cold resume compacts first: \(coldUsage)")
        let coldHistory = try fixtureTurns()
        let coldPromptIndex = try unwrap(coldHistory.firstIndex { ($0["userText"] as? String) == "Resume after cache expiry." })
        try assert(coldHistory[coldPromptIndex - 1]["userText"] as? String == "/compact", "/compact runs before the resumed prompt.")
        try openTask(named: "Cold resume")
        try assertCompactionRowPrecedesPrompt26(taskID: coldTask, row: "Context compacted automatically", prompt: "Resume after cache expiry.",
                                                screenshot: "Cold-resume compaction appears in the conversation",
                                                rowScreenshot: "Cold-resume compaction timeline row")

        let switchTask = try unwrap(try cli([
            "task", "create", "--title", "Model switch", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", switchTask, "--message", "Hello.", "--model", "claude-haiku-4-5"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", switchTask, "--message", "fill context to 180000 tokens", "--model", "claude-haiku-4-5"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", switchTask, "--message", "Switch models now.", "--model", "claude-sonnet-4-6"], extraEnvironment: environment)
        let switchUsage = try unwrap(try cli(["task", "token-usage", switchTask])["contextCompactions"] as? [[String: Any]])
        try assert(switchUsage.last?["trigger"] as? String == "model-switch", "The model switch compacts first: \(switchUsage)")
        let switchHistory = try fixtureTurns()
        let promptIndex = try unwrap(switchHistory.firstIndex { ($0["userText"] as? String) == "Switch models now." })
        let compact = switchHistory[promptIndex - 1]
        try assert(compact["userText"] as? String == "/compact", "/compact runs before the switched prompt.")
        let compactArgs = try unwrap(compact["arguments"] as? [String])
        let compactModel = try unwrap(compactArgs.firstIndex(of: "--model"), "the /compact model flag")
        try assert(compactArgs[compactModel + 1] == "claude-haiku-4-5", "/compact runs with the old model: \(compactArgs)")
        let promptArgs = try unwrap(switchHistory[promptIndex]["arguments"] as? [String])
        let promptModel = try unwrap(promptArgs.firstIndex(of: "--model"), "the prompt's model flag")
        try assert(promptArgs[promptModel + 1] == "claude-sonnet-4-6", "The prompt runs with the requested model: \(promptArgs)")
        try openTask(named: "Model switch")
        try assertCompactionRowPrecedesPrompt26(taskID: switchTask, row: "Context compacted automatically", prompt: "Switch models now.",
                                                screenshot: "Model-switch compaction row in conversation",
                                                rowScreenshot: "Model-switch compaction timeline row")

        _ = try cli(["settings", "set-auto-compaction", "--enabled", "false"])
        let cacheEnvironment = environment.merging(["PLAYHOUSE_E2E_CLAUDE_FIXTURE_CACHE_MISS": "1"]) { _, new in new }
        let cacheTask = try unwrap(try cli([
            "task", "create", "--title", "Resume cache miss", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", cacheTask, "--message", "Hello."], extraEnvironment: cacheEnvironment)
        _ = try runCLI(["conversation", "send", cacheTask, "--message", "fill context to 180000 tokens 61 minutes ago"], extraEnvironment: cacheEnvironment)
        _ = try runCLI(["conversation", "send", cacheTask, "--message", "Resume with a cold cache."], extraEnvironment: cacheEnvironment)
        let cacheUsage = try cli(["task", "token-usage", cacheTask])
        let cacheMisses = try unwrap(cacheUsage["promptCacheMisses"] as? [[String: Any]])
        try assert(cacheMisses.count == 1, "One cache miss is recorded: \(cacheMisses)")
        try assert(cacheMisses.first?["cacheReadTokens"] as? Int == 0, "The miss read nothing from the cache.")
        try assert(cacheMisses.first?["cacheWriteTokens"] as? Int == 250000, "The miss rewrote the whole cache.")
        try openTask(named: "Resume cache miss")
        try backToBoardIfNeeded()
        try click(waitFor("task-token-usage-counter-\(cacheTask)", timeout: .seconds(10)))
        let cacheMissStat = try waitFor("token-stats-resume-cache-miss-0", timeout: .seconds(10))
        let cacheMissStatText = pluginText(cacheMissStat).lowercased()
        try assert(cacheMissStatText.contains("resume cache miss"), "Token Stats names the miss: \(cacheMissStatText)")
        try assert(cacheMissStatText.contains("cache read 0 tokens"), "Token Stats shows the empty read: \(cacheMissStatText)")
        try assert(cacheMissStatText.contains("250,000"), "The full rewritten-token count should remain accessible: \(cacheMissStatText)")
        try attach("Token Stats records a resume cache miss")
        try attach("Token Stats shows a resumed cache miss", elementID: "token-stats-resume-cache-miss-0")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-resume-cache-miss-0", timeout: .seconds(5))

        _ = try cli(["settings", "set-auto-compaction", "--enabled", "true"])
        let failureMarker = URL(fileURLWithPath: executable.path + ".compact-fail-without-result")
        try Data().write(to: failureMarker)
        let failureTask = try unwrap(try cli([
            "task", "create", "--title", "Failed Claude compaction", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", failureTask, "--message", "Hello."], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", failureTask, "--message", "fill context to 180000 tokens 61 minutes ago"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", failureTask, "--message", "Continue after failed compaction."], extraEnvironment: environment)
        try? FileManager.default.removeItem(at: failureMarker)
        let failedEvents = try unwrap(try cli(["task", "token-usage", failureTask])["contextCompactions"] as? [[String: Any]])
        try assert(failedEvents.last?["trigger"] as? String == "cold-resume", "The failed attempt was a cold resume.")
        try assert(failedEvents.last?["succeeded"] as? Bool == false, "The failed attempt is marked unsuccessful.")
        let failedHistory = try cli(["conversation", "history", failureTask])
        let failedRow = try unwrap((failedHistory["activities"] as? [[String: Any]])?.first { $0["isContextCompaction"] as? Bool == true }, "the failed row")
        try assert(failedRow["status"] as? String == "failed", "The maintenance row is failed.")
        try assert((failedHistory["messages"] as? [[String: Any]] ?? []).contains { $0["text"] as? String == "Continue after failed compaction." },
                   "The prompt still runs.")
        try openTask(named: "Failed Claude compaction")
        let failedRowID = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: "Automatic context compaction failed")?.id,
                                     "The failed compaction row should be present in the conversation.")
        try assert(try revealInConversation(failedRowID), "The compaction row must be visible before its screenshot.")
        try attach("Failed Claude compaction row in conversation")
        try attach("Failed automatic compaction timeline row", elementID: failedRowID)
        try backToBoardIfNeeded()
        try click(waitFor("task-token-usage-counter-\(failureTask)", timeout: .seconds(10)))
        let failedStat = try waitFor("token-stats-compaction-0", timeout: .seconds(10))
        try assert(pluginText(failedStat).contains("Compaction failed"), "Token Stats names the failure: \(pluginText(failedStat))")
        try attach("Token Stats identifies a failed compaction", elementID: "token-stats-compaction-0")
        try click(waitFor("close-token-stats-button"))
        try waitForAbsence("token-stats-compaction-0", timeout: .seconds(5))

        _ = try runCLI(["conversation", "send", failureTask, "--message", "fill context to 180000 tokens 61 minutes ago"], extraEnvironment: environment)
        let hold = URL(fileURLWithPath: executable.path + ".compact-hold")
        let ready = URL(fileURLWithPath: executable.path + ".compact-ready")
        try Data().write(to: hold)
        defer { try? FileManager.default.removeItem(at: hold) }
        let stoppedSend = try startCLIProcess(["conversation", "send", failureTask, "--message", "Must not run after Stop."], extraEnvironment: environment)
        try waitUntil(timeout: .seconds(15), "The compaction is held.") { FileManager.default.fileExists(atPath: ready.path) }
        _ = try runCLI(["conversation", "stop", failureTask], extraEnvironment: environment)
        _ = try finishCLIProcess(stoppedSend, expectedStatus: 1)
        try assert(!(try fixtureTurns()).contains { $0["userText"] as? String == "Must not run after Stop." }, "Stopping during compaction prevents the work from starting.")
        try assert(try cli(["task", "get", failureTask])["status"] as? String == "Waiting Response", "The stopped task waits for a response.")
    }

    // case-contract: test_codex_context_compaction_native_and_model_switch | With a 150,000-token minimum, a Codex task reporting 900,000 context tokens runs its next same-model prompt without calling thread/compact/start or recording a compaction event, leaving the large context to Codex's native auto-compaction, and Playhouse passes no model_auto_compact_token_limit in its thread config. After a same-model turn records 220,000 context tokens, switching models compacts through the RPC first, records the old model and model-switch trigger, and waits for the matching successful terminal notification before turn/start. A failure after the initial acknowledgment is recorded as unsuccessful while the prompt still runs. If the app-server rejects compaction, Playhouse records a failed activity and event but continues the prompt. Codex uses reported context and model changes; its path does not depend on Claude's prompt-cache TTL or warm-idle scheduler.
    func test_codex_context_compaction_native_and_model_switch() throws {
        let executable = dataDirectory.appendingPathComponent("codex-fixture-ui-native-compaction")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        codexFixtureExecutable = executable.path
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path, "PLAYHOUSE_E2E_CODEX_CONTEXT_TOKENS": "900000"]
        let contextTokensFile = URL(fileURLWithPath: executable.path + ".context-tokens")
        try Data("900000".utf8).write(to: contextTokensFile)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        _ = try cli(["settings", "set-auto-compaction", "--minimum", "150000"])
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Codex native compaction", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])["id"] as? String)
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        func fixtureRecord() throws -> [String: Any] {
            try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable.path + ".history"))) as? [String: Any])
        }
        func rpcMethods() throws -> [String] { ((try fixtureRecord())["rpcOrder"] as? [[String: Any]] ?? []).map { $0["method"] as? String ?? "" } }
        _ = try runCLI(["conversation", "send", taskID, "--message", "First Codex turn.", "--model", "gpt-6-sol"], extraEnvironment: environment)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Continue with a large context.", "--model", "gpt-6-sol"], extraEnvironment: environment)
        let compactions = try unwrap(try cli(["task", "token-usage", taskID])["contextCompactions"] as? [[String: Any]])
        try assert(compactions.isEmpty, "A large Codex context with no model switch is left to Codex's native auto-compaction.")
        try assert(try rpcMethods() == ["turn/start", "turn/start"], "Playhouse must not compact a same-model Codex turn on context size.")
        let sentThreadConfig = try unwrap((try fixtureRecord())["threadStartConfig"], "The fixture must record the thread config Playhouse sent.")
        let threadConfig = try JSONSerialization.data(withJSONObject: sentThreadConfig as? [String: Any] ?? [:])
        try assert(!String(decoding: threadConfig, as: UTF8.self).contains("auto_compact"),
                   "The thread config must leave Codex's model_auto_compact_token_limit to the user's config or Codex's default.")
        let launchArgumentsFile = (codexFixtureStateDirectory ?? dataDirectory).appendingPathComponent(executable.lastPathComponent + ".launch-args")
        let launchArguments = try unwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: launchArgumentsFile)) as? [String])
        try assert(!launchArguments.contains { $0.contains("auto_compact") }, "\(launchArguments)")
        let nativeHistory = try cli(["conversation", "history", taskID])
        try assert(!(nativeHistory["activities"] as? [[String: Any]] ?? []).contains { $0["isContextCompaction"] as? Bool == true }, "No compaction activity is recorded.")
        let nativePrompt = try unwrap((nativeHistory["messages"] as? [[String: Any]])?.first {
            $0["role"] as? String == "user" && $0["text"] as? String == "Continue with a large context."
        })
        try openTask(named: "Codex native compaction")
        let nativePromptID = "user-message-\(try unwrap(nativePrompt["id"] as? String))"
        try assert(try scrollTranscriptUntilExists(nativePromptID) != nil, "The large-context Codex prompt should be visible in the conversation.")
        try assert(try query("context-compaction-row-*") == nil, "No Playhouse compaction row precedes a same-model Codex prompt.")
        try attach("Codex large-context prompt runs without a Playhouse compaction")
        try attach("Codex large-context prompt row", elementID: nativePromptID)
        try backToBoardIfNeeded()

        try Data("220000".utf8).write(to: contextTokensFile)
        _ = try runCLI(["conversation", "send", taskID, "--message", "Grow context before switching models.", "--model", "gpt-6-sol"], extraEnvironment: environment)
        let switchOrderCount = try rpcMethods().count
        _ = try runCLI(["conversation", "send", taskID, "--message", "Switch to Luna.", "--model", "gpt-6-luna"], extraEnvironment: environment)
        let switchEvents = try unwrap(try cli(["task", "token-usage", taskID])["contextCompactions"] as? [[String: Any]])
        try assert(switchEvents.last?["trigger"] as? String == "model-switch", "The switch compacts: \(switchEvents)")
        try assert(switchEvents.last?["model"] as? String == "gpt-6-sol", "The compaction records the old model.")
        try assert(switchEvents.last?["preTokens"] as? Int == 220000, "The compaction records the context size.")
        let methods = try rpcMethods()
        try assert(Array(methods.dropFirst(switchOrderCount)) == ["thread/compact/start", "compaction/completed", "turn/start"],
                   "The switch compacts and waits for completion before starting the turn: \(methods)")
        try openTask(named: "Codex native compaction")
        try assertCompactionRowPrecedesPrompt26(taskID: taskID, row: "Model switch", prompt: "Switch to Luna.",
                                                screenshot: "Codex model-switch compaction row in conversation",
                                                rowScreenshot: "Codex model-switch compaction row")

        let failureMarker = URL(fileURLWithPath: executable.path + ".compact-fail")
        try Data().write(to: failureMarker)
        let failureOrderCount = methods.count
        _ = try runCLI(["conversation", "send", taskID, "--message", "Continue after failed compaction.", "--model", "gpt-6-sol"], extraEnvironment: environment)
        try? FileManager.default.removeItem(at: failureMarker)
        let failureEvents = try unwrap(try cli(["task", "token-usage", taskID])["contextCompactions"] as? [[String: Any]])
        try assert(failureEvents.last?["succeeded"] as? Bool == false, "A rejected compaction is unsuccessful.")
        let failureHistory = try cli(["conversation", "history", taskID])
        let failureActivity = try unwrap((failureHistory["activities"] as? [[String: Any]])?.first {
            $0["title"] as? String == "Automatic context compaction failed" && $0["status"] as? String == "failed"
        }, "the failed compaction activity")
        try assert(failureActivity["status"] as? String == "failed", "The activity is failed.")
        try assert((failureHistory["messages"] as? [[String: Any]] ?? []).contains { $0["text"] as? String == "Continue after failed compaction." }, "The prompt still runs.")
        try assert(Array(try rpcMethods().dropFirst(failureOrderCount)) == ["thread/compact/start", "turn/start"], "The prompt starts after the rejection.")
        try openTask(named: "Codex native compaction")
        let failureRowID = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: "Automatic context compaction failed")?.id,
                                      "The failed Codex compaction row should be present in the conversation.")
        try assert(try revealInConversation(failureRowID), "The compaction row must be visible before its screenshot.")
        try attach("Codex failed compaction row in conversation")
        try attach("Codex compaction failure timeline row", elementID: failureRowID)
        let terminalFailure = URL(fileURLWithPath: executable.path + ".compact-terminal-fail")
        try Data().write(to: terminalFailure)
        defer { try? FileManager.default.removeItem(at: terminalFailure) }
        _ = try runCLI(["conversation", "send", taskID, "--message", "Continue after asynchronous failure.", "--model", "gpt-6-luna"], extraEnvironment: environment)
        let terminalEvents = try unwrap(try cli(["task", "token-usage", taskID])["contextCompactions"] as? [[String: Any]])
        try assert(terminalEvents.count == failureEvents.count + 1, "The asynchronous failure records one more event.")
        try assert(terminalEvents.last?["succeeded"] as? Bool == false, "The asynchronous failure is unsuccessful.")
        let terminalHistory = try cli(["conversation", "history", taskID])
        try assert((terminalHistory["messages"] as? [[String: Any]] ?? []).contains { $0["text"] as? String == "Continue after asynchronous failure." },
                   "The prompt still runs after an asynchronous failure.")
    }

    // case-contract: test_claude_compaction_shows_one_row | A Claude compaction is one conversation row. A provider auto-compaction whose start Claude Code reports twice under different ids before its boundary leaves exactly one completed compaction row in the latest turn's history, with no row still in progress. A compaction that starts before the daemon is killed and ends after it, so its boundary reaches a daemon that never saw the row reported for its start, shows one in-progress row while the turn runs, before and after the restart, then one completed row with its context sizes as soon as the boundary arrives while the turn is still running, and records one compaction event. A long turn that compacts twice shows each compaction where it happened: the first after the text and tool call written before it and before the summary message Claude Code continues from, the second between the messages written after the first and its own summary, never stacked after the turn's last message. Compaction rows stored without the message they follow are placed the same way, by when each compaction finished. The row keeps the compaction's first reported start, across a daemon restart too, so its running time never restarts. A turn that is stopped during its compaction, or whose agent dies with the daemon, leaves one interrupted row titled Context compaction stopped, never a row still in progress.
    func test_claude_compaction_shows_one_row() throws {
        func compactionRows(_ taskID: String, environment: [String: String] = [:]) throws -> [[String: Any]] {
            let history = try cli(["conversation", "history", taskID], extraEnvironment: environment)
            return (history["activities"] as? [[String: Any]] ?? []).filter { $0["isContextCompaction"] as? Bool == true }
        }

        var thresholdEnvironment = try installClaudeFixture(named: "claude-fixture-ui-compaction-rows")
        thresholdEnvironment["CLAUDE_CONFIG_DIR"] = dataDirectory.appendingPathComponent("claude-config").path
        let executable = fixture.root.appendingPathComponent("claude-fixture-reattach").path
        claudeFixtureExecutable = executable
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment()
        let thresholdTaskID = try unwrap(try cli([
            "task", "create", "--title", "Repeated compaction start", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try runCLI(["conversation", "send", thresholdTaskID, "--message", "Hello."], extraEnvironment: thresholdEnvironment)
        _ = try runCLI(["conversation", "send", thresholdTaskID, "--message", "fill context to 210000 tokens"], extraEnvironment: thresholdEnvironment)
        let thresholdRows = try compactionRows(thresholdTaskID)
        try assert(thresholdRows.map { $0["status"] as? String } == ["completed"], "The latest turn's compaction is one row: \(thresholdRows)")
        let thresholdDetails = thresholdRows.first?["compaction"] as? [String: Any]
        try assert(thresholdDetails?["preTokens"] as? Int == 210000, "The row keeps the context before.")
        try assert(thresholdDetails?["postTokens"] as? Int == 6000, "The row keeps the context after.")
        let thresholdUsage = try cli(["task", "token-usage", thresholdTaskID])
        try assert((thresholdUsage["contextCompactions"] as? [[String: Any]])?.count == 1, "One compaction event is recorded.")

        // A long turn that compacts twice keeps each row where it happened, not stacked after its last message.
        // The second task's rows are stored the way rows recorded before they kept the message they follow were.
        var longTurns: [(title: String, taskID: String, firstRowID: String, secondRowID: String, answer: String)] = []
        for title in ["Compaction mid turn", "Stored compaction mid turn"] {
            let longTaskID = try unwrap(try cli([
                "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
            ])["id"] as? String)
            _ = try runCLI(["conversation", "send", longTaskID, "--message", "compact twice mid turn"], extraEnvironment: thresholdEnvironment)
            let longRows = try compactionRows(longTaskID)
            try assert(longRows.map { $0["status"] as? String } == ["completed", "completed"], "Each compaction of the turn is one row: \(longRows)")
            func longRowID(preTokens: Int) throws -> String {
                try unwrap(longRows.first { ($0["compaction"] as? [String: Any])?["preTokens"] as? Int == preTokens }?["id"] as? String)
            }
            let longHistory = try cli(["conversation", "history", longTaskID])
            let answer = try unwrap((longHistory["messages"] as? [[String: Any]] ?? []).last {
                $0["role"] as? String == "assistant" && $0["phase"] as? String == "final_answer"
            }?["text"] as? String, "The turn ends with an answer.")
            longTurns.append((title, longTaskID, try longRowID(preTokens: 170000), try longRowID(preTokens: 168000), answer))
        }
        // The image has no sqlite3 shell; Python's sqlite3 module rewrites the stored rows.
        let stripped = String(decoding: try command("/usr/bin/python3", ["-c", """
            import json, sqlite3, sys
            db = sqlite3.connect(sys.argv[1], timeout=30)
            task = db.execute("SELECT DISTINCT task_id FROM conversation_activities WHERE id = ?", (sys.argv[2],)).fetchone()[0]
            count = 0
            for turn, row, payload in db.execute("SELECT turn_id, id, payload FROM conversation_activities WHERE task_id = ?", (task,)).fetchall():
                activity = json.loads(payload)
                if activity.get("isContextCompaction") is not True:
                    continue
                if activity.pop("afterMessageID", None) is None:
                    print("missing-after"); sys.exit(1)
                db.execute("UPDATE conversation_activities SET payload = ? WHERE task_id = ? AND turn_id = ? AND id = ?", (json.dumps(activity), task, turn, row))
                count += 1
            db.commit()
            print(count)
            """, dataDirectory.appendingPathComponent("Conversations-v1.sqlite").path, longTurns[1].firstRowID]), as: UTF8.self)
        try assert(stripped.trimmingCharacters(in: .whitespacesAndNewlines) == "2", "A new compaction row records the message it follows; both lose it: \(stripped)")

        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Compaction across a restart", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        func visibleRows() throws -> [AccessibleElement] { try queryAll("context-compaction-row-*") }
        func spinningRows() throws -> [AccessibleElement] { try queryAll("context-compaction-row-*", containing: "In progress") }
        try openTask(named: "Repeated compaction start")
        _ = try waitFor("context-compaction-row-*", timeout: .seconds(10))
        try assert(try visibleRows().count == 1, "The latest turn's compaction is drawn once.")
        try assert(try spinningRows().isEmpty, "No compaction row is left in progress.")
        try attach("compaction-rows-1-threshold-compaction-once")
        try attach("compaction-rows-1-threshold-row", elementID: try unwrap(try visibleRows().first?.id))

        try backToBoardIfNeeded()
        for (index, longTurn) in longTurns.enumerated() {
            try openTask(named: longTurn.title)
            let firstRowID = "context-compaction-row-\(longTurn.firstRowID)"
            let secondRowID = "context-compaction-row-\(longTurn.secondRowID)"
            try waitUntil(timeout: .seconds(10), "\(longTurn.title): the turn's messages after its compactions are shown.") {
                try self.transcriptMessage("Continued after the second compaction.") != nil
            }
            _ = try waitFor(firstRowID, timeout: .seconds(5))
            try assert(try query(secondRowID) != nil, "\(longTurn.title): both compactions of the turn are shown.")
            try assert(try visibleRows().count == 2, "\(longTurn.title): each compaction of the turn is drawn once.")
            let prompt = try unwrap(try transcriptMessage("compact twice mid turn"), "the prompt")
            let firstRow = try waitFor(firstRowID)
            let secondRow = try waitFor(secondRowID)
            let firstSummary = try unwrap(try transcriptMessage("Continued after the first compaction."), "the first summary")
            let secondSummary = try unwrap(try transcriptMessage("Continued after the second compaction."), "the second summary")
            try assert(prompt.top < firstRow.top, "\(longTurn.title): the first compaction follows the prompt.")
            try assert(firstRow.top < firstSummary.top, "\(longTurn.title): the first compaction comes before the message it was summarized into.")
            try assert(firstSummary.top < secondRow.top, "\(longTurn.title): the second compaction follows the messages written after the first one.")
            try assert(secondRow.top < secondSummary.top, "\(longTurn.title): the second compaction comes before the message it was summarized into.")
            // The text and tool calls written before each compaction are the finished turn's progress, folded
            // into its activity disclosure; the history order the CLI asserts places each row after them.
            var answer: AccessibleElement?
            try waitUntil(timeout: .seconds(5), "\(longTurn.title): the turn's answer is shown.") {
                answer = try self.transcriptMessage(longTurn.answer)
                return answer != nil
            }
            try assert(secondSummary.top < (answer?.top ?? .min),
                       "\(longTurn.title): the turn's answer follows its compactions instead of the compactions stacking after it.")
            try attach(index == 0 ? "compaction-rows-2-compactions-in-turn-order" : "compaction-rows-2-stored-compactions-in-turn-order")
            try backToBoardIfNeeded()
        }
        try openTask(named: "Compaction across a restart")
        touch(executable + ".reattach-compact")
        try sendFromComposer("Compact across a restart.")
        try waitUntil(timeout: .seconds(20), "The fixture reaches the compaction.") { FileManager.default.fileExists(atPath: executable + ".reattach-ready") }
        _ = try waitFor("context-compaction-row-*", containing: "In progress", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(15), "The compaction start is recorded once before the restart.") {
            ((try? compactionRows(taskID, environment: environment)) ?? []).map { $0["status"] as? String } == ["inProgress"]
        }
        try assert(try visibleRows().count == 1, "The running compaction is drawn once.")
        let originalRow = try unwrap(compactionRows(taskID, environment: environment).first)
        let startedAt = try unwrap(originalRow["startedAt"] as? String)
        let start = try Date(startedAt, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let elapsedID = "context-compaction-elapsed-\(try unwrap(originalRow["id"] as? String))"
        func elapsedSeconds() throws -> Int? {
            guard let text = try query(elapsedID)?.value else { return nil }
            let parts = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            guard let last = parts.last else { return nil }
            return parts.count == 2 ? parts[0] * 60 + last : last
        }
        try waitUntil(timeout: .seconds(10), "The timer advances before the restart.") {
            try (elapsedSeconds() ?? 0) >= 4
        }
        try attach("compaction-rows-3-compacting-before-restart")
        try attach("compaction-rows-3-compacting-row", elementID: try unwrap(try spinningRows().first?.id))

        try killDaemon(environment: environment)
        // The window reconnects; the fresh daemon follows the still compacting turn.
        try waitForStatus(taskID, "In Progress", environment: environment)
        try assert(try compactionRows(taskID, environment: environment).map { $0["status"] as? String } == ["inProgress"],
                   "While the turn runs, its compaction is one in-progress row.")
        _ = try waitFor("context-compaction-row-*", containing: "In progress", timeout: .seconds(10))
        try backToBoardIfNeeded()
        try openTask(named: "Compaction across a restart")
        _ = try waitFor("context-compaction-row-*", containing: "In progress", timeout: .seconds(10))
        try assert(try visibleRows().count == 1, "The reopened transcript draws the running compaction once.")
        try assert(try spinningRows().count == 1, "One row is in progress.")
        try waitUntil(timeout: .seconds(15), "The timer still counts from the original start after reconnecting.") {
            guard let elapsed = try elapsedSeconds() else { return false }
            return elapsed >= 4 && abs(Date().timeIntervalSince(start) - Double(elapsed)) < 2
        }
        try attach("Compaction timer continued after daemon restart")
        // Only the next daemon reads the boundary; the turn keeps running after it.
        touch(executable + ".reattach-compact-end")
        // The turn holds until its release, so only the streamed boundary can end the row here.
        try waitUntil(timeout: .seconds(20), "The boundary ends the live compacting row.") { try spinningRows().isEmpty }
        try assert(try cli(["task", "get", taskID], extraEnvironment: environment)["status"] as? String == "In Progress", "The turn is still running after the boundary.")
        try assert(try visibleRows().count == 1, "The live window shows the compaction as one row after its boundary.")
        try attach("compaction-rows-4-completed-while-running")
        try attach("compaction-rows-4-completed-row", elementID: try unwrap(try visibleRows().first?.id))
        touch(executable + ".reattach-release")
        try waitUntil(timeout: .seconds(20), "The window streams the end of the reattached turn.") { try self.transcriptMessage("After restart.") != nil }
        // "After restart." streams, and the turn ends in the window, before the reload that gives
        // the answer its history id, so wait for that id first.
        var answerID: String?
        try waitUntil(timeout: .seconds(20), "The reattached turn's answer should be stored.") {
            let history = try? self.cli(["conversation", "history", taskID], extraEnvironment: environment)
            answerID = (history?["messages"] as? [[String: Any]] ?? []).last { ($0["text"] as? String ?? "").contains("After restart.") }?["id"] as? String
            return answerID != nil
        }
        _ = try waitFor("assistant-message-\(try unwrap(answerID))*", timeout: .seconds(20))
        // The turn end can reload it more than once, so count after the reloads settle.
        try waitUntil(timeout: .seconds(10), "The finished turn keeps its compaction row.") { try visibleRows().count >= 1 }
        Thread.sleep(forTimeInterval: 1)
        try waitUntil(timeout: .seconds(10), "The finished turn still shows the compaction once.") { try visibleRows().count == 1 }
        try assert(try spinningRows().isEmpty, "No row spins after the turn.")
        let rows = try compactionRows(taskID, environment: environment)
        try assert(rows.map { $0["status"] as? String } == ["completed"], "No compaction row is left spinning: \(rows)")
        let details = rows.first?["compaction"] as? [String: Any]
        try assert(details?["preTokens"] as? Int == 190000, "The row keeps the context before.")
        try assert(details?["postTokens"] as? Int == 6000, "The row keeps the context after.")
        let usage = try cli(["task", "token-usage", taskID], extraEnvironment: environment)
        try assert((usage["contextCompactions"] as? [[String: Any]])?.count == 1, "The compaction is recorded once.")

        // A turn stopped during its compaction never reports that compaction's end, so the row ends with the turn.
        touch(executable + ".reattach-compact")
        try sendFromComposer("Compact until stopped.")
        _ = try waitFor("context-compaction-row-*", containing: "In progress", timeout: .seconds(20))
        try click(waitFor("pause-response-button"))
        try waitUntil(timeout: .seconds(20), "No row keeps compacting once its turn stopped.") { try spinningRows().isEmpty }
        _ = try waitFor("context-compaction-row-*", containing: "Context compaction stopped", timeout: .seconds(10))
        try assert(try compactionRows(taskID, environment: environment).last?["status"] as? String == "interrupted", "The stopped compaction is stored as interrupted.")
        try attach("compaction-rows-5-stopped-during-compaction")

        touch(executable + ".reattach-compact")
        try sendFromComposer("Compact until the agent is lost.")
        _ = try waitFor("context-compaction-row-*", containing: "In progress", timeout: .seconds(20))
        let agent = try unwrap(agentManifest(kind: "claude", service: environment)?.manifest["process"] as? [String: Any])
        let pid = try unwrap((agent["pid"] as? NSNumber)?.int32Value)
        try assert(agentIsAlive(agent), "The compaction agent is alive before the restart.")
        let daemonPID = try unwrap(daemonProcessID(environment: environment))
        try assert(kill(pid_t(daemonPID), SIGSTOP) == 0, "Suspend the private daemon before killing its agent.")
        let agentSignal = kill(pid, SIGKILL)
        try assert(kill(pid_t(daemonPID), SIGKILL) == 0, "Restart the private daemon.")
        try assert(agentSignal == 0, "The provider dies across the restart.")
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        try waitUntil(timeout: .seconds(20), "Both interrupted compactions show as stopped.") {
            try spinningRows().isEmpty && visibleRows().filter { $0.label.contains("Context compaction stopped") }.count == 2
        }
        try attach("Compaction stopped after losing its agent")
    }

    // case-contract: test_claude_long_automatic_notice_is_compact | A Claude Code synthetic notice longer than the automatic message preview stays whole: the streamed steered message and fresh CLI/XPC history carry every line of it under the Claude Code notice marker, between the turn's answer and Claude's reply, and a short notice is recorded unchanged too. In the transcript the long notice renders as an automatic message from Claude Code collapsed to an eight-line preview ending in an ellipsis, with a Show more control whose accessibility label names expanding the automatic message; expanding the streamed notice while its turn still runs reveals all of its text and survives the reload that gives it its history id and the reload after a later turn, and collapsing restores the preview. A short notice shows in full with no control or preview, the user's own prompts never get one, the bubble's accessibility label keeps the full text, and reopening the task shows the long notice collapsed again. The preview is Playhouse-owned presentation shared by every automatic message whatever the provider, and only Claude Code injects a synthetic message inside a turn, so Claude is the representative provider.
    func test_claude_long_automatic_notice_is_compact() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-long-notice")
        let executable = dataDirectory.appendingPathComponent("claude-fixture-ui-long-notice")
        claudeFixtureExecutable = executable.path
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Long handoff notice", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let longPrompt = "Hand off with a long Claude Code notice."
        let shortPrompt = "Hand off with a short Claude Code notice."
        let shortNotice = "[Your previous response had no visible output. Please continue and produce a user-visible response.]"
        func historyMessageID(_ predicate: ([String: Any]) -> Bool) throws -> String {
            let history = try cli(["conversation", "history", taskID])
            return try unwrap((history["messages"] as? [[String: Any]] ?? []).last(where: predicate)?["id"] as? String)
        }
        func sendTurn(_ prompt: String, count: Int) throws {
            try sendFromComposer(prompt)
            try waitUntil(timeout: .seconds(30), "The turn \(prompt) should finish.") {
                try self.noTurnIsRunning() && self.fixtureTurnCount(executable, containing: prompt) == count
            }
        }
        func toggles() throws -> [AccessibleElement] { try queryAll("automatic-message-toggle-*") }

        // A short notice, loaded from history: whole, with no preview and no control.
        _ = try runCLI(["conversation", "send", taskID, "--message", shortPrompt], extraEnvironment: environment)
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Long handoff notice")
        try assertAutomaticMessageBubble(taskID: taskID, containing: shortNotice, sender: "Claude Code")
        let shortID = try historyMessageID { ($0["text"] as? String ?? "").contains(shortNotice) }
        try waitUntil(timeout: .seconds(5), "A notice that fits the preview shows in full, with no misleading ellipsis.") {
            try self.query("automatic-message-preview-\(shortID)") == nil
        }
        try assert(try query("automatic-message-toggle-\(shortID)") == nil, "A short notice has no expand control.")

        // A long notice, streamed into the open task while its turn still runs: collapsed to its preview.
        let hold = executable.path + ".handoff-notice"
        touch(hold + "-pause")
        try sendFromComposer(longPrompt)
        try waitUntil(timeout: .seconds(20), "The fixture holds the turn after the notice.") { FileManager.default.fileExists(atPath: hold + "-ready") }
        let streamedToggle = try waitFor("automatic-message-toggle-*", timeout: .seconds(10))
        let streamedPreview = try unwrap(try query("automatic-message-preview-*"), "The streamed long notice starts collapsed to its preview.")
        try assert(streamedToggle.name == "Expand automatic message to show all text" || streamedToggle.label == "Expand automatic message to show all text",
                   "The control names expanding the automatic message: \(streamedToggle)")
        try assert(streamedToggle.value == "collapsed", "The control reads collapsed: \(streamedToggle)")
        // Eight 16-point lines with their spacing, never the notice's 25 lines.
        try assert(streamedPreview.height > 120, "The preview shows several lines: \(streamedPreview.bounds)")
        try assert(streamedPreview.height < 240, "The preview stops at eight lines: \(streamedPreview.bounds)")
        try attach("long-notice-1-collapsed-while-streaming")
        let streamedToggleID = try unwrap(streamedToggle.id)
        // The transcript follows the latest turn, which can carry the notice's control out of view.
        try assert(try revealNoticeToggle26(streamedToggleID), "The streamed notice's control scrolls into view.")
        try click(waitFor(streamedToggleID))
        try waitUntil(timeout: .seconds(5), "Expanding the streamed notice shows all of it.") {
            try self.query("automatic-message-preview-*") == nil && self.query(streamedToggleID)?.value == "expanded"
        }
        try attach("long-notice-2-expanded-while-streaming")

        // Releasing the turn ends it; the reload gives the notice its history id and keeps it expanded.
        touch(hold + "-release")
        try waitUntil(timeout: .seconds(30), "The long notice turn should finish.") {
            try self.noTurnIsRunning() && self.fixtureTurnCount(executable, containing: longPrompt) == 1
        }
        for suffix in ["-pause", "-ready", "-release"] { try? FileManager.default.removeItem(atPath: hold + suffix) }
        let longBubble = try assertAutomaticMessageBubble(taskID: taskID, containing: "Handoff context ends here.", sender: "Claude Code")
        let longID = try historyMessageID { ($0["text"] as? String ?? "").contains("Handoff context ends here.") }
        let bubbleText = longBubble.label + " " + longBubble.name + " " + (longBubble.value ?? "")
        try assert(bubbleText.contains("Handoff context line 01:") && bubbleText.contains("Handoff context ends here."),
                   "The bubble's accessibility label keeps the whole notice: \(bubbleText)")
        try assert(!transcriptContains("Claude Code automatic notice:"), "The notice's marker line is never shown.")
        let previewID = "automatic-message-preview-\(longID)"
        let toggleID = "automatic-message-toggle-\(longID)"
        let toggle = try waitFor(toggleID, timeout: .seconds(10))
        try assert(streamedToggleID != toggleID, "The notice was expanded under its streamed id, before history gave it its own.")
        try assert(toggle.value == "expanded", "Expanding the streamed notice survives the turn's reload.")
        try assert(toggle.name == "Collapse automatic message" || toggle.label == "Collapse automatic message", "The control names collapsing: \(toggle)")
        try assert(try query(previewID) == nil, "The expanded notice shows no preview.")
        let bubbleID = "playhouse-message-\(longID)"
        let expandedHeight = try waitFor(bubbleID).height
        try attach("long-notice-3-expanded-bubble", elementID: bubbleID)

        try assert(try revealNoticeToggle26(toggleID), "The notice's control scrolls into view.")
        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(5), "Collapsing restores the preview.") {
            try self.query(previewID) != nil && self.query(toggleID)?.value == "collapsed"
        }
        let collapsedToggle = try waitFor(toggleID)
        try assert(collapsedToggle.name == "Expand automatic message to show all text" || collapsedToggle.label == "Expand automatic message to show all text",
                   "The control names expanding again: \(collapsedToggle)")
        var collapsedBubble = try waitFor(bubbleID)
        let collapseDeadline = Date().addingTimeInterval(5)
        while collapsedBubble.height >= expandedHeight - 250 && Date() < collapseDeadline {
            Thread.sleep(forTimeInterval: 0.3)
            collapsedBubble = try waitFor(bubbleID)
        }
        try assert(collapsedBubble.height < expandedHeight - 250,
                   "The collapsed notice hides most of its lines (expanded \(expandedHeight), collapsed \(collapsedBubble.bounds)).")
        try assert(try waitFor(previewID).height < 240, "The preview stops at eight lines.")
        try attach("long-notice-4-collapsed-bubble", elementID: bubbleID)
        try assert(try revealNoticeToggle26(toggleID), "The collapsed notice's control scrolls into view.")
        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(5), "Expanding again shows all of it.") {
            try self.query(previewID) == nil && self.query(toggleID)?.value == "expanded"
        }

        // A later turn reloads the transcript; the reader's expansion survives it.
        try sendTurn(shortPrompt, count: 2)
        let latestPromptID = try historyMessageID { ($0["role"] as? String) == "user" && ($0["text"] as? String) == shortPrompt }
        _ = try waitFor("user-message-\(latestPromptID)", timeout: .seconds(10))
        if try query(toggleID) == nil { _ = try scrollTranscriptUntilExists(toggleID) }
        try assert(try waitFor(toggleID, timeout: .seconds(10)).value == "expanded", "The expanded notice stays expanded across the reload.")
        try assert(try query(previewID) == nil, "No preview after the reload.")
        try assert(try toggles().count == 1, "Only the long notice has a control; prompts and short notices never do.")
        try attach("long-notice-5-expanded-after-later-turn")

        // Reopening the task, left expanded, starts the notice collapsed again. The reopened
        // transcript lands on the latest turn, so scroll back up to the notice.
        try backToBoardIfNeeded()
        try openTask(named: "Long handoff notice")
        try assert(try scrollTranscriptUntilExists(previewID) != nil, "A reopened task shows the long notice collapsed.")
        try assert(try waitFor(toggleID, timeout: .seconds(5)).value == "collapsed", "The reopened notice is collapsed.")
        try attach("long-notice-6-collapsed-after-reopen")
    }

    // case-contract: test_claude_image_resize_notes_attach_to_their_tool_calls | When Claude Code shrinks the images two parallel Read calls return, each synthetic resize note it adds right after that call's tool_result is recorded on that call, matched by the sizes the tool_result reports, not as an automatic message: the streamed activity updates, fresh CLI/XPC history, a read after the daemon restarts and the presentation read carry each note as its own call's resultNote, and no message holds a matched note. A resize note that doesn't directly follow a tool_result with its sizes still streams and stays in history as an automatic message from Claude Code, so it is never dropped. An agent's own Read in its sidechain file keeps its resize note, linked to the tool_result line by parentUuid, as that call's resultNote in the agent's history, which holds no message for it. A later turn's non-image Claude Code notice is still recorded and shown as an automatic message from Claude Code, and the earlier calls keep their notes. In the transcript each Read row shows its own caption (Image resized 2560×1640 → 2404×1540 (×1.06), Image resized 3000×1800 → 2473×1484 (×1.21)) under the call: on the running turn's row as soon as its note streams, in the finished turn's Worked for list, and inline once a later turn follows, with no automatic message bubble for either; the agent's window shows its Read with the caption Image resized 1920×1200 → 1568×980 (×1.22), and reopening the task shows the same captions. Only Claude Code adds such a note to the stream; Codex keeps its resize notice as an internal developer item its app-server never reports, so Claude is the only provider.
    func test_claude_image_resize_notes_attach_to_their_tool_calls() throws {
        _ = try installClaudeFixture(named: "claude-fixture-ui-resize-notes")
        let executable = dataDirectory.appendingPathComponent("claude-fixture-ui-resize-notes")
        claudeFixtureExecutable = executable.path
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Resize notes", "--prompt", "Fixture task description.",
            "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let config = dataDirectory.appendingPathComponent("claude-config").path
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: [
            "CLAUDE_CONFIG_DIR": config, "PLAYHOUSE_E2E_CLAUDE_CONFIG_DIR": config,
        ])
        try openTask(named: "Resize notes")
        let board = "Image resized 2560×1640 → 2404×1540 (×1.06)"
        let detail = "Image resized 3000×1800 → 2473×1484 (×1.21)"
        func caption(_ id: String, _ expected: String) throws {
            let note = try unwrap(try scrollTranscriptUntilExists(id), "The Read call shows a resize note.")
            try assert(note.label == expected || note.name == expected, "The Read call shows its own caption: " + id)
        }
        func checkCalls(activity: Bool) throws {
            let group = activity ? "codex-activity-tool-group-" : "conversation-tool-group-"
            if try query(group + "toolu_resize_board") != nil { try openToolCallGroup(group + "toolu_resize_board") }
            let prefix = activity ? "codex-activity-note-" : "conversation-tool-call-note-"
            try caption(prefix + "toolu_resize_board", board)
            try caption(prefix + "toolu_resize_detail", detail)
            try assert(!transcriptContains("Multiply coordinates by 1.06") && !transcriptContains("Multiply coordinates by 1.21"),
                       "Matched notes never appear as raw messages.")
        }
        let hold = executable.path + ".resize-note"
        FileManager.default.createFile(atPath: hold + "-pause", contents: Data())
        defer {
            for suffix in ["-pause", "-ready", "-release"] { try? FileManager.default.removeItem(atPath: hold + suffix) }
        }
        let prompt = "Read the two large screenshots."
        try sendFromComposer(prompt)
        try waitUntil(timeout: .seconds(20), "The fixture holds the turn after the first Read.") {
            FileManager.default.fileExists(atPath: hold + "-ready")
        }
        if try query("codex-activity-tool-group-toolu_resize_board") != nil {
            try openToolCallGroup("codex-activity-tool-group-toolu_resize_board")
        }
        try caption("codex-activity-note-toolu_resize_board", board)
        try assert(!transcriptContains("Multiply coordinates by 1.06"), "The streamed note is no bubble.")
        try assert(try queryAll("playhouse-message-label-*").isEmpty, "No automatic messages while the first Read streams.")
        try attach("Running Read caption")
        FileManager.default.createFile(atPath: hold + "-release", contents: Data())
        try waitUntil(timeout: .seconds(30), "The resize turn finishes.") {
            try self.noTurnIsRunning() && self.fixtureTurnCount(executable, containing: prompt) == 1
        }
        let disclosure = "codex-activity-disclosure"
        _ = try waitFor(disclosure, timeout: .seconds(15)) { $0.label.hasPrefix("Worked for") }
        try toggleDisclosure(disclosure, to: "Expanded")
        try checkCalls(activity: true)
        let unmatched = "[Image: original 4000x3000, displayed at 2000x1500. Multiply coordinates by 2.00 to map to original image.]"
        try assertAutomaticMessageBubble(taskID: taskID, containing: unmatched, sender: "Claude Code")
        try assert(try queryAll("playhouse-message-label-*").count == 1, "Only the unmatched note is automatic.")
        try attach("Completed Read captions")
        let row = "codex-subagent-row-toolu_resize_agent"
        _ = try revealInConversation(row)
        try click(try unwrap(try queryInside(row, id: "subagent-row-chevron").first, "Agent arrow"))
        _ = try waitFor("subagent-conversation-panel")
        let agentNote = try waitFor("conversation-tool-call-note-toolu_resize_sub_read", timeout: .seconds(10))
        let agentCaption = "Image resized 1920×1200 → 1568×980 (×1.22)"
        try assert(agentNote.label == agentCaption || agentNote.name == agentCaption, "Agent Read has its own caption.")
        try assert(!transcriptContains("Multiply coordinates by 1.22"), "The agent's note is not a message.")
        try attach("Agent Read caption")
        try click(waitFor("subagent-back-button"))
        try waitForAbsence("subagent-conversation-panel", timeout: .seconds(5))
        let followUp = "Hand off with a short Claude Code notice."
        try sendFromComposer(followUp)
        try waitUntil(timeout: .seconds(30), "The notice turn finishes.") {
            try self.noTurnIsRunning() && self.fixtureTurnCount(executable, containing: followUp) == 1
        }
        try assertAutomaticMessageBubble(taskID: taskID, containing: "[Your previous response had no visible output. Please continue and produce a user-visible response.]", sender: "Claude Code")
        try checkCalls(activity: false)
        try assert(try queryAll("playhouse-message-label-*").count == 2, "Only the unmatched note and later notice are automatic.")
        let readID = "conversation-tool-call-toolu_resize_board"
        let read = try unwrap(try scrollTranscriptUntilExists(readID))
        try assert(read.label.contains("Read"), "The caption belongs to the Read row.")
        try attach("Inline captions")
        try attach("Inline Read", elementID: readID)
        try backToBoard()
        try openTask(named: "Resize notes")
        try checkCalls(activity: false)
        try attach("Reopened Read captions")
    }

    // case-contract: test_long_command_activity_title_is_previewed | A tool call whose command is long keeps its whole command: the streamed activity and fresh CLI/XPC history carry its title as Running followed by every line of a heredoc or every character of a long single-line command, and a short command's title is recorded unchanged. While the heredoc still runs, its live command row shows only the title's first line ending in an ellipsis, with no expand control. In the transcript's Worked for list a long title shows its first line, cut to 160 characters and ending in an ellipsis, and every row is one line with an expand control whose accessibility label names expanding the activity; expanding reveals all of the command and collapsing restores the one-line preview, while the row's accessibility label keeps the full title. A short command's row shows its whole title on one line with the same control and its duration hidden until expanded, and reopening the task shows the long title collapsed again. The preview is Playhouse-owned presentation in the activity row both providers share, and both build a command's title as Running followed by the whole command, so Claude is the representative provider.
    func test_long_command_activity_title_is_previewed() throws {
        _ = try installClaudeFixture(named: "claude-fixture-ui-long-command")
        let executable = dataDirectory.appendingPathComponent("claude-fixture-ui-long-command")
        claudeFixtureExecutable = executable.path
        _ = try cli([
            "task", "create", "--title", "Long command title", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])
        let prompt = "Write the release notes with one long heredoc."
        // Matches LONG_HEREDOC_COMMAND's first line and LONG_SINGLE_LINE_COMMAND in scripts/fixtures/claude-code-fixture.py.
        let heredocPreview = "Running cat > /tmp/playhouse-fixture-release-notes.md <<'NOTES'…"
        let lastLine = "Release note line 120: this change keeps a long command readable without laying all of it out."
        let singleLineTitle = "Running echo " + (1...40).map { String(format: "release-note-%03d", $0) }.joined(separator: " ")
        let singleLinePreview = String(singleLineTitle.prefix(160)).trimmingCharacters(in: .whitespaces) + "…"
        func text(_ id: String) -> String {
            guard let element = (try? query(id)) ?? nil else { return "" }
            return [element.label, element.name, element.value ?? ""].joined(separator: " ")
        }
        func openWorkedFor() throws {
            let disclosure = try waitFor("codex-activity-disclosure", timeout: .seconds(20))
            if disclosure.value != "Expanded, down chevron" { try click(disclosure) }
            _ = try waitFor("codex-activity-disclosure", timeout: .seconds(10)) { $0.value == "Expanded, down chevron" }
        }
        // The single-line rows' height on GTK: one 13-point line plus the row's padding, as macOS's 45-point bound.
        let oneLine = 45

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Long command title")
        let longRowID = "codex-activity-row-toolu_long_heredoc"
        let longTitleID = "codex-activity-title-toolu_long_heredoc"
        let toggleID = "codex-activity-toggle-toolu_long_heredoc"

        // While the heredoc runs it is the live command row, which shows only its preview.
        let hold = executable.path + ".long-command"
        touch(hold + "-pause")
        try sendFromComposer(prompt)
        try waitUntil(timeout: .seconds(20), "The fixture holds the turn while the heredoc runs.") { FileManager.default.fileExists(atPath: hold + "-ready") }
        _ = try waitFor(longTitleID, timeout: .seconds(10))
        // It takes the live row once it has run for a moment; Working for lists it until then.
        try waitUntil(timeout: .seconds(5), "The running heredoc moves to the live command row.") {
            try self.query(toggleID) == nil && text(longRowID).contains(lastLine)
        }
        try assert(text(longTitleID).contains(heredocPreview), "The live row shows the command's first line with an ellipsis: \(text(longTitleID))")
        try assert(!text(longTitleID).contains("Release note line"), "The live row shows none of the heredoc's body.")
        try assert(try query(toggleID) == nil, "The live command row has no expand control.")
        try assert(text(longRowID).contains(lastLine), "The live row's accessibility label keeps the whole command.")
        try attach("long-command-1-live-row-preview")
        try attach("long-command-1-live-row-closeup", elementID: longRowID)
        touch(hold + "-release")
        try waitUntil(timeout: .seconds(30), "The turn should finish once released.") {
            try self.noTurnIsRunning() && self.fixtureTurnCount(executable, containing: prompt) == 1
        }
        for suffix in ["-pause", "-ready", "-release"] { try? FileManager.default.removeItem(atPath: hold + suffix) }

        try openWorkedFor()
        try openToolCallGroup("codex-activity-tool-group-toolu_long_heredoc")
        try assert(try scrollTranscriptUntilExists(longTitleID) != nil, "The long command's row is listed under Worked for.")
        let toggle = try waitFor(toggleID, timeout: .seconds(5))
        try assert(text(longTitleID).contains(heredocPreview), "The collapsed title is the command's first line ending in an ellipsis: \(text(longTitleID))")
        try assert(!text(longTitleID).contains("Release note line"), "The collapsed title shows none of the heredoc's body.")
        try assert(toggle.name == "Expand activity to show all text" || toggle.label == "Expand activity to show all text", "The control names expanding: \(toggle)")
        try assert(toggle.value == "collapsed", "The control reads collapsed.")
        try assert(text(longRowID).contains(lastLine), "The row's accessibility label keeps the whole command.")
        let collapsedHeight = try waitFor(longRowID).height
        try assert(collapsedHeight < oneLine, "The collapsed row is a single line: \(collapsedHeight)")

        // A long single-line command is cut at 160 characters.
        let singleTitleID = "codex-activity-title-toolu_long_single_line"
        let singleToggleID = "codex-activity-toggle-toolu_long_single_line"
        let singleRowID = "codex-activity-row-toolu_long_single_line"
        _ = try waitFor(singleTitleID, timeout: .seconds(5))
        try assert(text(singleTitleID).contains(singleLinePreview), "The title is cut to its first 160 characters: \(text(singleTitleID))")
        try assert(!text(singleTitleID).contains("release-note-040"), "The collapsed title stops before the line's end.")
        try assert(try query(singleToggleID) != nil, "A long single-line title offers an expand control.")
        let singleCollapsedHeight = try waitFor(singleRowID).height
        try assert(singleCollapsedHeight < oneLine, "A title wider than the row is cut to one line: \(singleCollapsedHeight)")

        // A short command's row shows its whole title on one line.
        let shortRowID = "codex-activity-row-toolu_short_command"
        let shortTitleID = "codex-activity-title-toolu_short_command"
        _ = try waitFor(shortTitleID, timeout: .seconds(5))
        try assert(text(shortTitleID).contains("Running echo release notes checked"), "The short title is whole: \(text(shortTitleID))")
        try assert(!text(shortTitleID).contains("…"), "A title that fits shows without an ellipsis.")
        try assert(try waitFor(shortRowID).height < oneLine, "The short command's row is a single line.")
        try assert(try query("codex-activity-toggle-toolu_short_command") != nil, "Every row offers an expand control for its details.")
        try assert(try query("codex-activity-duration-toolu_short_command") == nil, "A collapsed row hides its duration.")
        try attach("long-command-2-collapsed-previews")
        try attach("long-command-2-collapsed-heredoc-row", elementID: longRowID)
        try attach("long-command-2-short-row-one-line", elementID: shortRowID)

        try click(waitFor(singleToggleID))
        try waitUntil(timeout: .seconds(5), "Expanding the single-line title reveals the end of the line.") {
            try self.query(singleToggleID)?.value == "expanded" && text(singleTitleID).contains("release-note-040")
        }
        try assert(try waitFor(singleRowID).height > singleCollapsedHeight, "The expanded title wraps past one line.")
        try click(waitFor(singleToggleID))
        try waitUntil(timeout: .seconds(5), "Collapsing the single-line title restores its preview.") {
            try self.query(singleToggleID)?.value == "collapsed" && text(singleTitleID).contains(singleLinePreview)
        }
        try assert(try waitFor(singleRowID).height < oneLine, "Collapsing returns the title to one line.")

        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(5), "Expanding reveals every line of the command.") {
            try self.query(toggleID)?.value == "expanded" && text(longTitleID).contains(lastLine)
        }
        let expandedToggle = try waitFor(toggleID)
        try assert(expandedToggle.name == "Collapse activity" || expandedToggle.label == "Collapse activity", "The control names collapsing: \(expandedToggle)")
        try assert(!text(longTitleID).contains("…"), "The expanded title has no ellipsis.")
        try assert(try waitFor(longRowID).height > collapsedHeight + 500, "The expanded row shows the heredoc's lines.")
        _ = try revealInConversation(toggleID)
        try attach("long-command-3-expanded")
        try attach("long-command-3-collapse-control", elementID: toggleID)

        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(5), "Collapsing restores the preview.") {
            try self.query(toggleID)?.value == "collapsed" && text(longTitleID).contains(heredocPreview)
        }
        let recollapsed = try waitFor(toggleID)
        try assert(recollapsed.name == "Expand activity to show all text" || recollapsed.label == "Expand activity to show all text", "The control names expanding again.")
        try assert(try waitFor(longRowID).height < collapsedHeight + 2, "The collapsed row returns to its preview height.")

        // Reopening the task, left expanded, starts the title collapsed again.
        try click(waitFor(toggleID))
        try waitUntil(timeout: .seconds(5), "The long title expands.") { try self.query(toggleID)?.value == "expanded" }
        try backToBoardIfNeeded()
        try openTask(named: "Long command title")
        try openWorkedFor()
        try openToolCallGroup("codex-activity-tool-group-toolu_long_heredoc")
        try assert(try scrollTranscriptUntilExists(longTitleID) != nil, "The reopened task lists the long command again.")
        try assert(try waitFor(toggleID, timeout: .seconds(5)).value == "collapsed", "A reopened task shows the long title collapsed.")
        try assert(text(longTitleID).contains(heredocPreview), "The reopened title is the preview.")
        try attach("long-command-4-collapsed-after-reopen")
        try attach("long-command-4-collapsed-row-after-reopen", elementID: longRowID)
    }

    // case-contract: test_settings_token_usage_color_max_round_trip | The token usage color maximum defaults to twenty million, round-trips through the CLI/XPC settings commands, and rejects a non-positive value as invalid_argument without changing the stored setting. The settings window shows the stored maximum and saves an edited one, and a task card's token counter re-colors when the maximum changes so the same usage reads hotter against a smaller ceiling.
    func test_settings_token_usage_color_max_round_trip() throws {
        let environment = try installClaudeFixture(named: "claude-fixture-ui-token-max")
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Counter heat task", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        _ = try waitFor("task-card-\(taskID)", timeout: .seconds(10))
        // "Tell me a story." reports a task outcome, so it ends in exactly one Claude result
        // message instead of the several internal nudge turns an outcome-less prompt would trigger.
        _ = try runCLI(["conversation", "send", taskID, "--message", "Tell me a story."], extraEnvironment: environment)
        let counterID = "task-token-usage-counter-\(taskID)"
        // One fixture turn sends 1,840 tokens over four calls (two of them a subagent's).
        _ = try waitFor(counterID, timeout: .seconds(15)) {
            $0.label == "1.8K tokens sent · 4 calls · 650 final transcript" || $0.name == "1.8K tokens sent · 4 calls · 650 final transcript"
        }
        try assert(try cli(["settings", "get"])["tokenUsageColorMax"] as? Int == 20_000_000, "The counter's scale tops out at twenty million tokens by default.")
        try waitUntil(timeout: .seconds(10), "1,840 tokens of twenty million should still read as cool green.") {
            guard let counter = try self.query(counterID) else { return false }
            return try self.isGreenDominant26(counter)
        }
        try attach("Token counter reads green against the default twenty-million ceiling")

        // Linux shows Settings as a page of the main window (macOS: the Settings window, Cmd-,).
        try keys("ctrl+comma")
        _ = try waitFor("workspace-settings-general-form", timeout: .seconds(10))
        let maxField = try revealCompactionSetting("token-usage-color-max-field")
        // Linux shows the plain number (macOS: the locale's grouping, as `formatted()`), as Cases30's CPU maximum.
        try assert(maxField.value == "20000000" || maxField.text == "20000000", "The field should show the stored maximum: \(maxField)")
        try attach("Workspace Settings exposes the token usage color maximum")
        try click(maxField)
        try keys("ctrl+a")
        try type("1600")
        // A number field commits on Return on GTK (docs/linux-ui-porting.md).
        try keys("Return")
        try waitUntil(timeout: .seconds(10), "An edited maximum should save through the same settings manager the CLI reads.") {
            (try? self.cli(["settings", "get"]))?["tokenUsageColorMax"] as? Int == 1_600
        }
        try click(waitFor("close-workspace-settings"))
        try waitForAbsence("token-usage-color-max-field", timeout: .seconds(5))

        try waitUntil(timeout: .seconds(10), "The same usage should read hot once it reaches the ceiling.") {
            guard let counter = try self.query(counterID) else { return false }
            return try self.isRedDominant26(counter)
        }
        try attach("Token counter turns red once the ceiling drops to the task's own usage")
        try assertCLIError(try runCLI(["settings", "set-token-usage-color-max", "0"], expectedStatus: 2), code: "invalid_argument")
        try assert(try cli(["settings", "get"])["tokenUsageColorMax"] as? Int == 1_600, "A rejected maximum should leave the stored one alone.")
    }

    // case-contract: test_task_cpu_usage_reports_claude_process_tree_load | A newly created Claude task reports cpu-usage as not running before any turn starts. While a real Claude Code fixture turn burns CPU in a real child process, two successive `task cpu-usage` reads establish a baseline and then a plausible non-zero percentage for the task's process tree, the task card's CPU bar reads cool green against the default multi-core ceiling and hot red once the ceiling is lowered to match that load, and the reading returns to not-running once the turn completes.
    func test_task_cpu_usage_reports_claude_process_tree_load() throws {
        var environment = try installClaudeFixture(named: "claude-fixture-ui-cpu-usage")
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_BURN_CPU"] = "1"
        environment["PLAYHOUSE_E2E_CLAUDE_FIXTURE_BURN_CPU_SECONDS"] = "25"
        try launchApp(defaultParent: fixture.parent.path)
        let taskID = try unwrap(try cli([
            "task", "create", "--title", "Claude CPU usage", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["id"] as? String)
        let cardID = "task-card-\(taskID)"
        _ = try waitFor(cardID, timeout: .seconds(10))
        let barID = "task-cpu-usage-bar-\(taskID)"
        try assert(try query(barID) == nil, "A task with no turn yet should show no CPU bar.")

        let process = try startCLIProcess(["conversation", "send", taskID, "--message", "Tell me a story."], extraEnvironment: environment)
        defer {
            if process.process.isRunning {
                process.process.terminate()
                process.process.waitUntilExit()
            }
        }
        try waitUntil(timeout: .seconds(10), "The Claude fixture turn should start a session while it burns CPU.") {
            (try? self.cli(["task", "get", taskID]))?["claudeSessionID"] != nil
        }
        _ = try waitFor(barID, timeout: .seconds(10))
        try attach("Task card shows a busy Claude task's CPU bar")
        // Against the default, core-count-scaled ceiling, one burning core is a small fraction of
        // the total, so the bar should still read cool green. Sampled off the stable card's left edge.
        try waitUntil(timeout: .seconds(10), "One burning core against the default multi-core ceiling should still read cool green.") {
            guard let card = try self.query(cardID) else { return false }
            return try self.isGreenDominant26(card, leftEdgeFraction: 0.06)
        }
        try attach("CPU bar reads green against the default multi-core ceiling")

        // A low ceiling guarantees the same load now reads clearly hot, regardless of how many cores this machine has.
        _ = try cli(["settings", "set-cpu-usage-color-max", "50"])
        try waitUntil(timeout: .seconds(10), "A single burning core should read hot against a 50% ceiling.") {
            guard let card = try self.query(cardID) else { return false }
            return try self.isRedDominant26(card, leftEdgeFraction: 0.06)
        }
        try attach("CPU bar reads hot once usage reaches the lowered ceiling")

        _ = try finishCLIProcess(process)
        try waitForAbsence(barID, timeout: .seconds(15))
    }

    // case-contract: test_task_cpu_usage_attributes_codex_load_by_worktree | Two Codex tasks rooted in different repository folders share one real fixture app-server. Before any turn each reports cpu-usage as not running. While task A's turn runs a real CPU-burning child process in A's folder and task B's concurrent turn runs an idle child in B's folder, both children belong to the same app-server process; once a baseline is sampled, `task cpu-usage` attributes a plausible non-zero percentage to A and a near-zero one to B, and the task cards show A's CPU bar reading hot against a lowered ceiling beside B's visible but empty bar. Both readings return to not-running once the turns complete.
    func test_task_cpu_usage_attributes_codex_load_by_worktree() throws {
        let executable = dataDirectory.appendingPathComponent("codex-fixture-cpu-attribution")
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8)
            .write(to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        let environment = ["PLAYHOUSE_E2E_CODEX_EXECUTABLE": executable.path]
        try launchApp(defaultParent: fixture.parent.path)
        let busyID = try unwrap(try cli([
            "task", "create", "--title", "Codex busy worktree", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])["id"] as? String)
        let idleID = try unwrap(try cli([
            "task", "create", "--title", "Codex idle worktree", "--prompt", "Fixture task description.", "--root", fixture.secondary.path, "--provider", "codex",
        ])["id"] as? String)
        let busyCardID = "task-card-\(busyID)"
        let idleCardID = "task-card-\(idleID)"
        _ = try waitFor(busyCardID, timeout: .seconds(10))
        _ = try waitFor(idleCardID, timeout: .seconds(10))
        let busyBarID = "task-cpu-usage-bar-\(busyID)"
        let idleBarID = "task-cpu-usage-bar-\(idleID)"
        for taskID in [busyID, idleID] {
            let before = try cli(["task", "cpu-usage", taskID])
            try assert(before["cpuPercent"] == nil || before["cpuPercent"] is NSNull, "A Codex task with no turn yet has nothing to sample.")
            try assert(before["reason"] as? String == "not_running", "The reading says not running: \(before)")
        }
        try assert(try query(busyBarID) == nil && query(idleBarID) == nil, "A Codex task with no turn yet should show no CPU bar.")

        let busy = try startCLIProcess(["conversation", "send", busyID, "--message", "Please burn cpu for 25 seconds."], extraEnvironment: environment)
        let idle = try startCLIProcess(["conversation", "send", idleID, "--message", "Please idle cpu for 25 seconds."], extraEnvironment: environment)
        defer {
            for running in [busy, idle] where running.process.isRunning {
                running.process.terminate()
                running.process.waitUntilExit()
            }
            // A failed assertion must not leave the daemon-side burn running into later cases.
            if let burner = cpuAttributionChild26(executable: executable, kind: "burn") {
                kill(burner.pid, SIGTERM)
            }
        }

        var children: [String: (pid: Int32, parentPID: Int32, workingDirectory: String)] = [:]
        try waitUntil(timeout: .seconds(15), "Both tasks' turns should be running their command children.") {
            children = [:]
            for kind in ["burn", "idle"] {
                if let child = self.cpuAttributionChild26(executable: executable, kind: kind) { children[kind] = child }
            }
            return children.count == 2
        }
        try assert(children["burn"]?.parentPID == children["idle"]?.parentPID, "Both tasks' commands should run under one shared app-server.")
        try assert(children["burn"].map { URL(fileURLWithPath: $0.workingDirectory).resolvingSymlinksInPath().path } == fixture.primary.resolvingSymlinksInPath().path,
                   "The busy command runs in its task's folder.")
        try assert(children["idle"].map { URL(fileURLWithPath: $0.workingDirectory).resolvingSymlinksInPath().path } == fixture.secondary.resolvingSymlinksInPath().path,
                   "The idle command runs in its task's folder.")

        _ = try waitFor(busyBarID, timeout: .seconds(15))
        _ = try waitFor(idleBarID, timeout: .seconds(15))
        try attach("Busy and idle Codex task cards both show a CPU bar")

        var readings: [String: [String: Any]] = [:]
        try waitUntil(timeout: .seconds(10), "Both running Codex tasks should be sampled: \(readings)") {
            for taskID in [busyID, idleID] { readings[taskID] = try? self.cli(["task", "cpu-usage", taskID]) }
            return [busyID, idleID].allSatisfy { readings[$0]?["cpuPercent"] is Double }
        }
        Thread.sleep(forTimeInterval: 1)
        let busyReading = try cli(["task", "cpu-usage", busyID])
        let idleReading = try cli(["task", "cpu-usage", idleID])
        let busyPercent = try unwrap(busyReading["cpuPercent"] as? Double, "\(busyReading)")
        let idlePercent = try unwrap(idleReading["cpuPercent"] as? Double, "A running Codex task with an idle command still reports a value: \(idleReading)")
        try assert(busyPercent > 20, "The busy-looping command's CPU should be attributed to its own task: \(busyPercent)")
        try assert(busyPercent < Double(ProcessInfo.processInfo.activeProcessorCount * 100 + 50), "One busy loop can't exceed every core: \(busyPercent)")
        try assert(idlePercent < 5, "The other task's busy command must not leak into the idle task's reading: \(idlePercent)")
        // The bars' own labels carry the streamed reading: the idle card's bar is present but empty, the busy card's is not.
        func barText(_ id: String) -> String {
            guard let bar = (try? query(id)) ?? nil else { return "" }
            return bar.label.hasPrefix("CPU ") ? bar.label : bar.name
        }
        try waitUntil(timeout: .seconds(10), "The idle Codex task's bar should read 0%, got \(barText(idleBarID))") { barText(idleBarID) == "CPU 0%" }
        try waitUntil(timeout: .seconds(10), "The busy Codex task's bar should report its load, got \(barText(busyBarID))") {
            barText(busyBarID).hasPrefix("CPU ") && barText(busyBarID) != "CPU 0%"
        }

        // A ceiling below one busy core makes the busy task's bar read clearly hot while the idle
        // task's bar stays empty. Sampled off each stable card's left edge, as in the Claude case.
        _ = try cli(["settings", "set-cpu-usage-color-max", "50"])
        try waitUntil(timeout: .seconds(10), "The busy Codex task should read hot against a 50% ceiling.") {
            guard let card = try self.query(busyCardID) else { return false }
            return try self.isRedDominant26(card, leftEdgeFraction: 0.06)
        }
        try assert(try query(idleBarID) != nil, "The idle Codex task keeps its bar while its turn runs.")
        try assert(!(try isRedDominant26(waitFor(idleCardID), leftEdgeFraction: 0.06)), "The idle Codex task's bar should stay empty, not inherit the busy task's load.")
        try attach("Busy Codex task's bar reads hot beside the idle task's empty bar")

        // The readings are in, so both commands can end now instead of running out their time.
        try Data("Playhouse test owns this fixture marker.\n".utf8).write(to: URL(fileURLWithPath: executable.path + ".cpu-release"))
        _ = try finishCLIProcess(busy)
        _ = try finishCLIProcess(idle)
        try waitUntil(timeout: .seconds(15), "Both bars should disappear once the turns complete.") {
            try self.query(busyBarID) == nil && self.query(idleBarID) == nil
        }
        for taskID in [busyID, idleID] {
            let finished = try cli(["task", "cpu-usage", taskID])
            try assert(finished["cpuPercent"] == nil || finished["cpuPercent"] is NSNull, "A finished Codex turn is no longer running.")
            try assert(finished["reason"] as? String == "not_running", "The finished reading says not running: \(finished)")
        }
        try attach("Both Codex task cards drop their CPU bars once the turns finish")
    }
}

extension LinuxUIFixture {
    /// Scrolls the transcript until the automatic message control `id` is in view; each reveal
    /// scrolls a bounded distance and the notice can sit far above the latest turn.
    func revealNoticeToggle26(_ id: String) throws -> Bool {
        for _ in 0..<5 { if try revealInConversation(id) { return true } }
        return false
    }

    /// Whether more than four pixels of `element`'s leading `leftEdgeFraction` are clearly green,
    /// as the macOS `isGreenDominant`.
    func isGreenDominant26(_ element: AccessibleElement, leftEdgeFraction: Double = 1.0) throws -> Bool {
        try pixelCount(of: leadingEdge26(element, leftEdgeFraction), where: "g > r + 0.15").matched > 4
    }

    /// Whether more than four pixels of `element`'s leading `leftEdgeFraction` are clearly red,
    /// as the macOS `isRedDominant`.
    func isRedDominant26(_ element: AccessibleElement, leftEdgeFraction: Double = 1.0) throws -> Bool {
        try pixelCount(of: leadingEdge26(element, leftEdgeFraction), where: "r > g + 0.15").matched > 4
    }

    private func leadingEdge26(_ element: AccessibleElement, _ fraction: Double) -> AccessibleElement {
        guard fraction < 1 else { return element }
        return AccessibleElement(id: element.id, name: element.name, value: element.value, help: element.help,
                                 placeholder: element.placeholder, text: element.text,
                                 bounds: [element.left, element.top, max(1, Int(Double(element.width) * fraction)), element.height],
                                 enabled: element.enabled, selected: element.selected, checked: element.checked)
    }

    /// The Codex CPU fixture's record of the command child of `kind` ("burn" or "idle"), as the
    /// macOS `cpuAttributionChild`.
    func cpuAttributionChild26(executable: URL, kind: String) -> (pid: Int32, parentPID: Int32, workingDirectory: String)? {
        let record = URL(fileURLWithPath: executable.path + ".cpu-child-\(kind).json")
        guard let data = try? Data(contentsOf: record),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pid = (object["pid"] as? NSNumber)?.int32Value,
              let parentPID = (object["parentPID"] as? NSNumber)?.int32Value,
              let workingDirectory = object["workingDirectory"] as? String else { return nil }
        return (pid, parentPID, workingDirectory)
    }
}

extension LinuxUIFixture {
    /// Scrolls the open conversation to the compaction row whose text contains `row` and the
    /// user prompt `prompt`, and checks both show with the row above the prompt, as the macOS
    /// cases do with `isHittable` and their frames.
    func assertCompactionRowPrecedesPrompt26(taskID: String, row: String, prompt: String, screenshot: String, rowScreenshot: String) throws {
        let rowID = try unwrap(try scrollTranscriptUntilExists("context-compaction-row-*", containing: row)?.id,
                               "The compaction row (\(row)) should be present in the conversation.")
        try assert(try revealInConversation(rowID), "The compaction row must be visible before its screenshot.")
        let history = try cli(["conversation", "history", taskID])
        let message = try unwrap((history["messages"] as? [[String: Any]])?.first {
            $0["role"] as? String == "user" && $0["text"] as? String == prompt
        }, "the prompt \(prompt)")
        let promptID = "user-message-\(try unwrap(message["id"] as? String))"
        try assert(try scrollTranscriptUntilExists(promptID) != nil, "The prompt should be visible beside its compaction row.")
        try assert(try revealInConversation(promptID), "The prompt must be visible beside its compaction row.")
        let rowElement = try unwrap(try query(rowID), "The compaction row must remain visible beside the prompt.")
        let promptElement = try waitFor(promptID)
        // GTK lists rows scrolled out of the viewport too, so check both lie inside it, as macOS `isHittable`.
        let viewport = try waitFor("conversation-scroll-view")
        for (element, what) in [(rowElement, "compaction row"), (promptElement, "prompt")] {
            try assert(element.top >= viewport.top && element.bottom <= viewport.bottom,
                       "The \(what) must be in view beside the other (\(element.bounds) in \(viewport.bounds)).")
        }
        try assert(rowElement.top < promptElement.top, "The visible compaction row must precede its prompt (row \(rowElement.bounds), prompt \(promptElement.bounds)).")
        try attach(screenshot)
        try attach(rowScreenshot, elementID: rowID)
    }
}

extension LinuxUIFixture {
    static let cases26: [String: LinuxUICase] = [
        "test_claude_cold_resume_and_model_switch_compaction": { try $0.test_claude_cold_resume_and_model_switch_compaction() },
        "test_codex_context_compaction_native_and_model_switch": { try $0.test_codex_context_compaction_native_and_model_switch() },
        "test_claude_compaction_shows_one_row": { try $0.test_claude_compaction_shows_one_row() },
        "test_claude_long_automatic_notice_is_compact": { try $0.test_claude_long_automatic_notice_is_compact() },
        "test_claude_image_resize_notes_attach_to_their_tool_calls": { try $0.test_claude_image_resize_notes_attach_to_their_tool_calls() },
        "test_long_command_activity_title_is_previewed": { try $0.test_long_command_activity_title_is_previewed() },
        "test_settings_token_usage_color_max_round_trip": { try $0.test_settings_token_usage_color_max_round_trip() },
        "test_task_cpu_usage_reports_claude_process_tree_load": { try $0.test_task_cpu_usage_reports_claude_process_tree_load() },
        "test_task_cpu_usage_attributes_codex_load_by_worktree": { try $0.test_task_cpu_usage_attributes_codex_load_by_worktree() },
    ]
}
