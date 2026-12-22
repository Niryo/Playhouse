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
    /// A text field's placeholder (macOS `placeholderValue`).
    let placeholder: String?
    let text: String?
    let bounds: [Int]
    let enabled: Bool
    let selected: Bool
    let checked: Bool?
    var accessibilityPath: String? = nil

    /// The text a reader sees: the label's text when it has one, otherwise its accessible name.
    var label: String { text ?? name }
    var left: Int { bounds[0] }
    var top: Int { bounds[1] }
    var width: Int { bounds[2] }
    var height: Int { bounds[3] }
    var right: Int { left + width }
    var bottom: Int { top + height }
    var midX: Int { left + width / 2 }
    var midY: Int { top + height / 2 }

    /// Whether `previous` is this element read again with nothing but its text changed. A
    /// ticking label ("Working for 16s") changes its text every second, so two reads slower
    /// than that never agree on it, while the element itself has settled.
    func settled(since previous: AccessibleElement?) -> Bool {
        guard let previous else { return false }
        return id == previous.id && name == previous.name && value == previous.value && help == previous.help
            && placeholder == previous.placeholder && bounds == previous.bounds && enabled == previous.enabled
            && selected == previous.selected && checked == previous.checked
    }
}

/// The committed Git fixtures `prepare-e2e-fixture.py` writes for each case, under the same
/// names as the macOS suite's `WorkspaceFixture`.
struct LinuxWorkspaceFixture {
    static let ownerMarker = ".playhouse-bridge-fixture"
    static let ownerContents = "Playhouse bridge tests own this deterministic fixture (v1).\n"

    let root: URL
    var parent: URL { root.appendingPathComponent("suggested-parent", isDirectory: true) }
    var primary: URL { parent.appendingPathComponent("primary", isDirectory: true) }
    var secondary: URL { parent.appendingPathComponent("group/secondary", isDirectory: true) }
    var alternateParent: URL { parent.appendingPathComponent("alternate-parent", isDirectory: true) }
    var alternate: URL { parent.appendingPathComponent("alternate-parent/alternate", isDirectory: true) }
    var custom: URL { parent.appendingPathComponent("custom-folder", isDirectory: true) }
    var changes: URL { parent.appendingPathComponent("changes", isDirectory: true) }
    var missing: URL { parent.appendingPathComponent("missing-folder", isDirectory: true) }
    var emptyGitRepository: URL { root.appendingPathComponent("empty-git-repo", isDirectory: true) }
    var nested: URL { parent.appendingPathComponent("primary/nested", isDirectory: true) }
    var linkedOutside: URL { parent.appendingPathComponent("linked-outside", isDirectory: true) }
    var existingWorktree: URL { root.appendingPathComponent("existing-worktree", isDirectory: true) }

    init(primary: String) throws {
        root = URL(fileURLWithPath: primary).deletingLastPathComponent().deletingLastPathComponent()
        let marker = root.appendingPathComponent(Self.ownerMarker)
        guard (try? String(contentsOf: marker, encoding: .utf8)) == Self.ownerContents else {
            throw LinuxUITestFailure(message: "The deterministic Git fixtures at \(root.path) are missing or not owned by Playhouse")
        }
    }
}

typealias LinuxUICase = (LinuxUIFixture) throws -> Void

final class LinuxUIFixture {
    static let fixtureTaskPrompt = "Fixture task description."
    /// `task prompt --submitted true` starts the turn; with this a test bundle's daemon only records the
    /// submitted prompt, as a restart between the save and the launch leaves it.
    static let submitWithoutTurn = ["PLAYHOUSE_E2E_SUBMIT_WITHOUT_TURN": "1"]

    private(set) var app = Process()
    private var appPath: String
    /// The app's bundled fonts and their `metrics.json` (`PHBundledFonts`), staged beside it.
    var bundledFontsDirectory: String { URL(fileURLWithPath: appPath).deletingLastPathComponent().appendingPathComponent("Assets/Fonts").path }
    let cliPath: String
    let scripts: String
    let workspace: String
    let fixture: LinuxWorkspaceFixture
    let dataDirectory: URL
    let artifacts: URL
    let preferencesSuiteName: String
    /// When the case started, for the times PLAYHOUSE_LINUX_UI_PROFILE logs.
    private let created = ContinuousClock.now

    /// The provider executables the app, its daemon and every CLI call use, as in the macOS
    /// suite: each case starts on the plain Codex fixture and no Claude or OpenCode, and a case
    /// that needs another fixture sets it before `launchApp`.
    var codexFixtureExecutable: String?
    var claudeFixtureExecutable: String?
    var openCodeFixtureExecutable: String?
    var codexFixtureStateDirectory: URL?
    /// A case about the Suggestions folder prompt keeps the launch without a parent folder.
    var keepsSuggestionsFolderPrompt = false
    var launchWindowTitle: String?
    private var launchDefaultParent: String?
    private var launchOverrides: [String: String] = [:]

    init(appPath: String, cliPath: String, scripts: String, workspace: String, artifacts: URL) throws {
        self.appPath = appPath
        self.cliPath = cliPath
        self.scripts = scripts
        self.workspace = workspace
        self.artifacts = artifacts
        fixture = try LinuxWorkspaceFixture(primary: workspace)
        let environment = ProcessInfo.processInfo.environment
        guard let data = environment["PLAYHOUSE_DATA_DIRECTORY"] else {
            throw LinuxUITestFailure(message: "Missing isolated PLAYHOUSE_DATA_DIRECTORY")
        }
        dataDirectory = URL(fileURLWithPath: data, isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        preferencesSuiteName = environment["PLAYHOUSE_E2E_DEFAULTS_SUITE"] ?? dataDirectory.appendingPathComponent("preferences").path
        codexFixtureExecutable = environment["PLAYHOUSE_E2E_CODEX_EXECUTABLE"] ??
            fixture.root.appendingPathComponent("codex-fixture-ui").path
        claudeFixtureExecutable = environment["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE"]
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
    }

    // MARK: - Environment

    var providerExecutableEnvironment: [String: String] {
        [
            "PLAYHOUSE_E2E_CODEX_EXECUTABLE": codexFixtureExecutable ?? "none",
            "PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": claudeFixtureExecutable ?? "none",
            "PLAYHOUSE_E2E_OPENCODE_EXECUTABLE": openCodeFixtureExecutable ?? "none",
        ]
    }

    /// The environment every process a case starts shares: its isolated data, preferences,
    /// Codex home, provider fixtures and a `gh` that knows no pull requests.
    func baseEnvironment(_ overrides: [String: String] = [:]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PLAYHOUSE_DATA_DIRECTORY"] = dataDirectory.path
        environment["PLAYHOUSE_MUTE_SOUNDS"] = "1"
        environment["CODEX_HOME"] = dataDirectory.appendingPathComponent("codex-home").path
        environment["PLAYHOUSE_E2E_DEFAULTS_SUITE"] = preferencesSuiteName
        environment.merge(providerExecutableEnvironment) { _, new in new }
        if let codexFixtureStateDirectory {
            environment["PLAYHOUSE_E2E_FIXTURE_STATE_DIRECTORY"] = codexFixtureStateDirectory.path
        }
        environment.merge(overrides) { _, new in new }
        addDefaultGitHubFixture(to: &environment)
        return environment
    }

    func addDefaultGitHubFixture(to environment: inout [String: String]) {
        let ghDirectory = fixture.root.appendingPathComponent("gh-fixture", isDirectory: true).path
        let path = environment["PATH"] ?? "/usr/bin:/bin"
        if !path.split(separator: ":").contains(Substring(ghDirectory)) {
            environment["PATH"] = "\(ghDirectory):\(path)"
        }
        guard environment["PLAYHOUSE_E2E_GH_STATE_PATH"] == nil else { return }
        let directory = dataDirectory.appendingPathComponent("gh-default", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let state = directory.appendingPathComponent("state")
        if !FileManager.default.fileExists(atPath: state.path) {
            FileManager.default.createFile(atPath: state.path, contents: Data())
        }
        environment["PLAYHOUSE_E2E_GH_STATE_PATH"] = state.path
        environment["PLAYHOUSE_E2E_GH_CALL_LOG"] = directory.appendingPathComponent("calls").path
        environment["PLAYHOUSE_E2E_GH_CREATE_LOG"] = directory.appendingPathComponent("create-calls").path
        environment["PLAYHOUSE_E2E_GH_DETECT_LOG"] = directory.appendingPathComponent("detect-calls").path
    }

    // MARK: - App lifecycle

    /// Gives a case its own executable and bundled assets without changing the runner's build.
    func isolateAppBundle() throws -> URL {
        let executable = URL(fileURLWithPath: appPath)
        let source = executable.deletingLastPathComponent()
        let bundle = dataDirectory.appendingPathComponent("app-bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: false)
        // GRDB's resource bundle, as scripts/linux/dev/common.sh copies `GRDB_GRDB.*`: whether the
        // toolchain emits one, and its extension, depends on the Swift version.
        let grdbResources = try FileManager.default.contentsOfDirectory(atPath: source.path).filter { $0.hasPrefix("GRDB_GRDB.") }
        let runtimeItems = [
            executable.lastPathComponent, "playhouse-cli", "playhouse-daemon", "playhouse-identity.json",
            "Assets", "PluginRuntime",
        ] + grdbResources
        let paths = runtimeItems.map { source.appendingPathComponent($0).path }
        // Staged runtime directories also contain resource symlinks (for example Fonts).
        try command("/usr/bin/cp", ["-RL", "--"] + paths + [bundle.path])
        appPath = bundle.appendingPathComponent(executable.lastPathComponent).path
        return bundle
    }

    /// Launches the GTK app, as the macOS suite's `launchApp` does: a case launched without a
    /// folder starts with the fixture's parent, so the Suggestions folder prompt stays closed,
    /// and clears it again once the board shows.
    func launchApp(defaultParent: String? = nil, environmentOverrides: [String: String] = [:]) throws {
        launchDefaultParent = defaultParent
        launchOverrides = environmentOverrides
        try startApp()
        _ = try waitFor("board-title", timeout: .seconds(30))
        try focusLaunchedWindow()
        if defaultParent == nil && !keepsSuggestionsFolderPrompt {
            try cli(["settings", "clear-parent"])
        }
    }

    private func startApp() throws {
        let log = artifacts.appendingPathComponent("app.log")
        guard FileManager.default.fileExists(atPath: log.path) ||
                FileManager.default.createFile(atPath: log.path, contents: nil) else {
            throw LinuxUITestFailure(message: "Could not create \(log.path)")
        }
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var environment = baseEnvironment(launchOverrides)
        environment["PLAYHOUSE_WORKTREE_LABEL"] = "Playhouse UI Test Worktree"
        environment["PLAYHOUSE_E2E_DEFAULT_PARENT_FOLDER"] = launchDefaultParent ??
            (keepsSuggestionsFolderPrompt ? "__unset__" : fixture.parent.path)
        if let launchWindowTitle { environment["PLAYHOUSE_WINDOW_TITLE"] = launchWindowTitle }
        environment.merge(launchOverrides) { _, new in new }
        app = Process()
        app.executableURL = URL(fileURLWithPath: appPath)
        app.environment = environment
        app.standardOutput = handle
        app.standardError = handle
        try app.run()
    }

    /// GTK warns each time a widget is measured or allocated below its minimum size ("Trying to
    /// measure … but it needs at least …"): SwiftCrossUI handed GTK a layout that doesn't fit.
    /// The app's log must have none, whatever the case did (docs/linux-performance.md budgets
    /// none); the case's log is in its artifacts.
    func assertNoGTKSizeWarnings() throws {
        let log = artifacts.appendingPathComponent("app.log")
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return }
        let warnings = text.split(separator: "\n").filter { $0.contains("Gtk-WARNING") && $0.contains("Trying to measure") }
        try assert(warnings.isEmpty, "The app logged \(warnings.count) GTK size warnings, first: \(warnings.first ?? "")")
    }

    /// Quits the app and waits for it to exit, leaving the daemon running.
    func terminateApp() {
        guard app.isRunning else { return }
        app.terminate()
        app.waitUntilExit()
    }

    /// Relaunches the app with the last launch's folder and environment.
    func relaunchApp(environmentOverrides: [String: String]? = nil) throws {
        terminateApp()
        if let environmentOverrides { launchOverrides = environmentOverrides }
        try startApp()
        _ = try waitFor("board-title", timeout: .seconds(30))
        try focusLaunchedWindow()
    }

    /// Gives the launched app the keyboard, as a person's launch does. GNOME's mutter keeps a
    /// window that a background process maps (the runner starts the app with no startup
    /// notification) from taking the focus, so keys the case sends (Ctrl+,) reached the window
    /// that had it. A window manager that focused the app already (openbox) is left alone, so an
    /// open dialog of the app keeps the keyboard.
    private func focusLaunchedWindow() throws {
        func appIsActive() -> Bool {
            guard let active = try? command("/usr/bin/xdotool", ["getactivewindow", "getwindowpid"], status: nil) else { return false }
            return Int32(String(decoding: active, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) == app.processIdentifier
        }
        guard !appIsActive() else { return }
        try command("/usr/bin/xdotool", ["windowactivate", try mainWindowID()], status: nil)
        try waitUntil(timeout: .seconds(5), "The launched app's window should take the keyboard.") { appIsActive() }
    }

    func restartAppAndDaemon() throws {
        let status = try cli(["status"])
        guard let daemonPID = status["processID"] as? Int32, daemonPID > 0 else {
            throw LinuxUITestFailure(message: "Missing the fixture's daemon PID")
        }
        terminateApp()
        try command("/usr/bin/kill", ["-KILL", String(daemonPID)])
        try startApp()
        let newPID = try cli(["status"])["processID"] as? Int32
        try assert(newPID != nil && newPID != daemonPID, "The reopened app should use a fresh bridge daemon")
    }

    deinit {
        terminateApp()
        _ = try? cliEnvelope(["daemon", "shutdown"], status: nil)
    }

    // MARK: - Processes and the CLI

    @discardableResult
    func command(_ executable: String, _ arguments: [String], status: Int32? = 0,
                 environment: [String: String]? = nil, input: Data? = nil) throws -> Data {
        var arguments = arguments
        // `xdotool mousemove --sync` waits for the pointer to move, and when it already rests at
        // the target nothing moves: xdotool waits about 15 seconds before giving up. A move to
        // where the pointer already is, including past a screen edge it already rests on, drops
        // --sync, since there is nothing to wait for.
        if executable == "/usr/bin/xdotool", arguments.count >= 4, arguments[0] == "mousemove", arguments[1] == "--sync",
           try pointerLocation() == clampedToScreen(arguments[2], arguments[3]) {
            arguments.remove(at: 1)
        }
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = errors
        if let environment { process.environment = environment }
        let stdin = Pipe()
        if input != nil { process.standardInput = stdin }
        let started = ContinuousClock.now
        // PLAYHOUSE_LINUX_UI_PROFILE=1 logs each command's duration, to find what makes a case slow.
        defer {
            if Self.profiles {
                let elapsed = (ContinuousClock.now - started).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let name = executable.split(separator: "/").last.map(String.init) ?? executable
                let since = (started - created).components
                let at = Double(since.seconds) + Double(since.attoseconds) / 1e18
                print(String(format: "PROFILE %.3fs at %.3f ", seconds, at) + ([name] + arguments.prefix(4)).joined(separator: " "))
            }
        }
        let terminationStatus: Int32
        let data: Data
        let errorData: Data
        if executable == "/usr/bin/python3", environment == nil, input == nil,
           arguments.first == "\(scripts)/accessible-window.py" {
            (terminationStatus, data, errorData) = try accessibilityReader.read(Array(arguments.dropFirst()))
        } else {
            try process.run()
            if let input {
                stdin.fileHandleForWriting.write(input)
                try stdin.fileHandleForWriting.close()
            }
            // Drain standard error while reading standard output, so neither pipe fills and blocks.
            final class Box: @unchecked Sendable { var data = Data() }
            let errorBox = Box()
            let drained = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                errorBox.data = errors.fileHandleForReading.readDataToEndOfFile()
                drained.signal()
            }
            data = output.fileHandleForReading.readDataToEndOfFile()
            drained.wait()
            errorData = errorBox.data
            process.waitUntilExit()
            terminationStatus = process.terminationStatus
        }
        if let status, terminationStatus != status {
            throw LinuxUITestFailure(message: "\(executable) \(arguments) exited \(terminationStatus), expected \(status): \(String(decoding: data, as: UTF8.self)) \(String(decoding: errorData, as: UTF8.self))")
        }
        return data
    }

    /// Reads the accessibility tree for every `accessible-window.py` run the case makes.
    private lazy var accessibilityReader = LinuxAccessibilityReader(script: "\(scripts)/accessible-window.py")

    private static let profiles = ProcessInfo.processInfo.environment["PLAYHOUSE_LINUX_UI_PROFILE"] == "1"

    /// The screen's size, read once.
    private lazy var screenSize: (Int, Int)? = {
        let words = (try? command("/usr/bin/xdotool", ["getdisplaygeometry"])).map {
            String(decoding: $0, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        } ?? []
        return words.count == 2 ? (words[0], words[1]) : nil
    }()

    /// Where the pointer lands for a move to `x`, `y`: X keeps it on the screen, so a move past
    /// an edge stops at it (and a second such move doesn't move it).
    private func clampedToScreen(_ x: String, _ y: String) -> [String] {
        guard let (width, height) = screenSize, let x = Int(x), let y = Int(y) else { return [x, y] }
        return [String(min(max(x, 0), width - 1)), String(min(max(y, 0), height - 1))]
    }

    /// The pointer's screen position, as the strings xdotool takes.
    private func pointerLocation() throws -> [String] {
        let location = String(decoding: try command("/usr/bin/xdotool", ["getmouselocation", "--shell"]), as: UTF8.self)
        var values: [String: String] = [:]
        for line in location.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        return [values["X"] ?? "", values["Y"] ?? ""]
    }

    @discardableResult
    func cli(_ arguments: [String], extraEnvironment: [String: String] = [:]) throws -> [String: Any] {
        let response = try cliEnvelope(arguments, extraEnvironment: extraEnvironment)
        guard response["ok"] as? Bool == true, let result = response["result"] as? [String: Any] else {
            throw LinuxUITestFailure(message: "Invalid bridge result for \(arguments): \(response)")
        }
        return result
    }

    /// The CLI's whole JSON response. A nil `status` accepts any exit. As in the macOS suite, a
    /// fixture task's placeholder prompt is cleared right after `task create`.
    func cliEnvelope(_ arguments: [String], status: Int32? = 0,
                     extraEnvironment: [String: String] = [:]) throws -> [String: Any] {
        let data = try command(cliPath, arguments, status: status, environment: baseEnvironment(extraEnvironment))
        guard let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).last,
              let response = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw LinuxUITestFailure(message: "Non-object bridge result for \(arguments): \(String(decoding: data, as: UTF8.self))")
        }
        if status == 0, arguments.starts(with: ["task", "create"]), arguments.contains(Self.fixtureTaskPrompt),
           let created = (response["result"] as? [String: Any])?["id"] as? String {
            _ = try cliEnvelope(["task", "prompt", created, "--text", ""], extraEnvironment: extraEnvironment)
        }
        return response
    }

    /// The macOS suite's `runCLI`: the whole response, with the exit status checked.
    @discardableResult
    func runCLI(_ arguments: [String], expectedStatus: Int32? = 0,
                extraEnvironment: [String: String] = [:]) throws -> [String: Any] {
        try cliEnvelope(arguments, status: expectedStatus, extraEnvironment: extraEnvironment)
    }

    func createTask(_ title: String, roots: [String]? = nil) throws -> String {
        var arguments = ["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt]
        for root in roots ?? [workspace] { arguments += ["--root", root] }
        let result = try cli(arguments)
        guard let id = result["id"] as? String, let uuid = UUID(uuidString: id) else {
            throw LinuxUITestFailure(message: "The bridge did not return the created task ID")
        }
        return uuid.uuidString
    }

    // MARK: - Accessibility

    /// The visible element with accessibility identifier `id` (a trailing `*` matches a prefix),
    /// optionally only one whose text contains `containing`.
    func query(_ id: String, containing: String? = nil, subtree: String? = nil) throws -> AccessibleElement? {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id,
        ] + (containing.map { ["--contains", $0] } ?? []) + (subtree.map { ["--subtree", $0] } ?? []))
        return try JSONDecoder().decode(AccessibleElement?.self, from: data)
    }

    /// Reads the state of a control whose position this case has already resolved.
    func isEnabled(_ id: String, atPath path: String) throws -> Bool {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--enabled-at-path", path,
        ])
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    func isFocused(_ id: String, atPath path: String) throws -> Bool {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--focused-at-path", path,
        ])
        return try JSONDecoder().decode(Bool.self, from: data)
    }

    /// Every visible element whose identifier matches `id` (a trailing `*` matches a prefix).
    func queryAll(_ id: String, containing: String? = nil) throws -> [AccessibleElement] {
        let data = try command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--all",
        ] + (containing.map { ["--contains", $0] } ?? []))
        return try JSONDecoder().decode([AccessibleElement].self, from: data)
    }

    func waitFor(_ id: String, containing: String? = nil, subtree: String? = nil, timeout: Duration = .seconds(10),
                 matching predicate: (AccessibleElement) -> Bool = { _ in true }) throws -> AccessibleElement {
        let deadline = ContinuousClock.now + timeout
        var previous: AccessibleElement?
        var confirmations = 0
        var slowestRead = Duration.zero
        while true {
            guard app.isRunning else { throw LinuxUITestFailure(message: "Playhouse closed while waiting for \(id)") }
            let started = ContinuousClock.now
            let current = try query(id, containing: containing, subtree: subtree)
            slowestRead = max(slowestRead, ContinuousClock.now - started)
            if let current, current.settled(since: previous), current.bounds.count == 4,
               current.bounds[2] > 0, current.bounds[3] > 0, predicate(current) {
                return current
            }
            previous = current
            if ContinuousClock.now >= deadline {
                // A read of a large accessibility tree can take seconds on a busy host (CI), so a read
                // that began before the deadline may miss an element that appeared during it. The
                // element gets one read that begins after the deadline, and a match gets up to three
                // more reads to confirm it has settled while the layout around it still moves.
                if started < deadline { continue }
                guard confirmations < 3, let current, predicate(current) else { break }
                confirmations += 1
                continue
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        try? attach("failure-window")
        if previous != nil, let tree = try? command("/usr/bin/python3", [
            "\(scripts)/accessible-window.py", String(app.processIdentifier), "--id", id, "--tree",
        ] + (subtree.map { ["--subtree", $0] } ?? [])) {
            print("Accessibility tree of \(id):\n" + String(decoding: tree, as: UTF8.self))
        }
        throw LinuxUITestFailure(message: "No visible accessible element matches \(id) within \(timeout) (slowest accessibility read: \(slowestRead)); last observed: \(String(describing: previous))")
    }

    /// Waits until no visible element matches `id`.
    func waitForAbsence(_ id: String, containing: String? = nil, timeout: Duration = .seconds(10)) throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            // As in waitFor, only a read that begins after the deadline can fail the wait.
            let started = ContinuousClock.now
            guard try query(id, containing: containing) != nil else { return }
            guard started < deadline else {
                try? attach("failure-window")
                throw LinuxUITestFailure(message: "\(id) is still visible")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    /// Polls `condition` until it holds, as the macOS suite's `waitUntil`.
    @discardableResult
    func waitUntil(timeout: Duration = .seconds(10), _ message: String = "",
                   _ condition: () throws -> Bool) throws -> Bool {
        let deadline = ContinuousClock.now + timeout
        while true {
            // As in waitFor, only a check that begins after the deadline can fail the wait.
            let started = ContinuousClock.now
            if try condition() { return true }
            guard started < deadline else {
                try? attach("failure-window")
                throw LinuxUITestFailure(message: message.isEmpty ? "Timed out waiting for a condition" : message)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    // MARK: - Input

    func click(_ element: AccessibleElement, firstWord: Bool = false, button: Int = 1) throws {
        let bounds = element.bounds
        guard bounds.count == 4, bounds[2] > 0, bounds[3] > 0 else {
            throw LinuxUITestFailure(message: "Invalid screen bounds for \(element.name): \(element.bounds)")
        }
        let point = [String(bounds[0] + (firstWord ? 4 : bounds[2] / 2)), String(bounds[1] + bounds[3] / 2)]
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync"] + point +
                        (firstWord ? ["click", "--repeat", "2", "--delay", "80", "1"] : ["click", String(button)]))
    }

    /// Clicks at a fraction of the element's width and height, as XCUITest's normalized coordinates.
    func click(_ element: AccessibleElement, atX dx: Double, y dy: Double, button: Int = 1, repeat count: Int = 1) throws {
        let x = element.bounds[0] + Int(Double(element.bounds[2]) * dx)
        let y = element.bounds[1] + Int(Double(element.bounds[3]) * dy)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(x), String(y),
                                             "click", "--repeat", String(count), "--delay", "80", String(button)])
    }

    func rightClick(_ element: AccessibleElement) throws { try click(element, button: 3) }

    func doubleClick(_ element: AccessibleElement, intervalMilliseconds: Int = 80) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.midX), String(element.midY),
                                             "click", "--repeat", "2", "--delay", String(intervalMilliseconds), "1"])
    }

    /// Moves the pointer over the element, as XCUITest's `hover()`.
    func hover(_ element: AccessibleElement) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(element.midX), String(element.midY)])
    }

    /// Moves the pointer to a corner of the screen, away from any hover target.
    func moveMouseAway() throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", "1", "1"])
    }

    /// Presses the left button over `source` and releases it over `target`.
    func drag(_ source: AccessibleElement, to target: AccessibleElement, targetX dx: Double = 0.5, targetY dy: Double = 0.5,
              press: TimeInterval = 0.3, hold: TimeInterval = 0.5) throws {
        try drag(from: (source.midX, source.midY),
                 to: (target.bounds[0] + Int(Double(target.bounds[2]) * dx), target.bounds[1] + Int(Double(target.bounds[3]) * dy)),
                 press: press, hold: hold)
    }

    /// Presses the left button at `start`, moves in steps to `end`, holds, and releases, as
    /// XCUITest's `press(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`.
    func drag(from start: (Int, Int), to end: (Int, Int), press: TimeInterval = 0.3, hold: TimeInterval = 0.5) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(start.0), String(start.1), "mousedown", "1"])
        Thread.sleep(forTimeInterval: press)
        for step in 1...16 {
            let px = start.0 + (end.0 - start.0) * step / 16
            let py = start.1 + (end.1 - start.1) * step / 16
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(px), String(py)])
            Thread.sleep(forTimeInterval: 0.03)
        }
        Thread.sleep(forTimeInterval: hold)
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(end.0 + 1), String(end.1)])
        Thread.sleep(forTimeInterval: 0.1)
        _ = try command("/usr/bin/xdotool", ["mouseup", "1"])
    }

    /// The app's main window on screen: x, y, width, height.
    func windowBounds() throws -> [Int] {
        let best = try appWindowFrames().max { $0.frame[2] * $0.frame[3] < $1.frame[2] * $1.frame[3] }
        guard let best, best.frame[2] > 0 else { throw LinuxUITestFailure(message: "Playhouse has no visible window") }
        return best.frame
    }

    /// Each visible X window of the app with its frame (`xWindowFrame`).
    func appWindowFrames() throws -> [(id: String, frame: [Int])] {
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil), as: UTF8.self)
            .split(separator: "\n").map(String.init)
        return try ids.map { ($0, try xWindowFrame($0)) }
    }

    /// The X window `id`'s own width and height, which `xdotool windowsize` sets. Unlike
    /// `xWindowFrame` it includes the shadow margin in _GTK_FRAME_EXTENTS, so resizing one side
    /// keeps the other only when it passes this size rather than the frame's.
    func xWindowSize(_ id: String) throws -> [Int] {
        var size: [String: Int] = [:]
        for line in String(decoding: try command("/usr/bin/xdotool", ["getwindowgeometry", "--shell", id]), as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: "=")
            if parts.count == 2 { size[String(parts[0])] = Int(parts[1]) }
        }
        return [try unwrap(size["WIDTH"], "window \(id)'s width"), try unwrap(size["HEIGHT"], "window \(id)'s height")]
    }

    /// The X window `id` on screen as a person sees it: x, y, width, height. Under a compositor
    /// (GNOME's mutter) GTK draws a window's shadow inside its X window and names that margin
    /// (left, right, top, bottom) in _GTK_FRAME_EXTENTS, so the window's content starts inside
    /// it, as `accessible-window.py` measures it. A window without one (any window under openbox
    /// without a compositor, and every popup) is its X geometry.
    func xWindowFrame(_ id: String) throws -> [Int] {
        let shape = String(decoding: try command("/usr/bin/env", ["LC_ALL=C", "/usr/bin/xwininfo", "-id", id], status: nil), as: UTF8.self)
        var values: [String: Int] = [:]
        for line in shape.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2 {
                values[parts[0].trimmingCharacters(in: .whitespaces)] = Int(parts[1].trimmingCharacters(in: .whitespaces))
            }
        }
        let extents = String(decoding: try command("/usr/bin/xprop", ["-id", id, "_GTK_FRAME_EXTENTS"], status: nil), as: UTF8.self)
        let margins = extents.split(separator: "=").dropFirst().first?
            .split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? []
        let (left, right, top, bottom) = margins.count == 4 ? (margins[0], margins[1], margins[2], margins[3]) : (0, 0, 0, 0)
        return [(values["Absolute upper-left X"] ?? 0) + left, (values["Absolute upper-left Y"] ?? 0) + top,
                (values["Width"] ?? 0) - left - right, (values["Height"] ?? 0) - top - bottom]
    }

    /// Scrolls the wheel over `anchor`: positive `clicks` scroll down, negative up.
    func scroll(over anchor: AccessibleElement, clicks: Int) throws {
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(anchor.midX), String(anchor.midY)])
        guard clicks != 0 else { return }
        _ = try command("/usr/bin/xdotool", ["click", "--repeat", String(abs(clicks)), "--delay", "30", clicks > 0 ? "5" : "4"])
    }

    /// Scrolls the wheel up over `anchor` until an element `id` shows, as a reader scrolling a
    /// transcript up to its earlier turns renders them.
    func scrollUp(over anchor: AccessibleElement, until id: String) throws -> AccessibleElement {
        try scroll(over: anchor, until: id, button: "4")
    }

    func scrollDown(over anchor: AccessibleElement, until id: String) throws -> AccessibleElement {
        try scroll(over: anchor, until: id, button: "5")
    }

    private func scroll(over anchor: AccessibleElement, until id: String, button: String) throws -> AccessibleElement {
        let bounds = anchor.bounds
        guard bounds.count == 4, bounds[2] > 0, bounds[3] > 0 else {
            throw LinuxUITestFailure(message: "Invalid screen bounds for \(anchor.name): \(anchor.bounds)")
        }
        _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(bounds[0] + bounds[2] / 2), String(bounds[1] + bounds[3] / 2)])
        for _ in 0..<20 {
            if let found = try query(id), found.bounds.count == 4, found.bounds[2] > 0, found.bounds[3] > 0 {
                return try waitFor(id)
            }
            _ = try command("/usr/bin/xdotool", ["click", button])
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try waitFor(id)
    }

    /// Presses keys by X keysym chord, such as `ctrl+a`, `Return` or `Escape`.
    func keys(_ keys: String...) throws {
        _ = try command("/usr/bin/xdotool", ["key", "--clearmodifiers"] + keys)
    }

    /// Types text into the focused control, as XCUITest's `typeText`.
    func type(_ text: String) throws {
        _ = try command("/usr/bin/xdotool", ["type", "--clearmodifiers", "--delay", "12", text])
    }

    /// Clicks a text control, selects its contents and replaces them with `text`.
    func replaceText(in element: AccessibleElement, with text: String) throws {
        try click(element)
        try keys("ctrl+a")
        if text.isEmpty { try keys("BackSpace") } else { try type(text) }
    }

    var clipboard: String {
        get throws { String(decoding: try command("/usr/bin/xclip", ["-selection", "clipboard", "-out"], status: nil), as: UTF8.self) }
    }

    /// xclip stays running to serve the selection (holding any output pipe open), so it is
    /// started and left to it rather than run through `command`, which waits for its output.
    func setClipboard(_ text: String) throws {
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xclip")
        process.arguments = ["-selection", "clipboard", "-in"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        input.fileHandleForWriting.write(Data(text.utf8))
        try input.fileHandleForWriting.close()
        Thread.sleep(forTimeInterval: 0.3)
    }

    // MARK: - Evidence

    func attach(_ name: String, elementID: String? = nil, windowID: String? = nil) throws {
        // CI's artifact upload rejects a file name containing any of these, which the macOS
        // screenshot names (written as sentences) may hold.
        let fileName = String(name.map { "\":<>|*?\r\n/\\".contains($0) ? "-" : $0 })
        var arguments = [
            "\(scripts)/accessible-window.py", String(app.processIdentifier),
            "--capture", artifacts.appendingPathComponent(fileName + ".png").path,
        ]
        if let elementID { arguments += ["--id", elementID] }
        if let windowID { arguments += ["--capture-window", windowID] }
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

/// One `accessible-window.py --serve` process that answers a case's accessibility reads. A case
/// reads the tree hundreds of times, and starting Python, importing GTK's bindings and connecting
/// to the accessibility bus for each read cost more than a read itself on a loaded host.
final class LinuxAccessibilityReader {
    private let script: String
    private var process: Process?
    private var requests: FileHandle?
    private var answers: FileHandle?
    private var buffered = Data()
    /// Reads share one pipe, so a read from another thread (a case's background CLI work) waits.
    private let lock = NSLock()

    init(script: String) { self.script = script }

    /// Runs the script with `arguments`, as `python3 script arguments...` would: its exit status,
    /// standard output and standard error.
    func read(_ arguments: [String]) throws -> (Int32, Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        if process?.isRunning != true { try start() }
        guard let requests, let answers else { throw LinuxUITestFailure(message: "The accessibility reader did not start") }
        do {
            try requests.write(contentsOf: try JSONEncoder().encode(arguments) + Data("\n".utf8))
            while !buffered.contains(UInt8(ascii: "\n")) {
                let chunk = answers.availableData
                guard !chunk.isEmpty else { throw LinuxUITestFailure(message: "The accessibility reader exited") }
                buffered.append(chunk)
            }
        } catch {
            stop()
            throw error
        }
        let end = buffered.firstIndex(of: UInt8(ascii: "\n"))!
        let line = buffered[..<end]
        buffered = Data(buffered[buffered.index(after: end)...])
        struct Answer: Decodable { let status: Int32; let stdout: String; let stderr: String }
        let answer = try JSONDecoder().decode(Answer.self, from: line)
        return (answer.status, Data(answer.stdout.utf8), Data(answer.stderr.utf8))
    }

    private func start() throws {
        stop()
        // A reader that died fails the write to it, instead of the signal ending the runner. The
        // CLI and daemon the runner starts ignore SIGPIPE themselves already.
        signal(SIGPIPE, SIG_IGN)
        let process = Process()
        let requests = Pipe()
        let answers = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script, "--serve"]
        process.standardInput = requests
        process.standardOutput = answers
        try process.run()
        self.process = process
        self.requests = requests.fileHandleForWriting
        self.answers = answers.fileHandleForReading
    }

    /// Closing its input ends the reader; the runner exiting closes it too.
    private func stop() {
        try? requests?.close()
        process?.waitUntilExit()
        process = nil
        requests = nil
        answers = nil
        buffered = Data()
    }

    deinit { stop() }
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
    /// Every file of cases contributes one table; `LinuxUICaseTables.swift` lists them.
    static func registry() throws -> [String: LinuxUICase] {
        var registry: [String: LinuxUICase] = [:]
        for table in LinuxUIFixture.caseTables {
            for (name, body) in table {
                guard registry.updateValue(body, forKey: name) == nil else {
                    throw LinuxUITestFailure(message: "Linux UI case \(name) is registered twice")
                }
            }
        }
        return registry
    }

    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            if args == ["--list"] {
                print(try registry().keys.sorted().joined(separator: "\n"))
                return
            }
            guard args.count == 6 else {
                throw LinuxUITestFailure(message: "Pass the case, GUI binary, CLI binary, Linux scripts, fixture repository, and artifact directory")
            }
            guard let body = try registry()[args[0]] else {
                throw LinuxUITestFailure(message: "Unknown Linux UI case \(args[0])")
            }
            let fixture = try LinuxUIFixture(
                appPath: args[1], cliPath: args[2], scripts: args[3], workspace: args[4],
                artifacts: URL(fileURLWithPath: args[5], isDirectory: true)
            )
            try body(fixture)
            try fixture.assertNoGTKSizeWarnings()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
