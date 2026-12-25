import Foundation
#if canImport(Glibc)
import Glibc
#endif

/// Linux versions of the macOS suite's shared helpers (PlayhouseUITestSupport*.swift), under
/// the same names, so a ported case reads like the case it ports.
extension LinuxUIFixture {
    var pluginsFolder: URL { dataDirectory.appendingPathComponent("plugins", isDirectory: true) }

    // MARK: - Store reads

    func tasksFromBoardList() throws -> [[String: Any]] {
        guard let tasks = try cli(["board", "list"])["tasks"] as? [[String: Any]] else {
            throw LinuxUITestFailure(message: "board list returned no tasks array")
        }
        return tasks
    }

    func taskRecord(named title: String) throws -> [String: Any]? {
        try tasksFromBoardList().first { $0["title"] as? String == title }
    }

    func taskRecord(id: String) throws -> [String: Any]? {
        try runCLI(["task", "get", id])["result"] as? [String: Any]
    }

    func taskID(named title: String) throws -> String {
        guard let id = try taskRecord(named: title)?["id"] as? String else {
            throw LinuxUITestFailure(message: "No task named \(title) exists in the real store")
        }
        return id
    }

    func createTaskFixture(title: String, roots: [String]) throws {
        var arguments = ["task", "create", "--title", title, "--prompt", Self.fixtureTaskPrompt]
        for root in roots { arguments += ["--root", root] }
        try assert(try cli(arguments)["title"] as? String == title, "The created fixture task has another title")
    }

    func waitForStatus(_ taskID: String, _ status: String, timeout: Duration = .seconds(30)) throws {
        try waitUntil(timeout: timeout, "Task \(taskID) never reached \(status)") {
            try taskRecord(id: taskID)?["status"] as? String == status
        }
    }

    func assertCLIError(_ response: [String: Any], code: String, _ message: String = "") throws {
        let actual = (response["error"] as? [String: Any])?["code"] as? String
        try assert(response["ok"] as? Bool == false && actual == code,
                   "Expected CLI error \(code), got \(String(describing: actual)) \(message): \(response)")
    }

    func diagnosticEvents() throws -> [[String: Any]] {
        try jsonLines(dataDirectory.appendingPathComponent("Diagnostics.jsonl"))
    }

    func jsonLines(_ url: URL) throws -> [[String: Any]] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
        }
    }

    func noTurnIsRunning() throws -> Bool {
        guard let runtime = try? cli(["conversation", "runtime"]) else { return false }
        let paused = try query("pause-response-button")
        return (runtime["activeThreadIDs"] as? [String] ?? []).isEmpty && paused == nil
    }

    func realPath(_ url: URL) -> String { url.resolvingSymlinksInPath().path }

    // MARK: - Git

    func runGit(_ repository: URL, _ arguments: String...) throws {
        _ = try runGitOutput(repository, arguments)
    }

    func runGitOutput(_ repository: URL, _ arguments: String...) throws -> String {
        try runGitOutput(repository, arguments)
    }

    func runGitOutput(_ repository: URL, _ arguments: [String], environment: [String: String] = [:]) throws -> String {
        let merged = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let data = try command("/usr/bin/git", ["-C", repository.path] + arguments, environment: merged)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Provider fixtures

    /// The shared Codex fixture the suite installs, starting from an empty history and no holds.
    func makeCodexFixture(emptyQuestions: Bool, nonblocking: Bool = false) throws -> URL {
        let executable = fixture.root.appendingPathComponent(
            emptyQuestions ? "codex-fixture-empty" : (nonblocking ? "codex-fixture-nonblocking" : "codex-fixture-ui"))
        try assert(FileManager.default.isExecutableFile(atPath: executable.path), "The prepared Codex fixture is missing")
        for suffix in [".history", ".hold-release", ".outcome-hold", ".turn-active", ".turn-release"] {
            try? FileManager.default.removeItem(at: URL(fileURLWithPath: executable.path + suffix))
        }
        return executable
    }

    /// A Codex fixture installed under `name`, whose behavior the fixture reads from its name.
    func codexFixture(named name: String) -> URL { fixture.root.appendingPathComponent(name) }

    func copyFixtureFile(at source: URL, to destination: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
        try manager.copyItem(at: source, to: destination)
        let sourceFolder = source.deletingLastPathComponent()
        let destinationFolder = destination.deletingLastPathComponent()
        guard sourceFolder.standardizedFileURL != destinationFolder.standardizedFileURL else { return }
        for companion in try manager.contentsOfDirectory(at: sourceFolder, includingPropertiesForKeys: nil)
            where companion.pathExtension == "py" && companion.lastPathComponent.contains("_fixture_") {
            let target = destinationFolder.appendingPathComponent(companion.lastPathComponent)
            if !manager.fileExists(atPath: target.path) { try manager.copyItem(at: companion, to: target) }
        }
    }

    /// Copies the Claude Code fixture into the case's data directory under `name` and makes the
    /// app's turns use it. Call before `launchApp`.
    @discardableResult
    func installClaudeFixtureExecutable(named name: String) throws -> URL {
        let executable = dataDirectory.appendingPathComponent(name)
        try copyFixtureFile(at: fixture.root.appendingPathComponent("claude-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Claude Code protocol fixture (v1).\n".utf8).write(
            to: dataDirectory.appendingPathComponent(".playhouse-claude-fixture-owner"))
        claudeFixtureExecutable = executable.path
        return executable
    }

    func installClaudeFixture(named name: String) throws -> [String: String] {
        ["PLAYHOUSE_E2E_CLAUDE_EXECUTABLE": try installClaudeFixtureExecutable(named: name).path]
    }

    /// Copies the Codex fixture into the case's data directory under `name` and makes the app's
    /// turns use it. Call before `launchApp`.
    @discardableResult
    func installCodexFixtureExecutable(named name: String) throws -> URL {
        let executable = dataDirectory.appendingPathComponent(name)
        try copyFixtureFile(at: fixture.root.appendingPathComponent("codex-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this Codex protocol fixture (v1).\n".utf8).write(
            to: dataDirectory.appendingPathComponent(".playhouse-codex-fixture-owner"))
        codexFixtureExecutable = executable.path
        return executable
    }

    func installOpenCodeFixture(named name: String) throws -> [String: String] {
        let executable = dataDirectory.appendingPathComponent(name)
        try copyFixtureFile(at: fixture.root.appendingPathComponent("opencode-fixture-ui"), to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("Playhouse test owns this OpenCode protocol fixture (v1).\n".utf8).write(
            to: dataDirectory.appendingPathComponent(".playhouse-opencode-fixture-owner"))
        openCodeFixtureExecutable = executable.path
        return ["PLAYHOUSE_E2E_OPENCODE_EXECUTABLE": executable.path]
    }

    func writeInstalledPlugin(_ id: String, source: String?, placement: String = "composerActions",
                              presentation: String = "popover", name: String? = nil,
                              icon: String = "puzzlepiece.extension", commands: [[String: Any]]? = nil,
                              extra: [String: Any] = [:]) throws {
        let folder = pluginsFolder.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var manifest: [String: Any] = [
            "id": id, "name": name ?? id.split(separator: "-").map { $0.capitalized }.joined(separator: " "),
            "icon": icon, "placement": placement, "presentation": presentation,
        ]
        if let commands { manifest["commands"] = commands }
        manifest.merge(extra) { _, new in new }
        try JSONSerialization.data(withJSONObject: manifest).write(to: folder.appendingPathComponent("plugin.json"))
        if let source { try source.write(to: folder.appendingPathComponent("index.js"), atomically: true, encoding: .utf8) }
    }

    /// Whether another process (the daemon's running turn) holds the task's conversation-turn
    /// record lock, read with F_GETLK as the macOS suite's `ConversationTurnLockBarrier` does.
    func conversationTurnLockIsHeld(taskID: String) -> Bool {
        let lock = dataDirectory.appendingPathComponent("conversation-turn-locks/\(taskID).lock").path
        let probe = open(lock, O_RDWR | O_CLOEXEC)
        guard probe >= 0 else { return false }
        defer { close(probe) }
        var record = flock()
        record.l_type = Int16(F_WRLCK)
        record.l_whence = Int16(SEEK_SET)
        guard fcntl(probe, F_GETLK, &record) == 0 else { return true }
        return record.l_type != Int16(F_UNLCK)
    }

    // MARK: - Board and tasks

    /// The task's card on the board, by its stable identifier.
    func taskCard(named title: String, timeout: Duration = .seconds(10)) throws -> AccessibleElement {
        let id = try taskID(named: title)
        return try waitFor("task-card-\(id)", timeout: timeout) { $0.name == title || $0.label.contains(title) }
    }

    func backToBoardIfNeeded() throws {
        if try query("board-title") == nil, let back = try query("back-to-board-button") {
            try click(back)
            _ = try waitFor("board-title")
        }
    }

    func openTask(named title: String) throws {
        try backToBoardIfNeeded()
        let id = try taskID(named: title)
        let card = try waitFor("task-card-\(id)")
        let target = try query("task-title-\(id)") ?? card
        try click(target)
        // Opening a conversation re-lays out the whole task view once per state its load sets
        // (measured 14 s of main-thread time for a four-message transcript in the debug build),
        // and the accessibility tree can't be read meanwhile.
        _ = try waitFor("task-view-title", timeout: .seconds(40))
        try waitForConversationLoad()
    }

    func openTask(id: String) throws {
        try backToBoardIfNeeded()
        let card = try waitFor("task-card-\(id)")
        try click(try query("task-title-\(id)") ?? card)
        _ = try waitFor("task-view-title", timeout: .seconds(40))
        try waitForConversationLoad()
    }

    func waitForConversationLoad() throws {
        try waitUntil(timeout: .seconds(15), "The opened conversation's history should finish loading") {
            guard let transcript = try query("conversation-scroll-view") else { return false }
            return transcript.value != "Loading conversation history"
        }
    }

    func assertTaskVisible(_ title: String, inColumn status: String) throws {
        try backToBoardIfNeeded()
        // A running task's card and column text carry a live elapsed timer, so this polls for the
        // card inside the column rather than waiting for either element's text to settle.
        let columnID = "column-\(status.lowercased().replacingOccurrences(of: " ", with: "-"))"
        let id = try taskID(named: title)
        try waitUntil(timeout: .seconds(8), "\(title) is not in \(status)") {
            guard let column = try query(columnID), column.width > 0,
                  let card = try query("task-card-\(id)"), card.width > 0 else { return false }
            return card.midX >= column.left && card.midX <= column.right
        }
    }

    func openNewTaskConversation() throws {
        try click(waitFor("new-task-button"))
        _ = try waitFor("empty-conversation")
        try assert(try query("conversation-repository-search") == nil, "A new conversation should keep its repository picker closed")
        let composer = try waitFor("message-composer")
        // The composer takes the keyboard as the conversation opens.
        var composerPath = composer.accessibilityPath
        try waitUntil(timeout: .seconds(10), "The chat composer should receive keyboard input immediately.") {
            if let path = composerPath, try self.isFocused("message-composer", atPath: path) { return true }
            composerPath = try self.query("message-composer")?.accessibilityPath
            guard let path = composerPath else { return false }
            return try self.isFocused("message-composer", atPath: path)
        }
        // The key and its BackSpace go in one burst, inside the draft's 750 ms autosave debounce: a
        // slow accessibility read between them let the runner save "x" (and title the task), so
        // the new task was no longer empty and Back kept it.
        try keys("x", "BackSpace")
        _ = try waitFor("message-composer") { $0.label.isEmpty }
        try assert(try query("create-task-button") == nil, "Direct creation should not show the New Task sheet")
    }

    func chooseRepositorySuggestion(_ name: String) throws {
        if try query("conversation-repository-search") == nil {
            try click(waitFor("add-conversation-repository-button"))
        }
        let search = try waitFor("conversation-repository-search")
        try replaceText(in: search, with: name)
        try click(waitFor("conversation-repository-suggestion-\(name)"))
        _ = try waitFor("conversation-repository-badge-\(name)")
    }

    func closeConversationRepositoryPicker() throws {
        guard try query("conversation-repository-search") != nil else { return }
        try click(waitFor("add-conversation-repository-button"))
        try waitForAbsence("conversation-repository-search")
    }

    func setConversationRepositoryField(_ repository: String, field: String, value: String) throws {
        try click(waitFor("conversation-repository-badge-\(repository)"))
        try click(waitFor("conversation-repository-\(field)-edit"))
        try replaceText(in: waitFor("conversation-repository-\(field)"), with: value)
        try click(waitFor("conversation-repository-\(field)-save"))
        let key = field == "branch" ? "branch" : (field == "branch-from" ? "branchFrom" : "mergeTarget")
        try waitUntil("The conversation should persist the edited \(field) value") {
            guard let records = try tasksFromBoardList().first?["repositoryWorktrees"] as? [[String: Any]],
                  let record = records.first(where: { ($0["repositoryPath"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } == repository })
            else { return false }
            return record[key] as? String == value
        }
        try waitForAbsence("conversation-repository-\(field)")
        try keys("Escape")
        try waitForAbsence("conversation-repository-\(field)-edit")
    }

    func saveNewTaskPromptAndReturnToBoard(_ title: String, prompt: String? = nil) throws {
        try click(waitFor("message-composer", timeout: .seconds(15)))
        try type(prompt ?? title)
        try click(waitFor("back-to-board-button"))
        _ = try waitFor("board-title")
        guard let id = try tasksFromBoardList().first?["id"] as? String else {
            throw LinuxUITestFailure(message: "The created task should remain in Backlog after saving its prompt")
        }
        try cli(["task", "rename", id, "--title", title])
        _ = try waitFor("task-card-\(id)") { $0.name == title }
    }

    /// Types into the composer and sends, or continues a task that waits on a response.
    func sendFromComposer(_ text: String) throws {
        let composer = try waitFor("message-composer", timeout: .seconds(15))
        try waitForConversationLoad()
        try click(composer)
        try type(text)
        if let send = try? waitFor("send-message-button", timeout: .seconds(3)) {
            try click(send)
        } else {
            try click(waitFor("continue-response-button"))
        }
    }

    /// Selects a question option by its visible label, as a reader clicks it.
    func selectQuestionOption(_ label: String) throws {
        let option = try waitFor("ai-question-option-*", containing: label)
        try click(option)
        try waitUntil(timeout: .seconds(3), "Clicking the question option should select it: \(label)") {
            try query("ai-question-option-*", containing: label)?.value == "selected"
        }
    }

    /// Drags a task card onto the Done drawer at the board's trailing edge.
    func dragTaskToDone(_ card: AccessibleElement) throws {
        _ = try waitFor("board-columns-scroll-view")
        _ = try waitFor("task-done-drop-target")
        // The drawer's tab slides open once the drag begins, centered 48 pixels in from the
        // window's trailing edge, as the macOS helper drops it.
        let window = try windowBounds()
        try drag(from: (card.midX, card.midY), to: (window[0] + window[2] - 48, window[1] + window[3] / 2), press: 0.5, hold: 1.5)
    }

    func moveTaskToDone(_ title: String) throws {
        try dragTaskToDone(taskCard(named: title))
        let id = try taskID(named: title)
        try waitUntil(timeout: .seconds(15), "Dropping \(title) on Done should persist its Done status") {
            try taskRecord(id: id)?["status"] as? String == "Done"
        }
    }

    func moveTaskToDone(taskID: String) throws {
        try dragTaskToDone(waitFor("task-card-\(taskID)"))
        try waitUntil(timeout: .seconds(15), "Dropping task \(taskID) on Done should persist its Done status") {
            try taskRecord(id: taskID)?["status"] as? String == "Done"
        }
    }

    func assertTaskArchived(_ title: String) throws {
        let id = try taskID(named: title)
        try click(waitFor("done-archive-button"))
        _ = try waitFor("done-archive-task-\(id)")
        try click(waitFor("close-done-archive-button"))
    }

    func assertOrderedRoots(_ paths: [String]) throws {
        let title = try waitFor("task-view-title")
        let task = try taskRecord(named: title.label)
        let repositories = (task?["repositoryWorktrees"] as? [[String: Any]] ?? []).compactMap { $0["worktreePath"] as? String }
        let contextFolders = paths.filter { !repositories.contains($0) }
        guard !contextFolders.isEmpty else {
            try assert(try query("working-folders-summary") == nil, "Repository worktrees should not repeat as working folders")
            return
        }
        let summary = try waitFor("working-folders-summary")
        let text = [summary.name, summary.value ?? "", summary.text ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        var searchStart = text.startIndex
        for path in contextFolders {
            try assert(text.components(separatedBy: path).count - 1 == 1, "Folder selection should contain \(path) once: \(text)")
            guard let range = text.range(of: path, range: searchStart..<text.endIndex) else {
                throw LinuxUITestFailure(message: "Folders are missing or out of order: \(text)")
            }
            searchStart = range.upperBound
        }
    }

    /// Answers the plain Codex fixture's question form and reports the task's outcome, as the
    /// macOS suite's helper of the same name does.
    func completeCurrentTaskWithFixtureAnswers(taskTitle: String, prompt: String = "Complete this task.",
                                               reportCompletedOutcome: Bool = true, expectedFinalStatus: String? = nil,
                                               settleTimeout: Duration = .seconds(20),
                                               whileTurnHeld: (() throws -> Void)? = nil) throws {
        let id = try taskID(named: taskTitle)
        guard let executable = codexFixtureExecutable else {
            throw LinuxUITestFailure(message: "The task fixture has no Codex executable")
        }
        let hold = URL(fileURLWithPath: executable + ".outcome-hold")
        let active = URL(fileURLWithPath: executable + ".outcome-active")
        let release = URL(fileURLWithPath: executable + ".outcome-release")
        try? FileManager.default.removeItem(at: active)
        try? FileManager.default.removeItem(at: release)
        // The fixture waits this long for the release; the steps a case takes while the turn is
        // held read GTK's accessibility tree, slower than XCUITest's 30-second budget allows, and
        // the auto-PR case's held steps took over 180 seconds on a loaded runner. A release ends
        // the hold at once, so the limit only bounds a case that never releases.
        try Data("360".utf8).write(to: hold, options: .atomic)
        defer {
            try? "Release the answered fixture turn.\n".write(to: release, atomically: true, encoding: .utf8)
            _ = try? waitUntil { !FileManager.default.fileExists(atPath: active.path) }
            for url in [hold, active, release] { try? FileManager.default.removeItem(at: url) }
        }
        try click(waitFor("message-composer"))
        try type(prompt)
        try click(waitFor("send-message-button") { $0.enabled })
        _ = try waitFor("ai-question-form-title", timeout: .seconds(20))
        try selectQuestionOption("Blue")
        try click(waitFor("ai-question-answer-token"))
        try type("fixture-secret")
        try click(waitFor("submit-ai-answers-button") { $0.enabled })
        try waitUntil(timeout: .seconds(20), "The fixture should hold after receiving answers") {
            FileManager.default.fileExists(atPath: active.path)
        }
        try whileTurnHeld?()
        if reportCompletedOutcome {
            try waitForStatus(id, "In Progress", timeout: .seconds(10))
            try assert(try cli(["task", "outcome", id, "completed"])["outcome"] as? String == "completed", "The outcome was not recorded")
        }
        try "Release the answered fixture turn.\n".write(to: release, atomically: true, encoding: .utf8)
        _ = try waitFor("assistant-message-*", containing: "Answers received: Blue / fixture-secret.", timeout: .seconds(20))
        let expected = expectedFinalStatus ?? (reportCompletedOutcome ? "Review" : "Waiting Response")
        try waitForStatus(id, expected, timeout: settleTimeout)
        if expected == "Review" {
            try waitUntil(timeout: settleTimeout, "The completed turn should release its conversation-turn lock") {
                !conversationTurnLockIsHeld(taskID: id)
            }
        }
    }
}

// MARK: - CLI processes, record-lock barriers and small readers (macOS PlayhouseUITestSupport03/04)

struct RunningCLIProcess {
    let process: Process
    let stdout: Pipe
    let stderr: Pipe
}

/// Holds a POSIX record lock the product's processes use (fcntl F_SETLK) until released, as the
/// macOS suite's `TaskStoreWriteLockBarrier` and `RepositoryAllocationLockBarrier` do.
final class LinuxRecordLockBarrier {
    private var descriptor: Int32

    init(path: String) throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
        descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, mode_t(0o600))
        guard descriptor >= 0 else { throw LinuxUITestFailure(message: "Could not open the lock \(path): errno \(errno)") }
        var record = flock()
        record.l_type = Int16(F_WRLCK)
        record.l_whence = Int16(SEEK_SET)
        guard fcntl(descriptor, F_SETLK, &record) == 0 else {
            let code = errno
            close(descriptor)
            descriptor = -1
            throw LinuxUITestFailure(message: "Could not hold the lock \(path): errno \(code)")
        }
    }

    /// The shared task-store write lock.
    static func taskStoreWrite(dataDirectory: URL) throws -> LinuxRecordLockBarrier {
        try LinuxRecordLockBarrier(path: dataDirectory.appendingPathComponent("store-write.lock").path)
    }

    /// The repository allocation lock, named by the FNV-1a hash of the canonical repository path.
    static func repositoryAllocation(dataDirectory: URL, repositoryURL: URL) throws -> LinuxRecordLockBarrier {
        let canonicalPath = repositoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        var hash: UInt64 = 14695981039346656037
        for byte in canonicalPath.utf8 { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        let hex = String(hash, radix: 16)
        let name = String(repeating: "0", count: max(0, 16 - hex.count)) + hex + ".lock"
        return try LinuxRecordLockBarrier(path: dataDirectory
            .appendingPathComponent("repository-allocation-locks/\(name)").path)
    }

    func release() throws {
        guard descriptor >= 0 else { return }
        var record = flock()
        record.l_type = Int16(F_UNLCK)
        record.l_whence = Int16(SEEK_SET)
        _ = fcntl(descriptor, F_SETLK, &record)
        close(descriptor)
        descriptor = -1
    }

    deinit { try? release() }
}

extension LinuxUIFixture {
    /// Starts the CLI without waiting, with the same environment as `runCLI`.
    func startCLIProcess(_ arguments: [String], extraEnvironment: [String: String] = [:]) throws -> RunningCLIProcess {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cliPath)
        process.arguments = arguments
        process.environment = baseEnvironment(extraEnvironment)
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        return RunningCLIProcess(process: process, stdout: stdout, stderr: stderr)
    }

    /// Waits for a started CLI and returns its last JSON line, checking the exit status unless nil.
    func finishCLIProcess(_ running: RunningCLIProcess, expectedStatus: Int32? = 0) throws -> [String: Any] {
        let output = String(decoding: running.stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorOutput = String(decoding: running.stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        running.process.waitUntilExit()
        if let expectedStatus, running.process.terminationStatus != expectedStatus {
            throw LinuxUITestFailure(message: "CLI exited \(running.process.terminationStatus), expected \(expectedStatus): \(output) \(errorOutput)")
        }
        guard let line = output.split(whereSeparator: \.isNewline).last,
              let response = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            throw LinuxUITestFailure(message: "CLI returned no JSON response: \(output) \(errorOutput)")
        }
        try assert(response["version"] as? Int == 1, "The CLI response has bridge version 1: \(response)")
        return response
    }

    func repositoryRecord(taskID: String, repositoryPath: String) throws -> [String: Any]? {
        guard let task = try taskRecord(id: taskID),
              let repositories = task["repositoryWorktrees"] as? [[String: Any]] else { return nil }
        return repositories.first { ($0["repositoryPath"] as? String) == repositoryPath }
    }

    /// Clicks the card's title, which must lie inside the visible card, as the macOS helper does.
    func clickTaskCardTitle(taskID: String) throws {
        let card = try waitFor("task-card-\(taskID.uppercased())")
        let title = try waitFor("task-title-\(taskID.uppercased())")
        try assert(title.midX >= card.left && title.midX <= card.right && title.midY >= card.top && title.midY <= card.bottom,
                   "Task card title must lie inside the visible card.")
        try click(title)
    }

    /// The element's text or name, else its value, as the macOS `accessibleLabelOrValue`.
    func accessibleLabelOrValue(of element: AccessibleElement?) -> String {
        guard let element else { return "" }
        if !element.label.isEmpty { return element.label }
        return element.value ?? ""
    }

    func openScheduledTasksPopover() throws {
        let entry = try waitFor("plugin-entry-scheduled-tasks")
        try click(entry)
        let surface = try waitFor("plugin-surface-scheduled-tasks")
        try assert(entry.right <= surface.left + 1,
                   "The popover opens beside the sidebar button, not over the board: \(surface.bounds) vs \(entry.bounds).")
    }

    /// The frames the app's performance log recorded (`LinuxPerfLog`, with PLAYHOUSE_LINUX_PERF set
    /// to `url` and PLAYHOUSE_LINUX_PERF_WATCH naming the controls to follow): for each painted
    /// frame, the watched controls it showed first, whether it drew a popup, and the marks the app
    /// made since the frame before.
    func paintedFrames(_ url: URL) -> [PaintedFrame] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var frames: [PaintedFrame] = []
        var pending = PaintedFrame()
        var lastRender: Substring?
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count > 2 else { continue }
            switch fields[0] {
            case "map": pending.shown.append(String(fields[2]))
            case "mark": pending.marks.append(String(fields[2]))
            case "render":
                // A frame writes its window's line, then its popup's, with one timestamp.
                if fields[1] == lastRender, !frames.isEmpty {
                    frames[frames.count - 1].popup = frames[frames.count - 1].popup || fields[2] == "popup"
                } else {
                    pending.popup = fields[2] == "popup"
                    frames.append(pending)
                    pending = PaintedFrame()
                    lastRender = fields[1]
                }
            default: break
            }
        }
        return frames
    }

    /// The marks the app made in its performance log (`LinuxPerfLog.mark`), in order.
    func perfMarks(_ url: URL) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ")
            return fields.count > 2 && fields[0] == "mark" ? String(fields[2]) : nil
        }
    }

    struct PaintedFrame {
        var shown: [String] = []
        var marks: [String] = []
        var popup = false
    }

    func scheduleISO(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    func scheduleDate(_ text: String?) -> Date? {
        text.flatMap { ISO8601DateFormatter().date(from: $0) }
    }
}

// MARK: - Streamed CLI events, turn reservations and Git barriers (macOS PlayhouseUITestInfrastructure)

extension LinuxUIFixture {
    /// The final JSON response of a background CLI call and the streamed events before it.
    func finishCLIProcessCapturingEvents(_ running: RunningCLIProcess, expectedStatus: Int32? = 0) throws
        -> (response: [String: Any], events: [[String: Any]]) {
        final class Box: @unchecked Sendable { var data = Data() }
        let errors = Box()
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errors.data = running.stderr.fileHandleForReading.readDataToEndOfFile()
            drained.signal()
        }
        let output = String(decoding: running.stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        drained.wait()
        running.process.waitUntilExit()
        let errorOutput = String(decoding: errors.data, as: UTF8.self)
        if let expectedStatus, running.process.terminationStatus != expectedStatus {
            throw LinuxUITestFailure(message: "CLI exited \(running.process.terminationStatus), expected \(expectedStatus): \(output) \(errorOutput)")
        }
        let lines = output.split(whereSeparator: \.isNewline)
        guard let last = lines.last,
              let response = try JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any] else {
            throw LinuxUITestFailure(message: "CLI returned no JSON response: \(output) \(errorOutput)")
        }
        try assert(response["version"] as? Int == 1, "The CLI response has no version 1: \(response)")
        let events = lines.dropLast().compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        return (response, events)
    }

    /// Whether the task's saved repository `repositoryPath` reaches `expected` for `key` in time.
    func waitForRepositoryValue(taskID: String, repositoryPath: String, key: String, expected: String,
                                timeout: Duration = .seconds(10)) -> Bool {
        (try? waitUntil(timeout: timeout, "Repository \(key) never became \(expected)") {
            (try? repositoryRecord(taskID: taskID, repositoryPath: repositoryPath))??[key] as? String == expected
        }) == true
    }
}

/// Holds the task's conversation-turn record lock as a running turn in another process would,
/// as the macOS suite's `ConversationTurnLockBarrier`.
final class ConversationTurnLockBarrier {
    private var descriptor: Int32

    init(dataDirectory: URL, taskID: String) throws {
        let directory = dataDirectory.appendingPathComponent("conversation-turn-locks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        descriptor = open(directory.appendingPathComponent("\(taskID).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LinuxUITestFailure(message: "Could not open the conversation-turn lock: \(errno)") }
        var record = flock()
        record.l_type = Int16(F_WRLCK)
        record.l_whence = Int16(SEEK_SET)
        guard fcntl(descriptor, F_SETLK, &record) == 0 else {
            let code = errno
            close(descriptor)
            descriptor = -1
            throw LinuxUITestFailure(message: "Could not take the conversation-turn lock: \(code)")
        }
    }

    func release() throws {
        guard descriptor >= 0 else { return }
        var record = flock()
        record.l_type = Int16(F_UNLCK)
        record.l_whence = Int16(SEEK_SET)
        guard fcntl(descriptor, F_SETLK, &record) == 0 else {
            throw LinuxUITestFailure(message: "Could not release the conversation-turn lock: \(errno)")
        }
        close(descriptor)
        descriptor = -1
    }

    deinit { try? release() }
}

/// Takes a task's conversation-turn reservation as soon as the process holding it lets go, as
/// the macOS suite's `ConversationTurnLockWaiter`: a thread already blocked on it (F_SETLKW) is
/// woken when the holder dies and takes it, long before a daemon the app starts next can see the
/// reservation free.
final class ConversationTurnLockWaiter: @unchecked Sendable {
    private let descriptor: Int32
    private let acquired = DispatchSemaphore(value: 0)
    private var held = false
    private var closed = false

    init(dataDirectory: URL, taskID: String) throws {
        let directory = dataDirectory.appendingPathComponent("conversation-turn-locks", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        descriptor = open(directory.appendingPathComponent("\(taskID).lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw LinuxUITestFailure(message: "Could not open the conversation-turn lock: \(errno)") }
        let descriptor = descriptor
        let acquired = acquired
        Thread.detachNewThread {
            var record = flock()
            record.l_type = Int16(F_WRLCK)
            record.l_whence = Int16(SEEK_SET)
            while fcntl(descriptor, F_SETLKW, &record) != 0, errno == EINTR {}
            acquired.signal()
        }
    }

    /// Whether the lock came to this test within `timeout`.
    func waitUntilHeld(timeout: TimeInterval) -> Bool {
        if held { return true }
        held = acquired.wait(timeout: .now() + timeout) == .success
        return held
    }

    /// Lets go of the lock, or of the wait for it, closing the descriptor either way.
    func release() {
        guard !closed else { return }
        closed = true
        if held {
            var record = flock()
            record.l_type = Int16(F_UNLCK)
            record.l_whence = Int16(SEEK_SET)
            _ = fcntl(descriptor, F_SETLK, &record)
        }
        held = false
        close(descriptor)
    }

    deinit { release() }
}

/// Replaces a repository's `.git/config` with a FIFO, so the next Git process that reads it
/// blocks until `release()` writes the original contents, as the macOS `GitConfigReadBarrier`.
final class GitConfigReadBarrier {
    private let configURL: URL
    private let backupURL: URL
    private let contents: Data
    private var writerDescriptor: Int32 = -1
    private var isReleased = false

    init(repositoryURL: URL) throws {
        configURL = repositoryURL.appendingPathComponent(".git/config")
        backupURL = configURL.deletingLastPathComponent().appendingPathComponent("config.playhouse-test-\(UUID().uuidString)")
        let attributes = try FileManager.default.attributesOfItem(atPath: configURL.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw LinuxUITestFailure(message: "Expected an owned regular Git config at \(configURL.path)")
        }
        contents = try Data(contentsOf: configURL)
        try FileManager.default.moveItem(at: configURL, to: backupURL)
        guard mkfifo(configURL.path, 0o600) == 0 else {
            let code = errno
            try? FileManager.default.moveItem(at: backupURL, to: configURL)
            throw LinuxUITestFailure(message: "mkfifo failed: \(code)")
        }
    }

    func waitForReader(timeout: TimeInterval = 15) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let descriptor = open(configURL.path, O_WRONLY | O_NONBLOCK)
            if descriptor >= 0 { writerDescriptor = descriptor; return }
            guard errno == ENXIO else { throw LinuxUITestFailure(message: "Opening the config FIFO failed: \(errno)") }
            usleep(5_000)
        }
        throw LinuxUITestFailure(message: "Git did not open the owned config FIFO: \(configURL.path)")
    }

    func release() throws {
        guard !isReleased else { return }
        if writerDescriptor < 0, isFIFO(at: configURL) {
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                let descriptor = open(configURL.path, O_WRONLY | O_NONBLOCK)
                if descriptor >= 0 { writerDescriptor = descriptor; break }
                guard errno == ENXIO else { throw LinuxUITestFailure(message: "Opening the config FIFO failed: \(errno)") }
                usleep(5_000)
            }
        }
        if isFIFO(at: configURL) { try FileManager.default.removeItem(at: configURL) }
        if FileManager.default.fileExists(atPath: backupURL.path) {
            try FileManager.default.moveItem(at: backupURL, to: configURL)
        }
        guard writerDescriptor >= 0 else { isReleased = true; return }
        defer { close(writerDescriptor); writerDescriptor = -1 }
        try contents.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = write(writerDescriptor, base.advanced(by: offset), raw.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw LinuxUITestFailure(message: "Writing the config FIFO failed: \(errno)")
                }
                offset += written
            }
        }
        isReleased = true
    }

    deinit { try? release() }

    private func isFIFO(at url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFIFO
    }
}

// MARK: - Pull request fixtures and store seeders (macOS PlayhouseUITestSupport02/03)

extension LinuxUIFixture {
    /// The value, or a failure naming what was missing, as XCTUnwrap.
    func unwrap<T>(_ value: T?, _ what: String = "value") throws -> T {
        guard let value else { throw LinuxUITestFailure(message: "Missing \(what)") }
        return value
    }

    /// The fixture `gh`'s state, call logs and create counter, as the macOS helper of the same name.
    func makeGitHubStateFixture(expectedNumbers: [Int]) throws -> [String: String] {
        let directory = dataDirectory.appendingPathComponent("gh-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stateURL = directory.appendingPathComponent("state")
        try expectedNumbers.map { "\($0)=unmerged" }.joined(separator: "\n").appending("\n")
            .write(to: stateURL, atomically: true, encoding: .utf8)
        let startedDirectory = directory.appendingPathComponent("started", isDirectory: true)
        try FileManager.default.createDirectory(at: startedDirectory, withIntermediateDirectories: true)
        let ghDirectory = fixture.root.appendingPathComponent("gh-fixture", isDirectory: true)
        try assert(FileManager.default.isExecutableFile(atPath: ghDirectory.appendingPathComponent("gh").path),
                   "The prepared gh fixture is missing or not executable")
        let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        return [
            "PATH": "\(ghDirectory.path):\(inheritedPath)",
            "PLAYHOUSE_E2E_GH_STATE_PATH": stateURL.path,
            "PLAYHOUSE_E2E_GH_CALL_LOG": directory.appendingPathComponent("calls").path,
            "PLAYHOUSE_E2E_GH_CREATE_LOG": directory.appendingPathComponent("create-calls").path,
            "PLAYHOUSE_E2E_GH_DETECT_LOG": directory.appendingPathComponent("detect-calls").path,
            "PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH": directory.appendingPathComponent("fail-create-attempt").path,
            "PLAYHOUSE_E2E_GH_CREATE_FIRST_NUMBER": "501",
            "PLAYHOUSE_E2E_GH_STARTED_DIRECTORY": startedDirectory.path,
            "PLAYHOUSE_E2E_GH_EXPECTED_IDS": expectedNumbers.map(String.init).joined(separator: " "),
        ]
    }

    /// Compiles the task-store seeder `scripts/seed-task-pr-link.swift` into the case's data
    /// directory once, as the macOS runner precompiles it into the fixture root.
    private func taskPullRequestSeeder() throws -> String {
        let executable = dataDirectory.appendingPathComponent("seed-task-pr-link").path
        if FileManager.default.isExecutableFile(atPath: executable) { return executable }
        let repository = URL(fileURLWithPath: scripts).deletingLastPathComponent().deletingLastPathComponent()
        try command("/usr/bin/env", [
            "swiftc", "-parse-as-library", "-swift-version", "5", "-O",
            "-I", repository.appendingPathComponent("Vendor/GRDB.swift/Sources/GRDBSQLite").path,
            repository.appendingPathComponent("scripts/task-store-seeding.swift").path,
            repository.appendingPathComponent("scripts/seed-task-pr-link.swift").path,
            "-o", executable,
        ])
        return executable
    }

    /// Puts tasks in a board column directly, as a finished turn would, as the macOS `seedTaskStatus`.
    func seedTaskStatus(_ status: String, taskIDs: [String]) throws {
        let executable = dataDirectory.appendingPathComponent("seed-task-status").path
        if !FileManager.default.isExecutableFile(atPath: executable) {
            let repository = URL(fileURLWithPath: scripts).deletingLastPathComponent().deletingLastPathComponent()
            try command("/usr/bin/env", [
                "swiftc", "-parse-as-library", "-swift-version", "5", "-O",
                "-I", repository.appendingPathComponent("Vendor/GRDB.swift/Sources/GRDBSQLite").path,
                repository.appendingPathComponent("scripts/task-store-seeding.swift").path,
                repository.appendingPathComponent("scripts/seed-task-status.swift").path,
                "-o", executable,
            ])
        }
        let output = String(decoding: try command(executable, [dataDirectory.path, status] + taskIDs), as: UTF8.self)
        try assert(output.contains("as \(status)"), output)
    }

    func seedTaskPullRequest(taskID: String, number: Int, url: String, repositoryIndex: Int = 0) throws {
        var arguments = [dataDirectory.path, taskID, String(number), url]
        if repositoryIndex > 0 { arguments.append(String(repositoryIndex)) }
        let output = String(decoding: try command(try taskPullRequestSeeder(), arguments), as: UTF8.self)
        try assert(output.contains("Seeded linked PR #\(number)"), output)
    }

    func clearTaskProviderSession(taskID: String) throws {
        let output = String(decoding: try command(try taskPullRequestSeeder(), [dataDirectory.path, taskID, "--clear-provider-session"]), as: UTF8.self)
        try assert(output.contains("Cleared provider sessions"), output)
    }

    func setPullRequestMode(_ mode: String?, taskID: String) throws {
        _ = try runCLI(["plugin", "state", "--id", "pull-request-mode", "--key", taskID, "--value", mode.map { "\"\($0)\"" } ?? "null"])
    }

    /// Scrolls the board's columns sideways until `id` lies inside the visible board, as the
    /// macOS `revealOnBoard`, and returns the revealed element.
    @discardableResult
    func revealOnBoard(_ id: String, containing: String? = nil) throws -> AccessibleElement {
        let board = try waitFor("board-columns-scroll-view")
        var target = try waitFor(id, containing: containing)
        for _ in 0..<12 {
            if target.left >= board.left && target.right <= board.right { return target }
            // Buttons 6 and 7 are the horizontal wheel: left and right.
            let button = target.right > board.right ? "7" : "6"
            _ = try command("/usr/bin/xdotool", ["mousemove", "--sync", String(board.midX), String(board.top + 8),
                                                 "click", "--repeat", "3", "--delay", "30", button])
            Thread.sleep(forTimeInterval: 0.2)
            target = try waitFor(id, containing: containing)
        }
        try assert(target.left >= board.left && target.right <= board.right,
                   "\(id) should be scrolled into the visible board; control=\(target.bounds), board=\(board.bounds)")
        return target
    }
}

extension LinuxUIFixture {
    /// Picks `folder` in the GTK folder dialog the app opened, as the macOS `chooseFolder(in:folder:confirmationButton:)`
    /// does in its open panel: enters the path in the dialog's location field and confirms with its accept button.
    /// The path is pasted: the location field's inline completion swallows typed keystrokes.
    func chooseFolder(_ folder: URL, confirmationButton: String) throws {
        let accept = try waitFor("name:\(confirmationButton)", timeout: .seconds(10))
        try setClipboard(folder.standardizedFileURL.path + "/")
        try keys("ctrl+l")
        Thread.sleep(forTimeInterval: 0.3)
        try keys("ctrl+a", "ctrl+v")
        Thread.sleep(forTimeInterval: 1)
        try click(accept)
        try waitForAbsence("name:\(confirmationButton)", timeout: .seconds(10))
    }
}

extension LinuxUIFixture {
    /// Captures the screen region around `elements`, as the macOS `attachRegionScreenshot`.
    func attachRegionScreenshot(_ elements: [AccessibleElement], named name: String, padding: Int = 8) throws {
        guard let first = elements.first else { return }
        let left = elements.map(\.left).min() ?? first.left, top = elements.map(\.top).min() ?? first.top
        let right = elements.map(\.right).max() ?? first.right, bottom = elements.map(\.bottom).max() ?? first.bottom
        try attachScreenRegion([left - padding, top - padding, right - left + 2 * padding, bottom - top + 2 * padding], named: name)
    }

    /// Captures the screen rectangle `bounds` (x, y, width, height), such as a GTK menu's,
    /// popover's or tooltip's own window, which a capture of the main window leaves out.
    func attachScreenRegion(_ bounds: [Int], named name: String) throws {
        let url = artifacts.appendingPathComponent(name + ".png")
        let script = "import sys\nfrom PIL import ImageGrab\nx, y, w, h = map(int, sys.argv[2:6])\nImageGrab.grab(bbox=(max(0, x), max(0, y), x + w, y + h)).save(sys.argv[1])\n"
        _ = try command("/usr/bin/python3", ["-c", script, url.path] + bounds.map(String.init))
    }

    /// The bounds (x, y, width, height) of the app's popup window (a GTK popover's surface) that
    /// contains `element`, as the macOS `app.popovers.firstMatch.frame`. The surface includes
    /// GTK's popover shadow margin.
    func popoverWindowBounds(containing element: AccessibleElement) throws -> [Int]? {
        let main = try mainWindowID()
        let ids = String(decoding: try command("/usr/bin/xdotool", ["search", "--onlyvisible", "--pid", String(app.processIdentifier)], status: nil), as: UTF8.self)
            .split(separator: "\n").map(String.init).filter { $0 != main }
        for id in ids {
            let frame = try xWindowFrame(id)
            let (x, y, width, height) = (frame[0], frame[1], frame[2], frame[3])
            if element.midX >= x && element.midX <= x + width && element.midY >= y && element.midY <= y + height {
                return [x, y, width, height]
            }
        }
        return nil
    }
}

extension LinuxUIFixture {
    /// The app's PATH with the fixture's staged git wrapper first, as the macOS `makeGitHoldEnvironment`.
    func makeGitHoldEnvironment() throws -> [String: String] {
        let directory = fixture.root.appendingPathComponent("git-hold", isDirectory: true)
        try assert(FileManager.default.isExecutableFile(atPath: directory.appendingPathComponent("git").path),
                   "The prepared git hold wrapper is missing or not executable.")
        let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        return ["PATH": "\(directory.path):\(inheritedPath)"]
    }

    /// Waits until the saved `lastSelectedRepositories` become `expected`, as the macOS helper.
    func assertLastSelectedRepositories(_ expected: [String], timeout: Duration = .seconds(10)) throws {
        var saved: [String]?
        try waitUntil(timeout: timeout, "lastSelectedRepositories should become \(expected), last read \(String(describing: saved)).") {
            saved = (try? self.runCLI(["settings", "get"])["result"] as? [String: Any])?["lastSelectedRepositories"] as? [String]
            return saved == expected
        }
    }

    /// The process ID of the bridge daemon serving `environment`'s service, as the macOS helper.
    func daemonProcessID(environment: [String: String]) throws -> Int? {
        let response = try cliEnvelope(["status"], status: nil, extraEnvironment: environment)
        return (response["result"] as? [String: Any])?["processID"] as? Int
    }
}

/// Parks the staged git wrapper's calls for one repository until released, as the macOS `GitHoldBarrier`.
final class LinuxGitHoldBarrier {
    private let holdURL: URL
    private let waitingURL: URL
    private let directory: URL
    private var isReleased = false

    init(fixture: LinuxUIFixture, repositoryURL: URL) throws {
        directory = fixture.fixture.root.appendingPathComponent("git-hold", isDirectory: true)
        holdURL = directory.appendingPathComponent("hold")
        waitingURL = directory.appendingPathComponent("hold.waiting")
        try? FileManager.default.removeItem(at: waitingURL)
        try repositoryURL.resolvingSymlinksInPath().path.write(to: holdURL, atomically: true, encoding: .utf8)
    }

    /// Returns once the wrapper has parked a call for the repository.
    func waitForHeldCall(timeout: TimeInterval = 15) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: waitingURL.path) { return }
            usleep(5_000)
        }
        throw LinuxUITestFailure(message: "No Git call for the held repository reached \(directory.path)/git.")
    }

    func release() throws {
        guard !isReleased else { return }
        isReleased = true
        if FileManager.default.fileExists(atPath: holdURL.path) { try FileManager.default.removeItem(at: holdURL) }
        try? FileManager.default.removeItem(at: waitingURL)
    }

    deinit { try? release() }
}

extension LinuxUIFixture {
    /// Waits until the app's main thread has used under a third of a core for a second. Each
    /// turn event re-lays out the open transcript (seconds of main-thread time in the debug
    /// build), and the accessibility tree can't be read while that runs; this is only a
    /// synchronization aid, so it gives up quietly after `timeout`.
    func waitForAppToSettle(timeout: Duration = .seconds(60)) {
        func ticks() -> Int? {
            let pid = app.processIdentifier
            guard let stat = try? String(contentsOfFile: "/proc/\(pid)/task/\(pid)/stat", encoding: .utf8),
                  let close = stat.lastIndex(of: ")") else { return nil }
            let fields = stat[stat.index(after: close)...].split(separator: " ")
            // utime and stime are fields 14 and 15; `fields` starts at field 3.
            guard fields.count > 13, let user = Int(fields[11]), let system = Int(fields[12]) else { return nil }
            return user + system
        }
        let deadline = ContinuousClock.now + timeout
        guard var previous = ticks() else { return }
        while ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 1)
            guard let current = ticks() else { return }
            if current - previous < 33 { return }
            previous = current
        }
    }
}
