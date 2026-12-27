#if os(Linux)
import Foundation

extension LinuxPackageRelease {
    package static var feedURL: URL {
        URL(string: "https://github.com/\(PlayhouseRelease.repository)/releases/latest/download/\(manifestAssetName)")!
    }
    package static let releaseAPIURL = URL(string: "https://api.github.com/repos/\(PlayhouseRelease.repository)/releases/latest")!

    package static func rollbackFeed(version: String) throws -> URL {
        guard let parsed = PlayhouseVersion(version), parsed.description == version else {
            throw ReleaseVerificationError.rejected("The installed package does not have a release version.")
        }
        return URL(string: "https://github.com/\(PlayhouseRelease.repository)/releases/download/v\(version)/\(manifestAssetName)")!
    }

    package static func archiveSet(version: String, stateDirectory: URL) -> LinuxPackageInstallTransaction.Files {
        let directory = stateDirectory.appendingPathComponent("packages", isDirectory: true)
        return LinuxPackageInstallTransaction.Files(
            manifest: directory.appendingPathComponent("\(version).json"),
            archive: directory.appendingPathComponent("\(version).deb")
        )
    }

    package static func staged(version: String, stateDirectory: URL) -> Bool {
        let files = archiveSet(version: version, stateDirectory: stateDirectory)
        return FileManager.default.fileExists(atPath: files.archive.path) &&
            FileManager.default.fileExists(atPath: files.manifest.path)
    }

    package static func discard(version: String, stateDirectory: URL) {
        guard let parsed = PlayhouseVersion(version), parsed.description == version else { return }
        let files = archiveSet(version: version, stateDirectory: stateDirectory)
        try? FileManager.default.removeItem(at: files.manifest)
        try? FileManager.default.removeItem(at: files.archive)
    }

    @MainActor
    package static func stage(
        _ bytes: Data, for release: ReleaseInfo, currentVersion: String, directory: URL,
        publicKey: String, onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        guard try signedRelease(bytes, publicKey: publicKey) == release, supports(release) else {
            throw ReleaseVerificationError.rejected("The offered manifest changed before download.")
        }
        let rollback = archiveSet(version: currentVersion, stateDirectory: directory)
        if let saved = try? Data(contentsOf: rollback.manifest),
           let previous = try? signedRelease(saved, publicKey: publicKey),
           previous.version == currentVersion, (try? verifyArchive(at: rollback.archive, release: previous)) != nil {
            onProgress(0.5)
        } else {
            let previousBytes = try await ReleaseDownload.data(from: try rollbackFeed(version: currentVersion))
            let previous = try signedRelease(previousBytes, publicKey: publicKey)
            guard previous.version == currentVersion else {
                throw ReleaseVerificationError.rejected("Could not verify a rollback archive for Playhouse \(currentVersion).")
            }
            try await downloadPackage(previous, signedManifest: previousBytes, to: rollback) { onProgress($0 / 2) }
        }
        let update = archiveSet(version: release.version, stateDirectory: directory)
        try await downloadPackage(release, signedManifest: bytes, to: update) { onProgress(0.5 + $0 / 2) }
    }

    @MainActor
    private static func downloadPackage(
        _ release: ReleaseInfo, signedManifest: Data, to files: LinuxPackageInstallTransaction.Files,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws {
        guard let asset = URL(string: release.asset.url), asset.scheme == "https" else {
            throw ReleaseVerificationError.rejected("The signed package has an invalid download address.")
        }
        let parent = files.archive.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let work = parent.appendingPathComponent(UUID().uuidString).appendingPathExtension("deb")
        defer { try? manager.removeItem(at: work) }
        try await ReleaseDownload.fetch(asset, to: work, onProgress: onProgress)
        try Task.checkCancellation()
        try await Task.detached { try verifyArchive(at: work, release: release) }.value
        try Task.checkCancellation()
        // Stage consumption requires both files. Publish the manifest last so
        // a process interrupted here never reports a partially copied archive.
        try? manager.removeItem(at: files.manifest)
        if manager.fileExists(atPath: files.archive.path) {
            try manager.removeItem(at: files.archive)
        }
        try manager.moveItem(at: work, to: files.archive)
        try signedManifest.write(to: files.manifest, options: .atomic)
    }
}
#endif
