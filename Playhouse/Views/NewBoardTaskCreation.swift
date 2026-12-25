import Foundation
import PlayhouseCore

/// A pending board task opened by either desktop before the first message. The shared
/// manager records the attempt's diagnostics (`BoardTaskManager.createPendingTask`).
@MainActor
package enum NewBoardTaskCreation {
    package static func create(in context: PlayhouseModelContext, provider: ConversationProvider, id: UUID = UUID()) async throws -> BoardTask {
        let manager = BoardTaskManager(modelContext: context)
        let created = try await manager.createPendingTask(provider: provider, id: id)
        return try manager.taskModel(created.id)
    }
}
