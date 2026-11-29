import Foundation

struct LinuxUITestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct AccessibleElement: Decodable, Equatable {
    let id: String?
    let name: String
    /// The atom's accessibility value (macOS's AXValue).
    let value: String?
    let help: String?
    let text: String?
    let bounds: [Int]
    let enabled: Bool
    let selected: Bool
    let checked: Bool?
}

final class LinuxUIFixture {
    private(set) var app = Process()
    private let appPath: String
    let cliPath: String
    let scripts: String
    let workspace: String
    let dataDirectory: URL
    let artifacts: URL

    init(appPath: String, cliPath: String, scripts: String, workspace: String, artifacts: URL) throws {
        self.appPath = appPath
        self.cliPath = cliPath
        self.scripts = scripts
        self.workspace = workspace
        self.artifacts = artifacts
        guard let data = ProcessInfo.processInfo.environment["PLAYHOUSE_DATA_DIRECTORY"] else {
            throw LinuxUITestFailure(message: "Missing isolated PLAYHOUSE_DATA_DIRECTORY")
        }
        dataDirectory = URL(fileURLWithPath: data, isDirectory: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        try launchApp()
    }

    private func launchApp() throws {
        let log = artifacts.appendingPathComponent("app.log")
        guard FileManager.default.fileExists(atPath: log.path) ||
                FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw LinuxUITestFailure(message: "Could not create \(log.path)")
        }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        app = Process()
        app.executableURL = URL(fileURLWithPath: appPath)
        app.standardOutput = handle
        app.standardError = handle
        try app.run()
    }

    func restartAppAndDaemon() throws {
        let status = try cli(["status"])
        guard let daemonPID = status["processID"] as? Int32, daemonPID > 0 else {
            throw LinuxUITestFailure(message: "Missing the fixture's daemon PID")
        }
        app.terminate()
        app.waitUntilExit()
        try command("/usr/bin/kill", ["-KILL", String(daemonPID)])
        try launchApp()
        let newPID = try cli(["status"])["processID"] as? Int32
        try assert(newPID != nil && newPID != daemonPID, "The reopened app should use a fresh bridge daemon")
    }

    deinit {
        if app.isRunning {
            app.terminate()
            app.waitUntilExit()
        }
        _ = try? cli(["daemon", "shutdown"])
    }

    @discardableResult
    func command(_ executable: String, _ arguments: [String], status: Int32 = 0) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == status else {
            throw LinuxUITestFailure(message: "\(executable) \(arguments) exited \(process.terminationStatus), expected \(status): \(String(decoding: data, as: UTF8.self))")
        }
        return data
    }

    @discardableResult
    func cli(_ arguments: [String]) throws -> [String: Any] {
        let response = try cliEnvelope(arguments)
        guard response["ok"] as? Bool == true, let result = response["result"] as? [String: Any] else {
            throw LinuxUITestFailure(message: "Invalid bridge result for \(arguments): \(response)")
        }
        return result
    }

    func cliEnvelope(_ arguments: [String], status: Int32 = 0) throws -> [String: Any] {
        let data = try command(cliPath, arguments, status: status)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LinuxUITestFailure(message: "Non-object bridge result for \(arguments)")
        }
        return result
    }

    func createTask(_ title: String) throws -> String {
        let result = try cli(["task", "create", "--title", title, "--prompt", "Fixture task description.", "--root", workspace])
        guard let id = result["id"] as? String, let uuid = UUID(uuidString: id) else {
            throw LinuxUITestFailure(message: "The bridge did not return the created task ID")
        }
        return uuid.uuidString
    }

    /// The visible element with accessibility identifier `id` (a trailing `*` matches a prefix),
    /// optionally only one whose text contains `containing`.
    func query(_ id: String, containing: String? = nil) throws -> AccessibleElement? {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id,
        ] + (containing.map { ["--contains", $0] } ?? []))
        return try JSONDecoder().decode(AccessibleElement?.self, from: data)
    }

    func waitFor(_ id: String, containing: String? = nil, timeout: Duration = .seconds(10),
                 matching predicate: (AccessibleElement) -> Bool = { _ in true }) throws -> AccessibleElement {
        let deadline = ContinuousClock.now + timeout
        var previous: AccessibleElement?
        var confirming = false
        while true {
            guard app.isRunning else { throw LinuxUITestFailure(message: "Playhouse closed while waiting for \(id)") }
            let current = try query(id, containing: containing)
            if let current, current == previous, current.bounds.count == 4,
               current.bounds[2] > 0, current.bounds[3] > 0, predicate(current) {
                return current
            }
            previous = current
            if ContinuousClock.now >= deadline {
                // A read of a large accessibility tree can take seconds on a busy host, so an element
                // that matches at the deadline gets one more read to confirm it has settled.
                guard !confirming, let current, predicate(current) else { break }
                confirming = true
                continue
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try? attach("failure-window")
        if previous != nil, let tree = try? command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--tree",
        ]) {
            print("Accessibility tree of \(id):\n" + String(decoding: tree, as: UTF8.self))
        }
        throw LinuxUITestFailure(message: "No visible accessible element matches \(id); last observed: \(String(describing: previous))")
    }

    func click(_ element: AccessibleElement, firstWord: Bool = false, button: Int = 1) throws {
        let bounds = element.bounds
        guard bounds.count == 4, bounds[2] > 0, bounds[3] > 0 else {
            throw LinuxUITestFailure(message: "Invalid screen bounds for \(element.name): \(element.bounds)")
        }
        let point = [String(bounds[0] + (firstWord ? 4 : bounds[2] / 2)), String(bounds[1] + bounds[3] / 2)]
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync"] + point +
                        (firstWord ? ["click", "--repeat", "2", "--delay", "80", "1"] : ["click", String(button)]))
    }

    /// Scrolls the wheel up over `anchor` until an element `id` shows, as a reader scrolling a
    /// transcript up to its earlier turns renders them.
    func scrollUp(over anchor: AccessibleElement, until id: String) throws -> AccessibleElement {
        let bounds = anchor.bounds
        guard bounds.count == 4, bounds[2] > 0, bounds[3] > 0 else {
            throw LinuxUITestFailure(message: "Invalid screen bounds for \(anchor.name): \(anchor.bounds)")
        }
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(bounds[0] + bounds[2] / 2), String(bounds[1] + bounds[3] / 2)])
        for _ in 0..<20 {
            if let found = try query(id), found.bounds.count == 4, found.bounds[2] > 0, found.bounds[3] > 0 {
                return try waitFor(id)
            }
            _ = try command("/usr/bin/xdotool", ["click", "4"])
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try waitFor(id)
    }

    func keys(_ keys: String...) throws {
        _ = try command("/usr/bin/xdotool", ["key", "--clearmodifiers"] + keys)
    }

    func attach(_ name: String, elementID: String? = nil) throws {
        var arguments = [
            "\(scripts)/accessible-window.py", String(app.processIdentifier),
            "--capture", artifacts.appendingPathComponent(name + ".png").path,
        ]
        if let elementID { arguments += ["--id", elementID] }
        _ = try command("/usr/bin/python3", arguments)
    }

    func waitForPendingRename(taskID: String) throws {
        let descriptors = "/proc/\(app.processIdentifier)/fd"
        let lock = dataDirectory.appendingPathComponent("task-operation-locks/\(taskID).lock").path
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            let editorClosed = try query("rename-task-title-field") == nil
            let openDescriptors = FileManager.default.enumerator(atPath: descriptors)
            let waiting = openDescriptors?.compactMap { $0 as? String }.contains {
                (try? FileManager.default.destinationOfSymbolicLink(atPath: "\(descriptors)/\($0)")) == lock
            } == true
            if editorClosed && waiting { return }
            Thread.sleep(forTimeInterval: 0.05)
        } while ContinuousClock.now < deadline && app.isRunning
        throw LinuxUITestFailure(message: "The visible rename did not reach the app's real task-operation lock")
    }

    func assert(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw LinuxUITestFailure(message: message) }
    }
}

final class LinuxTaskOperationLockBarrier {
    private let child = Process()
    private let input = Pipe()

    init(fixture: LinuxUIFixture, taskID: String) throws {
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = [
            "\(fixture.scripts)/task-operation-lock.py",
            fixture.dataDirectory.appendingPathComponent("task-operation-locks/\(taskID).lock").path,
        ]
        child.standardInput = input
        child.standardOutput = output
        try child.run()
        let ready = output.fileHandleForReading.readData(ofLength: 7)
        guard ready == Data("locked\n".utf8) else {
            try release()
            throw LinuxUITestFailure(message: "Could not acquire the real task-operation lock")
        }
    }

    func release() throws {
        guard child.isRunning else { return }
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
    }

    deinit { try? release() }
}

@main
enum LinuxUIRunner {
    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            guard args.count == 6 else {
                throw LinuxUITestFailure(message: "Pass the case, GUI binary, CLI binary, Linux scripts, fixture repository, and artifact directory")
            }
            let fixture = try LinuxUIFixture(
                appPath: args[1], cliPath: args[2], scripts: args[3], workspace: args[4],
                artifacts: URL(fileURLWithPath: args[5], isDirectory: true)
            )
            switch args[0] {
            case "test_plugin_main_sidebar_schedules_context_and_new_task":
                try fixture.test_plugin_main_sidebar_schedules_context_and_new_task()
            case "test_schedule_one_time_task_fires_when_due":
                try fixture.test_schedule_one_time_task_fires_when_due()
            case "test_schedule_missed_beyond_grace_is_blocked":
                try fixture.test_schedule_missed_beyond_grace_is_blocked()
            case "test_new_task_failure_diagnostics":
                try fixture.test_new_task_failure_diagnostics()
            case "test_new_task_has_empty_conversation_history":
                try fixture.test_new_task_has_empty_conversation_history()
            case "test_task_rename_persists_and_rejects_blank_title":
                try fixture.test_task_rename_persists_and_rejects_blank_title()
            case "test_task_title_is_selectable_and_matches_persisted_title":
                try fixture.test_task_title_is_selectable_and_matches_persisted_title()
            case "test_plugin_stack_surface_composes_panel_and_choice_bar":
                try fixture.test_plugin_stack_surface_composes_panel_and_choice_bar()
            case "test_conversation_transcript_reopens_from_local_store":
                try fixture.test_conversation_transcript_reopens_from_local_store()
            case "test_settings_status_sounds_toggle_mutes_task_sounds":
                try fixture.test_settings_status_sounds_toggle_mutes_task_sounds()
            case "test_turn_events_stream_to_a_watcher_that_did_not_send":
                try fixture.test_turn_events_stream_to_a_watcher_that_did_not_send()
            default: throw LinuxUITestFailure(message: "Unknown Linux UI case \(args[0])")
            }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
