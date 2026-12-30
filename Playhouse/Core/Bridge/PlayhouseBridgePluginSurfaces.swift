import Foundation

/// A window's live plugin surface, run in this daemon: the Electron window draws installed
/// plugins and catalog pages from the same `PluginRuntime` and node tree the native window
/// mounts in-process (`PluginSurfaceView`), so a plugin's script, handlers, state and host
/// calls behave alike in both. `plugin.surface.subscribe` starts one and streams its tree after
/// every commit (`plugin_surface_tree`) and each `Playhouse.ui` call the window must answer
/// (`plugin_surface_host_call`); the window sends atom events, context overrides, app events and
/// those answers with `plugin.surface.dispatch`, `.update`, `.emit` and `.answer`. The surface
/// stops when its subscription ends, as a window's view disappearing stops its runtime.
///
/// Each surface runs on a serial queue of its own, never on the daemon's main actor, so a slow
/// script can't hold up other requests. Bridge calls run as nested requests of the subscriber,
/// against the same managers the CLI reaches; `fetch` goes through `PluginNetwork`; and
/// `PluginHostRules` refuses what the placement can't offer, as `plugin render` and the native
/// `PluginHost` do.
final class PluginSurfaceSession: @unchecked Sendable {
    let id: String
    let pluginID: String?
    let record: PluginRecord?
    let taskID: String?
    /// The plugin editor's preview: the plugin's unpublished draft rather than the installed plugin.
    let draft: Bool
    let placement: PluginPlacement?
    let presentation: PluginPresentation?
    private let queue: DispatchQueue
    private let send: @Sendable (String, BridgeValue) -> Void
    private let bridge: @Sendable (String, PluginValue) async -> Result<PluginValue, PluginHostError>

    // Read and written only on `queue`.
    private var runtime: PluginRuntime?
    private var baseProps: [String: PluginValue] = [:]
    private var overrides: [String: PluginValue] = [:]
    private var props: [String: PluginValue] = [:]
    private var sentCommit: Int?
    private var sentErrors = -1
    private var flushScheduled = false
    /// The last call for the chat beside the page: each waits for the one before it, so the
    /// check that a task exists can't let a later call reach the window first.
    private var lastChatCall: Task<Void, Never>?
    private var stopped = false

    init(
        id: String, pluginID: String?, record: PluginRecord?, taskID: String?, draft: Bool = false, placement: PluginPlacement?, presentation: PluginPresentation?,
        send: @escaping @Sendable (String, BridgeValue) -> Void,
        bridge: @escaping @Sendable (String, PluginValue) async -> Result<PluginValue, PluginHostError>
    ) {
        self.id = id
        self.pluginID = pluginID
        self.record = record
        self.taskID = taskID
        self.draft = draft
        self.placement = placement
        self.presentation = presentation
        self.send = send
        self.bridge = bridge
        queue = DispatchQueue(label: "Playhouse plugin surface \(pluginID ?? "page")")
    }

    /// Runs the script with its first props; `launched` hands it `app.launched`, once per
    /// plugin and app launch, as `PluginLaunch.claim` does natively.
    func start(source: String, sourceName: String, baseProps: [String: PluginValue], overrides: [String: PluginValue], launched: Bool) {
        queue.async { [self] in
            self.baseProps = baseProps
            self.overrides = overrides
            props = Self.merge(baseProps, overrides)
            do {
                let runtime = try PluginRuntime(source: source, sourceName: sourceName, props: props, timers: .queue(queue))
                self.runtime = runtime
                runtime.onChange = { [weak self] in self?.scheduleFlush() }
                runtime.onHostCall = { [weak self] call in self?.handle(call) }
                // Calls made while the script first ran, before the handler was set.
                for call in runtime.pendingHostCalls { handle(call) }
                if launched { runtime.emit(PluginEvent(name: PluginEvent.appLaunched)) }
                flush()
            } catch {
                send("plugin_surface_tree", .object([
                    "tree": .null, "commit": .null, "errors": .array([.string(error.localizedDescription)])
                ]))
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            runtime?.onChange = nil
            runtime?.onHostCall = nil
            runtime = nil
        }
    }

    /// Sends an atom's event to its handler; answers once the handler's updates have committed.
    func dispatch(nodeID: Int, event: String, value: PluginValue?) async -> Bool {
        await onQueue { [self] in
            guard let runtime else { return false }
            let handled = runtime.dispatch(nodeID: nodeID, event: event, value: value)
            flush()
            return handled
        }
    }

    /// Delivers an app event (`app.focus`, a merged pull request) to the plugin's listeners.
    func emit(_ event: PluginEvent) async -> Int {
        await onQueue { [self] in
            guard let runtime else { return 0 }
            let heard = runtime.emit(event)
            flush()
            return heard
        }
    }

    /// New props from the store, the window's overrides, or both. A change replaces
    /// `Playhouse.props` and raises the events it amounts to (a move, a saved value).
    func update(baseProps: [String: PluginValue]? = nil, overrides: [String: PluginValue]? = nil) async {
        await onQueue { [self] in
            if let baseProps { self.baseProps = baseProps }
            if let overrides { self.overrides = overrides }
            let new = Self.merge(self.baseProps, self.overrides)
            guard let runtime, new != props else { return }
            let old = props
            props = new
            runtime.updateProps(new)
            for event in PluginContext.changeEvents(from: old, to: new) { runtime.emit(event) }
            flush()
        }
    }

    /// The window's answer to a `Playhouse.ui` call.
    func answer(callID: Int, result: Result<PluginValue, PluginHostError>) async {
        await onQueue { [self] in
            runtime?.answerHostCall(callID, result: result)
            flush()
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private func handle(_ call: PluginRuntime.HostCall) {
        if let refusal = PluginHostRules.refusal(kind: call.kind, name: call.name, placement: placement, presentation: presentation, arguments: call.arguments) {
            runtime?.answerHostCall(call.id, result: .failure(refusal))
            return
        }
        switch call.kind {
        case "bridge":
            let bridge = bridge
            Task { [weak self] in
                let result = await bridge(call.name, call.arguments)
                self?.queue.async { self?.runtime?.answerHostCall(call.id, result: result) }
            }
        case "net":
            Task { [weak self] in
                let result = await PluginNetwork.fetch(call.arguments)
                self?.queue.async { self?.runtime?.answerHostCall(call.id, result: result) }
            }
        case "ui" where PluginHostRules.chatCalls.contains(call.name):
            let bridge = bridge, previous = lastChatCall
            lastChatCall = Task { [weak self] in
                await previous?.value
                let refusal = await PluginHostRules.missingTaskRefusal(kind: call.kind, name: call.name, arguments: call.arguments, bridge: bridge)
                self?.queue.async {
                    guard let refusal else { self?.sendToWindow(call); return }
                    self?.runtime?.answerHostCall(call.id, result: .failure(refusal))
                }
            }
        default:
            sendToWindow(call)
        }
    }

    /// A `Playhouse.ui` call acts on the window, which answers it.
    private func sendToWindow(_ call: PluginRuntime.HostCall) {
        send("plugin_surface_host_call", .object([
            "callID": .integer(call.id), "kind": .string(call.kind), "name": .string(call.name),
            "arguments": BridgeValue(plugin: call.arguments)
        ]))
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        // After the engine call that committed returns, so one burst of commits sends one tree.
        queue.async { [self] in
            flushScheduled = false
            flush()
        }
    }

    /// Sends the tree when a commit or an error came since the last one sent.
    private func flush() {
        guard !stopped, let runtime else { return }
        let commit = runtime.tree.lastCommit
        guard commit?.number != sentCommit || runtime.errors.count != sentErrors else { return }
        sentCommit = commit?.number
        sentErrors = runtime.errors.count
        let summary: BridgeValue = commit.map { commit in
            .object([
                "number": .integer(commit.number),
                "ops": .array(commit.ops.map(BridgeValue.string)),
                "touchedNodes": .array(commit.touchedNodes.map(BridgeValue.integer))
            ])
        } ?? .null
        send("plugin_surface_tree", .object([
            "tree": BridgeValue(plugin: runtime.tree.snapshot()),
            "commit": summary,
            "errors": .array(runtime.errors.map(BridgeValue.string))
        ]))
    }

    /// The props with the window's overrides on top; an object both have merges one level down,
    /// so the window can set `schedules.needsLoginItemsApproval` and keep the store's `tasks`.
    static func merge(_ base: [String: PluginValue], _ overrides: [String: PluginValue]) -> [String: PluginValue] {
        var merged = base
        for (key, value) in overrides {
            if case .object(let inner)? = merged[key], case .object(let extra) = value {
                merged[key] = .object(inner.merging(extra) { _, new in new })
            } else {
                merged[key] = value
            }
        }
        return merged
    }
}

/// Each window answers only the unique question delivered on its slash.run connection.
/// A lost connection expires without granting permission to the plugin.
@MainActor
final class SlashQuestions {
    private static var pending: [String: (String?, CheckedContinuation<Bool, Never>)] = [:]
    private let request: BridgeRequest
    private let emit: (BridgeEvent) -> Void

    init(_ request: BridgeRequest, emit: @escaping (BridgeEvent) -> Void) {
        self.request = request
        self.emit = emit
    }

    func ask(_ arguments: PluginValue) async -> Bool {
        let id = UUID().uuidString
        return await withCheckedContinuation { continuation in
            Self.pending[id] = (request.dataDirectory, continuation)
            emit(BridgeEvent(requestID: request.id, type: "slash_confirm", payload: .object([
                "questionID": .string(id), "question": BridgeValue(plugin: arguments)
            ])))
            Task {
                try? await Task.sleep(for: .seconds(45))
                Self.pending.removeValue(forKey: id)?.1.resume(returning: false)
            }
        }
    }

    static func answer(_ request: BridgeRequest) throws {
        let id = try request.requiredString("questionID")
        guard let (directory, continuation) = pending[id], directory == request.dataDirectory,
              let answer = request.arguments["answer"]?.bool else {
            throw BridgeCommandError(code: "invalid_argument", message: "No matching slash question.")
        }
        pending.removeValue(forKey: id)
        continuation.resume(returning: answer)
    }
}

/// The live surfaces by the ID their window gave them.
@MainActor
enum PluginSurfaceSessions {
    private static var sessions: [String: (session: PluginSurfaceSession, dataDirectory: String?)] = [:]

    static func register(_ session: PluginSurfaceSession, dataDirectory: String?) -> Bool {
        guard sessions[session.id] == nil else { return false }
        sessions[session.id] = (session, dataDirectory)
        return true
    }

    static func remove(_ id: String) {
        sessions[id] = nil
    }

    static func session(_ request: BridgeRequest) throws -> PluginSurfaceSession {
        let id = try request.requiredString("surfaceID")
        guard let entry = sessions[id], entry.dataDirectory == request.dataDirectory else {
            throw BridgeCommandError(code: "not_found", message: "No plugin surface \(id) is open.")
        }
        return entry.session
    }

    static var count: Int { sessions.count }
}

extension PlayhouseBridgeRuntime {
    /// A stable 64-bit FNV-1a digest of a plugin draft's manifest and script, which a window
    /// polling `plugin.versions` compares to know when to run its preview again.
    nonisolated static func pluginDraftSignature(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
        return String(hash, radix: 16)
    }

    static let pluginSurfaceCommands: Set<String> = [
        "plugin.surface.subscribe", "plugin.surface.dispatch", "plugin.surface.update", "plugin.surface.emit", "plugin.surface.answer", "plugin.surface.confirm"
    ]

    /// A plugin's `Playhouse.bridge`, run as a nested request of `caller`: same store, settings
    /// and fixtures, and the caller's internal arguments (`__guiRuntime`).
    static func pluginBridge(caller: BridgeRequest) -> @Sendable (String, PluginValue) async throws -> PluginValue {
        { command, arguments in
            var nested = caller
            nested.id = UUID().uuidString
            nested.command = command
            nested.arguments = caller.arguments.filter { $0.key.hasPrefix("__") }.merging(BridgeValue(plugin: arguments).object ?? [:]) { _, new in new }
            let response = await PlayhouseBridgeRuntime().perform(nested) { _ in }
            guard response.ok else {
                throw PluginHostError(code: response.error?.code ?? "operation_failed", message: response.error?.message ?? "The bridge command failed.")
            }
            return PluginValue(bridge: response.result ?? .null)
        }
    }

    /// `plugin.surface.*`, answered before any store opens: the surfaces live in this process.
    func pluginSurfaceResponse(_ request: BridgeRequest, eventHandler: @escaping (BridgeEvent) -> Void) async -> BridgeResponse {
        do {
            switch request.command {
            case "plugin.surface.confirm":
                try SlashQuestions.answer(request)
                return .success(request, result: .object(["answered": .boolean(true)]))
            case "plugin.surface.subscribe":
                return try await subscribePluginSurface(request, eventHandler: eventHandler)
            case "plugin.surface.dispatch":
                let session = try PluginSurfaceSessions.session(request)
                guard case .integer(let nodeID)? = request.arguments["nodeID"] else {
                    throw BridgeCommandError(code: "invalid_argument", message: "plugin.surface.dispatch needs a nodeID.")
                }
                let event = try request.requiredString("event")
                let value = request.arguments["value"].map(PluginValue.init(bridge:))
                let handled = await session.dispatch(nodeID: nodeID, event: event, value: value)
                return .success(request, result: .object(["handled": .boolean(handled)]))
            case "plugin.surface.update":
                let session = try PluginSurfaceSessions.session(request)
                let overrides = request.arguments["overrides"]?.object.map { PluginValue(bridge: .object($0)).object ?? [:] }
                // Without overrides it rereads the store's props, as a board change does.
                let base = overrides == nil || request.arguments["reload"]?.bool == true
                    ? try await pluginSurfaceProps(request, session: session) : nil
                await session.update(baseProps: base, overrides: overrides)
                return .success(request, result: .object(["updated": .boolean(true)]))
            case "plugin.surface.emit":
                let session = try PluginSurfaceSessions.session(request)
                let name = try request.requiredString("name")
                // `plugin.timer` is for services alone, so a surface takes only domain events.
                guard PlayhouseEventName.names.contains(name) else {
                    throw BridgeCommandError(code: "invalid_argument", message: "Unknown app event \(name).")
                }
                let payload = request.arguments["payload"]?.object.map { PluginValue(bridge: .object($0)).object ?? [:] } ?? [:]
                let heard = await session.emit(PluginEvent(name: name, payload: payload, pluginID: request.arguments["pluginID"]?.string))
                return .success(request, result: .object(["listeners": .integer(heard)]))
            case "plugin.surface.answer":
                let session = try PluginSurfaceSessions.session(request)
                guard case .integer(let callID)? = request.arguments["callID"] else {
                    throw BridgeCommandError(code: "invalid_argument", message: "plugin.surface.answer needs a callID.")
                }
                let result: Result<PluginValue, PluginHostError>
                if request.arguments["ok"]?.bool == false {
                    let error = request.arguments["error"]?.object ?? [:]
                    result = .failure(PluginHostError(code: error["code"]?.string ?? "operation_failed", message: error["message"]?.string ?? "The window refused the call."))
                } else {
                    result = .success(request.arguments["result"].map(PluginValue.init(bridge:)) ?? .null)
                }
                await session.answer(callID: callID, result: result)
                return .success(request, result: .object(["answered": .boolean(true)]))
            default:
                throw BridgeCommandError(code: "invalid_argument", message: "Unknown command \(request.command).")
            }
        } catch let error as BridgeCommandError {
            return .failure(request, code: error.code, message: error.message)
        } catch {
            return .failure(request, code: "operation_failed", message: error.localizedDescription)
        }
    }

    /// The store's props for `session`'s plugin, from `plugin.surface.props`.
    private func pluginSurfaceProps(_ request: BridgeRequest, session: PluginSurfaceSession) async throws -> [String: PluginValue] {
        var arguments: [String: BridgeValue] = [:]
        if let pluginID = session.pluginID { arguments["pluginID"] = .string(pluginID) } else { return [:] }
        if let taskID = session.taskID { arguments["taskID"] = .string(taskID) }
        if session.draft { arguments["draft"] = .boolean(true) }
        let loaded = try await loadPluginSurface(request, arguments: arguments, record: session.record)
        return loaded.props
    }

    private struct LoadedSurface {
        var record: PluginRecord?
        var props: [String: PluginValue]
        var source: String?
        var sourceName: String
        var placement: PluginPlacement?
        var presentation: PluginPresentation?
    }

    private func loadPluginSurface(_ caller: BridgeRequest, arguments: [String: BridgeValue], source: Bool = false, record: PluginRecord? = nil) async throws -> LoadedSurface {
        var nested = caller
        nested.id = UUID().uuidString
        nested.command = "plugin.surface.props"
        nested.arguments = caller.arguments.filter { $0.key.hasPrefix("__") }.merging(arguments) { _, new in new }
        nested.arguments["includeSource"] = .boolean(source)
        let runtime = PlayhouseBridgeRuntime()
        runtime.surfaceRecord = record
        let response = await runtime.perform(nested) { _ in }
        guard response.ok, let object = response.result?.object else {
            throw BridgeCommandError(code: response.error?.code ?? "operation_failed", message: response.error?.message ?? "The plugin couldn't load.")
        }
        return LoadedSurface(
            record: runtime.surfaceRecord,
            props: object["props"].map(PluginValue.init(bridge:))?.object ?? [:],
            source: object["source"]?.string,
            sourceName: object["sourceName"]?.string ?? "plugin.js",
            placement: object["placement"]?.string.flatMap(PluginPlacement.init(rawValue:)),
            presentation: object["presentation"]?.string.flatMap(PluginPresentation.init(rawValue:))
        )
    }

    private func subscribePluginSurface(_ request: BridgeRequest, eventHandler: @escaping (BridgeEvent) -> Void) async throws -> BridgeResponse {
        let surfaceID = try request.requiredString("surfaceID")
        var arguments: [String: BridgeValue] = [:]
        for key in ["pluginID", "page", "taskID", "draft"] { if let value = request.arguments[key] { arguments[key] = value } }
        guard (arguments["pluginID"] == nil) != (arguments["page"] == nil) else {
            throw BridgeCommandError(code: "invalid_argument", message: "plugin.surface.subscribe needs a pluginID or a catalog page.")
        }
        let loaded = try await loadPluginSurface(request, arguments: arguments, source: true)
        guard let source = loaded.source else {
            throw BridgeCommandError(code: "operation_failed", message: "The plugin's script couldn't be read.")
        }
        let overrides = request.arguments["overrides"]?.object.map { PluginValue(bridge: .object($0)).object ?? [:] } ?? [:]
        let (frames, continuation) = AsyncStream<(String, BridgeValue)>.makeStream()
        let bridge = Self.pluginBridge(caller: request)
        let session = PluginSurfaceSession(
            id: surfaceID, pluginID: request.arguments["pluginID"]?.string, record: loaded.record, taskID: request.arguments["taskID"]?.string,
            draft: request.arguments["draft"]?.bool == true, placement: loaded.placement, presentation: loaded.presentation,
            send: { type, payload in continuation.yield((type, payload)) },
            bridge: { command, arguments in
                do { return .success(try await bridge(command, arguments)) }
                catch let error as PluginHostError { return .failure(error) }
                catch { return .failure(PluginHostError(code: "operation_failed", message: error.localizedDescription)) }
            }
        )
        guard PluginSurfaceSessions.register(session, dataDirectory: request.dataDirectory) else {
            throw BridgeCommandError(code: "invalid_argument", message: "A plugin surface \(surfaceID) is already open.")
        }
        session.start(source: source, sourceName: loaded.sourceName, baseProps: loaded.props, overrides: overrides,
                      launched: request.arguments["launched"]?.bool == true)

        // The plugin's context follows the store and the daemon's events (its saved values, its
        // task's moves), coalesced so a burst of changes rereads the props once.
        let refresher = PluginSurfaceRefresher { [weak self] in
            guard let self, let props = try? await self.pluginSurfaceProps(request, session: session) else { return }
            await session.update(baseProps: props)
        }
        let reload: @MainActor () -> Void = { if session.pluginID != nil { refresher.request() } }
        let taskID = session.taskID
        let events = PlayhouseEvents.stream { _, origin in origin == nil || origin?.dataDirectory == request.dataDirectory }
        let forward = Task { @MainActor in
            for await event in events {
                if event.name == PlayhouseEventName.pullRequestMerged || event.name == PlayhouseEventName.taskDone, taskID == nil || event.payload["taskID"]?.string == taskID {
                    _ = await session.emit(PluginEvent(event))
                }
                reload()
            }
        }
        let storeChanges = Self.observePluginSurfaceStore(request) { Task { @MainActor in reload() } }
        defer {
            forward.cancel()
            withExtendedLifetime(storeChanges) {}
            session.stop()
            PluginSurfaceSessions.remove(surfaceID)
        }
        await PlayhouseDiagnostics.endBatch()
        eventHandler(BridgeEvent(requestID: request.id, type: "plugin_surface_started", payload: .object(["surfaceID": .string(surfaceID)])))
        for await (type, payload) in frames {
            if Task.isCancelled { break }
            eventHandler(BridgeEvent(requestID: request.id, type: type, payload: payload))
        }
        return .success(request, result: .object(["subscribed": .boolean(false)]))
    }
}

/// Runs one props reread at a time; a change during one runs another after it, so a burst of
/// changes costs at most two reads.
@MainActor
private final class PluginSurfaceRefresher {
    private let read: @MainActor () async -> Void
    private var running = false
    private var again = false

    init(read: @escaping @MainActor () async -> Void) {
        self.read = read
    }

    func request() {
        if running { again = true; return }
        running = true
        Task { @MainActor in
            repeat {
                again = false
                try? await Task.sleep(for: .milliseconds(30))
                await read()
            } while again
            running = false
        }
    }
}
