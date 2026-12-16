import 'package:sqlite3/sqlite3.dart' show Row;
import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 搜索仓储：标题与正文 LIKE 匹配，按更新时间排序。
class SqliteSearchRepository implements SearchRepository {
  SqliteSearchRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<List<ContentSearchHit>> search(
    String query, {
    Set<ContentKind>? kinds,
    int limit = 50,
    bool includeBody = true,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const <ContentSearchHit>[];
    }
    final String pattern = '%${_escapeLike(trimmed)}%';
    final List<String> where = <String>[
      'c.deleted_at IS NULL',
      // 待办附属笔记只在待办内维护，不进入全局搜索。
      'c.kind <> ?',
    ];
    final List<Object?> parameters = <Object?>['todoNote'];
    if (kinds != null && kinds.isNotEmpty) {
      where.add(
        'c.kind IN (${List<String>.filled(kinds.length, '?').join(',')})',
      );
      parameters.addAll(kinds.map((ContentKind kind) => kind.wireName));
    }
    parameters.add(pattern);
    final String bodyCondition = includeBody
        ? "OR b.body LIKE ? ESCAPE '\\'"
        : '';
    if (includeBody) {
      parameters.add(pattern);
    }
    parameters.add(limit);
    // 只为摘要投影富文本里的可读字段，避免把块 ID、样式和路径显示给用户。
    final rows = _database.select(
      'SELECT c.*, CASE WHEN b.format = ? THEN '
      "  (SELECT group_concat(value, ' ') FROM json_tree("
      "    CASE WHEN json_valid(b.body) THEN b.body END, '\$.blocks') "
      "   WHERE type = 'text' AND key IN ('text','code','name','alt','title')) "
      'ELSE b.body END AS body FROM content_rows c '
      'LEFT JOIN content_body_rows b ON b.content_id = c.id '
      'WHERE ${where.join(' AND ')} '
      "AND (c.title LIKE ? ESCAPE '\\' $bodyCondition) "
      'ORDER BY c.updated_ms DESC LIMIT ?',
      <Object?>[ContentFormats.richTextJson, ...parameters],
    );
    return <ContentSearchHit>[for (final Row row in rows) _toHit(row, trimmed)];
  }

  ContentSearchHit _toHit(Row row, String query) {
    final Object? deletedAt = row['deleted_at'];
    final ContentEntity content = ContentEntity(
      id: row['id'] as String,
      kind: ContentKind.fromWire(row['kind'] as String?),
      title: row['title'] as String? ?? '',
      parentId: row['parent_id'] as String?,
      orderIndex: row['order_index'] as int? ?? 0,
      icon: row['icon'] as String?,
      createdMs: row['created_ms'] as int? ?? 0,
      updatedMs: row['updated_ms'] as int? ?? 0,
      deletedAtMs: deletedAt is int ? deletedAt : null,
    );
    final Object? body = row['body'];
    final String text = body is String && body.isNotEmpty
        ? body
        : content.title;
    final String lowerText = text.toLowerCase();
    final String lowerQuery = query.toLowerCase();
    final int matchIndex = lowerText.indexOf(lowerQuery);
    final int start = matchIndex <= 0
        ? 0
        : (matchIndex - 40).clamp(0, text.length);
    final int end = (start + 120).clamp(0, text.length);
    final String snippet = start == 0 && end == text.length
        ? text
        : text.substring(start, end);
    return ContentSearchHit(
      content: content,
      snippet: snippet,
      score: matchIndex >= 0 ? 1.0 : 0.5,
    );
  }

  String _escapeLike(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');
}
