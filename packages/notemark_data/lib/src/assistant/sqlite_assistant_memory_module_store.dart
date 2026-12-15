import 'dart:convert';
import 'dart:math';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 记忆模块存储：模块节点写入 `learning_objects(kind='collection')`，
/// 消息归属通过 `learning_records.payload.module` 维护。
///
/// 模块行 payload 为 [AssistantMemoryModule.toJson]，其中 `objectRefs` 是该模块
/// 归类的 AOCI 对象 id 列表（模块侧导航关系）。
///
/// 模块行按项目归档：`payload.projectId` 为空的是重命名前遗留的未归属行。
/// 改名、合并、删除与扁平化只在模块所属项目内改消息归属；未归属项目的旧模块
/// 行沿用全局语义。
class SqliteAssistantMemoryModuleStore {
  SqliteAssistantMemoryModuleStore(this._database);

  final NotemarkDatabase _database;

  static const String _columns = 'id, payload, title, updated_ms';

  Future<List<AssistantMemoryModule>> list() async {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      'ORDER BY updated_ms DESC, id',
    );
    return <AssistantMemoryModule>[for (final Row row in rows) _decode(row)];
  }

  /// 某个项目的模块行，按模块完整路径排序；不含合成「未分类」。
  Future<List<AssistantMemoryModule>> listForProject(String projectId) async {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
      <Object?>[projectId],
    );
    final List<AssistantMemoryModule> modules = <AssistantMemoryModule>[
      for (final Row row in rows) _decode(row),
    ]..sort(_byName);
    return modules;
  }

  Future<AssistantMemoryModule> create({
    required String name,
    required int nowMs,
    String projectId = '',
    String summary = '',
    List<String> objectRefs = const <String>[],
  }) async {
    final AssistantMemoryModule module = AssistantMemoryModule(
      id: _newId(nowMs),
      name: normalizeMemoryModulePath(name),
      updatedMs: nowMs,
      projectId: projectId.trim(),
      summary: summary.trim(),
      objectRefs: _cleanObjectRefs(objectRefs),
    );
    _insert(module);
    return module;
  }

  /// 覆盖某项目的模块行：软删该项目既有模块，再写入新的模块行。
  ///
  /// 每个模块连同它归类的对象 id 一起写入；记忆记录不改动：重新初始化后路径
  /// 仍存在的模块继续挂着原有记忆，消失的路径在构图时归入「未分类」。
  Future<List<AssistantMemoryModule>> replaceForProject({
    required String projectId,
    required List<({String name, String summary, List<String> objectRefs})>
    modules,
    required int nowMs,
  }) async {
    final List<AssistantMemoryModule> created = <AssistantMemoryModule>[];
    _database.transaction(() {
      _database.execute(
        'UPDATE learning_objects SET deleted=1, updated_ms=? '
        "WHERE kind='collection' AND deleted=0 "
        r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
        <Object?>[nowMs, projectId],
      );
      for (final ({String name, String summary, List<String> objectRefs}) item
          in modules) {
        final AssistantMemoryModule module = AssistantMemoryModule(
          id: _newId(nowMs),
          name: normalizeMemoryModulePath(item.name),
          updatedMs: nowMs,
          projectId: projectId,
          summary: item.summary.trim(),
          objectRefs: _cleanObjectRefs(item.objectRefs),
        );
        _insert(module);
        created.add(module);
      }
    });
    created.sort(_byName);
    return created;
  }

  /// 清空某项目的模块行；记忆记录不改动。
  Future<void> deleteForProject(String projectId, {required int nowMs}) async {
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND deleted=0 "
      r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
      <Object?>[nowMs, projectId],
    );
  }

  Future<void> rename(
    String id,
    String oldName,
    String name, {
    required int nowMs,
  }) async {
    final String oldPath = normalizeMemoryModulePath(oldName);
    final String newPath = normalizeMemoryModulePath(name);
    final AssistantMemoryModule? module = _findById(id);
    if (module == null) return;
    final AssistantMemoryModule updated = module.copyWith(
      name: newPath,
      updatedMs: nowMs,
    );
    _database.execute(
      'UPDATE learning_objects SET payload=?, title=?, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[jsonEncode(updated.toJson()), newPath, nowMs, id],
    );
    _setModuleForRecords(oldPath, newPath, projectId: module.projectId);
  }

  Future<void> delete(String id, String name, {required int nowMs}) async {
    final AssistantMemoryModule? module = _findById(id);
    final String path = normalizeMemoryModulePath(name);
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[nowMs, id],
    );
    _clearModuleForRecords(path, projectId: module?.projectId ?? '');
  }

  /// 把 [fromName] 的消息合并到 [toName]，并删除来源模块。
  Future<void> merge(
    String fromId,
    String fromName,
    String toName, {
    required int nowMs,
  }) async {
    final AssistantMemoryModule? module = _findById(fromId);
    _setModuleForRecords(
      normalizeMemoryModulePath(fromName),
      normalizeMemoryModulePath(toName),
      projectId: module?.projectId ?? '',
    );
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[nowMs, fromId],
    );
  }

  /// 扁平化模块：消息恢复为未分类，模块保留。
  ///
  /// 未指定 [projectId] 时按模块行的项目归属自动确定范围；同名模块跨多个
  /// 项目时按全局处理。
  Future<void> flatten(String name, {String? projectId}) async {
    final String path = normalizeMemoryModulePath(name);
    _clearModuleForRecords(
      path,
      projectId: projectId ?? _uniqueProjectOf(path),
    );
  }

  Future<void> assignMessage(String messageId, String module) async {
    _database.execute(
      r"UPDATE learning_records SET payload=json_set(payload,'$.module',?,'$.manualAssignment',json('true')) "
      'WHERE id=?',
      <Object?>[module, messageId],
    );
  }

  Future<void> moveMessages(List<String> ids, String module) async {
    for (final String id in ids) {
      await assignMessage(id, module);
    }
  }

  Future<int> countMessages(String module) async {
    final ResultSet rows = _database.select(
      'SELECT COUNT(*) AS c FROM learning_records WHERE deleted=0 '
      r"AND json_extract(payload,'$.module')=?",
      <Object?>[module],
    );
    return (rows.first['c'] as int?) ?? 0;
  }

  static int _byName(AssistantMemoryModule a, AssistantMemoryModule b) {
    final int byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.id.compareTo(b.id);
  }

  /// 对象 id 去掉首尾空白、丢弃空项与重复项，并固定为不可变列表。
  static List<String> _cleanObjectRefs(List<String> objectRefs) {
    final List<String> cleaned = <String>[];
    for (final String raw in objectRefs) {
      final String id = raw.trim();
      if (id.isEmpty || cleaned.contains(id)) continue;
      cleaned.add(id);
    }
    return List<String>.unmodifiable(cleaned);
  }

  void _insert(AssistantMemoryModule module) {
    _database.execute(
      'INSERT OR REPLACE INTO learning_objects('
      'kind, id, payload, content_type, title, updated_ms, deleted'
      ') VALUES (?,?,?,?,?,?,?)',
      <Object?>[
        'collection',
        module.id,
        jsonEncode(module.toJson()),
        'memory-module',
        module.name,
        module.updatedMs,
        0,
      ],
    );
  }

  String _newId(int nowMs) =>
      'module-$nowMs-${Random.secure().nextInt(1 << 32).toRadixString(16)}';

  AssistantMemoryModule? _findById(String id) {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND id=? AND deleted=0",
      <Object?>[id],
    );
    return rows.isEmpty ? null : _decode(rows.first);
  }

  /// 同名模块只属于一个项目时返回该项目，否则返回空串（按全局处理）。
  String _uniqueProjectOf(String path) {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      r"AND json_extract(payload,'$.name')=?",
      <Object?>[path],
    );
    final Set<String> projects = <String>{
      for (final Row row in rows)
        if (_decode(row).projectId case final String projectId)
          if (projectId.isNotEmpty) projectId,
    };
    return projects.length == 1 ? projects.first : '';
  }

  /// 改消息归属；[projectId] 非空时只改该项目的记忆。
  void _setModuleForRecords(String from, String to, {String projectId = ''}) {
    if (projectId.isEmpty) {
      _database.execute(
        r"UPDATE learning_records SET payload=json_set(payload,'$.module',?) "
        r"WHERE json_extract(payload,'$.module')=?",
        <Object?>[to, from],
      );
      return;
    }
    _database.execute(
      r"UPDATE learning_records SET payload=json_set(payload,'$.module',?) "
      r"WHERE json_extract(payload,'$.module')=? "
      r"AND json_extract(payload,'$.projectId')=?",
      <Object?>[to, from, projectId],
    );
  }

  /// 清空归属时一并撤销手动标记，避免删除模块后仍显示“手动归属”。
  void _clearModuleForRecords(String from, {String projectId = ''}) {
    if (projectId.isEmpty) {
      _database.execute(
        r"UPDATE learning_records SET payload=json_set(payload,'$.module','','$.manualAssignment',json('false')) "
        r"WHERE json_extract(payload,'$.module')=?",
        <Object?>[from],
      );
      return;
    }
    _database.execute(
      r"UPDATE learning_records SET payload=json_set(payload,'$.module','','$.manualAssignment',json('false')) "
      r"WHERE json_extract(payload,'$.module')=? "
      r"AND json_extract(payload,'$.projectId')=?",
      <Object?>[from, projectId],
    );
  }

  AssistantMemoryModule _decode(Row row) {
    final Object? decoded = jsonDecode(row['payload'] as String);
    final Map<String, dynamic> json = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    return AssistantMemoryModule(
      id: (json['id'] as String?) ?? (row['id'] as String? ?? ''),
      name: normalizeMemoryModulePath(
        (json['name'] as String?) ?? (row['title'] as String? ?? ''),
      ),
      updatedMs:
          (json['updatedMs'] as num?)?.toInt() ??
          (row['updated_ms'] as int? ?? 0),
      projectId: (json['projectId'] as String?) ?? '',
      summary: (json['summary'] as String?) ?? '',
      objectRefs: _cleanObjectRefs(<String>[
        for (final Object? item
            in (json['objectRefs'] as List<dynamic>?) ?? const <dynamic>[])
          if (item is String) item,
      ]),
    );
  }
}
