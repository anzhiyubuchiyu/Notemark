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
