import Foundation
import GRDB

package enum ScheduleFormatting {
    /// "Today 15:00", "Tomorrow 09:00", or "Mon, Nov 9, 09:00" (in the display locale).
    package static func relativeTime(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.playhouseFormatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if calendar.isDate(date, inSameDayAs: now) { return "Today \(time)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow \(time)"
        }
        return "\(date.playhouseFormatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))), \(time)"
    }
}

/// The background agent that runs `playhouse-cli schedule tick` each minute, so schedules,
/// monitors and plugins' timers fire while the app is closed. It's registered only while one
/// of them is active, so Playhouse leaves nothing running in the background otherwise. `PlatformServices` registers it: a
/// launch agent on macOS.
@MainActor
package enum SchedulerAgent {
    private nonisolated static let schedulerQueue = DispatchQueue(label: "playhouse.scheduler.registration")

    package static func sync(store: PlayhouseModelContainer) async {
        guard !PlayhouseAppIdentity.isTestBundle else { return }
        let disabledPlugins = WorkspaceSettingsManager().disabledPluginIDs
        #if os(Linux)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            schedulerQueue.async {
                defer { done.resume() }
                guard let linux = Platform.services as? LinuxPlatformServices, linux.schedulerUsesStore(store.storeURL),
                      let hasWork = scheduledWork(in: store, disabledPlugins: disabledPlugins) else { return }
                sync(hasScheduledWork: hasWork)
            }
        }
        #else
        // The login item's status (and registering it) is a call into the system, so it runs on
        // the scheduler queue too, off the main actor every request and view shares.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            schedulerQueue.async {
                defer { done.resume() }
                if let hasWork = scheduledWork(in: store, disabledPlugins: disabledPlugins) { sync(hasScheduledWork: hasWork) }
            }
        }
        #endif
    }

    /// Whether anything needs the minute ticks: an active schedule or monitor, a pending
    /// limit continuation, or an enabled plugin that hears `plugin.timer`. Nil when the store
    /// or the plugins folder can't be read. It reads the store and the plugins' manifests, so call it off the main actor.
    package nonisolated static func scheduledWork(in store: PlayhouseModelContainer, disabledPlugins: Set<String>) -> Bool? {
        do {
            let hasStoredWork = try store.pool.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM monitors WHERE (enabled = 1 AND completed = 0) OR expires IS NOT NULL)
                        OR EXISTS(SELECT 1 FROM board_tasks WHERE scheduleKindRawValue IS NOT NULL AND NOT schedulePaused)
                        OR EXISTS(SELECT 1 FROM board_tasks WHERE limitContinueAt IS NOT NULL)
                    """) ?? false
            }
            if hasStoredWork { return true }
            let library = PluginLibrary(dataDirectory: store.storeURL.deletingLastPathComponent().path)
            // `list` reads an unreadable folder as empty, which would unregister the agent.
            guard FileManager.default.fileExists(atPath: library.directory.path) else { return false }
            _ = try FileManager.default.contentsOfDirectory(atPath: library.directory.path)
            return library.list(validate: false, disabled: disabledPlugins)
                .contains { $0.isActive && $0.events.contains(PluginEvent.timer) }
        } catch {
            Task { @MainActor in
                PlayhouseDiagnostics.record("scheduler.agent.failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
            return nil
        }
    }

    /// A status's name for the bridge: enabled, requiresApproval, notRegistered or unavailable.
    package nonisolated static func name(of status: SchedulerAgentStatus) -> String {
        switch status {
        case .enabled: "enabled"
        case .requiresApproval: "requiresApproval"
        case .notRegistered: "notRegistered"
        case .unavailable: "unavailable"
        }
    }

    /// Whether macOS waits for the user to allow the login item; Linux never asks.
    package nonisolated static func needsApproval(_ status: SchedulerAgentStatus) -> Bool {
        #if os(Linux)
        false
        #else
        status == .requiresApproval
        #endif
    }

    package static var requiresApproval: Bool {
        needsApproval(Platform.services.schedulerAgentStatus)
    }

    private nonisolated static func sync(hasScheduledWork: Bool) {
        let services = Platform.services
        let status = services.schedulerAgentStatus
        guard status != .unavailable else { return }
        do {
            if hasScheduledWork {
                guard status != .enabled else { return }
                try services.registerSchedulerAgent()
                let status = String(describing: services.schedulerAgentStatus)
                Task { @MainActor in
                    PlayhouseDiagnostics.record("scheduler.agent.registered", fields: ["status": status])
                }
            } else {
                guard status == .enabled || status == .requiresApproval else { return }
                try services.unregisterSchedulerAgent()
                Task { @MainActor in
                    PlayhouseDiagnostics.record("scheduler.agent.unregistered", fields: [:])
                }
            }
        } catch {
            Task { @MainActor in
                PlayhouseDiagnostics.record("scheduler.agent.failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
        }
    }
}
