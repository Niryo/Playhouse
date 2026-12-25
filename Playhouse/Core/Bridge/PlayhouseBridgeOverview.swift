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
            // The Electron board reads its active columns (`active`) and pages the Done archive
            // (`status` Done with `limit` and `offset`) without reading every task.
            func status(_ name: String) throws -> TaskStatus? {
                guard let value = request.arguments[name]?.string else { return nil }
                guard let status = TaskStatus(rawValue: value) else {
                    throw BridgeCommandError(code: "invalid_argument", message: "Unknown task status '\(value)'.")
                }
                return status
            }
            let limit = try request.optionalInteger("limit", in: 1...500)
            let offset = try request.optionalInteger("offset", in: 0...Int.max)
            if offset != nil, limit == nil {
                throw BridgeCommandError(code: "invalid_argument", message: "Argument offset pages a list, so it needs limit.")
            }
            return try Self.value(["tasks": taskManager.list(
                status: status("status"),
                excluding: request.arguments["active"]?.bool == true ? .done : nil,
                limit: limit,
                offset: offset ?? 0
            )])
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
