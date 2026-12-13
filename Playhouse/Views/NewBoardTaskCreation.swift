import Foundation
import PlayhouseCore

/// A pending board task opened by either desktop before the first message.
@MainActor
package enum NewBoardTaskCreation {
    package static func create(in context: PlayhouseModelContext, provider: ConversationProvider, id: UUID = UUID()) async throws -> BoardTask {
        let attemptID = UUID().uuidString
        let startedAt = DispatchTime.now().uptimeNanoseconds
        PlayhouseDiagnostics.record("ui.new_task.started", fields: ["attemptID": attemptID])
        func elapsedMilliseconds() -> String {
            String((DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000)
        }
        do {
            let manager = BoardTaskManager(modelContext: context)
            let created = try await manager.create(
                title: BoardTaskManager.pendingTaskTitle, repositories: [], contextFolders: [], provider: provider, id: id
            )
            let task = try manager.taskModel(created.id)
            PlayhouseDiagnostics.record("ui.new_task.succeeded", fields: [
                "attemptID": attemptID, "taskID": task.id.uuidString, "durationMilliseconds": elapsedMilliseconds(),
            ])
            return task
        } catch {
            let nsError = error as NSError
            PlayhouseDiagnostics.record("ui.new_task.failed", fields: [
                "attemptID": attemptID, "durationMilliseconds": elapsedMilliseconds(),
                "errorDomain": nsError.domain, "errorCode": String(nsError.code),
                "errorDescription": error.localizedDescription,
            ])
            throw error
        }
    }
}
