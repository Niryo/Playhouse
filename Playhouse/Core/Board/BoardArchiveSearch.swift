import Foundation
import GRDB

package enum ArchiveSearchScope: String, Sendable {
    case all, titles, content
}

/// The panel needs presentation data only. Full task records remain available to CLI callers.
package struct ArchiveTaskSummary: Codable, Sendable {
    package let id: UUID
    package let title: String
    package let createdAt: Date
    package let repositoryWorktrees: [RepositoryWorktreeRecord]
    package let pastRepositoryWorktrees: [RepositoryWorktreeRecord]
    package let linkedPullRequests: [LinkedPullRequestRecord]

    init(task: BoardTask) {
        id = task.id
        title = task.title
        createdAt = task.createdAt
        repositoryWorktrees = task.repositoryWorktrees
        pastRepositoryWorktrees = task.pastRepositoryWorktrees
        linkedPullRequests = task.linkedPullRequests
    }
}

extension BoardTaskManager {
    package func searchArchive(query: String, scope: ArchiveSearchScope, compact: Bool) async throws -> BridgeValue {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw BridgeCommandError(code: "invalid_argument", message: "Archive search query can't be blank.")
        }

        let container = modelContext.container
        let status = TaskStatus.done.rawValue
        let schedule = TaskScheduleKind.recurring.rawValue
        let snapshot = try await PlayhouseBackgroundOperation.run(priority: .userInitiated) {
            try container.pool.read { db in
                let tasks = try Row.fetchCursor(db, sql: """
                    SELECT id, title FROM board_tasks
                    WHERE statusRawValue = ? AND scheduleKindRawValue IS NOT ? AND legacyStandaloneChatMarker IS NOT 1
                    ORDER BY createdAt DESC, id
                    """, arguments: [status, schedule])
                var titles: [String] = []
                var remaining: [String] = []
                while let task = try tasks.next() {
                    let id: String = task["id"]
                    let title: String = task["title"]
                    if title.localizedCaseInsensitiveContains(query) {
                        titles.append(id)
                    } else {
                        remaining.append(id)
                    }
                }
                return (titles, remaining)
            }
        }

        try Task.checkCancellation()
        let (titles, remaining) = snapshot
        var ids = scope == .content ? [] : titles
        if scope != .titles {
            let directory = container.storeURL.deletingLastPathComponent()
            let store = try await PlayhouseBackgroundOperation.run {
                try ConversationTranscriptStore.open(directory: directory).archiveIndex
            }
            if !remaining.isEmpty {
                let cancellation = ArchiveSearchCancellation()
                let content = try await cancellation.run {
                    try await PlayhouseBackgroundOperation.run(priority: .userInitiated) {
                        try cancellation.check()
                        let result = try store.matches(Set(remaining), query: query, checkCancellation: cancellation.check)
                        return (remaining.filter { result.matches.contains($0) }, result.pending)
                    }
                }
                ids.append(contentsOf: content.0)
                if !content.1.isEmpty {
                    Self.scheduleArchiveBackfill(store, container: container, eligible: remaining.filter { content.1.contains($0) }, reconcile: false)
                }
            }
        }

        try Task.checkCancellation()
        let matchingIDs = ids
        return try await PlayhouseBackgroundOperation.run(priority: .userInitiated) {
            try container.pool.read { db in
                let columns = compact
                    ? "id, title, createdAt, repositoryWorktreesData, pastRepositoryWorktreesData, linkedPullRequestsData"
                    : ModelStoreSchema.columnList(BoardTask.self)
                var records: [String: BoardTaskRecord] = [:]
                var summaries: [String: ArchiveTaskSummary] = [:]
                for start in stride(from: 0, to: matchingIDs.count, by: 400) {
                    let batch = matchingIDs[start..<min(start + 400, matchingIDs.count)]
                    let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
                    let rows = try Row.fetchCursor(db, sql: """
                        SELECT \(columns) FROM board_tasks
                        WHERE statusRawValue = ? AND scheduleKindRawValue IS NOT ? AND legacyStandaloneChatMarker IS NOT 1 AND id IN (\(placeholders))
                        """, arguments: StatementArguments([status, schedule] + batch))
                    while let row = try rows.next() {
                        let task: BoardTask = try ModelStoreSchema.makeModel(from: row)
                        if compact {
                            summaries[task.id.uuidString] = ArchiveTaskSummary(task: task)
                        } else {
                            records[task.id.uuidString] = BoardTaskRecord(task: task, includeDraftImages: false)
                        }
                    }
                }
                if compact {
                    return try PlayhouseBridgeRuntime.value(matchingIDs.compactMap { summaries[$0] })
                }
                return try PlayhouseBridgeRuntime.value(matchingIDs.compactMap { records[$0] })
            }
        }
    }

    private static var archiveBackfills: Set<URL> = []
    private static var archiveStartupScans: Set<URL> = []

    /// The daemon's first maintenance tick backfills archives that predate the index.
    func startArchiveIndexMaintenance() {
        let container = modelContext.container
        let directory = container.storeURL.deletingLastPathComponent()
        guard Self.archiveStartupScans.insert(directory).inserted else { return }
        BridgeBackgroundWork.start(countsAsWorkForUpdate: false) {
            do {
                let (index, eligible) = try await PlayhouseBackgroundOperation.run {
                    let index = try ConversationTranscriptStore.open(directory: directory).archiveIndex
                    let eligible = try container.pool.read { db in
                        try String.fetchAll(db, sql: """
                            SELECT id FROM board_tasks WHERE statusRawValue = ? AND scheduleKindRawValue IS NOT ? AND legacyStandaloneChatMarker IS NOT 1
                            ORDER BY createdAt DESC, id
                            """, arguments: [TaskStatus.done.rawValue, TaskScheduleKind.recurring.rawValue])
                    }
                    return (index, eligible)
                }
                if index.isAvailable { Self.scheduleArchiveBackfill(index, container: container, eligible: eligible, reconcile: true) }
            } catch {
                PlayhouseDiagnostics.record("archive.index.startup_failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
        }
    }

    func refreshArchiveIndex(for taskID: UUID) {
        let container = modelContext.container
        BridgeBackgroundWork.start(countsAsWorkForUpdate: false) {
            do {
                try await PlayhouseBackgroundOperation.run {
                    let index = try ConversationTranscriptStore.open(directory: container.storeURL.deletingLastPathComponent()).archiveIndex
                    guard index.isAvailable else { return }
                    try Self.refreshArchiveIndex(index, container: container, taskID: taskID.uuidString)
                }
            } catch {
                PlayhouseDiagnostics.record("archive.index.task_failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
        }
    }

    private nonisolated static func refreshArchiveIndex(
        _ index: ArchiveTranscriptIndex, container: PlayhouseModelContainer, taskID: String
    ) throws {
        try index.refresh(taskID: taskID) {
            try container.pool.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM board_tasks
                        WHERE id = ? AND statusRawValue = ? AND scheduleKindRawValue IS NOT ? AND legacyStandaloneChatMarker IS NOT 1)
                    """, arguments: [taskID, TaskStatus.done.rawValue, TaskScheduleKind.recurring.rawValue]) == true
            }
        }
    }

    private static func scheduleArchiveBackfill(
        _ index: ArchiveTranscriptIndex, container: PlayhouseModelContainer, eligible: [String], reconcile: Bool
    ) {
        let directory = container.storeURL.deletingLastPathComponent()
        guard archiveBackfills.insert(directory).inserted else { return }
        BridgeBackgroundWork.start(countsAsWorkForUpdate: false) {
            defer { archiveBackfills.remove(directory) }
            do {
                let taskIDs: [String]
                if reconcile {
                    taskIDs = try await PlayhouseBackgroundOperation.run {
                        let pending = try index.pendingTasks(eligible: Set(eligible))
                        return eligible.filter { pending.build.contains($0) } + pending.remove
                    }
                } else {
                    taskIDs = eligible
                }
                for taskID in taskIDs {
                    do {
                        try await PlayhouseBackgroundOperation.run {
                            try Self.refreshArchiveIndex(index, container: container, taskID: taskID)
                        }
                    } catch {
                        PlayhouseDiagnostics.record("archive.index.task_failed", fields: PlayhouseDiagnostics.errorFields(error))
                    }
                }
            } catch {
                PlayhouseDiagnostics.record("archive.index.backfill_failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
        }
    }
}

/// Background database work runs on a dedicated thread, outside Swift's task context.
private final class ArchiveSearchCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    // Keep the cancellation scope off the main actor across the thread hop.
    func run<T: Sendable>(_ operation: @Sendable () async throws -> T) async throws -> T {
        try await withTaskCancellationHandler(operation: operation, onCancel: cancel, isolation: nil)
    }

    private func cancel() {
        lock.withLock { cancelled = true }
    }

    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}
