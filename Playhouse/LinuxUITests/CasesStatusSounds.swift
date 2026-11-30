import Foundation

extension LinuxUIFixture {
    // case-contract: test_settings_status_sounds_toggle_mutes_task_sounds | Task status sounds are on by default and turn off and back on through the CLI/XPC settings commands, persisting across a fresh read; an unknown value is rejected as invalid_argument without changing the stored setting. With sounds off, a task that waits for a response and then settles in Review after its turn plays no sound and records the Ping and Glass it would have played as muted; once sounds are back on, the next such task plays Ping then Glass, and because the test runner sets PLAYHOUSE_MUTE_SOUNDS=1 each played sound is recorded as muted by the environment (played at volume 0). In the visible UI, the Workspace Settings Sounds toggle shows the stored setting and turning it off or on changes the setting the bridge reads.
    func test_settings_status_sounds_toggle_mutes_task_sounds() throws {
        try launchApp()
        try cli(["settings", "set-parent", URL(fileURLWithPath: workspace).deletingLastPathComponent().path])
        try click(waitFor("open-workspace-settings"))
        _ = try waitForSounds(true)
        try toggleSounds(false)
        try click(waitFor("close-workspace-settings"))

        let invalid = try cliEnvelope(["settings", "set-status-sounds", "maybe"], status: 2)
        try assert((invalid["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "Invalid sound setting was refused")
        try assert(try cli(["settings", "get"])["statusSounds"] as? Bool == false, "Invalid input did not change the sound setting")
        try exerciseStatusSounds(taskTitle: "Muted status sound", enabled: false)

        try click(waitFor("back-to-board-button"))
        try click(waitFor("open-workspace-settings"))
        _ = try waitForSounds(false)
        try attach("status-sounds-off")
        try attach("status-sounds-off-toggle", elementID: "status-sounds-toggle")
        try toggleSounds(true)
        try cli(["settings", "set-status-sounds", "off"])
        _ = try waitForSounds(false)
        try cli(["settings", "set-status-sounds", "on"])
        _ = try waitForSounds(true)
        try attach("status-sounds-on")
        try attach("status-sounds-on-toggle", elementID: "status-sounds-toggle")
        try click(waitFor("close-workspace-settings"))
        try exerciseStatusSounds(taskTitle: "Audible status sound", enabled: true)
    }

    private func waitForSounds(_ value: Bool) throws -> AccessibleElement {
        let deadline = ContinuousClock.now + .seconds(8)
        var toggle: AccessibleElement?
        var persisted: Bool?
        repeat {
            toggle = try query("status-sounds-toggle")
            persisted = try cli(["settings", "get"])["statusSounds"] as? Bool
            if let toggle, toggle.enabled, toggle.checked == value, persisted == value {
                return toggle
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        try? attach("failure-window")
        throw LinuxUITestFailure(message: "The GTK switch and persisted settings did not both become \(value): switch \(String(describing: toggle)), persisted \(String(describing: persisted))")
    }

    private func toggleSounds(_ value: Bool) throws {
        let bounds = try waitFor("status-sounds-toggle", matching: { $0.enabled }).bounds
        let x = bounds[0] + bounds[2] * (value ? 3 : 1) / 4
        let y = bounds[1] + bounds[3] / 2
        try command("/usr/bin/xdotool", ["mousemove", "--sync", String(x), String(y), "click", "1"])
        _ = try waitForSounds(value)
    }

    private func exerciseStatusSounds(taskTitle: String, enabled: Bool) throws {
        let task = try cli(["task", "create", "--title", taskTitle, "--provider", "codex", "--prompt", "Fixture task description.", "--root", workspace])
        guard let rawID = task["id"] as? String, let taskID = UUID(uuidString: rawID) else {
            throw LinuxUITestFailure(message: "The test task has no ID")
        }
        try click(waitFor("task-card-\(taskID.uuidString)"))
        try completeCodexFixtureTurn(taskID: taskID, prompt: "Complete this task.")
        try expectSounds(for: taskID, enabled: enabled)
    }

    private func expectSounds(for taskID: UUID, enabled: Bool) throws {
        let log = dataDirectory.appendingPathComponent("Diagnostics.jsonl")
        let deadline = ContinuousClock.now + .seconds(10)
        repeat {
            let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            let events = text.split(separator: "\n").compactMap { line in
                try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            }.filter { ($0["taskID"] as? String)?.uppercased() == taskID.uuidString }
            let played = events.filter { $0["event"] as? String == "task.status_sound.played" }
            let muted = events.filter { $0["event"] as? String == "task.status_sound.muted" }
            let ready = enabled ? played : muted
            if ready.count >= 2 {
                try assert(ready.compactMap { $0["sound"] as? String } == ["Ping", "Glass"], "The transition recorded Ping and Glass in order")
                try assert((enabled ? muted : played).isEmpty, "The other playback state recorded no alert")
                if enabled {
                    try assert(played.compactMap { $0["environmentMuted"] as? String } == ["true", "true"],
                               "The virtual desktop played both sounds at volume zero")
                }
                return
            }
            Thread.sleep(forTimeInterval: 0.1)
        } while ContinuousClock.now < deadline
        throw LinuxUITestFailure(message: "The expected sound events were not recorded for \(taskID)")
    }
}

extension LinuxUIFixture {
    static let casesStatusSounds: [String: LinuxUICase] = [
        "test_settings_status_sounds_toggle_mutes_task_sounds": { try $0.test_settings_status_sounds_toggle_mutes_task_sounds() },
    ]
}
