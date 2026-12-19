import Foundation

extension PlayhouseBridgeRuntime {
    package func bridgeOverviewOperation(
        _ request: BridgeRequest,
        taskManager: BoardTaskManager,
        settings: WorkspaceSettingsManager
    ) async throws -> BridgeValue {
        switch request.command {
        case "status":
            return .object([
                "service": .string("Playhouse"),
                "bridgeVersion": .integer(BridgeContract.currentVersion),
                "processID": .integer(Int(ProcessInfo.processInfo.processIdentifier))
            ])
        case "board.list", "task.list":
            return try Self.value(["tasks": taskManager.list()])
        case "archive.search":
            let scope: ArchiveSearchScope
            if request.arguments["scope"] != nil {
                let value = try request.requiredString("scope")
                guard let requested = ArchiveSearchScope(rawValue: value) else {
                    throw BridgeCommandError(code: "invalid_argument", message: "Archive search scope must be all, titles, or content.")
                }
                scope = requested
            } else {
                scope = .all
            }
            return try await taskManager.searchArchive(
                query: request.requiredString("query"), scope: scope, compact: request.arguments["compact"]?.bool == true
            )
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unsupported overview command: \(request.command).")
        }
    }
}
