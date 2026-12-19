import Foundation
import GRDB

package struct MonitorStep: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, CaseIterable, Sendable {
        case script, prompt
    }

    package var kind: Kind = .script
    package var text = ""
}

package struct MonitorEventTrigger: Codable, Equatable, Sendable {
    package let name: String
    package let fields: [String: BridgeValue]
    package let once: Bool?

    package static let allEvents = "*"

    private enum CodingKeys: String, CodingKey {
        case name, fields, once
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        fields = try values.decodeIfPresent([String: BridgeValue].self, forKey: .fields) ?? [:]
        once = try values.decodeIfPresent(Bool.self, forKey: .once)
    }

    func matches(_ event: PlayhouseEvent) -> Bool {
        (name == Self.allEvents || name == event.name) && fields.allSatisfy { key, value in
            if key == "pluginID", let pluginID = event.pluginID { return value == .string(pluginID) }
            return event.payload[key] == value
        }
    }
}

package struct MonitorConfiguration: Codable, Equatable, Sendable {
    package var name = ""
    package var intervalSeconds = 60
    package var eventTrigger: MonitorEventTrigger?
    package var workingDirectory = FileManager.default.homeDirectoryForCurrentUser.path
    package var action = MonitorStep()
    package var stopCondition = MonitorStep()
    package var provider: ConversationProvider?
    package var ttlSeconds: Int?
    package var deleteWhenDone = false
    package var timeoutSeconds = 600

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case name, intervalSeconds, workingDirectory, action, stopCondition, provider
        case ttlSeconds, deleteWhenDone, timeoutSeconds, eventTrigger
    }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        intervalSeconds = try values.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? 60
        eventTrigger = try values.decodeIfPresent(MonitorEventTrigger.self, forKey: .eventTrigger)
        workingDirectory = try values.decode(String.self, forKey: .workingDirectory)
        action = try values.decode(MonitorStep.self, forKey: .action)
        stopCondition = try values.decodeIfPresent(MonitorStep.self, forKey: .stopCondition) ?? MonitorStep()
        provider = try values.decodeIfPresent(ConversationProvider.self, forKey: .provider)
        ttlSeconds = try values.decodeIfPresent(Int.self, forKey: .ttlSeconds)
        deleteWhenDone = try values.decodeIfPresent(Bool.self, forKey: .deleteWhenDone) ?? false
        timeoutSeconds = try values.decodeIfPresent(Int.self, forKey: .timeoutSeconds) ?? 600
    }

    func validated() throws -> Self {
        var config = self
        config.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !config.name.isEmpty, intervalSeconds >= 60, timeoutSeconds > 0,
              ttlSeconds.map({ $0 > 0 }) ?? true else {
            throw MonitorManager.invalid("Enter a name, an interval of at least 60 seconds, and positive timeout and TTL values.")
        }
        if let eventTrigger, eventTrigger.name != MonitorEventTrigger.allEvents, !PlayhouseEventName.names.contains(eventTrigger.name) {
            throw MonitorManager.invalid("Choose * or a supported Playhouse event: \(PlayhouseEventName.names.joined(separator: ", ")).")
        }
        for step in eventTrigger?.once == true ? [action] : [action, stopCondition] {
            guard !step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !step.text.contains("\0") else {
                throw MonitorManager.invalid(eventTrigger?.once == true ? "Enter an action." : "Enter both an action and a stop condition.")
            }
            if step.kind == .prompt, provider == nil {
                throw MonitorManager.invalid("Select a provider for prompt steps.")
            }
        }
        var directory: ObjCBool = false
        guard workingDirectory.hasPrefix("/"), !workingDirectory.contains("\0"),
              FileManager.default.fileExists(atPath: workingDirectory, isDirectory: &directory),
              directory.boolValue else {
            throw MonitorManager.invalid("Choose an existing absolute working directory.")
        }
        config.workingDirectory = URL(fileURLWithPath: workingDirectory, isDirectory: true).standardizedFileURL.path
        return config
    }
}

package struct MonitorNotification: Codable, Equatable, Identifiable, Sendable {
    package let id: Int
    package let createdAt: Date
    package let message: String

    init(row: Row) {
        id = row["id"]
        createdAt = Date(timeIntervalSince1970: row["created"])
        message = row["message"]
    }
}

package struct MonitorRecord: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let configuration: MonitorConfiguration
    package let createdAt: Date
    package let nextRun: Date?
    package let lastRun: Date?
    package let enabled: Bool
    package let completed: Bool
    package let running: Bool
    package let error: String?
    package let unreadCount: Int
    package let latestUnread: MonitorNotification?

    init(row: Row) throws {
        guard let id = UUID(uuidString: row["id"]) else {
            throw MonitorManager.invalid("The monitor record has an invalid ID.")
        }
        self.id = id
        configuration = try JSONDecoder().decode(MonitorConfiguration.self, from: row["configuration"])
        createdAt = Date(timeIntervalSince1970: row["created"])
        nextRun = (row["due"] as Double?).map { Date(timeIntervalSince1970: $0) }
        lastRun = (row["lastRun"] as Double?).map { Date(timeIntervalSince1970: $0) }
        enabled = row["enabled"]
        completed = row["completed"]
        running = (row["claim"] as String?) != nil
        error = row["error"]
        unreadCount = row["unreadCount"]
        if let notificationID: Int = row["notificationID"] {
            latestUnread = MonitorNotification(id: notificationID, created: row["notificationCreated"], message: row["notificationMessage"])
        } else {
            latestUnread = nil
        }
    }
}

extension MonitorNotification {
    fileprivate init(id: Int, created: Double, message: String) {
        self.id = id
        self.createdAt = Date(timeIntervalSince1970: created)
        self.message = message
    }
}

enum MonitorSchema {
    static func prepare(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE IF NOT EXISTS monitors (
                id TEXT PRIMARY KEY NOT NULL, configuration BLOB NOT NULL, created REAL NOT NULL,
                interval INTEGER NOT NULL, due REAL, expires REAL, lastRun REAL, error TEXT,
                enabled INTEGER NOT NULL DEFAULT 1, completed INTEGER NOT NULL DEFAULT 0,
                deleteWhenDone INTEGER NOT NULL, readThrough INTEGER NOT NULL DEFAULT 0,
                claim TEXT, owner BLOB, process BLOB, cancelled INTEGER NOT NULL DEFAULT 0, removing INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS monitors_due ON monitors(due) WHERE enabled = 1 AND completed = 0;
            CREATE INDEX IF NOT EXISTS monitors_claims ON monitors(claim) WHERE claim IS NOT NULL;
            CREATE INDEX IF NOT EXISTS monitors_expiry ON monitors(expires) WHERE expires IS NOT NULL;
            CREATE TABLE IF NOT EXISTS monitor_notifications (
                id INTEGER PRIMARY KEY AUTOINCREMENT, monitorID TEXT NOT NULL REFERENCES monitors(id) ON DELETE CASCADE,
                created REAL NOT NULL, message TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS monitor_notifications_history ON monitor_notifications(monitorID, id DESC);
            """)
        if try !db.columns(in: "monitors").contains(where: { $0.name == "eventName" }) {
            try db.execute(sql: "ALTER TABLE monitors ADD COLUMN eventName TEXT")
        }
        try db.execute(sql: "CREATE INDEX IF NOT EXISTS monitors_event ON monitors(eventName) WHERE enabled = 1 AND completed = 0")
    }
}

/// Monitor changes have their own signal, so task and conversation writes do not
/// require the sidebar to reload its list.
package enum MonitorChanges {
    package static func signal(for store: URL) -> StoreChangeSignal {
        StoreChangeSignal(storeURL: store.resolvingSymlinksInPath().appendingPathExtension("monitors"))
    }
}
