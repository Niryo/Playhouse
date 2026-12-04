import Foundation

extension ClaudeCodeClient {
    package var isInstalled: Bool { executablePath != nil }

    /// Reads the sign-in state with `claude auth status`, a local call that
    /// needs no network, then the plan's usage.
    package func refreshAgentUsage() async {
        let store = AgentUsageStore.shared(scope: runtimeScope)
        store.setInstalled(.claude, isInstalled)
        guard isInstalled else { return }
        guard let status = try? await readAccountStatus() else {
            // Keep the last known identity when status fails and read usage independently.
            await readPlanUsage()
            return
        }
        recordAccountStatus(status, in: store)
        if status.loggedIn { await readPlanUsage() }
    }

    private struct AccountStatus: Decodable {
        let loggedIn: Bool
        let email: String?
        let authMethod: String?
        let subscriptionType: String?
    }

    private func readAccountStatus() async throws -> AccountStatus {
        let process = try makeAuthProcess(["auth", "status", "--json"])
        let result = try await Self.runAuthCommand(process, action: .status)
        // Claude Code exits 1 for a valid signed-out status.
        if let status = try? JSONDecoder().decode(AccountStatus.self, from: result.output),
           result.exited, result.code == 0 || (result.code == 1 && !status.loggedIn) {
            return status
        }
        try result.check(.status)
        throw AuthFailure("Claude Code returned an invalid account status. Try `claude auth status --json` in Terminal.")
    }

    private func recordAccountStatus(_ status: AccountStatus, in store: AgentUsageStore) {
        store.setAuth(
            .claude,
            loggedIn: status.loggedIn,
            account: status.email ?? status.authMethod,
            plan: status.subscriptionType.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        )
    }

    /// Reads the plan's usage with Claude Code's `get_usage` control request, in
    /// a session that never receives a prompt, so no model request is made.
    /// The stream's `rate_limit_event` is sent only when a limit's status
    /// changes, and carries no utilization at all for a usage-based plan, so
    /// this read is what keeps the numbers current after each turn. Reads asked
    /// for while one runs share one follow-up read.
    package func readPlanUsage() async {
        if let running = planUsageRead {
            planUsageReadQueued = true
            await running.value
            return
        }
        let read = Task { @MainActor in
            repeat {
                planUsageReadQueued = false
                await readPlanUsageOnce()
            } while planUsageReadQueued
            planUsageRead = nil
        }
        planUsageRead = read
        await read.value
    }

    package func readPlanUsageOnce() async {
        guard isInstalled, let workspace = try? ConversationWorkspaceContext(roots: []) else { return }
        do {
            let response = try await withMetadataSession(workspace: workspace) { runner in
                // A reply that never comes (a stalled usage service, or a CLI that ignores
                // the request) must not hold every later read: stopping the session fails it.
                let timeout = Task { @MainActor in
                    try await Task.sleep(for: Self.planUsageReadTimeout)
                    runner.shutdown()
                }
                defer { timeout.cancel() }
                return try await runner.controlRequest(["subtype": "get_usage", "skip_behaviors": true])
            }
            AgentUsageStore.shared(scope: runtimeScope).recordClaudeRead(response.extra)
        } catch {
            // An older Claude Code without `get_usage` still reports through the stream.
            PlayhouseDiagnostics.record("claude.usage.read_failed", fields: PlayhouseDiagnostics.errorFields(error))
        }
    }

    /// Claude opens the browser itself and exits when the sign-in finishes.
    package func startAccountLogin() throws {
        guard !accountSwitchInProgress else { return }
        try beginAccountLogin()
    }

    package func switchAccount() async throws {
        guard !accountSwitchInProgress, loginProcess == nil else { return }
        accountSwitchInProgress = true
        defer { accountSwitchInProgress = false }
        let store = AgentUsageStore.shared(scope: runtimeScope)
        store.setAuthError(.claude, nil)
        try await logoutAccount()
        try beginAccountLogin()
    }

    private func beginAccountLogin() throws {
        guard loginProcess == nil else { return }
        let process = try makeAuthProcess(["auth", "login"])
        loginProcess = process
        let store = AgentUsageStore.shared(scope: runtimeScope)
        store.setAuthError(.claude, nil)
        store.setLoginInProgress(.claude, true)
        // This task inherits the initiating bridge request's environment and diagnostics scope.
        Task { @MainActor in
            defer {
                loginProcess = nil
                store.setLoginInProgress(.claude, false)
            }
            do {
                let result = try await Self.runAuthCommand(process, action: .login)
                try result.check(.login)
                let status = try await readAccountStatus()
                recordAccountStatus(status, in: store)
                guard status.loggedIn else {
                    throw AuthFailure("Claude Code finished sign-in without an active account. Try `claude auth login` in Terminal.")
                }
                await readPlanUsage()
            } catch {
                let message = error.localizedDescription
                store.setAuthError(.claude, message)
                PlayhouseDiagnostics.record("claude.auth.login_failed", fields: ["reason": message])
            }
        }
    }

    private func logoutAccount() async throws {
        let store = AgentUsageStore.shared(scope: runtimeScope)
        if let status = try? await readAccountStatus(), !status.loggedIn {
            recordAccountStatus(status, in: store)
            return
        }
        let process = try makeAuthProcess(["auth", "logout"])
        let result = try await Self.runAuthCommand(process, action: .logout)
        try result.check(.logout)
        let status = try await readAccountStatus()
        recordAccountStatus(status, in: store)
        guard !status.loggedIn else {
            throw AuthFailure("Claude Code still reports an active account after sign-out. Check `claude auth status --json` in Terminal.")
        }
    }

    private func makeAuthProcess(_ arguments: [String]) throws -> Process {
        guard let executable = executablePath else { throw ClientError.cliNotFound }
        let command = ConversationProviderFixture.launchCommand(executable: executable, arguments: arguments)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command.executable)
        process.arguments = command.arguments
        // A long-lived daemon can outlive the task worktree it started in.
        process.currentDirectoryURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        process.environment = Self.childEnvironment(
            dataDirectoryOverride: dataDirectoryOverride, configDirectoryOverride: configDirectoryOverride
        )
        process.standardInput = FileHandle.nullDevice
        return process
    }

    private enum AuthAction: String {
        case status, login, logout

        var operation: String {
            switch self {
            case .status: "read account status"
            case .login: "sign in"
            case .logout: "sign out"
            }
        }

        var command: String { self == .status ? "status --json" : rawValue }
        var timeout: TimeInterval { self == .login ? 300 : 20 }
    }

    private struct AuthFailure: LocalizedError {
        let errorDescription: String?

        init(_ message: String) { errorDescription = message }
    }

    private struct AuthResult: Sendable {
        let output: Data
        let errorOutput: Data
        let code: Int32
        let exited: Bool

        func check(_ action: AuthAction) throws {
            guard !exited || code != 0 else { return }
            // The CLI can print OAuth URLs and account details. Use process output only
            // to classify failures, and publish fixed messages and numeric codes.
            let detail = String(decoding: errorOutput + output, as: UTF8.self).lowercased()
            let reason: String
            if detail.contains("failed to open browser") || detail.contains("could not open the browser") {
                reason = "The browser could not be opened."
            } else if detail.contains("network") || detail.contains("econnrefused") || detail.contains("enotfound") {
                reason = "Check your network connection."
            } else {
                reason = exited ? "Claude Code exited with status \(code)." : "Claude Code stopped with signal \(code)."
            }
            throw AuthFailure("Claude Code could not \(action.operation). \(reason) Try `claude auth \(action.command)` in Terminal.")
        }
    }

    private nonisolated static func runAuthCommand(
        _ process: Process, action: AuthAction
    ) async throws -> AuthResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try collectAuthOutput(process, action: action) })
            }
        }
    }

    private nonisolated static func collectAuthOutput(_ process: Process, action: AuthAction) throws -> AuthResult {
        let stdout = Pipe()
        let stderr = Pipe()
        let output = stdout.fileHandleForReading
        let errors = stderr.fileHandleForReading
        defer {
            try? output.close()
            try? errors.close()
        }
        for handle in [output, errors] {
            guard POSIX.fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else {
                throw ClientError.processStart("Couldn't prepare output capture for `claude auth \(action.command)`.")
            }
        }
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch {
            throw ClientError.processStart("Unable to \(action.operation) (system error \((error as NSError).code)). Check that `claude` runs in Terminal.")
        }
        var data = Data()
        var errorData = Data()
        let deadline = DispatchTime.now() + action.timeout
        // Drain both pipes without awaiting EOF. A browser helper can inherit
        // a write end and live longer than the auth command itself.
        while true {
            let didExit = finished.wait(timeout: min(deadline, .now() + .milliseconds(25))) == .success
            drainAuthOutput(output, into: &data)
            drainAuthOutput(errors, into: &errorData)
            if didExit {
                return AuthResult(
                    output: data, errorOutput: errorData,
                    code: process.terminationStatus, exited: process.terminationReason == .exit
                )
            }
            if DispatchTime.now() >= deadline {
                if process.isRunning { process.terminate() }
                throw AuthFailure("Claude Code timed out trying to \(action.operation). Try `claude auth \(action.command)` in Terminal.")
            }
        }
    }

    private nonisolated static func drainAuthOutput(_ handle: FileHandle, into output: inout Data) {
        let limit = 65_536
        var buffer = [UInt8](repeating: 0, count: 4096)
        for _ in 0..<(limit / buffer.count) {
            let read = buffer.withUnsafeMutableBytes { POSIX.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            guard read > 0 else { return }
            output.append(contentsOf: buffer.prefix(min(read, limit - output.count)))
        }
    }
}
