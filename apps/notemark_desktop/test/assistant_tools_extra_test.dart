import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:path/path.dart' as p;

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_extra_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用。
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return (root: root, paths: paths);
  }

  Future<Map<String, dynamic>> call(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) async => jsonDecode(
    await executor.execute(
      AssistantToolCall(
        id: 'call',
        name: name,
        argumentsJson: jsonEncode(args),
      ),
    ),
  ) as Map<String, dynamic>;

  test('笔记读取、编辑器快照与块操作', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteContentRepository content = SqliteContentRepository(database);
    await content.insert(
      const ContentEntity(
        id: 'n1',
        kind: ContentKind.note,
        title: '块笔记',
        createdMs: 1,
        updatedMs: 1,
      ),
      body: const ContentBody(
        contentId: 'n1',
        body: '第一段\n\n第二段\n\n第三段',
        updatedMs: 1,
      ),
    );
    database.close();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      clock: () => DateTime.fromMillisecondsSinceEpoch(2000),
    );

    final Map<String, dynamic> note = await call(
      executor,
      'read_note',
      <String, dynamic>{'id': 'n1'},
    );
    expect(note['body'], contains('第一段'));

    final Map<String, dynamic> editor = await call(
      executor,
      'read_richtext_editor',
      <String, dynamic>{'id': 'n1'},
    );
    expect(editor['snapshotToken'], isNotEmpty);

    final Map<String, dynamic> inserted = await call(
      executor,
      'insert_block',
      <String, dynamic>{'id': 'n1', 'index': 1, 'text': '插入段'},
    );
    expect(inserted['blocks'], 4);

    final Map<String, dynamic> deleted = await call(
      executor,
      'delete_block',
      <String, dynamic>{'id': 'n1', 'index': 0},
    );
    expect(deleted['blocks'], 3);

    final Map<String, dynamic> moved = await call(
      executor,
      'move_block',
      <String, dynamic>{'id': 'n1', 'from': 0, 'to': 2},
    );
    expect(moved['blocks'], 3);
  });

  test('补丁、全文替换与批量写入', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteContentRepository content = SqliteContentRepository(database);
    await content.insert(
      const ContentEntity(
        id: 'n1',
        kind: ContentKind.note,
        title: '补丁笔记',
        createdMs: 1,
        updatedMs: 1,
      ),
      body: const ContentBody(
        contentId: 'n1',
        body: '第一段\n第二段\n第三段',
        updatedMs: 1,
      ),
    );
    database.close();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );

    final Map<String, dynamic> patched = await call(
      executor,
      'apply_patch',
      <String, dynamic>{'id': 'n1', 'patch': '-第二段\n+新的第二段'},
    );
    expect(patched['changed'], isTrue);

    final Map<String, dynamic> replaced = await call(
      executor,
      'replace_text',
      <String, dynamic>{'id': 'n1', 'oldText': '第三段', 'newText': '结尾'},
    );
    expect(replaced['changed'], isTrue);

    final List<dynamic> written = jsonDecode(
      await executor.execute(
        const AssistantToolCall(
          id: 'batch',
          name: 'write_notes',
          argumentsJson: '{"items":[{"id":"n1","body":"批量结果"}]}',
        ),
      ),
    ) as List<dynamic>;
    expect(written, hasLength(1));
    final append = await call(executor, 'edit_note', {
      'action': 'append',
      'id': 'missing',
      'text': '不要写入',
    });
    expect(append['ok'], isFalse);
    expect(append['code'], 'not_found');
    expect(append, isNot(contains('appended')));
    final partial = await call(executor, 'write_notes', {
      'items': [
        {'id': 'n1', 'body': '批量结果'},
        {'id': 'missing', 'body': '不要写入'},
      ],
    });
    expect(partial['ok'], isFalse);
    expect(partial['code'], 'batch_failed');
    expect(partial['items'], hasLength(2));

    final Map<String, dynamic> read = await call(
      executor,
      'read_note',
      <String, dynamic>{'id': 'n1'},
    );
    expect(read['body'], '批量结果');
  });

  test('附件关联、文件移动与删除', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteContentRepository content = SqliteContentRepository(database);
    await content.insert(
      const ContentEntity(
        id: 'n1',
        kind: ContentKind.note,
        title: '附件笔记',
        createdMs: 1,
        updatedMs: 1,
      ),
      body: const ContentBody(contentId: 'n1', body: '', updatedMs: 1),
    );
    database.execute(
      "INSERT INTO file_objects(id, created_at, local_path, mime_type, "
      "byte_size, sha256, payload) VALUES "
      "('f1', 1, '', 'text/plain', 0, 'x', '{}')",
    );
    database.close();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );

    final Map<String, dynamic> attached = await call(
      executor,
      'insert_attachment',
      <String, dynamic>{'contentId': 'n1', 'fileId': 'f1'},
    );
    expect(attached['attached'], isTrue);

    final Directory attachments = Directory(
      p.join(p.dirname(space.paths.databaseFile('s1')), 'attachments', 'docs'),
    )..createSync(recursive: true);
    File(p.join(attachments.path, 'a.txt')).writeAsStringSync('移动前');
    final Map<String, dynamic> moved = await call(
      executor,
      'move_file',
      <String, dynamic>{'from': 'docs/a.txt', 'to': 'docs/b.txt'},
    );
    expect(File(moved['path'] as String).existsSync(), isTrue);

    final Map<String, dynamic> deleted = await call(
      executor,
      'delete_file',
      <String, dynamic>{'path': 'docs/b.txt'},
    );
    expect(deleted['deleted'], isTrue);
  });

  test('工具定义与结果卡片', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );

    expect(desktopToolSpecsByName, isNot(contains('read_tool')));
    expect(
      desktopToolSpecsByName['read_note']!.tool.description,
      contains('笔记'),
    );

    final Map<String, dynamic> card = await call(
      executor,
      'show_result_card',
      <String, dynamic>{'title': '结果', 'body': '内容'},
    );
    expect((card['card'] as Map<String, dynamic>)['title'], '结果');
  });

  test('sub_agent 单一入口派发单个与并行任务，并按任务转交附件 id', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    database.execute(
      "INSERT INTO file_objects(id, created_at, local_path, mime_type, "
      "byte_size, sha256, payload) VALUES "
      "('file-a', 1, '', 'image/png', 0, 'x', '{}'), "
      "('file-b', 1, '', 'text/plain', 0, 'x', '{}'), "
      "('file-c', 1, '', 'text/plain', 0, 'x', '{}')",
    );
    database.close();
    final List<String> tasks = <String>[];
    final List<List<String>> attachments = <List<String>>[];
    final List<String?> names = <String?>[];
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      subAgentStarter: (assignment, tools) async {
        tasks.add(assignment.task);
        attachments.add(assignment.attachments);
        names.add(assignment.name);
        return 'agent-${tasks.length}';
      },
    );

    final Map<String, dynamic> run = await call(
      executor,
      'sub_agent',
      <String, dynamic>{
        'tasks': [
          {
            'task': '检查一',
            'attachments': ['file-a', 'file-b'],
          },
        ],
      },
    );
    expect((run['runs'] as List).map((r) => r['run_id']), <String>['agent-1']);
    expect(attachments.single, <String>['file-a', 'file-b']);

    final Map<String, dynamic> delegate = await call(
      executor,
      'sub_agent',
      <String, dynamic>{
        'tasks': <Map<String, dynamic>>[
          <String, dynamic>{'task': '检查二'},
          <String, dynamic>{
            'task': '检查三',
            'attachments': <String>['file-c'],
          },
        ],
      },
    );
    expect((delegate['runs'] as List).map((r) => r['run_id']), <String>[
      'agent-2',
      'agent-3',
    ]);
    expect(tasks, <String>['检查一', '检查二', '检查三']);
    expect(attachments, <List<String>>[
      <String>['file-a', 'file-b'],
      <String>[],
      <String>['file-c'],
    ]);
  });
}
