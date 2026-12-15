import 'dart:convert';

import 'package:sqlite3/sqlite3.dart' show Row;
import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 内容仓储。
class SqliteContentRepository implements ContentRepository {
  SqliteContentRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<List<ContentEntity>> list({
    ContentKind? kind,
    String? parentId,
    bool includeDeleted = false,
    int limit = 500,
    int offset = 0,
  }) async {
    final List<String> where = <String>['1=1'];
    final List<Object?> parameters = <Object?>[];
    if (!includeDeleted) {
      where.add('deleted_at IS NULL');
    }
    if (kind != null) {
      where.add('kind = ?');
      parameters.add(kind.wireName);
    }
    if (parentId != null) {
      where.add('parent_id = ?');
      parameters.add(parentId);
    }
    parameters.add(limit);
    parameters.add(offset);
    final rows = _database.select(
      'SELECT * FROM content_rows WHERE ${where.join(' AND ')} '
      'ORDER BY order_index ASC, updated_ms DESC, title ASC LIMIT ? OFFSET ?',
      parameters,
    );
    return <ContentEntity>[for (final Row row in rows) _fromRow(row)];
  }

  @override
  Future<ContentEntity?> findById(
    String id, {
    bool includeDeleted = false,
  }) async {
    final rows = _database.select(
      'SELECT * FROM content_rows WHERE id = ?${includeDeleted ? '' : ' AND deleted_at IS NULL'}',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<ContentEntity> insert(
    ContentEntity entity, {
    ContentBody? body,
  }) async {
    _database.transaction(() {
      _database.execute(
        'INSERT INTO content_rows(id, kind, title, parent_id, order_index, icon, '
        'created_ms, updated_ms, deleted_at, metadata_json) '
        'VALUES (?,?,?,?,?,?,?,?,?,?)',
        <Object?>[
          entity.id,
          entity.kind.wireName,
          entity.title,
          entity.parentId,
          entity.orderIndex,
          entity.icon,
          entity.createdMs,
          entity.updatedMs,
          entity.deletedAtMs,
          jsonEncode(entity.metadata),
        ],
      );
      switch (entity.kind) {
        case ContentKind.document:
          _database.execute(
            'INSERT OR IGNORE INTO document_rows(id) VALUES (?)',
            <Object?>[entity.id],
          );
        case ContentKind.note:
        case ContentKind.todoNote:
        case ContentKind.todoProject:
        case ContentKind.folder:
        case ContentKind.unknown:
          break;
      }
      if (body != null) {
        _database.execute(
          'INSERT INTO content_body_rows(content_id, body, format, updated_ms) VALUES (?,?,?,?)',
          <Object?>[entity.id, body.body, body.format, body.updatedMs],
        );
      }
    });
    return entity;
  }

  @override
  Future<ContentEntity> update(ContentEntity entity) async {
    final rows = _database.select(
      'SELECT id FROM content_rows WHERE id = ?',
      <Object?>[entity.id],
    );
    if (rows.isEmpty) {
      throw ContentNotFoundFailure(entity.id);
    }
    _database.execute(
      'UPDATE content_rows SET kind=?, title=?, parent_id=?, order_index=?, icon=?, '
      'updated_ms=?, deleted_at=?, metadata_json=? WHERE id=?',
      <Object?>[
        entity.kind.wireName,
        entity.title,
        entity.parentId,
        entity.orderIndex,
        entity.icon,
        entity.updatedMs,
        entity.deletedAtMs,
        jsonEncode(entity.metadata),
        entity.id,
      ],
    );
    return entity;
  }

  @override
  Future<void> softDelete(String id, {required int deletedAtMs}) async {
    _database.execute(
      'UPDATE content_rows SET deleted_at=?, updated_ms=? WHERE id=?',
      <Object?>[deletedAtMs, deletedAtMs, id],
    );
  }

  @override
  Future<void> restore(String id, {required int updatedAtMs}) async {
    _database.execute(
      'UPDATE content_rows SET deleted_at=NULL, updated_ms=? WHERE id=?',
      <Object?>[updatedAtMs, id],
    );
  }

  @override
  Future<ContentBody?> readBody(String id) async {
    final rows = _database.select(
      'SELECT content_id, body, format, updated_ms FROM content_body_rows WHERE content_id = ?',
      <Object?>[id],
    );
    if (rows.isEmpty) {
      return null;
    }
    final Row row = rows.first;
    return ContentBody(
      contentId: row['content_id'] as String,
      body: row['body'] as String,
      format: row['format'] as String,
      updatedMs: row['updated_ms'] as int,
    );
  }

  @override
  Future<void> writeBody(ContentBody body) async {
    _database.execute(
      'INSERT INTO content_body_rows(content_id, body, format, updated_ms) VALUES (?,?,?,?) '
      'ON CONFLICT(content_id) DO UPDATE SET body=excluded.body, format=excluded.format, '
      'updated_ms=excluded.updated_ms',
      <Object?>[body.contentId, body.body, body.format, body.updatedMs],
    );
  }

  @override
  Future<int> count({ContentKind? kind, bool includeDeleted = false}) async {
    final List<String> where = <String>['1=1'];
    final List<Object?> parameters = <Object?>[];
    if (!includeDeleted) {
      where.add('deleted_at IS NULL');
    }
    if (kind != null) {
      where.add('kind = ?');
      parameters.add(kind.wireName);
    }
    final rows = _database.select(
      'SELECT COUNT(*) FROM content_rows WHERE ${where.join(' AND ')}',
      parameters,
    );
    return rows.first.columnAt(0) as int;
  }

  ContentEntity _fromRow(Row row) {
    final Object? deletedAt = row['deleted_at'];
    return ContentEntity(
      id: row['id'] as String,
      kind: ContentKind.fromWire(row['kind'] as String?),
      title: row['title'] as String? ?? '',
      parentId: row['parent_id'] as String?,
      orderIndex: row['order_index'] as int? ?? 0,
      icon: row['icon'] as String?,
      createdMs: row['created_ms'] as int? ?? 0,
      updatedMs: row['updated_ms'] as int? ?? 0,
      deletedAtMs: deletedAt is int ? deletedAt : null,
      metadata: _decodeMap(row['metadata_json'] as String?),
    );
  }

  Map<String, dynamic> _decodeMap(String? value) {
    if (value == null || value.isEmpty) {
      return const <String, dynamic>{};
    }
    final Object? decoded = jsonDecode(value);
    return decoded is Map<String, dynamic>
        ? decoded
        : const <String, dynamic>{};
  }
}
