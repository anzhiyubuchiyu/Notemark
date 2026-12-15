import '../database/database.dart';

/// 回收站中的一个条目。
///
/// 同一次删除的子孙（文件夹里的文档、待办子树、随待办一起删除的附属笔记）
/// 不单独列出，而是计入 [count] 并随根条目一起恢复：否则删一个文件夹，
/// 回收站里就多出一整排看不见上下文的子项。
class TrashEntry {
  const TrashEntry({
    required this.id,
    required this.title,
    required this.label,
    required this.deletedAtMs,
    required this.count,
    required this.isTodo,
  });

  final String id;
  final String title;

  /// 条目的类型名，直接用于列表展示。
  final String label;
  final int deletedAtMs;

  /// 会随本条目一起恢复的条目数，含自身。
  final int count;

  /// 待办与内容分属不同的表，恢复与彻底删除要走各自的路径。
  final bool isTodo;
}

/// 软删除内容的回收站视图与出站操作。
///
/// 内容与待办的删除只写 `deleted_at`，正文、标签、链接与附件引用全部留在原处，
/// 因此这里的「恢复」只是清掉标记，「彻底删除」才真正移除行与孤儿引用。
class TrashStore {
  TrashStore(this.database);

  final NotemarkDatabase database;

  /// 列出回收站条目，按删除时间倒序。
  List<TrashEntry> scan() {
    final Map<String, String?> contentParents = <String, String?>{};
    final Map<String, int> contentDeletedAt = <String, int>{};
    final Map<String, String> contentTitles = <String, String>{};
    final Map<String, String> contentLabels = <String, String>{};
    for (final row in database.select(
      'SELECT id,kind,title,parent_id,deleted_at FROM content_rows '
      'WHERE deleted_at IS NOT NULL',
    )) {
      final String id = row['id'] as String;
      contentParents[id] = row['parent_id'] as String?;
      contentDeletedAt[id] = row['deleted_at'] as int;
      contentTitles[id] = row['title'] as String? ?? '';
      contentLabels[id] = _contentLabel(row['kind'] as String?);
    }

    final Map<String, String?> todoParents = <String, String?>{};
    final Map<String, int> todoDeletedAt = <String, int>{};
    final Map<String, String> todoTitles = <String, String>{};
    for (final row in database.select(
      'SELECT id,title,parent_id,deleted_at FROM todo_rows '
      'WHERE deleted_at IS NOT NULL',
    )) {
      final String id = row['id'] as String;
      todoParents[id] = row['parent_id'] as String?;
      todoDeletedAt[id] = row['deleted_at'] as int;
      todoTitles[id] = row['title'] as String? ?? '';
    }

    // 待办附属笔记跟随所属待办出入回收站，只在不属于已删待办时独立列出。
    final Map<String, String> noteOwner = <String, String>{
      for (final row in database.select(
        'SELECT task_node_id,note_id FROM task_node_notes',
      ))
        row['note_id'] as String: row['task_node_id'] as String,
    };
    bool ridesWithTodo(String noteId) {
      final String? todoId = noteOwner[noteId];
      if (todoId == null) return false;
      final int? at = todoDeletedAt[todoId];
      return at != null && at == contentDeletedAt[noteId];
    }

    int contentCount(String id) => _countBatch(id, contentParents, contentDeletedAt);
    int todoCount(String id) =>
        _countBatch(id, todoParents, todoDeletedAt) + _attachedNoteCount(id);

    final List<TrashEntry> entries = <TrashEntry>[];
    for (final MapEntry<String, int> entry in contentDeletedAt.entries) {
      final String id = entry.key;
      if (!_isBatchRoot(id, contentParents, contentDeletedAt)) continue;
      if (contentLabels[id] == '待办笔记' && ridesWithTodo(id)) continue;
      entries.add(
        TrashEntry(
          id: id,
          title: contentTitles[id]!,
          label: contentLabels[id]!,
          deletedAtMs: entry.value,
          count: contentCount(id),
          isTodo: false,
        ),
      );
    }
    for (final MapEntry<String, int> entry in todoDeletedAt.entries) {
      final String id = entry.key;
      if (!_isBatchRoot(id, todoParents, todoDeletedAt)) continue;
      entries.add(
        TrashEntry(
          id: id,
          title: todoTitles[id]!,
          label: '待办',
          deletedAtMs: entry.value,
          count: todoCount(id),
          isTodo: true,
        ),
      );
    }
    entries.sort((TrashEntry a, TrashEntry b) {
      final int byTime = b.deletedAtMs.compareTo(a.deletedAtMs);
      return byTime != 0 ? byTime : a.title.compareTo(b.title);
    });
    return entries;
  }

  /// 恢复内容及其同批删除的子孙。
  Future<void> restoreContent(String id, {required int now}) async {
    final int? at = _contentDeletedAt(id);
    if (at == null) return;
    final Set<String> batch = _contentBatch(id, at);
    database.transaction(() {
      for (final String target in batch) {
        final String? parentId = _contentParent(target);
        // 父级也在回收站里且不随本批恢复时提到根级，否则恢复后仍然看不见。
        final bool parentHidden =
            parentId != null && _contentDeletedAt(parentId) != null;
        database.execute(
          'UPDATE content_rows SET deleted_at=NULL, parent_id=?, updated_ms=? '
          'WHERE id=?',
          <Object?>[
            parentHidden && !batch.contains(parentId) ? null : parentId,
            now,
            target,
          ],
        );
      }
    });
  }

  /// 恢复待办、其同批删除的子树，以及随它一起删除的附属笔记。
  Future<void> restoreTodo(String id, {required int now}) async {
    final int? at = _todoDeletedAt(id);
    if (at == null) return;
    final Set<String> batch = _todoBatch(id, at);
    final List<String> notes = <String>[
      for (final row in database.select(
        'SELECT note_id FROM task_node_notes WHERE task_node_id IN '
        '(${List<String>.filled(batch.length, '?').join(',')})',
        batch.toList(),
      ))
        if (_contentDeletedAt(row['note_id'] as String) == at)
          row['note_id'] as String,
    ];
    database.transaction(() {
      for (final String target in batch) {
        database.execute(
          'UPDATE todo_rows SET deleted_at=NULL, updated_ms=? WHERE id=?',
          <Object?>[now, target],
        );
      }
      for (final String noteId in notes) {
        database.execute(
          'UPDATE content_rows SET deleted_at=NULL, updated_ms=? WHERE id=?',
          <Object?>[now, noteId],
        );
      }
    });
  }

  /// 彻底删除内容及其子孙，连同没有外键约束的孤儿引用。
  Future<void> purgeContent(String id) async {
    final int? at = _contentDeletedAt(id);
    final Set<String> batch = at == null
        ? <String>{id}
        : _contentBatch(id, at);
    database.transaction(() {
      _purgeContentRefs(batch);
    });
  }

  /// 彻底删除待办及其子树。
  Future<void> purgeTodo(String id) async {
    final int? at = _todoDeletedAt(id);
    final Set<String> batch = at == null ? <String>{id} : _todoBatch(id, at);
    database.transaction(() {
      _purgeTodoRefs(batch);
    });
  }

  /// 清空回收站：逐条彻底删除。
  Future<void> empty() async {
    final List<TrashEntry> entries = scan();
    if (entries.isEmpty) return;
    database.transaction(() {
      for (final TrashEntry entry in entries) {
        if (entry.isTodo) {
          _purgeTodoRefs(_todoBatch(entry.id, entry.deletedAtMs));
        } else {
          _purgeContentRefs(_contentBatch(entry.id, entry.deletedAtMs));
        }
      }
    });
  }

  // ── 内部：批次与引用清理 ──────────────────────────────────────────────────

  int _attachedNoteCount(String todoId) {
    final int? at = _todoDeletedAt(todoId);
    if (at == null) return 0;
    int total = 0;
    for (final row in database.select(
      'SELECT note_id FROM task_node_notes WHERE task_node_id=?',
      <Object?>[todoId],
    )) {
      if (_contentDeletedAt(row['note_id'] as String) == at) total++;
    }
    return total;
  }

  int? _contentDeletedAt(String id) {
    final rows = database.select(
      'SELECT deleted_at FROM content_rows WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : rows.first['deleted_at'] as int?;
  }

  String? _contentParent(String id) {
    final rows = database.select(
      'SELECT parent_id FROM content_rows WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : rows.first['parent_id'] as String?;
  }

  int? _todoDeletedAt(String id) {
    final rows = database.select(
      'SELECT deleted_at FROM todo_rows WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : rows.first['deleted_at'] as int?;
  }

  Set<String> _contentBatch(String id, int at) {
    final Set<String> batch = <String>{id};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final String child in _childrenOf(batch, at)) {
        batch.add(child);
        changed = true;
      }
    }
    return batch;
  }

  Set<String> _todoBatch(String id, int at) {
    final Set<String> batch = <String>{id};
    bool changed = true;
    while (changed) {
      changed = false;
      for (final String child in _todoChildrenOf(batch, at)) {
        batch.add(child);
        changed = true;
      }
    }
    return batch;
  }

  List<String> _childrenOf(Set<String> parents, int at) {
    final List<String> ids = parents.toList();
    return <String>[
      for (final row in database.select(
        'SELECT id FROM content_rows WHERE deleted_at=? AND parent_id IN '
        '(${List<String>.filled(ids.length, '?').join(',')})',
        <Object?>[at, ...ids],
      ))
        if (!parents.contains(row['id'] as String)) row['id'] as String,
    ];
  }

  List<String> _todoChildrenOf(Set<String> parents, int at) {
    final List<String> ids = parents.toList();
    return <String>[
      for (final row in database.select(
        'SELECT id FROM todo_rows WHERE deleted_at=? AND parent_id IN '
        '(${List<String>.filled(ids.length, '?').join(',')})',
        <Object?>[at, ...ids],
      ))
        if (!parents.contains(row['id'] as String)) row['id'] as String,
    ];
  }

  void _purgeContentRefs(Set<String> batch) {
    final List<String> ids = batch.toList();
    final String slots = List<String>.filled(ids.length, '?').join(',');
    // content_body_rows / document_rows / link_set_members / recent_content_rows
    // 都带 ON DELETE CASCADE，随最后一行 content_rows 一起消失。
    database.execute(
      'DELETE FROM entity_tags WHERE entity_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM links WHERE source_id IN ($slots) OR target_id IN ($slots)',
      <Object?>[...ids, ...ids],
    );
    database.execute(
      "DELETE FROM file_usages WHERE (entity_type IN ('body','content') "
      "OR entity_type='todoNote') AND entity_id IN ($slots)",
      ids,
    );
    database.execute(
      'DELETE FROM task_node_notes WHERE note_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM task_node_links WHERE link_id IN ($slots)',
      ids,
    );
    database.execute('DELETE FROM content_rows WHERE id IN ($slots)', ids);
  }

  void _purgeTodoRefs(Set<String> batch) {
    final List<String> ids = batch.toList();
    final String slots = List<String>.filled(ids.length, '?').join(',');
    database.execute(
      'DELETE FROM task_node_notes WHERE task_node_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM task_node_files WHERE task_node_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM task_node_links WHERE task_node_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM task_node_issues WHERE task_node_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM todo_activity_rows WHERE todo_id IN ($slots)',
      ids,
    );
    database.execute(
      'DELETE FROM file_usages WHERE entity_type=\'todo\' AND entity_id IN '
      '($slots)',
      ids,
    );
    database.execute('DELETE FROM todo_rows WHERE id IN ($slots)', ids);
  }

  static bool _isBatchRoot(
    String id,
    Map<String, String?> parents,
    Map<String, int> deletedAt,
  ) {
    final String? parentId = parents[id];
    if (parentId == null) return true;
    final int? parentAt = deletedAt[parentId];
    return parentAt == null || parentAt != deletedAt[id];
  }

  static int _countBatch(
    String id,
    Map<String, String?> parents,
    Map<String, int> deletedAt,
  ) {
    int total = 1;
    final int at = deletedAt[id]!;
    for (final MapEntry<String, String?> entry in parents.entries) {
      if (entry.value != id) continue;
      if (deletedAt[entry.key] != at) continue;
      total += _countBatch(entry.key, parents, deletedAt);
    }
    return total;
  }

  static String _contentLabel(String? wire) => switch (wire) {
    'document' => '知识库文档',
    'note' => '笔记',
    'folder' => '文件夹',
    'todoProject' => '待办项目',
    'todoNote' => '待办笔记',
    _ => '内容',
  };
}
