import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_todo_tools_');
    addTearDown(() => root.deleteSync(recursive: true));
    paths = NotemarkV2PathsImpl(root.path);
    // 先建库并关掉，执行器随后按同一路径自行打开。
    NotemarkDatabase.openSpace(paths.databaseFile('s1')).close();
  });

  DesktopToolExecutor executorFor({
    AssistantDataPermissions permissions = AssistantDataPermissions.all,
  }) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    allowWrites: true,
    mode: AssistantPermissionMode.acceptEdits,
    dataPermissions: permissions,
    clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
  );

  Future<String> raw(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) => executor.execute(
    AssistantToolCall(id: 'call', name: name, argumentsJson: jsonEncode(args)),
  );

  Future<Map<String, dynamic>> call(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) async =>
      jsonDecode(await raw(executor, name, args)) as Map<String, dynamic>;

  /// 直接落库造一条待办；返回 id。
  String seedTodo(
    String id, {
    String title = '待办',
    String projectId = 'default',
    String? parentId,
    bool deleted = false,
  }) {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      database.execute(
        'INSERT INTO todo_rows(id,project_id,parent_id,order_index,title,completed,'
        'metadata_json,created_ms,updated_ms,deleted_at) VALUES (?,?,?,?,?,?,?,?,?,?)',
        <Object?>[
          id,
          projectId,
          parentId,
          0,
          title,
          0,
          '{}',
          10,
          10,
          deleted ? 500 : null,
        ],
      );
    } finally {
      database.close();
    }
    return id;
  }

  /// 直接落库造一条内容并挂到待办上；返回内容 id。
  String seedAttachedNote(
    String todoId,
    String noteId, {
    String kind = 'todoNote',
    String title = '过程记录',
    String body = '正文',
  }) {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      database.execute(
        'INSERT INTO content_rows(id,kind,title,order_index,created_ms,updated_ms,'
        'metadata_json) VALUES (?,?,?,?,?,?,?)',
        <Object?>[noteId, kind, title, 0, 10, 10, '{}'],
      );
      database.execute(
        'INSERT INTO content_body_rows(content_id,body,format,updated_ms) '
        'VALUES (?,?,?,?)',
        <Object?>[noteId, body, ContentFormats.markdown, 10],
      );
      database.execute(
        'INSERT INTO task_node_notes(task_node_id,note_id,created_ms) '
        'VALUES (?,?,?)',
        <Object?>[todoId, noteId, 20],
      );
    } finally {
      database.close();
    }
    return noteId;
  }

  test('列表返回项目、父级与更新时间，并用 limit/offset 分页', () async {
    final DesktopToolExecutor executor = executorFor();
    for (int index = 0; index < 3; index++) {
      seedTodo('todo-$index', title: '第 $index 条');
    }

    final Map<String, dynamic> first = await call(
      executor,
      'read_todos',
      <String, dynamic>{'limit': 2},
    );
    expect(first['ok'], isTrue);
    expect(first['count'], 2);
    expect(first['hasMore'], isTrue);
    expect(first['nextOffset'], 2);
    final Map<String, dynamic> row =
        (first['items'] as List<dynamic>).first as Map<String, dynamic>;
    expect(row.keys, containsAll(<String>['id', 'title', 'completed']));
    expect(row['projectId'], 'default');
    expect(row['parentId'], isNull);
    expect(row['updatedMs'], isA<int>());

    final Map<String, dynamic> second = await call(
      executor,
      'read_todos',
      <String, dynamic>{'limit': 2, 'offset': 2},
    );
    expect(second['count'], 1);
    expect(second['hasMore'], isFalse);
    expect(second.containsKey('nextOffset'), isFalse);
  });

  test('单条读取带关联计数；已删除的待办按未找到处理', () async {
    final DesktopToolExecutor executor = executorFor();
    seedTodo('todo-live', title: '活着的');
    seedAttachedNote('todo-live', 'note-1');
    seedTodo('todo-gone', title: '已删除', deleted: true);

    final Map<String, dynamic> live = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'get', 'id': 'todo-live'},
    );
    expect(live['title'], '活着的');
    expect(live['noteCount'], 1);
    expect(live['fileCount'], 0);

    final Map<String, dynamic> gone = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'get', 'id': 'todo-gone'},
    );
    expect(gone['ok'], isFalse);
    expect(gone['code'], 'missing_todo');
    expect(gone['retriable'], isFalse);
  });

  test('删除不存在的待办返回结构化失败，不再伪造 deleted', () async {
    final DesktopToolExecutor executor = executorFor();
    final Map<String, dynamic> missing = await call(
      executor,
      'todo_update',
      <String, dynamic>{'action': 'delete', 'id': 'nope'},
    );
    expect(missing['ok'], isFalse);
    expect(missing['code'], 'missing_todo');
    expect(missing.containsKey('deleted'), isFalse);
  });

  test('删父待办连同子任务与附属笔记进回收站，restore 一起回来', () async {
    final DesktopToolExecutor executor = executorFor();
    seedTodo('todo-parent', title: '父任务');
    seedTodo('todo-child', title: '子任务', parentId: 'todo-parent');
    seedAttachedNote('todo-parent', 'note-owned');

    final Map<String, dynamic> deleted = await call(
      executor,
      'todo_update',
      <String, dynamic>{'action': 'delete', 'id': 'todo-parent'},
    );
    expect(deleted['deleted'], isTrue);

    // 子项与附属笔记同批消失：列表里只剩空，get 也是未找到。
    final Map<String, dynamic> list = await call(executor, 'read_todos', {});
    expect(list['count'], 0);
    for (final String id in <String>['todo-parent', 'todo-child']) {
      final Map<String, dynamic> probe = await call(
        executor,
        'read_todos',
        <String, dynamic>{'action': 'get', 'id': id},
      );
      expect(probe['code'], 'missing_todo', reason: id);
    }

    final Map<String, dynamic> restored = await call(
      executor,
      'todo_update',
      <String, dynamic>{'action': 'restore', 'id': 'todo-parent'},
    );
    expect(restored['restored'], isTrue);

    final Map<String, dynamic> after = await call(executor, 'read_todos', {});
    expect(after['count'], 2);
    final Map<String, dynamic> notes = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'notes', 'id': 'todo-parent'},
    );
    expect((notes['items'] as List<dynamic>).single['id'], 'note-owned');
  });

  test('待办笔记按类型列出并可读正文，笔记域关闭时被略去', () async {
    seedTodo('todo-1');
    seedAttachedNote('todo-1', 'note-owned', title: '附属笔记', body: '细节');
    seedAttachedNote(
      'todo-1',
      'note-linked',
      kind: 'note',
      title: '关联笔记',
      body: '外部正文',
    );
    seedAttachedNote(
      'todo-1',
      'doc-linked',
      kind: 'document',
      title: '关联文档',
      body: '文档正文',
    );

    final DesktopToolExecutor open = executorFor();
    final Map<String, dynamic> all = await call(
      open,
      'read_todos',
      <String, dynamic>{'action': 'notes', 'id': 'todo-1'},
    );
    expect(all['count'], 3);
    expect(
      (all['items'] as List<dynamic>).map(
        (dynamic it) => (it as Map<String, dynamic>)['id'],
      ),
      containsAll(<String>['note-owned', 'note-linked', 'doc-linked']),
    );
    expect(all.containsKey('omitted'), isFalse);

    final Map<String, dynamic> body = await call(
      open,
      'read_todos',
      <String, dynamic>{
        'action': 'note',
        'id': 'todo-1',
        'noteId': 'note-owned',
      },
    );
    expect(body['body'], contains('细节'));
    expect(body['kind'], 'todoNote');

    // 只放行待办任务：附属笔记仍可见，笔记与知识库那两条被略去并计数。
    final DesktopToolExecutor todoOnly = executorFor(
      permissions: const AssistantDataPermissions(
        read: <AssistantDataDomain>{AssistantDataDomain.todos},
      ),
    );
    final Map<String, dynamic> filtered = await call(
      todoOnly,
      'read_todos',
      <String, dynamic>{'action': 'notes', 'id': 'todo-1'},
    );
    expect(filtered['count'], 1);
    expect(
      (filtered['items'] as List<dynamic>).single,
      containsPair('id', 'note-owned'),
    );
    expect(filtered['omitted'], <String, int>{'notes': 1, 'knowledge': 1});

    // 参数级拒绝沿用纯文本，与其它权限提示一致。
    final String denied = await raw(todoOnly, 'read_todos', <String, dynamic>{
      'action': 'note',
      'id': 'todo-1',
      'noteId': 'note-linked',
    });
    expect(denied, contains('笔记读取'));
  });

  test('读不属于该待办的笔记明确失败，不泄漏其它内容正文', () async {
    seedTodo('todo-1');
    seedAttachedNote('todo-1', 'note-owned');
    seedTodo('todo-2');
    seedAttachedNote('todo-2', 'note-elsewhere', title: '别处的笔记');

    final Map<String, dynamic> result = await call(
      executorFor(),
      'read_todos',
      <String, dynamic>{
        'action': 'note',
        'id': 'todo-1',
        'noteId': 'note-elsewhere',
      },
    );
    expect(result['ok'], isFalse);
    expect(result['code'], 'note_not_attached');
    expect(result.containsKey('body'), isFalse);
  });

  test('改父级校验同项目与成环，换项目移动顺带改归属', () async {
    final DesktopToolExecutor executor = executorFor();
    seedTodo('todo-a', title: 'A');
    seedTodo('todo-b', title: 'B');
    seedTodo('todo-c', title: 'C', parentId: 'todo-b');
    seedTodo('todo-x', title: 'X', projectId: 'other');

    final String toSelf = await raw(executor, 'todo_update', <String, dynamic>{
      'id': 'todo-b',
      'parentId': 'todo-b',
    });
    expect(toSelf, contains('自己'));

    final String toChild = await raw(executor, 'todo_update', <String, dynamic>{
      'id': 'todo-b',
      'parentId': 'todo-c',
    });
    expect(toChild, contains('子项'));

    final String crossProject = await raw(
      executor,
      'todo_update',
      <String, dynamic>{'id': 'todo-b', 'parentId': 'todo-x'},
    );
    expect(crossProject, contains('不属于项目'));

    final Map<String, dynamic> moved = await call(
      executor,
      'todo_update',
      <String, dynamic>{'id': 'todo-a', 'parentId': 'todo-b'},
    );
    expect(moved['ok'], isTrue);
    final Map<String, dynamic> read = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'get', 'id': 'todo-a'},
    );
    expect(read['parentId'], 'todo-b');

    // 空串表示移回顶层。
    await call(executor, 'todo_update', <String, dynamic>{
      'id': 'todo-a',
      'parentId': '',
    });
    final Map<String, dynamic> back = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'get', 'id': 'todo-a'},
    );
    expect(back['parentId'], isNull);
  });

  test('新建子任务落到指定父项，父项不合法时拒绝', () async {
    final DesktopToolExecutor executor = executorFor();
    seedTodo('todo-parent', title: '父任务');

    final Map<String, dynamic> child = await call(
      executor,
      'todo_update',
      <String, dynamic>{
        'action': 'create',
        'title': '新子任务',
        'parentId': 'todo-parent',
      },
    );
    expect(child['parentId'], 'todo-parent');
    final Map<String, dynamic> read = await call(
      executor,
      'read_todos',
      <String, dynamic>{'action': 'get', 'id': child['id']},
    );
    expect(read['parentId'], 'todo-parent');

    final String orphan = await raw(executor, 'todo_update', <String, dynamic>{
      'action': 'create',
      'title': '孤儿任务',
      'parentId': 'missing-parent',
    });
    expect(orphan, contains('不存在'));
  });

  test('批量改完成态仍然按真实命中计数', () async {
    final DesktopToolExecutor executor = executorFor();
    seedTodo('todo-1');
    seedTodo('todo-2');
    final Map<String, dynamic> result = await call(
      executor,
      'todo_update',
      <String, dynamic>{
        'ids': <String>['todo-1', 'todo-2', 'nope'],
        'completed': true,
      },
    );
    expect(result['ok'], isTrue);
    expect(result['updated'], 2);
    expect(result['missing'], <String>['nope']);
  });
}
