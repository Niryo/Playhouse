import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Linux versions of the macOS suite's daemon-restart and reattach helpers (PlayhouseUITestSupport03).
extension LinuxUIFixture {
    static let restartMessage = "The agent stopped while Playhouse was restarting. Your conversation is saved; send a follow-up to continue."

    /// The runner's shared bridge service; a case's private services derive from it.
    var sharedBridgeServiceName: String {
        ProcessInfo.processInfo.environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] ?? "com.playhouse.app.e2e.linux.ui"
    }

    /// A private bridge service for a case that kills its daemon, so the runner's shared one survives.
    func restartServiceEnvironment(_ extra: [String: String] = [:]) -> [String: String] {
        ["PLAYHOUSE_BRIDGE_SERVICE_NAME": "\(sharedBridgeServiceName).restart-\(UUID().uuidString.prefix(8))"]
            .merging(extra) { _, new in new }
    }

    /// Removes every marker file the provider fixture `executable` left beside itself.
    func clearReattachMarkers(_ executable: String) {
        let folder = URL(fileURLWithPath: executable).deletingLastPathComponent()
        let name = URL(fileURLWithPath: executable).lastPathComponent
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where file.hasPrefix(name + ".") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    func touch(_ path: String) {
        FileManager.default.createFile(atPath: path, contents: Data())
    }

    func fileExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Every provider run/server manifest in the case's data folder.
    func agentManifests() -> [(kind: String, path: URL, manifest: [String: Any])] {
        var manifests: [(String, URL, [String: Any])] = []
        func load(_ url: URL, _ kind: String) {
            if let data = try? Data(contentsOf: url),
               let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                manifests.append((kind, url, object))
            }
        }
        for (kind, folder) in [("codex", "codex-runs"), ("opencode", "opencode-runs")] {
            let runs = dataDirectory.appendingPathComponent(folder, isDirectory: true)
            for url in ((try? FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil)) ?? [])
            where url.pathExtension == "json" && !url.lastPathComponent.hasPrefix(".") {
                load(url, kind)
            }
        }
        let claudeRuns = dataDirectory.appendingPathComponent("provider-runs", isDirectory: true)
        for folder in ((try? FileManager.default.contentsOfDirectory(at: claudeRuns, includingPropertiesForKeys: nil)) ?? []) {
            load(folder.appendingPathComponent("run.json"), "claude")
        }
        return manifests
    }

    /// The newest live manifest of `kind` belonging to `service`'s daemon.
    func agentManifest(kind: String, service: [String: String]) -> (path: URL, manifest: [String: Any])? {
        agentManifests()
            .filter { $0.kind == kind && $0.manifest["serviceName"] as? String == service["PLAYHOUSE_BRIDGE_SERVICE_NAME"] }
            .max { first, second in
                let rank = { (entry: (kind: String, path: URL, manifest: [String: Any])) in
                    (self.agentIsAlive(entry.manifest["process"] as? [String: Any]) ? 1 : 0,
                     (entry.manifest["createdAt"] as? NSNumber)?.doubleValue ?? 0)
                }
                return rank(first) < rank(second)
            }
            .map { ($0.path, $0.manifest) }
    }

    /// Whether the process a manifest identifies (pid and start time, as Playhouse records them
    /// from /proc on Linux) is still running and not a zombie.
    func agentIsAlive(_ process: [String: Any]?) -> Bool {
        guard let pid = (process?["pid"] as? NSNumber)?.int32Value,
              let startTime = (process?["startTime"] as? NSNumber)?.int64Value,
              let line = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let nameEnd = line.lastIndex(of: ")") else { return false }
        let fields = line[line.index(after: nameEnd)...].split(separator: " ")
        guard fields.count > 19, fields[0] != "Z", let ticks = Int64(fields[19]) else { return false }
        let hertz = Int64(max(1, sysconf(Int32(_SC_CLK_TCK))))
        return (ticks / hertz) * 1_000_000 + (ticks % hertz) * 1_000_000 / hertz == startTime
    }

    /// Kills a case's private daemon (never the runner's shared one) and waits for it to exit.
    func killDaemon(environment: [String: String]) throws {
        guard let service = environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"], service != sharedBridgeServiceName else {
            throw LinuxUITestFailure(message: "killDaemon needs a private bridge service.")
        }
        guard let pid = try daemonProcessID(environment: environment) else {
            throw LinuxUITestFailure(message: "The private daemon should be running.")
        }
        kill(pid_t(pid), SIGKILL)
        try waitUntil(timeout: .seconds(10), "The killed daemon should exit.") {
            guard kill(pid_t(pid), 0) == 0 else { return true }
            // A killed child of the window stays a zombie until the window reaps it.
            let stat = (try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)) ?? ""
            return stat.split(separator: ")").last?.split(separator: " ").first == "Z"
        }
    }

    /// The saved history's message texts, in order.
    func historyTexts(taskID: String, environment: [String: String] = [:]) throws -> [String] {
        let history = try cli(["conversation", "history", taskID], extraEnvironment: environment)
        return (history["messages"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    /// Types into the composer of a running turn and steers it (Cmd-Return on macOS).
    func steerFromComposer(_ text: String) throws {
        let composer = try waitFor("message-composer", timeout: .seconds(15))
        try click(composer)
        try type(text)
        try keys("ctrl+Return")
    }

    /// Quits the app and waits for it to exit, as the macOS `terminateAppAndWait`.
    @discardableResult
    func terminateAppAndWait() -> Bool {
        terminateApp()
        return true
    }

    /// The task's status, read through `environment`'s daemon.
    func waitForStatus(_ taskID: String, _ status: String, environment: [String: String], timeout: Duration = .seconds(30)) throws {
        var last: String?
        try waitUntil(timeout: timeout, "Task \(taskID) should reach \(status); last \(last ?? "nil")") {
            last = (try? self.cli(["task", "get", taskID], extraEnvironment: environment))?["status"] as? String
            return last == status
        }
    }
}
