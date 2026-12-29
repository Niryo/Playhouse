import Foundation

/// A plugin's `Playhouse.shell.run(command, options)`, the bridge's `shell.run`: one bash
/// command, run by the daemon as the user, whose output and exit code are the answer. The
/// command leads a process group of its own, so a timeout stops everything it started that
/// is still a descendant or in that group. The daemon stops the running ones before it exits,
/// since their timeouts end with it.
package enum PluginShell {
    package static let defaultTimeout: TimeInterval = 60
    package static let maximumTimeout: TimeInterval = 600
    /// The most of each output stream that is kept; the rest is read and dropped.
    package static let maximumOutputBytes = 10 * 1024 * 1024
    /// How long output may still arrive once bash has exited, when a process it left in the
    /// background holds the stream open.
    private static let outputGrace: TimeInterval = 1

    package struct Request: Sendable {
        package var command: String
        /// The command's `$1`, `$2` and so on.
        package var args: [String] = []
        package var directory: String
        /// Added to the daemon's environment for this request.
        package var environment: [String: String] = [:]
        package var stdin: String?
        package var timeout: TimeInterval = PluginShell.defaultTimeout

        /// Reads and checks a `shell.run` request's arguments.
        package init(_ arguments: [String: BridgeValue]) throws {
            func invalid(_ message: String) -> BridgeCommandError { BridgeCommandError(code: "invalid_argument", message: message) }
            func given(_ key: String) -> PluginValue? {
                arguments[key].map(PluginValue.init(bridge:)).flatMap { $0 == .null ? nil : $0 }
            }
            func string(_ key: String) throws -> String? {
                guard let value = given(key) else { return nil }
                guard let text = value.string else { throw invalid("shell.run's \(key) must be a string.") }
                return text
            }
            guard let command = try string("command"), !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw invalid("shell.run needs a command.")
            }
            self.command = command
            if let value = given("args") {
                guard let list = value.array, case let texts = list.compactMap(\.string), texts.count == list.count else {
                    throw invalid("shell.run's args must be a list of strings.")
                }
                args = texts
            }
            if let value = given("env") {
                guard let object = value.object, case let texts = object.compactMapValues(\.string), texts.count == object.count,
                      !texts.keys.contains(where: { $0.isEmpty || $0.contains("=") }) else {
                    throw invalid("shell.run's env must be an object of strings by variable name.")
                }
                environment = texts
            }
            // A C string ends at its first NUL, so bash would run something else than was asked.
            guard !([command] + args + environment.flatMap { [$0.key, $0.value] }).contains(where: { $0.utf8.contains(0) }) else {
                throw invalid("shell.run's command, args and env can't contain a NUL character.")
            }
            directory = try string("cwd").map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory()
            var isDirectory: ObjCBool = false
            guard directory.hasPrefix("/"), FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw invalid("shell.run's cwd \(directory) is not an absolute path to a folder.")
            }
            stdin = try string("stdin")
            switch arguments["timeout"] {
            case nil, .null?: break
            case .integer(let seconds)?: timeout = Double(seconds)
            case .decimal(let seconds)?: timeout = seconds
            default: throw invalid("shell.run's timeout must be a number of seconds.")
            }
            guard timeout > 0, timeout <= PluginShell.maximumTimeout else {
                throw invalid("shell.run's timeout is more than 0 and at most \(Int(PluginShell.maximumTimeout)) seconds.")
            }
        }
    }

    /// `{stdout, stderr, exitCode, truncated}`. A command that fails still answers, with its
    /// exit code (128 plus the signal for one a signal ended); one that outlives its timeout is
    /// stopped and throws `timeout`.
    package static func run(_ request: Request) async throws -> BridgeValue {
        var environment = PlayhouseProcessEnvironment.current
        // The daemon's PATH may be launchd's short one, without Homebrew's folder.
        environment["PATH"] = ClaudeCodeClient.expandedSearchPath(environment["PATH"])
        environment.merge(request.environment) { _, new in new }

        let output = Pipe(), errors = Pipe()
        let input = request.stdin.map { _ in Pipe() }
        let process: AgentProcessIdentity
        do {
            process = try AgentRunHost.spawn(
                executable: "/bin/bash", arguments: ["-c", request.command, "bash"] + request.args,
                environment: environment, workingDirectory: request.directory,
                stdin: input.map { .descriptor($0.fileHandleForReading.fileDescriptor) } ?? .path("/dev/null", flags: O_RDONLY),
                stdout: .descriptor(output.fileHandleForWriting.fileDescriptor),
                stderr: .descriptor(errors.fileHandleForWriting.fileDescriptor)
            )
        } catch {
            throw BridgeCommandError(code: "operation_failed", message: error.localizedDescription)
        }
        // The child has its own copies; the output ends when the last of them closes.
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        try? input?.fileHandleForReading.close()
        let collectedOutput = Collector(output.fileHandleForReading), collectedErrors = Collector(errors.fileHandleForReading)
        if let input, let text = request.stdin { write(text, to: input.fileHandleForWriting) }

        running.insert(process)
        defer { running.remove(process) }
        let timedOut = Flag()
        let watchdog = Task.detached {
            try await Task.sleep(for: .seconds(request.timeout))
            guard process.isAlive else { return }
            timedOut.raise()
            // Not AgentRunHost.terminate, which is done once bash itself exits and would reap it
            // before the wait below does.
            let descendants = descendants(of: process)
            killpg(process.pid, SIGTERM)
            for child in descendants where child.isAlive { kill(child.pid, SIGTERM) }
            try? await Task.sleep(for: .seconds(1))
            killpg(process.pid, SIGKILL)
            for child in descendants where child.isAlive { kill(child.pid, SIGKILL) }
        }
        // A thread of its own: many long commands would fill a shared pool.
        let exitCode = try await PlayhouseBackgroundOperation.run { POSIX.waitForChildExitCode(process.pid) }
        if timedOut.isRaised {
            // bash can exit at once while a command of its group ignores SIGTERM.
            _ = await watchdog.result
        } else {
            watchdog.cancel()
            let deadline = Date().addingTimeInterval(outputGrace)
            while !(collectedOutput.isFinished && collectedErrors.isFinished), Date() < deadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        let stdout = collectedOutput.finish(), stderr = collectedErrors.finish()
        guard !timedOut.isRaised else {
            throw BridgeCommandError(code: "timeout", message: "The command was stopped: it ran past its timeout (\(request.timeout.formatted()) s).")
        }
        guard let exitCode else {
            throw BridgeCommandError(code: "operation_failed", message: "Playhouse couldn't read how the command ended.")
        }
        return .object([
            "stdout": .string(stdout.text), "stderr": .string(stderr.text),
            "exitCode": .integer(Int(exitCode)), "truncated": .boolean(stdout.truncated || stderr.truncated)
        ])
    }

    private static let running = Running()

    /// Stops every running command and what it started, for a daemon about to exit.
    package static func stopRunningBeforeExit() {
        for process in running.all {
            AgentRunHost.killProcessTree(process, descendants: descendants(of: process))
        }
    }

    private static func descendants(of process: AgentProcessIdentity) -> [AgentProcessIdentity] {
        descendantProcessIDs(of: process.pid).compactMap(AgentProcessIdentity.current(pid:))
    }

    private final class Running: @unchecked Sendable {
        private let lock = NSLock()
        private var processes: Set<AgentProcessIdentity> = []
        func insert(_ process: AgentProcessIdentity) { lock.withLock { _ = processes.insert(process) } }
        func remove(_ process: AgentProcessIdentity) { lock.withLock { _ = processes.remove(process) } }
        var all: Set<AgentProcessIdentity> { lock.withLock { processes } }
    }

    /// Writes on a thread of its own: a command that never reads its input fills the pipe, and
    /// the write then ends (with an error, not a signal) when the command does.
    private static func write(_ text: String, to handle: FileHandle) {
        POSIX.disableSIGPIPE(onFile: handle.fileDescriptor)
        Thread.detachNewThread {
            try? handle.write(contentsOf: Data(text.utf8))
            try? handle.close()
        }
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var raised = false
        func raise() { lock.withLock { raised = true } }
        var isRaised: Bool { lock.withLock { raised } }
    }

    /// Reads one output stream as it arrives, so the command never waits on a full pipe.
    private final class Collector: @unchecked Sendable {
        private let handle: FileHandle
        private let lock = NSLock()
        private var data = Data()
        private var truncated = false
        private var ended = false

        init(_ handle: FileHandle) {
            self.handle = handle
            handle.readabilityHandler = { [weak self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty { handle.readabilityHandler = nil }
                self?.append(chunk)
            }
        }

        private func append(_ chunk: Data) {
            lock.withLock {
                guard !chunk.isEmpty else { ended = true; return }
                let room = PluginShell.maximumOutputBytes - data.count
                data.append(chunk.prefix(room))
                if chunk.count > room { truncated = true }
            }
        }

        var isFinished: Bool { lock.withLock { ended } }

        /// Stops reading and answers what arrived.
        func finish() -> (text: String, truncated: Bool) {
            handle.readabilityHandler = nil
            return lock.withLock { (String(decoding: data, as: UTF8.self), truncated) }
        }
    }
}
