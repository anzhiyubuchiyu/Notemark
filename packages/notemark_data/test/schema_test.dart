import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:notemark_data/notemark_data.dart';

import 'sqlite_test_env.dart';

void main() {

  test('空间库建库包含两族表与全部关键索引', () {
    final Directory root = createTempDataRoot();
    addTearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });
    final NotemarkDatabase database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(database.close);

    final List<String> tables = database
        .select("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
        .map((dynamic row) => row['name'] as String)
        .toList();
    for (final String table in <String>[
      'content_rows',
      'content_body_rows',
      'todo_rows',
      'tags',
      'links',
      'conversations',
      'messages',
      'turn_previews',
      'learning_objects',
      'learning_records',
    ]) {
      expect(tables, contains(table), reason: '缺少表 $table');
    }

    final List<String> indexes = database
        .select("SELECT name FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'")
        .map((dynamic row) => row['name'] as String)
        .toList();
    for (final String index in <String>[
      'todo_active_count_idx',

      'task_node_issue_lookup_idx',
      'learning_feed_idx',
    ]) {
      expect(indexes, contains(index), reason: '缺少索引 $index');
    }
    expect(database.quickCheck(), isEmpty);
  });

  test('部分索引条件保留', () {
    final Directory root = createTempDataRoot();
    addTearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });
    final NotemarkDatabase database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(database.close);
    final rows = database.select(
      "SELECT sql FROM sqlite_master WHERE type = 'index' AND name = 'todo_active_count_idx'",
    );
    expect(rows.first['sql'] as String, contains('WHERE deleted_at IS NULL AND completed = 0'));
  });

  test('注册表与设置库可独立打开', () {
    final Directory root = createTempDataRoot();
    addTearDown(() {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    });
    final NotemarkDatabase registry = NotemarkDatabase.openRegistry(p.join(root.path, 'registry.db'));
    final NotemarkDatabase settings = NotemarkDatabase.openSettings(p.join(root.path, 'settings.db'));
    addTearDown(registry.close);
    addTearDown(settings.close);
    expect(
      registry.select("SELECT name FROM sqlite_master WHERE type='table'").map((dynamic r) => r['name']),
      contains('registry_spaces'),
    );
    expect(
      settings.select("SELECT name FROM sqlite_master WHERE type='table'").map((dynamic r) => r['name']),
      contains('user_settings_records'),
    );
  });
}