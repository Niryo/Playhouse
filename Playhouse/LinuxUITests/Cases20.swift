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
}

extension LinuxUIFixture {
    static let cases20: [String: LinuxUICase] = [
        "test_conversation_model_shown_is_the_model_sent": { try $0.test_conversation_model_shown_is_the_model_sent() },
    ]
}
