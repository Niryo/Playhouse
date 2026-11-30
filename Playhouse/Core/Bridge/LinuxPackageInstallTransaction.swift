#if os(Linux)
import Foundation

/// The privileged process owns verified copies of both packages for the
/// lifetime of the install, including while the new app tries to launch.
package enum LinuxPackageInstallTransaction {
    package struct Files {
        package let manifest: URL
        package let archive: URL

        package init(manifest: URL, archive: URL) {
            self.manifest = manifest
            self.archive = archive
        }
    }

    package enum Result {
        case installed
        case rolledBack(String)
    }

    package static func run(
        current: Files, candidate: Files, caller: UInt32,
        prepareInstall: () throws -> Void, acknowledgeLaunch: (ReleaseInfo) throws -> Void
    ) throws -> Result {
        // All input paths come from the unprivileged desktop application.
        // The root helper's own verifier uses the bundled production trust key.
        guard POSIX.isEffectiveRoot else {
            throw ReleaseVerificationError.rejected("Installing an update requires package administrator authorization.")
        }
        let parent = URL(fileURLWithPath: "/var/cache/playhouse", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return try POSIX.withExclusiveFileLock(at: parent.appendingPathComponent("update.lock").path) {
            let scratch = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: scratch) }
            let prior = try copyAndVerify(current, into: scratch.appendingPathComponent("previous.deb"), owner: caller)
            let update = try copyAndVerify(candidate, into: scratch.appendingPathComponent("candidate.deb"), owner: caller)
            guard try installedVersion() == prior.release.version,
                  let currentVersion = PlayhouseVersion(prior.release.version),
                  let nextVersion = PlayhouseVersion(update.release.version), nextVersion > currentVersion else {
                throw ReleaseVerificationError.rejected("The installed version changed or the update version is not newer.")
            }

            try prepareInstall()
            do {
                try install(archive: update.archive, allowDowngrade: false)
                guard try installedVersion() == update.release.version else {
                    throw ReleaseVerificationError.rejected("The package manager did not install the requested version.")
                }
                try acknowledgeLaunch(update.release)
                return .installed
            } catch {
                let reason = error.localizedDescription
                if (try? installedVersion()) == prior.release.version {
                    throw ReleaseVerificationError.rejected("The update failed: \(reason) Playhouse \(prior.release.version) is still installed.")
                }
                do {
                    try install(archive: prior.archive, allowDowngrade: true)
                    guard try installedVersion() == prior.release.version else {
                        throw ReleaseVerificationError.rejected("The package manager did not restore the previous version.")
                    }
                    return .rolledBack(reason)
                } catch {
                    throw ReleaseVerificationError.rejected("The update failed: \(reason) Rollback failed: \(error.localizedDescription)")
                }
            }
        }
    }

    private static func copyAndVerify(
        _ request: Files, into target: URL, owner: UInt32
    ) throws -> (release: ReleaseInfo, archive: URL) {
        let manifest = try POSIX.openOwnedRegularFile(request.manifest, owner: owner)
        defer { try? manifest.close() }
        let signedBytes = try manifest.read(upToCount: 2 * 1024 * 1024 + 1) ?? Data()
        guard signedBytes.count <= 2 * 1024 * 1024 else {
            throw ReleaseVerificationError.rejected("The signed release manifest is too large.")
        }
        let release = try LinuxPackageRelease.signedRelease(signedBytes, publicKey: ReleaseSigningKey.publicKey)
        let source = try POSIX.openOwnedRegularFile(request.archive, owner: owner)
        defer { try? source.close() }
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw ReleaseVerificationError.rejected("Could not stage the signed package.")
        }
        let destination = try FileHandle(forWritingTo: target)
        defer { try? destination.close() }
        var received = 0
        while let chunk = try source.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            guard chunk.count <= release.asset.size - received else {
                throw ReleaseVerificationError.rejected("The staged package exceeds the signed size.")
            }
            try destination.write(contentsOf: chunk)
            received += chunk.count
        }
        try destination.synchronize()
        try LinuxPackageRelease.verifyArchive(at: target, release: release)
        return (release, target)
    }

    private static func installedVersion() throws -> String {
        let query = Process()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/dpkg-query")
        query.arguments = ["--show", "--showformat=${db:Status-Status} ${Version}", LinuxPackageRelease.packageName]
        query.environment = ["PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C"]
        let output = Pipe()
        query.standardOutput = output
        try query.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        query.waitUntilExit()
        let fields = String(decoding: result, as: UTF8.self).split(separator: " ")
        guard query.terminationStatus == 0, fields.count == 2, fields.first == "installed" else {
            throw ReleaseVerificationError.rejected("Could not read the installed Playhouse package version.")
        }
        return String(fields[1])
    }

    private static func install(archive: URL, allowDowngrade: Bool) throws {
        let apt = Process()
        apt.executableURL = URL(fileURLWithPath: "/usr/bin/apt-get")
        apt.environment = ["PATH": "/usr/sbin:/usr/bin:/sbin:/bin", "LC_ALL": "C", "DEBIAN_FRONTEND": "noninteractive"]
        var arguments = ["--yes", "--no-remove", "--no-install-recommends", "-o", "DPkg::Lock::Timeout=45"]
        if allowDowngrade { arguments += ["--allow-downgrades", "--reinstall"] }
        apt.arguments = arguments + ["install", archive.path]
        apt.standardInput = FileHandle.nullDevice
        apt.standardOutput = FileHandle.standardError
        try apt.run()
        apt.waitUntilExit()
        guard apt.terminationStatus == 0 else {
            throw ReleaseVerificationError.rejected("The package manager exited with status \(apt.terminationStatus).")
        }
    }
}
#endif
