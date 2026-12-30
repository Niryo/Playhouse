import Foundation
import GRDB

/// A rebuildable index of the persisted message text shared by every provider.
struct ArchiveTranscriptIndex: Sendable {
    let pool: DatabasePool
    let isAvailable: Bool

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE VIRTUAL TABLE IF NOT EXISTS archive_message_fts USING fts5(
                text, content='', contentless_delete=1, detail=none, tokenize='trigram case_sensitive 1'
            );
            CREATE TABLE IF NOT EXISTS archive_indexed_tasks (
                task_id TEXT PRIMARY KEY NOT NULL,
                dirty INTEGER NOT NULL DEFAULT 0,
                build_token TEXT
            );
            CREATE TABLE IF NOT EXISTS archive_message_keys (
                rowid INTEGER PRIMARY KEY,
                task_id TEXT NOT NULL,
                turn_id TEXT NOT NULL,
                message_id TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS archive_message_keys_task ON archive_message_keys(task_id);
            CREATE TRIGGER IF NOT EXISTS archive_message_insert AFTER INSERT ON conversation_messages
            BEGIN
                UPDATE archive_indexed_tasks SET dirty = dirty + 1 WHERE task_id = new.task_id;
            END;
            CREATE TRIGGER IF NOT EXISTS archive_message_delete AFTER DELETE ON conversation_messages
            BEGIN
                UPDATE archive_indexed_tasks SET dirty = dirty + 1 WHERE task_id = old.task_id;
            END;
            CREATE TRIGGER IF NOT EXISTS archive_message_update AFTER UPDATE OF payload ON conversation_messages
            WHEN json_extract(old.payload, '$.text') IS NOT json_extract(new.payload, '$.text')
            BEGIN
                UPDATE archive_indexed_tasks SET dirty = dirty + 1 WHERE task_id = old.task_id;
            END;
            CREATE TRIGGER IF NOT EXISTS archive_message_reparent AFTER UPDATE OF task_id, turn_id, id ON conversation_messages
            WHEN (old.task_id, old.turn_id, old.id) IS NOT (new.task_id, new.turn_id, new.id)
            BEGIN
                UPDATE archive_indexed_tasks SET dirty = dirty + 1 WHERE task_id IN (old.task_id, new.task_id);
            END;
            """)
    }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .precomposedStringWithCanonicalMapping
    }

    func matches(
        _ taskIDs: Set<String>, query: String, checkCancellation: () throws -> Void
    ) throws -> (matches: Set<String>, pending: Set<String>) {
        let needle = Self.folded(query)
        let pattern = isAvailable ? Self.pattern(needle) : nil
        do {
            return try search(taskIDs, needle: needle, pattern: pattern, usesIndex: isAvailable, checkCancellation: checkCancellation)
        } catch let error as DatabaseError where isAvailable {
            // The transcript remains authoritative if the optional index can't be read.
            Task { @MainActor in
                PlayhouseDiagnostics.record("archive.index.query_failed", fields: PlayhouseDiagnostics.errorFields(error))
            }
            return try search(taskIDs, needle: needle, pattern: nil, usesIndex: false, checkCancellation: checkCancellation)
        }
    }

    private func search(
        _ taskIDs: Set<String>,
        needle: String,
        pattern: String?,
        usesIndex: Bool,
        checkCancellation: () throws -> Void
    ) throws -> (matches: Set<String>, pending: Set<String>) {
        try pool.read { db in
            var matches = Set<String>()
            let pending = usesIndex
                ? taskIDs.subtracting(try String.fetchAll(db, sql: "SELECT task_id FROM archive_indexed_tasks WHERE dirty = 0"))
                : []
            if let pattern {
                let candidates = try Row.fetchCursor(db, sql: """
                    SELECT keys.task_id, json_extract(message.payload, '$.text') AS text
                    FROM archive_message_fts
                    CROSS JOIN archive_message_keys keys ON keys.rowid = archive_message_fts.rowid
                    CROSS JOIN archive_indexed_tasks AS ready ON ready.task_id = keys.task_id AND ready.dirty = 0
                    CROSS JOIN conversation_messages message
                        ON (message.task_id, message.turn_id, message.id) = (keys.task_id, keys.turn_id, keys.message_id)
                    WHERE archive_message_fts MATCH ?
                    """, arguments: [pattern])
                while let row = try candidates.next() {
                    try checkCancellation()
                    let id: String = row["task_id"]
                    guard taskIDs.contains(id), !matches.contains(id), let text: String = row["text"] else { continue }
                    if Self.folded(text).contains(needle) { matches.insert(id) }
                }
            }
            // The same database snapshot supplies both phases. A concurrent write
            // can never leave a task absent from both the candidates and the scan.
            for id in pattern == nil ? taskIDs : pending {
                try checkCancellation()
                let texts = try Optional<String>.fetchCursor(db, sql: """
                    SELECT json_extract(payload, '$.text') FROM conversation_messages WHERE task_id = ?
                    """, arguments: [id])
                while let text = try texts.next() {
                    try checkCancellation()
                    if let text, Self.folded(text).contains(needle) {
                        matches.insert(id)
                        break
                    }
                }
            }
            return (matches, pending)
        }
    }

    private static func pattern(_ needle: String) -> String? {
        let scalars = needle.unicodeScalars
        guard !scalars.contains("\0") else { return nil }
        var grams = Set<String>()
        var terms: [String] = []
        var start = scalars.startIndex
        while let end = scalars.index(start, offsetBy: 3, limitedBy: scalars.endIndex), terms.count < 32 {
            let gram = String(scalars[start..<end])
            if grams.insert(gram).inserted {
                terms.append("\"\(gram.replacingOccurrences(of: "\"", with: "\"\""))\"")
            }
            scalars.formIndex(after: &start)
        }
        return terms.isEmpty ? nil : terms.joined(separator: " AND ")
    }

    func pendingTasks(eligible: Set<String>) throws -> (build: Set<String>, remove: Set<String>) {
        try pool.read { db in
            let rows = try Row.fetchCursor(db, sql: "SELECT task_id, dirty FROM archive_indexed_tasks")
            var build = eligible
            var remove = Set<String>()
            while let row = try rows.next() {
                let id: String = row["task_id"]
                let dirty: Bool = row["dirty"]
                if !eligible.contains(id) {
                    remove.insert(id)
                } else if !dirty {
                    build.remove(id)
                }
            }
            return (build, remove)
        }
    }

    static func removeEntries(in db: Database, taskID: String) throws {
        try db.execute(sql: """
            DELETE FROM archive_message_fts WHERE rowid IN (
                SELECT rowid FROM archive_message_keys WHERE task_id = ?
            )
            """, arguments: [taskID])
        try db.execute(sql: "DELETE FROM archive_message_keys WHERE task_id = ?", arguments: [taskID])
        try db.execute(sql: "DELETE FROM archive_indexed_tasks WHERE task_id = ?", arguments: [taskID])
    }

    func refresh(taskID: String, isEligible: () throws -> Bool) throws {
        let token = UUID().uuidString
        let revision = try pool.write { db -> Int? in
            guard try isEligible() else {
                try Self.removeEntries(in: db, taskID: taskID)
                return nil
            }
            let dirty = try Int.fetchOne(db, sql: "SELECT dirty FROM archive_indexed_tasks WHERE task_id = ?", arguments: [taskID])
            if dirty == 0 { return nil }
            try db.execute(sql: """
                INSERT INTO archive_indexed_tasks(task_id, dirty, build_token) VALUES (?, 1, ?)
                ON CONFLICT(task_id) DO UPDATE SET build_token = excluded.build_token
                """, arguments: [taskID, token])
            return dirty ?? 1
        }
        guard let revision else { return }

        // A new refresh can take over an interrupted build. Until the last batch
        // commits with the original revision, searches scan the live messages.
        func ownsBuild(in db: Database) throws -> Bool {
            try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM archive_indexed_tasks
                    WHERE task_id = ? AND build_token = ? AND dirty = ?)
                """, arguments: [taskID, token, revision]) == true
        }
        while true {
            let removed = try pool.write { db -> Int? in
                guard try ownsBuild(in: db) else { return nil }
                let rowIDs = try Int64.fetchAll(db, sql: """
                    SELECT rowid FROM archive_message_keys WHERE task_id = ? LIMIT 32
                    """, arguments: [taskID])
                for id in rowIDs {
                    try db.execute(sql: "DELETE FROM archive_message_fts WHERE rowid = ?", arguments: [id])
                    try db.execute(sql: "DELETE FROM archive_message_keys WHERE rowid = ?", arguments: [id])
                }
                return rowIDs.count
            }
            guard let removed else { return }
            if removed == 0 { break }
        }

        // Read and fold text outside the writer. Each batch commits independently,
        // so a large transcript shares the writer with ongoing conversations.
        var cursor: (turn: String, message: String)?
        while true {
            let start = cursor
            let batch = try pool.read { db in
                let after = start == nil ? "" : "AND (turn_id, id) > (?, ?)"
                let args: [String] = [taskID] + (start.map { [$0.turn, $0.message] } ?? [])
                return try Row.fetchAll(db, sql: """
                    SELECT turn_id, id, json_extract(payload, '$.text') AS text
                    FROM conversation_messages WHERE task_id = ? \(after)
                    ORDER BY turn_id, id LIMIT 32
                    """, arguments: StatementArguments(args)).map { row in
                        let turn: String = row["turn_id"]
                        let message: String = row["id"]
                        let text: String = row["text"] ?? ""
                        // NUL terminates FTS tokenization on some SQLite versions.
                        let folded = Self.folded(text).replacingOccurrences(of: "\0", with: "\u{FFFD}")
                        return (turn, message, folded)
                    }
            }
            let committed = try pool.write { db -> Bool in
                guard try ownsBuild(in: db) else { return false }
                for (turn, message, text) in batch {
                    try db.execute(sql: """
                        INSERT INTO archive_message_keys(task_id, turn_id, message_id) VALUES (?, ?, ?)
                        """, arguments: [taskID, turn, message])
                    let rowID = db.lastInsertedRowID
                    try db.execute(sql: "INSERT INTO archive_message_fts(rowid, text) VALUES (?, ?)", arguments: [rowID, text])
                }
                if batch.isEmpty {
                    try db.execute(sql: """
                        UPDATE archive_indexed_tasks SET dirty = 0, build_token = NULL WHERE task_id = ?
                        """, arguments: [taskID])
                }
                return true
            }
            guard committed, let last = batch.last else { return }
            cursor = (last.0, last.1)
        }
    }
}
