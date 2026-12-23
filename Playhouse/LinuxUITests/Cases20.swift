import Foundation

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases20.swift.
extension LinuxUIFixture {
    // case-contract: test_conversation_model_shown_is_the_model_sent | A conversation's model is always a concrete model ID: with nothing chosen it is the provider's built-in model (GPT-6 Luna, Claude's Sonnet) before any list was read and then the model the provider's list marks default, here GPT-6 Sol and Claude Sonnet 5.5, and a send with no model runs exactly that ID and records it on the reply, while a send naming that same model saves no choice, so the conversation keeps following the provider's default. An empty model ID is rejected and saves nothing, neither on the task nor as the provider-wide choice. An empty ID older releases saved on a task and as the provider-wide choice reads as the list's default, the empty preference is removed, and the next send succeeds on that model and replaces the task's empty ID with it. In the UI, on a fresh profile, opening the model picker, changing only the effort and closing it keeps GPT-6 Sol shown and checked, saves no model, and the send replies as Codex · Sol; a task opened with the empty IDs shows GPT-6 Sol and its send succeeds as Codex · Sol.
    func test_conversation_model_shown_is_the_model_sent() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-shown-model-unique-turns-success")
        // The list marks Sol default, so the default the composer resolves is told apart from
        // Playhouse's built-in Luna fallback.
        try JSONSerialization.data(withJSONObject: [
            ["id": "gpt-6-luna", "displayName": "GPT-6 Luna", "isDefault": false,
             "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]],
            ["id": "gpt-6-sol", "displayName": "GPT-6 Sol", "isDefault": true,
             "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]],
        ]).write(to: URL(fileURLWithPath: executable.path + ".models-override"), options: .atomic)
        let selectedKey = "conversation.model.selected.codex"
        // On Linux the suite is the plist file named after it, which the app and daemon read.
        func preferences() throws -> [String: Any] {
            let path = preferencesSuiteName + ".plist"
            guard let data = FileManager.default.contents(atPath: path) else { return [:] }
            return (try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]) ?? [:]
        }
        func rememberedModel() throws -> String? { try preferences()[selectedKey] as? String }
        func pickerLabel() throws -> String { try query("model-picker-menu")?.label ?? "" }
        func modelID(_ taskID: String) throws -> String? {
            (try runCLI(["conversation", "model", taskID])["result"] as? [String: Any])?["modelID"] as? String
        }
        func replyModelID(_ taskID: String) throws -> String? {
            let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any], "the history")
            return ordinaryMessages(history["messages"] as? [[String: Any]] ?? []).last { ($0["role"] as? String) == "assistant" }?["modelID"] as? String
        }

        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Shown model", roots: [fixture.primary.path])
        let shownID = try taskID(named: "Shown model")
        try openTask(named: "Shown model")
        let picker = try waitFor("model-picker-menu", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(15), "On a fresh profile the composer shows the model the provider's list marks default: \(try pickerLabel())") {
            try pickerLabel().hasPrefix("Model: GPT-6 Sol,")
        }
        try click(picker)
        let sol = try waitFor("model-option-gpt-6-sol", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: sol) == "Selected" || sol.checked == true || sol.value == "Selected", "The shown model is the checked row: \(sol)")
        let luna = try waitFor("model-option-gpt-6-luna", timeout: .seconds(5))
        try assert(accessibleLabelOrValue(of: luna) != "Selected" && luna.checked != true && luna.value != "Selected", "Only the shown model is checked: \(luna)")
        let slider = try waitFor("model-effort-slider", timeout: .seconds(5))
        try click(slider, atX: 0.95, y: 0.5)
        try waitUntil(timeout: .seconds(5), "The effort moves to Extra High.") {
            self.accessibleLabelOrValue(of: try self.query("selected-model-effort")) == "Extra High"
        }
        try attachRegionScreenshot([try waitFor("model-picker-menu"), try waitFor("model-option-gpt-6-sol")],
                                   named: "Fresh profile picker with the default model checked")
        // Closing the picker without clicking a model row.
        try click(try waitFor("model-picker-menu"))
        try waitForAbsence("model-option-gpt-6-sol", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "Changing only the effort saves it.") {
            (try self.runCLI(["conversation", "effort", shownID])["result"] as? [String: Any])?["effort"] as? String == "xhigh"
        }
        try assert(try pickerLabel().hasPrefix("Model: GPT-6 Sol,"), "Changing only the effort keeps the shown model: \(try pickerLabel())")
        try assert(try rememberedModel() == nil, "Closing the picker without choosing a model saves no model.")
        try assert(try modelID(shownID) == "gpt-6-sol", "The bridge reports the model the composer shows.")
        try sendFromComposer("Run on the shown model.")
        _ = try waitFor("assistant-provider-*", containing: "Codex · Sol", timeout: .seconds(30))
        try attach("Reply on the shown default model")
        try assert(try replyModelID(shownID) == "gpt-6-sol", "The reply records the model the composer showed.")
        try assert(try rememberedModel() == nil, "A send on the shown default saves no choice, as the CLI's send doesn't.")

        // Older releases saved an empty ID for "the default model", on the task and provider-wide.
        try createTaskFixture(title: "Shown model repaired", roots: [fixture.primary.path])
        let repairedID = try taskID(named: "Shown model repaired")
        terminateApp()
        let store = dataDirectory.appendingPathComponent("Playhouse-v3.sqlite")
        // The image has no sqlite3 shell; Python's sqlite3 module runs the same statements on the store.
        try command("/usr/bin/python3", ["-c", """
            import sqlite3, sys
            c = sqlite3.connect(sys.argv[1])
            c.execute("UPDATE board_tasks SET conversationModelIDsData = ? WHERE title = 'Shown model repaired'", (b'{"codex":""}',))
            c.commit(); c.close()
            """, store.path])
        try command("/usr/bin/python3", ["-c", """
            import os, plistlib, sys, tempfile
            path = sys.argv[1] + '.plist'
            try:
                with open(path, 'rb') as file: preferences = plistlib.load(file)
            except FileNotFoundError:
                preferences = {}
            preferences[sys.argv[2]] = ''
            with tempfile.NamedTemporaryFile(dir=os.path.dirname(path), delete=False) as staging:
                plistlib.dump(preferences, staging)
            os.replace(staging.name, path)
            """, preferencesSuiteName, selectedKey])
        try assert(try rememberedModel() == "", "Seed the empty provider-wide choice.")
        try relaunchApp()
        try openTask(named: "Shown model repaired")
        try waitUntil(timeout: .seconds(15), "A task holding an empty model shows the list's default: \(try pickerLabel())") {
            try pickerLabel().hasPrefix("Model: GPT-6 Sol,")
        }
        try sendFromComposer("Run after repair.")
        try waitUntil(timeout: .seconds(30), "The repaired task's send succeeds on the shown model.") {
            try replyModelID(repairedID) == "gpt-6-sol"
        }
        _ = try waitFor("assistant-provider-*", containing: "Codex · Sol", timeout: .seconds(15))
        try attach("Repaired empty model replies on the shown model")
        try assert(try rememberedModel() == nil, "The empty provider-wide choice is removed, not replaced by a choice nobody made.")
        try assert(try modelID(repairedID) == "gpt-6-sol", "The bridge reports the repaired model.")
        let stored = String(decoding: try command("/usr/bin/python3", ["-c", """
            import sqlite3, sys
            c = sqlite3.connect(sys.argv[1])
            print(bytes(c.execute("SELECT conversationModelIDsData FROM board_tasks WHERE title = 'Shown model repaired'").fetchone()[0]).decode())
            """, store.path]), as: UTF8.self)
        let storedModels = try JSONSerialization.jsonObject(with: Data(stored.utf8)) as? [String: String]
        try assert(storedModels == ["codex": "gpt-6-sol"], "The send replaces the task's empty ID with the model it ran: \(stored)")
    }
    // case-contract: test_codex_legacy_keyed_server_retires_after_restart | A Codex app-server started under the earlier shared-client key, which also held two goal flags, is retired by the next daemon. When its daemon dies and a fresh daemon starts for the data folder, it reconnects to the legacy server only to retire it: with no turn left to follow, the server is stopped and its manifest removed, and the next Codex send, from the CLI or, in the UI, from the window, runs on one new server under the current key (executable, Codex home, data folder), leaving one live Codex server.
    func test_codex_legacy_keyed_server_retires_after_restart() throws {
        let fixtureName = "codex-fixture-single-server-goal-success"
        codexFixtureExecutable = fixture.root.appendingPathComponent(fixtureName).path
        let stateDirectory = dataDirectory.appendingPathComponent("legacy-server-fixture-state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        codexFixtureStateDirectory = stateDirectory
        let codexHome = dataDirectory.appendingPathComponent("codex-home").path
        try FileManager.default.createDirectory(atPath: codexHome, withIntermediateDirectories: true)
        var environment = restartServiceEnvironment()
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Legacy Codex server", "--prompt", Self.fixtureTaskPrompt, "--root", fixture.primary.path, "--provider", "codex",
        ])["result"] as? [String: Any])
        let taskID = try unwrap(created["id"] as? String)
        // The window's private daemon starts the server under the current key.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(id: taskID)
        try sendFromComposer("Before the upgrade.")
        try waitUntil(timeout: .seconds(15), "The first message shows.") { try transcriptMessage("Before the upgrade.") != nil }
        try waitUntil(timeout: .seconds(30), "The window's first turn should finish.") { try query("pause-response-button") == nil }
        let (path, manifest) = try unwrap(agentManifest(kind: "codex", service: environment), "the Codex manifest")
        let parts = try unwrap(manifest["keyParts"] as? [String])
        try assert(parts.count == 3, "A current server's key is its executable, Codex home and data folder: \(parts)")
        let legacyServer = try unwrap(manifest["process"] as? [String: Any])
        terminateAppAndWait()
        try killDaemon(environment: environment)
        try assert(agentIsAlive(legacyServer), "The server outlives its daemon.")

        // Rename the manifest to the key a server started before one app-server served every
        // caller had: it also held the goal-feature and goal-runtime flags.
        let service = try unwrap(manifest["serviceName"] as? String)
        let oldHash = try unwrap(manifest["keyHash"] as? String)
        let legacyParts = [parts[0], codexHome, "false", "false", parts[2]]
        let legacyHash = String(decoding: try command("/usr/bin/python3", [
            "-c", "import hashlib,sys; print(hashlib.sha256('\\x01'.join(sys.argv[1:]).encode()).hexdigest()[:24])",
        ] + legacyParts + [service]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let runs = path.deletingLastPathComponent()
        try FileManager.default.moveItem(at: runs.appendingPathComponent("\(oldHash).log"), to: runs.appendingPathComponent("\(legacyHash).log"))
        try? FileManager.default.removeItem(at: runs.appendingPathComponent("\(oldHash).owner.lock"))
        try FileManager.default.removeItem(at: path)
        var legacy = manifest
        legacy["keyHash"] = legacyHash
        legacy["keyParts"] = legacyParts
        let legacyPath = runs.appendingPathComponent("\(legacyHash).json")
        try JSONSerialization.data(withJSONObject: legacy).write(to: legacyPath)

        // The window's first requests start a fresh daemon, which retires the legacy server. With
        // a 30s idle limit the watch checks every 7.5s: only retiring stops the server in time.
        environment["PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS"] = "30"
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try waitUntil(timeout: .seconds(20), "The legacy-keyed server is retired once idle.") { !self.agentIsAlive(legacyServer) }
        try waitUntil(timeout: .seconds(10), "The retired server's manifest is removed.") { !FileManager.default.fileExists(atPath: legacyPath.path) }

        try openTask(id: taskID)
        try sendFromComposer("After the upgrade.")
        try waitUntil(timeout: .seconds(15), "The second message shows.") { try transcriptMessage("After the upgrade.") != nil }
        try waitUntil(timeout: .seconds(30), "The window's send should finish on the new server.") { try query("pause-response-button") == nil }
        try assert(try query("codex-chat-error") == nil, "The send on the new server succeeds.")
        try assert(try historyTexts(taskID: taskID, environment: environment).contains("After the upgrade."), "The new server holds the conversation.")
        let live = agentManifests().filter {
            $0.kind == "codex" && $0.manifest["serviceName"] as? String == service && agentIsAlive($0.manifest["process"] as? [String: Any])
        }
        try assert(live.count == 1, "One live Codex server remains: \(live.map(\.manifest))")
        try assert((live.first?.manifest["keyParts"] as? [String])?.count == 3, "The new server uses the current key.")
        let newPID = try unwrap(((live.first?.manifest["process"] as? [String: Any])?["pid"] as? NSNumber)?.intValue)
        try assert(newPID != (legacyServer["pid"] as? NSNumber)?.intValue, "A new server replaced the legacy one.")
        let records = try jsonLines(stateDirectory.appendingPathComponent("\(fixtureName).app-servers"))
        let socketServers = Set(records.filter { ($0["listen"] as? String)?.hasPrefix("unix://") == true }.compactMap { $0["pid"] as? Int })
        // Running and not a zombie: a stopped server is reaped by the daemon that started it.
        func isRunning(_ pid: Int) -> Bool {
            guard pid > 0, let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                  let nameEnd = line.lastIndex(of: ")") else { return false }
            return !["Z", "X"].contains(line[line.index(nameEnd, offsetBy: 2)])
        }
        let running = records.filter {
            (($0["listen"] as? String)?.hasPrefix("unix://") == true || !socketServers.contains($0["parentPID"] as? Int ?? -1))
                && ($0["pid"] as? Int).map(isRunning) == true
        }
        try assert(running.compactMap { $0["pid"] as? Int } == [newPID], "One app-server runs on the Codex home: \(running)")
        try attach("legacy-codex-server-retired-window-send-on-new-server")
    }

    // case-contract: test_conversation_models_keep_newest_version_per_family | The model picker removes the Default entry, superseded aliases, older versions, and duplicate snapshots, keeping only the newest concrete version in each family. GPT-6 Luna replaces GPT-5.6 Luna, and Claude Opus 5.5 replaces the Opus alias and older snapshots. Claude Code names its newest release only through an alias entry's resolved model, so that resolved version supersedes the older concrete Opus 5 and keeps Claude Code's own display name. Alias entries with no resolved model are omitted. A remembered selection the filtered list no longer offers moves to its family's newest offered model and is written back, surviving a later refresh whose list no longer offers that family, while a still-offered selection is left alone. A cached intermediate version advances again when live discovery returns a newer version, and the picker and persisted selection converge. A remembered bare alias migrates to its family's offered release, but a dated snapshot pinned through the CLI is left in place because its family's undated release is not a higher version. The shared CLI/XPC list applies the same filtering to Codex and Claude, and the visible picker matches the Codex list. The model popover opens above its composer control.
    func test_conversation_models_keep_newest_version_per_family() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Model versions", roots: [fixture.primary.path])
        try openTask(named: "Model versions")

        let taskID = try taskID(named: "Model versions")
        try waitUntil(timeout: .seconds(15), "Startup warms Codex models") {
            let cached = try? self.runCLI(["conversation", "models", taskID, "--cached"])
            let list = (cached?["result"] as? [String: Any])?["models"] as? [[String: Any]]
            return list?.contains { $0["id"] as? String == "gpt-6-luna" } == true
        }
        let modelResult = try runCLI(["conversation", "models", taskID])["result"] as? [String: Any]
        let cliModelIDs = try unwrap(modelResult?["models"] as? [[String: Any]]).compactMap { $0["id"] as? String }
        try assert(!cliModelIDs.contains("gpt-5.6-luna"), "The CLI model list should omit the superseded GPT-5.6 Luna model.")
        try assert(!cliModelIDs.contains("default"), "The default pseudo-model should not appear in the selectable list.")

        let modelPicker = try waitFor("model-picker-menu", timeout: .seconds(5))
        try click(modelPicker)
        try waitUntil(timeout: .seconds(5), "The picker should list exactly the CLI model list: \(cliModelIDs).") {
            // The checked row's checkmark carries its row's identifier with a -checked suffix.
            let ids = try queryAll("model-option-*").compactMap(\.id)
            return Set(ids.filter { !($0.hasSuffix("-checked") && ids.contains(String($0.dropLast("-checked".count)))) })
                == Set(cliModelIDs.map { "model-option-\($0)" })
        }
        let luna = try waitFor("model-option-gpt-6-luna")
        try assert(luna.midY < modelPicker.top, "The model popover should appear above the composer control: \(luna.bounds) \(modelPicker.bounds)")
        try assert(try query("model-option-gpt-6-sol") != nil, "Other families should remain in the picker.")
        try assert(try query("model-option-gpt-6-mini") != nil, "Other families should remain in the picker.")
        try assert(try query("model-option-gpt-5.6-luna") == nil, "The older GPT-5.6 Luna model should be hidden from the picker.")
        try assert(try query("model-option-default") == nil, "The default pseudo-model should not appear in the picker.")
        try click(modelPicker)
        try waitForAbsence("model-option-gpt-6-luna", timeout: .seconds(5))

        // A remembered model the filtered list no longer offers follows its family
        // forward, so the composer and the next send agree on one model. The Sol family
        // is used deliberately: GPT-6 Luna is the fixture's default model, so a composer
        // that had not yet loaded a selection would display it and hide a regression.
        try assert(try runCLI(["conversation", "model", taskID, "set", "gpt-5.6-sol"])["result"] != nil,
                   "Seeding the superseded selection should succeed.")
        let codexFixturePath = try unwrap(codexFixtureExecutable)
        let liveModelsOverride = URL(fileURLWithPath: codexFixturePath + ".models-override")
        // The window here reads the cached list more slowly than the macOS one-second delay, so the
        // live list is held until the cached step has been seen.
        let liveModelsDelay = URL(fileURLWithPath: codexFixturePath + ".models-hold")
        try JSONSerialization.data(withJSONObject: [
            ["id": "gpt-6-luna", "displayName": "GPT-6 Luna", "isDefault": true,
             "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]],
            ["id": "gpt-7-sol", "displayName": "GPT-7 Sol", "isDefault": false,
             "supportedReasoningEfforts": ["low", "medium", "high", "xhigh"]],
            ["id": "gpt-6-mini", "displayName": "GPT-6 Mini", "isDefault": false,
             "supportedReasoningEfforts": ["low", "medium"]],
        ]).write(to: liveModelsOverride, options: .atomic)
        try Data().write(to: liveModelsDelay, options: .atomic)
        try openTask(named: "Model versions")
        try waitUntil(timeout: .seconds(5), "The cached catalog should first advance the superseded selection to GPT-6 Sol: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("GPT-6 Sol")
        }
        try click(try waitFor("model-picker-menu", timeout: .seconds(5)))
        try FileManager.default.removeItem(at: liveModelsDelay)
        try waitUntil(timeout: .seconds(10), "The composer should follow the live catalog from cached GPT-6 Sol to newer GPT-7 Sol: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("GPT-7 Sol")
        }
        try click(try waitFor("model-picker-menu", timeout: .seconds(5)))
        try attach("Composer advances from cached GPT-6 Sol to live GPT-7 Sol", elementID: "model-picker-menu")
        try attach("Composer follows the live catalog to GPT-7 Sol")
        try assert((try runCLI(["conversation", "model", taskID])["result"] as? [String: Any])?["modelID"] as? String == "gpt-7-sol",
                   "The bridge should report the same forwarded model the composer shows.")
        try FileManager.default.removeItem(at: liveModelsOverride)

        terminateApp()
        let aliasesExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-ui-aliases-only")
        try launchApp(defaultParent: fixture.parent.path)
        let claudeTask = try unwrap(try runCLI([
            "task", "create", "--title", "Alias-only Claude models", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])
        let claudeTaskID = try unwrap(claudeTask["id"] as? String)
        try openTask(named: "Alias-only Claude models")
        let claudeModels = try unwrap(try runCLI(
            ["conversation", "models", claudeTaskID],
            extraEnvironment: ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": aliasesExecutable.path]
        )["result"] as? [String: Any])
        try assert((claudeModels["models"] as? [[String: Any]])?.isEmpty == true,
                   "The alias-only Claude fixture should not expose unversioned aliases: \(claudeModels)")
        let claudePicker = try waitFor("model-picker-menu")
        try click(claudePicker)
        _ = try waitFor("model-effort-slider", timeout: .seconds(5))
        for alias in ["default", "opus", "sonnet", "haiku"] {
            try assert(try query("model-option-\(alias)") == nil, "The \(alias) alias is not offered.")
        }
        try click(claudePicker)
        try waitForAbsence("model-effort-slider", timeout: .seconds(5))
    }

    // case-contract: test_conversation_mode_rejects_unknown_mode_without_starting_a_turn | The composer keeps the committed model and effort stable while the picker is open, then updates when it is dismissed. Its popover lists provider models and includes an accessible discrete effort slider with Low, Medium, High, and Extra High choices, constrained by model-reported effort support when available; the visible opaque white knob has no focus border, the 6-point track is visibly thick, and the slider responds to dragging and keyboard arrows. A saved selection belongs to its conversation, persists through fresh CLI/XPC reads and reopening, and stays isolated between providers; legacy per-conversation selections remain available, while a provider-wide preference supplies the default for conversations without a selection. Effort persists per conversation. Malformed model IDs and unsupported efforts are rejected without replacing prior choices. The UI opens a second conversation, changes its model independently, and restores the first conversation's selection; unsupported modes and malformed model IDs are rejected before creating history.
    func test_conversation_mode_rejects_unknown_mode_without_starting_a_turn() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Conversation modes", roots: [fixture.primary.path])
        let conversationModesTaskID = try taskID(named: "Conversation modes")
        let modelResult = try runCLI(["conversation", "models", conversationModesTaskID])["result"] as? [String: Any]
        let availableModels = try unwrap(modelResult?["models"] as? [[String: Any]])
        try assert(!availableModels.isEmpty, "Codex lists models.")
        let migratedModelID = try unwrap(availableModels.first?["id"] as? String)
        let legacyModelData = try JSONSerialization.data(withJSONObject: ["codex": migratedModelID])
        let legacyModelHex = legacyModelData.map { String(format: "%02x", $0) }.joined()
        // Seed the real task row with its pre-global model.
        try sqlite("UPDATE board_tasks SET conversationModelIDsData = X'\(legacyModelHex)' WHERE title = 'Conversation modes'")
        let migratedModel = try unwrap(try runCLI(["conversation", "model", conversationModesTaskID])["result"] as? [String: Any])
        try assert(migratedModel["modelID"] as? String == migratedModelID,
                   "The first bridge read should preserve the legacy model for this conversation.")

        try openTask(named: "Conversation modes")
        let modelPicker = try waitFor("model-picker-menu", timeout: .seconds(5))
        try assert(modelPicker.label.contains("effort: Medium"), "The selected model effort should default to Medium: \(modelPicker.label)")
        func displayedModelValue() -> String {
            let rawValue = modelPickerLabel()
            return rawValue.components(separatedBy: ", effort:").first?
                .replacingOccurrences(of: "Model: ", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawValue
        }
        func shows(_ model: [String: Any]) -> Bool {
            let displayedModel = displayedModelValue()
            return displayedModel.caseInsensitiveCompare(model["name"] as? String ?? "") == .orderedSame
                || displayedModel.caseInsensitiveCompare(model["id"] as? String ?? "") == .orderedSame
        }
        let selectedModelIsAvailable = (try? waitUntil(timeout: .seconds(10)) { availableModels.contains(where: shows) }) ?? false
        let selectedModel: [String: Any]
        if let codexModel = availableModels.first(where: shows) {
            selectedModel = codexModel
        } else {
            try assert(!selectedModelIsAvailable && displayedModelValue() == "GPT-6 Luna",
                       "The composer should show a Codex model or its offline fallback; selected='\(displayedModelValue())', available=\(availableModels).")
            selectedModel = ["name": "GPT-6 Luna", "id": "gpt-6-luna"]
        }
        let selectedModelName = try unwrap(selectedModel["name"] as? String)
        let selectedModelID = try unwrap(selectedModel["id"] as? String)
        try assert(selectedModelID == migratedModelID, "The visible picker should restore the legacy model saved on this conversation.")
        let alternateModel = try unwrap(availableModels.first { $0["id"] as? String != selectedModelID }, "The Codex fixture should expose multiple models.")
        let alternateID = try unwrap(alternateModel["id"] as? String)
        let alternateName = alternateModel["name"] as? String ?? alternateID
        func showsAlternate() -> Bool { shows(["name": alternateName, "id": alternateID]) }
        func showsSelected() -> Bool { shows(["name": selectedModelName, "id": selectedModelID]) }
        func committedEffort() throws -> String? {
            (try runCLI(["conversation", "effort", conversationModesTaskID])["result"] as? [String: Any])?["effort"] as? String
        }
        func stagedEffort() -> String { self.accessibleLabelOrValue(of: (try? self.query("selected-model-effort")) ?? nil) }
        func togglePicker() throws { try click(try waitFor("model-picker-menu")) }
        func chooseOption(_ id: String) throws {
            try click(try waitFor("model-option-\(id)", timeout: .seconds(5)))
        }

        try togglePicker()
        try chooseOption(alternateID)
        try assert(showsSelected(), "The composer model label should stay committed while the picker is open: \(modelPickerLabel())")
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "Choosing a model should update the composer selection: \(modelPickerLabel())") { showsAlternate() }
        try attach("The conversation model picker shows its committed selection", elementID: "model-picker-menu")
        let limitedModel = try unwrap(availableModels.first { $0["id"] as? String == "gpt-6-mini" })
        try assert(limitedModel["supportedEfforts"] as? [String] == ["low", "medium"], "Mini supports only Low and Medium: \(limitedModel)")

        try togglePicker()
        var effortSlider = try waitFor("model-effort-slider", timeout: .seconds(5))
        try assert(effortSlider.label == "Model effort", "The slider is labelled Model effort: \(effortSlider.label)")
        try assert(effortTitle(of: effortSlider) == "Medium", "The slider should expose its selected effort accessibly: \(String(describing: effortSlider.value))")
        try assertPixel(effortSlider, normalizedX: 0.34, normalizedY: 0.5, rgb: (255, 255, 255), accuracy: 30)
        try assertTrackThickness(effortSlider)
        try click(effortSlider, atX: 0.34, y: 0.5)
        try moveMouseAway()
        try assertNoBlueFocusOutline(try waitFor("model-effort-slider"))
        func waitForEffort(_ title: String, _ message: String, committed: String? = "Medium") throws {
            try waitUntil(timeout: .seconds(5), "\(message): staged \(stagedEffort()), slider \(String(describing: effortTitle(of: try query("model-effort-slider")))), picker \(modelPickerLabel())") {
                let slider = try self.query("model-effort-slider")
                return stagedEffort() == title && self.effortTitle(of: slider) == title
                    && (committed.map { self.modelPickerLabel().contains("effort: \($0)") } ?? true)
            }
        }
        // Inset from the frame's edges, which land outside the control.
        for (position, title) in [(0.05, "Low"), (1.0 / 3.0, "Medium"), (2.0 / 3.0, "High"), (0.95, "Extra High")] {
            try click(try waitFor("model-effort-slider"), atX: position, y: 0.5)
            try waitForEffort(title, "Selecting \(title) should update the visible effort and slider value")
        }
        try click(try waitFor("model-effort-slider"), atX: 0.02, y: 0.5)
        try waitForEffort("Low", "Clicking the start of the visible effort track should select Low", committed: nil)
        try click(try waitFor("model-effort-slider"), atX: 2.0 / 3.0, y: 0.5)
        try waitForEffort("High", "Clicking two-thirds along the visible effort track should select High", committed: nil)
        effortSlider = try waitFor("model-effort-slider")
        try drag(from: (effortSlider.left + Int(Double(effortSlider.width) * 0.34), effortSlider.midY),
                 to: (effortSlider.left + Int(Double(effortSlider.width) * 0.67), effortSlider.midY), press: 0.1, hold: 0.2)
        try waitForEffort("High", "Dragging the visible knob should move the effort selection", committed: nil)
        try keys("Right")
        try waitForEffort("Extra High", "The right arrow key should step the visible effort slider to Extra High", committed: nil)
        try assert(modelPickerLabel().contains("effort: Medium"), "The composer effort should stay committed while the picker is open: \(modelPickerLabel())")
        try assert(try committedEffort() == "medium", "Effort changes should not persist before the picker is dismissed.")
        try keys("Escape")
        try waitForAbsence("model-effort-slider", timeout: .seconds(5))
        try waitUntil(timeout: .seconds(5), "Dismissing the picker should apply the staged effort: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("effort: Extra High")
        }
        try waitUntil(timeout: .seconds(5), "Effort changes should persist after the picker is dismissed.") { try committedEffort() == "xhigh" }
        try togglePicker()
        try chooseOption("gpt-6-mini")
        try assert(modelPickerLabel().contains(alternateName) && modelPickerLabel().contains("effort: Extra High"),
                   "The composer should retain its committed model and effort while a restricted model is being previewed: \(modelPickerLabel())")
        try waitUntil(timeout: .seconds(5), "The staged selection should clamp to the model's supported effort: \(stagedEffort())") { stagedEffort() == "Medium" }
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "Dismissing after changing to a restricted model should apply its clamped effort: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("GPT-6 Mini") && self.modelPickerLabel().contains("effort: Medium")
        }
        try waitUntil(timeout: .seconds(5), "The clamped effort should persist after the picker is dismissed.") { try committedEffort() == "medium" }
        try togglePicker()
        try click(try waitFor("model-effort-slider", timeout: .seconds(5)), atX: 0.95, y: 0.5)
        // Give a wrong step time to show before checking it didn't.
        Thread.sleep(forTimeInterval: 0.5)
        try waitForEffort("Medium", "The restricted slider must not select an unsupported High effort")
        try chooseOption(selectedModelID)
        try assert(modelPickerLabel().contains("GPT-6 Mini"), "The model label should remain committed until picker dismissal: \(modelPickerLabel())")
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "Dismissing commits the default model: \(modelPickerLabel())") { self.modelPickerLabel().contains(selectedModelName) }
        try togglePicker()
        try click(try waitFor("model-effort-slider", timeout: .seconds(5)), atX: 2.0 / 3.0, y: 0.5)
        try waitUntil(timeout: .seconds(5), "High is staged while Medium stays committed.") {
            stagedEffort() == "High" && self.modelPickerLabel().contains("effort: Medium")
        }
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "Dismissing commits High: \(modelPickerLabel())") { self.modelPickerLabel().contains("effort: High") }
        try waitUntil(timeout: .seconds(5), "The selected effort should persist through a fresh CLI/XPC request.") { try committedEffort() == "high" }
        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Conversation modes")
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "Reopening the task should restore its effort selection: \(stagedEffort())") { stagedEffort() == "High" }
        try togglePicker()
        try waitForAbsence("model-effort-slider", timeout: .seconds(5))

        try togglePicker()
        try chooseOption(alternateID)
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "The alternate model is committed: \(modelPickerLabel())") { self.modelPickerLabel().contains(alternateName) }
        try waitUntil(timeout: .seconds(5), "The committed model should persist through a fresh CLI/XPC request.") {
            (try self.runCLI(["conversation", "model", conversationModesTaskID])["result"] as? [String: Any])?["modelID"] as? String == alternateID
        }
        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Conversation modes")
        try waitUntil(timeout: .seconds(5), "Reopening the task should restore the last selected model: \(modelPickerLabel())") {
            self.modelPickerLabel().contains(alternateName)
        }

        try createTaskFixture(title: "Global model selection", roots: [fixture.primary.path])
        let globalModelTaskID = try taskID(named: "Global model selection")
        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Global model selection")
        try waitUntil(timeout: .seconds(5), "A conversation without its own choice should start with the provider's remembered default: \(modelPickerLabel())") {
            self.modelPickerLabel().contains(alternateName)
        }
        try togglePicker()
        try chooseOption(selectedModelID)
        try togglePicker()
        try waitUntil(timeout: .seconds(5), "The second conversation commits its own model: \(modelPickerLabel())") { self.modelPickerLabel().contains(selectedModelName) }
        try attach("The second conversation shows its own model selection", elementID: "model-picker-menu")
        try waitUntil(timeout: .seconds(10), "The second conversation should persist its own model choice.") {
            ((try? self.runCLI(["conversation", "model", globalModelTaskID]))?["result"] as? [String: Any])?["modelID"] as? String == selectedModelID
        }
        try click(try waitFor("back-to-board-button"))
        try openTask(named: "Conversation modes")
        try waitUntil(timeout: .seconds(5), "Reopening the first conversation should restore its independent model choice: \(modelPickerLabel())") {
            self.modelPickerLabel().contains(alternateName)
        }
        try attach("Reopening restores the first conversation's model", elementID: "model-picker-menu")

        try setPlanMode(true)

        try typeIntoField("message-composer", text: "/plan")
        _ = try waitFor("slash-command-plan", timeout: .seconds(5))
        try keys("Return")
        try waitUntil(timeout: .seconds(5), "Choosing /plan removes the typed command.") {
            (try self.query("message-composer")?.label ?? "/plan").isEmpty
        }
        try assert(try isModeOn("conversation-plan-button"), "Choosing /plan should switch modes without sending a message.")

        try assertCLIError(
            try runCLI(["conversation", "send", conversationModesTaskID, "--message", "Hello", "--mode", "unsupported"], expectedStatus: 2),
            code: "invalid_argument"
        )
        let history = try runCLI(["conversation", "history", conversationModesTaskID])["result"] as? [String: Any]
        try assert((history?["messages"] as? [Any])?.count == 0, "The rejected send started no history.")
        try assert((history?["activities"] as? [Any])?.count == 0, "The rejected send recorded no activity.")
        try attach("Plan mode is visible in the conversation composer")
    }

    // case-contract: test_conversation_models_cache_and_refresh | Startup warms the Claude cache, unchanged navigation avoids discovery, binary replacement refreshes it and the picker requests live models. Codex and Claude filtered model lists persist across fresh CLI/XPC requests; an unavailable workspace fails refresh without clearing the previous cache. The visible Claude picker shows the seeded cached option before replacing it with the filtered versioned provider list, and, when the installed provider executable fails to launch, stays on Claude and retains the cached option.
    func test_conversation_models_cache_and_refresh() throws {
        let claudeExecutable = try installClaudeFixtureExecutable(named: "claude-fixture-model-cache")
        let claudeOwnerMarker = dataDirectory.appendingPathComponent(".playhouse-claude-fixture-owner")
        let claudeOwnerValue = "Playhouse test owns this Claude Code protocol fixture (v1).\n"
        try launchApp(defaultParent: fixture.parent.path)
        let claudeTask = try unwrap(try runCLI([
            "task", "create", "--title", "Claude cached models", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])
        let claudeTaskID = try unwrap(claudeTask["id"] as? String)
        func models(_ taskID: String, cached: Bool = false) throws -> [[String: Any]] {
            try unwrap((try runCLI(["conversation", "models", taskID] + (cached ? ["--cached"] : []))["result"] as? [String: Any])?["models"] as? [[String: Any]])
        }
        try waitUntil(timeout: .seconds(15), "Startup should populate the Claude cache") {
            try models(claudeTaskID, cached: true).first?["id"] as? String == "claude-opus-5-5"
        }
        let seededClaudeModels = try models(claudeTaskID)
        try assert(seededClaudeModels.compactMap { $0["id"] as? String } == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-4-6"],
                   "Claude lists its versioned models: \(seededClaudeModels)")
        try assert(!seededClaudeModels.contains { $0["id"] as? String == "default" }, "Claude's list has no Default.")
        // Seed the real cache through a discovery that reports a stale list.
        let modelsOverride = URL(fileURLWithPath: claudeExecutable.path + ".models-override")
        func seedClaudeModelCache(_ models: [[String: String]]) throws {
            try JSONSerialization.data(withJSONObject: models).write(to: modelsOverride)
            _ = try runCLI(["conversation", "models", claudeTaskID])
            try FileManager.default.removeItem(at: modelsOverride)
        }
        try seedClaudeModelCache([["value": "cached-model", "displayName": "Cached Claude Model"]])
        // Discovery holds until the picker has shown the cached option: under load, opening the
        // task and its picker outlasted the fixture's 8 s `.models-delay`.
        let modelsHold = URL(fileURLWithPath: claudeExecutable.path + ".models-hold")
        try Data().write(to: modelsHold)
        defer { try? FileManager.default.removeItem(at: modelsHold) }
        let persistedClaudeModels = try models(claudeTaskID, cached: true)
        try assert(persistedClaudeModels.first?["name"] as? String == "Cached Claude Model", "A fresh bridge request should read the seeded real preferences cache: \(persistedClaudeModels)")
        try Data().write(to: URL(fileURLWithPath: claudeExecutable.path + ".track-models"))
        try openTask(named: "Claude cached models")
        let claudePicker = try waitFor("model-picker-menu", timeout: .seconds(5))
        let probe = claudeExecutable.path + ".models-requested"
        try assert(!FileManager.default.fileExists(atPath: probe), "Navigation requested Claude discovery")
        try click(claudePicker)
        _ = try waitFor("model-option-cached-model", timeout: .seconds(5))
        try? FileManager.default.removeItem(at: modelsHold)
        _ = try waitFor("model-option-claude-opus-5-5", timeout: .seconds(15))
        try waitForAbsence("model-option-cached-model", timeout: .seconds(5))
        try assert(try query("model-option-default") == nil, "No Default option.")
        try click(try waitFor("model-picker-menu"))
        let refreshedClaudeCache = try models(claudeTaskID, cached: true)
        try assert(refreshedClaudeCache.compactMap { $0["id"] as? String } == ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-4-6"],
                   "The real provider refresh should replace the stale persisted cache: \(refreshedClaudeCache)")

        try assert(try String(contentsOf: claudeOwnerMarker, encoding: .utf8) == claudeOwnerValue,
                   "Only replace the test-owned executable after verifying its ownership marker.")
        try assert(FileManager.default.fileExists(atPath: probe), "Picker should request discovery")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1700000000)], ofItemAtPath: claudeExecutable.path)
        try JSONSerialization.data(withJSONObject: [["value": "upgraded-model", "displayName": "Upgraded Claude"]]).write(to: modelsOverride)
        _ = try runCLI(["task", "create", "--title", "Claude upgraded", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude"])
        try openTask(named: "Claude upgraded")
        try waitUntil(timeout: .seconds(15), "Binary replacement should refresh the cache") {
            try models(claudeTaskID, cached: true).first?["id"] as? String == "upgraded-model"
        }
        try seedClaudeModelCache([["value": "offline-cached-model", "displayName": "Offline Cached Claude"]])
        // Claude stays installed but can't start: a missing executable would instead move the
        // unstarted conversation to an installed provider.
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: claudeExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claudeExecutable.path)
        let offlineTask = try unwrap(try runCLI([
            "task", "create", "--title", "Claude cached offline", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])
        let offlineTaskID = try unwrap(offlineTask["id"] as? String)
        try openTask(named: "Claude cached offline")
        try waitUntil(timeout: .seconds(10), "A Claude launch failure keeps the conversation on Claude.") {
            (try self.query("conversation-provider-menu")?.label ?? "").contains("Claude")
        }
        try assert(try taskRecord(id: offlineTaskID)?["conversationProvider"] as? String == "claude", "The task stays on Claude.")
        try click(try waitFor("model-picker-menu", timeout: .seconds(5)))
        _ = try waitFor("model-option-offline-cached-model", timeout: .seconds(5))
        let retainedOfflineCache = try models(offlineTaskID, cached: true)
        try assert(retainedOfflineCache.first?["name"] as? String == "Offline Cached Claude", "The failed launch keeps the cache: \(retainedOfflineCache)")
    }

    // case-contract: test_codex_message_timestamps | Playhouse stores each Codex message with the time it recorded it, and fresh CLI/XPC reads and app restarts show that same stored time. A timestamp in the provider's own thread history has no effect, because history is read only from Playhouse's store.
    func test_codex_message_timestamps() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-unique-turns-success")
        let marker = URL(fileURLWithPath: executable.path + ".provider-timestamp")
        try? FileManager.default.removeItem(at: marker)
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex timestamp UI", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Codex timestamp UI")
        try openTask(named: "Codex timestamp UI")
        try typeIntoField("message-composer", text: "Check message time.")
        try click(try waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "The turn should settle before its stored time is read.") { try self.noTurnIsRunning() }
        func storedReply() throws -> [String: Any] {
            let history = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
            return try unwrap((history["messages"] as? [[String: Any]])?.last { $0["role"] as? String == "assistant" }, "the reply")
        }
        let reply = try storedReply()
        let replyID = try unwrap(reply["id"] as? String)
        let recordedAt = try unwrap(ISO8601DateFormatter().date(from: try unwrap(reply["createdAt"] as? String)))
        try assert(abs(recordedAt.timeIntervalSinceNow) < 120, "The reply carries the time Playhouse stored it.")
        // The app shows times in US English when no locale is set, as the test display sets none.
        let recordedLabel = recordedAt.formatted(.dateTime.hour().minute().locale(Locale(identifier: "en_US")))
        _ = try waitFor("message-time-\(replyID)", timeout: .seconds(15))
        try relaunchApp()
        try openTask(named: "Codex timestamp UI")
        let timestamp = try waitFor("message-time-\(replyID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: timestamp) == recordedLabel, "A restart shows the stored time: \(accessibleLabelOrValue(of: timestamp)) vs \(recordedLabel)")
        try attach("Restored Codex timestamp")
        try attach("Restored Codex timestamp detail", elementID: "message-time-\(replyID)")
        // The provider's own thread history now carries a different time; history never reads it.
        try Data().write(to: marker)
        try assert(try storedReply()["createdAt"] as? String == reply["createdAt"] as? String, "The stored time is unchanged.")
        try relaunchApp()
        try openTask(named: "Codex timestamp UI")
        let storedTimestamp = try waitFor("message-time-\(replyID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: storedTimestamp) == recordedLabel, "A provider-supplied time does not replace the stored one.")
        try attach("Stored Codex timestamp unaffected by provider history")
    }

    // case-contract: test_conversation_effort_dispatches_to_codex | The selected effort persists through CLI/XPC reads and reaches Codex turn/start collaborationMode.settings.reasoningEffort; a model's advertised effort limit rejects unsupported requests before history is created. The UI selects Extra High and sends a Sol turn, then sends a Luna turn; each stored reply stays attributed to the model its own turn ran on, and both replies show their stored timestamps after an app reload.
    func test_conversation_effort_dispatches_to_codex() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-unique-turns-success")
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex effort UI", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Codex effort UI")
        try openTask(named: "Codex effort UI")
        _ = try waitFor("model-prompt", containing: "Send a message to Codex · Luna.", timeout: .seconds(10))
        try click(try waitFor("model-picker-menu", timeout: .seconds(10)))
        try click(try waitFor("model-effort-slider", timeout: .seconds(5)), atX: 0.95, y: 0.5)
        try waitUntil(timeout: .seconds(5), "Extra High is staged.") {
            self.accessibleLabelOrValue(of: try self.query("selected-model-effort")) == "Extra High"
        }
        try click(try waitFor("model-option-gpt-6-sol"))
        try click(try waitFor("model-picker-menu"))
        _ = try waitFor("model-prompt", containing: "Send a message to Codex · Sol.", timeout: .seconds(10))
        try assert((try runCLI(["conversation", "model", taskID])["result"] as? [String: Any])?["modelID"] as? String == "gpt-6-sol", "Sol is saved.")
        let unsupported = try runCLI(["conversation", "send", taskID, "--message", "Unsupported effort.", "--model", "gpt-6-mini"], expectedStatus: 2)
        try assertCLIError(unsupported, code: "invalid_argument")
        let emptyHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        try assert((emptyHistory["messages"] as? [Any])?.count == 0, "The rejected send created no history.")
        let reply = "Answers received: Blue / fixture-secret."
        try typeIntoField("message-composer", text: "Check Codex effort dispatch.")
        try click(try waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "The Codex fixture's reply should arrive.") { try self.transcriptMessage(reply) != nil }
        _ = try waitFor("assistant-provider-*", containing: "Codex · Sol", timeout: .seconds(10))
        try click(try waitFor("model-picker-menu"))
        try click(try waitFor("model-option-gpt-6-luna", timeout: .seconds(5)))
        try click(try waitFor("model-picker-menu"))
        // With a transcript the empty-state prompt is gone; the picker names the model.
        try waitUntil(timeout: .seconds(10), "Luna is committed: \(modelPickerLabel())") { self.modelPickerLabel().contains("GPT-6 Luna") }
        try typeIntoField("message-composer", text: "Check the next model.")
        try click(try waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "The second reply arrives.") {
            try self.queryAll("assistant-message-*", containing: reply).filter { $0.label == reply || $0.name == reply }.count >= 2
        }
        try assert(try query("assistant-provider-*", containing: "Codex · Sol") != nil, "The earlier reply keeps the model its own turn ran on.")
        _ = try waitFor("assistant-provider-*", containing: "Codex · Luna", timeout: .seconds(10))
        // The latest ordinary reply is the one the user's turn got, not a reply to a status nudge.
        let effortHistory = try unwrap(try runCLI(["conversation", "history", taskID])["result"] as? [String: Any])
        let replies = ordinaryMessages(effortHistory["messages"] as? [[String: Any]] ?? []).filter { ($0["role"] as? String) == "assistant" }
        let firstReplyItem = try unwrap(replies.first?["id"] as? String)
        let latestReplyItem = try unwrap(replies.last?["id"] as? String)
        try assert(latestReplyItem != firstReplyItem, "Two replies are stored.")
        try assert(replies.first?["modelID"] as? String == "gpt-6-sol", "The first reply ran on Sol: \(replies)")
        try assert(replies.last?["modelID"] as? String == "gpt-6-luna", "The second reply ran on Luna: \(replies)")
        try relaunchApp()
        try openTask(named: "Codex effort UI")
        _ = try waitFor("message-time-\(latestReplyItem)", timeout: .seconds(10))
        try attach("Codex message timestamp")
        try attach("Codex message timestamp detail", elementID: "message-time-\(latestReplyItem)")
        _ = try scrollUp(over: try waitFor("conversation-scroll-view"), until: "assistant-message-\(firstReplyItem)")
        _ = try waitFor("message-time-\(firstReplyItem)", timeout: .seconds(5))
        try assert(try query("assistant-provider-*", containing: "Codex · Sol") != nil, "The earlier reply's model survives a reload.")
        let turns = fixtureHistoryTurns(executable)
        try assert(turns.last?["reasoningEffort"] as? String == "xhigh", "Codex received Extra High: \(String(describing: turns.last))")
        let effort = try unwrap(try runCLI(["conversation", "effort", taskID])["result"] as? [String: Any])
        try assert(effort["effort"] as? String == "xhigh", "The effort stays Extra High.")
    }

    // case-contract: test_codex_history_keeps_loaded_thread_model | After a Codex turn on a non-default model (Sol) ends, loading history never resumes the Codex thread, with Sol still selected or after the selection moves to another non-default model (Mini), and the stored reply stays attributed to Sol. A subsequent send on Luna also resumes despite Codex reporting Sol, starts the turn with Luna, shows its reply without an error, and records Luna for that turn. The selected model remains associated with the conversation. A second Codex conversation that never chose a model keeps the model its own turn ran on, in CLI/XPC reads and in the reopened composer’s picker, after the provider-wide remembered selection moves to another model.
    func test_codex_history_keeps_loaded_thread_model() throws {
        let executable = try installCodexFixtureExecutable(named: "codex-fixture-unique-turns-success")
        let historyURL = URL(fileURLWithPath: executable.path + ".history")
        let keptModel = URL(fileURLWithPath: executable.path + ".resume-keeps-model")
        try launchApp(defaultParent: fixture.parent.path)
        try createTaskFixture(title: "Codex kept model UI", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Codex kept model UI")
        func savedModel(_ id: String) -> String? {
            ((try? self.runCLI(["conversation", "model", id]))?["result"] as? [String: Any])?["modelID"] as? String
        }
        func choose(_ model: String) throws {
            try click(try waitFor("model-picker-menu", timeout: .seconds(10)))
            try click(try waitFor("model-option-\(model)", timeout: .seconds(5)))
            try click(try waitFor("model-picker-menu"))
        }
        try openTask(named: "Codex kept model UI")
        try choose("gpt-6-sol")
        _ = try waitFor("model-prompt", containing: "Send a message to Codex · Sol.", timeout: .seconds(10))
        try typeIntoField("message-composer", text: "Run on Sol.")
        try click(try waitFor("send-message-button") { $0.enabled })
        let reply = "Answers received: Blue / fixture-secret."
        try waitUntil(timeout: .seconds(15), "The Sol turn's reply should arrive.") { try self.transcriptMessage(reply) != nil }
        _ = try waitFor("assistant-provider-*", containing: "Codex · Sol", timeout: .seconds(5))
        // History is read from Playhouse's store, so reopening never resumes the Codex thread,
        // whether or not the selected model matches the one Codex holds the thread on.
        try assert(savedModel(taskID) == "gpt-6-sol", "Sol is saved.")
        try "gpt-6-sol\n".write(to: keptModel, atomically: true, encoding: .utf8)
        func recordedResumes() -> [[String: String]] {
            ((try? JSONSerialization.jsonObject(with: Data(contentsOf: historyURL))) as? [String: Any])?["threadResumeKeptModels"] as? [[String: String]] ?? []
        }
        let resumesBefore = recordedResumes()
        try backToBoardIfNeeded()
        try openTask(named: "Codex kept model UI")
        try waitUntil(timeout: .seconds(10), "The reply shows again.") { try self.transcriptMessage(reply) != nil }
        try waitUntil(timeout: .seconds(10), "Opening the conversation should restore its saved model selection: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("GPT-6 Sol")
        }
        try attach("Reopening the Codex conversation restores Sol", elementID: "model-picker-menu")
        try assert(try query("codex-chat-error") == nil, "No error shows.")
        try choose("gpt-6-mini")
        try waitUntil(timeout: .seconds(10), "Mini is committed: \(modelPickerLabel())") { self.modelPickerLabel().contains("GPT-6 Mini") }
        try waitUntil(timeout: .seconds(10), "Mini is saved.") { savedModel(taskID) == "gpt-6-mini" }
        try backToBoardIfNeeded()
        try openTask(named: "Codex kept model UI")
        try waitUntil(timeout: .seconds(10), "History still shows the Sol reply.") { try self.transcriptMessage(reply) != nil }
        try assert(try query("assistant-provider-*", containing: "Codex · Sol") != nil, "The stored reply keeps the model its turn ran on.")
        let resumed = (try? waitUntil(timeout: .seconds(3)) { !FileManager.default.fileExists(atPath: keptModel.path) }) ?? false
        try assert(!resumed, "Reopening must not resume the Codex thread.")
        try assert(recordedResumes() == resumesBefore, "Reopening must not resume the Codex thread.")
        try assert(try query("codex-chat-error") == nil, "Loading history never depends on the Codex thread's model.")
        try attach("Stored history loads with Mini selected and no Codex resume")
        // The thread still reports Sol, but a new turn should switch to the
        // model selected in this conversation.
        try choose("gpt-6-luna")
        try waitUntil(timeout: .seconds(10), "Luna is committed: \(modelPickerLabel())") { self.modelPickerLabel().contains("GPT-6 Luna") }
        try waitUntil(timeout: .seconds(10), "Luna is saved.") { savedModel(taskID) == "gpt-6-luna" }
        try "gpt-6-sol\n".write(to: keptModel, atomically: true, encoding: .utf8)
        try typeIntoField("message-composer", text: "Run on Luna.")
        try click(try waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("assistant-provider-*", containing: "Codex · Luna", timeout: .seconds(15))
        try assert(try query("codex-chat-error") == nil, "A model change inside an existing thread should not show a mismatch error.")
        try assert(!FileManager.default.fileExists(atPath: keptModel.path), "The send resumed the thread.")
        let turns = fixtureHistoryTurns(executable)
        try assert(turns.last { ($0["userMessage"] as? String)?.hasSuffix("Run on Luna.") == true }?["modelID"] as? String == "gpt-6-luna",
                   "The resumed Codex thread should run the newly selected model: \(turns)")
        try waitUntil(timeout: .seconds(10), "The selected model should remain persisted for this conversation.") { savedModel(taskID) == "gpt-6-luna" }
        // A conversation that never chose a model keeps the one its own turns ran on, after the
        // provider-wide remembered selection moves to another model.
        try waitUntil(timeout: .seconds(30), "The Luna turn settles.") { try self.noTurnIsRunning() }
        try backToBoardIfNeeded()
        try createTaskFixture(title: "Codex history model", roots: [fixture.primary.path])
        let unselectedTaskID = try self.taskID(named: "Codex history model")
        _ = try runCLI(["conversation", "send", unselectedTaskID, "--message", "Run on the remembered model."])
        _ = try runCLI(["conversation", "model", taskID, "set", "gpt-6-mini"])
        for _ in 0..<2 {
            try assert(savedModel(unselectedTaskID) == "gpt-6-luna",
                       "The model comes from the conversation's own latest Codex turn, not the remembered selection.")
        }
        try openTask(named: "Codex history model")
        try waitUntil(timeout: .seconds(10), "Opening the conversation shows the model its own turns ran on: \(modelPickerLabel())") {
            self.modelPickerLabel().contains("GPT-6 Luna")
        }
        try attach("Codex model resolved from the conversation's own turns", elementID: "model-picker-menu")
        try attach("The existing Codex thread switches to Luna")
    }

    // case-contract: test_conversation_effort_dispatches_to_claude | Claude's model picker omits Default and aliases, showing Opus 5.5 resolved from Claude Code's bare alias entry as the concrete latest choice in place of the older Opus 5. Selecting it changes the prompt and reply label to Claude · Opus 5.5, and later model changes preserve the old reply's model attribution. The selected effort persists through CLI/XPC reads and reaches Claude Code as CLAUDE_CODE_EFFORT_LEVEL; the UI selects Extra High and sends a Claude fixture turn whose recorded environment value is xhigh.
    func test_conversation_effort_dispatches_to_claude() throws {
        let executable = try installClaudeFixtureExecutable(named: "claude-fixture-ui")
        try launchApp(defaultParent: fixture.parent.path)
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Claude effort UI", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])
        let taskID = try unwrap(created["id"] as? String)
        try openTask(named: "Claude effort UI")
        try click(try waitFor("model-picker-menu", timeout: .seconds(10)))
        _ = try waitFor("model-option-claude-opus-5-5", timeout: .seconds(5))
        try assert(try query("model-option-default") == nil, "The Claude Default pseudo-model should not appear in the menu.")
        try assert(try query("model-option-opus") == nil, "The versioned Opus model should replace its alias.")
        try assert(try query("model-option-claude-opus-5") == nil, "The alias resolving to Opus 5.5 should supersede the older concrete Opus 5 entry.")
        try attach("Claude model list shows the newest version of each family")
        try click(try waitFor("model-option-claude-opus-5-5"))
        try click(try waitFor("model-picker-menu"))
        _ = try waitFor("model-prompt", containing: "Send a message to Claude · Opus 5.5.", timeout: .seconds(10))
        try attach("Composer shows the selected Claude Opus 5.5 model")
        try click(try waitFor("model-picker-menu"))
        try click(try waitFor("model-effort-slider", timeout: .seconds(5)), atX: 0.95, y: 0.5)
        try waitUntil(timeout: .seconds(5), "Extra High is staged.") {
            self.accessibleLabelOrValue(of: try self.query("selected-model-effort")) == "Extra High"
        }
        try click(try waitFor("model-picker-menu"))
        try typeIntoField("message-composer", text: "Check Claude effort dispatch.")
        try click(try waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "Claude replies.") { try self.transcriptMessage("OK.") != nil }
        _ = try waitFor("assistant-provider-*", containing: "Claude · Opus 5.5", timeout: .seconds(5))
        try click(try waitFor("model-picker-menu"))
        try click(try waitFor("model-option-claude-sonnet-5-5", timeout: .seconds(5)))
        try click(try waitFor("model-picker-menu"))
        // With a transcript the empty-state prompt is gone; the picker names the model.
        try waitUntil(timeout: .seconds(10), "Sonnet is committed: \(modelPickerLabel())") { self.modelPickerLabel().contains("Sonnet 5.5") }
        try assert(try query("assistant-provider-*", containing: "Claude · Opus 5.5") != nil, "Changing the selected model must not relabel the earlier reply.")
        let turns = fixtureHistoryTurns(executable)
        try assert(turns.last?["effort"] as? String == "xhigh", "Claude Code received Extra High: \(String(describing: turns.last))")
        let arguments = try unwrap(turns.last?["arguments"] as? [String])
        let modelArgumentIndex = try unwrap(arguments.firstIndex(of: "--model"))
        try assert(arguments.dropFirst(modelArgumentIndex + 1).first == "claude-opus-5-5", "The selected Claude model should reach Claude Code: \(arguments)")
        let effort = try unwrap(try runCLI(["conversation", "effort", taskID])["result"] as? [String: Any])
        try assert(effort["effort"] as? String == "xhigh", "The effort stays Extra High.")
    }

    // case-contract: test_claude_empty_question_request_is_rejected | Claude AskUserQuestion requests with no questions are rejected through the control protocol, fail the turn, and mark the task Blocked; the UI shows the blocked task and its intervention indicator.
    func test_claude_empty_question_request_is_rejected() throws {
        try installClaudeFixtureExecutable(named: "claude-fixture-empty-question")
        let created = try unwrap(try runCLI([
            "task", "create", "--title", "Empty Claude question", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])["result"] as? [String: Any])
        let taskID = try unwrap(created["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: "Empty Claude question")
        try typeIntoField("message-composer", text: "Ask an empty structured question.")
        try click(try waitFor("send-message-button") { $0.enabled })
        try waitUntil(timeout: .seconds(15), "The task becomes Blocked.") { try self.taskRecord(id: taskID)?["status"] as? String == "Blocked" }
        try click(try waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(15))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Blocked", "The task stays Blocked.")
        _ = try waitFor("blocked-waiting-indicator", timeout: .seconds(5))
        try assertTaskVisible("Empty Claude question", inColumn: "Blocked")
    }
}

extension LinuxUIFixture {
    static let cases20: [String: LinuxUICase] = [
        "test_conversation_model_shown_is_the_model_sent": { try $0.test_conversation_model_shown_is_the_model_sent() },
        "test_codex_legacy_keyed_server_retires_after_restart": { try $0.test_codex_legacy_keyed_server_retires_after_restart() },
        "test_conversation_models_keep_newest_version_per_family": { try $0.test_conversation_models_keep_newest_version_per_family() },
        "test_conversation_mode_rejects_unknown_mode_without_starting_a_turn": { try $0.test_conversation_mode_rejects_unknown_mode_without_starting_a_turn() },
        "test_conversation_models_cache_and_refresh": { try $0.test_conversation_models_cache_and_refresh() },
        "test_codex_message_timestamps": { try $0.test_codex_message_timestamps() },
        "test_conversation_effort_dispatches_to_codex": { try $0.test_conversation_effort_dispatches_to_codex() },
        "test_codex_history_keeps_loaded_thread_model": { try $0.test_codex_history_keeps_loaded_thread_model() },
        "test_conversation_effort_dispatches_to_claude": { try $0.test_conversation_effort_dispatches_to_claude() },
        "test_claude_empty_question_request_is_rejected": { try $0.test_claude_empty_question_request_is_rejected() },
    ]
}
