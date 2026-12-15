import 'dart:io';

import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {

  Directory createRoot() {
    final Directory root = createTempDataRoot();
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上句柄释放偶有滞后。
      }
    });
    return root;
  }

  test('偏好仓储按 key 读写、覆盖与删除，重开库后仍在', () async {
    final Directory root = createRoot();
    final String file = p.join(root.path, 'settings.db');
    final NotemarkDatabase database = NotemarkDatabase.openSettings(file);
    final SqliteAssistantPreferencesRepository repository =
        SqliteAssistantPreferencesRepository(database);

    expect(await repository.read('ai.providers'), isNull);
    await repository.write('ai.providers', '{"activeId":"custom"}');
    await repository.write('ai.system.prompt', '自定义提示词');
    expect(await repository.read('ai.providers'), '{"activeId":"custom"}');
    expect(await repository.read('ai.system.prompt'), '自定义提示词');

    await repository.write('ai.providers', '{"activeId":"gpt"}');
    expect(await repository.read('ai.providers'), '{"activeId":"gpt"}');

    await repository.delete('ai.system.prompt');
    expect(await repository.read('ai.system.prompt'), isNull);
    database.close();

    final NotemarkDatabase reopened = NotemarkDatabase.openSettings(file);
    addTearDown(reopened.close);
    final SqliteAssistantPreferencesRepository reopenedRepository =
        SqliteAssistantPreferencesRepository(reopened);
    expect(await reopenedRepository.read('ai.providers'), '{"activeId":"gpt"}');
  });

  test('旧版设置库升级到新版本时补齐偏好表且保留旧数据', () async {
    final Directory root = createRoot();
    final String file = p.join(root.path, 'settings.db');

    final Database legacy = sqlite3.open(file);
    legacy.execute('''
CREATE TABLE user_settings_records (
  sequence INTEGER PRIMARY KEY AUTOINCREMENT,
  kind TEXT NOT NULL,
  id TEXT NOT NULL,
  ordinal INTEGER NOT NULL,
  name TEXT NOT NULL,
  payload TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  UNIQUE(kind, id)
)''');
    legacy.execute('''
CREATE TABLE vault (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  version INTEGER NOT NULL,
  nonce BLOB NOT NULL,
  sealed BLOB NOT NULL
)''');
    legacy.execute(
      'INSERT INTO user_settings_records(kind, id, ordinal, name, payload, size_bytes) '
      "VALUES ('app','settings',0,'app-settings','{}',2)",
    );
    legacy.execute('PRAGMA user_version = 1');
    legacy.close();

    final NotemarkDatabase database = NotemarkDatabase.openSettings(file);
    addTearDown(database.close);
    expect(
      database.select('PRAGMA user_version').first.columnAt(0),
      settingsSchemaVersion,
    );
    final Set<String> tables = database
        .select("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((dynamic row) => row['name'] as String)
        .toSet();
    expect(tables, contains('assistant_preferences'));
    expect(tables, contains('user_settings_records'));
    expect(tables, contains('vault'));
    expect(
      database
          .select(
            "SELECT payload FROM user_settings_records WHERE kind='app' AND id='settings'",
          )
          .first['payload'],
      '{}',
      reason: '升级不重建旧表、不丢旧数据',
    );

    final SqliteAssistantPreferencesRepository repository =
        SqliteAssistantPreferencesRepository(database);
    await repository.write('ai.providers', '{"activeId":"custom"}');
    expect(await repository.read('ai.providers'), '{"activeId":"custom"}');
  });
}
