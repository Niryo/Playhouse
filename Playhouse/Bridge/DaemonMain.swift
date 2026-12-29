import Foundation
import PlayhouseCore
#if os(Linux)
import Dispatch
#endif

/// One stderr line with time and pid; the spawner routes stderr to the socket's `.log`.
func daemonLog(_ message: String) {
    let stamp = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write(Data("\(stamp) playhouse-daemon[\(ProcessInfo.processInfo.processIdentifier)]: \(message)\n".utf8))
}

/// Tracks how many connections are open and how many `PlayhouseBridgeRuntime
/// .perform` calls are still running, and exits the process once both are zero
/// for a short grace period. This is what gives the daemon "runs only when
/// needed, never a ghost process" behavior, in place of `launchd`'s `KeepAlive`.
/// A dropped connection does not, by itself, end an in-flight request: a turn
/// started from the GUI keeps running (and keeps `inFlightRequests` above
/// zero) even if the GUI quits mid-turn.
final class DaemonLifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var openConnections = 0
    /// Connections accepted after a shutdown began, which are only ever refused, and when the last arrived.
    private var lateConnections = 0
    private var lastLateConnection = Date.distantPast
    private var inFlightRequests = 0
    #if os(Linux)
    private var inFlightWorkRequests = 0
    private var idleInstallOwner: (pid: Int32, start: Int64, deadline: Date)?
    #endif
    private var idleWorkItem: DispatchWorkItem?
    private let gracePeriod: TimeInterval
    /// Runs before an idle exit, off the main thread, and returns once it finished.
    var beforeIdleExit: (() -> Void)?
    /// Removes the socket path, so later callers start the daemon that follows this one.
    var releaseSocketPath: (() -> Void)?

    init(gracePeriod: TimeInterval = 10) {
        self.gracePeriod = gracePeriod
    }

    /// Returns whether the connection arrived after a shutdown began.
    func connectionOpened() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        openConnections += 1
        cancelIdleTimerLocked()
        if stopping {
            lateConnections += 1
            lastLateConnection = Date()
        }
        return stopping
    }

    func connectionClosed(late: Bool) {
        lock.lock()
        openConnections = max(0, openConnections - 1)
        if late { lateConnections = max(0, lateConnections - 1) }
        scheduleIdleExitIfNeededLocked()
        lock.unlock()
    }

    func requestStarted() {
        lock.lock()
        inFlightRequests += 1
        cancelIdleTimerLocked()
        lock.unlock()
    }

    func requestFinished() {
        lock.lock()
        inFlightRequests = max(0, inFlightRequests - 1)
        scheduleIdleExitIfNeededLocked()
        lock.unlock()
    }

    #if os(Linux)
    func beginWork() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping, idleInstallOwnerLocked() == nil else { return false }
        inFlightWorkRequests += 1
        return true
    }

    func finishWork() {
        lock.lock()
        inFlightWorkRequests -= 1
        lock.unlock()
    }

    func beginBackgroundWork() {
        lock.lock()
        inFlightWorkRequests += 1
        lock.unlock()
    }

    func reserveIdleInstall(for pid: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping, inFlightWorkRequests == 0, idleInstallOwnerLocked() == nil,
              let start = POSIX.processStartMicroseconds(pid: pid) else { return false }
        idleInstallOwner = (pid, start, Date().addingTimeInterval(35))
        cancelIdleTimerLocked()
        DispatchQueue.global().asyncAfter(deadline: .now() + 35) { [weak self] in
            self?.resumeIdleExitAfterInstallReservation()
        }
        return true
    }

    func releaseIdleInstall(for pid: Int32) {
        lock.lock()
        if idleInstallOwner?.pid == pid {
            idleInstallOwner = nil
            scheduleIdleExitIfNeededLocked()
        }
        lock.unlock()
    }

    func mayShutDown(for pid: Int32?, requiresReservation: Bool = false) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let owner = idleInstallOwnerLocked() else { return !requiresReservation }
        return owner == pid && inFlightWorkRequests == 0
    }

    private func idleInstallOwnerLocked() -> Int32? {
        guard let owner = idleInstallOwner else { return nil }
        guard owner.deadline > Date(), POSIX.processStartMicroseconds(pid: owner.pid) == owner.start,
              !POSIX.isZombie(pid: owner.pid) else {
            idleInstallOwner = nil
            return nil
        }
        return owner.pid
    }

    private func resumeIdleExitAfterInstallReservation() {
        lock.lock()
        scheduleIdleExitIfNeededLocked()
        lock.unlock()
    }
    #endif

    /// Caller already holds `lock`.
    private func cancelIdleTimerLocked() {
        idleWorkItem?.cancel()
        idleWorkItem = nil
    }

    /// Caller already holds `lock`.
    private func scheduleIdleExitIfNeededLocked() {
        guard openConnections == 0, inFlightRequests == 0 else { return }
        #if os(Linux)
        guard idleInstallOwnerLocked() == nil else { return }
        #endif
        idleWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in self?.exitIfStillIdle() }
        idleWorkItem = workItem
        DispatchQueue.global().asyncAfter(deadline: .now() + gracePeriod, execute: workItem)
    }

    private func exitIfStillIdle() {
        lock.lock()
        #if os(Linux)
        if idleInstallOwnerLocked() != nil { lock.unlock(); return }
        #endif
        let stillIdle = openConnections == 0 && inFlightRequests == 0
        lock.unlock()
        guard stillIdle else { return }
        // Agents outlive the daemon only while they have work: idle ones are stopped first.
        beforeIdleExit?()
        lock.lock()
        #if os(Linux)
        if idleInstallOwnerLocked() != nil { lock.unlock(); return }
        #endif
        let idleAfterCleanup = openConnections == 0 && inFlightRequests == 0
        lock.unlock()
        guard idleAfterCleanup else { return }
        daemonLog("idle, exiting")
        exit(0)
    }

    /// Set once a shutdown began: new requests are turned away from then on.
    var isStopping: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopping
    }
    private var stopping = false
    /// Set once a shutdown hands its agents over: a request those agents still
    /// answer is left to the next daemon, so its caller sees the connection
    /// drop rather than a failure from this one.
    var isAbandoningRequests: Bool {
        lock.lock()
        defer { lock.unlock() }
        return abandoning
    }
    private var abandoning = false

    /// Leaves on request. New requests are answered `daemon_exiting` from now
    /// on, so their callers wait for this daemon to go and start the next one,
    /// rather than reaching a daemon that drops them, or starting a second
    /// daemon while this one still hands its agents over. Quick requests on open
    /// connections get a moment to be answered; a turn's streaming connection
    /// stays open, so this doesn't wait for it to close.
    func shutDown() {
        lock.lock()
        stopping = true
        lock.unlock()
        let deadline = Date().addingTimeInterval(2)
        while Date() < deadline {
            lock.lock()
            let open = openConnections
            lock.unlock()
            if open == 0 { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        lock.lock()
        abandoning = true
        lock.unlock()
        beforeIdleExit?()
        // Callers that connected just now are still queued on the socket; exiting at once would
        // drop their requests unanswered. Later callers start the next daemon, and these are
        // refused as exiting, which tells them to send again, before this daemon leaves.
        lock.lock()
        lastLateConnection = Date()
        lock.unlock()
        releaseSocketPath?()
        let drainDeadline = Date().addingTimeInterval(2)
        while Date() < drainDeadline {
            lock.lock()
            let drained = lateConnections == 0 && Date().timeIntervalSince(lastLateConnection) >= 0.1
            lock.unlock()
            if drained { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        daemonLog("released the socket, exiting")
        exit(0)
    }
}

@main
enum PlayhouseBridgeDaemonMain {
    /// The daemon outlives the invocation that happened to start it and serves
    /// every later caller, so it keeps only the login-session variables (as the
    /// launchd-started XPC service it replaced had) plus its own identity. Each
    /// request then overlays its caller's session values; per-invocation
    /// Playhouse settings travel as `BridgeRequest` fields.
    static func reduceToSessionEnvironment() {
        let kept = BridgeContract.sessionEnvironmentNames
            .union(["PLAYHOUSE_BRIDGE_SERVICE_NAME", "PLAYHOUSE_BRIDGE_SOCKET_PATH", "PLAYHOUSE_BRIDGE_IDLE_GRACE_SECONDS", "PLAYHOUSE_MUTE_SOUNDS"])
        for name in ProcessInfo.processInfo.environment.keys where !kept.contains(name) {
            unsetenv(name)
        }
    }

    /// This request's environment: the daemon's own, with the caller's session
    /// values (its `PATH`, for instance) in place of the daemon's. Note that the
    /// caller (the CLI or the GUI app) already trimmed `request.environment` down
    /// to the names it itself considered forwardable before this ever arrived —
    /// see `BridgeContract.environmentNamesToForward`.
    static func environment(for request: BridgeRequest) -> [String: String] {
        let callerEnvironment = request.environment ?? [:]
        let allowed = BridgeContract.environmentNamesToForward(
            applicationIdentifier: PlayhouseAppIdentity.applicationIdentifier,
            from: callerEnvironment
        )
        let callerSession = callerEnvironment.filter { allowed.contains($0.key) }
        return ProcessInfo.processInfo.environment.merging(callerSession) { _, caller in caller }
    }

    static func main() {
        #if os(macOS)
        Platform.services = MacPlatformServices()
        #endif
        // The updater's health check: the daemon starts and knows its version.
        if CommandLine.arguments.dropFirst().first == "--version" {
            #if os(Linux)
            let info = ["CFBundleShortVersionString": launchedVersion.version, "CFBundleVersion": launchedVersion.build]
            #else
            let info = Bundle.main.infoDictionary ?? [:]
            #endif
            let version = BridgeValue.object([
                "version": .string(info["CFBundleShortVersionString"] as? String ?? ""),
                "build": .string(info["CFBundleVersion"] as? String ?? ""),
            ])
            if let data = try? BridgeFraming.encoder.encode(version) { print(String(decoding: data, as: UTF8.self)) }
            exit(0)
        }
        // A client that disconnects mid-turn, or a provider child that exits,
        // must surface as a write error, not kill every other conversation.
        signal(SIGPIPE, SIG_IGN)
        reduceToSessionEnvironment()
        _ = launchedIdentity
        _ = launchedVersion
        let environment = ProcessInfo.processInfo.environment
        // Same override the CLI already honors today (`PLAYHOUSE_BRIDGE_SERVICE_NAME`),
        // so existing per-test isolation keeps working unchanged. Otherwise, since
        // this binary lives at `Contents/MacOS/playhouse-daemon` inside the app
        // bundle (same as `playhouse-cli`), `Bundle.main` resolves to the same
        // app identity the GUI process itself has — no separate Info.plist needed.
        let serviceName = environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"]
            ?? BridgeContract.serviceName(forApplication: PlayhouseAppIdentity.applicationIdentifier)
        AgentRunService.name = serviceName
        let socketURL = environment["PLAYHOUSE_BRIDGE_SOCKET_PATH"].map { URL(fileURLWithPath: $0) }
            ?? BridgeContract.socketURL(forServiceName: serviceName)

        // One daemon serves a socket at a time. A stopping daemon gives up its socket path just
        // before it exits, so a successor a caller starts in that moment waits here, until the
        // other process has exited, before it takes over any agent.
        waitForPredecessorExit(socketPath: socketURL.path)

        let listener: BridgeSocketListener
        do {
            listener = try BridgeSocketListener.listen(at: socketURL.path)
        } catch {
            daemonLog("couldn't listen at \(socketURL.path): \(error)")
            exit(70)
        }
        daemonLog("listening at \(socketURL.path)")

        // How long the daemon lingers with no connection and no running request.
        let lifecycle = environment["PLAYHOUSE_BRIDGE_IDLE_GRACE_SECONDS"].flatMap(TimeInterval.init).map { DaemonLifecycle(gracePeriod: $0) }
            ?? DaemonLifecycle()
        let acceptThread = Thread {
            while true {
                guard let connection = try? listener.accept() else { continue }
                let late = lifecycle.connectionOpened()
                Thread.detachNewThread {
                    handleConnection(connection, lifecycle: lifecycle, late: late)
                }
            }
        }
        acceptThread.name = "playhouse-daemon.accept"
        acceptThread.start()
        lifecycle.releaseSocketPath = { unlink(socketURL.path) }
        // A scheduled turn a tick starts runs on after the tick's request ends.
        BridgeBackgroundWork.onBegin = { lifecycle.requestStarted() }
        BridgeBackgroundWork.onEnd = { lifecycle.requestFinished() }
        #if os(Linux)
        BridgeBackgroundWork.onBeginInstallWork = { lifecycle.beginBackgroundWork() }
        BridgeBackgroundWork.onEndInstallWork = { lifecycle.finishWork() }
        #endif
        lifecycle.beforeIdleExit = {
            PluginShell.stopRunningBeforeExit()
            let finished = DispatchSemaphore(value: 0)
            Task { @MainActor in
                await CodexAppServerClient.stopIdleSharedServersBeforeExit()
                await ClaudeCodeClient.stopRunsBeforeExit()
                await OpenCodeClient.stopRunsBeforeExit()
                finished.signal()
            }
            _ = finished.wait(timeout: .now() + 15)
        }
        // The built-in plugins' background halves hear app events here, whether
        // or not a window is open.
        MainActor.assumeIsolated {
            MonitorManager.subscribeToDomainEvents()
            PluginServiceHost.subscribeToDomainEvents()
            PluginServiceHost.services = [PullRequestModeService()]
            // The daemon serves every history read, so it numbers stored conversations in the background.
            ConversationManager.numbersConversationsInBackground = true
            // Script plugins' background halves, found per event from the request's store.
            PluginServiceHost.scriptServices = { await JavaScriptPluginService.services($0) }
        }
        startScheduleTicker(environment: environment, lifecycle: lifecycle)
        exitOnceBuildIsRemoved(lifecycle: lifecycle)
        #if os(Linux)
        dispatchMain()
        #else
        RunLoop.current.run()
        #endif
    }

    /// A test build's daemon leaves once its app bundle is deleted (an E2E build cache
    /// pruned, a test VM snapshot replaced). Idle exit alone can't end a daemon that
    /// background work keeps busy, and nothing can reach a deleted build's daemon again.
    /// An installed app's daemon is left alone: an update replaces its bundle in place.
    /// The daemon sits in its app's `Contents/MacOS`, so `Bundle.main` is that app and the
    /// path watched is the app's own executable, which goes with the rest of the build.
    private static func exitOnceBuildIsRemoved(lifecycle: DaemonLifecycle) {
        guard BridgeContract.isTestBundle(PlayhouseAppIdentity.applicationIdentifier),
              let executable = Bundle.main.executablePath else { return }
        let watchdog = Thread {
            while FileManager.default.fileExists(atPath: executable) {
                Thread.sleep(forTimeInterval: 30)
            }
            daemonLog("its build at \(executable) was removed; exiting")
            lifecycle.shutDown()
        }
        watchdog.name = "playhouse-daemon.build-watchdog"
        watchdog.start()
    }

    /// Takes the socket's instance lock for the life of this process. It is closed on exec, so
    /// the agents this daemon starts never hold it after the daemon exits.
    private static func waitForPredecessorExit(socketPath: String) {
        try? FileManager.default.createDirectory(
            at: URL(fileURLWithPath: socketPath).deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let descriptor = POSIX.open(socketPath + ".instance.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return }
        let deadline = Date().addingTimeInterval(30)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            // Another successor already took over and serves the socket; this one isn't needed.
            if let live = try? BridgeSocketConnection.connect(to: socketPath) {
                live.close()
                daemonLog("another daemon already serves \(socketPath); exiting")
                exit(0)
            }
            guard Date() < deadline else {
                daemonLog("the previous daemon still holds \(socketPath).instance.lock; starting anyway")
                return
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// While the daemon is up, fires due schedules of the default store every 30
    /// seconds. The ticker itself never keeps the daemon alive: with the app closed,
    /// the scheduler LaunchAgent starts a `schedule tick` each minute instead. Test
    /// bundles keep isolated stores per case and drive ticks explicitly, so they
    /// don't tick here.
    private static func startScheduleTicker(environment: [String: String], lifecycle: DaemonLifecycle) {
        let interval: TimeInterval = 30
        guard !BridgeContract.isTestBundle(PlayhouseAppIdentity.applicationIdentifier) else { return }
        let tick: @MainActor () async -> Void = {
            #if os(Linux)
            guard lifecycle.beginWork() else { return }
            defer { lifecycle.finishWork() }
            #endif
            let request = BridgeRequest(command: "schedule.tick", environment: environment)
            let context = PlayhouseRequestContext(environment: environment, scope: PlayhouseDiagnosticsScope())
            _ = await context.run {
                await PlayhouseBridgeRuntime().perform(request) { _ in }
            }
        }
        Task { @MainActor in
            // A daemon starts when the app opens, as the first task opens; the first tick
            // waits, so the requests that load the board and the conversation go first.
            try? await Task.sleep(for: .seconds(interval))
            while true {
                await tick()
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    /// Runs on its own dedicated thread for the life of one connection: one
    /// blocking read of the request frame, one `perform()` call (bridged onto
    /// the main actor, since every bridge manager is main-actor-isolated),
    /// streaming any event frames back as they're produced, then the final
    /// response frame.
    private static func handleConnection(_ connection: BridgeSocketConnection, lifecycle: DaemonLifecycle, late: Bool) {
        defer {
            connection.shutdown()
            connection.close()
            lifecycle.connectionClosed(late: late)
        }

        var buffer = Data()
        let request: BridgeRequest
        do {
            guard let first = try connection.readMessages(as: BridgeRequest.self, buffer: &buffer).first else { return }
            request = first
        } catch {
            return
        }

        let admittedAt = DispatchTime.now().uptimeNanoseconds
        if lifecycle.isStopping {
            daemonLog("refused \(request.command): exiting")
            let response = BridgeResponse.failure(request, code: BridgeContract.daemonExitingCode, message: "The Playhouse bridge daemon is exiting.")
            recordAdmission(request, response: response, started: admittedAt)
            if let framed = try? BridgeFraming.frame(BridgeWireMessage.response(response)) { try? connection.write(framed) }
            return
        }

        // A caller in a read-only sandbox, such as a Codex side chat's CLI call, gets only board
        // requests: the daemon runs outside that sandbox and must not do what the sandbox forbids.
        if !allowsRestrictedCaller(request),
           callerIsReadOnlySandboxed(connection.peerProcessID) {
            let denied = BridgeResponse.failure(request, code: "forbidden", message: SideChatReadOnlyPolicy.sandboxedCallerMessage)
            recordAdmission(request, response: denied, started: admittedAt)
            if let framed = try? BridgeFraming.frame(BridgeWireMessage.response(denied)) { try? connection.write(framed) }
            return
        }

        if request.command.hasPrefix("daemon.") {
            handleDaemonCommand(request, over: connection, lifecycle: lifecycle, started: admittedAt)
            return
        }

        #if os(Linux)
        let tracksWork = !request.command.hasPrefix("update.") && !request.command.hasSuffix(".subscribe")
        guard !tracksWork || lifecycle.beginWork() else {
            let response = BridgeResponse.failure(request, code: "update_busy", message: "Playhouse is preparing to restart into an update.")
            recordAdmission(request, response: response, started: admittedAt)
            if let framed = try? BridgeFraming.frame(BridgeWireMessage.response(response)) { try? connection.write(framed) }
            return
        }
        defer { if tracksWork { lifecycle.finishWork() } }

        var admittedRequest = request
        var reservationOwner: Int32?
        if request.command == "update.install", request.arguments["__authorizeWhenIdleVersion"] != nil {
            if let pid = connection.peerProcessID, lifecycle.reserveIdleInstall(for: pid) {
                reservationOwner = pid
            }
            admittedRequest.arguments["__admissionBusy"] = .boolean(reservationOwner == nil)
        }
        let dispatchedRequest = admittedRequest
        #else
        let dispatchedRequest = request
        #endif

        lifecycle.requestStarted()
        defer { lifecycle.requestFinished() }

        let semaphore = DispatchSemaphore(value: 0)
        let responseBox = ResponseBox()
        let requestTask = Task { @MainActor in
            // This request's caller environment and its own diagnostics scope,
            // so concurrent or later requests can't redirect either.
            let context = PlayhouseRequestContext(environment: environment(for: request), scope: PlayhouseDiagnosticsScope())
            let response = await context.run {
                await PlayhouseBridgeRuntime().perform(dispatchedRequest) { event in
                    guard let framed = try? BridgeFraming.frame(BridgeWireMessage.event(event)) else { return }
                    try? connection.write(framed)
                }
            }
            responseBox.response = response
            semaphore.signal()
        }
        // Subscriptions and archive searches belong to the requesting window.
        // Stop them when the peer disconnects. Provider turns continue independently.
        if request.command.hasSuffix(".subscribe") || request.command == "archive.search" {
            Thread.detachNewThread {
                while let chunk = try? connection.readAvailable(), !chunk.isEmpty {}
                requestTask.cancel()
            }
        }
        semaphore.wait()

        #if os(Linux)
        if let owner = reservationOwner, responseBox.response?.result?.object?["idle"]?.bool != true {
            lifecycle.releaseIdleInstall(for: owner)
        }
        #endif

        // Requests still running when the daemon exits fail only because it is
        // going away; the peer reconnects instead of reading that failure.
        guard let response = responseBox.response,
              !(lifecycle.isAbandoningRequests && !response.ok),
              let framed = try? BridgeFraming.frame(BridgeWireMessage.response(response)) else { return }
        try? connection.write(framed)
    }

    /// The executable this daemon started from, read at launch: an update that
    /// replaces the bundle afterwards changes the file at that path, not this.
    static let launchedIdentity = BridgeDaemonIdentity.currentProcess()
    /// Read at startup: an update swaps the bundle under a running daemon, and
    /// it must keep reporting the version it runs.
    static let launchedVersion: (version: String, build: String) = {
        #if os(Linux)
        let installed = LinuxPackageRelease.InstalledBuild.current
        return (installed?.version ?? "", installed?.build ?? "")
        #else
        let info = Bundle.main.infoDictionary ?? [:]
        return (info["CFBundleShortVersionString"] as? String ?? "", info["CFBundleVersion"] as? String ?? "")
        #endif
    }()

    /// Requests handled before runtime dispatch have no model container to route their logs.
    /// Flush on the connection thread so daemon.shutdown preserves the lifecycle outcome.
    private static func recordAdmission(_ request: BridgeRequest, response: BridgeResponse, started: UInt64) {
        let done = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { done.signal() }
            let context = PlayhouseRequestContext(environment: environment(for: request), scope: PlayhouseDiagnosticsScope())
            await context.run {
                var fields = PlayhouseBridgeRuntime.diagnosticRequestFields(request)
                fields["actionID"] = request.actionID?.uuidString
                PlayhouseDiagnostics.record("bridge.admission.started", fields: fields)
                fields["durationMilliseconds"] = PlayhouseDiagnostics.elapsedMilliseconds(since: started)
                fields["errorCode"] = response.error?.code
                PlayhouseDiagnostics.record(response.ok ? "bridge.admission.succeeded" : "bridge.admission.failed", fields: fields)
                await PlayhouseDiagnostics.endBatch()
            }
        }
        done.wait()
    }

    /// The daemon's own lifecycle commands, answered without opening any store.
    /// `daemon.hello` comes from a caller's launcher (see `BridgeDaemonLauncher`);
    /// `daemon.shutdown` from the updater before it replaces the bundle.
    private static func handleDaemonCommand(_ request: BridgeRequest, over connection: BridgeSocketConnection, lifecycle: DaemonLifecycle, started: UInt64) {
        let processID = BridgeValue.integer(Int(ProcessInfo.processInfo.processIdentifier))
        var leaving = false
        let response: BridgeResponse
        switch request.command {
        case "daemon.hello":
            let expected = try? request.arguments["expected"]?.decoded(BridgeDaemonIdentity.self)
            if let expected, let launchedIdentity, expected.isReplacement(of: launchedIdentity) {
                #if os(Linux)
                if lifecycle.mayShutDown(for: connection.peerProcessID) {
                    leaving = true
                    daemonLog("the daemon executable at \(expected.path) was replaced; exiting for the new one")
                }
                #else
                leaving = true
                daemonLog("the daemon executable at \(expected.path) was replaced; exiting for the new one")
                #endif
            }
            response = .success(request, result: .object(["stale": .boolean(leaving), "processID": processID]))
        case "daemon.info":
            #if os(Linux)
            if request.arguments["__requiresIdleInstallReservation"]?.bool == true,
               !lifecycle.mayShutDown(for: connection.peerProcessID, requiresReservation: true) {
                response = .failure(request, code: "update_busy", message: "The idle install reservation expired.")
                break
            }
            #endif
            response = .success(request, result: .object([
                "processID": processID,
                "executablePath": launchedIdentity.map { .string($0.path) } ?? .null,
                "bridgeVersion": .integer(BridgeContract.currentVersion),
                "appVersion": .string(launchedVersion.version),
                "appBuild": .string(launchedVersion.build),
                "replacedOnDisk": .boolean(launchedIdentity.map { launched in
                    BridgeDaemonIdentity(executablePath: launched.path).map { $0 != launched } ?? true
                } ?? false)
            ]))
        case "daemon.shutdown":
            #if os(Linux)
            guard lifecycle.mayShutDown(for: connection.peerProcessID,
                                        requiresReservation: request.arguments["__requiresIdleInstallReservation"]?.bool == true) else {
                let denied = BridgeResponse.failure(request, code: "update_busy", message: "Playhouse is preparing to restart into an update.")
                recordAdmission(request, response: denied, started: started)
                if let framed = try? BridgeFraming.frame(BridgeWireMessage.response(denied)) { try? connection.write(framed) }
                return
            }
            #endif
            leaving = true
            daemonLog("shutdown requested")
            response = .success(request, result: .object(["processID": processID]))
        default:
            response = .failure(request, code: "invalid_command", message: "Unknown daemon command \(request.command).")
        }
        recordAdmission(request, response: response, started: started)
        if let framed = try? BridgeFraming.frame(BridgeWireMessage.response(response)) {
            try? connection.write(framed)
        }
        guard leaving else { return }
        // Agents with work outlive the daemon as on an idle exit; the next daemon
        // reattaches them. Exits from its own thread so this reply gets out first.
        Thread.detachNewThread { lifecycle.shutDown() }
    }

    private static func allowsRestrictedCaller(_ request: BridgeRequest) -> Bool {
        #if os(Linux)
        return request.command == "daemon.info" || SideChatReadOnlyPolicy.allowsSandboxedRequest(request)
        #else
        return request.command.hasPrefix("daemon.") || SideChatReadOnlyPolicy.allowsSandboxedRequest(request)
        #endif
    }

    /// Whether `pid` runs in a sandbox that forbids it to write even beside the bridge sockets, as
    /// Codex's read-only sandbox does. A sandbox that lets its process write there, such as the
    /// UI test runner's, and a process with no sandbox are not read-only. The sandbox carries
    /// over to every child a process starts, so a sandboxed caller can't shed it.
    private static func callerIsReadOnlySandboxed(_ pid: pid_t?) -> Bool {
        #if os(Linux)
        guard let pid else { return true }
        return !POSIX.peerMatchesDaemonDesktopContext(pid)
        #else
        guard let pid else { return false }
        guard playhouse_is_sandboxed(pid) == 1 else { return false }
        // The sockets' own directory, which exists while this daemon listens in it.
        let directory = BridgeContract.socketURL(forServiceName: BridgeContract.serviceName)
            .deletingLastPathComponent().resolvingSymlinksInPath()
        return playhouse_sandbox_denies_file_create(pid, directory.path) == 1
        #endif
    }

    /// A plain reference box to hand a value out of the `@MainActor` task above
    /// without requiring the box itself to be `Sendable`-checked as a closure
    /// capture of a `var`.
    private final class ResponseBox: @unchecked Sendable {
        var response: BridgeResponse?
    }
}
