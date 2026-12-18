/// 空间库家族 A（Drift 表类对应的结构）：内容、文档、笔记、待办、标签、链接、附件、任务节点。
const List<String> spaceContentSchema = <String>[
  '''
CREATE TABLE IF NOT EXISTS content_rows (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,
  title TEXT NOT NULL DEFAULT '',
  parent_id TEXT,
  order_index INTEGER NOT NULL DEFAULT 0,
  icon TEXT,
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL,
  deleted_at INTEGER,
  metadata_json TEXT NOT NULL DEFAULT '{}' CHECK(json_valid(metadata_json))
)''',
  '''
CREATE INDEX IF NOT EXISTS content_kind_updated_idx
  ON content_rows(kind, deleted_at, updated_ms DESC)''',
  '''
CREATE INDEX IF NOT EXISTS content_parent_idx
  ON content_rows(parent_id, order_index)''',
  '''
CREATE TABLE IF NOT EXISTS content_body_rows (
  content_id TEXT PRIMARY KEY REFERENCES content_rows(id) ON DELETE CASCADE,
  body TEXT NOT NULL DEFAULT '',
  format TEXT NOT NULL DEFAULT 'markdown',
  updated_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS document_rows (
  id TEXT PRIMARY KEY REFERENCES content_rows(id) ON DELETE CASCADE,
  cover_file_id TEXT
)''',
  '''
CREATE TABLE IF NOT EXISTS todo_rows (
  id TEXT PRIMARY KEY,
  project_id TEXT NOT NULL,
  parent_id TEXT,
  order_index INTEGER NOT NULL DEFAULT 0,
  title TEXT NOT NULL DEFAULT '',
  completed INTEGER NOT NULL DEFAULT 0 CHECK(completed IN (0,1)),
  metadata_json TEXT NOT NULL DEFAULT '{}' CHECK(json_valid(metadata_json)),
  created_ms INTEGER NOT NULL DEFAULT 0,
  updated_ms INTEGER NOT NULL DEFAULT 0,
  deleted_at INTEGER
)''',
  '''
CREATE INDEX IF NOT EXISTS todo_tree_idx
  ON todo_rows(project_id, parent_id, order_index)''',
  '''
CREATE INDEX IF NOT EXISTS todo_active_count_idx
  ON todo_rows(completed, metadata_json)
  WHERE deleted_at IS NULL AND completed = 0''',
  '''
CREATE TABLE IF NOT EXISTS tags (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL UNIQUE,
  color TEXT,
  created_ms INTEGER NOT NULL,
  metadata_json TEXT NOT NULL DEFAULT '{}'
)''',
  '''
CREATE TABLE IF NOT EXISTS entity_tags (
  entity_id TEXT NOT NULL,
  tag_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(entity_id, tag_id)
)''',
  '''
CREATE TABLE IF NOT EXISTS links (
  source_id TEXT NOT NULL,
  target_id TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'reference',
  label TEXT,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(source_id, target_id, kind)
)''',
  '''
CREATE INDEX IF NOT EXISTS links_target_idx ON links(target_id, kind)''',
  '''
CREATE TABLE IF NOT EXISTS link_sets (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  description TEXT,
  created_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS todo_activity_rows (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  todo_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  action TEXT NOT NULL,
  payload TEXT NOT NULL DEFAULT '{}'
)''',
  '''
CREATE TRIGGER IF NOT EXISTS todo_created_activity AFTER INSERT ON todo_rows
BEGIN
  INSERT INTO todo_activity_rows(todo_id,created_ms,action,payload)
  VALUES (NEW.id,NEW.created_ms,'创建待办',json_object('title',NEW.title));
END''',
  '''
CREATE TRIGGER IF NOT EXISTS todo_updated_activity AFTER UPDATE ON todo_rows
-- 跳过无实质变化的更新：重排时逐个回写 order_index、批量补写相同字段
-- 不应在活动记录里留下噪声；标题、完成态、项目、父级、排序或删除态变化仍会记录。
WHEN NOT (
  OLD.title IS NEW.title AND
  OLD.completed IS NEW.completed AND
  OLD.project_id IS NEW.project_id AND
  OLD.parent_id IS NEW.parent_id AND
  OLD.order_index IS NEW.order_index AND
  OLD.deleted_at IS NEW.deleted_at
)
BEGIN
  INSERT INTO todo_activity_rows(todo_id,created_ms,action,payload)
  VALUES (NEW.id,NEW.updated_ms,
    CASE WHEN OLD.deleted_at IS NULL AND NEW.deleted_at IS NOT NULL THEN '删除待办'
         WHEN OLD.deleted_at IS NOT NULL AND NEW.deleted_at IS NULL THEN '恢复待办'
         WHEN OLD.completed != NEW.completed THEN CASE WHEN NEW.completed=1 THEN '完成待办' ELSE '重新打开待办' END
         WHEN OLD.title != NEW.title THEN '更新标题'
         WHEN OLD.project_id != NEW.project_id OR OLD.parent_id != NEW.parent_id THEN '移动待办'
         ELSE '更新待办' END,
    json_object('title',NEW.title,'previousTitle',OLD.title,'projectId',NEW.project_id,'parentId',NEW.parent_id,'orderIndex',NEW.order_index));
END''',
  '''
CREATE TABLE IF NOT EXISTS link_set_members (
  set_id TEXT NOT NULL REFERENCES link_sets(id) ON DELETE CASCADE,
  content_id TEXT NOT NULL REFERENCES content_rows(id) ON DELETE CASCADE,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(set_id, content_id)
)''',
  '''
CREATE TABLE IF NOT EXISTS recent_content_rows (
  content_id TEXT PRIMARY KEY REFERENCES content_rows(id) ON DELETE CASCADE,
  opened_ms INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS file_objects (
  id TEXT PRIMARY KEY,
  created_at INTEGER NOT NULL,
  deleted_at INTEGER,
  local_path TEXT,
  mime_type TEXT,
  byte_size INTEGER,
  sha256 TEXT,
  payload TEXT NOT NULL DEFAULT '{}'
)''',
  '''
CREATE TABLE IF NOT EXISTS file_usages (
  file_id TEXT NOT NULL,
  entity_type TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  PRIMARY KEY(file_id, entity_type, entity_id)
)''',
  '''
CREATE INDEX IF NOT EXISTS file_usage_entity_idx ON file_usages(entity_type, entity_id)''',
  '''
CREATE TABLE IF NOT EXISTS task_node_notes (
  task_node_id TEXT NOT NULL,
  note_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(task_node_id, note_id)
)''',
  '''
CREATE TABLE IF NOT EXISTS task_node_links (
  task_node_id TEXT NOT NULL,
  link_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(task_node_id, link_id)
)''',
  '''
CREATE TABLE IF NOT EXISTS task_node_files (
  task_node_id TEXT NOT NULL,
  file_id TEXT NOT NULL,
  created_ms INTEGER NOT NULL,
  PRIMARY KEY(task_node_id, file_id)
)''',
  '''
CREATE TABLE IF NOT EXISTS task_node_issues (
  id TEXT PRIMARY KEY,
  task_node_id TEXT NOT NULL,
  message TEXT NOT NULL,
  severity TEXT NOT NULL DEFAULT 'error',
  created_ms INTEGER NOT NULL,
  updated_ms INTEGER NOT NULL DEFAULT 0,
  deleted_at INTEGER
)''',
  '''
CREATE INDEX IF NOT EXISTS task_node_issue_lookup_idx
  ON task_node_issues(task_node_id, deleted_at, updated_ms DESC)''',
];
