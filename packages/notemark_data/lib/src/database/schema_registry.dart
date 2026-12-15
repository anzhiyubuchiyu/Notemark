/// 全局空间注册表 Schema（registry.db）。
const List<String> registrySchema = <String>[
  '''
CREATE TABLE IF NOT EXISTS registry_spaces (
  ordinal INTEGER PRIMARY KEY AUTOINCREMENT,
  id TEXT NOT NULL UNIQUE,
  normalized_path TEXT NOT NULL UNIQUE,
  payload TEXT NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS registry_meta (
  id INTEGER PRIMARY KEY CHECK(id=1),
  revision INTEGER NOT NULL,
  active_id TEXT
)''',
];

/// 全局设置与凭据库 Schema（user-settings.db）。
///
/// `assistant_preferences` 存助手的非密钥键值配置（供应商参数、系统提示词）；
/// 版本 2 起创建，旧库打开时按 [settingsSchemaVersion] 补齐。
const List<String> settingsSchema = <String>[
  '''
CREATE TABLE IF NOT EXISTS user_settings_records (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  name TEXT NOT NULL,
  payload TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  UNIQUE(kind, id)
)''',
  '''
CREATE INDEX IF NOT EXISTS user_settings_page
  ON user_settings_records(kind, ordinal, sequence)''',
  '''
CREATE TABLE IF NOT EXISTS vault (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  version INTEGER NOT NULL,
  nonce BLOB NOT NULL,
  sealed BLOB NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS assistant_preferences (
  preference_key TEXT PRIMARY KEY,
  payload TEXT NOT NULL
)''',
];

/// 设置库 Schema 版本；新增表或索引时递增。
const int settingsSchemaVersion = 2;
