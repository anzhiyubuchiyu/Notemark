import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 设置仓储：`user_settings_records` 单条记录（kind=app）。
class SqliteAppSettingsRepository implements AppSettingsRepository {
  SqliteAppSettingsRepository(this._database);

  final NotemarkDatabase _database;

  static const String _kind = 'app';
  static const String _id = 'settings';

  @override
  Future<AppSettings> load() async {
    final rows = _database.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_kind, _id],
    );
    if (rows.isEmpty) {
      return const AppSettings();
    }
    final Object? payload = rows.first['payload'];
    if (payload is! String || payload.isEmpty) {
      return const AppSettings();
    }
    final Object? decoded = jsonDecode(payload);
    return decoded is Map<String, dynamic>
        ? AppSettings.fromJson(decoded)
        : const AppSettings();
  }

  @override
  Future<void> save(AppSettings settings) async {
    final String payload = jsonEncode(settings.toJson());
    _database.transaction(() {
      _database.execute(
        'INSERT INTO user_settings_records(kind, id, ordinal, name, payload, size_bytes) '
        'VALUES (?,?,?,?,?,?) '
        'ON CONFLICT(kind, id) DO UPDATE SET payload = excluded.payload, '
        'size_bytes = excluded.size_bytes, name = excluded.name',
        <Object?>[_kind, _id, 0, 'app-settings', payload, payload.length],
      );
    });
  }
}
