import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';

import 'sqlite_test_env.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;
  late SqliteContentRepository content;
  late SqliteTodoRepository todos;
  late TrashStore trash;

  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    content = SqliteContentRepository(database);
    todos = SqliteTodoRepository(database);
    trash = TrashStore(database);
  });

  tearDown(() {
    database.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  ContentEntity entity(
    String id, {
    String title = '内容',
    ContentKind kind = ContentKind.document,
    String? parentId,
  }) => ContentEntity(
    id: id,
    kind: kind,
    title: title,
    parentId: parentId,
    createdMs: 10,
    updatedMs: 100,
  );

  test('软删除的内容出现在回收站，正文原样保留', () async {
    await content.insert(
      entity('d1', title: '旅行计划'),
      body: ContentBody(contentId: 'd1', body: '# 正文', updatedMs: 100),
    );
    await content.softDelete('d1', deletedAtMs: 500);

    final List<TrashEntry> entries = trash.scan();
    expect(entries, hasLength(1));
    expect(entries.single.id, 'd1');
    expect(entries.single.title, '旅行计划');
    expect(entries.single.isTodo, isFalse);
    expect(await content.readBody('d1'), isNotNull);
  });

  test('恢复后内容回到列表，删除时间清空', () async {
    await content.insert(entity('d1', title: '旅行计划'));
    await content.softDelete('d1', deletedAtMs: 500);
    await trash.restoreContent('d1', now: 900);

    expect(trash.scan(), isEmpty);
    final ContentEntity? restored = await content.findById('d1');
    expect(restored, isNotNull);
    expect(restored!.deletedAtMs, isNull);
    expect(restored.updatedMs, 900);
  });

  test('文件夹与同批删除的子项只列一条，计数含子项', () async {
    await content.insert(entity('f1', title: '会议', kind: ContentKind.folder));
    await content.insert(
      entity('d1', title: '周会纪要', parentId: 'f1'),
    );
    await content.softDelete('f1', deletedAtMs: 500);
    await content.softDelete('d1', deletedAtMs: 500);

    final List<TrashEntry> entries = trash.scan();
    expect(entries, hasLength(1));
    expect(entries.single.id, 'f1');
    expect(entries.single.count, 2);
  });

  test('恢复文件夹连同子项一起回到原位', () async {
    await content.insert(entity('f1', title: '会议', kind: ContentKind.folder));
    await content.insert(entity('d1', title: '周会纪要', parentId: 'f1'));
    await content.softDelete('f1', deletedAtMs: 500);
    await content.softDelete('d1', deletedAtMs: 500);

    await trash.restoreContent('f1', now: 900);
    final ContentEntity? child = await content.findById('d1');
    expect(child, isNotNull);
    expect(child!.parentId, 'f1');
  });

  test('父级仍在回收站时，单独恢复的子项提到根级而不是继续隐藏', () async {
    await content.insert(entity('f1', title: '会议', kind: ContentKind.folder));
    await content.insert(entity('d1', title: '周会纪要', parentId: 'f1'));
    // 父子删除时间不同：两次独立操作，回收站里是两条。
    await content.softDelete('d1', deletedAtMs: 500);
    await content.softDelete('f1', deletedAtMs: 700);
    expect(trash.scan(), hasLength(2));

    await trash.restoreContent('d1', now: 900);
    final ContentEntity? child = await content.findById('d1');
    expect(child!.parentId, isNull);
  });

  test('彻底删除内容会移除正文、标签与链接索引', () async {
    await content.insert(
      entity('d1', title: '旅行计划'),
      body: ContentBody(contentId: 'd1', body: '内容', updatedMs: 100),
    );
    database.execute(
      'INSERT INTO entity_tags(entity_id,tag_id,created_ms) VALUES (?,?,?)',
      <Object?>['d1', 't1', 1],
    );
    database.execute(
      'INSERT INTO links(source_id,target_id,kind,created_ms) VALUES (?,?,?,?)',
      <Object?>['d1', 'd2', 'reference', 1],
    );
    database.execute(
      'INSERT INTO recent_content_rows(content_id,opened_ms) VALUES (?,?)',
      <Object?>['d1', 1],
    );
    await content.softDelete('d1', deletedAtMs: 500);
    await trash.purgeContent('d1');

    expect(trash.scan(), isEmpty);
    expect(await content.findById('d1', includeDeleted: true), isNull);
    expect(
      database.select(
        'SELECT 1 FROM content_body_rows WHERE content_id=?',
        <Object?>['d1'],
      ),
      isEmpty,
    );
    expect(
      database.select('SELECT 1 FROM entity_tags WHERE entity_id=?', <Object?>[
        'd1',
      ]),
      isEmpty,
    );
    expect(
      database.select('SELECT 1 FROM links WHERE source_id=?', <Object?>['d1']),
      isEmpty,
    );
    expect(
      database.select(
        'SELECT 1 FROM recent_content_rows WHERE content_id=?',
        <Object?>['d1'],
      ),
      isEmpty,
    );
  });

  test('彻底删除文件夹连同子项一起清除', () async {
    await content.insert(entity('f1', title: '会议', kind: ContentKind.folder));
    await content.insert(entity('d1', title: '周会纪要', parentId: 'f1'));
    await content.softDelete('f1', deletedAtMs: 500);
    await content.softDelete('d1', deletedAtMs: 500);

    await trash.purgeContent('f1');
    expect(await content.findById('f1', includeDeleted: true), isNull);
    expect(await content.findById('d1', includeDeleted: true), isNull);
  });

  test('删除待办时保留附属笔记的关联，恢复时一并回来', () async {
    await content.insert(
      entity('n1', title: '过程记录', kind: ContentKind.todoNote),
      body: ContentBody(contentId: 'n1', body: '细节', updatedMs: 100),
    );
    await todos.insert(
      TodoItem(
        id: 't1',
        projectId: 'default',
        title: '排查终端问题',
        createdMs: 10,
        updatedMs: 10,
      ),
    );
    database.execute(
      'INSERT INTO task_node_notes(task_node_id,note_id,created_ms) VALUES (?,?,?)',
      <Object?>['t1', 'n1', 20],
    );
    await todos.softDelete('t1', deletedAtMs: 500);

    // 关联行仍在：否则恢复待办也找不回这条笔记。
    expect(
      database.select('SELECT note_id FROM task_node_notes WHERE task_node_id=?', <Object?>['t1']),
      hasLength(1),
    );
    // 附属笔记随待办出入，不单独占一条回收站记录。
    final List<TrashEntry> entries = trash.scan();
    expect(entries, hasLength(1));
    expect(entries.single.id, 't1');
    expect(entries.single.isTodo, isTrue);
    expect(entries.single.count, 2);

    await trash.restoreTodo('t1', now: 900);
    expect(
      (await todos.findById('t1'))!.deletedAtMs,
      isNull,
    );
    expect((await content.findById('n1'))!.deletedAtMs, isNull);
  });

  test('待办的子任务在同一次删除中一起进出回收站', () async {
    await todos.insert(
      TodoItem(
        id: 't1',
        projectId: 'default',
        title: '父任务',
        createdMs: 10,
        updatedMs: 10,
      ),
    );
    await todos.insert(
      TodoItem(
        id: 't2',
        projectId: 'default',
        parentId: 't1',
        title: '子任务',
        createdMs: 20,
        updatedMs: 20,
      ),
    );
    await todos.softDelete('t1', deletedAtMs: 500);
    await todos.softDelete('t2', deletedAtMs: 500);

    final List<TrashEntry> entries = trash.scan();
    expect(entries, hasLength(1));
    expect(entries.single.count, 2);

    await trash.purgeTodo('t1');
    expect(await todos.findById('t1'), isNull);
    expect(await todos.findById('t2'), isNull);
  });

  test('彻底删除待办清理关联与活动记录', () async {
    await todos.insert(
      TodoItem(
        id: 't1',
        projectId: 'default',
        title: '排查',
        createdMs: 10,
        updatedMs: 10,
      ),
    );
    database.execute(
      'INSERT INTO task_node_issues(id,task_node_id,message,severity,created_ms,updated_ms) '
      'VALUES (?,?,?,?,?,?)',
      <Object?>['i1', 't1', '卡住了', 'warning', 1, 1],
    );
    await todos.softDelete('t1', deletedAtMs: 500);
    await trash.purgeTodo('t1');

    expect(trash.scan(), isEmpty);
    expect(
      database.select('SELECT 1 FROM task_node_issues WHERE task_node_id=?', <Object?>['t1']),
      isEmpty,
    );
    // 删除动作本身写下的活动记录随待办一起清掉。
    expect(
      database.select('SELECT 1 FROM todo_activity_rows WHERE todo_id=?', <Object?>['t1']),
      isEmpty,
    );
  });

  test('清空回收站移除全部内容与待办', () async {
    await content.insert(entity('d1', title: '文档'));
    await todos.insert(
      TodoItem(
        id: 't1',
        projectId: 'default',
        title: '待办',
        createdMs: 10,
        updatedMs: 10,
      ),
    );
    await content.softDelete('d1', deletedAtMs: 500);
    await todos.softDelete('t1', deletedAtMs: 500);
    expect(trash.scan(), hasLength(2));

    await trash.empty();
    expect(trash.scan(), isEmpty);
    expect(await content.findById('d1', includeDeleted: true), isNull);
    expect(await todos.findById('t1'), isNull);
  });

  test('回收站列出条目不包含未删除内容', () async {
    await content.insert(entity('d1', title: '还在的文档'));
    await content.insert(entity('d2', title: '删掉的文档'));
    await content.softDelete('d2', deletedAtMs: 500);
    expect(trash.scan().map((TrashEntry entry) => entry.id), <String>['d2']);
  });
}
