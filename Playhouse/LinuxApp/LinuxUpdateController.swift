#if os(Linux)
import Foundation
import Observation
import PlayhouseCore

@MainActor
@Observable
final class LinuxUpdateController {
    private let client: DaemonClient
    private var loop: Task<Void, Never>?
    private(set) var status: UpdateStatus?
    private(set) var error: String?
    private(set) var isUpdating = false

    init(client: DaemonClient) {
        self.client = client
    }

    func start() {
        guard loop == nil, let build = LinuxPackageRelease.InstalledBuild.current,
              build.channel == PlayhouseRelease.stableChannel else { return }
        loop = Task { [weak self] in
            guard let self else { return }
            let environment = ProcessInfo.processInfo.environment
            guard let store = try? PlayhouseStore.storeURL(dataDirectory: environment["PLAYHOUSE_DATA_DIRECTORY"]) else { return }
            let directory = store.deletingLastPathComponent().appendingPathComponent("Updates", isDirectory: true)
            await opened(build: build, directory: directory)
            await refresh("update.check", ["kind": .string("launch")], quietly: true)
            var nextCheck = ContinuousClock.now.advanced(by: .seconds(3600))
            while !Task.isCancelled {
                let following = ["waiting", "installing"].contains(status?.phase ?? "")
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                do {
                    if try LinuxPackageInstallCoordinator.startPending(in: directory) {
                        await refresh("update.status", quietly: true)
                    }
                } catch {
                    self.error = error.localizedDescription
                }
                if following {
                    await refresh("update.launched", quietly: true)
                } else if ContinuousClock.now >= nextCheck {
                    await refresh("update.check", ["kind": .string("automatic")], quietly: true)
                    nextCheck = ContinuousClock.now.advanced(by: .seconds(3600))
                }
            }
        }
    }

    func update() async {
        guard !isUpdating, let status else { return }
        isUpdating = true
        defer { isUpdating = false }
        if status.phase != "ready" {
            guard status.phase == "available" || status.phase == "failed" else { return }
            self.status?.phase = "downloading"
            do {
                let result = try await client.call("update.download") { [weak self] event in
                    guard event.type == "update_progress" else { return }
                    self?.status?.progress = event.payload.object?["progress"]?.double
                }
                self.status = try result.decoded(UpdateStatus.self)
            } catch {
                await refresh("update.status", quietly: true)
                if (error as? BridgeCommandError)?.code != "update_cancelled" {
                    self.error = error.localizedDescription
                }
                return
            }
        }
        await install(whenIdle: true)
    }

    func check() async {
        await refresh("update.check", ["kind": .string("manual")])
    }

    func cancel() async {
        await refresh("update.cancel")
    }

    func dismissNotice() async {
        await refresh("update.dismiss-notice")
    }

    func install(whenIdle: Bool) async {
        do {
            let result = try await client.call("update.install", ["whenIdle": .boolean(whenIdle)])
            status = try result.object?["status"]?.decoded(UpdateStatus.self)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func opened(build: LinuxPackageRelease.InstalledBuild, directory: URL) async {
        let environment = ProcessInfo.processInfo.environment
        do {
            try LinuxPackageInstallCoordinator.RunningDesktop.publish(in: directory)
            let result = try await client.call("update.launched")
            status = try result.decoded(UpdateStatus.self)
            if let marker = environment["PLAYHOUSE_UPDATE_HEALTH_MARKER"] {
                let url = URL(fileURLWithPath: marker).standardizedFileURL
                guard url.deletingLastPathComponent().path == directory.standardizedFileURL.path,
                      url.lastPathComponent.hasPrefix("health-") else { return }
                try Data(build.version.utf8).write(to: url, options: .atomic)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refresh(
        _ command: String, _ arguments: [String: BridgeValue] = [:], quietly: Bool = false
    ) async {
        do {
            let result = try await client.call(command, arguments)
            status = try result.decoded(UpdateStatus.self)
            if !quietly { error = nil }
        } catch {
            if !quietly { self.error = error.localizedDescription }
            // A failed check or download changes the phase (a manual check's failure keeps the
            // offer); show what the daemon now reports.
            if command != "update.status", let current = try? await client.call("update.status"),
               let decoded = try? current.decoded(UpdateStatus.self) {
                status = decoded
            }
        }
    }
}
#endif
