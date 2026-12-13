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

/// The background agent that runs `playhouse-cli schedule tick` each minute, so schedules fire
/// while the app is closed. It's registered only while a schedule is active, so Playhouse
/// leaves nothing running in the background otherwise. `PlatformServices` registers it: a
/// launch agent on macOS.
@MainActor
package enum SchedulerAgent {
    private nonisolated static let schedulerQueue = DispatchQueue(label: "playhouse.scheduler.registration")

    package static func sync(store: PlayhouseModelContainer) async {
        guard !PlayhouseAppIdentity.isTestBundle else { return }
        #if os(Linux)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            schedulerQueue.async {
                defer { done.resume() }
                guard let linux = Platform.services as? LinuxPlatformServices, linux.schedulerUsesStore(store.storeURL),
                      let hasWork = scheduledWork(in: store) else { return }
                sync(hasActiveSchedules: hasWork)
            }
        }
        #else
        let hasWork: Bool? = await withCheckedContinuation { done in
            schedulerQueue.async { done.resume(returning: scheduledWork(in: store)) }
        }
        if let hasWork { sync(hasActiveSchedules: hasWork) }
        #endif
    }

    private nonisolated static func scheduledWork(in store: PlayhouseModelContainer) -> Bool? {
        do {
            return try store.pool.read { db in
                try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM monitors WHERE (enabled = 1 AND completed = 0) OR expires IS NOT NULL)
                        OR EXISTS(SELECT 1 FROM board_tasks WHERE scheduleKindRawValue IS NOT NULL AND NOT schedulePaused)
                        OR EXISTS(SELECT 1 FROM board_tasks WHERE limitContinueAt IS NOT NULL)
                    """) ?? false
            }
        } catch {
            Task { @MainActor in
                PlayhouseDiagnostics.record("scheduler.agent.failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
            return nil
        }
    }

    package static var requiresApproval: Bool {
        #if os(Linux)
        false
        #else
        Platform.services.schedulerAgentStatus == .requiresApproval
        #endif
    }

    private nonisolated static func sync(hasActiveSchedules: Bool) {
        let services = Platform.services
        let status = services.schedulerAgentStatus
        guard status != .unavailable else { return }
        do {
            if hasActiveSchedules {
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
