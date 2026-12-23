import Foundation
import GRDBSQLite

extension ConversationManager {
    private static var latestDiscovery: [String: UUID] = [:]

    package func discoverModels(provider: ConversationProvider, workspace: ConversationWorkspaceContext,
                                client: ConversationProviderClient, key: String) async throws -> [ConversationModelOption] {
        let token = UUID()
        Self.latestDiscovery[key] = token
        let version = await (client as? OpenCodeClient)?.catalogIdentity()
        let models = try await client.availableModels(workspace: workspace).newestVersionPerFamily()
        if Self.latestDiscovery[key] == token, !models.isEmpty, let data = try? JSONEncoder().encode(models) {
            if let version, key == modelCacheKey(for: .opencode) {
                preferences.set(version, forKey: "opencode.catalog.version")
            }
            preferences.set(data, forKey: key)
        }
        return models
    }

    private func workspaceCatalogKey(_ root: String) -> String {
        modelCacheKey(for: .opencode) + "." + (preferences.string(forKey: "opencode.catalog.version") ?? "") + "." + root
    }

    package func modelCacheKey(for provider: ConversationProvider) -> String {
        "conversation.models.cache.\(provider.rawValue)"
    }

    package func selectedModelKey(for provider: ConversationProvider) -> String {
        "conversation.model.selected.\(provider.rawValue)"
    }

    package func cachedModels(taskID: UUID) throws -> [ConversationModelOption] {
        let task = try tasks.conversationSubject(taskID)
        return try cachedModels(taskID: taskID, provider: task.conversationProvider)
    }

    package func cachedModels(taskID: UUID, provider: ConversationProvider) throws -> [ConversationModelOption] {
        let task = try tasks.conversationSubject(taskID)
        if provider == .opencode, let root = task.workspaceRootPaths.first,
           let data = preferences.data(forKey: workspaceCatalogKey(root)),
           let options = try? JSONDecoder().decode([ConversationModelOption].self, from: data), !options.isEmpty {
            return options
        }
        return try cachedModels(provider: provider)
    }

    package func cachedModels(provider: ConversationProvider) throws -> [ConversationModelOption] {
        guard let data = preferences.data(forKey: modelCacheKey(for: provider)),
              let models = try? JSONDecoder().decode([ConversationModelOption].self, from: data),
              !models.isEmpty else { return [] }
        return models.newestVersionPerFamily()
    }

    package func models(taskID: UUID, cachedOnly: Bool = false) async throws -> [ConversationModelOption] {
        PlayhouseDiagnostics.record("conversation.models.read.started", fields: ["taskID": taskID.uuidString])
        let task = try tasks.conversationSubject(taskID)
        var selectionToReconcile = task.conversationModelID
        if let selectedModelID = task.conversationModelID,
           let replacement = try cachedModels(taskID: taskID, provider: task.conversationProvider)
                .supersedingModel(forSelectedID: selectedModelID) {
            let replaced = try await tasks.replaceConversationModelID(
                taskID,
                expectedProvider: task.conversationProvider,
                expectedModelID: selectedModelID,
                replacementModelID: replacement.id
            )
            selectionToReconcile = replaced ? replacement.id : nil
        }
        if cachedOnly {
            try await repairInvalidModelID(taskID: taskID)
            return try cachedModels(taskID: taskID)
        }
        let workspace = try ConversationWorkspaceContext(roots: task.workspaceRootPaths.map {
            URL(fileURLWithPath: $0, isDirectory: true)
        })
        let provider = task.conversationProvider
        var key = modelCacheKey(for: provider)
        if provider == .opencode, let root = task.workspaceRootPaths.first { key = workspaceCatalogKey(root) }
        let models = try await discoverModels(provider: provider, workspace: workspace,
                                               client: clients.client(for: provider), key: key)
        if let selectedModelID = selectionToReconcile,
           let replacement = models.supersedingModel(forSelectedID: selectedModelID) {
            _ = try await tasks.replaceConversationModelID(
                taskID,
                expectedProvider: task.conversationProvider,
                expectedModelID: selectedModelID,
                replacementModelID: replacement.id
            )
        }
        try await repairInvalidModelID(taskID: taskID)
        PlayhouseDiagnostics.record("conversation.models.read.succeeded", fields: [
            "taskID": taskID.uuidString,
            "provider": task.conversationProvider.rawValue,
            "modelCount": String(models.count),
            "modelIDs": models.map(\.id).joined(separator: ",")
        ])
        return models
    }

    package func models(provider: ConversationProvider, workspace: ConversationWorkspaceContext) async throws -> [ConversationModelOption] {
        try await clients.client(for: provider).availableModels(workspace: workspace).newestVersionPerFamily()
    }

    /// Older releases saved an empty ID for "the default model", which no send accepts. The
    /// conversation's own choice becomes the concrete model it resolves to, the one shown.
    package func repairInvalidModelID(taskID: UUID) async throws {
        let task = try tasks.conversationSubject(taskID)
        guard let stored = task.conversationModelID, !Self.isValidModelID(stored) else { return }
        let resolved = try modelID(taskID: taskID, provider: task.conversationProvider)
        let replaced = try await tasks.replaceConversationModelID(
            taskID, expectedProvider: task.conversationProvider, expectedModelID: stored, replacementModelID: resolved
        )
        if replaced {
            PlayhouseDiagnostics.record("conversation.model.selection.repaired", fields: [
                "taskID": taskID.uuidString, "provider": task.conversationProvider.rawValue, "source": "task", "to": resolved
            ])
        }
    }

    package func effort(taskID: UUID) throws -> ConversationEffort {
        ConversationEffort(rawValue: try tasks.conversationSubject(taskID).conversationEffort) ?? .medium
    }

    package func modelID(taskID: UUID) throws -> String {
        try modelID(taskID: taskID, provider: tasks.conversationSubject(taskID).conversationProvider)
    }

    /// The model the conversation would run with `provider`, which need not be the
    /// provider it runs now: a window shows a switch before the switch is saved.
    ///
    /// This is always a concrete model ID, and the one the composer shows is the one a send
    /// runs: with nothing chosen it is the provider's default model from the cached list.
    /// A stored ID that isn't valid (an empty one saved by older releases) counts as no
    /// choice, and the remembered preference holding one is removed.
    package func modelID(taskID: UUID, provider: ConversationProvider) throws -> String {
        let task = try tasks.conversationSubject(taskID)
        let key = selectedModelKey(for: provider)
        if let conversationModelID = task.conversationModelID(for: provider), Self.isValidModelID(conversationModelID) {
            return supersededSelection(conversationModelID, taskID: taskID, provider: provider, key: nil)
        }
        if let historicalModelID = latestTranscriptModelID(taskID: taskID, provider: provider), Self.isValidModelID(historicalModelID) {
            return supersededSelection(historicalModelID, taskID: taskID, provider: provider, key: nil)
        }
        if let selectedModelID = preferences.string(forKey: key) {
            if Self.isValidModelID(selectedModelID) {
                return supersededSelection(selectedModelID, taskID: taskID, provider: provider, key: key)
            }
            preferences.removeObject(forKey: key)
            PlayhouseDiagnostics.record("conversation.model.selection.repaired", fields: ["provider": provider.rawValue, "source": "preference"])
        }
        return defaultModelID(provider: provider, taskID: taskID)
    }

    /// The provider's default model as a concrete ID: the one its cached list marks default,
    /// or the one Playhouse names for it before any list has been read.
    package func defaultModelID(provider: ConversationProvider, taskID: UUID? = nil) -> String {
        let models = (try? taskID.map { try cachedModels(taskID: $0, provider: provider) } ?? cachedModels(provider: provider)) ?? []
        return (models.first(where: \.isDefault) ?? models.first)?.id ?? provider.defaultModelID
    }

    package func latestTranscriptModelID(taskID: UUID, provider: ConversationProvider) -> String? {
        // Opening a conversation asks this on the main thread, so it reads the segments and
        // then only as many messages as it takes to find a model, never the whole transcript.
        guard let transcript = try? transcripts.readState(taskID) else { return nil }
        let segmentIDs = Set(transcript.segments.filter { $0.provider == provider }.map(\.id))
        return try? transcripts.latestAssistantModelID(taskID, segmentIDs: segmentIDs)
    }

    /// A remembered model the provider no longer offers keeps running behind the
    /// picker, so a selection superseded within its own family follows the family
    /// forward, keeping sends and the composer on one model.
    ///
    /// This sits on the read rather than on the model refresh so that every consumer
    /// converges at once: the composer primes from cache before `models(taskID:)`
    /// returns, and a send reads the remembered ID without refreshing the list. The
    /// write is idempotent — once the stored ID is one the provider offers, later
    /// reads find nothing to supersede. `key` is nil when the caller persists the
    /// result itself.
    ///
    /// The cache is the only source of truth here, so on the first launch after an
    /// update a send issued before the first `models(taskID:)` fetch lands still uses
    /// the remembered ID. That window closes on the next read and never clobbers a
    /// selection, which is why an empty cache deliberately supersedes nothing.
    package func supersededSelection(_ selectedModelID: String, taskID: UUID, provider: ConversationProvider, key: String?) -> String {
        guard let models = try? cachedModels(taskID: taskID, provider: provider),
              let replacement = models.supersedingModel(forSelectedID: selectedModelID) else { return selectedModelID }
        if let key { preferences.set(replacement.id, forKey: key) }
        PlayhouseDiagnostics.record("conversation.model.selection.superseded", fields: [
            "provider": provider.rawValue, "from": selectedModelID, "to": replacement.id
        ])
        return replacement.id
    }

    package func setEffort(taskID: UUID, effort: ConversationEffort) async throws -> BoardTaskRecord {
        try await tasks.setConversationEffort(taskID, effort: effort)
    }

    package func contextMode(taskID: UUID) throws -> ConversationContextMode {
        try tasks.conversationSubject(taskID).conversationContextMode
    }

    package func setContextMode(taskID: UUID, mode: ConversationContextMode) async throws -> BoardTaskRecord {
        defer { Self.bumpVisibleRevision(taskID) }
        return try await tasks.setConversationContextMode(taskID, mode: mode)
    }

    /// Without `provider`, the choice is the current provider's.
    /// A choice is always a concrete, valid model ID; there is no empty "default" to save.
    package func setModelID(taskID: UUID, modelID: String, provider: ConversationProvider? = nil) async throws {
        guard Self.isValidModelID(modelID) else {
            throw BridgeCommandError(code: "invalid_argument", message: Self.invalidModelIDMessage)
        }
        let provider = try provider ?? tasks.conversationSubject(taskID).conversationProvider
        try await tasks.setConversationModelID(taskID, modelID: modelID, provider: provider)
        preferences.set(modelID, forKey: selectedModelKey(for: provider))
    }
    // MARK: - Providers

    /// OpenCode finds only the skills in its own folders, so it doesn't get Playhouse's plugin
    /// skill, and a plugin editor can't run on it.
    package static func canRun(_ task: any ConversationSubject, on provider: ConversationProvider) -> Bool {
        task.authoringPluginPlacement == nil || canAuthorPlugins(on: provider)
    }

    package static func canAuthorPlugins(on provider: ConversationProvider) -> Bool {
        provider != .opencode
    }

    package static var pluginAuthoringUnavailable: PlayhouseManagerError {
        .invalidTransition("Plugin editors can't use OpenCode: it doesn't get Playhouse's plugin skill. Use Claude or Codex.")
    }

    /// Detected native capabilities, so switching can show what differs. Playhouse
    /// starts Codex without apps or hooks and with the MCP servers turned on in
    /// the MCP page; Claude Code uses its own configuration.
    package func providerCapabilities(taskID: UUID) async throws -> [ConversationProviderCapabilities] {
        let task = try tasks.conversationSubject(taskID)
        let workspace = try ConversationWorkspaceContext(roots: Self.historyRoots(task).map { URL(fileURLWithPath: $0, isDirectory: true) })
        let codex = ConversationProviderCapabilities(
            provider: .codex,
            isAvailable: clients.codex.isInstalled,
            supportsGoals: true,
            notes: ["Playhouse runs Codex without apps or hooks, with the MCP servers turned on in Skills, Rules & MCP.", "Goals are available."]
        )
        let opencode = ConversationProviderCapabilities(
            provider: .opencode,
            isAvailable: clients.opencode.isInstalled,
            supportsGoals: false,
            notes: [
                "Playhouse runs OpenCode with its own model providers, skills, rules and MCP servers: the on/off switches in Skills, Rules & MCP don't apply to it.",
            ]
        )
        return [codex, await clients.claude.capabilities(workspace: workspace), opencode]
    }

    /// What each provider reports about the MCP servers it would start for the
    /// task, such as one that needs the user to sign in. Claude Code is asked
    /// with the task's own MCP bridge, so it also reports the servers Playhouse
    /// passes it and its claude.ai connectors and plugin servers; Codex reports
    /// the servers in its own configuration.
    /// The workspace a provider is asked about the task's MCP servers in: the
    /// task's folders with its MCP bridge, or an empty one without a task.
    package func mcpWorkspace(taskID: UUID?) -> ConversationWorkspaceContext? {
        let task = taskID.flatMap { try? tasks.conversationSubject($0) }
        let roots = task.map { Self.historyRoots($0).map { URL(fileURLWithPath: $0, isDirectory: true) } } ?? []
        guard var workspace = (try? ConversationWorkspaceContext(roots: roots)) ?? (try? ConversationWorkspaceContext(roots: [])) else { return nil }
        if let task, let mcp = clients.mcp { workspace.mcpBridge = mcp.bridge(roots: SkillRoot.roots(for: task)) }
        return workspace
    }

    /// With `provider`, only that provider is asked, so a sign-in that is being
    /// waited on doesn't start the other one. The providers are asked at the same
    /// time and each server on its own, since a server that is slow to start holds
    /// up its provider's answer: `onUpdate` gets each server's status as soon as it
    /// is known, with the servers still being probed, and then each provider's
    /// complete answer.
    package func mcpStatus(
        taskID: UUID?, provider: ConversationProvider? = nil,
        onUpdate: @escaping @MainActor (McpProviderStatusUpdate) -> Void = { _ in }
    ) async -> McpStatusReport {
        var report = McpStatusReport()
        guard let workspace = mcpWorkspace(taskID: taskID) else {
            report.errors = Dictionary(uniqueKeysWithValues: ConversationProvider.allCases.map { ($0.rawValue, "The task's folders are missing.") })
            return report
        }
        let asked = ConversationProvider.allCases.filter { provider == nil || $0 == provider }
        await withTaskGroup(of: McpProviderStatusUpdate?.self) { group in
            for candidate in asked {
                group.addTask { @MainActor in
                    await self.mcpStatus(of: candidate, workspace: workspace, named: provider == candidate, onAnswer: onUpdate)
                }
            }
            for await update in group {
                guard let update else { continue }
                report.apply(update)
                onUpdate(update)
            }
        }
        PlayhouseDiagnostics.record("mcp.status.read", fields: [
            "claudeCount": String(report.claude.count), "codexCount": String(report.codex.count),
            "opencodeCount": String(report.opencode.count),
        ])
        return report
    }

    /// One provider's complete answer, or nil for OpenCode when it isn't installed and
    /// wasn't asked for by name; `onAnswer` gets its partial answers before that. A
    /// check asked for while the same one is running joins it.
    private func mcpStatus(
        of provider: ConversationProvider, workspace: ConversationWorkspaceContext, named: Bool,
        onAnswer: @escaping @MainActor (McpProviderStatusUpdate) -> Void
    ) async -> McpProviderStatusUpdate? {
        let client: AnyObject = switch provider {
        case .claude: clients.claude
        case .codex: clients.codex
        case .opencode: clients.opencode
        }
        if provider == .opencode && !clients.opencode.isInstalled && !named { return nil }
        let key = McpStatusChecks.key(provider: provider, client: client, workspace: workspace)
        return await McpStatusChecks.join(key, onAnswer: onAnswer) { [clients] report in
            switch provider {
            case .claude: return await Self.claudeMcpStatus(clients.claude, workspace: workspace, report: report)
            case .codex: return await Self.codexMcpStatus(clients.codex, workspace: workspace, report: report)
            case .opencode:
                var update = McpProviderStatusUpdate(provider: .opencode)
                guard clients.opencode.isInstalled else {
                    update.error = "OpenCode is not installed."
                    return update
                }
                do { update.statuses = try await clients.opencode.mcpServerStatuses(workspace: workspace) } catch { update.error = error.localizedDescription }
                return update
            }
        }
    }

    /// Claude Code answers at once, with each server that is still connecting as
    /// pending, and keeps connecting them on its own; each answer is reported as the
    /// pending servers settle.
    private static func claudeMcpStatus(
        _ claude: ClaudeCodeClient, workspace: ConversationWorkspaceContext, report: @escaping @MainActor (McpProviderStatusUpdate) -> Void
    ) async -> McpProviderStatusUpdate {
        func statuses(_ servers: [ConversationProviderCapabilities.MCPServer]) -> [McpProviderStatus] {
            servers.map { McpProviderStatus(name: $0.name, status: $0.status, needsSignIn: $0.status == "needs-auth") }
        }
        do {
            let servers = try await claude.mcpServerStatuses(workspace: workspace, connectionBatchSize: McpStatusChecks.concurrency) { servers in
                let pending = servers.filter { $0.status == "pending" }.map(\.name)
                // A first answer with nothing pending is also the complete one, which follows.
                guard !pending.isEmpty else { return }
                report(McpProviderStatusUpdate(provider: .claude, statuses: statuses(servers), probing: pending, complete: false))
            }
            return McpProviderStatusUpdate(provider: .claude, statuses: statuses(servers))
        } catch {
            return McpProviderStatusUpdate(provider: .claude, error: error.localizedDescription)
        }
    }

    /// Codex answers only once every server it asks has started or timed out, so each
    /// server its configuration defines is asked on its own, at most
    /// `McpStatusChecks.concurrency` at a time across the process, and reported as it
    /// answers. A server Codex doesn't answer for within `serverTimeout` is reported as
    /// failed. A Codex that can't list its servers is asked for all of them at once.
    private static func codexMcpStatus(
        _ codex: CodexAppServerClient, workspace: ConversationWorkspaceContext,
        serverTimeout: Duration = .seconds(90), report: @escaping @MainActor (McpProviderStatusUpdate) -> Void
    ) async -> McpProviderStatusUpdate {
        guard codex.isInstalled else { return McpProviderStatusUpdate(provider: .codex, error: "Codex is not installed.") }
        guard let names = (try? await codex.mcpServerNames(workspace: workspace)) ?? nil, !names.isEmpty else {
            do {
                return McpProviderStatusUpdate(provider: .codex, statuses: try await codex.mcpServerStatuses(workspace: workspace))
            } catch {
                return McpProviderStatusUpdate(provider: .codex, error: error.localizedDescription)
            }
        }
        var remaining = names
        var answered: [McpProviderStatus] = []
        var failures: [(name: String, message: String)] = []
        report(McpProviderStatusUpdate(provider: .codex, probing: remaining, complete: false))
        await withTaskGroup(of: (name: String, result: Result<[McpProviderStatus], Error>).self) { group in
            for name in names {
                group.addTask { @MainActor in
                    await McpStatusChecks.probe(.codex) {
                        do {
                            return (name, .success(try await codex.mcpServerStatuses(workspace: workspace, serverName: name, timeout: serverTimeout)))
                        } catch {
                            return (name, .failure(error))
                        }
                    }
                }
            }
            for await probe in group {
                remaining.removeAll { $0 == probe.name }
                var statuses: [McpProviderStatus] = []
                switch probe.result {
                case .success(let reported):
                    // A server Codex says nothing about still gets a row status rather than a loader that just goes.
                    statuses = reported.filter { $0.name == probe.name }
                    if statuses.isEmpty { statuses = [McpProviderStatus(name: probe.name, status: "unknown", needsSignIn: false)] }
                case .failure(let error):
                    failures.append((probe.name, error.localizedDescription))
                }
                answered += statuses
                if !remaining.isEmpty {
                    report(McpProviderStatusUpdate(provider: .codex, statuses: statuses, probing: remaining, complete: false))
                }
            }
        }
        var complete = McpProviderStatusUpdate(provider: .codex, statuses: answered.sorted { $0.name < $1.name })
        if let first = failures.first {
            complete.error = failures.count == names.count
                ? first.message
                : "Couldn't check \(failures.map(\.name).sorted().joined(separator: ", ")): \(first.message)"
        }
        return complete
    }

    /// Starts the sign-in of an MCP server in one provider and returns the link
    /// to open in the browser. The provider finishes the sign-in when the browser
    /// redirects back to it; `mcpLoginResult` waits for that.
    package func startMcpLogin(taskID: UUID?, provider: ConversationProvider, name: String) async throws -> McpLoginStart {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw BridgeCommandError(code: "invalid_argument", message: "Name the MCP server to sign in to.")
        }
        guard let workspace = mcpWorkspace(taskID: taskID) else {
            throw BridgeCommandError(code: "invalid_argument", message: "The task's folders are missing.")
        }
        let link: String
        switch provider {
        case .claude: link = try await clients.claude.startMcpLogin(name: name, workspace: workspace)
        case .codex:
            guard clients.codex.isInstalled else { throw BridgeCommandError(code: "unavailable", message: "Codex is not installed.") }
            link = try await clients.codex.startMcpLogin(name: name, workspace: workspace)
        case .opencode:
            guard clients.opencode.isInstalled else { throw BridgeCommandError(code: "unavailable", message: "OpenCode is not installed.") }
            link = try await clients.opencode.startMcpLogin(name: name, workspace: workspace)
        }
        return McpLoginStart(provider: provider, name: name, authorizationUrl: link)
    }

    /// Waits for a started sign-in to finish: signed in, failed, or timed out.
    package func mcpLoginResult(taskID: UUID?, provider: ConversationProvider, name: String) async -> McpLoginResult {
        // A check that began before the sign-in finished reports the server as signed out,
        // so the page's next check starts afresh instead of joining it.
        defer { McpStatusChecks.forget(provider: provider) }
        switch provider {
        case .claude: return await clients.claude.waitForMcpLogin(name: name)
        case .codex:
            guard let workspace = mcpWorkspace(taskID: taskID) else { return McpLogin.notStarted(provider: .codex, name: name) }
            return await clients.codex.waitForMcpLogin(name: name, workspace: workspace)
        case .opencode:
            guard let workspace = mcpWorkspace(taskID: taskID) else { return McpLogin.notStarted(provider: .opencode, name: name) }
            return await clients.opencode.waitForMcpLogin(name: name, workspace: workspace)
        }
    }

    /// Changes the provider that runs the task's next turn. A switch waits for the
    /// current turn, pending questions, queued follow-ups, and background
    /// subagents to settle, and records a boundary in the transcript.
    /// `remembersDefault` is false when Playhouse picks the provider itself (an unstarted
    /// conversation moving to the provider that is installed), which isn't the user's choice.
    package func setProvider(taskID: UUID, provider: ConversationProvider, remembersDefault: Bool = true) async throws -> BoardTaskRecord {
        _ = await ConversationTurnLaunch.providerStopOutcome(taskID)
        var task = try tasks.conversationSubject(taskID)
        PlayhouseDiagnostics.record("conversation.provider.switch.started", fields: [
            "taskID": taskID.uuidString, "from": task.conversationProvider.rawValue, "to": provider.rawValue
        ])
        guard task.status != .done else {
            throw PlayhouseManagerError.invalidTransition("Done tasks are closed. Create a new task to use another provider.")
        }
        guard Self.canRun(task, on: provider) else { throw Self.pluginAuthoringUnavailable }
        // The user's explicit choice becomes the default for the next task or
        // chat, so a provider switch doesn't keep reverting to Codex.
        if remembersDefault { try? settingsManager.setDefaultConversationProvider(provider.rawValue) }
        guard task.conversationProvider != provider else { return BoardTaskRecord(task: task) }
        guard task.hasConversation else {
            return try await tasks.setConversationProvider(taskID, provider: provider)
        }
        let history = try await requireSettledConversation(task)
        if history.activities.contains(where: { $0.isSubagent && $0.isActive }) {
            throw Self.switchBlocked("Subagents are still running. Wait for them to finish before switching providers.")
        }
        // Turns follow their segments in order, so the last segment has turns
        // exactly when it owns the latest turn.
        try transcripts.mutate(taskID, turns: .latest.with(activities: .none)) { transcript in
            if transcript.segments.isEmpty {
                transcript.segments.append(.init(id: UUID().uuidString, provider: task.conversationProvider, startedAt: .now, handoffDelivered: true))
            }
            // A segment with no turns can be replaced instead of leaving an empty boundary.
            if let last = transcript.segments.last, transcript.turns(in: last).isEmpty, transcript.segments.count > 1 {
                transcript.segments.removeLast()
            }
            if transcript.segments.last?.provider != provider {
                transcript.segments.append(.init(id: UUID().uuidString, provider: provider, startedAt: .now))
            }
        }
        task = try tasks.conversationSubject(taskID)
        let record = try await tasks.setConversationProvider(taskID, provider: provider)
        PlayhouseDiagnostics.record("conversation.provider.switch.succeeded", fields: [
            "taskID": taskID.uuidString, "provider": provider.rawValue,
            "segmentCount": String((try? transcripts.readState(taskID).segments.count) ?? 0)
        ])
        return record
    }

    /// The provider dividers a history read shows, from the newest page alone.
    package func providerBoundaries(taskID: UUID) async throws -> [ConversationProviderBoundary] {
        try await history(taskID: taskID, messageLimit: 1).providerBoundaries
    }

    /// Returns the newest page of history once nothing is still running or waiting.
    /// A page is enough: it carries the saved question request and every subagent's
    /// activity, and a question still waiting for its answer is the latest turn's.
    /// Composing a long conversation in full held up every switch for its length.
    package func requireSettledConversation(_ task: any ConversationSubject) async throws -> ConversationHistory {
        let client = client(for: task)
        if try tasks.hasConversationTurnReservation(task.id) || activeSendTaskIDs.contains(task.id) {
            throw Self.switchBlocked("Wait for the current turn to finish before switching providers.")
        }
        if let conversationID = task.activeConversationID,
           client.isTurnActive(threadID: conversationID) || client.isTurnActiveInProcess(threadID: conversationID)
            || client.activeTurnOwnerProcessID(threadID: conversationID) != nil {
            throw Self.switchBlocked("Wait for the current turn to finish before switching providers.")
        }
        if task.pendingSubmittedPrompt != nil {
            throw Self.switchBlocked("Wait for the submitted prompt to start before switching providers.")
        }
        if !(try tasks.queuedConversationMessages(taskID: task.id)).isEmpty {
            throw Self.switchBlocked("Send or remove the queued follow-ups before switching providers.")
        }
        let history = try await self.history(taskID: task.id, messageLimit: Self.settledCheckMessageLimit)
        if history.pendingUserInputRequest != nil {
            throw Self.switchBlocked("Answer the pending structured question before switching providers.")
        }
        // An unanswered async question doesn't hold the switch: its turn has ended, and an
        // answer given later goes to the new provider (see `answerAsyncQuestion`).
        return history
    }

    /// The page the settled check reads; any page holding the latest turn will do.
    package static let settledCheckMessageLimit = 80

    package static func switchBlocked(_ message: String) -> BridgeCommandError {
        PlayhouseDiagnostics.record("conversation.provider.switch.blocked", fields: ["reason": message])
        return BridgeCommandError(code: "invalid_transition", message: message)
    }
}

// MARK: - Installing providers

/// Whether one provider's CLI can be found, and the official installer Playhouse runs for it.
package struct ConversationProviderInstallStatus: Codable, Equatable {
    package let provider: ConversationProvider
    /// The product the installer adds, such as Claude Code.
    package let productName: String
    package var isInstalled: Bool
    package let installCommand: String

    package init(provider: ConversationProvider, productName: String, isInstalled: Bool, installCommand: String) {
        self.provider = provider
        self.productName = productName
        self.isInstalled = isInstalled
        self.installCommand = installCommand
    }
}

/// Finds and installs the providers' CLIs. The window and the CLI both reach it through the
/// daemon's `providers` commands, so an install started in either is the one the other sees.
@MainActor
package enum ConversationProviderInstaller {
    package nonisolated static func productName(_ provider: ConversationProvider) -> String {
        switch provider {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .opencode: "OpenCode"
        }
    }

    /// Each provider's own documented installer: a script that installs the CLI where
    /// Playhouse looks for it (`~/.local/bin`, or `~/.opencode/bin` for OpenCode), with no prompts.
    package nonisolated static func officialInstallCommand(_ provider: ConversationProvider) -> String {
        switch provider {
        case .claude: "curl -fsSL https://claude.ai/install.sh | bash"
        case .codex: "curl -fsSL https://chatgpt.com/codex/install.sh | CODEX_NON_INTERACTIVE=1 sh"
        case .opencode: "curl -fsSL https://opencode.ai/v2/install | bash"
        }
    }

    package static func isInstalled(_ provider: ConversationProvider, clients: ConversationClients) -> Bool {
        switch provider {
        case .claude: clients.claude.isInstalled
        case .codex: clients.codex.isInstalled
        case .opencode: clients.opencode.isInstalled
        }
    }

    package static func statuses(clients: ConversationClients) -> [ConversationProviderInstallStatus] {
        ConversationProvider.allCases.map { status($0, clients: clients) }
    }

    package static func status(_ provider: ConversationProvider, clients: ConversationClients) -> ConversationProviderInstallStatus {
        ConversationProviderInstallStatus(
            provider: provider, productName: productName(provider),
            isInstalled: isInstalled(provider, clients: clients),
            installCommand: officialInstallCommand(provider)
        )
    }

    /// Runs the provider's installer unless its CLI is already there, then checks that
    /// Playhouse now finds it. A second request while one install runs waits for that one.
    /// `fixtureInstaller` is a test's owned installer script, run with the provider's name
    /// instead of the network installer.
    package static func install(
        _ provider: ConversationProvider, clients: ConversationClients, fixtureInstaller: String? = nil
    ) async throws -> ConversationProviderInstallStatus {
        if isInstalled(provider, clients: clients) { return status(provider, clients: clients) }
        let running = runningInstalls[provider] ?? Task {
            defer { runningInstalls[provider] = nil }
            try await runInstaller(provider, fixtureInstaller: fixtureInstaller)
        }
        runningInstalls[provider] = running
        try await running.value
        guard isInstalled(provider, clients: clients) else {
            PlayhouseDiagnostics.record("provider.install.not_found", fields: ["provider": provider.rawValue])
            throw BridgeCommandError(
                code: "operation_failed",
                message: "The \(productName(provider)) installer finished, but Playhouse couldn't find `\(provider.executableName)` where it installs or on PATH."
            )
        }
        AgentUsageStore.shared(scope: clients.codex.runtimeScope).setInstalled(provider, true)
        return status(provider, clients: clients)
    }

    private static var runningInstalls: [ConversationProvider: Task<Void, Error>] = [:]

    private static let installTimeout = Duration.seconds(15 * 60)

    private static let fixtureMarker = (name: ".playhouse-provider-installer-fixture-owner", value: "Playhouse test owns this provider installer fixture (v1).\n")

    private static func runInstaller(_ provider: ConversationProvider, fixtureInstaller: String?) async throws {
        let process = Process()
        var environment = PlayhouseProcessEnvironment.current
        let home = NSHomeDirectory()
        // A window's PATH is launchd's short one; the installers need curl, bash and sh.
        environment["PATH"] = ClaudeCodeClient.expandedSearchPath(environment["PATH"])
        environment["HOME"] = environment["HOME"] ?? home
        if let fixtureInstaller {
            guard let owned = ConversationProviderFixture.ownedExecutable(fixtureInstaller, providerMarker: fixtureMarker),
                  owned != ConversationProviderFixture.notInstalledOverride else {
                throw BridgeCommandError(code: "invalid_argument", message: "The provider installer fixture isn't one a Playhouse test owns.")
            }
            let command = ConversationProviderFixture.launchCommand(executable: owned, arguments: [provider.rawValue])
            process.executableURL = URL(fileURLWithPath: command.executable)
            process.arguments = command.arguments
        } else {
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", officialInstallCommand(provider)]
        }
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: home, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let collected = InstallerOutput()
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                collected.finish()
            } else {
                collected.append(chunk)
            }
        }
        PlayhouseDiagnostics.record("provider.install.started", fields: [
            "provider": provider.rawValue, "fixture": fixtureInstaller == nil ? "false" : "true",
        ])
        // A stuck download would otherwise hold this provider's install forever. The shell's
        // children (curl and the piped shell) go first, so none is left holding the output open.
        let timeout = installTimeout
        let watchdog = Task.detached {
            try await Task.sleep(for: timeout)
            guard process.isRunning else { return }
            let children = Process()
            children.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            children.arguments = ["-TERM", "-P", String(process.processIdentifier)]
            try? children.run()
            children.waitUntilExit()
            process.terminate()
        }
        defer { watchdog.cancel() }
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        // The last output arrives just after exit. A child still holding the pipe open must not
        // stall the daemon, so the wait for the end of output is short.
        for _ in 0..<40 {
            guard !collected.isFinished else { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        output.fileHandleForReading.readabilityHandler = nil
        guard status == 0 else {
            let tail = collected.tail
            // The installers' own messages are terse ("Failed to fetch package information"),
            // so say which of the hosts they download from this Mac can't reach.
            let unreachable = fixtureInstaller == nil ? await unreachableHosts(installHosts(provider), environment: environment) : []
            PlayhouseDiagnostics.record("provider.install.failed", fields: [
                "provider": provider.rawValue, "exitStatus": String(status), "output": tail,
                "unreachableHosts": unreachable.joined(separator: ","),
            ])
            var message = "Installing \(productName(provider)) failed (exit \(status))."
            if !tail.isEmpty { message += " The installer said: \"\(tail)\"." }
            if !unreachable.isEmpty {
                message += " This Mac can't reach \(unreachable.joined(separator: " or ")), which the installer downloads from."
                    + " A firewall, VPN or proxy may be blocking it; allow access, or install from another network."
            }
            if fixtureInstaller == nil {
                message += " To see the full output, run `\(officialInstallCommand(provider))` in Terminal."
            }
            throw BridgeCommandError(code: "operation_failed", message: message)
        }
        PlayhouseDiagnostics.record("provider.install.succeeded", fields: ["provider": provider.rawValue])
    }

    /// The hosts each official installer downloads from: the script's own host, plus npm for
    /// OpenCode 2, whose installer fetches the binary package from the npm registry.
    private static func installHosts(_ provider: ConversationProvider) -> [String] {
        switch provider {
        case .claude: ["claude.ai"]
        case .codex: ["chatgpt.com"]
        case .opencode: ["opencode.ai", "registry.npmjs.org"]
        }
    }

    /// The hosts curl can't connect to within a few seconds. It uses curl, with the installer's
    /// environment, so proxies and certificates are the ones the installer saw.
    private static func unreachableHosts(_ hosts: [String], environment: [String: String]) async -> [String] {
        await Task.detached {
            hosts.filter { host in
                let curl = Process()
                curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
                curl.arguments = ["-s", "-o", "/dev/null", "--connect-timeout", "5", "--max-time", "8", "https://\(host)/"]
                curl.environment = environment
                curl.standardInput = FileHandle.nullDevice
                curl.standardOutput = FileHandle.nullDevice
                curl.standardError = FileHandle.nullDevice
                guard (try? curl.run()) != nil else { return false }
                curl.waitUntilExit()
                // Any HTTP response, even an error status, means the host is reachable.
                return curl.terminationStatus != 0
            }
        }.value
    }

    /// The installer's combined output, collected off the main thread.
    private final class InstallerOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        private var finished = false

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock(); data.append(chunk); lock.unlock()
        }

        /// Marks the end of the output.
        func finish() {
            lock.lock(); finished = true; lock.unlock()
        }

        var isFinished: Bool {
            lock.lock(); defer { lock.unlock() }
            return finished
        }

        /// The last lines, enough to say why an install failed.
        var tail: String {
            lock.lock(); defer { lock.unlock() }
            let text = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            return text.split(whereSeparator: \.isNewline).suffix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        }
    }
}

extension ConversationProvider {
    /// The command its CLI installs.
    package var executableName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .opencode: "opencode"
        }
    }
}
