import Foundation
import PlayhouseCore

@main
enum LinuxPackageInstallerMain {
    static func main() {
        POSIX.ignoreBrokenInstallerPipes()
        do {
            try run()
        } catch {
            try? emit(["phase": "failed", "error": error.localizedDescription])
        }
    }

    private static func run() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.count == 2, arguments[0] == "--coordinate", !POSIX.isEffectiveRoot {
            guard let bytes = Data(base64Encoded: arguments[1]) else {
                throw ReleaseVerificationError.rejected("The update request could not be read.")
            }
            try JSONDecoder().decode(LinuxPackageInstallCoordinator.self, from: bytes).run()
            return
        }
        guard POSIX.isEffectiveRoot,
              let caller = ProcessInfo.processInfo.environment["PKEXEC_UID"].flatMap(UInt32.init), caller > 0,
              arguments.count == 4 else {
            throw ReleaseVerificationError.rejected("Use the Playhouse update authorization to replace the installed package.")
        }
        let files = arguments.map { URL(fileURLWithPath: $0) }
        let result = try LinuxPackageInstallTransaction.run(
            current: .init(manifest: files[0], archive: files[1]),
            candidate: .init(manifest: files[2], archive: files[3]),
            caller: caller
        ) {
            try emit(["phase": "prepare"])
            guard try POSIX.readLaunchAcknowledgement(timeout: .seconds(20)) else {
                throw ReleaseVerificationError.rejected("Playhouse could not close before the install.")
            }
        } acknowledgeLaunch: { release in
            try emit(["phase": "ready", "version": release.version])
            guard try POSIX.readLaunchAcknowledgement(timeout: .seconds(30)) else {
                throw ReleaseVerificationError.rejected("The updated Playhouse did not confirm that it opened.")
            }
        }
        switch result {
        case .installed: try emit(["phase": "installed"])
        case .rolledBack(let error): try emit(["phase": "rolled_back", "error": error])
        }
    }

    private static func emit(_ message: [String: String]) throws {
        let encoded = try JSONEncoder().encode(message)
        try FileHandle.standardOutput.write(contentsOf: encoded + Data([0x0A]))
    }
}
