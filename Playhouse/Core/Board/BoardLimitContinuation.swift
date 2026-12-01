import Foundation

/// A due automatic continue taken from a task: `fires` is false when the task is no longer
/// Blocked by the usage limit that scheduled it (the user continued, moved it, or it failed
/// again), so nothing is sent.
package struct LimitContinuationClaim: Equatable {
    package let taskID: UUID
    package let fires: Bool
}

extension BoardTaskManager {
    // MARK: Usage limit continuation

    /// Blocks a task whose turn the provider's usage limit stopped. With a known reset it also
    /// records when Playhouse continues the task, tied to the Blocked status written here.
    /// The continue is internal state: it never touches the user's schedule or composer draft.
    @discardableResult
    package func blockForUsageLimit(_ id: UUID, message: String, continueAt: Date?, provider: ConversationProvider) async throws -> BoardTaskRecord {
        try await withTaskOperationLock(id) {
            let subject = try requireSubject(id)
            guard subject.status != .done else { return BoardTaskRecord(task: subject) }
            let previousStatus = subject.status
            subject.status = .blocked
            subject.lifecycleRevision += 1
            subject.statusMessage = message
            clearProgressReport(subject)
            if let task = subject as? BoardTask {
                task.limitContinueAt = continueAt
                task.limitContinueLifecycleRevision = continueAt == nil ? nil : task.lifecycleRevision
            }
            try await saveTaskContext(taskID: id)
            playStatusSound(for: subject, from: previousStatus)
            #if os(Linux)
            // The turn fails after its request returned, so the timer that fires the continue
            // while no window is open is rechecked here rather than after a request.
            if continueAt != nil { SchedulerAgent.syncInstalledStore(modelContext.storeURL, tasks: self) }
            #endif
            PlayhouseDiagnostics.record("task.limit_continue.scheduled", fields: [
                "taskID": id.uuidString,
                "provider": provider.rawValue,
                "continueAt": continueAt.map { ISO8601DateFormatter().string(from: $0) } ?? "none"
            ])
            return BoardTaskRecord(task: subject)
        }
    }

    /// Drops a pending automatic continue, as when the user sends their own turn.
    package func clearLimitContinuation(_ id: UUID) async throws {
        // Most sends have none, so only a task that holds one takes the lock.
        guard (try? requireTask(id))?.limitContinueAt != nil else { return }
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard task.limitContinueAt != nil else { return }
            Self.resetLimitContinuation(task)
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.limit_continue.cleared", fields: ["taskID": id.uuidString])
        }
    }

    package func dueLimitContinuationIDs(at now: Date) throws -> [UUID] {
        try listModels()
            .filter { $0.limitContinueAt.map { $0 <= now } ?? false }
            .sorted { ($0.limitContinueAt ?? now) < ($1.limitContinueAt ?? now) }
            .map(\.id)
    }

    package func hasPendingLimitContinuations() throws -> Bool {
        try listModels().contains { $0.limitContinueAt != nil }
    }

    /// Takes a due continue, clearing it before anything is sent so a second tick (another
    /// process, or a retry) can't send it twice. It fires only while the task is still in the
    /// Blocked status the usage limit left it in.
    package func claimLimitContinuation(_ id: UUID, now: Date) async throws -> LimitContinuationClaim? {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard let continueAt = task.limitContinueAt, continueAt <= now else { return nil }
            let fires = task.status == .blocked && task.limitContinueLifecycleRevision == task.lifecycleRevision
            Self.resetLimitContinuation(task)
            try await saveTaskContext(taskID: id)
            PlayhouseDiagnostics.record("task.limit_continue.claimed", fields: [
                "taskID": id.uuidString,
                "fires": String(fires),
                "status": task.status.rawValue
            ])
            return LimitContinuationClaim(taskID: id, fires: fires)
        }
    }

    /// A continue whose turn couldn't start leaves the task Blocked; its status line stops
    /// promising a continue that is no longer pending. A failure that scheduled a new continue
    /// already wrote its own line.
    package func markLimitContinuationFailed(_ id: UUID, reason: String) async throws {
        try await withTaskOperationLock(id) {
            let task = try requireTask(id)
            guard task.status == .blocked, task.limitContinueAt == nil,
                  task.statusMessage?.hasPrefix(ProviderUsageLimitParsing.continuesAutomaticallyPrefix) == true else { return }
            task.statusMessage = "Usage limit reached. The automatic continue couldn't start: \(reason)"
            try await saveTaskContext(taskID: id)
        }
    }

    package static func resetLimitContinuation(_ task: BoardTask) {
        task.limitContinueAt = nil
        task.limitContinueLifecycleRevision = nil
    }
}
