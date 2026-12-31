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
