import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';
import 'notemark_v2_paths_impl.dart';

/// 空间注册表实现（registry.db）。
class SqliteSpaceRegistry implements SpaceRegistry {
  SqliteSpaceRegistry(this._database);

  final NotemarkDatabase _database;

  static SqliteSpaceRegistry open(NotemarkV2PathsImpl paths) {
    return SqliteSpaceRegistry(
      NotemarkDatabase.openRegistry(paths.registryDatabase),
    );
  }

  String? rootPathFor(String spaceId) {
    final rows = _database.select(
      'SELECT payload FROM registry_spaces WHERE id = ?',
      <Object?>[spaceId],
    );
    if (rows.isEmpty) return null;
    return SpaceDescriptor.fromJson(
      _decode(rows.single['payload'] as String),
    ).rootPath;
  }

  @override
  Future<SpaceRegistryDocument> load() async => _loadSync();

  SpaceRegistryDocument _loadSync() {
    int revision = 0;
    String? activeId;
    final metaRows = _database.select(
      'SELECT revision, active_id FROM registry_meta WHERE id = 1',
    );
    if (metaRows.isNotEmpty) {
      revision = metaRows.first['revision'] as int? ?? 0;
      activeId = metaRows.first['active_id'] as String?;
    }
    final spaceRows = _database.select(
      'SELECT payload FROM registry_spaces ORDER BY ordinal ASC',
    );
    final spaces = <SpaceDescriptor>[];
    for (final row in spaceRows) {
      final Object? payload = row['payload'];
      if (payload is String && payload.isNotEmpty) {
        spaces.add(SpaceDescriptor.fromJson(_decode(payload)));
      }
    }
    return SpaceRegistryDocument(
      spaces: spaces,
      activeId: activeId,
      revision: revision,
    );
  }

  @override
  Future<SpaceRegistryDocument> save(
    SpaceRegistryDocument document, {
    required int expectedRevision,
  }) async {
    return _database.transaction<SpaceRegistryDocument>(() {
      final current = _loadSync();
      if (current.revision != expectedRevision) {
        throw SpaceRegistryConflict(
          expectedRevision: expectedRevision,
          actualRevision: current.revision,
        );
      }
      _database.execute('DELETE FROM registry_spaces');
      for (final space in document.spaces) {
        _database.execute(
          'INSERT INTO registry_spaces(id, normalized_path, payload) VALUES (?,?,?)',
          <Object?>[space.id, space.normalizedPath, _encode(space.toJson())],
        );
      }
      _database.execute(
        'INSERT INTO registry_meta(id, revision, active_id) VALUES (1, ?, ?) '
        'ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, active_id = excluded.active_id',
        <Object?>[expectedRevision + 1, document.activeId],
      );
      return _loadSync();
    });
  }

  @override
  Future<SpaceRegistryDocument> register(SpaceDescriptor space) async {
    final current = _loadSync();
    final existing = current.findByPath(space.normalizedPath);
    if (existing != null) {
      if (existing.id == space.id) {
        return current;
      }
      throw SpaceFailure('space_path_conflict', '该目录已注册为数据空间：${existing.name}');
    }
    final next = current.copyWith(
      spaces: <SpaceDescriptor>[...current.spaces, space],
      activeId: current.activeId ?? space.id,
    );
    return save(next, expectedRevision: current.revision);
  }

  @override
  Future<SpaceRegistryDocument> remove(String spaceId) async {
    final current = _loadSync();
    final remaining = current.spaces
        .where((SpaceDescriptor space) => space.id != spaceId)
        .toList();
    final String? nextActive = current.activeId == spaceId
        ? (remaining.isEmpty ? null : remaining.first.id)
        : current.activeId;
    final next = SpaceRegistryDocument(
      spaces: remaining,
      activeId: nextActive,
      revision: current.revision,
    );
    return save(next, expectedRevision: current.revision);
  }

  @override
  Future<SpaceRegistryDocument> setActive(String spaceId) async {
    final current = _loadSync();
    if (current.findById(spaceId) == null) {
      throw SpaceFailure('space_not_found', '数据空间不存在：$spaceId');
    }
    return save(
      current.copyWith(activeId: spaceId),
      expectedRevision: current.revision,
    );
  }

  @override
  Future<SpaceRegistryDocument> touch(
    String spaceId, {
    required int openedAtMs,
  }) async {
    final current = _loadSync();
    final spaces = <SpaceDescriptor>[
      for (final space in current.spaces)
        space.id == spaceId ? space.copyWith(lastOpenedMs: openedAtMs) : space,
    ];
    return save(
      current.copyWith(spaces: spaces, activeId: spaceId),
      expectedRevision: current.revision,
    );
  }

  void close() => _database.close();

  Map<String, dynamic> _decode(String value) {
    final Object? decoded = _jsonDecode(value);
    return decoded is Map<String, dynamic>
        ? decoded
        : const <String, dynamic>{};
  }

  String _encode(Map<String, dynamic> value) => _jsonEncode(value);
}

Object? _jsonDecode(String value) => jsonDecode(value);

String _jsonEncode(Object? value) => jsonEncode(value);
