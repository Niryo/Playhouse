import Foundation
import GRDB

@MainActor
package enum PlayhouseStore {
    private static var lifecycleGateHeld = false
    private static var lifecycleGateWaiters: [CheckedContinuation<Void, Never>] = []

    nonisolated package static let storeFileName = "Playhouse-v3.sqlite"

    nonisolated package static func storeURL(dataDirectory: String? = nil) throws -> URL {
        if let dataDirectory {
            if !PlayhouseAppIdentity.isTestBundle {
                let requested = URL(fileURLWithPath: dataDirectory, isDirectory: true)
                    .resolvingSymlinksInPath().standardizedFileURL
                let expected = try PlayhouseAppIdentity.defaultDataDirectory()
                    .resolvingSymlinksInPath().standardizedFileURL
                guard requested == expected else {
                    throw StoreSchemaRepairError("This Playhouse worktree app cannot open another app’s task store.")
                }
            }
            return URL(fileURLWithPath: dataDirectory, isDirectory: true).appendingPathComponent(storeFileName)
        }
        let supportDirectory = try PlayhouseAppIdentity.defaultDataDirectory()
        return supportDirectory.appendingPathComponent(storeFileName)
    }

    package static func makeContainer(dataDirectory: String? = nil) async throws -> PlayhouseModelContainer {
        let url = try prepareStoreURL(dataDirectory: dataDirectory)
        do {
            let result = try await PlayhouseBackgroundOperation.run { try openStore(at: url) }
            return openedContainer(result)
        } catch {
            recordOpenFailure(error, at: url)
            throw error
        }
    }

    private static func prepareStoreURL(dataDirectory: String?) throws -> URL {
        try validateTestDataDirectory(dataDirectory)
        let storeURL: URL
        do {
            storeURL = try Self.storeURL(dataDirectory: dataDirectory)
        } catch {
            // A rejected linked-app override must not send diagnostics to that foreign store directory.
            let profileDirectory = PlayhouseAppIdentity.worktreeKey != nil
                ? try? PlayhouseAppIdentity.defaultDataDirectory().path : nil
            PlayhouseDiagnostics.useDataDirectory(profileDirectory)
            PlayhouseDiagnostics.recordAndFlush(
                "persistence.store.path.failed",
                fields: PlayhouseDiagnostics.errorFields(error, includeUserInfoDetails: true)
                    .merging(["phase": "resolve-store-path"]) { _, new in new }
            )
            throw error
        }
        PlayhouseDiagnostics.useDataDirectory(dataDirectory)
        return storeURL
    }

    private struct StoreOpening: Sendable {
        let container: PlayhouseModelContainer
        let reports: [SwiftDataStoreMigration.Report]
    }

    private static func openedContainer(_ result: StoreOpening) -> PlayhouseModelContainer {
        for report in result.reports {
            PlayhouseDiagnostics.recordAndFlush(report.event, fields: report.fields)
        }
        return result.container
    }

    private static func recordOpenFailure(_ error: Error, at url: URL) {
        var fields = PlayhouseDiagnostics.errorFields(error, includeUserInfoDetails: true)
        fields.merge(PlayhouseDiagnostics.storeContextFields(for: url)) { _, new in new }
        fields.merge(Self.schemaProbeFields(at: url)) { _, new in new }
        fields["phase"] = "model-container-open"
        PlayhouseDiagnostics.recordAndFlush("persistence.store.open.failed", fields: fields)
    }

    nonisolated private static func openStore(at url: URL) throws -> StoreOpening {
        try openLock.withLock {
            if let open = openContainer(at: url) { return StoreOpening(container: open, reports: []) }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try withSchemaRepairLock(at: url) {
                let container = try PlayhouseModelContainer(storeURL: url)
                let reports = SwiftDataStoreMigration.recover(in: container)
                openContainers[url.standardizedFileURL.path] = (container, fileNumber(url))
                return StoreOpening(container: container, reports: reports)
            }
        }
    }

    /// One open container per store file for the life of the process (the daemon opens the
    /// store for every request). A file replaced since it was opened gets a new container.
    nonisolated private static let openLock = NSLock()
    nonisolated(unsafe) private static var openContainers: [String: (container: PlayhouseModelContainer, fileNumber: Int?)] = [:]

    nonisolated private static func openContainer(at storeURL: URL) -> PlayhouseModelContainer? {
        guard let open = openContainers[storeURL.standardizedFileURL.path],
              let current = fileNumber(storeURL), current == open.fileNumber else { return nil }
        return open.container
    }

    nonisolated private static func fileNumber(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.intValue
    }

    private static func validateTestDataDirectory(_ dataDirectory: String?) throws {
        #if DEBUG
        guard PlayhouseAppIdentity.isTestBundle else { return }
        guard let dataDirectory, !dataDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoreSchemaRepairError("A Playhouse test bundle requires an isolated data directory.")
        }
        let path = URL(fileURLWithPath: dataDirectory, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.path
        let allowedRoots = [FileManager.default.temporaryDirectory.path, "/tmp"]
            .map { URL(fileURLWithPath: $0, isDirectory: true).resolvingSymlinksInPath().standardizedFileURL.path }
        guard allowedRoots.contains(where: { path.hasPrefix($0 + "/") }) else {
            throw StoreSchemaRepairError("A Playhouse test bundle requires an isolated temporary data directory.")
        }
        for suffix in ["", "-wal", "-shm"] {
            let candidate = URL(fileURLWithPath: dataDirectory, isDirectory: true)
                .appendingPathComponent(storeFileName + suffix)
            if POSIX.isSymbolicLink(candidate.path) {
                throw StoreSchemaRepairError("A Playhouse test bundle cannot open a linked task store.")
            }
        }
        #endif
    }

    /// Probe the task schema only after a persistence failure, so the diagnostic names a missing
    /// table or column rather than only an SQLite error code.
    nonisolated package static func schemaProbeFields(at storeURL: URL?) -> [String: String] {
        guard let storeURL else { return ["schemaProbeResult": "store-path-unavailable"] }
        guard FileManager.default.fileExists(atPath: storeURL.path) else { return ["schemaProbeResult": "store-missing"] }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(0.25)
        func failure(_ result: String, _ error: Error) -> [String: String] {
            var fields = ["schemaProbeResult": result]
            if let error = error as? DatabaseError {
                fields["schemaProbeSQLiteCode"] = String(error.extendedResultCode.rawValue)
                fields["schemaProbeSQLiteMessage"] = String((error.message ?? error.description).prefix(2_048))
            } else {
                fields["schemaProbeSQLiteMessage"] = String(String(describing: error).prefix(2_048))
            }
            return fields
        }
        let queue: DatabaseQueue
        do {
            queue = try DatabaseQueue(path: storeURL.path, configuration: configuration)
        } catch {
            return failure("open-failed", error)
        }
        do {
            // A zero-row query naming every persisted column validates the table and column
            // names without reading task data.
            try queue.read { db in _ = try Row.fetchAll(db, sql: "SELECT \(ModelStoreSchema.columnList(BoardTask.self)) FROM board_tasks LIMIT 0") }
            return ["schemaProbeResult": "ok"]
        } catch {
            return failure("prepare-failed", error)
        }
    }

    nonisolated private static func withSchemaRepairLock<T>(at storeURL: URL, _ body: () throws -> T) throws -> T {
        let lockURL = storeURL.deletingLastPathComponent().appendingPathComponent("store-schema-repair.lock")
        return try POSIX.withExclusiveFileLock(at: lockURL.path, body)
    }

    @MainActor
    package static func prepareLifecycle(container: PlayhouseModelContainer, dataDirectory: String? = nil) async throws {
        let storeURL = try Self.storeURL(dataDirectory: dataDirectory)
        let directory = storeURL.deletingLastPathComponent()
        let marker = directory.appendingPathComponent("task-lifecycle-v2-reset")
        // The daemon prepares the store for every request. Once the reset is done its marker
        // is enough, so those requests skip the gate and the file lock.
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        await Self.acquireLifecycleGate()
        defer { Self.releaseLifecycleGate() }
        let lockURL = directory.appendingPathComponent("task-lifecycle-v2-reset.lock")
        let lockDescriptor = try await Self.acquireLifecycleLock(at: lockURL)
        defer { _ = POSIX.close(lockDescriptor) }
        guard !FileManager.default.fileExists(atPath: marker.path) else { return }

        // Recovery may be opening a legacy profile with no lifecycle marker. The old
        // rollout deleted all tasks, which would also delete recovered and current rows.
        if try await PlayhouseBackgroundOperation.run({
            try SwiftDataStoreMigration.supersedesLifecycleReset(in: container)
        }) {
            try Data("1\n".utf8).write(to: marker, options: .atomic)
            return
        }

        let context = PlayhouseModelContext(container: container)
        let dirtyWorktrees = try await BoardTaskManager(modelContext: context).resetAllTasksForLifecycle()
        if !dirtyWorktrees.isEmpty {
            let notice = directory.appendingPathComponent("task-lifecycle-v2-notice.json")
            try JSONEncoder().encode(dirtyWorktrees).write(to: notice, options: .atomic)
        }
        try Data("1\n".utf8).write(to: marker, options: .atomic)
    }

    private static func acquireLifecycleGate() async {
        guard lifecycleGateHeld else {
            lifecycleGateHeld = true
            return
        }
        await withCheckedContinuation { continuation in
            lifecycleGateWaiters.append(continuation)
        }
    }

    private static func releaseLifecycleGate() {
        guard !lifecycleGateWaiters.isEmpty else {
            lifecycleGateHeld = false
            return
        }
        lifecycleGateWaiters.removeFirst().resume()
    }

    private static func acquireLifecycleLock(at url: URL) async throws -> Int32 {
        try await Task.detached(priority: .utility) {
            let descriptor = POSIX.open(url.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else {
                throw StoreLifecycleLockError(message: "Couldn't open the task-store lifecycle lock (errno \(errno)).")
            }
            var lock = flock()
            lock.l_type = Int16(F_WRLCK)
            lock.l_whence = Int16(SEEK_SET)
            while POSIX.fcntl(descriptor, F_SETLK, &lock) != 0 {
                if errno == EACCES || errno == EAGAIN {
                    usleep(50_000)
                    continue
                }
                let code = errno
                _ = POSIX.close(descriptor)
                throw StoreLifecycleLockError(message: "Couldn't acquire the task-store lifecycle lock (errno \(code)).")
            }
            return descriptor
        }.value
    }

    package static func takeLifecycleResetNotice(dataDirectory: String? = nil) -> [String] {
        guard let directory = try? Self.storeURL(dataDirectory: dataDirectory).deletingLastPathComponent() else { return [] }
        let notice = directory.appendingPathComponent("task-lifecycle-v2-notice.json")
        guard let data = try? Data(contentsOf: notice),
              let paths = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        try? FileManager.default.removeItem(at: notice)
        return paths
    }
}
