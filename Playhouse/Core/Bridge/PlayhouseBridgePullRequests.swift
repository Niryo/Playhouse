import Foundation

extension PlayhouseBridgeRuntime {
    package func pullRequestOperation(
        _ request: BridgeRequest,
        taskManager: BoardTaskManager,
        settings: WorkspaceSettingsManager,
        conversationClients: () -> ConversationClients,
        eventHandler: @escaping (BridgeEvent) -> Void
    ) async throws -> BridgeValue {
        switch request.command {
        // One pass of the `pull-request-mode` plugin's Green (`merge` false) or
        // Merge (`merge` true) mode.
        case "task.pr.autopilot":
            let taskID = try request.requiredUUID("taskID")
            defer { PullRequestStatusCache.invalidate(request, taskID: taskID) }
            let conversations = ConversationManager(tasks: taskManager, clients: conversationClients(), settingsManager: settings)
            return try Self.value(await conversations.runPullRequestAutopilot(
                taskID: taskID,
                merge: request.arguments["merge"]?.bool ?? false,
                resetAttempts: request.arguments["resetAttempts"]?.bool ?? false,
                // `confirmWith`: the plugin whose service started the pass, asked
                // again right before it merges or sends a fix turn.
                confirm: { action in
                    guard let pluginID = request.arguments["confirmWith"]?.string else { return true }
                    return await PluginServiceHost.confirm(pluginID: pluginID, action: action, taskID: taskID.uuidString, origin: request)
                },
                onStatus: { states in
                    if let payload = try? Self.value(states) {
                        eventHandler(BridgeEvent(requestID: request.id, type: "autopilot_status", payload: payload))
                    }
                }
            ))
        case "task.pr.create":
            let taskID = try request.requiredUUID("taskID")
            defer { PullRequestStatusCache.invalidate(request, taskID: taskID) }
            // `ifNeeded`: only when a repository still waits for its pull request,
            // as reaching Review in a mode that opens them asks.
            if request.arguments["ifNeeded"]?.bool == true,
               try !taskManager.taskModel(taskID).repositoryWorktrees.contains(where: \.awaitsPullRequest) {
                return try Self.value(BoardTaskRecord(task: taskManager.taskModel(taskID)))
            }
            return try Self.value(await taskManager.createPullRequests(
                taskID, clients: conversationClients(), settingsManager: settings,
                title: request.arguments["title"]?.string, body: request.arguments["body"]?.string
            ))
        case "task.pr.link":
            let taskID = try request.requiredUUID("taskID")
            defer { PullRequestStatusCache.invalidate(request, taskID: taskID) }
            // Without a worktree selector, the pull request is linked by its URL alone.
            if request.arguments["repositoryPath"]?.string == nil, request.arguments["worktreePath"]?.string == nil {
                return try Self.value(await taskManager.linkPullRequest(taskID, url: request.requiredString("url")))
            }
            return try Self.value(await taskManager.linkPullRequest(
                taskID, worktree: Self.worktreeSelector(request), url: request.requiredString("url")
            ))
        case "task.pr.unlink":
            let taskID = try request.requiredUUID("taskID")
            defer { PullRequestStatusCache.invalidate(request, taskID: taskID) }
            return try Self.value(await taskManager.unlinkPullRequest(taskID, url: request.requiredString("url")))
        case "task.pr.conflicts":
            return .object(["repositories": .array(try await taskManager.pullRequestConflictRepositories(request.requiredUUID("taskID")).map(BridgeValue.string))])
        case "task.pr.status":
            let taskID = try request.requiredUUID("taskID")
            let reviewThreads = request.arguments["reviewThreads"]?.bool ?? false
            // `shared`: a probe that may reuse another caller's recent answer.
            let probed = request.arguments["shared"]?.bool == true
                ? try await PullRequestStatusCache.states(request, taskID: taskID, reviewThreads: reviewThreads) {
                    try await taskManager.pullRequestStatus(taskID, includeReviewThreads: reviewThreads)
                }
                : try await taskManager.pullRequestStatus(taskID, includeReviewThreads: reviewThreads)
            // `all` (the CLI's default) also lists what the probe leaves out: closed, Done
            // and retired worktrees' pull requests. The card's probe asks without it.
            guard request.arguments["all"]?.bool == true else { return try Self.value(probed) }
            return try Self.value(probed + taskManager.recordedPullRequests(taskID, besides: probed))
        case "task.pr.resolve":
            defer { if let taskID = try? request.requiredUUID("taskID") { PullRequestStatusCache.invalidate(request, taskID: taskID) } }
            return try Self.value(await taskManager.resolvePullRequestConflicts(
                request.requiredUUID("taskID"), action: request.requiredString("action"), clients: conversationClients()
            ))
        case "task.pr.sync":
            let taskID = try request.requiredUUID("taskID")
            // An active turn owns the worktree; its completion gate syncs after it releases it.
            if try taskManager.hasConversationTurnReservation(taskID) {
                return .object([
                    "records": .array([]),
                    "status": .string(try taskManager.taskModel(taskID).status.rawValue),
                    "skipped": .string("turn-active")
                ])
            }
            defer { PullRequestStatusCache.invalidate(request, taskID: taskID) }
            let records = try await taskManager.syncPullRequestChangesOrBlock(taskID, clients: conversationClients())
            return .object([
                "records": try .encoding(records),
                "status": .string(try taskManager.taskModel(taskID).status.rawValue)
            ])
        // The task's mode as its card's pill shows it, and choosing one as the
        // pill does. A task in any column takes a mode, so a Backlog one can
        // be preset; the plugin's service acts on it only in Review.
        case "task.pr.mode.get", "task.pr.mode.set":
            let task = try taskManager.taskModel(request.requiredUUID("taskID"))
            if request.command == "task.pr.mode.set" {
                let mode = try Self.pullRequestMode(named: request.requiredString("mode"))
                Self.savePullRequestMode(mode, of: task, settings: settings)
            }
            return Self.pullRequestModeValue(of: task, settings: settings)
        default:
            throw BridgeCommandError(code: "unsupported_command", message: "Unsupported pull request command: \(request.command).")
        }
    }

    /// A mode by the name a person gives it (`green` for autopilot), or invalid_argument.
    package static func pullRequestMode(named name: String) throws -> PullRequestMode {
        guard let mode = PullRequestMode(name: name) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Unknown pull request mode \"\(name)\". Use \(PullRequestMode.names).")
        }
        return mode
    }

    /// Saves a task's mode in the `pull-request-mode` plugin's state, the same
    /// value its card's pill saves, so its service hears it as it hears the pill.
    package static func savePullRequestMode(_ mode: PullRequestMode, of task: BoardTask, settings: WorkspaceSettingsManager) {
        let scheduleSourceTaskID = task.scheduleSourceTaskID?.uuidString
        savePluginState(
            BuiltInPlugins.pullRequestModeID, key: task.id.uuidString,
            value: mode.storedValue(scheduleSourceTaskID: scheduleSourceTaskID), settings: settings
        )
        PlayhouseDiagnostics.record("plugin.pull_request_mode.saved", fields: [
            "taskID": task.id.uuidString, "mode": mode.rawValue, "status": task.status.rawValue
        ])
    }

    /// The task's resolved mode: its own, else its schedule's, else Manual.
    package static func pullRequestModeValue(of task: BoardTask, settings: WorkspaceSettingsManager) -> BridgeValue {
        let state = settings.pluginState(BuiltInPlugins.pullRequestModeID)
        let mode = PullRequestMode.resolve(state: state, taskID: task.id.uuidString, scheduleSourceTaskID: task.scheduleSourceTaskID?.uuidString)
        return .object([
            "taskID": .string(task.id.uuidString),
            "mode": .string(mode.name),
            "label": .string(mode.label),
            "description": .string(mode.helpText),
            // Whether the plugin runs: a disabled one keeps the mode but acts on nothing.
            "enabled": .boolean(!settings.disabledPluginIDs.contains(BuiltInPlugins.pullRequestModeID))
        ])
    }

    /// Stores one of a plugin's values (null removes it), as `plugin.state.set`
    /// does: the plugin's service hears the change (the pull request mode
    /// starts following a task switched to Green in Review), and windows
    /// reload their plugins at the new revision, so every mounted copy gets
    /// the new `props.state`.
    @discardableResult
    package static func savePluginState(
        _ id: String, key: String, value: PluginValue, settings: WorkspaceSettingsManager
    ) -> (state: [String: PluginValue], revision: Int) {
        let state = settings.setPluginState(id, key: key, value: value)
        PluginServiceHost.publish(.stateChanged(pluginID: id, key: key, value: value))
        return (state, settings.bumpPluginsRevision())
    }
}

/// Keeps a `shared` `task.pr.status` from asking GitHub again for the same
/// task within a few seconds: the task card's pull request plugin and other
/// plugins all probe on focus and on moves, often together, while an explicit
/// read (the CLI's, without `--shared`) always asks GitHub. A probe already
/// running is shared by everyone who asks during it, and a result is reused
/// for `ttl` seconds. Creating, syncing, resolving or following a task's pull
/// requests forgets its entry, since they change what GitHub reports.
@MainActor
package enum PullRequestStatusCache {
    private struct Entry {
        var task: Task<[PullRequestReviewState], Error>
        var finishedAt: Date?
    }

    private static var entries: [String: Entry] = [:]

    package static var ttl: TimeInterval {
        PlayhouseProcessEnvironment.current["PLAYHOUSE_E2E_PR_STATUS_CACHE_SECONDS"].flatMap(TimeInterval.init) ?? 3
    }

    package static func states(
        _ request: BridgeRequest,
        taskID: UUID,
        reviewThreads: Bool,
        probe: @escaping @MainActor () async throws -> [PullRequestReviewState]
    ) async throws -> [PullRequestReviewState] {
        let key = "\(prefix(request, taskID: taskID))\(reviewThreads)"
        if let entry = entries[key] {
            if let finishedAt = entry.finishedAt, Date().timeIntervalSince(finishedAt) > ttl {
                entries[key] = nil
            } else {
                PlayhouseDiagnostics.record("task.pr.status.shared", fields: ["taskID": taskID.uuidString, "running": String(entry.finishedAt == nil)])
                return try await entry.task.value
            }
        }
        let task = Task { @MainActor in try await probe() }
        entries[key] = Entry(task: task)
        do {
            let states = try await task.value
            if entries[key]?.task == task { entries[key]?.finishedAt = Date() }
            return states
        } catch {
            // A failed probe isn't kept; the next caller asks GitHub again.
            if entries[key]?.task == task { entries[key] = nil }
            throw error
        }
    }

    package static func invalidate(_ request: BridgeRequest, taskID: UUID) {
        let prefix = prefix(request, taskID: taskID)
        entries = entries.filter { !$0.key.hasPrefix(prefix) }
    }

    private static func prefix(_ request: BridgeRequest, taskID: UUID) -> String {
        "\(request.dataDirectory ?? "default"):\(taskID.uuidString):"
    }
}
