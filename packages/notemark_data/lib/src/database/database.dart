import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import 'schema.dart';
import 'schema_registry.dart';

/// SQLite 连接封装。空间库、注册表库、设置库均由此打开。
class NotemarkDatabase {
  NotemarkDatabase._(this._database, this.filePath);

  final Database _database;
  final String filePath;

  Database get raw => _database;

  bool get isOpen => _database.userVersion >= 0;

  static NotemarkDatabase open(
    String filePath, {
    List<String> schema = const <String>[],
    int schemaVersion = 1,
  }) {
    final Directory directory = Directory(p.dirname(filePath));
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final Database database = sqlite3.open(filePath);
    database.execute('PRAGMA foreign_keys = ON');
    database.execute('PRAGMA journal_mode = WAL');
    database.execute('PRAGMA busy_timeout = 5000');
    final int currentVersion = _readUserVersion(database);
    if (currentVersion < schemaVersion) {
      database.execute('BEGIN IMMEDIATE');
      try {
        for (final String statement in schema) {
          database.execute(statement);
        }
        if (schemaVersion == spaceSchemaVersion) {
          _upgradeContentSpace(database, currentVersion);
          _upgradeSpaceServices(database, currentVersion);
        }
        database.execute('COMMIT');
        database.execute('PRAGMA user_version = $schemaVersion');
      } catch (error) {
        database.execute('ROLLBACK');
        database.close();
        rethrow;
      }
    }
    return NotemarkDatabase._(database, filePath);
  }

  static NotemarkDatabase openRegistry(String filePath) =>
      open(filePath, schema: registrySchema, schemaVersion: 1);

  static NotemarkDatabase openSettings(String filePath) => open(
    filePath,
    schema: settingsSchema,
    schemaVersion: settingsSchemaVersion,
  );

  static const int spaceSchemaVersion = 9;

  /// 已存在库的增量结构升级：版本 7 → 8 重建待办活动触发器。
  ///
  /// `CREATE TRIGGER IF NOT EXISTS` 不会替换旧触发器，所以需要在建表后
  /// 显式删旧建新，让旧库也跳过无实质变化的更新记录。
  static void _upgradeSpace(Database database, int fromVersion) {
    if (fromVersion < 8) {
      database.execute('DROP TRIGGER IF EXISTS todo_updated_activity');
      for (final String statement in spaceSchema) {
        if (statement.contains('todo_updated_activity')) {
          database.execute(statement);
        }
      }
    }
  }

  /// 空间服务表升级：版本 < 9 为已有消息回填全文与子串检索索引。
  static void _upgradeSpaceServices(Database database, int fromVersion) {
    if (fromVersion < 9) {
      final bool hasMessages = database
          .select(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='messages'",
          )
          .isNotEmpty;
      if (hasMessages) {
        database.execute("INSERT INTO messages_fts(messages_fts) VALUES('rebuild')");
        database.execute(
          "INSERT INTO messages_fts_trigram(messages_fts_trigram) VALUES('rebuild')",
        );
      }
    }
  }

  /// 空间库（内容库与 AI 库）按同一版本号建库；只有内容库带待办表。
  static void _upgradeContentSpace(Database database, int fromVersion) {
    final bool hasTodoRows = database
        .select(
          "SELECT 1 FROM sqlite_master WHERE type='table' AND name='todo_rows'",
        )
        .isNotEmpty;
    if (hasTodoRows) _upgradeSpace(database, fromVersion);
  }

  static NotemarkDatabase openSpace(String filePath) {
    return open(
      filePath,
      schema: spaceSchema,
      schemaVersion: spaceSchemaVersion,
    );
  }

  /// AI 设置库：助手偏好与供应商档案。
  static NotemarkDatabase openAiSettings(String filePath) => open(
    filePath,
    schema: settingsSchema,
    schemaVersion: settingsSchemaVersion,
  );

  /// 空间 AI 库：会话、消息、记忆、项目、团队与目标。
  static NotemarkDatabase openAiSpace(String filePath) {
    return open(
      filePath,
      schema: aiSpaceSchema,
      schemaVersion: spaceSchemaVersion,
    );
  }

  static int _readUserVersion(Database database) {
    final ResultSet result = database.select('PRAGMA user_version');
    if (result.isEmpty) {
      return 0;
    }
    final Object? value = result.first.columnAt(0);
    return value is int ? value : 0;
  }

  ResultSet select(
    String sql, [
    List<Object?> parameters = const <Object?>[],
  ]) => _database.select(sql, parameters);

  void execute(String sql, [List<Object?> parameters = const <Object?>[]]) =>
      _database.execute(sql, parameters);

  T transaction<T>(T Function() action) {
    _database.execute('BEGIN IMMEDIATE');
    try {
      final T result = action();
      _database.execute('COMMIT');
      return result;
    } catch (error) {
      _database.execute('ROLLBACK');
      rethrow;
    }
  }

  /// 清理数据库空闲页：先开安全删除，再 VACUUM 收缩并覆写已删内容。
  ///
  /// 只在没有未决事务时调用。失败时抛出，由调用方决定是否重试。
  void vacuum() {
    _database.execute('PRAGMA secure_delete = ON');
    _database.execute('VACUUM');
  }

  void close() {
    _database.close();
  }

  /// 完整性校验：返回非空表示存在问题。
  List<String> quickCheck() {
    final ResultSet result = _database.select('PRAGMA quick_check');
    return <String>[
      for (final Row row in result) row.columnAt(0)?.toString() ?? '',
    ].where((String line) => line != 'ok').toList(growable: false);
  }
}
