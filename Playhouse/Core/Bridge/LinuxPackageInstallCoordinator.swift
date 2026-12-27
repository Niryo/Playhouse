#if os(Linux)
import Foundation

/// Coordinates the desktop session while polkit's separate process performs
/// the only privileged operations. The apt process receives no session paths.
package struct LinuxPackageInstallCoordinator: Codable {
    package var stateDirectory: URL
    package var currentVersion: String
    package var targetVersion: String
    package var environment: [String: String]
    package var whenIdle: Bool

    private var application: URL { LinuxPackageRelease.package.application }
    private var installer: URL { LinuxPackageRelease.package.installer }
    private var launchRecord: URL { Self.desktopRecord(in: stateDirectory) }

    private static func desktopRecord(in directory: URL) -> URL {
        directory.appendingPathComponent("desktop.json")
    }

    private static func pendingRecord(in directory: URL) -> URL {
        directory.appendingPathComponent("pending-package-install.json")
    }

    package static func hasRunningDesktop(in directory: URL) -> Bool {
        let application = LinuxPackageRelease.package.application
        guard let data = try? Data(contentsOf: desktopRecord(in: directory)),
              let record = try? JSONDecoder().decode(RunningDesktop.self, from: data),
              record.processID > 0,
              POSIX.executablePath(pid: record.processID) == application.path else { return false }
        return POSIX.processStartMicroseconds(pid: record.processID) == record.started
    }

    /// The reopened app confirms it started: the installer named a `health-` file in the update
    /// folder (PLAYHOUSE_UPDATE_HEALTH_MARKER), and the version written there keeps the install.
    package static func confirmStartup(marker: String, version: String, in stateDirectory: URL) {
        let url = URL(fileURLWithPath: marker).standardizedFileURL
        guard url.deletingLastPathComponent().path == stateDirectory.standardizedFileURL.path,
              url.lastPathComponent.hasPrefix("health-") else { return }
        try? Data(version.utf8).write(to: url, options: .atomic)
    }

    package func schedule() throws {
        try JSONEncoder().encode(self).write(to: Self.pendingRecord(in: stateDirectory), options: .atomic)
    }

    /// Start the authorization from the GUI's login session, even if the
    /// bridge daemon was first started by a command outside that session.
    package static func startPending(in directory: URL) throws -> Bool {
        let request = pendingRecord(in: directory)
        guard FileManager.default.fileExists(atPath: request.path) else { return false }
        return try POSIX.withExclusiveFileLock(at: directory.appendingPathComponent("desktop-install.lock").path) {
            guard let bytes = try? Data(contentsOf: request) else { return false }
            var coordinator = try JSONDecoder().decode(Self.self, from: bytes)
            guard coordinator.stateDirectory.standardizedFileURL == directory.standardizedFileURL else {
                throw ReleaseVerificationError.rejected("The package install belongs to another Playhouse data directory.")
            }
            let session = ProcessInfo.processInfo.environment
            for key in [
                "DISPLAY", "WAYLAND_DISPLAY", "XAUTHORITY", "XDG_CURRENT_DESKTOP", "DBUS_SESSION_BUS_ADDRESS",
                "HOME", "XDG_RUNTIME_DIR", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "PATH", "LANG",
            ] {
                coordinator.environment[key] = session[key]
            }
            let process = Process()
            process.executableURL = coordinator.installer
            process.arguments = ["--coordinate", try JSONEncoder().encode(coordinator).base64EncodedString()]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            let stateDirectory = coordinator.stateDirectory
            let log = directory.appendingPathComponent("package-install.log")
            if !FileManager.default.fileExists(atPath: log.path) {
                _ = FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            if let handle = try? FileHandle(forWritingTo: log) {
                _ = try? handle.seekToEnd()
                process.standardError = handle
            }
            let resultWriter = coordinator
            process.terminationHandler = { child in
                guard child.terminationStatus != 0,
                      !FileManager.default.fileExists(atPath: PlayhouseRelease.installRecordURL(stateDirectory: stateDirectory).path) else { return }
                resultWriter.record(status: "failed", message: "The package installer exited with status \(child.terminationStatus).")
            }
            do {
                try process.run()
                try? FileManager.default.removeItem(at: request)
                return true
            } catch {
                try? FileManager.default.removeItem(at: request)
                coordinator.record(status: "failed", message: error.localizedDescription)
                throw error
            }
        }
    }

    package init(stateDirectory: URL, currentVersion: String, targetVersion: String, environment: [String: String], whenIdle: Bool) {
        self.stateDirectory = stateDirectory
        self.currentVersion = currentVersion
        self.targetVersion = targetVersion
        self.environment = environment
        self.whenIdle = whenIdle
    }

    package struct RunningDesktop: Codable {
        package let processID: Int32
        package let started: Int64

        package static func publish(in stateDirectory: URL) throws {
            try publish(processID: ProcessInfo.processInfo.processIdentifier, in: stateDirectory)
        }

        /// Records `processID` as the running desktop app. It must be the installed package's own
        /// application, the only process the installer may quit and reopen.
        package static func publish(processID: Int32, in stateDirectory: URL) throws {
            guard POSIX.executablePath(pid: processID) == LinuxPackageRelease.package.application.path,
                  let started = POSIX.processStartMicroseconds(pid: processID) else {
                throw ReleaseVerificationError.rejected("Could not identify the running Playhouse process.")
            }
            let record = RunningDesktop(processID: processID, started: started)
            try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(record).write(to: LinuxPackageInstallCoordinator.desktopRecord(in: stateDirectory), options: .atomic)
        }
    }

    package func run() {
        var active: Process?
        var desktopCloseAttempt: RunningDesktop?
        var returned = false
        var deferred = false
        var spawnLock: FileHandle?
        defer { try? spawnLock?.close() }
        let trustedInstaller = Process()
        do {
            guard environment["WAYLAND_DISPLAY"] != nil || environment["DISPLAY"] != nil else {
                throw ReleaseVerificationError.rejected("Open the Linux desktop app to authorize and restart after the update.")
            }
            let prior = LinuxPackageRelease.archiveSet(version: currentVersion, stateDirectory: stateDirectory)
            let update = LinuxPackageRelease.archiveSet(version: targetVersion, stateDirectory: stateDirectory)
            trustedInstaller.executableURL = URL(fileURLWithPath: "/usr/bin/pkexec")
            trustedInstaller.arguments = ["--disable-internal-agent", installer.path, prior.manifest.path, prior.archive.path, update.manifest.path, update.archive.path]
            // pkexec locates the graphical authentication agent through the
            // session. It supplies a sanitized environment to its child.
            trustedInstaller.environment = environment
            let request = Pipe()
            let response = Pipe()
            trustedInstaller.standardInput = request
            trustedInstaller.standardOutput = response
            try trustedInstaller.run()
            defer { try? request.fileHandleForWriting.close() }
            let stream = response.fileHandleForReading
            while let bytes = try readMessage(stream) {
                let message = try JSONDecoder().decode([String: String].self, from: bytes)
                switch message["phase"] {
                case "prepare":
                    let deadline = ContinuousClock.now + .seconds(18)
                    do {
                        spawnLock = try POSIX.acquireExclusiveFileLock(at: bridgeSocketPath + ".spawn.lock", timeout: .seconds(4))
                        if whenIdle, try deferIfWorkStarted() {
                            deferred = true
                            try send(false, to: request.fileHandleForWriting)
                            continue
                        }
                        if whenIdle { try validateIdleReservation() }
                        try stopDesktop(before: min(deadline, .now + .seconds(6)), attempted: &desktopCloseAttempt)
                        try stopDaemon(requiresReservation: whenIdle, deadline: deadline)
                        guard ContinuousClock.now < deadline else {
                            throw ReleaseVerificationError.rejected("Preparing the desktop restart took too long.")
                        }
                        try send(true, to: request.fileHandleForWriting)
                    } catch {
                        try send(false, to: request.fileHandleForWriting)
                        throw error
                    }
                case "ready" where message["version"] == targetVersion:
                    try spawnLock?.close()
                    spawnLock = nil
                    let deadline = ContinuousClock.now + .seconds(28)
                    let health = stateDirectory.appendingPathComponent("health-\(UUID().uuidString)")
                    defer { try? FileManager.default.removeItem(at: health) }
                    do {
                        active = try launch(health: health)
                    } catch {
                        active = nil
                    }
                    let ready = awaitStartup(active, marker: health, deadline: deadline - .seconds(7))
                    if !ready {
                        stop(active, deadline: min(deadline, .now + .seconds(2)))
                        active = nil
                        spawnLock = try? POSIX.acquireExclusiveFileLock(at: bridgeSocketPath + ".spawn.lock", timeout: .seconds(2))
                        try? stopDaemon(deadline: min(deadline, .now + .seconds(2)))
                    }
                    try send(ready, to: request.fileHandleForWriting)
                case "installed" where active?.isRunning == true:
                    record(status: "installed", message: "Playhouse \(targetVersion) was installed.")
                    returned = true
                case "rolled_back":
                    try spawnLock?.close()
                    spawnLock = nil
                    record(status: "rolledBack", message: message["error"] ?? "The updated Playhouse did not open.")
                    if desktopCloseAttempt != nil { _ = try launch(health: nil) }
                    returned = true
                case "failed" where deferred:
                    returned = true
                case "failed":
                    throw ReleaseVerificationError.rejected(message["error"] ?? "The package installer failed.")
                default:
                    throw ReleaseVerificationError.rejected("The package installer returned an unexpected response.")
                }
            }
            trustedInstaller.waitUntilExit()
            if !returned {
                throw ReleaseVerificationError.rejected("Package administrator authorization did not complete.")
            }
        } catch {
            record(status: "failed", message: error.localizedDescription)
            // End the request before opening a window. If apt already ran,
            // the request's EOF makes the helper begin rollback.
            if trustedInstaller.isRunning { trustedInstaller.waitUntilExit() }
            stop(active, deadline: .now + .seconds(2))
            try? spawnLock?.close()
            spawnLock = nil
            if let desktopCloseAttempt {
                if isRunning(desktopCloseAttempt) {
                    _ = POSIX.terminateMatchingProcess(desktopCloseAttempt.processID, started: desktopCloseAttempt.started, force: true)
                }
                if waitForExit(desktopCloseAttempt, deadline: .now + .seconds(2)) { _ = try? launch(health: nil) }
            }
        }
    }

    private var bridgeSocketPath: String {
        let serviceName = environment["PLAYHOUSE_BRIDGE_SERVICE_NAME"] ?? AgentRunService.name
        return environment["PLAYHOUSE_BRIDGE_SOCKET_PATH"] ?? BridgeContract.socketURL(forServiceName: serviceName).path
    }

    private func deferIfWorkStarted() throws -> Bool {
        let connection = try BridgeSocketConnection.connect(to: bridgeSocketPath)
        defer { connection.close() }
        let authorization = try BridgeDaemonLauncher.request(BridgeRequest(
            command: "update.install", arguments: ["__authorizeWhenIdleVersion": .string(targetVersion)],
            dataDirectory: environment["PLAYHOUSE_DATA_DIRECTORY"], environment: environment
        ), over: connection, timeout: 3)
        guard authorization.ok, let idle = authorization.result?.object?["idle"]?.bool else {
            throw ReleaseVerificationError.rejected("Could not confirm that Playhouse is idle.")
        }
        return !idle
    }

    private func validateIdleReservation() throws {
        let connection = try BridgeSocketConnection.connect(to: bridgeSocketPath)
        defer { connection.close() }
        let response = try BridgeDaemonLauncher.request(BridgeRequest(
            command: "daemon.info", arguments: ["__requiresIdleInstallReservation": .boolean(true)]
        ), over: connection, timeout: 2)
        guard response.ok else {
            throw ReleaseVerificationError.rejected("The idle install reservation expired.")
        }
    }

    private func stopDesktop(before deadline: ContinuousClock.Instant, attempted: inout RunningDesktop?) throws {
        guard let data = try? Data(contentsOf: launchRecord),
              let record = try? JSONDecoder().decode(RunningDesktop.self, from: data),
              record.processID > 0,
              POSIX.executablePath(pid: record.processID) == application.path,
              isRunning(record) else { return }
        guard ContinuousClock.now < deadline, POSIX.terminateMatchingProcess(record.processID, started: record.started) else {
            throw ReleaseVerificationError.rejected("Playhouse was unable to quit before applying the update.")
        }
        attempted = record
        guard waitForExit(record, deadline: deadline) else {
            throw ReleaseVerificationError.rejected("Playhouse did not quit before the restart deadline.")
        }
    }

    private func stopDaemon(requiresReservation: Bool = false, deadline: ContinuousClock.Instant) throws {
        guard let connection = try? BridgeSocketConnection.connect(to: bridgeSocketPath) else {
            if requiresReservation { throw ReleaseVerificationError.rejected("The idle install reservation expired.") }
            return
        }
        defer { connection.close() }
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let budget = min(3, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
        guard budget > 0 else { throw ReleaseVerificationError.rejected("The restart deadline expired.") }
        let response = try BridgeDaemonLauncher.request(BridgeRequest(
            command: "daemon.shutdown", arguments: ["__requiresIdleInstallReservation": .boolean(requiresReservation)]
        ), over: connection, timeout: budget)
        guard let processID = response.result?.object?["processID"]?.int else {
            throw ReleaseVerificationError.rejected("The running Playhouse daemon did not stop.")
        }
        if let started = POSIX.processStartMicroseconds(pid: Int32(processID)),
           !waitForExit(RunningDesktop(processID: Int32(processID), started: started), deadline: deadline) {
            throw ReleaseVerificationError.rejected("The running Playhouse daemon did not stop.")
        }
    }

    private func launch(health: URL?) throws -> Process {
        let process = Process()
        process.executableURL = application
        var launchEnvironment = environment
        launchEnvironment["PLAYHOUSE_UPDATE_HEALTH_MARKER"] = health?.path
        process.environment = launchEnvironment
        try process.run()
        return process
    }

    private func awaitStartup(_ app: Process?, marker: URL, deadline: ContinuousClock.Instant) -> Bool {
        while app?.isRunning == true, ContinuousClock.now < deadline {
            if let data = try? Data(contentsOf: marker), String(decoding: data, as: UTF8.self) == targetVersion {
                return true
            }
            Thread.sleep(forTimeInterval: 0.08)
        }
        return false
    }

    private func stop(_ process: Process?, deadline: ContinuousClock.Instant) {
        guard let process, process.isRunning,
              let started = POSIX.processStartMicroseconds(pid: process.processIdentifier) else { return }
        let identity = RunningDesktop(processID: process.processIdentifier, started: started)
        process.terminate()
        if !waitForExit(identity, deadline: min(deadline, .now + .seconds(1))) {
            _ = POSIX.terminateMatchingProcess(identity.processID, started: identity.started, force: true)
            _ = waitForExit(identity, deadline: deadline)
        }
    }

    private func isRunning(_ identity: RunningDesktop) -> Bool {
        POSIX.processStartMicroseconds(pid: identity.processID) == identity.started && !POSIX.isZombie(pid: identity.processID)
    }

    private func waitForExit(_ identity: RunningDesktop, deadline: ContinuousClock.Instant) -> Bool {
        while ContinuousClock.now < deadline, isRunning(identity) {
            Thread.sleep(forTimeInterval: 0.04)
        }
        return !isRunning(identity)
    }

    private func send(_ proceed: Bool, to pipe: FileHandle) throws {
        try pipe.write(contentsOf: Data([proceed ? 1 : 0]))
    }

    private func readMessage(_ pipe: FileHandle) throws -> Data? {
        var message = Data()
        while let byte = try pipe.read(upToCount: 1), let value = byte.first {
            if value == 0x0A { return message }
            guard message.count < 1024 * 1024 else {
                throw ReleaseVerificationError.rejected("The package installer returned an oversized message.")
            }
            message.append(value)
        }
        return nil
    }

    private func record(status: String, message: String) {
        let result = UpdateInstallRecord(
            status: status, fromVersion: currentVersion, toVersion: targetVersion, message: message, finishedAt: Date()
        )
        guard let bytes = try? BridgeFraming.encoder.encode(result) else { return }
        try? bytes.write(to: PlayhouseRelease.installRecordURL(stateDirectory: stateDirectory), options: .atomic)
    }
}
#endif
