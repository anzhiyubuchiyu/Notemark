import 'package:notemark_core/notemark_core.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 项目存储：项目归属、显示名与关联的本地目录。
///
/// 项目标识与待办共用，因此这里只维护名称与目录，不参与内容归属判断。
class SqliteProjectStore {
  SqliteProjectStore(this._database);

  final NotemarkDatabase _database;

  Future<List<ProjectDescriptor>> list() async {
    final ResultSet rows = _database.select(
      'SELECT id, name, root_path, created_ms FROM project_rows '
      'WHERE deleted=0 ORDER BY created_ms ASC, id',
    );
    final List<ProjectDescriptor> projects = <ProjectDescriptor>[
      for (final Row row in rows)
        ProjectDescriptor(
          id: row['id'] as String,
          name: (row['name'] as String?) ?? '',
          rootPath: (row['root_path'] as String?) ?? '',
          createdMs: (row['created_ms'] as int?) ?? 0,
        ),
    ];
    final bool hasDefault = projects.any(
      (ProjectDescriptor project) => project.id == ProjectDescriptor.defaultId,
    );
    return <ProjectDescriptor>[
      if (!hasDefault)
        ProjectDescriptor(id: ProjectDescriptor.defaultId, name: '未分类项目'),
      ...projects,
    ];
  }

  Future<ProjectDescriptor?> read(String id) async {
    final ResultSet rows = _database.select(
      'SELECT id, name, root_path, created_ms FROM project_rows '
      'WHERE id=? AND deleted=0',
      <Object?>[id],
    );
    if (rows.isEmpty) return null;
    final Row row = rows.first;
    return ProjectDescriptor(
      id: row['id'] as String,
      name: (row['name'] as String?) ?? '',
      rootPath: (row['root_path'] as String?) ?? '',
      createdMs: (row['created_ms'] as int?) ?? 0,
    );
  }

  Future<void> upsert(ProjectDescriptor project) async {
    _database.execute(
      'INSERT OR REPLACE INTO project_rows('
      'id, name, root_path, created_ms, deleted'
      ') VALUES (?,?,?,?,0)',
      <Object?>[
        project.id,
        project.name,
        project.rootPath,
        project.createdMs == 0
            ? DateTime.now().millisecondsSinceEpoch
            : project.createdMs,
      ],
    );
  }

  Future<void> delete(String id) async {
    if (id == ProjectDescriptor.defaultId) {
      throw const FormatException('默认项目不能删除。');
    }
    _database.execute('UPDATE project_rows SET deleted=1 WHERE id=?', <Object?>[
      id,
    ]);
  }

  /// 近期出现过记忆的项目标识，用于为尚未登记的项目补出显示名。
  Future<List<String>> memoryProjectIds() async => <String>[
    for (final Row row in _database.select(
      r"SELECT DISTINCT json_extract(payload,'$.projectId') AS pid "
      'FROM learning_records WHERE deleted=0',
    ))
      if ((row['pid'] as String?)?.trim().isNotEmpty ?? false)
        (row['pid'] as String).trim(),
  ];
}
