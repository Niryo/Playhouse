import Foundation
#if canImport(Glibc)
import Glibc
#endif

// Linux ports of the cases in PlayhouseUITests/PlayhouseUITests+Cases12.swift.
extension LinuxUIFixture {
    // case-contract: test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request | When the bridge daemon dies in the middle of a turn, that turn's send fails with a connection error instead of hanging, but the provider keeps running in its own session. The next request starts a fresh daemon on demand, which reattaches the running turn so the task stays In Progress with no restart notice, stops that reattached turn, and can then run and stop a new turn.
    func test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-hold-interrupt").path
        codexFixtureExecutable = executable
        let ready = executable + ".interrupt-ready"
        let received = executable + ".interrupt-received"
        let release = URL(fileURLWithPath: executable + ".interrupt-release")
        for marker in [ready, received, release.path] { try? FileManager.default.removeItem(atPath: marker) }
        // Its own daemon, so killing it leaves the UI runner's shared one alone.
        let daemonEnvironment = ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).death-\(UUID().uuidString.prefix(8))"]
        let task = try cli([
            "task", "create", "--title", "Daemon death", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])
        let taskID = try unwrap(task["id"] as? String)

        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: daemonEnvironment)
        try openTask(named: "Daemon death")
        try sendFromComposer("Hold until the daemon dies.")
        try waitUntil(timeout: .seconds(30), "The turn should be running before the daemon dies.") { self.fileExists(ready) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The held turn keeps the task In Progress")
        let firstPID = try unwrap(try daemonProcessID(environment: daemonEnvironment), "private daemon pid")
        let server = try unwrap(agentManifest(kind: "codex", service: daemonEnvironment)?.manifest["process"] as? [String: Any], "codex server manifest")

        kill(pid_t(firstPID), SIGKILL)
        // The window starts the fresh daemon itself while it reconnects, and follows the turn.
        var secondPID = firstPID
        try waitUntil(timeout: .seconds(20), "The window should start a fresh daemon while it reconnects.") {
            secondPID = (try? self.daemonProcessID(environment: daemonEnvironment)) ?? firstPID
            return secondPID != firstPID
        }
        try assert(kill(pid_t(secondPID), 0) == 0, "The fresh daemon runs")
        try assert(agentIsAlive(server), "The provider outlives the daemon.")
        try waitUntil(timeout: .seconds(20), "The window keeps showing the reattached turn as running.") {
            try self.query("pause-response-button")?.enabled == true
        }
        try assert(try query("codex-chat-error") == nil, "The turn survives, so the window shows no error.")
        let recovered = try unwrap(try taskRecord(id: taskID))
        try assert(recovered["status"] as? String == "In Progress", "The reattached turn keeps the task In Progress")
        try assert(!(recovered["statusMessage"] as? String ?? "").contains("closed while"), "No restart notice")
        try attach("daemon-death-turn-survives")

        // Stop the reattached turn, then run and stop a new one on the fresh daemon.
        try click(waitFor("pause-response-button"))
        try waitUntil(timeout: .seconds(10), "Stop reaches the reattached turn.") { self.fileExists(received) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("continue-response-button", timeout: .seconds(15))
        try waitForStatus(taskID, "Waiting Response")
        for marker in [ready, received, release.path] { try? FileManager.default.removeItem(atPath: marker) }
        try sendFromComposer("Hold again on the fresh daemon.")
        try waitUntil(timeout: .seconds(20), "The fresh daemon should run a new turn.") { self.fileExists(ready) }
        try waitUntil(timeout: .seconds(20), "The window should follow the fresh daemon and offer Stop.") {
            try self.query("pause-response-button")?.enabled == true
        }
        try click(waitFor("pause-response-button"))
        try waitUntil(timeout: .seconds(10), "Stop reaches the new turn.") { self.fileExists(received) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("continue-response-button", timeout: .seconds(15))
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The stopped turn leaves the task Waiting Response")
    }

    // case-contract: test_agent_died_without_result_is_marked_interrupted | When a Codex app-server or a Claude Code run exits without finishing its turn while no daemon is connected, the next daemon settles the task as Waiting Response with 'The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue.', keeps the conversation up to the restart, and removes the dead agent's files.
    func test_agent_died_without_result_is_marked_interrupted() throws {
        for (provider, marker) in [("codex", ".reattach-die"), ("claude", ".reattach-exit")] {
            let executable = fixture.root.appendingPathComponent("\(provider)-fixture-reattach").path
            if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
            clearReattachMarkers(executable)
            let environment = restartServiceEnvironment()
            let title = "\(provider) agent died"
            let task = try cli([
                "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
            ])
            let taskID = try unwrap(task["id"] as? String)
            try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
            try openTask(named: title)
            try sendFromComposer("Die while Playhouse is down.")
            try waitUntil(timeout: .seconds(20), "The \(provider) turn runs") { self.fileExists(executable + ".reattach-ready") }
            let agent = try unwrap(agentManifest(kind: provider, service: environment)?.manifest["process"] as? [String: Any], "\(provider) manifest")
            terminateAppAndWait()
            try killDaemon(environment: environment)
            touch(executable + marker)
            try waitUntil(timeout: .seconds(15), "The \(provider) agent exits without a result.") { !self.agentIsAlive(agent) }
            try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
            try waitForStatus(taskID, "Waiting Response", environment: environment)
            // The relaunched window may already have started a fresh Codex server (its usage read);
            // the dead agent's own manifest is what must be gone.
            try assert(!agentManifests().contains {
                $0.kind == provider && ($0.manifest["process"] as? [String: Any])?["pid"] as? NSNumber == agent["pid"] as? NSNumber
                    && ($0.manifest["process"] as? [String: Any])?["startTime"] as? NSNumber == agent["startTime"] as? NSNumber
            }, "The dead agent's files are removed.")
            // Opening the task comes after: Codex then starts a fresh server to read its saved thread.
            try openTask(named: title)
            let settled = try cli(["task", "get", taskID], extraEnvironment: environment)
            try assert(settled["statusMessage"] as? String == Self.restartMessage, "Restart notice: \(String(describing: settled["statusMessage"]))")
            try waitUntil(timeout: .seconds(10), "The conversation up to the restart is kept.") {
                try self.transcriptMessage("Die while Playhouse is down.") != nil
            }
            if provider == "codex" {
                try waitUntil(timeout: .seconds(10), "Codex keeps the output its thread saved before the agent died.") {
                    try self.transcriptMessage("Before restart.") != nil
                }
            }
            try attach("\(provider)-agent-died-interrupted")
            terminateAppAndWait()
        }
    }

    // case-contract: test_stop_kills_reattached_agent | Stop works on a turn a fresh daemon reattached: for Codex it sends turn/interrupt over the reconnected socket and leaves the shared server running; for Claude it sends the interrupt with a request number past the old daemon's and then kills the run by its verified process identity and removes its folder. Either way the task settles in Waiting Response without a restart notice.
    func test_stop_kills_reattached_agent() throws {
        for provider in ["codex", "claude"] {
            let executable = fixture.root.appendingPathComponent("\(provider)-fixture-reattach").path
            if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
            clearReattachMarkers(executable)
            let environment = restartServiceEnvironment()
            let title = "\(provider) reattached stop"
            let task = try cli([
                "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
            ])
            let taskID = try unwrap(task["id"] as? String)
            try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
            try openTask(named: title)
            try sendFromComposer("Run until stopped.")
            try waitUntil(timeout: .seconds(20), "The \(provider) turn runs") { self.fileExists(executable + ".reattach-ready") }
            let run = try unwrap(agentManifest(kind: provider, service: environment), "\(provider) manifest")
            let agent = try unwrap(run.manifest["process"] as? [String: Any])
            try killDaemon(environment: environment)
            try waitUntil(timeout: .seconds(30), "The window offers Stop for the reattached \(provider) turn.") {
                try self.query("pause-response-button")?.enabled == true
            }
            try assert(try taskRecord(id: taskID)?["status"] as? String == "In Progress", "The reattached turn keeps the task In Progress")
            try attach("\(provider)-reattached-turn-stop-offered")
            try click(waitFor("pause-response-button"))
            try waitUntil(timeout: .seconds(15), "Stop reaches the reattached agent.") { self.fileExists(executable + ".reattach-interrupted") }
            _ = try waitFor("continue-response-button", timeout: .seconds(20))
            try waitForStatus(taskID, "Waiting Response", environment: environment)
            if provider == "codex" {
                try assert(agentIsAlive(agent), "Codex stops the turn and keeps its shared server.")
            } else {
                let requestID = try String(contentsOfFile: executable + ".reattach-interrupted", encoding: .utf8)
                try assert((Int(requestID.split(separator: "-").last ?? "") ?? 0) >= 1001, "The interrupt numbers past the old daemon's: \(requestID)")
                try waitUntil(timeout: .seconds(15), "The stopped Claude run is killed by its verified pid.") { !self.agentIsAlive(agent) }
                try waitUntil(timeout: .seconds(10), "The stopped Claude run's folder is removed") {
                    !self.fileExists(run.path.deletingLastPathComponent().path)
                }
            }
            terminateAppAndWait()
        }
    }

    // case-contract: test_claude_turn_held_elsewhere_at_restart_is_followed_later | A Claude Code turn whose reservation another process still holds when the next daemon starts (as a previous daemon that hasn't exited yet would) is left running by that daemon's startup scan: its agent and run folder stay and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. While it is held, a plain `conversation watch` ends at once, but one with --await-held-turn (as the window's send does once its daemon died) keeps waiting, so the window keeps the streamed output with no error. Once the reservation is free, the next schedule tick follows the turn, the awaiting watch streams the rest of it, and the turn ends through the normal outcome path with no restart notice, shows the output from before the restart and the rest of the turn exactly once, and removes the finished run; an awaiting watch then ends at once.
    func test_claude_turn_held_elsewhere_at_restart_is_followed_later() throws {
        try exerciseTurnHeldElsewhere(provider: "claude", title: "Claude turn held elsewhere")
    }

    // case-contract: test_codex_turn_held_elsewhere_at_restart_is_followed_later | A Codex turn whose reservation another process still holds when the next daemon starts is left to that process by the startup scan: the shared app-server keeps running the turn and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. Once the reservation is free, the next schedule tick follows the turn on the same app-server the scan already reconnected to, and the turn ends through the normal outcome path with no restart notice, showing the output from before the restart and the rest of the turn exactly once.
    func test_codex_turn_held_elsewhere_at_restart_is_followed_later() throws {
        try exerciseTurnHeldElsewhere(provider: "codex", title: "Codex turn held elsewhere")
    }

    private func exerciseTurnHeldElsewhere(provider: String, title: String) throws {
        let executable = fixture.root.appendingPathComponent("\(provider)-fixture-reattach").path
        if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment()
        let task = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])
        let taskID = try unwrap(task["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: title)
        try sendFromComposer("Keep working while another process holds the turn.")
        try waitUntil(timeout: .seconds(20), "The \(provider) turn runs") { self.fileExists(executable + ".reattach-ready") }
        try waitUntil(timeout: .seconds(15), "The window shows the output from before the restart.") {
            try self.transcriptMessage("Before restart.") != nil
        }
        let run = try unwrap(agentManifest(kind: provider, service: environment), "\(provider) manifest")
        let agent = try unwrap(run.manifest["process"] as? [String: Any])

        // Waiting before the kill, the test takes the reservation as the daemon dies, so the
        // daemon the window starts next finds the turn held by another process.
        let holder = try ConversationTurnLockWaiter(dataDirectory: dataDirectory, taskID: taskID)
        try killDaemon(environment: environment)
        try assert(holder.waitUntilHeld(timeout: 10), "The test holds the turn's reservation once the daemon is gone.")
        // This request waits for the next daemon's startup scan.
        try waitForStatus(taskID, "In Progress", environment: environment)
        try assert(agentIsAlive(agent), "The scan leaves the agent of a turn another process holds.")
        if provider == "claude" { try assert(fileExists(run.path.path), "The held turn's run folder stays.") }
        _ = try cli(["schedule", "tick"], extraEnvironment: environment)
        try assert(agentIsAlive(agent), "A tick doesn't take a turn another process still holds.")
        try waitForStatus(taskID, "In Progress", environment: environment)
        try assert(try transcriptMessage("Before restart.") != nil, "The window still shows the held turn's output.")
        try assert(try query("codex-chat-error") == nil, "The window's send waits for the held turn instead of failing.")
        try attach("\(provider)-held-elsewhere-1-in-progress-while-held")

        holder.release()
        _ = try cli(["schedule", "tick"], extraEnvironment: environment)
        try assert(NSDictionary(dictionary: agentManifest(kind: provider, service: environment)?.manifest["process"] as? [String: Any] ?? [:])
                   == NSDictionary(dictionary: agent), "The tick follows the same \(provider) agent.")
        if provider == "codex" {
            try assert(agentManifests().filter {
                $0.kind == "codex" && $0.manifest["serviceName"] as? String == environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"]
            }.count == 1, "No second app-server is started.")
        }
        touch(executable + ".reattach-release")
        if provider == "claude" {
            try waitUntil(timeout: .seconds(20), "The window streams the rest of the followed turn.") {
                try self.transcriptMessage("After restart.") != nil
            }
        }
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        let settled = try cli(["task", "get", taskID], extraEnvironment: environment)
        try assert(!(settled["statusMessage"] as? String ?? "").contains("restarting"), "A followed turn shows no restart notice.")
        try assert(try query("codex-chat-error") == nil, "A followed turn is not a failed turn.")
        let texts = try historyTexts(taskID: taskID, environment: environment)
        for text in ["Before restart.", "After restart."] {
            try assert(texts.filter { $0 == text }.count == 1, "\(text) appears exactly once: \(texts)")
        }
        // Progress folds into Worked for as the turn ends; each text shows once as an answer or there.
        try? waitUntil(timeout: .seconds(5), "The settled turn's work appears.") { try self.query("codex-activity-disclosure") != nil }
        if try query("codex-activity-disclosure") != nil { try assert(try openCodeExpandActivity(), "The settled turn's work opens.") }
        for text in ["Before restart.", "After restart."] {
            try waitUntil(timeout: .seconds(15), "The window shows \(text) exactly once.") {
                let progress = Set(try self.queryAll("codex-progress-message-*", containing: text).compactMap { element -> String? in
                    guard element.label == text || element.value == text || element.name == text else { return nil }
                    return element.id?.components(separatedBy: "-prose-").first
                })
                return try self.openCodeShownAnswers(text) + progress.count == 1
            }
        }
        try attach("\(provider)-held-elsewhere-2-followed-and-settled")
        if provider == "claude" {
            try waitUntil(timeout: .seconds(15), "The finished run stops.") { !self.agentIsAlive(agent) }
            try waitUntil(timeout: .seconds(10), "The finished run's folder is removed.") {
                !self.fileExists(run.path.deletingLastPathComponent().path)
            }
        }
    }

    // case-contract: test_untracked_agent_process_is_stopped_on_startup | On a daemon's first request for a data folder, a process whose standard streams point into the folder's Claude or Codex run directories but that no run or server manifest accounts for is stopped, while a process writing into a run or server whose spawn is still being recorded is left alone.
    func test_untracked_agent_process_is_stopped_on_startup() throws {
        let runs = dataDirectory.appendingPathComponent("provider-runs", isDirectory: true)
        let codexRuns = dataDirectory.appendingPathComponent("codex-runs", isDirectory: true)
        for folder in ["stray", "young"] {
            try FileManager.default.createDirectory(at: runs.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: codexRuns, withIntermediateDirectories: true)
        let environment = restartServiceEnvironment()
        let service = try unwrap(environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"])
        func sleeper(writingTo output: URL) throws -> Process {
            FileManager.default.createFile(atPath: output.path, contents: Data())
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["60"]
            process.standardOutput = try FileHandle(forWritingTo: output)
            try process.run()
            return process
        }
        let stray = try sleeper(writingTo: runs.appendingPathComponent("stray/agent.out"))
        let young = try sleeper(writingTo: runs.appendingPathComponent("young/agent.out"))
        let codexStray = try sleeper(writingTo: codexRuns.appendingPathComponent("stray.log"))
        let codexYoung = try sleeper(writingTo: codexRuns.appendingPathComponent("young.log"))
        defer {
            for process in [stray, young, codexStray, codexYoung] where process.isRunning { process.terminate() }
        }
        // A spawn its daemon is still recording: a manifest with no identity yet.
        let manifest: [String: Any] = [
            "version": 1, "serviceName": service, "sessionID": "young",
            "state": "spawning", "createdAt": Date().timeIntervalSinceReferenceDate, "mode": "default",
            "consumedOffset": 0, "maxRequestID": 0, "pendingRequestIDs": [String](), "answeredRequestIDs": [String](), "writeInProgress": false,
        ]
        try JSONSerialization.data(withJSONObject: manifest).write(to: runs.appendingPathComponent("young/run.json"))
        // The same for a Codex server: its log is named by the manifest's key hash.
        let codexManifest: [String: Any] = [
            "version": 1, "serviceName": service, "keyHash": "young", "keyParts": [String](), "state": "spawning",
            "createdAt": Date().timeIntervalSinceReferenceDate, "socketPath": codexRuns.appendingPathComponent("young.sock").path,
            "resolvedExecutablePath": "/usr/bin/true", "flags": [String](), "threads": [String: Any](),
        ]
        try JSONSerialization.data(withJSONObject: codexManifest).write(to: codexRuns.appendingPathComponent("young.json"))
        // The window's first requests start the daemon, which sweeps the run folders.
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        _ = try waitFor("board-title", timeout: .seconds(15))
        try waitUntil(timeout: .seconds(20), "A Claude run process no manifest accounts for is stopped.") { !stray.isRunning }
        try waitUntil(timeout: .seconds(20), "A Codex server process no manifest accounts for is stopped.") { !codexStray.isRunning }
        try assert(young.isRunning, "A Claude spawn still being recorded is left alone.")
        try assert(codexYoung.isRunning, "A Codex spawn still being recorded is left alone.")
    }

    // case-contract: test_agent_finished_while_daemon_was_down_shows_result | A Claude Code turn that writes its result while no daemon is running is finished by the next daemon from the run's log: the task leaves In Progress through the normal outcome path without a restart notice, and the result written during the downtime appears exactly once.
    func test_agent_finished_while_daemon_was_down_shows_result() throws {
        let executable = fixture.root.appendingPathComponent("claude-fixture-reattach").path
        claudeFixtureExecutable = executable
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment()
        let task = try cli([
            "task", "create", "--title", "Claude finished while down", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])
        let taskID = try unwrap(task["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Claude finished while down")
        try sendFromComposer("Finish while Playhouse is down.")
        try waitUntil(timeout: .seconds(20), "The Claude turn runs") { self.fileExists(executable + ".reattach-ready") }
        let run = try unwrap(agentManifest(kind: "claude", service: environment), "claude manifest")
        terminateAppAndWait()
        try killDaemon(environment: environment)
        touch(executable + ".reattach-release-quiet")
        let log = run.path.deletingLastPathComponent().appendingPathComponent("agent.out").path
        try waitUntil(timeout: .seconds(15), "The run writes its result while no daemon runs") {
            ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").contains("\"type\": \"result\"")
        }
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Claude finished while down")
        try waitUntil(timeout: .seconds(30), "The result written during the restart is shown.") {
            try self.transcriptMessage("After restart.") != nil
        }
        try waitForStatus(taskID, "Waiting Response", environment: environment, timeout: .seconds(40))
        try assert(!(try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("restarting"), "No restart notice")
        try assert(try historyTexts(taskID: taskID, environment: environment).filter { $0 == "After restart." }.count == 1,
                   "The result written during the downtime appears exactly once")
        try attach("claude-finished-while-down")
    }

    // case-contract: test_codex_stop_rejection_restores_active_task | If Codex rejects turn/interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Continue replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
    func test_codex_stop_rejection_restores_active_task() throws {
        try exerciseRejectedStop(provider: "codex", title: "Codex rejected stop")
    }

    // case-contract: test_claude_stop_rejection_restores_active_task | If Claude rejects its session control interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Continue replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
    func test_claude_stop_rejection_restores_active_task() throws {
        try exerciseRejectedStop(provider: "claude", title: "Claude rejected stop")
    }

    private func exerciseRejectedStop(provider: String, title: String) throws {
        let task = try cli([
            "task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", provider,
        ])
        let taskID = try unwrap(task["id"] as? String)
        let fixtureName = provider == "codex" ? "codex-fixture-hold-reject-interrupt" : "claude-fixture-hold-reject-interrupt"
        let executable = fixture.root.appendingPathComponent(fixtureName).path
        let ready = executable + ".interrupt-ready"
        let received = executable + ".interrupt-received"
        let reject = URL(fileURLWithPath: executable + ".interrupt-reject")
        let release = URL(fileURLWithPath: executable + ".interrupt-release")
        for marker in [ready, received, reject.path, release.path] { try? FileManager.default.removeItem(atPath: marker) }
        if provider == "codex" { try? FileManager.default.removeItem(atPath: executable + ".history") }
        if provider == "codex" { codexFixtureExecutable = executable } else { claudeFixtureExecutable = executable }

        try launchApp(defaultParent: fixture.parent.path)
        try openTask(named: title)
        let composer = try waitFor("message-composer", timeout: .seconds(10))
        try click(composer)
        try type("Hold until stopped.")
        try click(waitFor("send-message-button"))
        try waitUntil(timeout: .seconds(15), "\(provider) should be thinking before the rejected Stop.") { self.fileExists(ready) }
        try click(waitFor("pause-response-button"))
        _ = try waitFor("continue-response-button", timeout: .seconds(2))
        try attach("Rejected stop: Continue shows at once before \(provider) answers")
        try waitUntil(timeout: .seconds(10), "\(provider) should receive its native interrupt before rejecting it.") { self.fileExists(received) }
        try assert(try taskRecord(id: taskID)?["status"] as? String == "Waiting Response", "The optimistic pause should persist while rejection is pending.")
        try Data("reject interrupt\n".utf8).write(to: reject)
        let stopError = try waitFor("codex-chat-error", timeout: .seconds(10))
        try assert((stopError.label + " " + (stopError.value ?? "")).lowercased().contains("rejected"),
                   "The visible error should explain that the provider rejected Stop: \(stopError.label)")
        try waitUntil(timeout: .seconds(5), "A rejected stop should restore In Progress while the turn remains active.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "In Progress"
        }
        let restoredStop = try waitFor("pause-response-button", timeout: .seconds(5))
        try assert(restoredStop.enabled, "The turn that is still running can be stopped again.")
        try assert(try query("continue-response-button") == nil, "A turn that is still running has nothing to continue.")
        try attach("Rejected stop: Stop is back after \(provider) refused")
        try attach("Rejected stop: the restored Stop button", elementID: "pause-response-button")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assertTaskVisible(title, inColumn: "In Progress")
        try Data("finish active turn\n".utf8).write(to: release)
        try waitUntil(timeout: .seconds(15), "The original turn should complete normally and return the task for review.") {
            (try? self.taskRecord(id: taskID)?["status"] as? String) == "Waiting Response"
        }
        try assertTaskVisible(title, inColumn: "Waiting Response")
    }
}

extension LinuxUIFixture {
    static let cases12: [String: LinuxUICase] = [
        "test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request": { try $0.test_bridge_daemon_death_fails_the_turn_and_recovers_on_next_request() },
        "test_agent_died_without_result_is_marked_interrupted": { try $0.test_agent_died_without_result_is_marked_interrupted() },
        "test_stop_kills_reattached_agent": { try $0.test_stop_kills_reattached_agent() },
        "test_untracked_agent_process_is_stopped_on_startup": { try $0.test_untracked_agent_process_is_stopped_on_startup() },
        "test_agent_finished_while_daemon_was_down_shows_result": { try $0.test_agent_finished_while_daemon_was_down_shows_result() },
        "test_codex_stop_rejection_restores_active_task": { try $0.test_codex_stop_rejection_restores_active_task() },
        "test_claude_stop_rejection_restores_active_task": { try $0.test_claude_stop_rejection_restores_active_task() },
        "test_claude_turn_held_elsewhere_at_restart_is_followed_later": { try $0.test_claude_turn_held_elsewhere_at_restart_is_followed_later() },
        "test_codex_turn_held_elsewhere_at_restart_is_followed_later": { try $0.test_codex_turn_held_elsewhere_at_restart_is_followed_later() },
    ]
}
