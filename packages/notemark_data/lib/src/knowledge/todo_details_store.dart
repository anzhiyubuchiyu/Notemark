import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';
import '../database/database.dart';

class TodoDetailsSnapshot {
  const TodoDetailsSnapshot({
    required this.noteIds,
    required this.noteTitles,
    required this.noteKinds,
    required this.fileIds,
    required this.links,
    required this.issues,
    required this.activity,
  });
  final List<String> noteIds;

  /// 关联笔记的标题；已删除或缺失的笔记给出空标题，由界面显示占位文案。
  final Map<String, String> noteTitles;

  /// 关联笔记的类型；`todoNote` 是随待办创建、由待办拥有的笔记，
  /// 其余是关联到知识库既有笔记或文档的引用。已删除的笔记仍保留原类型，
  /// 以便界面与工具按归属区分“删除笔记”与“解除关联”。
  final Map<String, String> noteKinds;
  final List<String> fileIds;
  final List<String> links;
  final List<TaskNodeIssue> issues;
  final List<Map<String, Object?>> activity;
}

class TodoDetailsStore {
  TodoDetailsStore(this.database);
  final NotemarkDatabase database;

  TodoDetailsSnapshot load(String id) {
    final List<String> noteIds = <String>[
      for (final row in database.select(
        'SELECT note_id FROM task_node_notes WHERE task_node_id=? ORDER BY created_ms',
        <Object?>[id],
      ))
        row['note_id'] as String,
    ];
    final Map<String, String> noteTitles = <String, String>{};
    final Map<String, String> noteKinds = <String, String>{};
    for (final String noteId in noteIds) {
      // 类型不按删除状态过滤：已删除的附属笔记仍要靠 kind 识别归属。
      final rows = database.select(
        'SELECT title,kind,deleted_at FROM content_rows WHERE id=?',
        <Object?>[noteId],
      );
      noteKinds[noteId] = rows.isEmpty
          ? ''
          : (rows.first['kind'] as String? ?? '');
      noteTitles[noteId] = rows.isEmpty || rows.first['deleted_at'] != null
          ? ''
          : (rows.first['title'] as String? ?? '');
    }
    return TodoDetailsSnapshot(
      noteIds: noteIds,
      noteTitles: noteTitles,
      noteKinds: noteKinds,
      fileIds: <String>[
        for (final row in database.select(
          'SELECT file_id FROM task_node_files WHERE task_node_id=? ORDER BY created_ms',
          <Object?>[id],
        ))
          row['file_id'] as String,
      ],
      links: <String>[
        for (final row in database.select(
          'SELECT link_id FROM task_node_links WHERE task_node_id=? ORDER BY created_ms',
          <Object?>[id],
        ))
          row['link_id'] as String,
      ],
      issues: <TaskNodeIssue>[
        for (final row in database.select(
          'SELECT * FROM task_node_issues WHERE task_node_id=? AND deleted_at IS NULL ORDER BY created_ms',
          <Object?>[id],
        ))
          TaskNodeIssue(
            id: row['id'] as String,
            taskNodeId: id,
            message: row['message'] as String,
            severity: row['severity'] as String,
            createdMs: row['created_ms'] as int,
            updatedMs: row['updated_ms'] as int,
          ),
      ],
      activity: <Map<String, Object?>>[
        for (final row in database.select(
          'SELECT created_ms,action,payload FROM todo_activity_rows WHERE todo_id=? ORDER BY id DESC',
          <Object?>[id],
        ))
          <String, Object?>{
            'createdMs': row['created_ms'],
            'action': row['action'],
            'payload': row['payload'],
          },
      ],
    );
  }

  void attach(String todoId, String kind, String target, int now) {
    final (String table, String column) = switch (kind) {
      'note' => ('task_node_notes', 'note_id'),
      'file' => ('task_node_files', 'file_id'),
      'link' => ('task_node_links', 'link_id'),
      _ => throw ArgumentError('不支持的待办关联类型。'),
    };
    database.transaction(() {
      database.execute(
        'INSERT OR IGNORE INTO $table(task_node_id,$column,created_ms) VALUES (?,?,?)',
        <Object?>[todoId, target, now],
      );
      if (kind == 'file') {
        database.execute(
          "INSERT OR IGNORE INTO file_usages(file_id,entity_type,entity_id) VALUES (?,'todo',?)",
          <Object?>[target, todoId],
        );
      }
      final String label = switch (kind) {
        'note' => '笔记',
        'file' => '文件',
        _ => '链接',
      };
      log(todoId, '添加$label', now, <String, Object?>{'target': target});
    });
  }

  void detach(String todoId, String kind, String target, int now) {
    final (String table, String column) = switch (kind) {
      'note' => ('task_node_notes', 'note_id'),
      'file' => ('task_node_files', 'file_id'),
      'link' => ('task_node_links', 'link_id'),
      _ => throw ArgumentError('不支持的待办关联类型。'),
    };
    database.transaction(() {
      database.execute(
        'DELETE FROM $table WHERE task_node_id=? AND $column=?',
        <Object?>[todoId, target],
      );
      if (kind == 'file') {
        database.execute(
          "DELETE FROM file_usages WHERE file_id=? AND entity_type='todo' AND entity_id=?",
          <Object?>[target, todoId],
        );
      }
      log(todoId, '移除关联', now, <String, Object?>{
        'kind': kind,
        'target': target,
      });
    });
  }

  void saveIssue(TaskNodeIssue issue) {
    database.execute(
      'INSERT INTO task_node_issues(id,task_node_id,message,severity,created_ms,updated_ms) VALUES (?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET message=excluded.message,severity=excluded.severity,updated_ms=excluded.updated_ms',
      <Object?>[
        issue.id,
        issue.taskNodeId,
        issue.message,
        issue.severity,
        issue.createdMs,
        issue.updatedMs,
      ],
    );
    log(issue.taskNodeId, '记录问题', issue.updatedMs, <String, Object?>{
      'message': issue.message,
    });
  }

  void deleteIssue(String todoId, String id, int now) {
    database.execute(
      'UPDATE task_node_issues SET deleted_at=?,updated_ms=? WHERE id=? AND task_node_id=?',
      <Object?>[now, now, id, todoId],
    );
    log(todoId, '移除问题', now, <String, Object?>{'issue': id});
  }

  void log(
    String id,
    String action,
    int now, [
    Map<String, Object?> payload = const <String, Object?>{},
  ]) => database.execute(
    'INSERT INTO todo_activity_rows(todo_id,created_ms,action,payload) VALUES (?,?,?,?)',
    <Object?>[id, now, action, jsonEncode(payload)],
  );
}
