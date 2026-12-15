import 'dart:convert';

import 'package:sqlite3/sqlite3.dart' show Row;
import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// SQLite 待办仓储。
class SqliteTodoRepository implements TodoRepository {
  SqliteTodoRepository(this._database);

  final NotemarkDatabase _database;

  @override
  Future<List<TodoItem>> list({
    String? projectId,
    bool includeCompleted = true,
    bool includeDeleted = false,
    int? limit,
    int offset = 0,
  }) async {
    final List<String> where = <String>['1=1'];
    final List<Object?> parameters = <Object?>[];
    if (!includeDeleted) {
      where.add('deleted_at IS NULL');
    }
    if (!includeCompleted) {
      where.add('completed = 0');
    }
    if (projectId != null) {
      where.add('project_id = ?');
      parameters.add(projectId);
    }
    final String paging = limit == null ? '' : 'LIMIT ? OFFSET ?';
    if (limit != null) {
      parameters.add(limit);
      parameters.add(offset < 0 ? 0 : offset);
    }
    final rows = _database.select(
      'SELECT * FROM todo_rows WHERE ${where.join(' AND ')} '
      'ORDER BY project_id ASC, parent_id ASC, order_index ASC, created_ms ASC '
      '$paging',
      parameters,
    );
    return <TodoItem>[for (final Row row in rows) _fromRow(row)];
  }

  @override
  Future<TodoItem?> findById(String id) async {
    final rows = _database.select(
      'SELECT * FROM todo_rows WHERE id = ?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _fromRow(rows.first);
  }

  @override
  Future<TodoItem> insert(TodoItem item) async {
    _database.execute(
      'INSERT INTO todo_rows(id, project_id, parent_id, order_index, title, completed, '
      'metadata_json, created_ms, updated_ms, deleted_at) VALUES (?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        item.id,
        item.projectId,
        item.parentId,
        item.orderIndex,
        item.title,
        item.completed ? 1 : 0,
        jsonEncode(item.metadata),
        item.createdMs,
        item.updatedMs,
        item.deletedAtMs,
      ],
    );
    return item;
  }

  @override
  Future<TodoItem> update(TodoItem item) async {
    final rows = _database.select(
      'SELECT id FROM todo_rows WHERE id = ?',
      <Object?>[item.id],
    );
    if (rows.isEmpty) {
      throw ContentNotFoundFailure(item.id);
    }
    _database.execute(
      'UPDATE todo_rows SET project_id=?, parent_id=?, order_index=?, title=?, completed=?, '
      'metadata_json=?, updated_ms=?, deleted_at=? WHERE id=?',
      <Object?>[
        item.projectId,
        item.parentId,
        item.orderIndex,
        item.title,
        item.completed ? 1 : 0,
        jsonEncode(item.metadata),
        item.updatedMs,
        item.deletedAtMs,
        item.id,
      ],
    );
    return item;
  }

  /// 软删除待办、它的全部子孙，以及随它们一起走的附属笔记。
  ///
  /// 子树必须同批删除（共用 `deletedAtMs`）：回收站按删除时间聚合批次，
  /// 只删父项会把子项留在列表里，变成挂在一个已删父级下的孤儿。
  /// 关联行保留：删掉关联后恢复待办就再也找不到这些笔记。
  @override
  Future<void> softDelete(String id, {required int deletedAtMs}) async {
    _database.transaction(() {
      // 只动活着的行：重复调用不应再写一条「删除待办」活动记录。
      final List<String> ids = <String>[
        for (final String itemId in _subtree(id))
          if (_deletedAt(itemId) == null) itemId,
      ];
      if (ids.isEmpty) return;
      _softDeleteNotes(ids, deletedAtMs);
      final String slots = List<String>.filled(ids.length, '?').join(',');
      _database.execute(
        'UPDATE todo_rows SET deleted_at=?, updated_ms=? WHERE id IN ($slots)',
        <Object?>[deletedAtMs, deletedAtMs, ...ids],
      );
    });
  }

  /// 恢复待办、同批删除的子孙与随它们一起删除的附属笔记。
  ///
  /// 只恢复与根条目同一次删除的子孙：更早单独删掉的子项留在回收站里，
  /// 不与本次恢复混为一批。
  @override
  Future<void> restore(String id, {required int restoredAtMs}) async {
    _database.transaction(() {
      final int? at = _deletedAt(id);
      if (at == null) return;
      final List<String> ids = <String>[
        for (final String itemId in _subtree(id))
          if (_deletedAt(itemId) == at) itemId,
      ];
      final String slots = List<String>.filled(ids.length, '?').join(',');
      _database.execute(
        'UPDATE todo_rows SET deleted_at=NULL, updated_ms=? WHERE id IN ($slots)',
        <Object?>[restoredAtMs, ...ids],
      );
      final Set<String> noteIds = <String>{
        for (final Row row in _database.select(
          'SELECT note_id FROM task_node_notes WHERE task_node_id IN ($slots)',
          ids,
        ))
          row['note_id'] as String,
      };
      for (final String noteId in noteIds) {
        _database.execute(
          'UPDATE content_rows SET deleted_at=NULL, updated_ms=? '
          'WHERE id=? AND kind=? AND deleted_at=?',
          <Object?>[restoredAtMs, noteId, 'todoNote', at],
        );
      }
    });
  }

  /// 附属笔记随待办一起软删除；只处理仍未删除的 `todoNote`。
  void _softDeleteNotes(List<String> todoIds, int deletedAtMs) {
    final String slots = List<String>.filled(todoIds.length, '?').join(',');
    final Set<String> noteIds = <String>{
      for (final Row row in _database.select(
        'SELECT note_id FROM task_node_notes WHERE task_node_id IN ($slots)',
        todoIds,
      ))
        row['note_id'] as String,
    };
    for (final String noteId in noteIds) {
      _database.execute(
        'UPDATE content_rows SET deleted_at = ?, updated_ms = ? '
        'WHERE id = ? AND kind = ? AND deleted_at IS NULL',
        <Object?>[deletedAtMs, deletedAtMs, noteId, 'todoNote'],
      );
    }
  }

  int? _deletedAt(String id) {
    final rows = _database.select(
      'SELECT deleted_at FROM todo_rows WHERE id = ?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : rows.first['deleted_at'] as int?;
  }

  /// [id] 及其全部子孙的 id；按 `parent_id` 逐层展开，遇环也能终止。
  Set<String> _subtree(String id) {
    final Set<String> visited = <String>{id};
    final List<String> frontier = <String>[id];
    while (frontier.isNotEmpty) {
      final String slots = List<String>.filled(frontier.length, '?').join(',');
      final rows = _database.select(
        'SELECT id FROM todo_rows WHERE parent_id IN ($slots)',
        frontier,
      );
      frontier.clear();
      for (final Row row in rows) {
        final String child = row['id'] as String;
        if (visited.add(child)) frontier.add(child);
      }
    }
    return visited;
  }

  @override
  Future<int> activeCount({String? projectId}) async {
    final List<Object?> parameters = <Object?>[];
    String sql =
        'SELECT COUNT(*) FROM todo_rows WHERE deleted_at IS NULL AND completed = 0';
    if (projectId != null) {
      sql += ' AND project_id = ?';
      parameters.add(projectId);
    }
    return _database.select(sql, parameters).first.columnAt(0) as int;
  }

  @override
  Future<List<TodoSummary>> summaries() async {
    final rows = _database.select(
      'SELECT project_id, '
      'SUM(CASE WHEN completed = 0 THEN 1 ELSE 0 END) AS active_count, '
      'SUM(CASE WHEN completed = 1 THEN 1 ELSE 0 END) AS completed_count '
      'FROM todo_rows WHERE deleted_at IS NULL GROUP BY project_id',
    );
    return <TodoSummary>[
      for (final Row row in rows)
        TodoSummary(
          projectId: row['project_id'] as String,
          activeCount: row['active_count'] as int? ?? 0,
          completedCount: row['completed_count'] as int? ?? 0,
        ),
    ];
  }

  @override
  Future<List<TaskNodeIssue>> issuesFor(String taskNodeId) async {
    final rows = _database.select(
      'SELECT * FROM task_node_issues WHERE task_node_id = ? AND deleted_at IS NULL '
      'ORDER BY updated_ms DESC',
      <Object?>[taskNodeId],
    );
    return <TaskNodeIssue>[
      for (final Row row in rows)
        TaskNodeIssue(
          id: row['id'] as String,
          taskNodeId: row['task_node_id'] as String,
          message: row['message'] as String,
          severity: row['severity'] as String? ?? 'error',
          createdMs: row['created_ms'] as int? ?? 0,
          updatedMs: row['updated_ms'] as int? ?? 0,
        ),
    ];
  }

  TodoItem _fromRow(Row row) {
    final Object? deletedAt = row['deleted_at'];
    return TodoItem(
      id: row['id'] as String,
      projectId: row['project_id'] as String,
      parentId: row['parent_id'] as String?,
      title: row['title'] as String? ?? '',
      orderIndex: row['order_index'] as int? ?? 0,
      completed: (row['completed'] as int? ?? 0) == 1,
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
