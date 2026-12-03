import Foundation
import GRDB

/// Recover SwiftData stores in the order the old app preferred them. Both can remain
/// on disk after the old app copied Playhouse.store to Playhouse-v2.store.
enum SwiftDataStoreMigration {
    private static let filenames = ["Playhouse-v2.store", "Playhouse.store"]

    private static func sources(in directory: URL) -> [URL] {
        filenames.map { directory.appendingPathComponent($0) }.filter {
            FileManager.default.fileExists(atPath: $0.path) || POSIX.isSymbolicLink($0.path)
        }
    }

    static func supersedesLifecycleReset(in container: PlayhouseModelContainer) throws -> Bool {
        if !sources(in: container.storeURL.deletingLastPathComponent()).isEmpty { return true }
        return try container.pool.read { db in
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS (
                    SELECT 1 FROM store_meta
                    WHERE key = 'migratedFromSwiftData' OR key GLOB 'swiftDataRecovery:*'
                )
                """) ?? false
        }
    }

    struct Report: Sendable {
        let event: String
        let fields: [String: String]
    }

    static func recover(in container: PlayhouseModelContainer) -> [Report] {
        let sources = sources(in: container.storeURL.deletingLastPathComponent())
        guard !sources.isEmpty else { return [] }

        var reports: [Report] = []
        for source in sources {
            let filename = source.lastPathComponent
            var phase = "read-completion"
            do {
                let imported = try container.pool.write { db in
                    let previous = try String.fetchOne(db, sql: "SELECT value FROM store_meta WHERE key = 'migratedFromSwiftData'")
                    let key = "swiftDataRecovery:" + filename
                    if previous == filename { return false }
                    if try String.fetchOne(db, sql: "SELECT value FROM store_meta WHERE key = ?",
                                           arguments: [key]) != nil { return false }

                    phase = "open-source"
                    let revision = try ModelStoreSchema.nextRevision(db)
                    try withSnapshot(of: source) { legacy in
                        phase = "validate-schema"
                        guard try String.fetchOne(legacy, sql: "PRAGMA quick_check") == "ok" else {
                            throw StoreSchemaRepairError("SwiftData integrity check failed.")
                        }
                        let taskColumns = try columns(in: "ZBOARDTASK", of: legacy)
                        let chatColumns = try columns(in: "ZSTANDALONECHAT", of: legacy)
                        let required: Set<String> = ["Z_PK", "ZID", "ZTITLE", "ZSTATUSRAWVALUE", "ZCREATEDAT"]
                        guard try legacy.tableExists("Z_METADATA"), required.isSubset(of: taskColumns),
                              chatColumns.isEmpty || required.isSubset(of: chatColumns) else {
                            throw StoreSchemaRepairError("Unsupported SwiftData task schema.")
                        }
                        phase = "import-records"
                        try copy(BoardTask.self, table: "ZBOARDTASK", columns: taskColumns, from: legacy, to: db, revision: revision)
                        try copy(StandaloneChat.self, table: "ZSTANDALONECHAT", columns: chatColumns, from: legacy, to: db, revision: revision)
                    }
                    // A bubble's parent may have been deleted in the current store.
                    phase = "validate-chat-links"
                    try db.execute(sql: """
                        DELETE FROM standalone_chats AS bubble
                        WHERE revision = ? AND parallelOfChatID IS NOT NULL AND NOT EXISTS (
                            SELECT 1 FROM standalone_chats AS parent
                            WHERE parent.id = bubble.parallelOfChatID AND parent.parallelOfChatID IS NULL
                        )
                        """, arguments: [revision])
                    phase = "record-completion"
                    try db.execute(sql: "INSERT INTO store_meta (key, value) VALUES (?, '1')", arguments: [key])
                    phase = "commit"
                    return true
                }
                if imported {
                    container.postChange()
                    reports.append(Report(event: "persistence.store.swiftdata_migrated", fields: [
                        "source": filename, "storePath": container.storeURL.path
                    ]))
                }
            } catch {
                // SQL error strings can contain values from rows. Only report safe details.
                let failure = error as NSError
                let action = "Check legacy SQLite integrity, schema and file permissions. Recovery retries on restart."
                reports.append(Report(event: "persistence.store.swiftdata_recovery.failed", fields: [
                    "source": filename, "storePath": container.storeURL.path, "phase": phase,
                    "errorDomain": failure.domain, "errorCode": String(failure.code),
                    "reason": (error as? StoreSchemaRepairError)?.localizedDescription ?? "SQLite or filesystem operation failed.",
                    "action": action
                ]))
                // A fallback source must not win conflicts while a preferred source awaits retry.
                break
            }
        }
        return reports
    }

    private static func withSnapshot(of source: URL, _ read: (Database) throws -> Void) throws {
        let files = ["", "-wal", "-shm", "-journal"].map { source.path + $0 }
        for path in files where FileManager.default.fileExists(atPath: path) || POSIX.isSymbolicLink(path) {
            guard !POSIX.isSymbolicLink(path),
                  try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeRegular else {
                throw StoreSchemaRepairError("The legacy store and its sidecars must be regular files.")
            }
        }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temp) }

        let snapshot = try DatabaseQueue(path: temp.appendingPathComponent("snapshot.sqlite").path)
        defer { try? snapshot.close() }
        var configuration = Configuration()
        configuration.readonly = true
        configuration.busyMode = .timeout(5)
        if FileManager.default.fileExists(atPath: source.path + "-shm") {
            // SQLite holds a consistent read snapshot if another connection has the WAL open.
            try DatabaseQueue(path: source.path, configuration: configuration).backup(to: snapshot)
        } else {
            // An offline WAL can exist without shared memory. Let SQLite recreate its WAL
            // index on a private copy so the original directory and SQLite files stay intact.
            let copy = temp.appendingPathComponent(source.lastPathComponent)
            for suffix in ["", "-wal", "-journal"] where FileManager.default.fileExists(atPath: source.path + suffix) {
                try FileManager.default.copyItem(atPath: source.path + suffix, toPath: copy.path + suffix)
            }
            try DatabaseQueue(path: copy.path).backup(to: snapshot)
        }
        try snapshot.read(read)
    }

    private static func columns(in table: String, of db: Database) throws -> Set<String> {
        guard try db.tableExists(table) else { return [] }
        return Set(try db.columns(in: table).map { $0.name.uppercased() })
    }

    private static func copy<Model: PersistentModel>(
        _ model: Model.Type, table: String, columns: Set<String>, from legacy: Database, to db: Database, revision: Int64
    ) throws {
        guard !columns.isEmpty else { return }
        let properties = Model.persistedProperties
        let names = properties.map(\.name.quotedDatabaseIdentifier).joined(separator: ", ")
        let placeholders = Array(repeating: "?", count: properties.count).joined(separator: ", ")
        let destination = Model.tableName.quotedDatabaseIdentifier
        let insert = try db.makeStatement(sql: """
            INSERT INTO \(destination) (revision, \(names))
            SELECT ?, \(placeholders) WHERE NOT EXISTS (
                SELECT 1 FROM deleted_models WHERE entity = ? AND id = ?
            ) ON CONFLICT(id) DO NOTHING
            """)
        let mappings = properties.compactMap { property in
            property.name == "id" ? nil : property.coreDataColumns.first(where: columns.contains).map { (property, $0) }
        }
        let rows = try Row.fetchCursor(legacy, sql: "SELECT * FROM \(table) ORDER BY Z_PK")
        while let row = try rows.next() {
            guard let id = UUID.fromCoreDataColumn(row["ZID"]),
                  String.fromCoreDataColumn(row["ZTITLE"]) != nil,
                  String.fromCoreDataColumn(row["ZSTATUSRAWVALUE"]) != nil,
                  Date.fromCoreDataColumn(row["ZCREATEDAT"]) != nil else {
                throw StoreSchemaRepairError("A SwiftData record has an invalid ID, title, status or creation date.")
            }
            let object = Model(storedID: id)
            for (property, column) in mappings { property.applyCoreData(object, row[column]) }
            try insert.execute(arguments: StatementArguments(
                [revision.databaseValue] + properties.map { $0.read(object) }
                    + [Model.tableName.databaseValue, id.columnValue]
            ))
        }
    }
}
