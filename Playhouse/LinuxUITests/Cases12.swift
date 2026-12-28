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
        _ = try waitFor("send-message-button", timeout: .seconds(15))
        try waitForStatus(taskID, "Waiting Response")
        try assertSendOutlastsStoppedReattachedTurn(taskID: taskID, threadKey: "codexThreadID", environment: daemonEnvironment)
        try attach("daemon-death-reattached-turn-stopped-continue")
        for marker in [ready, received, release.path] { try? FileManager.default.removeItem(atPath: marker) }
        try sendTypedFromComposer("Hold again on the fresh daemon.")
        try waitUntil(timeout: .seconds(10), "The new message is the one sent.") { try self.transcriptMessage("Hold again on the fresh daemon.") != nil }
        try waitUntil(timeout: .seconds(20), "The fresh daemon should run a new turn.") { self.fileExists(ready) }
        try waitUntil(timeout: .seconds(20), "The window should follow the fresh daemon and offer Stop.") {
            try self.query("pause-response-button")?.enabled == true
        }
        try click(waitFor("pause-response-button"))
        try waitUntil(timeout: .seconds(10), "Stop reaches the new turn.") { self.fileExists(received) }
        try Data("acknowledge interrupt\n".utf8).write(to: release)
        _ = try waitFor("send-message-button", timeout: .seconds(15))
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
            _ = try waitFor("send-message-button", timeout: .seconds(20))
            try waitForStatus(taskID, "Waiting Response", environment: environment)
            try assertSendOutlastsStoppedReattachedTurn(
                taskID: taskID, threadKey: provider == "codex" ? "codexThreadID" : "claudeSessionID", environment: environment
            )
            try attach("\(provider)-reattached-turn-stopped-continue")
            try attach("\(provider)-reattached-turn-send-button", elementID: "send-message-button")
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

    // case-contract: test_claude_turn_held_elsewhere_at_restart_is_followed_later | A Claude Code turn whose reservation another process still holds when the next daemon starts (as a previous daemon that hasn't exited yet would) is left running by that daemon's startup scan: its agent and run folder stay and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. While it is held, a plain `conversation watch` ends at once, but one with --await-held-turn (as the window's send does once its daemon died) keeps waiting, so the window keeps the streamed output with no error. Once the reservation is free, a history read leaves the task In Progress, and the next schedule tick follows the turn, the awaiting watch streams the rest of it, and the turn ends through the normal outcome path with no restart notice, shows the output from before the restart and the rest of the turn exactly once, and removes the finished run; an awaiting watch then ends at once.
    func test_claude_turn_held_elsewhere_at_restart_is_followed_later() throws {
        try exerciseTurnHeldElsewhere(provider: "claude", title: "Claude turn held elsewhere")
    }

    // case-contract: test_codex_turn_held_elsewhere_at_restart_is_followed_later | A Codex turn whose reservation another process still holds when the next daemon starts is left to that process by the startup scan: the shared app-server keeps running the turn and the task stays In Progress, and a schedule tick while the reservation is still held leaves it alone too. Once the reservation is free, a history read leaves the task In Progress, and the next schedule tick follows the turn on the same app-server the scan already reconnected to, and the turn ends through the normal outcome path with no restart notice, showing the output from before the restart and the rest of the turn exactly once.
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
        // A read between the release and the tick (this window's own, say) leaves the turn to the tick.
        _ = try cli(["conversation", "history", taskID], extraEnvironment: environment)
        try waitForStatus(taskID, "In Progress", environment: environment)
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
            var seen = ""
            do {
                try waitUntil(timeout: .seconds(15)) {
                    let progress = try self.shownProgressMessages(text)
                    let answers = try self.openCodeShownAnswers(text)
                    seen = "answers \(answers), progress \(progress.sorted())"
                    return answers + progress.count == 1
                }
            } catch {
                throw LinuxUITestFailure(message: "The window shows \(text) exactly once: \(seen)")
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

    // case-contract: test_codex_stop_rejection_restores_active_task | If Codex rejects turn/interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Send replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
    func test_codex_stop_rejection_restores_active_task() throws {
        try exerciseRejectedStop(provider: "codex", title: "Codex rejected stop")
    }

    // case-contract: test_claude_stop_rejection_restores_active_task | If Claude rejects its session control interrupt while its turn is still active, Stop reports the provider failure and the task returns to In Progress; in the window Send replaces Stop at once and gives way to Stop again when the provider refuses; releasing the fixture lets the original turn complete normally into Waiting Response.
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
        _ = try waitFor("send-message-button", timeout: .seconds(2))
        try attach("Rejected stop: Send shows at once before \(provider) answers")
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

    // case-contract: test_codex_background_wait_survives_daemon_restart | A daemon killed while a task waits for a command its Codex turn left running does not strand the task: the next daemon finds the persisted wait, reconnects to the same app-server, keeps the task In Progress with no new prompt, and resumes reconciling the provider's background terminals. A command that ends after the restart has its real exit status and output delivered once, and the agent's rerun is waited for again. A command that ended while no daemon was connected is reported to the agent as having no result Playhouse saw, never as successful, and the agent's blocked outcome settles the task in Blocked with its reason. The user's message appears once in history across both restarts.
    func test_codex_background_wait_survives_daemon_restart() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-unique-turns-background-retry-daemon").path
        try assert(FileManager.default.isExecutableFile(atPath: executable), "The background fixture should be installed.")
        codexFixtureExecutable = executable
        clearReattachMarkers(executable)
        func backgroundState() -> [String: Any] {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: executable + ".background-state")),
                  let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
            return state
        }
        func running() -> Int { (backgroundState()["running"] as? [String: Any])?.count ?? 0 }
        func count(_ key: String) -> Int { backgroundState()[key] as? Int ?? 0 }
        func releaseCommand(_ result: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: executable + ".background-release"), options: .atomic)
        }
        func fixtureTurns() throws -> [String] {
            let history = try unwrap(
                (try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: executable + ".history")))) as? [String: Any], "fixture history"
            )
            return try unwrap(history["turns"] as? [[String: Any]]).map { $0["userMessage"] as? String ?? "" }
        }
        let environment = restartServiceEnvironment(["PLAYHOUSE_E2E_CODEX_BACKGROUND_RECONCILE_SECONDS": "0.2"])
        let task = try cli([
            "task", "create", "--title", "Waits across a restart", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])
        let taskID = try unwrap(task["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Waits across a restart")
        try sendFromComposer("Run the required UI test.")
        try waitUntil(timeout: .seconds(30), "The command should be waited for before the daemon dies.") { running() == 1 && count("listCalls") >= 2 }
        let server = try unwrap(agentManifest(kind: "codex", service: environment)?.manifest["process"] as? [String: Any], "codex server")

        try killDaemon(environment: environment)
        let callsBeforeRestart = count("listCalls")
        // The window reconnects; the fresh daemon picks the wait up.
        try waitUntil(timeout: .seconds(40), "The fresh daemon should resume reconciling the running command.") {
            running() == 1 && count("listCalls") >= callsBeforeRestart + 3
        }
        try assert(NSDictionary(dictionary: agentManifest(kind: "codex", service: environment)?.manifest["process"] as? [String: Any] ?? [:])
                   == NSDictionary(dictionary: server), "The fresh daemon reconnects to the same app-server.")
        try waitForStatus(taskID, "In Progress", environment: environment)
        try assert(try fixtureTurns().count == 1, "Resuming the wait sends the model no prompt.")
        try assert(try query("codex-chat-error") == nil, "A resumed wait is not a failed turn.")
        try assertTaskVisible("Waits across a restart", inColumn: "In Progress")
        try attach("Task stays In Progress after the daemon restarts mid-wait")

        try releaseCommand(["exitCode": 1, "output": "XCTAssertEqual failed: fixture regression\n"])
        try waitUntil(timeout: .seconds(30), "The agent should rerun the command after reading the failure delivered after the restart.") {
            count("started") == 2 && running() == 1
        }
        var turns = try fixtureTurns()
        try assert(turns.count == 2, "The result is delivered in exactly one private turn: \(turns.count)")
        try assert(turns[1].contains("failed, exit code 1"), "The delivered result names the exit code.")
        try assert(turns[1].contains("XCTAssertEqual failed: fixture regression"), "The delivered result carries the output.")
        let rerunCalls = count("listCalls")
        try waitUntil(timeout: .seconds(30), "The rerun should be waited for before the second restart.") { count("listCalls") >= rerunCalls + 3 }
        try waitForStatus(taskID, "In Progress", environment: environment)
        try openTask(named: "Waits across a restart")
        try waitUntil(timeout: .seconds(15), "The result delivered after the restart must appear in the visible transcript.") {
            self.transcriptContains("failed, exit code 1")
        }
        try attach("Failure delivered after the restart and rerun in progress")

        // The rerun ends with no daemon connected: its completion event reaches nobody.
        try killDaemon(environment: environment)
        try releaseCommand(["vanish": true])
        try waitForStatus(taskID, "Blocked", environment: environment, timeout: .seconds(60))
        let settled = try cli(["task", "get", taskID], extraEnvironment: environment)
        try assert((settled["statusMessage"] as? String)?.contains("without a result") == true, "The Blocked reason names the lost result.")
        turns = try fixtureTurns()
        try assert(turns.count == 3, "The lost result is reported in exactly one more private turn: \(turns.count)")
        try assert(turns[2].contains("Playhouse did not see its result"), "The report says Playhouse saw no result.")
        try assert(!turns[2].contains("exit code 0"), "A command that ended unseen is not assumed to have passed.")
        try assert(!turns[2].contains("XCTAssertEqual failed"), "A delivered result is not delivered again.")
        try assert((backgroundState()["terminated"] as? [String]) ?? [] == [], "Nothing was terminated.")
        try assert(try historyTexts(taskID: taskID, environment: environment).filter { $0 == "Run the required UI test." }.count == 1,
                   "The user's message appears once across both restarts.")
        try waitUntil(timeout: .seconds(15), "The lost result's report must appear in the visible transcript.") {
            self.transcriptContains("Playhouse did not see its result")
        }
        try attach("Lost result reported after the second restart")
        try assertTaskVisible("Waits across a restart", inColumn: "Blocked")
        let cardMessage = try waitFor("task-status-message-\(taskID)", timeout: .seconds(10))
        try assert(accessibleLabelOrValue(of: cardMessage).contains("without a result"), "The Blocked card should show the agent's reason.")
        try attach("Blocked card after the result was lost in a restart")
    }

    // case-contract: test_codex_turn_reattaches_after_daemon_restart | A Codex turn keeps running in its shared socket app-server when the daemon is killed: the next daemon reconnects to the same server (no second server, one connection per daemon), keeps the task In Progress with no restart notice, shows the output written before the restart exactly once, saves the question the server re-sends on resume and answers the re-sent approval exactly once, accepts a steered follow-up, streams the rest of the turn to a watcher, and settles it through the normal outcome path. A turn that finished while no daemon was connected settles from the server's state, which the next daemon reads once to record the output it missed, exactly once and without an outcome command its answer echoed. A question the shared server raises on a thread no conversation owns gets no reply from the connected client, which leaves it for its owner instead of rejecting it.
    func test_codex_turn_reattaches_after_daemon_restart() throws {
        let executable = fixture.root.appendingPathComponent("codex-fixture-reattach").path
        codexFixtureExecutable = executable
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment(["PLAYHOUSE_E2E_CODEX_SERVER_IDLE_SECONDS": "3"])
        let task = try cli([
            "task", "create", "--title", "Codex reattach", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex",
        ])
        let taskID = try unwrap(task["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Codex reattach")
        try sendFromComposer("Keep working across a restart.")
        try waitUntil(timeout: .seconds(20), "The turn should be running.") { self.fileExists(executable + ".reattach-ready") }
        try waitUntil(timeout: .seconds(15), "The output before the restart shows.") { try self.transcriptMessage("Before restart.") != nil }
        let server = try unwrap(agentManifest(kind: "codex", service: environment)?.manifest["process"] as? [String: Any], "codex server")
        try attach("codex-reattach-1-running-before-restart")

        try killDaemon(environment: environment)
        try assert(agentIsAlive(server), "The app-server outlives the daemon that started it.")
        touch(executable + ".reattach-raise")
        try waitUntil(timeout: .seconds(10), "The server raises its question.") { self.fileExists(executable + ".reattach-raised") }
        // The window reconnects; the fresh daemon reattaches the turn and re-receives the question.
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(30))
        try assert(try query("codex-chat-error") == nil, "A reattached turn is not a failed turn.")
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        try assert(!(try taskRecord(id: taskID)?["statusMessage"] as? String ?? "").contains("restarting"), "No restart notice")
        try assert(NSDictionary(dictionary: agentManifest(kind: "codex", service: environment)?.manifest["process"] as? [String: Any] ?? [:])
                   == NSDictionary(dictionary: server), "The fresh daemon reconnects to the same app-server.")
        try assert(try transcriptMessage("Before restart.") != nil, "The output before the restart still shows.")
        try attach("codex-reattach-2-question-after-restart")
        try selectQuestionOption("blue")
        try click(waitFor("submit-ai-answers-button"))
        try waitUntil(timeout: .seconds(15), "The answer reaches the turn.") { try self.transcriptMessage("Answer received: blue.") != nil }
        try steerFromComposer("Also check the README.")
        try waitUntil(timeout: .seconds(15), "The follow-up steers the reattached turn.") { !self.jsonValues(executable + ".reattach-steers").isEmpty }
        // The steer also makes the server raise a question on a thread no conversation owns; the
        // connected client leaves it for its owner instead of rejecting it.
        try waitUntil(timeout: .seconds(15), "The connected client should leave an unowned question unanswered.") {
            ((try? self.diagnosticEvents()) ?? []).contains {
                $0["event"] as? String == "codex.user_input.unowned_ignored" && $0["threadID"] as? String == "thread-owned-by-no-conversation"
            }
        }
        try assert(jsonValues(executable + ".reattach-replies").compactMap { $0 as? [String: Any] }.filter { $0["id"] as? String == "question-foreign" }.isEmpty,
                   "No client should reply to a question it does not own.")
        touch(executable + ".reattach-release")
        try waitForAbsence("pause-response-button", timeout: .seconds(20))
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        try attach("codex-reattach-3-finished")
        // Each agent message is its own history entry; count within the joined text.
        let texts = try historyTexts(taskID: taskID, environment: environment)
        let joinedHistory = texts.joined(separator: "\n")
        for text in ["Before restart.", "Answer received: blue.", "After restart."] {
            try assert(joinedHistory.components(separatedBy: text).count - 1 == 1, "\(text) appears exactly once: \(texts)")
        }
        let replies = jsonValues(executable + ".reattach-replies").compactMap { $0 as? [String: Any] }
        try assert(replies.filter { ($0["id"] as? String ?? "").hasPrefix("approval-") }.count == 1, "The re-sent approval is answered once.")
        try assert(replies.filter { ($0["id"] as? String ?? "").hasPrefix("question-") }.count == 1, "The question is answered once.")
        let connections = jsonValues(executable + ".socket-log").compactMap { $0 as? [String: Any] }.filter { $0["event"] as? String == "connected" }
        try assert(connections.count >= 2, "Each daemon reconnects to the same server; the CLI case asserts exactly one per daemon.")

        // A turn that finishes while no daemon is connected settles once the window reconnects.
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        try sendTypedFromComposer("Finish while Playhouse is down.")
        try waitUntil(timeout: .seconds(20), "The second turn runs.") { self.fileExists(executable + ".reattach-ready") }
        try killDaemon(environment: environment)
        // Its answer also echoes the outcome command, which the backfill records without.
        touch(executable + ".reattach-leak-outcome")
        touch(executable + ".reattach-release")
        try waitUntil(timeout: .seconds(40), "The missed reply is backfilled.") {
            (((try? self.historyTexts(taskID: taskID, environment: environment)) ?? []).joined(separator: "\n")).components(separatedBy: "After restart.").count - 1 == 2
        }
        try waitForStatus(taskID, "Waiting Response", environment: environment, timeout: .seconds(40))
        // The output it missed is recorded exactly once, also once the turn has settled.
        let settledHistory = try historyTexts(taskID: taskID, environment: environment).joined(separator: "\n")
        try assert(settledHistory.components(separatedBy: "After restart.").count - 1 == 2, "The backfilled reply is recorded exactly once.")
        try assert(try historyTexts(taskID: taskID, environment: environment).filter { $0.contains("After restart.") } == ["After restart.", "After restart."],
                   "The backfilled answer is recorded without the outcome command it echoed.")
        try waitUntil(timeout: .seconds(15), "The window shows the backfilled reply once, after the earlier one.") {
            if try self.shownAgentTexts("After restart.") == 2 { return true }
            if try self.query("codex-activity-disclosure") != nil { _ = try self.openCodeExpandActivity(timeout: .seconds(3)) }
            return try self.shownAgentTexts("After restart.") == 2
        }
        try attach("codex-reattach-4-backfilled-while-down")
        try assert(try query("codex-chat-error") == nil, "The backfilled turn is not a failed turn.")
    }

    // case-contract: test_claude_turn_reattaches_after_daemon_restart | A Claude Code turn with file-backed stdio keeps running when the daemon is killed: the next daemon replays the handled log without repeating its writes, keeps the task In Progress, shows the output written before the restart once, restores the still unanswered question and never answers an answered request again, ignores a late reply to the old daemon's request and numbers its own requests past the old ones, delivers a steered follow-up, streams the rest of the turn to a watcher, records the turn's usage once, settles it through its outcome, and removes the finished run.
    func test_claude_turn_reattaches_after_daemon_restart() throws {
        let executable = fixture.root.appendingPathComponent("claude-fixture-reattach").path
        claudeFixtureExecutable = executable
        clearReattachMarkers(executable)
        let environment = restartServiceEnvironment()
        let task = try cli([
            "task", "create", "--title", "Claude reattach", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "claude",
        ])
        let taskID = try unwrap(task["id"] as? String)
        try launchApp(defaultParent: fixture.parent.path, environmentOverrides: environment)
        try openTask(named: "Claude reattach")
        try sendFromComposer("Keep working across a restart.")
        try waitUntil(timeout: .seconds(20), "The Claude turn runs.") { self.fileExists(executable + ".reattach-ready") }
        touch(executable + ".reattach-ask")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        let run = try unwrap(agentManifest(kind: "claude", service: environment), "claude run")
        let agent = try unwrap(run.manifest["process"] as? [String: Any])
        try attach("claude-reattach-1-question-before-restart")

        try killDaemon(environment: environment)
        try assert(agentIsAlive(agent), "Claude Code outlives the daemon that started it.")
        touch(executable + ".reattach-late-reply")
        // The window reconnects; the fresh daemon replays the run and restores the question once.
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        try assert(try query("codex-chat-error") == nil, "A reattached turn is not a failed turn.")
        let reconnected = try cli(["task", "get", taskID], extraEnvironment: environment)
        try assert(!(reconnected["statusMessage"] as? String ?? "").contains("restarting"), "No restart notice after reconnecting.")
        _ = try waitFor("conversation-user-input-request", timeout: .seconds(15))
        try assert(agentIsAlive(agent), "The reattached agent keeps running.")
        try attach("claude-reattach-2-question-after-restart")
        try selectQuestionOption("blue")
        try click(waitFor("submit-ai-answers-button"))
        try steerFromComposer("Also check the README.")
        try waitUntil(timeout: .seconds(15), "The follow-up reaches the running process.") { !self.jsonValues(executable + ".reattach-steers").isEmpty }
        touch(executable + ".reattach-release")
        try waitUntil(timeout: .seconds(20), "The window streams the rest of the reattached turn.") { try self.transcriptMessage("After restart.") != nil }
        try waitForStatus(taskID, "Waiting Response", environment: environment)
        try attach("claude-reattach-3-finished")
        let finalStatus = try cli(["task", "get", taskID], extraEnvironment: environment)
        try assert(!(finalStatus["statusMessage"] as? String ?? "").contains("restarting"), "A reattached turn shows no restart notice.")
        let usage = try cli(["task", "token-usage", taskID], extraEnvironment: environment)
        let claudeTurns = (usage["turns"] as? [[String: Any]] ?? []).filter { $0["provider"] as? String == "claude" }
        try assert(claudeTurns.count == 1, "The reattached turn records its usage once: \(claudeTurns.count)")
        let texts = try historyTexts(taskID: taskID, environment: environment)
        for text in ["Before restart.", "Answer received: blue.", "After restart."] {
            try assert(texts.filter { $0 == text }.count == 1, "\(text) appears exactly once: \(texts)")
        }
        let replies = jsonValues(executable + ".reattach-replies").compactMap { ($0 as? [String: Any])?["id"] as? String }
        try assert(replies.filter { $0 == "reattach-approval-1" }.count == 1, "An answered request isn't answered again.")
        try assert(replies.filter { $0 == "reattach-question-1" }.count == 1, "The question is answered once.")
        let requestNumbers = jsonValues(executable + ".reattach-stdin").compactMap { $0 as? String }
            .compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
            .filter { $0["type"] as? String == "control_request" }
            .compactMap { ($0["request_id"] as? String)?.split(separator: "-").last.flatMap { Int($0) } }
        // The window's own sessions (title, suggestions) also log requests 1 and 2; the strict
        // numbering past the old daemon's is asserted by the CLI case and the stop case.
        try assert(requestNumbers.allSatisfy { $0 <= 2 || $0 >= 1001 }, "A reattached run never reuses the old daemon's numbers: \(requestNumbers)")
        try waitUntil(timeout: .seconds(15), "The finished run stops.") { !self.agentIsAlive(agent) }
        try waitUntil(timeout: .seconds(10), "The finished run's folder is removed.") { !self.fileExists(run.path.deletingLastPathComponent().path) }
    }

    // case-contract: test_standalone_chat_turn_filed_after_daemon_restart | A standalone chat turn that is still running when its daemon dies is followed by the next daemon, and when it ends with close-turn --continues false that daemon files the turn's question and answers on the new titled page the close-turn opened, exactly once, leaving the earlier page as it was and no page decision pending. The page's first session is seeded with that turn, so the next question reaches the provider with the turn's question and answer. Filing reads Playhouse's own close-turn record and turn transcript, shared by Claude and Codex once a reattached turn ends, so one representative provider (Claude) covers this case.
    func test_standalone_chat_turn_filed_after_daemon_restart() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat()
        _ = try sendFiledRestartChatTurn(executable, "Name a moon of Mars.", environment: environment)
        let earlierID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "earlier page")
        let earlierTexts = ["Name a moon of Mars.", "Before restart.", "After restart."]
        try assert(restartChatPageTexts(earlierID, environment: environment) == earlierTexts, "The daemon that sent the first turn files it.")

        let question = "Could the Android build be split into parallel steps?"
        try startRestartChatTurn(executable, question)
        try killDaemon(environment: environment)
        try attach("standalone-chat-restart-1-turn-in-flight")
        // The window reconnects to the next daemon, which follows the turn: its agent opens a
        // new page with close-turn and finishes the answer.
        try closeHeldChatTurn(executable, newTitle: "Parallel Android build")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(30), "The reattached turn shows under the page its close-turn opened.") {
            self.chatPageSeparatorIsVisible("Parallel Android build")
        }
        try waitUntil(timeout: .seconds(20), "The window shows the reattached turn's answer under its new page.") {
            self.chatTranscriptShows("After restart.", belowPage: "Parallel Android build")
        }
        var pageID = ""
        var pageTexts: [String] = []
        try waitUntil(timeout: .seconds(20), "The reattached turn is filed once on the page its close-turn opened: \(pageTexts)") {
            guard let status = self.restartChatStatus(environment), status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any], page["title"] as? String == "Parallel Android build",
                  let id = page["id"] as? String else { return false }
            pageID = id
            pageTexts = self.restartChatPageTexts(id, environment: environment)
            return pageTexts == [question, "Before restart.", "After restart."]
        }
        try assert(restartChatPageTexts(earlierID, environment: environment) == earlierTexts, "The earlier page keeps only its own turn.")
        let filed = try diagnosticEvents().filter { $0["event"] as? String == "chat.page.reattached_turn.filed" && $0["taskID"] as? String == chatID }
        try assert(filed.map { [$0["pageID"] as? String ?? "", $0["signal"] as? String ?? ""] } == [[pageID, "close-turn"]],
                   "The reattached filing is recorded in diagnostics.")
        try attach("standalone-chat-restart-2-turn-filed-on-new-page")

        // The new page's first session is seeded with the turn that opened it.
        let seeded = try sendFiledRestartChatTurn(executable, "Which step would be slowest?", environment: environment)
        try assert(seeded.contains(question), "The new page's session carries the reattached turn's question.")
        try assert(seeded.contains("After restart."), "The new page's session carries the reattached turn's answer.")
        try assert(!seeded.contains("Name a moon of Mars."), "An earlier page never reaches the new page's session.")
        try assert(Array(restartChatPageTexts(pageID, environment: environment).prefix(3)) == [question, "Before restart.", "After restart."],
                   "A later turn never files the reattached turn again.")
        try waitUntil(timeout: .seconds(10), "The next question shows.") { try self.transcriptMessage("Which step would be slowest?") != nil }
        try attach("standalone-chat-restart-3-next-turn-seeded")
    }

    // case-contract: test_standalone_chat_orphaned_turn_recovered_on_startup | A standalone chat turn that ran close-turn --continues false and then lost both its daemon and its agent before it was filed is filed, question included, by the next daemon on the page that close-turn opened, found from Playhouse's durable close-turn record. An answered turn that an earlier build left unfiled after its close-turn opened a new page, with no close-turn record, is filed by the next daemon as it starts onto the page opened while that turn ran. Both recoveries are recorded in diagnostics, a further daemon restart files nothing again, and the next question's fresh page session is seeded with the recovered turn. Recovery reads only Playhouse's own transcript, close-turn record and page store, so provider selection cannot change it; one representative provider (Claude) covers this case.
    func test_standalone_chat_orphaned_turn_recovered_on_startup() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat()
        _ = try sendFiledRestartChatTurn(executable, "Name a moon of Mars.", environment: environment)
        let earlierID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "earlier page")
        let earlierTexts = ["Name a moon of Mars.", "Before restart.", "After restart."]
        func recoveries(_ reason: String) -> [[String]] {
            ((try? diagnosticEvents()) ?? []).filter {
                $0["event"] as? String == "chat.page.turn_recovered" && $0["taskID"] as? String == chatID && $0["reason"] as? String == reason
            }.map { [$0["pageID"] as? String ?? "", $0["source"] as? String ?? ""] }
        }
        func pageID(titled title: String) throws -> String {
            let pages = (try cli(["chat", "page", "list"], extraEnvironment: environment)["pages"] as? [[String: Any]]) ?? []
            return try unwrap(pages.first { $0["title"] as? String == title }?["id"] as? String, "page \(title)")
        }
        func openChat() throws {
            try launchApp(defaultParent: nil, environmentOverrides: environment)
            try openStandaloneChatSidebar()
        }

        // The turn opens a new page with close-turn; then the window closes, its daemon dies,
        // and its agent too.
        let question = "Could the iOS build run its tests in parallel?"
        try startRestartChatTurn(executable, question)
        try closeHeldChatTurn(executable, newTitle: "Parallel iOS tests")
        let agent = try unwrap(agentManifest(kind: "claude", service: environment)?.manifest["process"] as? [String: Any], "claude agent")
        try attach("standalone-chat-orphan-1-turn-in-flight")
        terminateAppAndWait()
        try killDaemon(environment: environment)
        touch(executable + ".reattach-exit")
        try waitUntil(timeout: .seconds(15), "The chat turn's agent exits without a result.") { !self.agentIsAlive(agent) }
        try openChat()
        try waitUntil(timeout: .seconds(20), "The next daemon files the lost turn on the page its close-turn opened.") {
            self.chatPageSeparatorIsVisible("Parallel iOS tests")
        }
        let lostPageID = try pageID(titled: "Parallel iOS tests")
        try waitUntil(timeout: .seconds(10), "The lost turn's question is filed.") { self.restartChatPageTexts(lostPageID, environment: environment) == [question] }
        try waitUntil(timeout: .seconds(10), "The lost turn's filing is recorded.") { !recoveries("reattach-lost").isEmpty }
        try assert(recoveries("reattach-lost") == [[lostPageID, "close-turn"]], "The lost turn is filed from its close-turn: \(recoveries("reattach-lost"))")
        try attach("standalone-chat-orphan-2-lost-turn-filed")

        // An answered turn an earlier build left unfiled, as in the incident: its close-turn
        // opened a page, but no page holds the turn and no close-turn record names it.
        let legacyQuestion = "Could the Android build be split into parallel steps?"
        try startRestartChatTurn(executable, legacyQuestion)
        try closeHeldChatTurn(executable, newTitle: "Parallel Android build")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(30), "The legacy turn finishes.") { self.agentManifest(kind: "claude", service: environment) == nil }
        let legacyPageID = try pageID(titled: "Parallel Android build")
        let legacyTexts = [legacyQuestion, "Before restart.", "After restart."]
        try waitUntil(timeout: .seconds(10), "The legacy turn is filed.") { self.restartChatPageTexts(legacyPageID, environment: environment) == legacyTexts }
        terminateAppAndWait()
        try killDaemon(environment: environment)
        try unfileChatPageForLegacyState(legacyPageID)
        try openChat()
        try waitUntil(timeout: .seconds(20), "The starting daemon files the unfiled turn on the page opened while it ran.") {
            self.chatPageSeparatorIsVisible("Parallel Android build")
        }
        try assert(restartChatPageTexts(legacyPageID, environment: environment) == legacyTexts, "The unfiled turn is filed again.")
        try waitUntil(timeout: .seconds(10), "The startup recovery is recorded.") { !recoveries("startup").isEmpty }
        try assert(recoveries("startup") == [[legacyPageID, "page-opened-in-turn"]], "The startup recovery: \(recoveries("startup"))")
        try assert(restartChatPageTexts(earlierID, environment: environment) == earlierTexts, "The earlier page keeps only its own turn.")
        try assert(restartChatPageTexts(lostPageID, environment: environment) == [question], "The lost page keeps its question.")
        try attach("standalone-chat-orphan-3-recovered-on-startup")

        // Another restart recovers nothing more.
        terminateAppAndWait()
        try killDaemon(environment: environment)
        try openChat()
        try assert(restartChatPageTexts(legacyPageID, environment: environment) == legacyTexts, "A later daemon never files the recovered turn twice.")
        Thread.sleep(forTimeInterval: 1)
        try assert(recoveries("startup").count + recoveries("reattach-lost").count == 2, "Recovery is idempotent across restarts.")

        let seeded = try sendFiledRestartChatTurn(executable, "Which step would be slowest?", environment: environment)
        try assert(seeded.contains(legacyQuestion) && seeded.contains("After restart."), "The recovered turn seeds its page's first session.")
        try assert(!seeded.contains(question), "Another page's turn never reaches this page's session.")
        try assert(Array(restartChatPageTexts(legacyPageID, environment: environment).prefix(3)) == legacyTexts, "The recovered turn stays filed once.")
        try attach("standalone-chat-orphan-4-next-turn-seeded")
    }

    // case-contract: test_standalone_chat_codex_turns_survive_daemon_restart | A Codex standalone chat turn survives daemon restarts, each of its agent messages stored on its own as the turn streamed it. A turn still running in its shared app-server when its daemon dies is followed by the next daemon, and when it ends with close-turn --continues false that daemon files its question and answers once on the new titled page, found from the turn's durable in-flight record and close-turn record, with no page decision left pending. A turn whose daemon and app-server both die after its close-turn opened a new page is filed on that page, with what its stored transcript holds, by the next daemon as it starts, before the next send seeds; that send's fresh page session carries the recovered turn, and the recovery is recorded in diagnostics.
    func test_standalone_chat_codex_turns_survive_daemon_restart() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat(provider: "codex")
        _ = try sendFiledRestartChatTurn(executable, "Name a moon of Mars.", environment: environment)
        let earlierID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "earlier page")
        // Each agent message is stored on its own, as the turn streamed it.
        let answer = ["Before restart.", "After restart."]
        let earlierTexts = ["Name a moon of Mars."] + answer
        try assert(restartChatPageTexts(earlierID, environment: environment) == earlierTexts, "The daemon that sent the first turn files it.")

        // The window reconnects to the next daemon, which follows the running turn; its agent
        // opens a new page with close-turn and finishes.
        let question = "Could the Android build be split into parallel steps?"
        try startRestartChatTurn(executable, question)
        try killDaemon(environment: environment)
        try attach("standalone-chat-codex-restart-1-turn-in-flight")
        try closeHeldChatTurn(executable, newTitle: "Parallel Android build")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(40), "The reattached Codex turn shows under the page its close-turn opened.") {
            self.chatPageSeparatorIsVisible("Parallel Android build")
        }
        try waitUntil(timeout: .seconds(20), "The window shows the reattached turn's answer under its new page.") {
            self.chatTranscriptShows("After restart.", belowPage: "Parallel Android build")
        }
        var pageID = ""
        try waitUntil(timeout: .seconds(20), "The daemon that followed the Codex turn files it once on the page its close-turn opened.") {
            guard let status = self.restartChatStatus(environment), status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any], page["title"] as? String == "Parallel Android build",
                  let id = page["id"] as? String else { return false }
            pageID = id
            return self.restartChatPageTexts(id, environment: environment) == [question] + answer
        }
        try assert(restartChatPageTexts(earlierID, environment: environment) == earlierTexts, "The earlier page keeps only its own turn.")
        let filed = try diagnosticEvents().filter { $0["event"] as? String == "chat.page.reattached_turn.filed" && $0["taskID"] as? String == chatID }
        try assert(filed.map { [$0["pageID"] as? String ?? "", $0["signal"] as? String ?? ""] } == [[pageID, "close-turn"]],
                   "The reattached filing is recorded in diagnostics.")
        try attach("standalone-chat-codex-restart-2-turn-filed-on-new-page")

        // A turn opens a new page with close-turn; then the window closes, its daemon dies, and
        // its app-server too.
        let lostQuestion = "Could the iOS build run its tests in parallel?"
        try startRestartChatTurn(executable, lostQuestion)
        try closeHeldChatTurn(executable, newTitle: "Parallel iOS tests")
        let server = try unwrap(agentManifest(kind: "codex", service: environment)?.manifest["process"] as? [String: Any], "codex server")
        terminateAppAndWait()
        try killDaemon(environment: environment)
        touch(executable + ".reattach-die")
        try waitUntil(timeout: .seconds(15), "The Codex app-server exits with the turn unfinished.") { !self.agentIsAlive(server) }
        try launchApp(defaultParent: nil, environmentOverrides: environment)
        try openStandaloneChatSidebar()
        let pages = (try cli(["chat", "page", "list"], extraEnvironment: environment)["pages"] as? [[String: Any]]) ?? []
        let lostPageID = try unwrap(pages.first { $0["title"] as? String == "Parallel iOS tests" }?["id"] as? String, "lost page")

        // The next daemon files the lost turn from its stored transcript as it starts, before the
        // next send seeds its page's session.
        let seeded = try sendFiledRestartChatTurn(executable, "Which suite is slowest?", environment: environment)
        try assert(Array(restartChatPageTexts(lostPageID, environment: environment).prefix(2)) == [lostQuestion, "Before restart."],
                   "The lost Codex turn is filed on the page its close-turn opened.")
        try assert(seeded.contains(lostQuestion) && seeded.contains("Before restart."), "The recovered turn seeds its page's first session.")
        try assert(!seeded.contains(question), "Another page's turn never reaches this page's session.")
        try waitUntil(timeout: .seconds(20), "The recovered turn shows under the page its close-turn opened.") {
            self.chatPageSeparatorIsVisible("Parallel iOS tests")
        }
        try waitUntil(timeout: .seconds(20), "The recovered question shows under its page.") {
            self.chatTranscriptShows(lostQuestion, belowPage: "Parallel iOS tests")
        }
        let recovered = try diagnosticEvents().filter { $0["event"] as? String == "chat.page.turn_recovered" && $0["taskID"] as? String == chatID }
        try assert(recovered.map { [$0["pageID"] as? String ?? "", $0["source"] as? String ?? "", $0["reason"] as? String ?? ""] }
                   == [[lostPageID, "close-turn", "startup"]], "The daemon's startup recovery is recorded once.")
        try attach("standalone-chat-codex-restart-3-lost-turn-recovered")
    }

    // case-contract: test_standalone_chat_reattached_turn_without_close_turn_uses_fallback | A standalone chat turn that is still running when its daemon dies and then ends without close-turn is filed by the daemon that followed it on the active page, marked as a missed page signal, and handed to the background page classifier, which moves it to the new page it titles; the earlier page keeps only its own turn and nothing stays pending. When the daemon instead dies during the close-turn nudge that follows a turn without close-turn, the daemon that follows the nudge files the user's turn, never the nudge, hands it to the classifier the same way, and the chat keeps accepting sends. The missed-signal and classifier path is shared by Claude and Codex once a reattached turn ends, so one representative provider (Claude) covers this case.
    func test_standalone_chat_reattached_turn_without_close_turn_uses_fallback() throws {
        let (executable, environment, chatID) = try launchRestartFixtureChat()
        _ = try sendFiledRestartChatTurn(executable, "Name a moon of Mars.", environment: environment)
        let earlierID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "earlier page")

        let question = "How do I rotate a signing key?"
        try startRestartChatTurn(executable, question)
        try killDaemon(environment: environment)
        try attach("standalone-chat-restart-fallback-1-turn-in-flight")
        touch(executable + ".reattach-release-quiet")
        var pageTexts: [String] = []
        try waitUntil(timeout: .seconds(40), "The background classifier moves the reattached turn to its new page: \(pageTexts)") {
            guard let status = self.restartChatStatus(environment), status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any], page["title"] as? String == "Restart fallback",
                  let id = page["id"] as? String else { return false }
            pageTexts = self.restartChatPageTexts(id, environment: environment)
            return pageTexts == [question, "Before restart.", "After restart."]
        }
        try waitUntil(timeout: .seconds(20), "The transcript shows the classifier's page above the reattached turn.") {
            self.chatPageSeparatorIsVisible("Restart fallback")
        }
        try waitUntil(timeout: .seconds(20), "The window shows the reattached turn's answer under the classifier's page.") {
            self.chatTranscriptShows("After restart.", belowPage: "Restart fallback")
        }
        try assert(restartChatPageTexts(earlierID, environment: environment) == ["Name a moon of Mars.", "Before restart.", "After restart."],
                   "The earlier page keeps only its own turn.")
        let events = try diagnosticEvents()
        let filed = events.filter { $0["event"] as? String == "chat.page.reattached_turn.filed" && $0["taskID"] as? String == chatID }
        try assert(filed.compactMap { $0["signal"] as? String } == ["missed"], "No close-turn ran, so the filing marks a missed signal.")
        try assert(events.contains { $0["event"] as? String == "chat.page.fallback.scheduled" && $0["taskID"] as? String == chatID },
                   "The missed signal schedules the background classifier.")
        try attach("standalone-chat-restart-fallback-2-classified")

        // The next turn skips close-turn in a live daemon, which then dies during the nudge.
        let firstFallbackID = try unwrap((restartChatStatus(environment)?["activePage"] as? [String: Any])?["id"] as? String, "fallback page")
        let nudgedQuestion = "Which key size should I use?"
        touch(executable + ".reattach-hold-nudge")
        try startRestartChatTurn(executable, nudgedQuestion)
        try? FileManager.default.removeItem(atPath: executable + ".reattach-ready")
        touch(executable + ".reattach-release-quiet")
        try waitUntil(timeout: .seconds(20), "The turn without close-turn gets its nudge, which holds.") {
            ((try? String(contentsOfFile: executable + ".reattach-ready", encoding: .utf8)) ?? "").lowercased().contains("outcome nudge")
        }
        try killDaemon(environment: environment)
        try attach("standalone-chat-restart-fallback-3-nudge-in-flight")
        touch(executable + ".reattach-release-quiet")
        var nudgedPageID = ""
        var nudgedTexts: [String] = []
        try waitUntil(timeout: .seconds(40), "The user's turn behind the followed nudge is filed and classified, never the nudge: \(nudgedTexts)") {
            guard let status = self.restartChatStatus(environment), status["missedPreviousPageSignal"] as? Bool == false,
                  let page = status["activePage"] as? [String: Any], page["title"] as? String == "Restart fallback",
                  let id = page["id"] as? String, id != firstFallbackID else { return false }
            nudgedPageID = id
            nudgedTexts = self.restartChatPageTexts(id, environment: environment)
            return nudgedTexts == [nudgedQuestion, "Before restart.", "After restart."]
        }
        try waitUntil(timeout: .seconds(20), "The window shows the classifier's second page as its own separator.") {
            self.chatPageSeparators("Restart fallback").count == 2
        }
        try waitUntil(timeout: .seconds(20), "The user's turn shows under the new page, below its separator.") {
            self.chatTranscriptShows(nudgedQuestion, belowPage: "Restart fallback")
        }
        let signals = try diagnosticEvents().filter { $0["event"] as? String == "chat.page.reattached_turn.filed" && $0["taskID"] as? String == chatID }
            .compactMap { $0["signal"] as? String }
        try assert(signals == ["missed", "missed"], "Both reattached filings mark a missed signal: \(signals)")
        _ = try sendFiledRestartChatTurn(executable, "Thanks, that settles it.", environment: environment)
        try assert(Array(restartChatPageTexts(nudgedPageID, environment: environment).suffix(3)) == ["Thanks, that settles it.", "Before restart.", "After restart."],
                   "The chat keeps accepting sends.")
        try attach("standalone-chat-restart-fallback-4-chat-keeps-sending")
    }

    // case-contract: test_conversation_provider_selection_persists_and_validates | New tasks use the default provider from settings, which starts as Codex and rejects unknown providers, and task create can choose a provider explicitly and saves a --prompt description without starting the task, rejecting a blank or missing prompt; the UI shows that task in Backlog with the description unsent in its composer. A task without a conversation switches providers immediately; provider choice persists across fresh CLI/XPC reads and an app relaunch. Each provider's selected model becomes the default for conversations without an override; conversation-specific selections persist across provider switches and fresh CLI/XPC reads without reusing the other provider's model. Unknown providers and Done-task switches are rejected, and history has no provider boundary. A Claude task names Claude in the empty conversation and offers Goal mode, while an OpenCode task hides Goal mode and rejects Goal changes through CLI/XPC. Switching a task's provider also updates the sticky default provider for new tasks and chats.
    func test_conversation_provider_selection_persists_and_validates() throws {
        codexFixtureExecutable = try makeCodexFixture(emptyQuestions: false).path
        _ = try installClaudeFixtureExecutable(named: "claude-fixture-provider-selection")
        // Installed so the window shows the OpenCode task as OpenCode's rather than falling back.
        _ = try installOpenCodeFixture(named: "opencode-fixture-provider-selection")
        try launchApp(defaultParent: fixture.parent.path)
        let settings = try cli(["settings", "get"])
        try assert(settings["defaultProvider"] as? String == "codex", "Existing installs keep Codex as the default provider.")
        let unknownDefault = try runCLI(["settings", "set-default-provider", "gemini"], expectedStatus: 2)
        try assert((unknownDefault["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "An unknown default provider is rejected.")
        _ = try runCLI(["task", "create", "--title", "Unknown provider UI", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "gemini"], expectedStatus: 2)

        try createTaskFixture(title: "Provider choice UI", roots: [fixture.primary.path])
        let taskID = try taskID(named: "Provider choice UI")
        try assert(try taskRecord(id: taskID)?["conversationProvider"] as? String == "codex", "A new task uses Codex.")
        try openTask(named: "Provider choice UI")
        func providerMenuLabel() -> String { accessibleLabelOrValue(of: (try? query("conversation-provider-menu")) ?? nil) }
        func choose(_ provider: String) throws {
            try click(waitFor("conversation-provider-menu", timeout: .seconds(10)) { $0.enabled })
            try click(waitFor("conversation-provider-\(provider)", timeout: .seconds(5)))
            try moveMouseAway()
        }
        _ = try waitFor("conversation-provider-menu", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The composer should offer a Codex provider picker.") {
            let menu = try self.query("conversation-provider-menu")
            return providerMenuLabel().contains("Codex") && menu?.enabled == true
        }
        _ = try waitFor("model-prompt", containing: "Send a message to Codex · Luna.", timeout: .seconds(10))
        _ = try runCLI(["conversation", "model", taskID, "set", "codex-choice"])

        try choose("claude")
        try waitUntil(timeout: .seconds(10), "A task without a conversation switches immediately.") { providerMenuLabel().contains("Claude") }
        try waitUntil(timeout: .seconds(10), "The switch is saved.") { (try self.taskRecord(id: taskID)?["conversationProvider"] as? String) == "claude" }
        try waitUntil(timeout: .seconds(10), "Switching a task's provider updates the sticky default for new tasks and chats.") {
            (try self.cli(["settings", "get"])["defaultProvider"] as? String) == "claude"
        }
        try createTaskFixture(title: "Provider follows switch UI", roots: [fixture.primary.path])
        let providerFollowsSwitchTaskID = try self.taskID(named: "Provider follows switch UI")
        try assert(try taskRecord(id: providerFollowsSwitchTaskID)?["conversationProvider"] as? String == "claude",
                   "A new task defaults to the provider last chosen in any conversation, not Codex.")
        // With none of its own Claude runs its default Sonnet: the built-in alias, or the listed release once the window has read Claude's list.
        let claudeModelID = try cli(["conversation", "model", taskID])["modelID"] as? String
        try assert(["sonnet", "claude-sonnet-5-5"].contains(claudeModelID ?? ""), "Claude must not inherit the Codex model selection: \(claudeModelID ?? "nil")")
        _ = try runCLI(["conversation", "model", taskID, "set", "claude-choice"])
        try waitUntil(timeout: .seconds(10), "The empty conversation names Claude.") {
            self.accessibleLabelOrValue(of: try self.query("model-prompt")).contains("Send a message to Claude")
        }
        try assert(try query("provider-boundary-claude") == nil, "Switching before any conversation records no boundary.")
        try choose("codex")
        try waitUntil(timeout: .seconds(10), "The menu shows Codex again.") { providerMenuLabel().contains("Codex") }
        try waitUntil(timeout: .seconds(10), "Switching back to Codex should restore its visible model selection.") {
            self.accessibleLabelOrValue(of: try self.query("model-picker-menu")).contains("codex-choice")
        }
        try assert(try cli(["conversation", "model", taskID])["modelID"] as? String == "codex-choice", "Codex keeps its model.")
        try choose("claude")
        try waitUntil(timeout: .seconds(10), "The menu shows Claude again.") { providerMenuLabel().contains("Claude") }
        try waitUntil(timeout: .seconds(10), "Switching back to Claude should restore its visible model selection.") {
            self.accessibleLabelOrValue(of: try self.query("model-picker-menu")).contains("claude-choice")
        }
        try assert(try cli(["conversation", "model", taskID])["modelID"] as? String == "claude-choice", "Claude keeps its model.")
        let history = try cli(["conversation", "history", taskID])
        try assert((history["providerBoundaries"] as? [Any])?.count == 0, "History has no provider boundary.")

        _ = try waitFor("conversation-plan-button", timeout: .seconds(5))
        _ = try waitFor("conversation-goal-button", timeout: .seconds(5))
        let openCode = try cli(["task", "create", "--title", "OpenCode goal UI", "--prompt", "Fixture task description.", "--provider", "opencode"])
        let openCodeID = try unwrap(openCode["id"] as? String)
        try assert(try cli(["conversation", "provider", openCodeID])["supportsGoals"] as? Bool == false, "OpenCode supports no goals.")
        let goal = try runCLI(["conversation", "goal", openCodeID, "set", "--text", "Ship it"], expectedStatus: 1)
        try assert((goal["error"] as? [String: Any])?["code"] as? String == "invalid_transition", "An OpenCode goal is rejected.")
        try assert(((goal["error"] as? [String: Any])?["message"] as? String ?? "").contains("Goals are available only in Codex and Claude conversations"),
                   "The rejection names the providers with goals.")
        try click(waitFor("back-to-board-button"))
        try openTask(named: "OpenCode goal UI")
        _ = try waitFor("message-composer", timeout: .seconds(10))
        try waitUntil(timeout: .seconds(10), "The window shows the task's OpenCode provider.") { providerMenuLabel().contains("OpenCode") }
        try assert(try query("conversation-goal-button") == nil, "OpenCode tasks hide the Goal button.")

        try click(waitFor("back-to-board-button"))
        try relaunchApp()
        try openTask(named: "Provider choice UI")
        try waitUntil(timeout: .seconds(10), "The provider choice persists across an app relaunch.") { providerMenuLabel().contains("Claude") }
        _ = try waitFor("model-prompt", containing: "Send a message to Claude.", timeout: .seconds(10))
        try click(waitFor("back-to-board-button"))

        _ = try runCLI(["settings", "set-default-provider", "claude"])
        let explicit = try cli(["task", "create", "--title", "Explicit Codex UI", "--prompt", "Fixture task description.", "--root", fixture.primary.path, "--provider", "codex"])
        try assert(explicit["conversationProvider"] as? String == "codex", "task create can choose a provider explicitly.")
        let prompted = try cli(["task", "create", "--title", "Prompted UI", "--root", fixture.primary.path, "--prompt", "Full description of the work"])
        try assert(prompted["savedPrompt"] as? String == "Full description of the work", "task create --prompt saves the description.")
        try assert(prompted["status"] as? String == "Backlog", "A prompt on create must not start the task.")
        try assert(prompted["pendingSubmittedPrompt"] == nil, "A prompt on create must not be submitted.")
        try assertTaskVisible("Prompted UI", inColumn: "Backlog")
        try openTask(named: "Prompted UI")
        try waitUntil(timeout: .seconds(10), "The created task's composer should hold its saved description.") {
            (try self.query("message-composer"))?.text == "Full description of the work"
        }
        _ = try waitFor("empty-conversation", timeout: .seconds(10))
        try attach("Task created with a prompt shows its description unsent in the composer")
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title", timeout: .seconds(5))
        try assert(try taskRecord(id: try unwrap(prompted["id"] as? String))?["status"] as? String == "Backlog", "Opening the task must not start it.")
        let blankPrompt = try runCLI(["task", "create", "--title", "Blank prompt UI", "--root", fixture.primary.path, "--prompt", "   "], expectedStatus: 2)
        try assert((blankPrompt["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "A blank --prompt is rejected.")
        let missingPrompt = try runCLI(["task", "create", "--title", "Missing prompt UI", "--root", fixture.primary.path], expectedStatus: 2)
        try assert((missingPrompt["error"] as? [String: Any])?["code"] as? String == "invalid_argument", "A missing --prompt is rejected.")
        try openNewTaskConversation()
        try waitUntil(timeout: .seconds(10), "New tasks use the default provider from settings.") { providerMenuLabel().contains("Claude") }
        try closeConversationRepositoryPicker()
        try click(waitFor("back-to-board-button"))

        try createTaskFixture(title: "Provider done UI", roots: [fixture.secondary.path])
        let doneTaskID = try self.taskID(named: "Provider done UI")
        _ = try runCLI(["conversation", "provider", doneTaskID, "set", "codex"])
        try openTask(named: "Provider done UI")
        try completeCurrentTaskWithFixtureAnswers(taskTitle: "Provider done UI")
        try click(waitFor("back-to-board-button"))
        try moveTaskToDone("Provider done UI")
        try click(waitFor("done-archive-button"))
        try click(waitFor("done-archive-task-\(doneTaskID)", timeout: .seconds(10)), atX: 0.5, y: 0.5)
        _ = try waitFor("archived-conversation-follow-up-hint", timeout: .seconds(10))
        let doneMenu = try waitFor("conversation-provider-menu", timeout: .seconds(10))
        try assert(!doneMenu.enabled, "A Done task's conversation offers no provider switch.")
        let doneSwitch = try runCLI(["conversation", "provider", doneTaskID, "set", "claude"], expectedStatus: 2)
        try assert(((doneSwitch["error"] as? [String: Any])?["message"] as? String ?? "").contains("Done tasks are closed"), "A Done task's switch is rejected.")
        try assert(try taskRecord(id: doneTaskID)?["conversationProvider"] as? String == "codex", "The Done task keeps Codex.")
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
        "test_codex_background_wait_survives_daemon_restart": { try $0.test_codex_background_wait_survives_daemon_restart() },
        "test_codex_turn_reattaches_after_daemon_restart": { try $0.test_codex_turn_reattaches_after_daemon_restart() },
        "test_claude_turn_reattaches_after_daemon_restart": { try $0.test_claude_turn_reattaches_after_daemon_restart() },
        "test_standalone_chat_turn_filed_after_daemon_restart": { try $0.test_standalone_chat_turn_filed_after_daemon_restart() },
        "test_standalone_chat_orphaned_turn_recovered_on_startup": { try $0.test_standalone_chat_orphaned_turn_recovered_on_startup() },
        "test_standalone_chat_codex_turns_survive_daemon_restart": { try $0.test_standalone_chat_codex_turns_survive_daemon_restart() },
        "test_standalone_chat_reattached_turn_without_close_turn_uses_fallback": { try $0.test_standalone_chat_reattached_turn_without_close_turn_uses_fallback() },
        "test_conversation_provider_selection_persists_and_validates": { try $0.test_conversation_provider_selection_persists_and_validates() },
    ]
}
