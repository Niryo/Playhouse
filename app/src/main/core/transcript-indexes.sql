CREATE INDEX IF NOT EXISTS conversation_messages_order ON conversation_messages(task_id, seq);
CREATE INDEX IF NOT EXISTS conversation_activities_order ON conversation_activities(task_id, seq);
CREATE INDEX IF NOT EXISTS conversation_messages_unordered ON conversation_messages(task_id) WHERE seq IS NULL;
CREATE INDEX IF NOT EXISTS conversation_activities_unordered ON conversation_activities(task_id) WHERE seq IS NULL;
CREATE INDEX IF NOT EXISTS conversation_activities_compactions ON conversation_activities(task_id, seq) WHERE is_compaction = 1;
CREATE INDEX IF NOT EXISTS conversation_activities_active_compactions
    ON conversation_activities(task_id, turn_id) WHERE is_compaction = 1 AND lower(json_extract(payload, '$.status')) IN ('inprogress', 'running');
CREATE INDEX IF NOT EXISTS conversation_activities_turn ON conversation_activities(task_id, turn_id, position, seq, id);
CREATE INDEX IF NOT EXISTS conversation_activities_agents ON conversation_activities(task_id, turn_id, position) WHERE json_extract(payload, '$.childThreadID') IS NOT NULL;
CREATE INDEX IF NOT EXISTS conversation_activities_calls
    ON conversation_activities(task_id, json_extract(payload, '$.afterMessageID'), seq, turn_id, id) WHERE is_compaction = 0 AND json_extract(payload, '$.childThreadID') IS NULL AND json_extract(payload, '$.afterMessageID') IS NOT NULL;
