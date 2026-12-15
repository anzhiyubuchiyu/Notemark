import 'package:sqlite3/sqlite3.dart' show Row;
import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 标签仓储。
class SqliteTagRepository implements TagRepository {
  SqliteTagRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<List<Tag>> listTags() async {
    final rows = _database.select('SELECT * FROM tags ORDER BY name ASC');
    return <Tag>[
      for (final Row row in rows)
        Tag(
          id: row['id'] as String,
          name: row['name'] as String,
          color: row['color'] as String?,
          createdMs: row['created_ms'] as int? ?? 0,
        ),
    ];
  }

  @override
  Future<Tag> createTag(Tag tag) async {
    _database.execute(
      'INSERT INTO tags(id, name, color, created_ms) VALUES (?,?,?,?)',
      <Object?>[tag.id, tag.name, tag.color, tag.createdMs],
    );
    return tag;
  }

  @override
  Future<void> deleteTag(String id) async {
    _database.transaction(() {
      _database.execute('DELETE FROM entity_tags WHERE tag_id = ?', <Object?>[
        id,
      ]);
      _database.execute('DELETE FROM tags WHERE id = ?', <Object?>[id]);
    });
  }

  @override
  Future<List<String>> tagsForEntity(String entityId) async {
    final rows = _database.select(
      'SELECT tag_id FROM entity_tags WHERE entity_id = ?',
      <Object?>[entityId],
    );
    return <String>[for (final Row row in rows) row['tag_id'] as String];
  }

  @override
  Future<void> attachTag(
    String entityId,
    String tagId, {
    required int createdMs,
  }) async {
    _database.execute(
      'INSERT OR IGNORE INTO entity_tags(entity_id, tag_id, created_ms) VALUES (?,?,?)',
      <Object?>[entityId, tagId, createdMs],
    );
  }

  @override
  Future<void> detachTag(String entityId, String tagId) async {
    _database.execute(
      'DELETE FROM entity_tags WHERE entity_id = ? AND tag_id = ?',
      <Object?>[entityId, tagId],
    );
  }
}

/// SQLite 双链仓储。
class SqliteLinkRepository implements LinkRepository {
  SqliteLinkRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<List<ContentLink>> allLinks({int limit = 20000}) async {
    final rows = _database.select(
      'SELECT * FROM links ORDER BY created_ms DESC LIMIT ?',
      <Object?>[limit],
    );
    return <ContentLink>[for (final Row row in rows) _fromRow(row)];
  }

  @override
  Future<List<ContentLink>> linksFrom(String sourceId) async {
    final rows = _database.select(
      'SELECT * FROM links WHERE source_id = ? ORDER BY created_ms DESC',
      <Object?>[sourceId],
    );
    return <ContentLink>[for (final Row row in rows) _fromRow(row)];
  }

  @override
  Future<List<ContentLink>> backlinks(String targetId) async {
    final rows = _database.select(
      'SELECT * FROM links WHERE target_id = ? ORDER BY created_ms DESC',
      <Object?>[targetId],
    );
    return <ContentLink>[for (final Row row in rows) _fromRow(row)];
  }

  @override
  Future<void> addLink(ContentLink link) async {
    _database.execute(
      'INSERT OR REPLACE INTO links(source_id, target_id, kind, label, created_ms) VALUES (?,?,?,?,?)',
      <Object?>[
        link.sourceId,
        link.targetId,
        link.kind,
        link.label,
        link.createdMs,
      ],
    );
  }

  @override
  Future<void> removeLink(String sourceId, String targetId) async {
    _database.execute(
      'DELETE FROM links WHERE source_id = ? AND target_id = ?',
      <Object?>[sourceId, targetId],
    );
  }

  ContentLink _fromRow(Row row) => ContentLink(
    sourceId: row['source_id'] as String,
    targetId: row['target_id'] as String,
    kind: row['kind'] as String? ?? 'reference',
    label: row['label'] as String?,
    createdMs: row['created_ms'] as int? ?? 0,
  );
}

/// SQLite 文件对象仓储。
class SqliteFileRepository implements FileRepository {
  SqliteFileRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<FileObject?> findById(String id) async {
    final rows = _database.select(
      'SELECT * FROM file_objects WHERE id = ? AND deleted_at IS NULL',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<FileObject> register(FileObject file) async {
    _database.execute(
      'INSERT OR REPLACE INTO file_objects(id, created_at, deleted_at, local_path, '
      'mime_type, byte_size, sha256) VALUES (?,?,?,?,?,?,?)',
      <Object?>[
        file.id,
        file.createdMs,
        file.deletedAtMs,
        file.localPath,
        file.mimeType,
        file.byteSize,
        file.sha256,
      ],
    );
    return file;
  }

  @override
  Future<void> addUsage(FileUsage usage) async {
    _database.execute(
      'INSERT OR IGNORE INTO file_usages(file_id, entity_type, entity_id) VALUES (?,?,?)',
      <Object?>[usage.fileId, usage.entityType, usage.entityId],
    );
  }

  @override
  Future<void> removeUsage(
    String fileId,
    String entityType,
    String entityId,
  ) async {
    _database.execute(
      'DELETE FROM file_usages WHERE file_id = ? AND entity_type = ? AND entity_id = ?',
      <Object?>[fileId, entityType, entityId],
    );
  }

  FileObject _fromRow(Row row) {
    final Object? deletedAt = row['deleted_at'];
    return FileObject(
      id: row['id'] as String,
      createdMs: row['created_at'] as int? ?? 0,
      localPath: row['local_path'] as String?,

      mimeType: row['mime_type'] as String?,
      byteSize: row['byte_size'] as int?,
      sha256: row['sha256'] as String?,
      deletedAtMs: deletedAt is int ? deletedAt : null,
    );
  }
}
