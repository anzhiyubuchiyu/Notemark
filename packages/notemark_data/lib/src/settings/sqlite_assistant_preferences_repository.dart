import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 助手偏好仓储：`assistant_preferences` 键值表。
///
/// 只保存非密钥配置（供应商模型参数、当前使用、系统提示词等）；
/// 密钥与供应商 baseUrl 由安全存储保存。
class SqliteAssistantPreferencesRepository implements AssistantPreferencesPort {
  SqliteAssistantPreferencesRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<String?> read(String key) async {
    final rows = _database.select(
      'SELECT payload FROM assistant_preferences WHERE preference_key = ?',
      <Object?>[key],
    );
    if (rows.isEmpty) {
      return null;
    }
    final Object? payload = rows.first['payload'];
    return payload is String ? payload : null;
  }

  @override
  Future<void> write(String key, String value) async {
    _database.execute(
      'INSERT INTO assistant_preferences(preference_key, payload) VALUES (?,?) '
      'ON CONFLICT(preference_key) DO UPDATE SET payload = excluded.payload',
      <Object?>[key, value],
    );
  }

  @override
  Future<void> delete(String key) async {
    _database.execute(
      'DELETE FROM assistant_preferences WHERE preference_key = ?',
      <Object?>[key],
    );
  }
}
