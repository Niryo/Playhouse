import Foundation
import GRDB

/// All monitor operations are serialized here, off the bridge's main actor.
package actor MonitorManager {
    static let shared = MonitorManager()

    private struct RunKey: Hashable {
        let store: URL
        let id: UUID
    }

    private struct Run {
        let token: String
        let task: Task<Void, Never>
    }

    private static let records = """
        SELECT m.*, n.id AS notificationID, n.created AS notificationCreated, n.message AS notificationMessage,
            (SELECT count(*) FROM monitor_notifications
             WHERE monitorID = m.id AND id > m.readThrough) AS unreadCount
        FROM monitors m LEFT JOIN monitor_notifications n ON n.id = (
            SELECT max(id) FROM monitor_notifications WHERE monitorID = m.id AND id > m.readThrough
        ) WHERE m.removing = 0
        """

    private var runs: [RunKey: Run] = [:]
    private let owner = AgentProcessIdentity.current(pid: ProcessInfo.processInfo.processIdentifier)

    static func invalid(_ message: String) -> BridgeCommandError {
        BridgeCommandError(code: "invalid_argument", message: message)
    }

    func perform(_ request: BridgeRequest, in container: PlayhouseModelContainer, runner: MonitorStepRunner) async throws -> BridgeValue {
        try recover(in: container)
        if request.command == "monitor.list" {
            return try await BridgeValue.encoding(container.pool.read { db in
                try Row.fetchAll(db, sql: Self.records + " ORDER BY m.created DESC, m.id").map(MonitorRecord.init(row:))
            })
        }

        let isCreation = request.command == "monitor.create"
        let id = try isCreation ? UUID() : request.requiredUUID("monitorID")
        let key = RunKey(store: container.storeURL, id: id)
        switch request.command {
        case "monitor.get":
            return try BridgeValue.encoding(record(id, in: container))
        case "monitor.create", "monitor.edit":
            guard let value = request.arguments["configuration"] else {
                throw Self.invalid("A monitor configuration is required.")
            }
            let decoded: MonitorConfiguration
            do {
                decoded = try value.decoded()
            } catch {
                throw Self.invalid("Invalid monitor configuration: \(error.localizedDescription)")
            }
            let config = try decoded.validated()
            let data = try JSONEncoder().encode(config)
            let now = Date().timeIntervalSince1970
            let due = config.eventTrigger == nil ? now + Double(config.intervalSeconds) : nil
            try await container.pool.write { db in
                if isCreation {
                    try db.execute(sql: """
                        INSERT INTO monitors(id, configuration, created, interval, due, expires, deleteWhenDone, eventName)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [
                            id.uuidString, data, now, config.intervalSeconds, due,
                            config.ttlSeconds.map { now + Double($0) }, config.deleteWhenDone, config.eventTrigger?.name
                        ])
                } else {
                    try Self.require(id, in: db)
                    try db.execute(sql: """
                        UPDATE monitors SET configuration = ?, interval = ?, expires = created + ?, deleteWhenDone = ?, eventName = ?,
                            due = CASE WHEN enabled AND NOT completed THEN ? ELSE NULL END WHERE id = ?
                        """, arguments: [data, config.intervalSeconds, config.ttlSeconds, config.deleteWhenDone,
                                         config.eventTrigger?.name, due, id.uuidString])
                }
            }
        case "monitor.enable", "monitor.disable":
            let enabled = request.command == "monitor.enable"
            let cancelled = try writeCancellation(in: container) { db -> Row? in
                try Self.require(id, in: db)
                return try Row.fetchOne(db, sql: """
                    UPDATE monitors SET enabled = ?, completed = CASE WHEN ? THEN 0 ELSE completed END,
                        due = CASE WHEN eventName IS NULL AND ? THEN ? + interval ELSE NULL END,
                        cancelled = cancelled OR (NOT ? AND claim IS NOT NULL)
                    WHERE id = ? AND enabled != ? RETURNING claim, process
                    """, arguments: [enabled, enabled, enabled, Date().timeIntervalSince1970,
                                     enabled, id.uuidString, enabled])
            }
            if !enabled, let cancelled { await cancel(key, record: cancelled) }
        case "monitor.remove":
            let cancelled = try writeCancellation(in: container) { db in
                try Self.require(id, in: db)
                return try Row.fetchOne(db, sql: """
                    UPDATE monitors SET removing = 1, enabled = 0, cancelled = 1, due = NULL
                    WHERE id = ? RETURNING claim, process
                    """, arguments: [id.uuidString])
            }
            if let cancelled { try await remove(key, record: cancelled, in: container) }
            MonitorChanges.signal(for: container.storeURL).post()
            return .null
        case "monitor.run-now":
            if try !claim(id, at: .now, manually: true, in: container, runner: runner) {
                _ = try record(id, in: container)
                throw BridgeCommandError(code: "not_runnable", message: "This monitor is disabled, finished, expired, or already running.")
            }
        case "monitor.history":
            return try await BridgeValue.encoding(container.pool.read { db in
                try Self.require(id, in: db)
                return try Row.fetchAll(db, sql: """
                    SELECT id, created, message FROM monitor_notifications WHERE monitorID = ? ORDER BY id DESC
                    """, arguments: [id.uuidString]).map(MonitorNotification.init(row:))
            })
        case "monitor.mark-read":
            guard let through = try request.optionalInteger("through", in: 1...Int.max) else {
                throw Self.invalid("Specify the ID of the latest notification you have read.")
            }
            try await container.pool.write { db in
                try Self.require(id, in: db)
                guard try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM monitor_notifications WHERE monitorID = ? AND id = ?)
                    """, arguments: [id.uuidString, through]) == true else {
                    throw Self.invalid("That notification does not belong to this monitor.")
                }
                try db.execute(sql: "UPDATE monitors SET readThrough = max(readThrough, ?) WHERE id = ?",
                               arguments: [through, id.uuidString])
            }
        case "monitor.notify":
            let message = try request.requiredString("message").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty, message.utf8.count <= 65_536 else {
                throw Self.invalid("Enter a notification between 1 and 65,536 bytes.")
            }
            try await container.pool.write { db in
                try Self.require(id, in: db)
                try db.execute(sql: "INSERT INTO monitor_notifications(monitorID, created, message) VALUES (?, ?, ?)",
                               arguments: [id.uuidString, Date().timeIntervalSince1970, message])
            }
        default:
            throw BridgeCommandError(code: "unknown_command", message: "Unknown monitor command.")
        }
        MonitorChanges.signal(for: container.storeURL).post()
        return try BridgeValue.encoding(record(id, in: container))
    }

    @MainActor
    package static func subscribeToDomainEvents() {
        PlayhouseEvents.subscribe { event, request in
            guard let request else { return }
            let runner = MonitorStepRunner(request: request)
            BridgeBackgroundWork.onBegin?()
            Task {
                defer { BridgeBackgroundWork.onEnd?() }
                do {
                    #if DEBUG
                    let directory = request.dataDirectory
                    #else
                    let directory: String? = nil
                    #endif
                    let container = try PlayhouseStore.makeContainer(dataDirectory: directory)
                    try await shared.receive(event, in: container, runner: runner)
                } catch {
                    await MainActor.run {
                        PlayhouseDiagnostics.record("monitor.event.failed", fields: PlayhouseDiagnostics.errorFields(error))
                    }
                }
            }
        }
    }

    private func receive(_ event: PlayhouseEvent, in container: PlayhouseModelContainer, runner: MonitorStepRunner) throws {
        let candidates = try container.pool.read { db -> [UUID] in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, configuration FROM monitors
                WHERE eventName IN (?, ?) AND enabled = 1 AND completed = 0 AND removing = 0
                """, arguments: [event.name, MonitorEventTrigger.allEvents])
            return rows.compactMap { row in
                let config: Data = row["configuration"]
                let id: String = row["id"]
                guard (try? JSONDecoder().decode(MonitorConfiguration.self, from: config))?.eventTrigger?.matches(event) == true
                else { return nil }
                return UUID(uuidString: id)
            }
        }
        guard !candidates.isEmpty else { return }
        try recover(in: container)
        for id in candidates {
            _ = try claim(id, at: .now, manually: false, event: event, in: container, runner: runner)
        }
    }

    func tick(at now: Date, in container: PlayhouseModelContainer, runner: MonitorStepRunner) async throws {
        try recover(in: container)
        let time = now.timeIntervalSince1970
        let expired = try writeCancellation(in: container) { db in
            try Row.fetchAll(db, sql: """
                UPDATE monitors SET removing = 1, enabled = 0, cancelled = 1, due = NULL
                WHERE expires <= ? AND removing = 0 RETURNING id, claim, process
                """, arguments: [time])
        }
        if !expired.isEmpty { MonitorChanges.signal(for: container.storeURL).post() }
        for row in expired {
            guard let id = UUID(uuidString: row["id"]) else { continue }
            try await remove(RunKey(store: container.storeURL, id: id), record: row, in: container)
        }
        if !expired.isEmpty {
            await SchedulerAgent.sync(store: container)
        }
        // An overdue poll can still run within its interval. Once that entire
        // window has passed, report the miss and resume on the next cadence.
        let missed = try await container.pool.write { db in
            try db.execute(sql: """
                UPDATE monitors SET due = ? + interval, error = 'Missed polling interval'
                WHERE enabled = 1 AND completed = 0 AND removing = 0 AND claim IS NULL
                    AND due <= ? AND due + interval <= ?
                    AND (expires IS NULL OR expires > ?)
                """, arguments: [time, time, time, time])
            return db.changesCount
        }
        if missed > 0 { MonitorChanges.signal(for: container.storeURL).post() }
        let due = try await container.pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM monitors WHERE enabled = 1 AND completed = 0 AND claim IS NULL AND due <= ? ORDER BY due
                """, arguments: [time])
        }
        for id in due.compactMap(UUID.init(uuidString:)) {
            _ = try claim(id, at: now, manually: false, in: container, runner: runner)
        }
    }

    /// Cancellation snapshots are GRDB rows. Read them without crossing a suspension point,
    /// so the claim and process they identify stay in the monitor actor.
    private func writeCancellation<T>(in container: PlayhouseModelContainer,
                                      _ update: (Database) throws -> T) throws -> T {
        try container.pool.write(update)
    }

    private static func require(_ id: UUID, in db: Database) throws {
        guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM monitors WHERE id = ? AND removing = 0)",
                                arguments: [id.uuidString]) == true else {
            throw BridgeCommandError(code: "not_found", message: "Monitor \(id) does not exist.")
        }
    }

    private func record(_ id: UUID, in container: PlayhouseModelContainer) throws -> MonitorRecord {
        try container.pool.read { db in
            try Self.require(id, in: db)
            guard let row = try Row.fetchOne(db, sql: Self.records + " AND m.id = ?", arguments: [id.uuidString]) else {
                throw BridgeCommandError(code: "not_found", message: "Monitor \(id) does not exist.")
            }
            return try MonitorRecord(row: row)
        }
    }

    private func claim(_ id: UUID, at now: Date, manually: Bool, event: PlayhouseEvent? = nil, in container: PlayhouseModelContainer,
                       runner: MonitorStepRunner) throws -> Bool {
        let token = UUID().uuidString
        let time = now.timeIntervalSince1970
        guard let owner else {
            throw BridgeCommandError(code: "operation_failed", message: "Could not identify this monitor daemon.")
        }
        let ownerData = try JSONEncoder().encode(owner)
        let config = try container.pool.write { db -> MonitorConfiguration? in
            if let event {
                guard let configuration = try Data.fetchOne(db, sql: "SELECT configuration FROM monitors WHERE id = ?", arguments: [id.uuidString]),
                      try JSONDecoder().decode(MonitorConfiguration.self, from: configuration).eventTrigger?.matches(event) == true
                else { return nil }
            }
            let data = try Data.fetchOne(db, sql: """
                UPDATE monitors SET claim = ?, owner = ?, cancelled = 0, lastRun = ?, due = NULL, error = NULL
                WHERE id = ? AND enabled = 1 AND completed = 0 AND claim IS NULL
                    AND (expires IS NULL OR expires > ?) AND (? OR due <= ?) RETURNING configuration
                """, arguments: [token, ownerData, time, id.uuidString, time, manually || event != nil, time])
            return try data.map { try JSONDecoder().decode(MonitorConfiguration.self, from: $0) }
        }
        guard let config else { return false }
        let key = RunKey(store: container.storeURL, id: id)
        let task = Task {
            BridgeBackgroundWork.onBegin?()
            #if os(Linux)
            let countedWork = BridgeBackgroundWork.onBeginInstallWork?() != nil
            #endif
            defer {
                #if os(Linux)
                if countedWork { BridgeBackgroundWork.onEndInstallWork?() }
                #endif
                BridgeBackgroundWork.onEnd?()
            }
            let outcome: Result<Bool, Error>
            do {
                let stop = try await runner.poll(id, configuration: config, event: event) { process in
                    try await self.recordProcess(process, key: key, token: token, in: container)
                }
                outcome = .success(stop)
            } catch {
                outcome = .failure(error)
            }
            finish(key, token: token, outcome: outcome, in: container, cancelled: Task.isCancelled,
                   finishedAt: max(now, .now))
        }
        runs[key] = Run(token: token, task: task)
        MonitorChanges.signal(for: container.storeURL).post()
        return true
    }

    private func recordProcess(_ process: AgentProcessIdentity?, key: RunKey, token: String,
                               in container: PlayhouseModelContainer) throws {
        let data = try process.map { try JSONEncoder().encode($0) }
        try container.pool.write { db in
            try db.execute(sql: """
                UPDATE monitors SET process = ? WHERE id = ? AND claim = ? AND ( ? OR (enabled = 1 AND cancelled = 0))
                """, arguments: [data, key.id.uuidString, token, process == nil])
            if process != nil, db.changesCount == 0 { throw CancellationError() }
        }
    }

    private func finish(_ key: RunKey, token: String, outcome: Result<Bool, Error>,
                        in container: PlayhouseModelContainer, cancelled: Bool, finishedAt: Date) {
        defer { if runs[key]?.token == token { runs[key] = nil } }
        let stopped = !cancelled && (try? outcome.get()) == true
        let message: String?
        if case .failure(let error) = outcome, !cancelled, !(error is CancellationError) {
            message = error.localizedDescription
        } else {
            message = nil
        }
        do {
            try container.pool.write { db in
                if stopped {
                    try db.execute(sql: "DELETE FROM monitors WHERE id = ? AND claim = ? AND enabled AND NOT cancelled AND deleteWhenDone",
                                   arguments: [key.id.uuidString, token])
                }
                try db.execute(sql: """
                    UPDATE monitors SET claim = NULL, owner = NULL, process = NULL, cancelled = 0,
                        completed = ? AND enabled AND NOT cancelled,
                        enabled = enabled AND NOT (? AND NOT cancelled),
                        due = CASE WHEN eventName IS NULL AND enabled AND (NOT ? OR cancelled) THEN ? + interval ELSE NULL END,
                        error = CASE WHEN cancelled THEN NULL ELSE ? END WHERE id = ? AND claim = ?
                    """, arguments: [stopped, stopped, stopped, finishedAt.timeIntervalSince1970, message,
                                     key.id.uuidString, token])
            }
            MonitorChanges.signal(for: container.storeURL).post()
            if stopped {
                Task { await SchedulerAgent.sync(store: container) }
            }
        } catch {
            Task { @MainActor in
                PlayhouseDiagnostics.record("monitor.finish.failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
        }
    }

    private func cancel(_ key: RunKey, record: Row) async {
        guard let token: String = record["claim"] else { return }
        if let run = runs[key], run.token == token {
            run.task.cancel()
            await run.task.value
        } else if let process = Self.identity(record["process"]) {
            MonitorStepRunner.kill(process)
        }
    }

    private func remove(_ key: RunKey, record: Row, in container: PlayhouseModelContainer) async throws {
        await cancel(key, record: record)
        try deleteRemoved(key.id.uuidString, in: container)
    }

    private func deleteRemoved(_ id: String, in container: PlayhouseModelContainer) throws {
        try container.pool.write { db in
            try db.execute(sql: "DELETE FROM monitors WHERE id = ? AND removing = 1", arguments: [id])
        }
    }

    private static func identity(_ encoded: Data?) -> AgentProcessIdentity? {
        encoded.flatMap { try? JSONDecoder().decode(AgentProcessIdentity.self, from: $0) }
    }

    private func recover(in container: PlayhouseModelContainer) throws {
        // A daemon can exit after the delete intent commits and before it signals
        // the child. Keep that identity until the signal has been sent.
        let removals = try container.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT id, process FROM monitors WHERE removing = 1")
        }
        for row in removals {
            if let process = Self.identity(row["process"]) { MonitorStepRunner.kill(process) }
            try deleteRemoved(row["id"], in: container)
        }
        if !removals.isEmpty { MonitorChanges.signal(for: container.storeURL).post() }
        let activeTokens = Set(runs.filter { $0.key.store == container.storeURL }.map { $0.value.token })
        let interrupted = try container.pool.read { db in
            try Row.fetchAll(db, sql: "SELECT claim, owner, process FROM monitors WHERE claim IS NOT NULL")
                .filter { row in
                    guard !activeTokens.contains(row["claim"]) else { return false }
                    guard let recordedOwner = Self.identity(row["owner"]) else { return true }
                    return recordedOwner == owner || !recordedOwner.isAlive
                }
        }
        guard !interrupted.isEmpty else { return }
        for row in interrupted {
            if let process = Self.identity(row["process"]) { MonitorStepRunner.kill(process) }
        }
        let now = Date().timeIntervalSince1970
        try container.pool.write { db in
            for row in interrupted {
                let token: String = row["claim"]
                try db.execute(sql: """
                    UPDATE monitors SET claim = NULL, owner = NULL, process = NULL, cancelled = 0,
                        error = CASE WHEN cancelled THEN NULL ELSE 'Poll interrupted' END,
                        due = CASE WHEN eventName IS NULL AND enabled THEN ? + interval ELSE NULL END WHERE claim = ?
                    """, arguments: [now, token])
            }
        }
        MonitorChanges.signal(for: container.storeURL).post()
    }
}
