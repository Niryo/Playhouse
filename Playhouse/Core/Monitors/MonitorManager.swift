import Foundation
import GRDB

/// All monitor operations are serialized here, off the bridge's main actor.
package actor MonitorManager {
    static let shared = MonitorManager()

    private struct RunKey: Hashable {
        let store: URL
        let id: UUID
    }

    private enum Disposition: String {
        case stop, disable, delete
    }

    private struct Run {
        let token: String
        let task: Task<Void, Never>
        var disposition: Disposition?
    }

    private static let records = """
        SELECT m.*, n.id AS notificationID, n.created AS notificationCreated, n.message AS notificationMessage,
            (SELECT count(*) FROM monitor_notifications
             WHERE monitorID = m.id AND id > m.readThrough) AS unreadCount
        FROM monitors m LEFT JOIN monitor_notifications n ON n.id = (
            SELECT max(id) FROM monitor_notifications WHERE monitorID = m.id AND id > m.readThrough
        ) WHERE m.removing = 0
        """

    private var intervalTimers: [URL: Task<Void, Never>] = [:]
    private var runs: [RunKey: Run] = [:]
    private let owner = AgentProcessIdentity.current(pid: ProcessInfo.processInfo.processIdentifier)

    static func invalid(_ message: String) -> BridgeCommandError {
        BridgeCommandError(code: "invalid_argument", message: message)
    }

    func perform(_ request: BridgeRequest, in container: PlayhouseModelContainer, runner: MonitorStepRunner) async throws -> BridgeValue {
        try recover(in: container)
        if request.command == "monitor.list" {
            return try await BridgeValue.encoding(Self.read(in: container) { db in
                try Row.fetchAll(db, sql: Self.records + " ORDER BY m.created DESC, m.id").map(MonitorRecord.init(row:))
            })
        }

        let isCreation = request.command == "monitor.create"
        let id = try isCreation ? UUID() : request.requiredUUID("monitorID")
        let key = RunKey(store: container.storeURL, id: id)
        let changesCadence = ["monitor.create", "monitor.edit", "monitor.enable", "monitor.disable", "monitor.remove"]
            .contains(request.command)
        defer {
            if changesCadence { armShortIntervalTimer(in: container, runner: runner) }
        }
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
            try await Self.write(in: container) { db in
                if isCreation {
                    try db.execute(sql: """
                        INSERT INTO monitors(id, configuration, created, interval, due, expires, deleteWhenDone)
                        VALUES (?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [
                            id.uuidString, data, now, config.intervalSeconds, due,
                            config.ttlSeconds.map { now + Double($0) }, config.deleteWhenDone
                        ])
                } else {
                    try Self.require(id, in: db)
                    try db.execute(sql: """
                        UPDATE monitors SET configuration = ?, interval = ?, expires = created + ?, deleteWhenDone = ?,
                            due = CASE WHEN enabled AND NOT completed THEN ? ELSE NULL END WHERE id = ?
                        """, arguments: [data, config.intervalSeconds, config.ttlSeconds, config.deleteWhenDone,
                                         due, id.uuidString])
                    try db.execute(sql: "DELETE FROM monitor_event_subscriptions WHERE monitorID = ?",
                                   arguments: [id.uuidString])
                }
                for name in config.eventTrigger?.names ?? [] {
                    try db.execute(sql: "INSERT INTO monitor_event_subscriptions (monitorID, eventName) VALUES (?, ?)",
                                   arguments: [id.uuidString, name])
                }
            }
        case "monitor.enable", "monitor.disable":
            let enabled = request.command == "monitor.enable"
            let cancelled = try writeCancellation(in: container) { db -> Row? in
                try Self.require(id, in: db)
                return try Row.fetchOne(db, sql: """
                    UPDATE monitors SET enabled = ?, completed = CASE WHEN ? THEN 0 ELSE completed END,
                        due = CASE WHEN ? AND NOT EXISTS (
                            SELECT 1 FROM monitor_event_subscriptions WHERE monitorID = monitors.id
                        ) THEN ? + interval ELSE NULL END,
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
            return try await BridgeValue.encoding(Self.read(in: container) { db in
                try Self.require(id, in: db)
                return try Row.fetchAll(db, sql: """
                    SELECT id, created, message FROM monitor_notifications WHERE monitorID = ? ORDER BY id DESC
                    """, arguments: [id.uuidString]).map(MonitorNotification.init(row:))
            })
        case "monitor.mark-read":
            guard let through = try request.optionalInteger("through", in: 1...Int.max) else {
                throw Self.invalid("Specify the ID of the latest notification you have read.")
            }
            try await Self.write(in: container) { db in
                try Self.require(id, in: db)
                guard try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM monitor_notifications WHERE monitorID = ? AND id = ?)
                    """, arguments: [id.uuidString, through]) == true else {
                    throw Self.invalid("That notification does not belong to this monitor.")
                }
                try db.execute(sql: "UPDATE monitors SET readThrough = max(readThrough, ?) WHERE id = ?",
                               arguments: [through, id.uuidString])
            }
        case "monitor.control":
            guard let disposition = Disposition(rawValue: try request.requiredString("disposition")) else {
                throw Self.invalid("Choose stop, disable, or delete.")
            }
            guard let run = runs[key], run.token == request.arguments["runToken"]?.string, !run.task.isCancelled else {
                throw Self.invalid("Monitor control must be requested by the current action.")
            }
            runs[key]?.disposition = disposition
            return .null
        case "monitor.notify":
            let message = try request.requiredString("message").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty, message.utf8.count <= 65_536 else {
                throw Self.invalid("Enter a notification between 1 and 65,536 bytes.")
            }
            try await Self.write(in: container) { db in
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
                SELECT DISTINCT m.id, m.configuration
                FROM monitor_event_subscriptions s JOIN monitors m ON m.id = s.monitorID
                WHERE s.eventName IN (?, ?) AND m.enabled = 1 AND m.completed = 0 AND m.removing = 0
                """, arguments: [event.name, MonitorEventTrigger.allEvents])
            return rows.compactMap { row in
                let configuration: Data = row["configuration"]
                let id: String = row["id"]
                guard (try? JSONDecoder().decode(MonitorConfiguration.self, from: configuration))?
                    .eventTrigger?.matches(event) == true else { return nil }
                return UUID(uuidString: id)
            }
        }
        guard !candidates.isEmpty else { return }
        try recover(in: container)
        for id in candidates {
            _ = try claim(id, at: .now, manually: false, event: event, in: container, runner: runner)
        }
    }

    func tick(at now: Date, in container: PlayhouseModelContainer, runner: MonitorStepRunner,
              armTimer: Bool = true) async throws {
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
        let missed = try await Self.write(in: container) { db in
            try db.execute(sql: """
                UPDATE monitors SET due = ? + interval, error = 'Missed polling interval'
                WHERE enabled = 1 AND completed = 0 AND removing = 0 AND claim IS NULL
                    AND interval >= 60 AND due <= ? AND due + interval <= ?
                    AND (expires IS NULL OR expires > ?)
                """, arguments: [time, time, time, time])
            return db.changesCount
        }
        if missed > 0 { MonitorChanges.signal(for: container.storeURL).post() }
        let due = try await Self.read(in: container) { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM monitors WHERE enabled = 1 AND completed = 0 AND claim IS NULL AND due <= ? ORDER BY due
                """, arguments: [time])
        }
        for id in due.compactMap(UUID.init(uuidString:)) {
            _ = try claim(id, at: now, manually: false, in: container, runner: runner)
        }
        if armTimer { armShortIntervalTimer(in: container, runner: runner) }
    }

    private func armShortIntervalTimer(in container: PlayhouseModelContainer, runner: MonitorStepRunner,
                                       retryDelay: TimeInterval = 0) {
        let store = container.storeURL
        intervalTimers.removeValue(forKey: store)?.cancel()
        guard let due = try? container.pool.read({ db in
            try Double.fetchOne(db, sql: """
                SELECT due FROM monitors WHERE enabled = 1 AND completed = 0 AND removing = 0
                    AND due IS NOT NULL AND claim IS NULL AND interval < 60 ORDER BY due LIMIT 1
                """)
        }) else { return }
        let scheduledRunner = runner.forAutomaticInterval()
        BridgeBackgroundWork.onBegin?()
        intervalTimers[store] = Task {
            defer { BridgeBackgroundWork.onEnd?() }
            do {
                try await Task.sleep(for: .seconds(max(retryDelay, due - Date().timeIntervalSince1970)))
                try Task.checkCancellation()
                intervalTimers[store] = nil
                try await PlayhouseProcessEnvironment.$requestEnvironment.withValue(scheduledRunner.environment) {
                    try await tick(at: .now, in: container, runner: scheduledRunner)
                }
            } catch is CancellationError {
                return
            } catch {
                await MainActor.run {
                    PlayhouseDiagnostics.record("monitor.interval.failed", fields: PlayhouseDiagnostics.errorFields(error))
                }
                if intervalTimers[store] == nil { armShortIntervalTimer(in: container, runner: runner, retryDelay: 1) }
            }
        }
    }

    // Use the synchronous GRDB overloads on a worker thread. The asynchronous
    // overloads can abort in swift_task_dealloc on the macOS debug runtime.
    private static func read<T: Sendable>(in container: PlayhouseModelContainer,
                                          _ query: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await PlayhouseBackgroundOperation.run { try container.pool.read(query) }
    }

    private static func write<T: Sendable>(in container: PlayhouseModelContainer,
                                           _ update: @escaping @Sendable (Database) throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await PlayhouseBackgroundOperation.run { try container.pool.write(update) }
    }

    /// Capture the claim and its process without crossing a suspension point.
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
                WHERE id = ? AND enabled = 1 AND completed = 0 AND removing = 0 AND claim IS NULL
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
                let shouldStop = try await runner.poll(id, token: token, configuration: config, event: event) { process in
                    try await self.recordProcess(process, key: key, token: token, in: container)
                }
                outcome = .success(shouldStop)
            } catch {
                outcome = .failure(error)
            }
            finish(key, token: token, outcome: outcome, in: container, cancelled: Task.isCancelled,
                   finishedAt: max(now, .now))
            armShortIntervalTimer(in: container, runner: runner)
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
        let disposition: Disposition?
        if !cancelled, case let .success(shouldStop) = outcome {
            disposition = runs[key]?.disposition ?? (shouldStop ? .stop : nil)
        } else {
            disposition = nil
        }
        let stopped = disposition == .stop
        let disabled = stopped || disposition == .disable
        let deleted = disposition == .delete
        let message: String?
        if case .failure(let error) = outcome, !cancelled, !(error is CancellationError) {
            message = error.localizedDescription
        } else {
            message = nil
        }
        do {
            try container.pool.write { db in
                if stopped || deleted {
                    try db.execute(sql: """
                        DELETE FROM monitors WHERE id = ? AND claim = ? AND enabled AND NOT cancelled AND (? OR deleteWhenDone)
                        """, arguments: [key.id.uuidString, token, deleted])
                }
                try db.execute(sql: """
                    UPDATE monitors SET claim = NULL, owner = NULL, process = NULL, cancelled = 0,
                        completed = ? AND enabled AND NOT cancelled,
                        enabled = enabled AND NOT (? AND NOT cancelled),
                        due = CASE WHEN enabled AND (NOT ? OR cancelled) AND NOT EXISTS (
                            SELECT 1 FROM monitor_event_subscriptions WHERE monitorID = monitors.id
                        ) THEN COALESCE(due, ? + interval) ELSE NULL END,
                        error = CASE WHEN cancelled THEN NULL ELSE ? END WHERE id = ? AND claim = ?
                    """, arguments: [stopped, disabled, disabled, finishedAt.timeIntervalSince1970, message,
                                     key.id.uuidString, token])
            }
            MonitorChanges.signal(for: container.storeURL).post()
            if disabled || deleted {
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
                        due = CASE WHEN enabled AND NOT EXISTS (
                            SELECT 1 FROM monitor_event_subscriptions WHERE monitorID = monitors.id
                        ) THEN COALESCE(due, ? + interval) ELSE NULL END WHERE claim = ?
                    """, arguments: [now, token])
            }
        }
        MonitorChanges.signal(for: container.storeURL).post()
    }
}
