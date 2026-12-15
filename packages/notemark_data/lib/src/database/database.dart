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

  static const int spaceSchemaVersion = 7;

  static NotemarkDatabase openSpace(String filePath) {
    final NotemarkDatabase database = open(
      filePath,
      schema: spaceSchema,
      schemaVersion: spaceSchemaVersion,
    );
    database._ensureColumns();
    return database;
  }

  /// AI 设置库：助手偏好与供应商档案。
  static NotemarkDatabase openAiSettings(String filePath) => open(
    filePath,
    schema: settingsSchema,
    schemaVersion: settingsSchemaVersion,
  );

  /// 空间 AI 库：会话、消息、记忆、项目、团队与目标。
  static NotemarkDatabase openAiSpace(String filePath) {
    final NotemarkDatabase database = open(
      filePath,
      schema: aiSpaceSchema,
      schemaVersion: spaceSchemaVersion,
    );
    database._ensureColumns();
    return database;
  }

  /// 把团队表新增列补到已存在的库上；表不存在时跳过。
  void _ensureColumns() {
    _ensureColumn(
      'team_messages',
      'attachment_ids',
      "TEXT NOT NULL DEFAULT '[]'",
    );
    _ensureColumn('team_tasks', 'write_scopes', "TEXT NOT NULL DEFAULT '[]'");
  }

  /// 补齐新增列：老库升级时不重建已有表，需要显式 ALTER。
  void _ensureColumn(String table, String column, String definition) {
    final ResultSet columns = _database.select('PRAGMA table_info($table)');
    if (columns.isEmpty) return;
    final bool exists = columns.any((Row row) => row['name'] == column);
    if (exists) return;
    _database.execute('ALTER TABLE $table ADD COLUMN $column $definition');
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
