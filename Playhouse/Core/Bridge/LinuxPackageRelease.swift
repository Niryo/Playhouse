#if os(Linux)
import Foundation

/// The installed Debian package and the signed archive used to update it.
package enum LinuxPackageRelease {
    package static let packageName = "playhouse"
    package static let architecture = "arm64"
    package static let manifestAssetName = "playhouse-linux-release.json"
    package static let installDirectory = URL(fileURLWithPath: "/usr/lib/playhouse", isDirectory: true)

    package struct InstalledBuild: Codable, Equatable {
        package var version: String
        package var build: String
        package var commit: String
        package var channel: String

        package static var current: Self? {
            guard let executable = POSIX.currentExecutablePath(),
                  URL(fileURLWithPath: executable).deletingLastPathComponent() == installDirectory,
                  let data = try? Data(contentsOf: installDirectory.appendingPathComponent("release.json")),
                  let build = try? JSONDecoder().decode(Self.self, from: data),
                  PlayhouseVersion(build.version) != nil else { return nil }
            return build
        }
    }

    package static func signedRelease(_ data: Data, publicKey: String) throws -> ReleaseInfo {
        let release = try ReleaseManifestVerifier.verify(data, publicKey: publicKey)
        struct PlatformClaim: Decodable { let platform: String }
        let envelope = try JSONDecoder().decode(SignedReleaseManifest.self, from: data)
        guard let payload = Data(base64Encoded: envelope.payload),
              let target = try? JSONDecoder().decode(PlatformClaim.self, from: payload),
              target.platform == "linux" else {
            throw ReleaseVerificationError.rejected("The signed manifest does not describe a Linux package.")
        }
        return release
    }

    package static func supports(_ release: ReleaseInfo) -> Bool {
        guard release.architecture == architecture,
              ReleaseInfo.machineArchitecture == architecture,
              release.asset.name == "playhouse_\(release.version)_arm64.deb",
              let installed = distributionVersion() else { return false }
        guard let minimum = release.minimumSystemVersion else { return true }
        guard let actual = PlayhouseVersion(installed) ?? PlayhouseVersion(installed + ".0"),
              let required = PlayhouseVersion(minimum) ?? PlayhouseVersion(minimum + ".0") else { return false }
        return actual >= required
    }

    package static func verifyArchive(at archive: URL, release: ReleaseInfo) throws {
        guard supports(release) else {
            throw ReleaseVerificationError.rejected("This release is not an Ubuntu arm64 Playhouse package.")
        }
        let values = try archive.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              values.fileSize == release.asset.size else {
            throw ReleaseVerificationError.rejected("The downloaded package has an unexpected size.")
        }
        let digest = try ReleaseManifestVerifier.sha256(ofFile: archive)
        guard digest == release.asset.sha256.lowercased() else {
            throw ReleaseVerificationError.rejected("The downloaded package does not match its signed SHA-256.")
        }
        let processor = Process()
        processor.executableURL = URL(fileURLWithPath: "/usr/bin/dpkg-deb")
        processor.arguments = ["--field", archive.path, "Package", "Version", "Architecture"]
        processor.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        processor.standardOutput = output
        try processor.run()
        let metadata = output.fileHandleForReading.readDataToEndOfFile()
        processor.waitUntilExit()
        let fields = Set(String(decoding: metadata, as: UTF8.self).split(separator: "\n").map(String.init))
        guard processor.terminationStatus == 0, fields == [
            "Package: \(packageName)", "Version: \(release.version)", "Architecture: \(architecture)",
        ] else {
            throw ReleaseVerificationError.rejected("The package name, version, or architecture does not match its signed release.")
        }
    }

    /// Checks an installation folder (the installed /usr/lib/playhouse or a copy of it) against the
    /// files its Debian package installed: every file must be one the package lists, unchanged, and
    /// none may be missing. `update verify-bundle` uses it, as macOS checks an app bundle's signature.
    package static func verifyInstallation(at root: URL, expectedVersion: String?) throws -> InstalledBuild {
        func run(_ executable: String, _ arguments: [String]) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw ReleaseVerificationError.rejected("\(executable) exited with status \(process.terminationStatus).")
            }
            return String(decoding: data, as: UTF8.self)
        }
        guard let data = try? Data(contentsOf: root.appendingPathComponent("release.json")),
              let build = try? JSONDecoder().decode(InstalledBuild.self, from: data),
              PlayhouseVersion(build.version) != nil else {
            throw ReleaseVerificationError.rejected("\(root.path) is not a Playhouse installation.")
        }
        if let expectedVersion, build.version != expectedVersion {
            throw ReleaseVerificationError.rejected("The installation is Playhouse \(build.version), not \(expectedVersion).")
        }
        guard try run("/usr/bin/dpkg-query", ["--show", "--showformat=${Version}", packageName]) == build.version else {
            throw ReleaseVerificationError.rejected("The installed \(packageName) package isn't Playhouse \(build.version).")
        }
        let prefix = String(installDirectory.path.dropFirst()) + "/"
        var listed: [String: String] = [:]
        for name in ["\(packageName):\(architecture)", packageName] {
            guard let sums = try? String(contentsOfFile: "/var/lib/dpkg/info/\(name).md5sums", encoding: .utf8) else { continue }
            for line in sums.split(separator: "\n") {
                let columns = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard columns.count == 2 else { continue }
                let path = columns[1].trimmingCharacters(in: .whitespaces)
                if path.hasPrefix(prefix) { listed[String(path.dropFirst(prefix.count))] = String(columns[0]) }
            }
            break
        }
        guard !listed.isEmpty else {
            throw ReleaseVerificationError.rejected("The \(packageName) package lists no installed files.")
        }
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        var found: [String] = []
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey])
        while let url = walker?.nextObject() as? URL {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values.isDirectory == true { continue }
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard values.isRegularFile == true, path.hasPrefix(base) else {
                throw ReleaseVerificationError.rejected("\(url.path) isn't a file of the installed package.")
            }
            found.append(String(path.dropFirst(base.count)))
        }
        guard Set(found) == Set(listed.keys) else {
            let extra = Set(found).subtracting(listed.keys).sorted()
            let missing = Set(listed.keys).subtracting(found).sorted()
            throw ReleaseVerificationError.rejected(
                "The installation doesn't match its package: added \(extra.joined(separator: ", ")), missing \(missing.joined(separator: ", "))."
            )
        }
        let sums = try run("/usr/bin/md5sum", found.sorted().map { base + $0 })
        for line in sums.split(separator: "\n") {
            let columns = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard columns.count == 2 else { continue }
            let relative = String(columns[1].trimmingCharacters(in: .whitespaces).dropFirst(base.count))
            guard listed[relative] == String(columns[0]) else {
                throw ReleaseVerificationError.rejected("\(relative) changed after the package installed it.")
            }
        }
        return build
    }

    private static func distributionVersion() -> String? {
        guard let contents = try? String(contentsOfFile: "/etc/os-release", encoding: .utf8) else { return nil }
        let fields = contents.split(separator: "\n").reduce(into: [String: String]()) { fields, line in
            let columns = line.split(separator: "=", maxSplits: 1)
            guard columns.count == 2 else { return }
            fields[String(columns[0])] = String(columns[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        guard fields["ID"] == "ubuntu" else { return nil }
        return fields["VERSION_ID"]
    }
}
#endif
