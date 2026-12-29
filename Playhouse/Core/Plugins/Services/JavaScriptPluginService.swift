import Foundation

/// A script plugin's background half in the daemon: for each event its
/// manifest lists in `events`, `plugin.service` loads its script into a fresh
/// service runtime with the placement's props (the plugin and its state),
/// runs its `Playhouse.service.on` handlers until their promises settle (or
/// time out) and throws the runtime away. Its bridge calls run as the request
/// that raised the event; its state is all it remembers between events.
@MainActor
package final class JavaScriptPluginService: PluginService {
    package let pluginID: String
    package private(set) var events: Set<String>?
    /// Focus events arrive each time the user comes back to the app; they
    /// collapse per plugin, as the built-ins' do. Events with a payload of their
    /// own (a move, a state change, an agent's result) are each delivered.
    private let throttle = PluginThrottle(interval: PluginThrottle.defaultInterval)
    /// A timer run is still going. The next minute's is skipped then, so two runs
    /// never read the same state and overwrite each other's.
    private var timerIsRunning = false

    package init(pluginID: String, events: Set<String>) {
        self.pluginID = pluginID
        self.events = events
    }

    /// 20 seconds; tests shorten it with `PLAYHOUSE_E2E_PLUGIN_SERVICE_COOLDOWN_SECONDS`.
    package static var focusInterval: TimeInterval {
        PlayhouseProcessEnvironment.current["PLAYHOUSE_E2E_PLUGIN_SERVICE_COOLDOWN_SECONDS"].flatMap(TimeInterval.init) ?? 20
    }

    package func handle(_ event: PluginEvent, context: PluginServiceContext) async {
        if event.name == PluginEvent.timer {
            guard !timerIsRunning else {
                PlayhouseDiagnostics.record("plugin.event.dropped", fields: [
                    "name": event.name, "target": pluginID, "reason": "previous-timer-running"
                ])
                return
            }
            timerIsRunning = true
            defer { timerIsRunning = false }
            await deliver(event, context: context)
            return
        }
        guard event.name == PluginEvent.appFocus else {
            await deliver(event, context: context)
            return
        }
        throttle.run("\(pluginID)|\(event.name)", interval: Self.focusInterval) { [weak self] in
            await self?.deliver(event, context: context)
        }
    }

    private func deliver(_ event: PluginEvent, context: PluginServiceContext) async {
        do {
            let report = try await context.call("plugin.service", [
                "pluginID": .string(pluginID),
                "deliver": .object(["name": .string(event.name), "payload": .object(event.payload)])
            ]).object ?? [:]
            let errors = (report["errors"]?.array ?? []).compactMap(\.string)
            PlayhouseDiagnostics.record(errors.isEmpty ? "plugin.service.handled" : "plugin.service.failed", fields: [
                "pluginID": pluginID, "name": event.name,
                "hostCalls": String(report["hostCalls"]?.array?.count ?? 0),
                "errors": errors.joined(separator: " | ")
            ])
        } catch {
            PlayhouseDiagnostics.record("plugin.service.failed", fields: ["pluginID": pluginID, "name": event.name, "errors": error.localizedDescription])
        }
    }

    // MARK: - The daemon's script services

    /// One service per plugin and store, so a plugin's focus cooldown carries
    /// across events; a test's isolated store gets its own.
    private static var instances: [String: JavaScriptPluginService] = [:]

    /// The enabled, valid script plugins with `events` in the store `context`
    /// reaches, read afresh each time (`plugin.services`).
    package static func services(_ context: PluginServiceContext) async -> [any PluginService] {
        guard let listed = try? await context.call("plugin.services").object?["services"]?.array else { return [] }
        let scope = context.origin.dataDirectory ?? ""
        return listed.compactMap { entry -> JavaScriptPluginService? in
            guard let object = entry.object, let pluginID = object["pluginID"]?.string else { return nil }
            let events = Set((object["events"]?.array ?? []).compactMap(\.string))
            let key = scope + "\u{1}" + pluginID
            if let service = instances[key] {
                service.events = events
                return service
            }
            let service = JavaScriptPluginService(pluginID: pluginID, events: events)
            instances[key] = service
            return service
        }
    }
}
