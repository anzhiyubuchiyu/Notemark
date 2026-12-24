/// 空间库家族 B：AI 会话、任务执行、学习/记忆、内容历史。
const List<String> spaceServicesSchema = <String>[
  // ── AI 会话 ──────────────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS conversations (
  id TEXT PRIMARY KEY,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS messages (
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  position INTEGER NOT NULL,
  payload TEXT NOT NULL,
  PRIMARY KEY (conversation_id, position)
)''',
  // ── 消息全文与子串检索索引（外部内容视图 + 触发器同步） ──────────────
  // tool 正文仅索引前 8192 字符，避免大体积机器输出撑大索引；不索引 reasoning 等私有字段。
  '''
CREATE VIEW IF NOT EXISTS messages_fts_src AS
SELECT
  rowid AS id,
  CASE
    WHEN json_valid(payload) AND json_extract(payload, '\$.role') = 'tool'
      THEN substr(COALESCE(json_extract(payload, '\$.content'), ''), 1, 8192)
    WHEN json_valid(payload)
      THEN COALESCE(json_extract(payload, '\$.content'), '')
    ELSE ''
  END AS content,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolName'), '') ELSE '' END AS tool_name,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolCalls'), '') ELSE '' END AS tool_calls
FROM messages''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
  content,
  tool_name,
  tool_calls,
  content='messages_fts_src',
  content_rowid='id',
  tokenize='unicode61 remove_diacritics 2'
)''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_insert AFTER INSERT ON messages
BEGIN
  INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
  VALUES (
    new.rowid,
    CASE
      WHEN json_valid(new.payload) AND json_extract(new.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(new.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(new.payload)
        THEN COALESCE(json_extract(new.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_delete AFTER DELETE ON messages
BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
  VALUES (
    'delete',
    old.rowid,
    CASE
      WHEN json_valid(old.payload) AND json_extract(old.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(old.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(old.payload)
        THEN COALESCE(json_extract(old.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_update AFTER UPDATE ON messages
BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, content, tool_name, tool_calls)
  VALUES (
    'delete',
    old.rowid,
    CASE
      WHEN json_valid(old.payload) AND json_extract(old.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(old.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(old.payload)
        THEN COALESCE(json_extract(old.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(old.payload) THEN COALESCE(json_extract(old.payload, '\$.toolCalls'), '') ELSE '' END
  );
  INSERT INTO messages_fts(rowid, content, tool_name, tool_calls)
  VALUES (
    new.rowid,
    CASE
      WHEN json_valid(new.payload) AND json_extract(new.payload, '\$.role') = 'tool'
        THEN substr(COALESCE(json_extract(new.payload, '\$.content'), ''), 1, 8192)
      WHEN json_valid(new.payload)
        THEN COALESCE(json_extract(new.payload, '\$.content'), '')
      ELSE ''
    END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolName'), '') ELSE '' END,
    CASE WHEN json_valid(new.payload) THEN COALESCE(json_extract(new.payload, '\$.toolCalls'), '') ELSE '' END
  );
END''',
  // trigram 仅覆盖非 tool、非内部代理（--sub-- / team:）消息且排除 toolCalls JSON，用于中文与子串检索。
  '''
CREATE VIEW IF NOT EXISTS messages_fts_trigram_src AS
SELECT
  rowid AS id,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.content'), '') ELSE '' END AS content,
  CASE WHEN json_valid(payload) THEN COALESCE(json_extract(payload, '\$.toolName'), '') ELSE '' END AS tool_name
FROM messages
WHERE json_valid(payload)
  AND COALESCE(json_extract(payload, '\$.role'), '') != 'tool'
  AND instr(conversation_id, '--sub--') = 0
  AND conversation_id NOT LIKE 'team:%' ''',
  '''
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts_trigram USING fts5(
  content,
  tool_name,
  content='messages_fts_trigram_src',
  content_rowid='id',
  tokenize='trigram'
)''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_insert AFTER INSERT ON messages
WHEN json_valid(new.payload)
  AND COALESCE(json_extract(new.payload, '\$.role'), '') != 'tool'
  AND instr(new.conversation_id, '--sub--') = 0
  AND new.conversation_id NOT LIKE 'team:%'
BEGIN
  INSERT INTO messages_fts_trigram(rowid, content, tool_name)
  VALUES (
    new.rowid,
    COALESCE(json_extract(new.payload, '\$.content'), ''),
    COALESCE(json_extract(new.payload, '\$.toolName'), '')
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_delete AFTER DELETE ON messages
WHEN json_valid(old.payload)
  AND COALESCE(json_extract(old.payload, '\$.role'), '') != 'tool'
  AND instr(old.conversation_id, '--sub--') = 0
  AND old.conversation_id NOT LIKE 'team:%'
BEGIN
  INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name)
  VALUES (
    'delete',
    old.rowid,
    COALESCE(json_extract(old.payload, '\$.content'), ''),
    COALESCE(json_extract(old.payload, '\$.toolName'), '')
  );
END''',
  '''
CREATE TRIGGER IF NOT EXISTS messages_fts_trigram_update AFTER UPDATE ON messages
BEGIN
  INSERT INTO messages_fts_trigram(messages_fts_trigram, rowid, content, tool_name)
  SELECT
    'delete',
    old.rowid,
    COALESCE(json_extract(old.payload, '\$.content'), ''),
    COALESCE(json_extract(old.payload, '\$.toolName'), '')
  WHERE json_valid(old.payload)
    AND COALESCE(json_extract(old.payload, '\$.role'), '') != 'tool'
    AND instr(old.conversation_id, '--sub--') = 0
    AND old.conversation_id NOT LIKE 'team:%';
  INSERT INTO messages_fts_trigram(rowid, content, tool_name)
  SELECT
    new.rowid,
    COALESCE(json_extract(new.payload, '\$.content'), ''),
    COALESCE(json_extract(new.payload, '\$.toolName'), '')
  WHERE json_valid(new.payload)
    AND COALESCE(json_extract(new.payload, '\$.role'), '') != 'tool'
    AND instr(new.conversation_id, '--sub--') = 0
    AND new.conversation_id NOT LIKE 'team:%';
END''',
  '''
CREATE TABLE IF NOT EXISTS turn_previews (
  id TEXT PRIMARY KEY,
  conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
  message_id TEXT NOT NULL,
  source_position INTEGER NOT NULL,
  created_at TEXT NOT NULL,
  module TEXT NOT NULL,
  accepted INTEGER NOT NULL,
  failed INTEGER NOT NULL,
  top_level INTEGER NOT NULL,
  search_text TEXT NOT NULL,
  payload TEXT NOT NULL,
  memory_payload TEXT NOT NULL,
  recent_payload TEXT NOT NULL
)''',
  '''
CREATE INDEX IF NOT EXISTS turn_previews_recent
  ON turn_previews(top_level, created_at DESC, id, accepted, failed)''',
  '''
CREATE TABLE IF NOT EXISTS assistant_agent_runs (
  id TEXT PRIMARY KEY,
  conversation_id TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload))
)''',
  '''
CREATE INDEX IF NOT EXISTS assistant_agent_runs_conversation
  ON assistant_agent_runs(conversation_id)''',
  // ── 记忆（2 表）──────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS learning_objects (
  kind TEXT NOT NULL CHECK(kind IN ('content','collection','author')),
  id TEXT NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload)),
  content_type TEXT NOT NULL DEFAULT '',
  title TEXT NOT NULL DEFAULT '',
  updated_ms INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(kind,id)
)''',
  '''
CREATE INDEX IF NOT EXISTS learning_feed_idx
  ON learning_objects(kind, deleted, updated_ms DESC, id)''',
  '''
CREATE TABLE IF NOT EXISTS learning_records (
  id TEXT PRIMARY KEY,
  content_id TEXT NOT NULL,
  user_id TEXT NOT NULL,
  parent_id TEXT,
  shared INTEGER NOT NULL DEFAULT 0,
  deleted INTEGER NOT NULL DEFAULT 0,
  created_ms INTEGER NOT NULL,
  payload TEXT NOT NULL CHECK(json_valid(payload))
)''',
  '''
CREATE INDEX IF NOT EXISTS learning_records_content_idx
  ON learning_records(content_id, created_ms DESC, id)''',
  // ── 项目（1 表）──────────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS project_rows (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  root_path TEXT NOT NULL DEFAULT '',
  created_ms INTEGER NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0
)''',
  // ── 团队协作（5 表）──────────────────────────────────────────────────
  '''
CREATE TABLE IF NOT EXISTS team_rows (
  id TEXT PRIMARY KEY,
  space_id TEXT NOT NULL,
  project_id TEXT NOT NULL,
  lead_conversation_id TEXT NOT NULL,
  name TEXT NOT NULL,
  status TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_members (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  name TEXT NOT NULL,
  role TEXT NOT NULL,
  duties TEXT NOT NULL DEFAULT '',
  write_scopes TEXT NOT NULL DEFAULT '[]',
  conversation_id TEXT NOT NULL,
  status TEXT NOT NULL CHECK(status IN ('idle', 'busy', 'disabled')),
  last_active_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL,
  error TEXT
)''',
  '''
CREATE TABLE IF NOT EXISTS team_tasks (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  owner_member_id TEXT NOT NULL DEFAULT '',
  created_by TEXT NOT NULL,
  depends_on TEXT NOT NULL DEFAULT '[]',
  write_scopes TEXT NOT NULL DEFAULT '[]',
  status TEXT NOT NULL CHECK(status IN ('pending', 'claimed', 'in_progress', 'blocked', 'submitted', 'completed')),
  notification TEXT NOT NULL DEFAULT 'none' CHECK(notification IN ('none', 'waiting', 'queued')),
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  revision INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_goals (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL,
  revision INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS team_messages (
  id TEXT PRIMARY KEY,
  team_id TEXT NOT NULL,
  from_member_id TEXT NOT NULL,
  to_member_id TEXT NOT NULL,
  body TEXT NOT NULL,
  attachment_ids TEXT NOT NULL DEFAULT '[]',
  kind TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  read_ack_ms INTEGER NOT NULL DEFAULT 0,
  task_id TEXT,
  withdrawn INTEGER NOT NULL DEFAULT 0
)''',
  '''
CREATE INDEX IF NOT EXISTS team_messages_inbox
  ON team_messages(team_id, to_member_id, read_ack_ms, created_ms)''',
  '''
CREATE INDEX IF NOT EXISTS team_messages_pending_task
  ON team_messages(team_id, task_id) WHERE read_ack_ms=0 AND withdrawn=0''',
];
