CREATE TABLE IF NOT EXISTS chat_pages (
    id TEXT PRIMARY KEY,
    chat_id TEXT NOT NULL,
    title TEXT NOT NULL,
    summary TEXT,
    created_at TEXT NOT NULL,
    closed_at TEXT,
    provider TEXT NOT NULL,
    provider_session_id TEXT,
    message_count INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS chat_messages (
    id TEXT PRIMARY KEY,
    page_id TEXT NOT NULL REFERENCES chat_pages(id),
    turn_id TEXT NOT NULL,
    role TEXT NOT NULL,
    text TEXT NOT NULL,
    created_at TEXT NOT NULL,
    timeline_order INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS chat_messages_page_idx ON chat_messages(page_id, timeline_order);
CREATE INDEX IF NOT EXISTS chat_pages_chat_created_idx ON chat_pages(chat_id, created_at);
CREATE TABLE IF NOT EXISTS chat_meta (
    chat_id TEXT PRIMARY KEY,
    signal_sequence INTEGER NOT NULL DEFAULT 0,
    last_turn_missed_signal INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS chat_pending_fallback (
    chat_id TEXT PRIMARY KEY,
    page_id TEXT NOT NULL,
    turn_id TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_turn_signals (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    chat_id TEXT NOT NULL,
    page_id TEXT NOT NULL,
    recorded_at TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS chat_turn_signals_time_idx ON chat_turn_signals(chat_id, recorded_at);
CREATE INDEX IF NOT EXISTS chat_messages_turn_idx ON chat_messages(turn_id);
CREATE TABLE IF NOT EXISTS chat_inflight_turn (
    chat_id TEXT PRIMARY KEY,
    started_at TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_user_new_page (
    chat_id TEXT PRIMARY KEY,
    page_id TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_archive_migrations (version INTEGER PRIMARY KEY);
CREATE VIRTUAL TABLE IF NOT EXISTS chat_pages_fts USING fts5(
    title, summary, content='chat_pages', content_rowid='rowid', tokenize='porter unicode61'
);
CREATE VIRTUAL TABLE IF NOT EXISTS chat_messages_fts USING fts5(
    text, content='chat_messages', content_rowid='rowid', tokenize='porter unicode61'
);
