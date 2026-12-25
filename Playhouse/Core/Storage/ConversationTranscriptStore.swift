import Foundation
import GRDB

/// Playhouse's own record of a task's conversation: the transcript it shows.
///
/// Every turn of every provider is stored here in full, as it streamed (messages,
/// activities, usage and the latest diff), so a conversation and any page of it
/// reopen from this store alone. Neither Codex's app-server thread nor Claude
/// Code's session files are read back to show a conversation; the provider's
/// thread or session ID only resumes the agent's own context.
package struct ConversationTranscript: Codable, Equatable, Sendable {
    package struct Segment: Codable, Equatable, Identifiable {
        package let id: String
        package let provider: ConversationProvider
        package let startedAt: Date
        /// Codex's own IDs for the turns that ran in this segment: resume metadata
        /// for the app-server thread, never a source of the transcript.
        package var codexTurnIDs: [String] = []
        /// Selected models keyed by the Codex turn IDs above. Older transcripts
        /// omit this map and render provider-only labels for those turns.
        package var codexTurnModelIDs: [String: String] = [:]
        /// Whether the first prompt of this segment already carried the visible
        /// turns this provider had not seen.
        package var handoffDelivered = false

        private enum CodingKeys: String, CodingKey { case id, provider, startedAt, codexTurnIDs, codexTurnModelIDs, handoffDelivered }

        package init(id: String, provider: ConversationProvider, startedAt: Date, codexTurnIDs: [String] = [], codexTurnModelIDs: [String: String] = [:], handoffDelivered: Bool = false) {
            self.id = id
            self.provider = provider
            self.startedAt = startedAt
            self.codexTurnIDs = codexTurnIDs
            self.codexTurnModelIDs = codexTurnModelIDs
            self.handoffDelivered = handoffDelivered
        }

        package init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            provider = try container.decode(ConversationProvider.self, forKey: .provider)
            startedAt = try container.decode(Date.self, forKey: .startedAt)
            codexTurnIDs = try container.decodeIfPresent([String].self, forKey: .codexTurnIDs) ?? []
            codexTurnModelIDs = try container.decodeIfPresent([String: String].self, forKey: .codexTurnModelIDs) ?? [:]
            handoffDelivered = try container.decodeIfPresent(Bool.self, forKey: .handoffDelivered) ?? false
        }

        package func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(provider, forKey: .provider)
            try container.encode(startedAt, forKey: .startedAt)
            try container.encode(codexTurnIDs, forKey: .codexTurnIDs)
            try container.encode(codexTurnModelIDs, forKey: .codexTurnModelIDs)
            try container.encode(handoffDelivered, forKey: .handoffDelivered)
        }
    }

    package struct Turn: Codable, Equatable, Identifiable {
        package let id: String
        package let segmentID: String
        package var messages: [ConversationMessage] = []
        package var activities: [ConversationActivity] = []
        /// Each stored message's and activity's place in the conversation, keyed by its ID, as
        /// the store read it. Every row takes its place when it is first written and keeps it,
        /// so the conversation's order is stored rather than worked out from its other rows.
        /// Empty for turns not read from the store, and for rows of a conversation stored
        /// before rows had a place, until it is numbered (`assignStoredOrder`).
        package var messageOrders: [String: Int] = [:]
        package var activityOrders: [String: Int] = [:]
        /// Where each loaded activity sits in its turn, keyed by its ID, for a turn loaded
        /// without all of its activities. Nil when `activities` is the turn's whole list, whose
        /// indices are the positions. A save of such a turn leaves the activities it didn't load
        /// as they are.
        package var partialActivityPositions: [String: Int]?
        /// How many of the turn's earlier activities a read of its newest ones left out.
        package var omittedActivityCount = 0

        private enum CodingKeys: String, CodingKey { case id, segmentID, messages, activities }

        package init(id: String, segmentID: String, messages: [ConversationMessage] = [], activities: [ConversationActivity] = []) {
            self.id = id
            self.segmentID = segmentID
            self.messages = messages
            self.activities = activities
        }
    }

    /// What one turn cost, and what ran in it.
    ///
    /// Kept at transcript level rather than inside `Turn` so usage reported for
    /// a turn with no recorded messages, such as a compaction, still appears in
    /// the breakdown.
    package struct TurnTokenUsage: Codable, Equatable, Identifiable {
        package let id: String
        package let provider: ConversationProvider
        package let recordedAt: Date
        package var usage: ConversationTokenUsage
        package var toolLabels: [String] = []
        /// The provider session the turn ran in. A chat turn that opens a new page is filed on
        /// that page but ran in the previous page's session. Absent in rows recorded before it was kept.
        package var sessionID: String?

        package init(id: String, provider: ConversationProvider, recordedAt: Date, usage: ConversationTokenUsage, toolLabels: [String] = [], sessionID: String? = nil) {
            self.id = id
            self.provider = provider
            self.recordedAt = recordedAt
            self.usage = usage
            self.toolLabels = toolLabels
            self.sessionID = sessionID
        }
    }

    /// One model call of the main agent: its usage, and the provider IDs of the messages and
    /// tool calls it produced, in order. Kept in a table of its own, read only for the turns a
    /// history page shows, so a long task's calls never weigh on its other reads.
    package struct CallTokenUsage: Codable, Equatable, Identifiable {
        package let id: String
        package let turnID: String
        package var usage: ConversationTokenUsage
        package var itemIDs: [String]

        package init(id: String, turnID: String, usage: ConversationTokenUsage, itemIDs: [String]) {
            self.id = id
            self.turnID = turnID
            self.usage = usage
            self.itemIDs = itemIDs
        }
    }

    /// A turn's calls, oldest first, and the items stored under another item's ID: a provider
    /// item ID and the ID its item is stored under (a final answer's `<turn>-final-<n>`, or the
    /// answer a later text joined).
    package struct TurnCallUsage: Equatable {
        package var calls: [CallTokenUsage] = []
        package var itemAliases: [String: String] = [:]

        package init(calls: [CallTokenUsage] = [], itemAliases: [String: String] = [:]) {
            self.calls = calls
            self.itemAliases = itemAliases
        }
    }

    package var version = 1
    package var segments: [Segment] = []
    package var turns: [Turn] = []
    /// Per-turn token costs, oldest first. Absent in transcripts written before
    /// token tracking existed.
    package var tokenUsage: [TurnTokenUsage]?
    /// A provider question that is waiting for user input. The native request
    /// ID is useful only while its provider process is alive; this durable copy
    /// lets the UI restore the question and continue the saved session later.
    package var pendingUserInputRequest: ConversationUserInputRequest?
    /// The pending request whose answer a recovery turn is applying. Only the
    /// send holding the task's turn reservation sets it, and history hides the
    /// request only while that reservation is held, so a crash mid-recovery
    /// shows the question again.
    package var applyingUserInputRequestID: String?
    package struct UserInputRepair: Codable, Equatable {
        package let sourceTaskID: UUID
        package let request: ConversationUserInputRequest

        package init(sourceTaskID: UUID, request: ConversationUserInputRequest) {
            self.sourceTaskID = sourceTaskID
            self.request = request
        }
    }
    /// Retained after answering, so retrying an interrupted two-file repair
    /// cannot resurrect the source's old question.
    package var userInputRepairs: [UserInputRepair]?
    /// The latest turn's working-tree diff, as its provider last reported it.
    package var latestDiff: ConversationTurnDiff?
    /// Every compaction of the Claude session's context, oldest first: what
    /// fired it and how far it shrank the context.
    package var contextCompactions: [ContextCompactionEvent]?
    /// Resumed Claude turns whose first call missed the prompt cache, oldest first.
    package var promptCacheMisses: [PromptCacheMissEvent]?
    /// Turns sent in Plan mode, oldest first: each one's final answer is a plan. Absent
    /// in transcripts written before turns recorded their mode.
    package var planTurnIDs: [String]?
    /// Turns an optimized follow-up started in a fresh, seeded provider session.
    package var freshSessionTurnIDs: [String]?
    /// The next prompt suggested after the latest turn (`PromptSuggestions`), cleared when a
    /// turn starts or the user dismisses it.
    package var promptSuggestion: PromptSuggestion?
    /// A dismissal also applies after the daemon restarts, until the next turn.
    package var promptSuggestionDismissed: Bool?

    package var isEmpty: Bool { segments.isEmpty && turns.isEmpty }

    package func turns(in segment: Segment) -> [Turn] {
        turns.filter { $0.segmentID == segment.id }
    }

    package func segmentIndex(of segmentID: String) -> Int? {
        segments.firstIndex { $0.id == segmentID }
    }

    package init(version: Int = 1, segments: [Segment] = [], turns: [Turn] = [], tokenUsage: [TurnTokenUsage]? = nil, pendingUserInputRequest: ConversationUserInputRequest? = nil, applyingUserInputRequestID: String? = nil, userInputRepairs: [UserInputRepair]? = nil, latestDiff: ConversationTurnDiff? = nil, contextCompactions: [ContextCompactionEvent]? = nil, promptCacheMisses: [PromptCacheMissEvent]? = nil, planTurnIDs: [String]? = nil, freshSessionTurnIDs: [String]? = nil) {
        self.version = version
        self.segments = segments
        self.turns = turns
        self.tokenUsage = tokenUsage
        self.pendingUserInputRequest = pendingUserInputRequest
        self.applyingUserInputRequestID = applyingUserInputRequestID
        self.userInputRepairs = userInputRepairs
        self.latestDiff = latestDiff
        self.contextCompactions = contextCompactions
        self.promptCacheMisses = promptCacheMisses
        self.planTurnIDs = planTurnIDs
        self.freshSessionTurnIDs = freshSessionTurnIDs
    }
}

/// Per-task conversation records, kept in one SQLite database beside the task
/// store. The app and the bridge daemon open it concurrently: WAL lets readers
/// proceed during a write, and SQLite serializes writers across processes.
///
/// A task's provider timeline and recovery bookkeeping form one small state
/// row. Turns, messages, activities, and token usage are rows of their own, so
/// recording one streamed message writes that message's row instead of the
/// whole transcript. Image data URLs live in their own column and load only
/// for the messages a caller actually returns.
package final class ConversationTranscriptStore {
    /// Which turns a read or mutation loads alongside the task's state. A
    /// mutation sees, and may change or remove, only these turns; turns it did
    /// not load are left as they are.
    package struct TurnSelection {
        /// Which of the selected turns' activities load. A turn can hold tens of thousands of
        /// calls, each with its whole command, so a caller that doesn't need all of them says so.
        package enum Activities {
            case all
            case none
            /// The activities one update can touch: the one with this ID, those of its
            /// background task, and, for a compaction, the turns' other compactions.
            case touched(id: String, backgroundTaskID: String?, compactions: Bool)
            /// The newest activities, up to `byteLimit` of stored text, and whatever their number
            /// the ones drawn apart from the tool calls: agents, background tasks, compactions.
            case newest(byteLimit: Int)
            case summarized(byteLimit: Int)
        }

        package var includesAllTurns = false
        package var includesLatestTurn = false
        package var turnIDs: Set<String> = []
        /// Loads the turns holding activities with this background-task ID, and
        /// the turns holding those activities' background agent reports.
        package var backgroundTaskID: String?
        /// Loads the turns holding messages with these IDs.
        package var messageIDs: Set<String> = []
        package var activities: Activities = .all

        /// The same turns, loading only these of their activities.
        package func with(activities: Activities) -> TurnSelection {
            var selection = self
            selection.activities = activities
            return selection
        }

        package static let none = TurnSelection()
        package static let all = TurnSelection(includesAllTurns: true)
        package static let latest = TurnSelection(includesLatestTurn: true)

        /// The named turn when it exists, and the latest turn as its fallback.
        package static func turn(_ id: String?) -> TurnSelection {
            TurnSelection(includesLatestTurn: true, turnIDs: id.map { [$0] } ?? [])
        }

        package init(includesAllTurns: Bool = false, includesLatestTurn: Bool = false, turnIDs: Set<String> = [], backgroundTaskID: String? = nil, messageIDs: Set<String> = []) {
            self.includesAllTurns = includesAllTurns
            self.includesLatestTurn = includesLatestTurn
            self.turnIDs = turnIDs
            self.backgroundTaskID = backgroundTaskID
            self.messageIDs = messageIDs
        }
    }

    /// Message ID prefix of the assistant report a completed background agent
    /// leaves in the conversation, followed by the launching activity's ID.
    package static let backgroundAgentReportMessagePrefix = "claude-background-agent-result-"
    package static let fileName = "Conversations-v1.sqlite"

    package let databaseURL: URL
    private let pool: DatabasePool
    let archiveIndex: ArchiveTranscriptIndex

    private static let storesLock = NSLock()
    private static var stores: [String: ConversationTranscriptStore] = [:]

    /// One open store per database file for the life of the process; opening a
    /// pool per call would reopen connections and rerun the schema check.
    package static func open(directory: URL) throws -> ConversationTranscriptStore {
        let url = directory.appendingPathComponent(fileName)
        let key = url.standardizedFileURL.path
        storesLock.lock()
        defer { storesLock.unlock() }
        if let store = stores[key], FileManager.default.fileExists(atPath: key) { return store }
        // Stores whose file is gone (a removed data directory) release their connections.
        stores = stores.filter { FileManager.default.fileExists(atPath: $0.key) }
        let store = try ConversationTranscriptStore(databaseURL: url)
        stores[key] = store
        return store
    }

    private init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        try FileManager.default.createDirectory(at: databaseURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        // Another process may hold the write lock for a whole turn's bookkeeping.
        configuration.busyMode = .timeout(30)
        pool = try DatabasePool(path: databaseURL.path, configuration: configuration)
        _ = chmod(databaseURL.path, 0o600)
        let indexAvailable = try pool.write { db in
            try db.execute(sql: Self.schema)
            // Stores created before rows had a place gain the columns; their rows stay unnumbered
            // until each conversation is numbered on its first history read.
            for table in ["conversation_messages", "conversation_activities"] where !(try db.columns(in: table).contains { $0.name == "seq" }) {
                try db.execute(sql: "ALTER TABLE \(table) ADD COLUMN seq INTEGER")
            }
            if !(try db.columns(in: "conversation_activities").contains { $0.name == "is_compaction" }) {
                try db.execute(sql: "ALTER TABLE conversation_activities ADD COLUMN is_compaction INTEGER NOT NULL DEFAULT 0")
            }
            try db.execute(sql: Self.orderIndexes)
            do {
                try db.inSavepoint {
                    try ArchiveTranscriptIndex.install(in: db)
                    return .commit
                }
                return true
            } catch {
                Task { @MainActor in
                    PlayhouseDiagnostics.record("archive.index.unavailable", fields: PlayhouseDiagnostics.errorFields(error))
                }
                return false
            }
        }
        archiveIndex = ArchiveTranscriptIndex(pool: pool, isAvailable: indexAvailable)
    }

    /// Rows are read in conversation order by `seq`; the partial indexes find a conversation
    /// still to be numbered, and its compactions, without scanning its other rows.
    private static let orderIndexes = """
    CREATE INDEX IF NOT EXISTS conversation_messages_order ON conversation_messages(task_id, seq);
    CREATE INDEX IF NOT EXISTS conversation_activities_order ON conversation_activities(task_id, seq);
    CREATE INDEX IF NOT EXISTS conversation_messages_unordered ON conversation_messages(task_id) WHERE seq IS NULL;
    CREATE INDEX IF NOT EXISTS conversation_activities_unordered ON conversation_activities(task_id) WHERE seq IS NULL;
    CREATE INDEX IF NOT EXISTS conversation_activities_compactions ON conversation_activities(task_id, seq) WHERE is_compaction = 1;
    CREATE INDEX IF NOT EXISTS conversation_activities_active_compactions
        ON conversation_activities(task_id, turn_id) WHERE \(isActiveCompaction);
    CREATE INDEX IF NOT EXISTS conversation_activities_turn ON conversation_activities(task_id, turn_id, position, seq, id);
    CREATE INDEX IF NOT EXISTS conversation_activities_agents ON conversation_activities(task_id, turn_id, position) WHERE \(isAgent);
    CREATE INDEX IF NOT EXISTS conversation_activities_calls
        ON conversation_activities(task_id, \(anchor), seq, turn_id, id) WHERE \(isPlacedCall);
    """

    /// SQL for an activity's `isSubagent`, for the message it follows, and for a tool call the
    /// timeline draws (`isTimelineToolCall` with its message). Queries repeat these terms exactly
    /// as the indexes above have them and name the index, so SQLite finds the rows without
    /// reading any payload to test them.
    private static let isActiveCompaction = "is_compaction = 1 AND lower(json_extract(payload, '$.status')) IN ('inprogress', 'running')"
    private static let isAgent = "json_extract(payload, '$.childThreadID') IS NOT NULL"
    private static let anchor = "json_extract(payload, '$.afterMessageID')"
    private static let isToolCall = "is_compaction = 0 AND NOT (\(isAgent))"
    private static let isPlacedCall = "is_compaction = 0 AND json_extract(payload, '$.childThreadID') IS NULL AND \(anchor) IS NOT NULL"

    private static let schema = """
    CREATE TABLE IF NOT EXISTS conversation_state (
        task_id TEXT PRIMARY KEY NOT NULL,
        payload TEXT NOT NULL
    );
    CREATE TABLE IF NOT EXISTS conversation_token_usage (
        task_id TEXT NOT NULL,
        id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (task_id, id)
    );
    CREATE TABLE IF NOT EXISTS conversation_call_usage (
        task_id TEXT NOT NULL,
        id TEXT NOT NULL,
        turn_id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        PRIMARY KEY (task_id, id)
    );
    CREATE INDEX IF NOT EXISTS conversation_call_usage_turn ON conversation_call_usage (task_id, turn_id);
    CREATE TABLE IF NOT EXISTS conversation_item_aliases (
        task_id TEXT NOT NULL,
        item_id TEXT NOT NULL,
        turn_id TEXT NOT NULL,
        target TEXT NOT NULL,
        PRIMARY KEY (task_id, item_id)
    );
    CREATE INDEX IF NOT EXISTS conversation_item_aliases_turn ON conversation_item_aliases (task_id, turn_id);
    CREATE TABLE IF NOT EXISTS conversation_turns (
        task_id TEXT NOT NULL,
        id TEXT NOT NULL,
        segment_id TEXT NOT NULL,
        seq INTEGER NOT NULL,
        PRIMARY KEY (task_id, id)
    );
    CREATE UNIQUE INDEX IF NOT EXISTS conversation_turns_order ON conversation_turns(task_id, seq);
    CREATE TABLE IF NOT EXISTS conversation_messages (
        task_id TEXT NOT NULL,
        turn_id TEXT NOT NULL,
        id TEXT NOT NULL,
        position INTEGER NOT NULL,
        payload TEXT NOT NULL,
        image_data_urls TEXT,
        PRIMARY KEY (task_id, turn_id, id)
    );
    CREATE INDEX IF NOT EXISTS conversation_messages_by_id ON conversation_messages(task_id, id);
    CREATE INDEX IF NOT EXISTS conversation_messages_opening ON conversation_messages(task_id, turn_id) WHERE position = 0;
    CREATE TABLE IF NOT EXISTS conversation_activities (
        task_id TEXT NOT NULL,
        turn_id TEXT NOT NULL,
        id TEXT NOT NULL,
        position INTEGER NOT NULL,
        background_task_id TEXT,
        payload TEXT NOT NULL,
        PRIMARY KEY (task_id, turn_id, id)
    );
    CREATE INDEX IF NOT EXISTS conversation_activities_by_background_task
        ON conversation_activities(task_id, background_task_id) WHERE background_task_id IS NOT NULL;
    """

    /// Walk past private outcome turns only. A real follow-up must hide any older answer.
    package func latestReplyAnswer(_ taskID: UUID, segmentID: String) throws -> (String, String)? {
        try pool.read { db in
            let turns = try Row.fetchCursor(db, sql: """
                SELECT id, segment_id FROM conversation_turns WHERE task_id = ? ORDER BY seq DESC
                """, arguments: [taskID.uuidString])
            while let turn = try turns.next() {
                let id: String = turn["id"]
                let owner: String = turn["segment_id"]
                guard owner == segmentID else { return nil }
                let rows = try Row.fetchAll(db, sql: """
                    SELECT payload FROM conversation_messages WHERE task_id = ? AND turn_id = ? ORDER BY position
                    """, arguments: [taskID.uuidString, id])
                let messages = try rows.map { try Self.decode(ConversationMessage.self, $0["payload"]) }
                let users = messages.filter { $0.role == .user }
                if users.contains(where: { PrivateOutcomeNudgeMarker.matches($0.text) }) {
                    guard users.allSatisfy({ PrivateOutcomeNudgeMarker.matches($0.text) }) else { return nil }
                    continue
                }
                guard let message = messages.last, message.role == .assistant, !message.text.isEmpty else { return nil }
                return (id, message.text)
            }
            return nil
        }
    }

    /// The task's suggested next prompt alone, without decoding the rest of its state.
    package func promptSuggestion(_ taskID: UUID) throws -> PromptSuggestion? {
        let payload = try pool.read { db in
            try String.fetchOne(db, sql: "SELECT json_extract(payload, '$.promptSuggestion') FROM conversation_state WHERE task_id = ?",
                                arguments: [taskID.uuidString])
        }
        return try payload.map { try Self.decode(PromptSuggestion.self, $0) }
    }

    /// The task's state, token usage, and segments, without any turns.
    package func readState(_ taskID: UUID) throws -> ConversationTranscript {
        try read(taskID, turns: .none, includeImages: false)
    }

    package func read(_ taskID: UUID, turns selection: TurnSelection, includeImages: Bool) throws -> ConversationTranscript {
        if case .summarized = selection.activities { try ensureToolCallSummaryIndexes() }
        return try pool.read { db in
            try Self.load(db, taskID: taskID, selection: selection, includeImages: includeImages)
        }
    }

    /// Applies `mutation` to the selected turns in one transaction and writes
    /// only the rows it changed. Image data is not loaded for mutation: a
    /// message saved without images keeps any images its row already stores.
    ///
    /// A task removed in this process takes no more writes: the turn its deletion stopped may
    /// still be winding down, and its last events must not bring the transcript back.
    @discardableResult
    package func mutate<T>(_ taskID: UUID, turns selection: TurnSelection, _ mutation: (inout ConversationTranscript) throws -> T) throws -> T {
        try pool.write { db in
            var transcript = try Self.load(db, taskID: taskID, selection: selection, includeImages: false)
            let original = transcript
            let result = try mutation(&transcript)
            if !Self.isRemoved(taskID) {
                try Self.save(db, taskID: taskID, from: original, to: transcript)
            }
            return result
        }
    }

    /// Records one update of a main-agent call: its latest usage, and the items it produced
    /// so far added to those it already named. One row per call, so the write stays the same
    /// size however many calls the task has made.
    package func recordCall(_ taskID: UUID, turnID: String, callID: String, usage: ConversationTokenUsage, itemIDs: [String]) throws {
        try pool.write { db in
            let key = taskID.uuidString
            guard !Self.isRemoved(taskID) else { return }
            var call = ConversationTranscript.CallTokenUsage(id: callID, turnID: turnID, usage: usage, itemIDs: [])
            if let payload = try String.fetchOne(db, sql: "SELECT payload FROM conversation_call_usage WHERE task_id = ? AND id = ?", arguments: [key, callID]) {
                call.itemIDs = try Self.decode(ConversationTranscript.CallTokenUsage.self, payload).itemIDs
                for item in itemIDs where !call.itemIDs.contains(item) { call.itemIDs.append(item) }
                try db.execute(
                    sql: "UPDATE conversation_call_usage SET payload = ? WHERE task_id = ? AND id = ?",
                    arguments: [try Self.json(call), key, callID]
                )
                return
            }
            for item in itemIDs where !call.itemIDs.contains(item) { call.itemIDs.append(item) }
            let position = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM conversation_call_usage WHERE task_id = ?", arguments: [key]) ?? 0
            try db.execute(
                sql: "INSERT INTO conversation_call_usage (task_id, id, turn_id, position, payload) VALUES (?, ?, ?, ?, ?)",
                arguments: [key, callID, turnID, position, try Self.json(call)]
            )
        }
    }

    /// The IDs of the items the conversation shows in each of the given turns (assistant
    /// messages, and tool calls the timeline draws), whichever history page holds them.
    package func shownItemIDs(_ taskID: UUID, turnIDs: Set<String>) throws -> [String: Set<String>] {
        guard !turnIDs.isEmpty else { return [:] }
        let ids = Array(turnIDs)
        return try pool.read { db in
            var result: [String: Set<String>] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                let arguments = StatementArguments([taskID.uuidString] + chunk)
                for row in try Row.fetchAll(
                    db,
                    sql: """
                    SELECT turn_id, id FROM conversation_messages
                    WHERE task_id = ? AND turn_id IN (\(Self.placeholders(chunk.count)))
                    AND json_extract(payload, '$.role') = 'assistant' AND COALESCE(json_extract(payload, '$.phase'), '') != 'subagent_report'
                    """,
                    arguments: arguments
                ) {
                    result[row["turn_id"], default: []].insert(row["id"])
                }
                // The rule `placedCalls` draws by: a call recorded without its place (a report
                // command from before every call was shown) is not on screen.
                for row in try Row.fetchAll(
                    db,
                    sql: """
                    SELECT turn_id, id FROM conversation_activities INDEXED BY conversation_activities_calls
                    WHERE task_id = ? AND turn_id IN (\(Self.placeholders(chunk.count))) AND \(Self.isPlacedCall)
                    """,
                    arguments: arguments
                ) {
                    result[row["turn_id"], default: []].insert(row["id"])
                }
            }
            return result
        }
    }

    /// The tool calls the timeline draws after these messages, in their order: the newest, up to
    /// `byteLimit` of stored text. Only these turns' calls count, as a private reminder's are never
    /// shown: a call's turn need not be its message's, since an agent's report can move to a later
    /// turn. Also returns how many calls followed each message that has more than were returned.
    package func placedCalls(
        _ taskID: UUID, after messageIDs: [String], in turnIDs: Set<String>, byteLimit: Int, summarizes: Bool = false
    ) throws -> (calls: [ConversationActivity], totals: [String: Int]) {
        if summarizes { try ensureToolCallSummaryIndexes() }
        let index = summarizes ? "conversation_placed_tool_summaries" : "conversation_activities_calls"
        let source = "conversation_activities INDEXED BY \(index) WHERE task_id = ? AND \(Self.isPlacedCall) AND \(Self.anchor) = ?"
        return try pool.read { db in
            if summarizes {
                let headers = try db.cachedStatement(sql: """
                    SELECT \(Self.toolCallHeaderColumns) FROM \(source) ORDER BY seq
                    """)
                var seen = Set<String>()
                var calls: [ConversationActivity] = []
                var budget = ByteBudget(byteLimit)
                for messageID in messageIDs where seen.insert(messageID).inserted {
                    calls += try Self.summarizedCalls(
                        db, headers: headers, arguments: [taskID.uuidString, messageID], visibleTurns: turnIDs,
                        taskKey: taskID.uuidString, usesTimelineOrder: true, budget: &budget
                    )
                }
                return (calls, [:])
            }
            let newest = try db.cachedStatement(sql: "SELECT \(Self.activityColumns) FROM \(source) ORDER BY seq DESC")
            let counts = try db.cachedStatement(sql: "SELECT turn_id, COUNT(*) AS calls FROM \(source) GROUP BY turn_id")
            var newestFirst: [ConversationActivity] = []
            var totals: [String: Int] = [:]
            var budget = ByteBudget(byteLimit)
            var seen = Set<String>()
            for messageID in messageIDs.reversed() where seen.insert(messageID).inserted {
                let arguments: StatementArguments = [taskID.uuidString, messageID]
                let rows = try Self.newestRows(newest, arguments, turnIDs: turnIDs, within: &budget)
                newestFirst += try rows.map { try Self.decode(ConversationActivity.self, $0["payload"]) }
                // Only a read that ran out of room can have left calls out.
                guard budget.isSpent else { continue }
                let total = try Row.fetchAll(counts, arguments: arguments).reduce(0) { total, row in
                    turnIDs.contains(row["turn_id"]) ? total + (row["calls"] as Int) : total
                }
                if total > rows.count { totals[messageID] = total }
            }
            return (newestFirst.reversed(), totals)
        }
    }

    // This covering index projection keeps JSON payload pages out of collapsed reads.
    // Candidate page recalls are checked against the same parser the UI uses.
    private static let commandText = "COALESCE(json_extract(payload, '$.input'), json_extract(payload, '$.title'))"
    private static let recallCandidate = """
        instr(\(commandText), '\(TaskProgressReportInstructions.executableName)') > 0
        AND instr(\(commandText), 'chat page read') > 0
        """
    private static let toolCallHeaderColumns =
        "turn_id, id, seq, \(anchor) AS anchor, (\(recallCandidate)) AS possible_recall"

    private func ensureToolCallSummaryIndexes() throws {
        // This is entered only by background history reads. Older databases build
        // the projection once; SQLite maintains it as activities are recorded.
        let exists = try pool.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sqlite_master WHERE type = 'index'
                AND name IN ('conversation_placed_tool_summaries', 'conversation_turn_tool_summaries')
                """) == 2
        }
        guard !exists else { return }
        try pool.write { db in
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS conversation_placed_tool_summaries
                ON conversation_activities(task_id, \(Self.anchor), seq, turn_id, id, (\(Self.recallCandidate)))
                WHERE \(Self.isPlacedCall);
                CREATE INDEX IF NOT EXISTS conversation_turn_tool_summaries
                ON conversation_activities(task_id, turn_id, position, seq, id, \(Self.anchor), (\(Self.recallCandidate)))
                WHERE \(Self.isToolCall);
                """)
        }
    }

    private static func summarizedCalls(
        _ db: Database, headers: Statement, arguments: StatementArguments, visibleTurns: Set<String>,
        taskKey: String, usesTimelineOrder: Bool, budget: inout ByteBudget
    ) throws -> [ConversationActivity] {
        let payload = try db.cachedStatement(sql: """
            SELECT payload FROM conversation_activities WHERE task_id = ? AND turn_id = ? AND id = ?
            """)
        func storedPayload(_ row: Row) throws -> String {
            guard let stored = try String.fetchOne(payload, arguments: [taskKey, row["turn_id"], row["id"]]) else {
                throw BridgeCommandError(code: "not_found", message: "This tool call is no longer in the conversation.")
            }
            return stored
        }
        var calls: [ConversationActivity] = []
        var first: Row?
        var lastID = ""
        var count = 0
        func flush() throws {
            guard let first else { return }
            if count == 1, !budget.isSpent {
                let stored = try storedPayload(first)
                if budget.take(stored.utf8.count) {
                    calls.append(try decode(ConversationActivity.self, stored))
                    return
                }
            }
            var summary = ConversationActivity(
                id: first["id"], title: "", detail: "", status: "completed", turnID: first["turn_id"],
                timelineOrder: first["seq"], afterMessageID: first["anchor"]
            )
            summary.deferredToolCalls = ConversationToolCallGroup(
                count: count, lastID: lastID, usesTimelineOrder: usesTimelineOrder
            )
            calls.append(summary)
        }
        let cursor = try Row.fetchCursor(headers, arguments: arguments)
        while let row = try cursor.next() {
            guard visibleTurns.contains(row["turn_id"]) else { continue }
            if row["possible_recall"] == true {
                let activity = try decode(ConversationActivity.self, storedPayload(row))
                if activity.recalledChatPageID != nil {
                    try flush()
                    first = nil
                    count = 0
                    calls.append(activity)
                    continue
                }
            }
            if let start = first, (start["turn_id"] as String) == (row["turn_id"] as String),
               (start["anchor"] as String?) == (row["anchor"] as String?) {
                count += 1
            } else {
                try flush()
                first = row.copy()
                count = 1
            }
            lastID = row["id"]
        }
        try flush()
        return calls
    }

    package func toolCallPage(
        _ taskID: UUID, turnID: String, firstID: String, lastID: String, usesTimelineOrder: Bool,
        offset: Int, byteLimit: Int
    ) throws -> ConversationToolCallPage {
        try ensureToolCallSummaryIndexes()
        return try pool.read { db in
            let order = usesTimelineOrder ? "seq" : "position"
            let index = usesTimelineOrder ? "conversation_placed_tool_summaries" : "conversation_turn_tool_summaries"
            let predicate = usesTimelineOrder ? Self.isPlacedCall : Self.isToolCall
            let range = try Row.fetchAll(db, sql: """
                SELECT id, \(order) AS item_order, \(Self.anchor) AS anchor
                FROM conversation_activities WHERE task_id = ? AND turn_id = ?
                    AND id IN (?, ?) AND \(Self.isToolCall)
                """, arguments: [taskID.uuidString, turnID, firstID, lastID])
            guard let first = range.first(where: { ($0["id"] as String) == firstID }),
                  let last = range.first(where: { ($0["id"] as String) == lastID }),
                  let lower: Int = first["item_order"], let upper: Int = last["item_order"],
                  lower <= upper, (first["anchor"] as String?) == (last["anchor"] as String?) else {
                throw BridgeCommandError(code: "not_found", message: "This tool call group is no longer in the conversation.")
            }
            let anchor: String? = first["anchor"]
            let cursor = try String.fetchCursor(db, sql: """
                SELECT payload FROM conversation_activities INDEXED BY \(index) WHERE task_id = ? AND turn_id = ?
                    AND \(predicate) AND \(Self.anchor) IS ? AND \(order) BETWEEN ? AND ?
                ORDER BY \(order) LIMIT 51 OFFSET ?
                """, arguments: [taskID.uuidString, turnID, anchor, lower, upper, offset])
            var calls: [ConversationActivity] = []
            var budget = ByteBudget(byteLimit)
            while let stored = try cursor.next() {
                guard calls.count < 50, budget.take(stored.utf8.count) else {
                    return ConversationToolCallPage(calls: calls, nextOffset: offset + calls.count)
                }
                calls.append(try Self.decode(ConversationActivity.self, stored))
            }
            return ConversationToolCallPage(calls: calls, nextOffset: nil)
        }
    }

    /// How much more stored text a bounded read may load.
    private struct ByteBudget {
        private let limit: Int
        private var remaining: Int
        var isSpent: Bool { remaining <= 0 }

        init(_ limit: Int) {
            self.limit = limit
            remaining = limit
        }

        /// Takes room for a row, or spends the rest when it doesn't fit. The first row always fits.
        mutating func take(_ size: Int) -> Bool {
            let fits = size <= remaining || remaining == limit
            remaining = fits ? remaining - size : 0
            return fits
        }
    }

    /// A newest-first query's rows from these turns, until the budget is spent. Rows past it are
    /// never read: each can hold a whole script.
    private static func newestRows(
        _ statement: Statement, _ arguments: StatementArguments, turnIDs: Set<String>, within budget: inout ByteBudget
    ) throws -> [Row] {
        guard !budget.isSpent else { return [] }
        let cursor = try Row.fetchCursor(statement, arguments: arguments)
        var rows: [Row] = []
        while !budget.isSpent, let row = try cursor.next() {
            guard turnIDs.contains(row["turn_id"]) else { continue }
            guard budget.take((row["payload"] as String).utf8.count) else { break }
            rows.append(row.copy())
        }
        return rows
    }

    private static let activityColumns = "turn_id, id, payload, seq, position"

    /// Records items a turn stores under another item's ID.
    package func recordItemAliases(_ taskID: UUID, turnID: String, _ aliases: [String: String]) throws {
        guard !aliases.isEmpty else { return }
        try pool.write { db in
            guard !Self.isRemoved(taskID) else { return }
            for (item, target) in aliases where item != target {
                try db.execute(
                    sql: """
                    INSERT INTO conversation_item_aliases (task_id, item_id, turn_id, target) VALUES (?, ?, ?, ?)
                    ON CONFLICT(task_id, item_id) DO UPDATE SET target = excluded.target, turn_id = excluded.turn_id
                    """,
                    arguments: [taskID.uuidString, item, turnID, target]
                )
            }
        }
    }

    /// The calls and aliases of the given turns only.
    package func callUsage(_ taskID: UUID, turnIDs: Set<String>) throws -> [String: ConversationTranscript.TurnCallUsage] {
        guard !turnIDs.isEmpty else { return [:] }
        let ids = Array(turnIDs)
        return try pool.read { db in
            var result: [String: ConversationTranscript.TurnCallUsage] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                let arguments = StatementArguments([taskID.uuidString] + chunk)
                for payload in try String.fetchAll(
                    db,
                    sql: "SELECT payload FROM conversation_call_usage WHERE task_id = ? AND turn_id IN (\(Self.placeholders(chunk.count))) ORDER BY position",
                    arguments: arguments
                ) {
                    let call = try Self.decode(ConversationTranscript.CallTokenUsage.self, payload)
                    result[call.turnID, default: ConversationTranscript.TurnCallUsage()].calls.append(call)
                }
                for row in try Row.fetchAll(
                    db,
                    sql: "SELECT turn_id, item_id, target FROM conversation_item_aliases WHERE task_id = ? AND turn_id IN (\(Self.placeholders(chunk.count)))",
                    arguments: arguments
                ) {
                    result[row["turn_id"], default: ConversationTranscript.TurnCallUsage()].itemAliases[row["item_id"]] = row["target"]
                }
            }
            return result
        }
    }

    private static let removedTaskIDsLock = NSLock()
    private static var removedTaskIDs: Set<UUID> = []

    package static func isRemoved(_ taskID: UUID) -> Bool {
        removedTaskIDsLock.withLock { removedTaskIDs.contains(taskID) }
    }

    /// Stored image data URLs for the given messages, keyed by message ID and
    /// then by the turn holding it. Message IDs are unique only within a turn.
    package func imageDataURLs(_ taskID: UUID, messageIDs: Set<String>) throws -> [String: [String: [String]]] {
        guard !messageIDs.isEmpty else { return [:] }
        let ids = Array(messageIDs)
        return try pool.read { db in
            var result: [String: [String: [String]]] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT turn_id, id, image_data_urls FROM conversation_messages WHERE task_id = ? AND image_data_urls IS NOT NULL AND id IN (\(Self.placeholders(chunk.count)))",
                    arguments: StatementArguments([taskID.uuidString] + chunk)
                )
                for row in rows {
                    result[row["id"], default: [:]][row["turn_id"]] = try Self.decode([String].self, row["image_data_urls"])
                }
            }
            return result
        }
    }

    /// Which of the given messages have stored images, as the turns holding each,
    /// read without touching the image data itself.
    package func turnsWithImages(_ taskID: UUID, messageIDs: Set<String>) throws -> [String: Set<String>] {
        guard !messageIDs.isEmpty else { return [:] }
        let ids = Array(messageIDs)
        return try pool.read { db in
            var result: [String: Set<String>] = [:]
            for start in stride(from: 0, to: ids.count, by: 500) {
                let chunk = Array(ids[start..<min(start + 500, ids.count)])
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT turn_id, id FROM conversation_messages WHERE task_id = ? AND image_data_urls IS NOT NULL AND id IN (\(Self.placeholders(chunk.count)))",
                    arguments: StatementArguments([taskID.uuidString] + chunk)
                )
                for row in rows {
                    result[row["id"], default: []].insert(row["turn_id"])
                }
            }
            return result
        }
    }

    /// The task's turns in order with their message IDs, without message bodies.
    package struct Outline {
        package struct Turn {
            package let id: String
            package let segmentID: String
            package let messageIDs: [String]
            package let userTexts: [String]

            package init(id: String, segmentID: String, messageIDs: [String], userTexts: [String]) {
                self.id = id
                self.segmentID = segmentID
                self.messageIDs = messageIDs
                self.userTexts = userTexts
            }
        }
        /// A stored message: its turn, its ID, and its place in the conversation.
        package struct Message {
            package let turnID: String
            package let id: String
            package let order: Int?
        }
        package var turns: [Turn]
        /// Every message in conversation order; nil when a message has no place yet, as in a
        /// conversation stored before rows had one.
        package var orderedMessages: [Message]?

        package init(turns: [Turn], orderedMessages: [Message]? = nil) {
            self.turns = turns
            self.orderedMessages = orderedMessages
        }
    }

    /// Reads opening user messages newest first without decoding turns, images or tool calls.
    package func latestTurnPrompt(
        _ taskID: UUID, after anchorID: String? = nil, where includes: (String) -> Bool
    ) throws -> String? {
        try pool.read { db in
            let key = taskID.uuidString
            let anchorOrder: Int64
            if let anchorID {
                guard let order = try Int64.fetchOne(db, sql: """
                    SELECT MIN(seq) FROM conversation_messages WHERE task_id = ? AND id = ?
                    """, arguments: [key, anchorID]) else { return nil }
                anchorOrder = order
            } else {
                anchorOrder = -1
            }
            let prompts = try String.fetchCursor(db, sql: """
                SELECT json_extract(message.payload, '$.text')
                FROM conversation_turns turn CROSS JOIN conversation_messages message
                  ON message.task_id = turn.task_id AND message.turn_id = turn.id
                WHERE turn.task_id = ? AND message.position = 0
                  AND json_extract(message.payload, '$.role') = 'user'
                  AND (? < 0 OR message.seq > ?)
                ORDER BY turn.seq DESC
                """, arguments: [key, anchorOrder, anchorOrder])
            while let prompt = try prompts.next() {
                if includes(prompt) { return prompt }
            }
            return nil
        }
    }

    package func outline(_ taskID: UUID) throws -> Outline {
        let key = taskID.uuidString
        return try pool.read { db in
            var messageIDs: [String: [String]] = [:]
            var userTexts: [String: [String]] = [:]
            var messages: [Outline.Message] = []
            for row in try Row.fetchAll(
                db,
                sql: """
                SELECT turn_id, id, seq, \
                CASE WHEN json_extract(payload, '$.role') = 'user' THEN json_extract(payload, '$.text') END AS user_text \
                FROM conversation_messages WHERE task_id = ? ORDER BY position
                """,
                arguments: [key]
            ) {
                let turnID: String = row["turn_id"]
                messageIDs[turnID, default: []].append(row["id"])
                messages.append(Outline.Message(turnID: turnID, id: row["id"], order: row["seq"]))
                if let text: String = row["user_text"] { userTexts[turnID, default: []].append(text) }
            }
            let turns = try Row.fetchAll(db, sql: "SELECT id, segment_id FROM conversation_turns WHERE task_id = ? ORDER BY seq", arguments: [key]).map { row in
                let id: String = row["id"]
                return Outline.Turn(id: id, segmentID: row["segment_id"], messageIDs: messageIDs[id] ?? [], userTexts: userTexts[id] ?? [])
            }
            let ordered = messages.contains { $0.order == nil } ? nil : messages.sorted { $0.order! < $1.order! }
            return Outline(turns: turns, orderedMessages: ordered)
        }
    }

    /// Every context compaction of the conversation with its place, read through their own
    /// index: none of the conversation's other activities is read.
    package func contextCompactions(_ taskID: UUID) throws -> [(turnID: String, activity: ConversationActivity, order: Int)] {
        try pool.read { db in
            try Row.fetchAll(
                db,
                sql: "SELECT turn_id, payload, seq FROM conversation_activities WHERE task_id = ? AND is_compaction = 1 AND seq IS NOT NULL ORDER BY seq",
                arguments: [taskID.uuidString]
            ).map { row in
                (row["turn_id"], try Self.decode(ConversationActivity.self, row["payload"]), row["seq"])
            }
        }
    }

    /// Settle only active rows, keeping their original start and transcript position.
    package func settleActiveCompactions(
        _ taskID: UUID, turnID: String?, status: String, title: String
    ) throws -> [ConversationActivity] {
        try pool.write { db in
            let key = taskID.uuidString
            let turnFilter = turnID == nil ? "" : " AND turn_id = ?"
            let rows = try Row.fetchAll(
                db, sql: """
                    SELECT turn_id, payload FROM conversation_activities INDEXED BY conversation_activities_active_compactions
                    WHERE task_id = ? AND \(Self.isActiveCompaction)\(turnFilter)
                    """,
                arguments: StatementArguments([key] + (turnID.map { [$0] } ?? []))
            )
            return try rows.map { row in
                let storedTurnID: String = row["turn_id"]
                let original = try Self.decode(ConversationActivity.self, row["payload"])
                let activity = ConversationActivity(
                    id: original.id, title: title, detail: original.detail, status: status,
                    startedAt: original.startedAt, isContextCompaction: true, turnID: storedTurnID,
                    timelineOrder: original.timelineOrder, afterMessageID: original.afterMessageID, compaction: original.compaction
                )
                try db.execute(
                    sql: "UPDATE conversation_activities SET payload = ? WHERE task_id = ? AND turn_id = ? AND id = ?",
                    arguments: [try Self.json(activity), key, storedTurnID, activity.id]
                )
                return activity
            }
        }
    }

    /// A stored message or activity, as the conversation's order names it.
    package enum RowKey: Hashable {
        case message(turnID: String, id: String)
        case activity(turnID: String, id: String)

        package var turnID: String {
            switch self {
            case let .message(turnID, _), let .activity(turnID, _): turnID
            }
        }
    }

    /// Whether every stored message and activity of the conversation has its place. Rows
    /// stored before rows had one, or by a build that did not record it, have none.
    package func hasStoredOrder(_ taskID: UUID) throws -> Bool {
        try pool.read { db in try Self.hasStoredOrder(db, key: taskID.uuidString) }
    }

    /// The conversations with a row that has no place yet, found through the partial indexes
    /// without reading any numbered row.
    package func unorderedTaskIDs() throws -> [UUID] {
        try pool.read { db in
            try String.fetchAll(db, sql: """
                SELECT task_id FROM conversation_messages WHERE seq IS NULL
                UNION SELECT task_id FROM conversation_activities WHERE seq IS NULL
                """).compactMap(UUID.init(uuidString:))
        }
    }

    private static func hasStoredOrder(_ db: Database, key: String) throws -> Bool {
        try !(Bool.fetchOne(
            db,
            sql: """
            SELECT EXISTS(SELECT 1 FROM conversation_messages WHERE task_id = ? AND seq IS NULL)
                OR EXISTS(SELECT 1 FROM conversation_activities WHERE task_id = ? AND seq IS NULL)
            """,
            arguments: [key, key]
        ) ?? true)
    }

    /// Numbers a conversation whose rows have no place yet, once, in one transaction: `order`
    /// lists the rows in conversation order, and any row it leaves out follows the rows of its
    /// own turn. Returns the number of rows numbered, zero when the conversation already had
    /// its order (another reader may have numbered it first).
    @discardableResult
    package func assignStoredOrder(_ taskID: UUID, order: (ConversationTranscript) -> [RowKey]) throws -> Int {
        let key = taskID.uuidString
        // The order is worked out from a read, so the writer lock is held only to store it; a
        // row written in between is not in it and follows the rows of its turn.
        let transcript = try pool.read { db in try Self.load(db, taskID: taskID, selection: .all, includeImages: false) }
        let computed = order(transcript)
        return try pool.write { db in
            guard !(try Self.hasStoredOrder(db, key: key)) else { return 0 }
            // The rows as they are now, IDs only, so none written since the read is left without a place.
            var rowsByTurn: [String: [RowKey]] = [:]
            for (table, makeKey) in [("conversation_messages", RowKey.message), ("conversation_activities", RowKey.activity)] {
                for row in try Row.fetchAll(db, sql: "SELECT turn_id, id FROM \(table) WHERE task_id = ? ORDER BY position", arguments: [key]) {
                    rowsByTurn[row["turn_id"], default: []].append(makeKey(row["turn_id"], row["id"]))
                }
            }
            let turnIDs = try String.fetchAll(db, sql: "SELECT id FROM conversation_turns WHERE task_id = ? ORDER BY seq", arguments: [key])
            var keys = computed
            var listed = Set(keys)
            // Rows the order left out follow the last listed row of their turn, or the turns before it.
            var cursor = 0
            for turnID in turnIDs {
                let missing = (rowsByTurn[turnID] ?? []).filter { listed.insert($0).inserted }
                let insertion = keys.lastIndex { $0.turnID == turnID }.map { $0 + 1 } ?? min(cursor, keys.count)
                keys.insert(contentsOf: missing, at: insertion)
                cursor = max(cursor, insertion + missing.count)
            }
            for (index, row) in keys.enumerated() {
                switch row {
                case let .message(turnID, id):
                    try db.execute(sql: "UPDATE conversation_messages SET seq = ? WHERE task_id = ? AND turn_id = ? AND id = ?",
                                   arguments: [index + 1, key, turnID, id])
                case let .activity(turnID, id):
                    try db.execute(sql: "UPDATE conversation_activities SET seq = ? WHERE task_id = ? AND turn_id = ? AND id = ?",
                                   arguments: [index + 1, key, turnID, id])
                }
            }
            try db.execute(
                sql: "UPDATE conversation_activities SET is_compaction = COALESCE(json_extract(payload, '$.isContextCompaction'), 0) WHERE task_id = ?",
                arguments: [key]
            )
            return keys.count
        }
    }

    /// The model of the newest assistant message that names one, among the turns of the given
    /// segments. Turns are searched newest first, a query each, so a long conversation is not
    /// decoded to find it.
    package func latestAssistantModelID(_ taskID: UUID, segmentIDs: Set<String>) throws -> String? {
        guard !segmentIDs.isEmpty else { return nil }
        return try pool.read { db in
            let key = taskID.uuidString
            let turns = try Row.fetchAll(db, sql: "SELECT id, segment_id FROM conversation_turns WHERE task_id = ? ORDER BY seq DESC", arguments: [key])
            for turn in turns where segmentIDs.contains(turn["segment_id"]) {
                let modelID = try String.fetchOne(
                    db,
                    sql: """
                    SELECT json_extract(payload, '$.modelID') FROM conversation_messages
                    WHERE task_id = ? AND turn_id = ? AND json_extract(payload, '$.role') = 'assistant'
                        AND json_extract(payload, '$.modelID') IS NOT NULL
                    ORDER BY position DESC LIMIT 1
                    """,
                    arguments: [key, turn["id"] as String]
                )
                if let modelID { return modelID }
            }
            return nil
        }
    }

    /// Subagent activities held by the given turns, in turn and activity order.
    package func subagentActivities(_ taskID: UUID, turnIDs: [String]) throws -> [ConversationActivity] {
        guard !turnIDs.isEmpty else { return [] }
        return try pool.read { db in
            let rows = try String.fetchAll(
                db,
                sql: """
                SELECT payload FROM conversation_activities INDEXED BY conversation_activities_agents
                WHERE task_id = ? AND turn_id IN (\(Self.placeholders(turnIDs.count))) AND \(Self.isAgent)
                ORDER BY (SELECT t.seq FROM conversation_turns t WHERE t.task_id = conversation_activities.task_id AND t.id = turn_id), position
                """,
                arguments: StatementArguments([taskID.uuidString] + turnIDs)
            )
            return try rows.map { try Self.decode(ConversationActivity.self, $0) }
        }
    }

    /// Moves a misplaced pending question to the task that owns its thread in one
    /// transaction. The receipt left on the destination keeps a retried repair
    /// from resurrecting a question that was already answered.
    package func reassignPendingUserInput(from sourceID: UUID, to targetID: UUID, threadID: String) throws -> ConversationUserInputRequest {
        try pool.write { db in
            var source = try Self.load(db, taskID: sourceID, selection: .none, includeImages: false)
            var target = try Self.load(db, taskID: targetID, selection: .none, includeImages: false)
            let originalSource = source
            let originalTarget = target
            guard let request = source.pendingUserInputRequest else {
                if let repaired = target.pendingUserInputRequest, repaired.threadID == threadID { return repaired }
                throw BridgeCommandError(code: "not_found", message: "The source task has no pending question to repair.")
            }
            guard request.threadID == threadID else {
                throw BridgeCommandError(code: "invalid_transition", message: "The source question does not belong to the destination conversation.")
            }
            let receipt = ConversationTranscript.UserInputRepair(sourceTaskID: sourceID, request: request)
            guard target.pendingUserInputRequest != nil || !(target.userInputRepairs ?? []).contains(receipt) else {
                throw BridgeCommandError(code: "invalid_transition", message: "This question was already repaired and is no longer pending.")
            }
            guard target.pendingUserInputRequest == nil || target.pendingUserInputRequest == request else {
                throw BridgeCommandError(code: "invalid_transition", message: "The destination conversation already has a different pending question.")
            }
            target.pendingUserInputRequest = request
            if !(target.userInputRepairs ?? []).contains(receipt) {
                target.userInputRepairs = (target.userInputRepairs ?? []) + [receipt]
            }
            source.pendingUserInputRequest = nil
            try Self.save(db, taskID: targetID, from: originalTarget, to: target)
            try Self.save(db, taskID: sourceID, from: originalSource, to: source)
            return request
        }
    }

    /// Moves every turn of `sourceID` into `targetID` right after the target's `afterTurnID`, or
    /// before its first turn when that is nil, in one transaction, and removes what is left of
    /// the source. Moved turns join the target's neighbouring segment: history orders messages
    /// by segment first, so a segment of their own would show them after the target's turns.
    /// Running it again after the move finds no turns and only removes the source.
    package func moveTurns(from sourceID: UUID, into targetID: UUID, afterTurnID: String?) throws {
        let source = sourceID.uuidString
        let target = targetID.uuidString
        try pool.write { db in
            let turnIDs = try String.fetchAll(db, sql: "SELECT id FROM conversation_turns WHERE task_id = ? ORDER BY seq", arguments: [source])
            guard !turnIDs.isEmpty else { return }
            let insertSeq: Int
            if let afterTurnID {
                guard let seq = try Int.fetchOne(db, sql: "SELECT seq FROM conversation_turns WHERE task_id = ? AND id = ?", arguments: [target, afterTurnID]) else {
                    throw BridgeCommandError(code: "not_found", message: "The turn to insert after is not in this conversation.")
                }
                insertSeq = seq + 1
            } else {
                insertSeq = try Int.fetchOne(db, sql: "SELECT MIN(seq) FROM conversation_turns WHERE task_id = ?", arguments: [target]) ?? 1
            }
            let segmentID = try String.fetchOne(
                db, sql: "SELECT segment_id FROM conversation_turns WHERE task_id = ? AND seq >= ? ORDER BY seq LIMIT 1", arguments: [target, insertSeq]
            ) ?? String.fetchOne(
                db, sql: "SELECT segment_id FROM conversation_turns WHERE task_id = ? AND seq < ? ORDER BY seq DESC LIMIT 1", arguments: [target, insertSeq]
            )
            if segmentID == nil {
                // The target has no turns yet, so the moved turns keep their own segments.
                var targetState = try Self.load(db, taskID: targetID, selection: .none, includeImages: false)
                let originalTarget = targetState
                let sourceState = try Self.load(db, taskID: sourceID, selection: .none, includeImages: false)
                let known = Set(targetState.segments.map(\.id))
                targetState.segments += sourceState.segments.filter { !known.contains($0.id) }
                try Self.save(db, taskID: targetID, from: originalTarget, to: targetState)
            }
            // Two passes through negative values keep (task_id, seq) unique while the later turns shift.
            try db.execute(
                sql: "UPDATE conversation_turns SET seq = -(seq + ?) WHERE task_id = ? AND seq >= ?",
                arguments: [turnIDs.count, target, insertSeq]
            )
            try db.execute(sql: "UPDATE conversation_turns SET seq = -seq WHERE task_id = ? AND seq < 0", arguments: [target])
            for (offset, turnID) in turnIDs.enumerated() {
                if let segmentID {
                    try db.execute(
                        sql: "UPDATE conversation_turns SET task_id = ?, seq = ?, segment_id = ? WHERE task_id = ? AND id = ?",
                        arguments: [target, insertSeq + offset, segmentID, source, turnID]
                    )
                } else {
                    try db.execute(
                        sql: "UPDATE conversation_turns SET task_id = ?, seq = ? WHERE task_id = ? AND id = ?",
                        arguments: [target, insertSeq + offset, source, turnID]
                    )
                }
            }
            for table in ["conversation_messages", "conversation_activities"] {
                try db.execute(sql: "UPDATE \(table) SET task_id = ? WHERE task_id = ?", arguments: [target, source])
                // The moved rows' places came from another conversation: the target is numbered
                // again on its next history read, from its turns' new order.
                try db.execute(sql: "UPDATE \(table) SET seq = NULL WHERE task_id = ?", arguments: [target])
            }
            for table in ["conversation_call_usage", "conversation_item_aliases"] {
                try db.execute(sql: "UPDATE OR IGNORE \(table) SET task_id = ? WHERE task_id = ?", arguments: [target, source])
            }
            let usagePosition = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), -1) + 1 FROM conversation_token_usage WHERE task_id = ?", arguments: [target]) ?? 0
            try db.execute(
                sql: "UPDATE OR IGNORE conversation_token_usage SET task_id = ?, position = position + ? WHERE task_id = ?",
                arguments: [target, usagePosition, source]
            )
        }
        try remove(sourceID)
    }

    package func remove(_ taskID: UUID) throws {
        _ = Self.removedTaskIDsLock.withLock { Self.removedTaskIDs.insert(taskID) }
        try pool.write { db in
            for table in ["conversation_state", "conversation_token_usage", "conversation_call_usage", "conversation_item_aliases", "conversation_turns", "conversation_messages", "conversation_activities"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE task_id = ?", arguments: [taskID.uuidString])
            }
            if archiveIndex.isAvailable {
                do {
                    try db.inSavepoint {
                        try ArchiveTranscriptIndex.removeEntries(in: db, taskID: taskID.uuidString)
                        return .commit
                    }
                } catch {
                    Task { @MainActor in
                        PlayhouseDiagnostics.record("archive.index.remove_failed", fields: PlayhouseDiagnostics.errorFields(error))
                    }
                }
            }
        }
    }

    // MARK: - Rows

    private static let encoder = JSONEncoder()
    private static let decoder = JSONDecoder()

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ payload: String) throws -> T {
        try decoder.decode(type, from: Data(payload.utf8))
    }

    private static func load(_ db: Database, taskID: UUID, selection: TurnSelection, includeImages: Bool) throws -> ConversationTranscript {
        let key = taskID.uuidString
        var transcript = ConversationTranscript()
        if let payload = try String.fetchOne(db, sql: "SELECT payload FROM conversation_state WHERE task_id = ?", arguments: [key]) {
            transcript = try decode(ConversationTranscript.self, payload)
        }
        transcript.turns = []
        let usage = try String.fetchAll(db, sql: "SELECT payload FROM conversation_token_usage WHERE task_id = ? ORDER BY position", arguments: [key])
        transcript.tokenUsage = usage.isEmpty ? nil : try usage.map { try decode(ConversationTranscript.TurnTokenUsage.self, $0) }

        let turnRows: [Row]
        let turnFilter: (sql: String, arguments: [String])
        if selection.includesAllTurns {
            turnRows = try Row.fetchAll(db, sql: "SELECT id, segment_id FROM conversation_turns WHERE task_id = ? ORDER BY seq", arguments: [key])
            turnFilter = ("", [])
        } else {
            var ids = selection.turnIDs
            var messageIDs = selection.messageIDs
            if selection.includesLatestTurn,
               let latest = try String.fetchOne(db, sql: "SELECT id FROM conversation_turns WHERE task_id = ? ORDER BY seq DESC LIMIT 1", arguments: [key]) {
                ids.insert(latest)
            }
            if let backgroundTaskID = selection.backgroundTaskID {
                let rows = try Row.fetchAll(
                    db,
                    sql: "SELECT turn_id, id FROM conversation_activities WHERE task_id = ? AND background_task_id = ?",
                    arguments: [key, backgroundTaskID]
                )
                for row in rows {
                    ids.insert(row["turn_id"])
                    messageIDs.insert(backgroundAgentReportMessagePrefix + (row["id"] as String))
                }
            }
            if !messageIDs.isEmpty {
                let messageIDList = Array(messageIDs)
                ids.formUnion(try String.fetchAll(
                    db,
                    sql: "SELECT DISTINCT turn_id FROM conversation_messages WHERE task_id = ? AND id IN (\(placeholders(messageIDList.count)))",
                    arguments: StatementArguments([key] + messageIDList)
                ))
            }
            guard !ids.isEmpty else { return transcript }
            let idList = Array(ids)
            turnRows = try Row.fetchAll(
                db,
                sql: "SELECT id, segment_id FROM conversation_turns WHERE task_id = ? AND id IN (\(placeholders(idList.count))) ORDER BY seq",
                arguments: StatementArguments([key] + idList)
            )
            turnFilter = (" AND turn_id IN (\(placeholders(idList.count)))", idList)
        }
        guard !turnRows.isEmpty else { return transcript }

        var messagesByTurn: [String: [ConversationMessage]] = [:]
        var messageOrders: [String: [String: Int]] = [:]
        let imageColumn = includeImages ? "image_data_urls" : "NULL AS image_data_urls"
        for row in try Row.fetchAll(
            db,
            sql: "SELECT turn_id, payload, seq, \(imageColumn) FROM conversation_messages WHERE task_id = ?\(turnFilter.sql) ORDER BY position",
            arguments: StatementArguments([key] + turnFilter.arguments)
        ) {
            var message = try decode(ConversationMessage.self, row["payload"])
            if let images: String = row["image_data_urls"] {
                message.imageDataURLs = try decode([String].self, images)
            }
            let turnID: String = row["turn_id"]
            if let order: Int = row["seq"] { messageOrders[turnID, default: [:]][message.id] = order }
            messagesByTurn[turnID, default: []].append(message)
        }
        var activitiesByTurn: [String: [ConversationActivity]] = [:]
        var activityOrders: [String: [String: Int]] = [:]
        var activityPositions: [String: [String: Int]] = [:]
        let activityRows = try activityRows(db, key: key, turnIDs: turnRows.map { $0["id"] }, turnFilter: turnFilter, activities: selection.activities)
        for row in activityRows {
            let activity = try decode(ConversationActivity.self, row["payload"])
            let turnID: String = row["turn_id"]
            if let order: Int = row["seq"] { activityOrders[turnID, default: [:]][activity.id] = order }
            activityPositions[turnID, default: [:]][activity.id] = row["position"]
            activitiesByTurn[turnID, default: []].append(activity)
        }
        if case let .summarized(byteLimit) = selection.activities {
            let headers = try db.cachedStatement(sql: """
                SELECT \(toolCallHeaderColumns) FROM conversation_activities INDEXED BY conversation_turn_tool_summaries
                WHERE task_id = ? AND turn_id = ? AND \(isToolCall) ORDER BY position
                """)
            var activityTurnIDs = turnRows.map { $0["id"] as String }
            if selection.includesAllTurns {
                // Composition only uses ordinary tool calls from the latest visible user turn
                // and subsequent nudges. Older turns provide their placed groups separately.
                activityTurnIDs = activityTurnIDs.filter { id in
                    !(messagesByTurn[id] ?? []).contains {
                        $0.role == .user && ConversationManager.isPrivateOutcomeReminderPrompt($0.text)
                    }
                }
                if let latest = activityTurnIDs.lastIndex(where: { id in
                    !(messagesByTurn[id] ?? []).contains {
                        $0.role == .user && PrivateOutcomeNudgeMarker.matches($0.text)
                    }
                }) {
                    activityTurnIDs = Array(activityTurnIDs[latest...])
                } else {
                    activityTurnIDs = Array(activityTurnIDs.suffix(1))
                }
            }
            var budget = ByteBudget(byteLimit)
            for turnID in activityTurnIDs {
                activitiesByTurn[turnID, default: []] += try summarizedCalls(
                    db, headers: headers, arguments: [key, turnID], visibleTurns: [turnID],
                    taskKey: key, usesTimelineOrder: false, budget: &budget
                )
            }
        }
        let holdsEveryActivity = if case .all = selection.activities { true } else { false }
        var storedCounts: [String: Int] = [:]
        if case .newest = selection.activities {
            for row in try Row.fetchAll(
                db,
                sql: """
                SELECT turn_id, COUNT(*) AS stored FROM conversation_activities INDEXED BY conversation_activities_turn
                WHERE task_id = ?\(turnFilter.sql) GROUP BY turn_id
                """,
                arguments: StatementArguments([key] + turnFilter.arguments)
            ) {
                storedCounts[row["turn_id"]] = row["stored"]
            }
        }
        transcript.turns = turnRows.map { row in
            let id: String = row["id"]
            var turn = ConversationTranscript.Turn(
                id: id,
                segmentID: row["segment_id"],
                messages: messagesByTurn[id] ?? [],
                activities: activitiesByTurn[id] ?? []
            )
            turn.messageOrders = messageOrders[id] ?? [:]
            turn.activityOrders = activityOrders[id] ?? [:]
            turn.partialActivityPositions = holdsEveryActivity ? nil : activityPositions[id] ?? [:]
            turn.omittedActivityCount = storedCounts[id].map { $0 - turn.activities.count } ?? 0
            return turn
        }
        return transcript
    }

    /// The stored rows of the activities a selection loads, each turn's in their own order.
    private static func activityRows(
        _ db: Database, key: String, turnIDs: [String], turnFilter: (sql: String, arguments: [String]), activities: TurnSelection.Activities
    ) throws -> [Row] {
        func rows(_ suffix: String, index: String? = nil, _ arguments: [String] = []) throws -> [Row] {
            let source = "conversation_activities" + (index.map { " INDEXED BY \($0)" } ?? "")
            return try Row.fetchAll(
                db, sql: "SELECT \(activityColumns) FROM \(source) WHERE task_id = ?\(turnFilter.sql) \(suffix)",
                arguments: StatementArguments([key] + turnFilter.arguments + arguments)
            )
        }
        func compactions() throws -> [Row] { try rows("AND is_compaction = 1", index: "conversation_activities_compactions") }
        var found: [Row] = []
        switch activities {
        case .all:
            return try rows("ORDER BY position")
        case .none:
            return []
        case .summarized:
            found = try compactions() + rows("AND \(isAgent)", index: "conversation_activities_agents")
        case let .touched(id, backgroundTaskID, touchesCompactions):
            found = try rows("AND id = ?", [id])
            if let backgroundTaskID {
                found += try rows("AND background_task_id = ?", index: "conversation_activities_by_background_task", [backgroundTaskID])
            }
            if touchesCompactions { found += try compactions() }
        case let .newest(byteLimit):
            let newest = try db.cachedStatement(sql: """
                SELECT \(activityColumns) FROM conversation_activities INDEXED BY conversation_activities_turn
                WHERE task_id = ? AND turn_id = ? ORDER BY position DESC
                """)
            var budget = ByteBudget(byteLimit)
            for turnID in turnIDs.reversed() {
                found += try newestRows(newest, [key, turnID], turnIDs: [turnID], within: &budget)
            }
            found += try compactions()
                + rows("AND background_task_id IS NOT NULL", index: "conversation_activities_by_background_task")
                + rows("AND \(isAgent)", index: "conversation_activities_agents")
        }
        var seen = Set<RowKey>()
        return found.filter { seen.insert(.activity(turnID: $0["turn_id"], id: $0["id"])).inserted }
            .sorted { ($0["position"] as Int) < ($1["position"] as Int) }
    }

    private static func save(_ db: Database, taskID: UUID, from original: ConversationTranscript, to transcript: ConversationTranscript) throws {
        let key = taskID.uuidString
        var originalState = original
        originalState.turns = []
        originalState.tokenUsage = nil
        var state = transcript
        state.turns = []
        state.tokenUsage = nil
        if state != originalState {
            try db.execute(
                sql: "INSERT INTO conversation_state (task_id, payload) VALUES (?, ?) ON CONFLICT(task_id) DO UPDATE SET payload = excluded.payload",
                arguments: [key, try json(state)]
            )
        }

        let originalUsage = original.tokenUsage ?? []
        let usage = transcript.tokenUsage ?? []
        if usage != originalUsage {
            let usageIDs = Set(usage.map(\.id))
            for row in originalUsage where !usageIDs.contains(row.id) {
                try db.execute(sql: "DELETE FROM conversation_token_usage WHERE task_id = ? AND id = ?", arguments: [key, row.id])
            }
            let previous = Dictionary(originalUsage.enumerated().map { ($1.id, ($0, $1)) }, uniquingKeysWith: { first, _ in first })
            for (position, row) in usage.enumerated() {
                if let (oldPosition, old) = previous[row.id], oldPosition == position, old == row { continue }
                try db.execute(
                    sql: """
                    INSERT INTO conversation_token_usage (task_id, id, position, payload) VALUES (?, ?, ?, ?)
                    ON CONFLICT(task_id, id) DO UPDATE SET position = excluded.position, payload = excluded.payload
                    """,
                    arguments: [key, row.id, position, try json(row)]
                )
            }
        }

        let originalTurns = Dictionary(original.turns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let turnIDs = Set(transcript.turns.map(\.id))
        for turn in original.turns where !turnIDs.contains(turn.id) {
            for table in ["conversation_turns", "conversation_messages", "conversation_activities", "conversation_call_usage", "conversation_item_aliases"] {
                let column = table == "conversation_turns" ? "id" : "turn_id"
                try db.execute(sql: "DELETE FROM \(table) WHERE task_id = ? AND \(column) = ?", arguments: [key, turn.id])
            }
        }
        var nextSeq: Int?
        // Whether the conversation is numbered is read before this write adds any row, which it
        // adds unnumbered: an empty conversation counts as numbered, so it is from its first row.
        let addsRows = transcript.turns.contains { turn in
            originalTurns[turn.id].map { $0.messages.map(\.id) != turn.messages.map(\.id) || $0.activities.map(\.id) != turn.activities.map(\.id) }
                ?? !(turn.messages.isEmpty && turn.activities.isEmpty)
        }
        let ordered = addsRows ? try hasStoredOrder(db, key: key) : false
        for turn in transcript.turns {
            let previous = originalTurns[turn.id]
            if let previous {
                if previous.segmentID != turn.segmentID {
                    try db.execute(
                        sql: "UPDATE conversation_turns SET segment_id = ? WHERE task_id = ? AND id = ?",
                        arguments: [turn.segmentID, key, turn.id]
                    )
                }
            } else {
                let seq = try nextSeq ?? (Int.fetchOne(db, sql: "SELECT COALESCE(MAX(seq), 0) + 1 FROM conversation_turns WHERE task_id = ?", arguments: [key]) ?? 1)
                nextSeq = seq + 1
                try db.execute(
                    sql: """
                    INSERT INTO conversation_turns (task_id, id, segment_id, seq) VALUES (?, ?, ?, ?)
                    ON CONFLICT(task_id, id) DO UPDATE SET segment_id = excluded.segment_id
                    """,
                    arguments: [key, turn.id, turn.segmentID, seq]
                )
            }
            try saveMessages(db, key: key, turnID: turn.id, from: previous?.messages ?? [], to: turn.messages)
            try saveActivities(db, key: key, turn: turn, from: previous?.activities ?? [])
            if ordered, previous?.messages.map(\.id) != turn.messages.map(\.id) || previous?.activities.map(\.id) != turn.activities.map(\.id) {
                try placeRows(db, key: key, turn: turn, previous: previous)
            }
        }
    }

    /// Gives the turn's new rows their place in the conversation, and moves a message its turn
    /// reordered: a message goes before the next message of its turn that keeps its place, and
    /// otherwise, as every new activity does, after the turn's last row. A row written in the
    /// slot of one this write removed, such as a final answer replacing its progress message or
    /// a compaction's finish replacing its start, takes that row's place. Places are never
    /// reused: making room moves every later row of the conversation down by one.
    private static func placeRows(_ db: Database, key: String, turn: ConversationTranscript.Turn, previous: ConversationTranscript.Turn?) throws {
        func places(_ table: String) throws -> [String: Int?] {
            Dictionary(try Row.fetchAll(db, sql: "SELECT id, seq FROM \(table) WHERE task_id = ? AND turn_id = ?", arguments: [key, turn.id]).map {
                ($0["id"] as String, $0["seq"] as Int?)
            }, uniquingKeysWith: { first, _ in first })
        }
        var messageOrders = try places("conversation_messages")
        // A turn loaded without all of its activities knows the places of those it loaded, and
        // of the rest needs only the last one. In the active turn it is typically also
        // the conversation's last activity, which the order index finds without a scan.
        var activityOrders: [String: Int?] = turn.partialActivityPositions == nil
            ? try places("conversation_activities") : (previous?.activityOrders ?? [:]).mapValues { $0 }
        var lastStored: Int?
        if turn.partialActivityPositions != nil {
            let tail = try Row.fetchOne(db, sql: """
                SELECT turn_id, seq FROM conversation_activities INDEXED BY conversation_activities_order
                WHERE task_id = ? AND seq IS NOT NULL ORDER BY seq DESC LIMIT 1
                """, arguments: [key])
            if let tail {
                if tail["turn_id"] as String == turn.id {
                    lastStored = tail["seq"]
                } else {
                    // A late append to an older turn still belongs before the later
                    // turns. Read only this turn's order numbers from its covering index.
                    lastStored = try Int.fetchOne(db, sql: """
                        SELECT MAX(+seq) FROM conversation_activities INDEXED BY conversation_activities_turn
                        WHERE task_id = ? AND turn_id = ?
                        """, arguments: [key, turn.id])
                }
            }
        }
        func set(_ table: String, _ id: String, _ order: Int) throws {
            try db.execute(sql: "UPDATE \(table) SET seq = ? WHERE task_id = ? AND turn_id = ? AND id = ?", arguments: [order, key, turn.id, id])
        }
        func makeRoom(at order: Int) throws {
            for table in ["conversation_messages", "conversation_activities"] {
                try db.execute(sql: "UPDATE \(table) SET seq = seq + 1 WHERE task_id = ? AND seq >= ?", arguments: [key, order])
            }
            messageOrders = messageOrders.mapValues { $0.map { $0 >= order ? $0 + 1 : $0 } }
            activityOrders = activityOrders.mapValues { $0.map { $0 >= order ? $0 + 1 : $0 } }
            lastStored = lastStored.map { $0 >= order ? $0 + 1 : $0 }
        }
        func afterTurn() throws -> Int {
            if let last = (messageOrders.values.compactMap { $0 } + activityOrders.values.compactMap { $0 } + [lastStored].compactMap { $0 }).max() { return last + 1 }
            // The turn has no placed row yet: it follows every row of the turns before it, which
            // for the newest turn is every row, found through the order index.
            let turnOrder = try Int.fetchOne(db, sql: "SELECT seq FROM conversation_turns WHERE task_id = ? AND id = ?", arguments: [key, turn.id]) ?? Int.max
            if try !(Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM conversation_turns WHERE task_id = ? AND seq > ?)", arguments: [key, turnOrder]) ?? true) {
                let last = try ["conversation_messages", "conversation_activities"].compactMap { table in
                    try Int.fetchOne(db, sql: "SELECT MAX(seq) FROM \(table) WHERE task_id = ?", arguments: [key])
                }.max()
                return (last ?? 0) + 1
            }
            let last = try ["conversation_messages", "conversation_activities"].compactMap { table in
                try Int.fetchOne(db, sql: """
                    SELECT MAX(r.seq) FROM \(table) r JOIN conversation_turns t ON t.task_id = r.task_id AND t.id = r.turn_id
                    WHERE r.task_id = ? AND t.seq < ?
                    """, arguments: [key, turnOrder])
            }.max()
            return (last ?? 0) + 1
        }
        /// The place of the row this write removed from `index`, for the new row written there.
        func inherited<Item: Identifiable>(_ index: Int, in rows: [Item], from previousRows: [Item], orders: [String: Int]) -> Int? where Item.ID == String {
            guard index < previousRows.count, !rows.contains(where: { $0.id == previousRows[index].id }) else { return nil }
            return orders[previousRows[index].id]
        }

        var last: Int?
        for (index, message) in turn.messages.enumerated() {
            var order = messageOrders[message.id] ?? nil
            if order == nil, let slot = inherited(index, in: turn.messages, from: previous?.messages ?? [], orders: previous?.messageOrders ?? [:]),
               last.map({ slot > $0 }) ?? true {
                order = slot
                messageOrders[message.id] = slot
                try set("conversation_messages", message.id, slot)
            }
            if let order, last.map({ order > $0 }) ?? true {
                last = order
                continue
            }
            let next = turn.messages[(index + 1)...].lazy.compactMap { messageOrders[$0.id] ?? nil }.first { candidate in last.map { candidate > $0 } ?? true }
            let place = try next ?? afterTurn()
            try makeRoom(at: place)
            messageOrders[message.id] = place
            try set("conversation_messages", message.id, place)
            last = place
        }
        for (index, activity) in turn.activities.enumerated() where (activityOrders[activity.id] ?? nil) == nil {
            let place: Int
            if let slot = inherited(index, in: turn.activities, from: previous?.activities ?? [], orders: previous?.activityOrders ?? [:]) {
                place = slot
            } else {
                place = try afterTurn()
                try makeRoom(at: place)
            }
            activityOrders[activity.id] = place
            try set("conversation_activities", activity.id, place)
        }
    }

    private static func saveMessages(_ db: Database, key: String, turnID: String, from original: [ConversationMessage], to messages: [ConversationMessage]) throws {
        let ids = Set(messages.map(\.id))
        for message in original where !ids.contains(message.id) {
            try db.execute(
                sql: "DELETE FROM conversation_messages WHERE task_id = ? AND turn_id = ? AND id = ?",
                arguments: [key, turnID, message.id]
            )
        }
        let previous = Dictionary(original.enumerated().map { ($1.id, ($0, $1)) }, uniquingKeysWith: { first, _ in first })
        for (position, message) in messages.enumerated() {
            if let (oldPosition, old) = previous[message.id], oldPosition == position, old == message { continue }
            var payload = message
            payload.imageDataURLs = []
            payload.imagesDeferred = nil
            try db.execute(
                sql: """
                INSERT INTO conversation_messages (task_id, turn_id, id, position, payload, image_data_urls) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(task_id, turn_id, id) DO UPDATE SET
                    position = excluded.position,
                    payload = excluded.payload,
                    image_data_urls = COALESCE(excluded.image_data_urls, conversation_messages.image_data_urls)
                """,
                arguments: [key, turnID, message.id, position, try json(payload), message.imageDataURLs.isEmpty ? nil : try json(message.imageDataURLs)]
            )
        }
    }

    private static func saveActivities(_ db: Database, key: String, turn: ConversationTranscript.Turn, from original: [ConversationActivity]) throws {
        let ids = Set(turn.activities.map(\.id))
        let previous = Dictionary(original.enumerated().map { ($1.id, ($0, $1)) }, uniquingKeysWith: { first, _ in first })
        var positions = try partialPositions(db, key: key, turn: turn, from: original, keeping: ids)
        for activity in original where !ids.contains(activity.id) {
            try db.execute(
                sql: "DELETE FROM conversation_activities WHERE task_id = ? AND turn_id = ? AND id = ?",
                arguments: [key, turn.id, activity.id]
            )
            // A turn's positions stay its activities' indices, so a later write of the whole
            // turn finds each where it left it: one removed without a successor closes its gap.
            if let removed = positions?.removeValue(forKey: activity.id) {
                try db.execute(
                    sql: "UPDATE conversation_activities SET position = position - 1 WHERE task_id = ? AND turn_id = ? AND position > ?",
                    arguments: [key, turn.id, removed]
                )
                positions = positions?.mapValues { $0 > removed ? $0 - 1 : $0 }
            }
        }
        for (index, activity) in turn.activities.enumerated() {
            let position = positions?[activity.id] ?? index
            if let (oldIndex, old) = previous[activity.id], positions != nil || oldIndex == index, old == activity { continue }
            try db.execute(
                sql: """
                INSERT INTO conversation_activities (task_id, turn_id, id, position, background_task_id, payload, is_compaction) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(task_id, turn_id, id) DO UPDATE SET
                    position = excluded.position,
                    background_task_id = excluded.background_task_id,
                    payload = excluded.payload,
                    is_compaction = excluded.is_compaction
                """,
                arguments: [key, turn.id, activity.id, position, activity.backgroundTaskID, try json(activity), activity.isContextCompaction]
            )
        }
    }

    /// Each activity's position in a turn loaded without all of its activities, with those this
    /// write removes: a loaded one keeps its own, one written in a removed one's slot takes that
    /// one's, and any other follows the turn's last. Nil for a turn that loaded them all.
    private static func partialPositions(
        _ db: Database, key: String, turn: ConversationTranscript.Turn, from original: [ConversationActivity], keeping ids: Set<String>
    ) throws -> [String: Int]? {
        guard var positions = turn.partialActivityPositions else { return nil }
        guard turn.activities.contains(where: { positions[$0.id] == nil }) else { return positions }
        var next = try Int.fetchOne(
            db,
            sql: """
            SELECT position + 1 FROM conversation_activities INDEXED BY conversation_activities_turn
            WHERE task_id = ? AND turn_id = ? ORDER BY position DESC LIMIT 1
            """,
            arguments: [key, turn.id]
        ) ?? 0
        for (index, activity) in turn.activities.enumerated() where positions[activity.id] == nil {
            if index < original.count, !ids.contains(original[index].id), let slot = positions.removeValue(forKey: original[index].id) {
                positions[activity.id] = slot
            } else {
                positions[activity.id] = next
                next += 1
            }
        }
        return positions
    }
}

/// Builds the labeled context a provider receives on its first prompt after a
/// switch. Only visible user and assistant text crosses providers; native tool
/// history and hidden reasoning stay with the runtime that produced them.
package enum ConversationHandoff {
    package static let openTag = "<playhouse-handoff-context>"
    package static let closeTag = "</playhouse-handoff-context>"
    private static let todoOpenTag = "<playhouse-todo-state>"
    private static let todoCloseTag = "</playhouse-todo-state>"

    /// Keep every open todo visible to the agent even when the task has a long list.
    package static func todoState(_ todos: [TaskTodo]) -> String? {
        guard !todos.isEmpty else { return nil }
        let summarizeDone = todos.count > 12
        let shown = summarizeDone ? todos.filter { !$0.status.isDone } : todos
        var lines = [todoOpenTag, """
        Written by Playhouse, not part of the user's message. Complete finished todos, \
        cancel those that no longer apply, and add todos for new work.
        """]
        let encoder = JSONEncoder()
        for todo in shown {
            // Keep each title on one line and prevent it from closing the context block.
            let title = (try? encoder.encode(todo.title)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
            lines.append("- #\(todo.id) [\(todo.status.rawValue)] \(title.replacingOccurrences(of: "<", with: "\\u003c"))")
        }
        if summarizeDone {
            let completed = todos.count { $0.status == .completed }
            let cancelled = todos.count { $0.status == .cancelled }
            lines.append("Completed: \(completed). Cancelled: \(cancelled).")
        }
        lines.append(todoCloseTag)
        return lines.joined(separator: "\n")
    }
    private static let characterLimit = 40_000

    package static let defaultPreamble = "This Playhouse task continued with another assistant while you were not active. These are the visible turns you have not seen, provided as context. Tool history and hidden reasoning are not included; inspect the workspace for the current state of files."
    /// Standalone chat pages are separate conversations, so their context block says so instead
    /// of describing a provider handoff.
    package static let chatPagePreamble = "Earlier turns of this standalone chat, provided as context. This chat is split into pages and each page is its own conversation: only the pages below are in scope for this turn."

    package static func context(for provider: ConversationProvider, messages: [ConversationMessage], preamble: String? = nil) -> String? {
        guard let transcript = transcript(messages: messages) else { return nil }
        return """
        \(openTag)
        \(preamble ?? defaultPreamble)

        \(transcript)
        \(closeTag)
        """
    }

    /// One standalone chat page and its archived turns, as a chat page context block shows it.
    package struct ChatPage {
        package let page: StandaloneChatPage
        package let messages: [ConversationMessage]

        package init(page: StandaloneChatPage, messages: [ConversationMessage]) {
            self.page = page
            self.messages = messages
        }
    }

    /// How many earlier pages a fresh page session is told about, newest first.
    package static let recentChatPageLimit = 8
    /// Each side of the current page's latest exchange is cut to this many characters. A
    /// follow-up usually only needs the last answer's gist, and anything more is one
    /// `chat page read` away, so the excerpt stays small however long the page grows.
    package static let chatPageExcerptCharacterLimit = 1_200

    /// The context a standalone chat page session receives. A fresh page session gets only
    /// metadata: the current page's ID and title with a short excerpt of its latest exchange,
    /// and the IDs and titles of recent pages, so the agent loads a page with `chat page read`
    /// only when the user's message actually continues it. Pages the user explicitly attached
    /// to this turn (`fullPages`) still travel whole, under a Playhouse page marker rather
    /// than a line that reads as something the user typed.
    /// `currentIsUserNewPage` says the user started the current page with New page for this
    /// message, so the agent treats it as a new topic and names the page.
    package static func chatPageContext(
        current: ChatPage?, currentIsUserNewPage: Bool = false, recentPages: [StandaloneChatPage], fullPages: [ChatPage]
    ) -> String? {
        var sections: [String] = []
        if let current {
            var header = ["Playhouse chat page metadata, not part of the user's message. This standalone chat is split into titled pages, and each page is its own conversation. This session has not loaded any page's turns."]
            header.append("Current page: \(chatPageLabel(current.page))")
            if let excerpt = latestExchange(of: current) {
                header.append("Its latest exchange, shortened:\n\(excerpt)")
            }
            if !recentPages.isEmpty {
                header.append("Recent pages, newest first:\n" + recentPages.map { "- \(chatPageLabel($0))" }.joined(separator: "\n"))
            }
            if currentIsUserNewPage {
                header.append("The user started this new page for their message, so treat it as a new topic rather than a continuation of the previous page. Name the page in this turn's close-turn with --continues false --new-title \"<short title>\"; Playhouse gives this page that title instead of opening another one. You can still read an earlier page with chat page read <page-id> when the message asks about it.")
            } else {
                header.append("If the user's message continues the current page or a recent page and this excerpt is not enough, run chat page read <page-id> to load that page before answering. Otherwise do not load any page.")
            }
            sections.append(header.joined(separator: "\n\n"))
        }
        // Attached pages share one transcript budget, so several never outgrow a single page.
        let pageLimit = characterLimit / max(fullPages.count, 1)
        let full = fullPages.compactMap { page -> String? in
            transcript(messages: page.messages, limit: pageLimit).map { "Playhouse page \(chatPageLabel(page.page)):\n\n\($0)" }
        }
        if !full.isEmpty {
            let preamble = current == nil ? chatPagePreamble : "Pages the user attached to this turn, in full:"
            sections.append(([preamble] + full).joined(separator: "\n\n"))
        }
        guard !sections.isEmpty else { return nil }
        return """
        \(openTag)
        \(sections.joined(separator: "\n\n"))
        \(closeTag)
        """
    }

    private static func chatPageLabel(_ page: StandaloneChatPage) -> String {
        let count = page.messageCount == 1 ? "1 message" : "\(page.messageCount) messages"
        return "\"\(page.title)\" (id: \(page.id), \(count))"
    }

    /// The page's last user message and the last reply after it, each cut to the excerpt limit.
    private static func latestExchange(of page: ChatPage) -> String? {
        let visible = page.messages.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let questionIndex = visible.lastIndex(where: { $0.role == .user }) else { return nil }
        let exchange = [visible[questionIndex]] + (visible[(questionIndex + 1)...].last(where: { $0.role == .assistant }).map { [$0] } ?? [])
        return exchange.map { message in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortened = text.count > chatPageExcerptCharacterLimit
                ? String(text.prefix(chatPageExcerptCharacterLimit)) + " […]"
                : text
            let speaker = message.role == .user ? "User" : (message.provider ?? .codex).displayName
            return "\(speaker): \(shortened)"
        }.joined(separator: "\n\n")
    }

    /// The visible turns as `Speaker: text` lines, newest kept when they exceed the limit.
    package static func transcript(messages: [ConversationMessage], limit: Int = characterLimit) -> String? {
        // A turn whose answer was only recorded as commentary still hands off its
        // last commentary, so a misclassified answer is never silently dropped.
        let answeredTurns = Set(messages.compactMap { $0.role == .assistant && $0.phase != "commentary" ? $0.turnID : nil })
        let lastCommentaryIDs = Set(Dictionary(
            messages.compactMap { message in
                message.phase == "commentary" ? message.turnID.map { ($0, message.id) } : nil
            },
            uniquingKeysWith: { _, last in last }
        ).filter { !answeredTurns.contains($0.key) }.values)
        let lines = messages.compactMap { message -> String? in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, message.phase != "commentary" || lastCommentaryIDs.contains(message.id) else { return nil }
            let speaker = message.role == .user ? "User" : (message.provider ?? .codex).displayName
            return "\(speaker): \(text)"
        }
        guard !lines.isEmpty else { return nil }
        var transcript = lines.joined(separator: "\n\n")
        if transcript.count > limit {
            transcript = "[Earlier turns omitted]\n\n" + String(transcript.suffix(limit))
        }
        return transcript
    }

    package static func prompt(_ text: String, context: String?) -> String {
        guard let context else { return text }
        return text.isEmpty ? context : "\(context)\n\n\(text)"
    }

    /// Removes leading Playhouse context that a native transcript stored with the prompt.
    package static func stripContext(from text: String) -> String {
        stripPrefix(from: stripHandoff(from: text), open: todoOpenTag, end: todoCloseTag)
    }

    /// A recovered session replaces its handoff, keeping other current-turn context.
    package static func stripHandoff(from text: String) -> String {
        stripPrefix(from: text, open: openTag, end: closeTag)
    }

    private static func stripPrefix(from text: String, open: String, end: String) -> String {
        guard text.hasPrefix(open), let close = text.range(of: end) else { return text }
        return String(text[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
