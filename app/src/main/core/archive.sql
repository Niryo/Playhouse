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
