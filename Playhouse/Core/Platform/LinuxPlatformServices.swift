#if canImport(CPlayhouseSound)
import CPlayhouseSound
import Foundation

final class LinuxPlatformServices: UnavailablePlatformServices {
    private let sound: OpaquePointer?

    override init() {
        var context: OpaquePointer?
        sound = ca_context_create(&context) == CA_SUCCESS ? context : nil
        super.init()
    }

    deinit {
        if let sound { ca_context_destroy(sound) }
    }

    override func playSystemSound(named name: String, muted: Bool) -> (played: Bool, muted: Bool) {
        let event: String
        switch name {
        case "Glass": event = "complete"
        case "Ping": event = "message-new-instant"
        default: return (false, false)
        }
        guard let sound else { return (false, false) }
        let played = playhouse_play_sound(sound, event, muted ? 1 : 0) == CA_SUCCESS
        return (played, played && muted)
    }

    package override var schedulerAgentStatus: SchedulerAgentStatus {
        guard PlayhouseAppIdentity.siblingExecutable("playhouse")?.resolvingSymlinksInPath().path == "/usr/lib/playhouse/playhouse",
              FileManager.default.fileExists(atPath: "/usr/lib/systemd/user/playhouse-scheduler.timer"),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/systemctl"),
              let runtime = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"],
              FileManager.default.fileExists(atPath: runtime + "/bus") else {
            return .unavailable
        }
        return (try? schedulerCommand(["is-active", "--quiet"])) == 0 ? .enabled : .notRegistered
    }

    package override func registerSchedulerAgent() throws {
        try changeSchedulerRegistration(["enable", "--now"])
    }

    package override func unregisterSchedulerAgent() throws {
        try changeSchedulerRegistration(["disable", "--now"])
    }

    /// The installed user timer runs with systemd's environment, even if its caller
    /// started Playhouse with a different XDG store. A unit with external environment
    /// files can choose its own store and is left to the user to manage.
    func schedulerUsesStore(_ storeURL: URL) -> Bool {
        let busName = "org.freedesktop.systemd1"
        let manager = "/org/freedesktop/systemd1"
        guard schedulerAgentStatus != .unavailable,
              let unit = (schedulerBus(["call", busName, manager, "\(busName).Manager", "LoadUnit", "s",
                                        "playhouse-scheduler.service"]) as? [String])?.first else { return false }
        func property(_ name: String, path: String? = nil, interface: String = "Service") -> Any? {
            schedulerBus(["get-property", busName, path ?? unit, "\(busName).\(interface)", name])
        }
        guard let systemdEnvironment = property("Environment", path: manager, interface: "Manager") as? [String],
              let overrides = property("Environment") as? [String],
              let files = property("EnvironmentFiles") as? [Any], files.isEmpty,
              let unset = property("UnsetEnvironment") as? [String] else { return false }
        let assignment = (systemdEnvironment + overrides).last { $0.hasPrefix("XDG_DATA_HOME=") }
        let dataHome = assignment.flatMap { value in
            unset.contains("XDG_DATA_HOME") || unset.contains(value) ? nil : String(value.dropFirst("XDG_DATA_HOME=".count))
        }
        let expected = PlayhouseAppIdentity.linuxDataDirectory(dataHome: dataHome)
        return storeURL.deletingLastPathComponent().resolvingSymlinksInPath() == expected.resolvingSymlinksInPath()
    }

    private func schedulerBus(_ arguments: [String]) -> Any? {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/timeout")
        command.arguments = ["--kill-after=1s", "3s", "/usr/bin/busctl", "--user", "--json=short"] + arguments
        command.standardInput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        let output = Pipe()
        command.standardOutput = output
        do {
            try command.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            command.waitUntilExit()
            guard command.terminationStatus == 0 else { return nil }
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"]
        } catch { return nil }
    }

    private func changeSchedulerRegistration(_ arguments: [String]) throws {
        let status = try schedulerCommand(arguments)
        guard status == 0 else {
            throw NSError(domain: "PlayhouseScheduler", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "systemd could not change the Playhouse scheduler (exit \(status))."
            ])
        }
    }

    private func schedulerCommand(_ arguments: [String]) throws -> Int32 {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/timeout")
        command.arguments = ["--kill-after=1s", "3s", "/usr/bin/systemctl", "--user", "--no-ask-password", "--no-pager"]
            + arguments + ["playhouse-scheduler.timer"]
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        return command.terminationStatus
    }
}
#endif
