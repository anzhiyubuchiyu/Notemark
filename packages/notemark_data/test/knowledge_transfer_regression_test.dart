import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;
  late LocalDataTransfer transfer;
  late String attachments;
  int sequence = 0;
  setUp(() {
    root = createTempDataRoot();
    attachments = p.join(root.path, 'attachments');
    database = NotemarkDatabase.openSpace(p.join(root.path, 'source.sqlite'));
    sequence = 0;
    transfer = LocalDataTransfer(
      database,
      attachmentsDir: attachments,
      newId: () => 'new-${sequence++}',
      now: () => 100,
    );
  });
  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });
  void content(
    String id,
    String title, {
    String body = '',
    String format = ContentFormats.markdown,
  }) {
    database.execute(
      'INSERT INTO content_rows(id,kind,title,created_ms,updated_ms) VALUES (?,\'note\',?,1,1)',
      <Object?>[id, title],
    );
    database.execute(
      'INSERT INTO content_body_rows(content_id,body,format,updated_ms) VALUES (?,?,?,1)',
      <Object?>[id, body, format],
    );
  }

  String attachment(String id, {String body = 'attachment data'}) {
    Directory(attachments).createSync(recursive: true);
    final String path = p.join(attachments, '$id.bin');
    File(path).writeAsStringSync(body);
    database.execute(
      'INSERT INTO file_objects(id,created_at,local_path,byte_size) VALUES (?,1,?,?)',
      <Object?>[id, path, utf8.encode(body).length],
    );
    return path;
  }

  for (final zip in [false, true]) {
    test('便携${zip ? ' ZIP' : ' JSONL'}保留待办历史且不覆盖其他待办活动', () async {
      database.execute(
        "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('todo','default','原始标题',1,1)",
      );
      database.execute(
        "UPDATE todo_rows SET title='编辑后标题',updated_ms=2 WHERE id='todo'",
      );
      database.execute(
        "UPDATE todo_rows SET completed=1,updated_ms=3 WHERE id='todo'",
      );
      database.execute(
        "INSERT INTO todo_activity_rows(todo_id,created_ms,action,payload) VALUES ('todo',4,'添加笔记','{\"note\":\"原始记录\"}')",
      );
      final sourceHistory = database
          .select(
            "SELECT todo_id,created_ms,action,payload FROM todo_activity_rows WHERE todo_id='todo' ORDER BY id",
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      final target = NotemarkDatabase.openSpace(
        p.join(root.path, 'history-target.sqlite'),
      );
      addTearDown(target.close);
      target.execute(
        "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('unrelated','default','已有待办',9,9)",
      );
      final unrelatedHistory = target
          .select("SELECT * FROM todo_activity_rows WHERE todo_id='unrelated'")
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      final destination = LocalDataTransfer(
        target,
        attachmentsDir: p.join(root.path, 'target-attachments'),
        now: () => 100,
      );
      final jsonl = transfer.exportJsonl();
      final archivePath = p.join(root.path, 'portable-history.zip');
      if (zip) await transfer.exportPortableZip(archivePath);
      Future<TransferResult> import({bool replace = false}) async => zip
          ? destination.importZip(
              File(archivePath).readAsBytesSync(),
              replaceExisting: replace,
            )
          : destination.importJsonl(jsonl, replaceExisting: replace);
      List<Map<String, Object?>> history() => target
          .select(
            "SELECT todo_id,created_ms,action,payload FROM todo_activity_rows WHERE todo_id='todo' ORDER BY id",
          )
          .map((row) => Map<String, Object?>.from(row))
          .toList();
      await import();
      expect(history(), sourceHistory);
      expect(
        target
            .select(
              "SELECT * FROM todo_activity_rows WHERE todo_id='unrelated'",
            )
            .map((row) => Map<String, Object?>.from(row))
            .toList(),
        unrelatedHistory,
      );
      target.execute(
        "UPDATE todo_rows SET title='本地修改',updated_ms=8 WHERE id='todo'",
      );
      final localHistory = history();
      await import();
      expect(history(), localHistory, reason: '跳过已有待办时保留本地活动');
      expect(
        target
            .select("SELECT title FROM todo_rows WHERE id='todo'")
            .single['title'],
        '本地修改',
      );
      await import(replace: true);
      expect(history(), sourceHistory, reason: '覆盖时替换完整历史，不保留导入触发器生成的重复活动');
      await import(replace: true);
      expect(history(), sourceHistory, reason: '重复覆盖不会增加历史');
      expect(
        target
            .select(
              "SELECT * FROM todo_activity_rows WHERE todo_id='unrelated'",
            )
            .map((row) => Map<String, Object?>.from(row))
            .toList(),
        unrelatedHistory,
      );
    });
  }

  test('旧便携数据没有活动记录时仍生成待办创建活动', () {
    final text =
        '${jsonEncode({'type': 'notemark-portable', 'version': 1})}\n${jsonEncode({
          'table': 'todo_rows',
          'row': {'id': 'legacy', 'project_id': 'default', 'title': '旧格式', 'created_ms': 1, 'updated_ms': 1},
        })}\n';
    transfer.importJsonl(text);
    expect(
      database
          .select(
            "SELECT action FROM todo_activity_rows WHERE todo_id='legacy'",
          )
          .single['action'],
      '创建待办',
    );
  });

  test('删除待办项目保留子树并追加到未关联项目顺序', () {
    database.execute(
      'INSERT INTO content_rows(id,kind,title,created_ms,updated_ms) VALUES (?,?,?,?,?)',
      <Object?>['project', ContentKind.todoProject.wireName, '项目', 1, 1],
    );
    database.execute(
      "INSERT INTO todo_rows(id,project_id,parent_id,title,order_index,created_ms,updated_ms) VALUES ('existing','default',NULL,'已有',7,1,1),('root','project',NULL,'根',0,1,1),('child','project','root','子',0,1,1)",
    );
    KnowledgeStore(database).deleteTodoProject('project', 10);
    expect(
      database
          .select("SELECT deleted_at FROM content_rows WHERE id='project'")
          .single['deleted_at'],
      10,
    );
    expect(
      database
          .select("SELECT project_id,parent_id FROM todo_rows WHERE id='child'")
          .single['project_id'],
      'default',
    );
    expect(
      database
          .select("SELECT parent_id FROM todo_rows WHERE id='child'")
          .single['parent_id'],
      'root',
    );
    expect(
      database
          .select("SELECT order_index FROM todo_rows WHERE id='root'")
          .single['order_index'],
      8,
    );
    expect(
      database.select('SELECT id FROM todo_rows WHERE deleted_at IS NOT NULL'),
      isEmpty,
    );
  });

  test('恢复缺失附件清除原空间路径并标记缺失', () async {
    final oldPath = attachment('missing');
    File(oldPath).deleteSync();
    content('note', '正文', body: '[缺失](${Uri.file(oldPath)})');
    final zip = p.join(root.path, 'missing.zip');
    await transfer.createBackup(zip);
    final target = p.join(root.path, 'missing-restore.sqlite'),
        destination = p.join(root.path, 'missing-attachments');
    await LocalDataTransfer.restoreBackup(
      File(zip).readAsBytesSync(),
      databaseFile: target,
      attachmentsDir: destination,
      spaceId: 'new',
      spaceName: '恢复',
    );
    final restored = NotemarkDatabase.openSpace(target);
    try {
      expect(
        restored
            .select("SELECT local_path FROM file_objects WHERE id='missing'")
            .single['local_path'],
        isNull,
      );
      expect(AttachmentInventory(restored).scan().single.missing, isTrue);
      final body =
          restored
                  .select(
                    "SELECT body FROM content_body_rows WHERE content_id='note'",
                  )
                  .single['body']
              as String;
      expect(body, contains('missing-attachments'));
      expect(body, isNot(contains(Uri.file(oldPath).toString())));
    } finally {
      restored.close();
    }
  });

  test('较新数据库备份拒绝恢复且清理未注册目标文件', () async {
    database.execute('PRAGMA user_version=999');
    final zip = p.join(root.path, 'future.zip');
    await transfer.createBackup(zip);
    final target = p.join(root.path, 'future-restore', 'space.sqlite');
    await expectLater(
      LocalDataTransfer.restoreBackup(
        File(zip).readAsBytesSync(),
        databaseFile: target,
        attachmentsDir: p.join(root.path, 'future-attachments'),
        spaceId: 'new',
        spaceName: '未来',
      ),
      throwsFormatException,
    );
    expect(File(target).existsSync(), isFalse);
    expect(File('$target-wal').existsSync(), isFalse);
  });

  test('标签、链接集、最近内容与自动双链真实持久化', () async {
    content('a', '甲', body: '[[乙]]');
    content('b', '乙');
    final store = KnowledgeStore(database);
    store.saveTag(const Tag(id: 'tag', name: '工作', createdMs: 1));
    store.setTags('a', <String>{'tag'}, 2);
    store.saveSet(const LinkSet(id: 'set', name: '资料', createdMs: 1));
    store.setMembers('set', <String>{'a', 'b'}, 2);
    store.recordOpened('a', 5);
    store.recordOpened('b', 6);
    database.execute(
      "INSERT INTO links(source_id,target_id,kind,created_ms) VALUES ('b','a','reference',1)",
    );
    expect(await store.rebuildLinks(), 1);
    var snapshot = await store.snapshot();
    expect(snapshot.links, hasLength(2));
    expect(snapshot.recentIds, <String>['b', 'a']);
    expect(snapshot.entityTags['a'], contains('tag'));
    expect(snapshot.members['set'], containsAll(<String>['a', 'b']));
    database.execute(
      "UPDATE content_body_rows SET body='' WHERE content_id='a'",
    );
    expect(await store.rebuildLinks(), 0);
    snapshot = await store.snapshot();
    expect(snapshot.links.single.kind, 'reference');
    store.deleteSet('set');
    store.deleteTag('tag');
    expect(database.select('SELECT * FROM link_set_members'), isEmpty);
    expect(database.select('SELECT * FROM entity_tags'), isEmpty);
  });

  test('待办标签进入知识快照，已删待办不保留标签', () async {
    database.execute(
      "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('t1','default','写周报',1,1)",
    );
    database.execute(
      "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms,deleted_at) VALUES ('t2','default','已删',1,1,500)",
    );
    final store = KnowledgeStore(database);
    store.saveTag(const Tag(id: 'tag', name: '工作', createdMs: 1));
    store.setTags('t1', <String>{'tag'}, 2);
    store.setTags('t2', <String>{'tag'}, 2);
    final snapshot = await store.snapshot();
    expect(snapshot.entityTags['t1'], contains('tag'));
    expect(snapshot.todoTitles, <String, String>{'t1': '写周报'});
    expect(snapshot.entityTags.containsKey('t2'), isFalse);
  });

  test('已删除的附属笔记仍保留类型，标题清空作为不可用标记', () {
    database.execute(
      "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('t1','default','待办',1,1)",
    );
    database.execute(
      "INSERT INTO content_rows(id,kind,title,created_ms,updated_ms,deleted_at) VALUES ('n1','todoNote','过程记录',1,1,500)",
    );
    database.execute(
      'INSERT INTO task_node_notes(task_node_id,note_id,created_ms) VALUES (?,?,?)',
      <Object?>['t1', 'n1', 20],
    );
    final details = TodoDetailsStore(database).load('t1');
    expect(details.noteIds, <String>['n1']);
    expect(details.noteKinds['n1'], 'todoNote');
    expect(details.noteTitles['n1'], '');
  });

  test('旧库升级后重建待办活动触发器并跳过无变化更新', () async {
    final String path = p.join(root.path, 'legacy-v7.sqlite');
    final NotemarkDatabase legacy = NotemarkDatabase.openSpace(path);
    legacy.close();
    // 模拟 v7 旧库：换回旧触发器并把版本降到 7。
    final NotemarkDatabase raw = NotemarkDatabase.open(path);
    raw.execute('DROP TRIGGER IF EXISTS todo_updated_activity');
    raw.execute('''
CREATE TRIGGER todo_updated_activity AFTER UPDATE ON todo_rows
BEGIN
  INSERT INTO todo_activity_rows(todo_id,created_ms,action,payload)
  VALUES (NEW.id,NEW.updated_ms,'更新待办',json_object('title',NEW.title));
END''');
    raw.execute('PRAGMA user_version = 7');
    raw.close();

    final NotemarkDatabase upgraded = NotemarkDatabase.openSpace(path);
    addTearDown(upgraded.close);
    expect(upgraded.select('PRAGMA user_version').single.columnAt(0), 8);
    upgraded.execute(
      "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('t1','default','A',1,1)",
    );
    upgraded.execute(
      "UPDATE todo_rows SET title='A',updated_ms=2 WHERE id='t1'",
    );
    expect(
      upgraded.select(
        "SELECT action FROM todo_activity_rows WHERE todo_id='t1' AND action <> '创建待办'",
      ),
      isEmpty,
    );
    upgraded.execute(
      "UPDATE todo_rows SET title='B',updated_ms=3 WHERE id='t1'",
    );
    expect(
      upgraded.select(
        "SELECT action FROM todo_activity_rows WHERE todo_id='t1' ORDER BY id",
      ).map((row) => row['action']),
      <String>['创建待办', '更新标题'],
    );
  });

  test('无实质变化的更新不写活动记录，重排不产生噪声', () async {
    database.execute(
      "INSERT INTO todo_rows(id,project_id,title,order_index,created_ms,updated_ms) VALUES ('t1','default','A',0,1,1),('t2','default','B',1,1,1)",
    );
    database.execute(
      "UPDATE todo_rows SET order_index=0,updated_ms=2 WHERE id='t1'",
    );
    database.execute(
      "UPDATE todo_rows SET order_index=1,updated_ms=2 WHERE id='t2'",
    );
    expect(
      database.select(
        "SELECT action FROM todo_activity_rows WHERE todo_id IN ('t1','t2') AND action <> '创建待办'",
      ),
      isEmpty,
    );
    database.execute(
      "UPDATE todo_rows SET order_index=1,updated_ms=3 WHERE id='t1'",
    );
    expect(
      database.select(
        "SELECT action FROM todo_activity_rows WHERE todo_id='t1' ORDER BY id",
      ).map((row) => row['action']),
      <String>['创建待办', '更新待办'],
    );
  });

  test('notemark 内部链接参与自动双链索引', () async {
    content('a', '甲', body: '[乙](notemark://documents/b)');
    content('b', '乙');
    final store = KnowledgeStore(database);
    expect(await store.rebuildLinks(), 1);
    final snapshot = await store.snapshot();
    expect(snapshot.links.single.sourceId, 'a');
    expect(snapshot.links.single.targetId, 'b');
    expect(snapshot.links.single.kind, 'body');
  });

  test('普通相对链接按标题建立双链，外部链接不参与', () async {
    content('a', '甲', body: '[乙](乙)\n[外部](https://example.com)');
    content('b', '乙');
    final store = KnowledgeStore(database);
    expect(await store.rebuildLinks(), 1);
    final snapshot = await store.snapshot();
    expect(snapshot.links.single.sourceId, 'a');
    expect(snapshot.links.single.targetId, 'b');
  });

  test('待办关联与历史可读取，解除文件关联移除引用', () {
    database.execute(
      "INSERT INTO todo_rows(id,project_id,title,created_ms,updated_ms) VALUES ('todo','default','父任务',1,1)",
    );
    content('note', '笔记');
    attachment('file');
    final store = TodoDetailsStore(database);
    store.attach('todo', 'note', 'note', 2);
    store.attach('todo', 'file', 'file', 3);
    store.attach('todo', 'link', 'https://example.com', 4);
    store.saveIssue(
      const TaskNodeIssue(
        id: 'issue',
        taskNodeId: 'todo',
        message: '等待回复',
        severity: 'warning',
        createdMs: 5,
        updatedMs: 5,
      ),
    );
    database.execute(
      "UPDATE todo_rows SET completed=1,updated_ms=6 WHERE id='todo'",
    );
    final details = store.load('todo');
    expect(details.noteIds, <String>['note']);
    expect(details.fileIds, <String>['file']);
    expect(details.links, <String>['https://example.com']);
    expect(details.issues.single.message, '等待回复');
    expect(
      details.activity.map((row) => row['action']),
      containsAll(<String>['创建待办', '添加笔记', '添加文件', '添加链接', '记录问题', '完成待办']),
    );
    store.detach('todo', 'file', 'file', 7);
    expect(store.load('todo').fileIds, isEmpty);
    expect(
      database.select("SELECT * FROM file_usages WHERE entity_type='todo'"),
      isEmpty,
    );
  });

  test('引用扫描识别正文和元信息，并清除已经解除的正文引用', () async {
    final String path = attachment('file');
    content('note', '包含附件', body: '[附件](${Uri.file(path)})');
    database.execute(
      "INSERT INTO file_usages(file_id,entity_type,entity_id) VALUES ('file','content','note')",
    );
    final inventory = AttachmentInventory(database);
    expect(inventory.scan().single.unreferenced, isFalse);
    await expectLater(
      inventory.deleteUnreferenced(
        'file',
        attachmentsDir: attachments,
        now: 10,
      ),
      throwsStateError,
    );
    database.execute(
      "UPDATE content_body_rows SET body='' WHERE content_id='note'",
    );
    expect(inventory.scan().single.unreferenced, isTrue);
    database.execute(
      'UPDATE content_rows SET metadata_json=? WHERE id=?',
      <Object?>[
        jsonEncode(<String, Object?>{'coverFileId': 'file'}),
        'note',
      ],
    );
    expect(inventory.scan().single.unreferenced, isFalse);
    database.execute(
      "UPDATE content_rows SET metadata_json='{}' WHERE id='note'",
    );
    await inventory.deleteUnreferenced(
      'file',
      attachmentsDir: attachments,
      now: 10,
    );
    expect(File(path).existsSync(), isFalse);
    expect(inventory.scan(), isEmpty);
  });

  test('草稿和活动正文中的附件不会被当作未引用文件清理', () async {
    final path = attachment('pending-file');
    content('note', '草稿文档');
    final inventory = AttachmentInventory(database);
    final pending = <String, List<String>>{
      'note': [
        jsonEncode({
          'blocks': [
            {'type': 'image', 'source': path},
          ],
        }),
      ],
    };
    expect(
      inventory.scan(additionalBodies: pending).single.unreferenced,
      isFalse,
    );
    await expectLater(
      inventory.deleteUnreferenced(
        'pending-file',
        attachmentsDir: attachments,
        now: 10,
        additionalBodies: pending,
      ),
      throwsStateError,
    );
    expect(File(path).existsSync(), isTrue);
    expect(inventory.scan().single.unreferenced, isTrue);
    await inventory.deleteUnreferenced(
      'pending-file',
      attachmentsDir: attachments,
      now: 11,
    );
    expect(File(path).existsSync(), isFalse);
  });

  test('Markdown 转义的中文空格括号路径仍保护已保存附件', () {
    final path = attachment('带 空格 (最终)');
    final escaped = path
        .replaceAll('\\', '\\\\')
        .replaceAll('(', r'\(')
        .replaceAll(')', r'\)');
    content('note', '转义路径', body: '![封面]($escaped)');
    expect(AttachmentInventory(database).scan().single.unreferenced, isFalse);
  });

  test('附件目录外文件不被清理，缺失文件有明确标记', () async {
    final String path = p.join(root.path, 'external.bin');
    File(path).writeAsStringSync('外部文件');
    database.execute(
      "INSERT INTO file_objects(id,created_at,local_path) VALUES ('outside',1,?)",
      <Object?>[path],
    );
    final inventory = AttachmentInventory(database);
    await expectLater(
      inventory.deleteUnreferenced(
        'outside',
        attachmentsDir: attachments,
        now: 1,
      ),
      throwsStateError,
    );
    expect(File(path).existsSync(), isTrue);
    File(path).deleteSync();
    expect(inventory.scan().single.missing, isTrue);
  });

  test('MD/TXT 导入保留正文与内容种类，JSONL 跳过和替换主键', () {
    transfer.importText('Markdown', '# 标题');
    transfer.importText('文字', '普通文本', plainText: true);
    final rows = database.select('SELECT kind FROM content_rows ORDER BY id');
    expect(rows.map((row) => row['kind']), <String>['document', 'note']);
    expect(
      database.select('SELECT id FROM document_rows').map((row) => row['id']),
      <String>['new-0'],
    );
    final bodies = database.select(
      'SELECT body,format FROM content_body_rows ORDER BY content_id',
    );
    expect(bodies.map((row) => row['body']), <String>['# 标题', '普通文本']);
    expect(bodies.map((row) => row['format']), <String>[
      'markdown',
      'plainText',
    ]);
    final exported = transfer.exportJsonl();
    var result = transfer.importJsonl(exported);
    expect(result.imported, 0);
    expect(result.skipped, 5);
    database.execute("UPDATE content_rows SET title='已改' WHERE id='new-0'");
    result = transfer.importJsonl(exported, replaceExisting: true);
    expect(result.imported, 5);
    expect(
      database
          .select("SELECT title,updated_ms FROM content_rows WHERE id='new-0'")
          .single['title'],
      'Markdown',
    );
    expect(
      database
          .select("SELECT updated_ms FROM content_rows WHERE id='new-0'")
          .single['updated_ms'],
      greaterThan(100),
    );
  });

  test('JSONL 拒绝连接配置和无效后续行，失败不产生部分导入', () {
    final header = jsonEncode(<String, Object?>{
      'type': 'notemark-portable',
      'version': 1,
    });
    expect(
      () => transfer.importJsonl(
        '$header\n${jsonEncode(<String, Object?>{
          'table': 'assistant_connections',
          'row': <String, Object?>{'id': 'secret'},
        })}',
      ),
      throwsFormatException,
    );
    final text =
        '$header\n${jsonEncode(<String, Object?>{
          'table': 'content_rows',
          'row': <String, Object?>{'id': 'valid', 'kind': 'note', 'title': '合法', 'created_ms': 1, 'updated_ms': 1},
        })}\n${jsonEncode(<String, Object?>{
          'table': 'content_body_rows',
          'row': <String, Object?>{'content_id': 'valid', 'body': '缺少必填时间'},
        })}';
    expect(() => transfer.importJsonl(text), throwsA(isA<Exception>()));
    expect(database.select('SELECT * FROM content_rows'), isEmpty);
    expect(
      () => transfer.importJsonl('$header\n{bad json}'),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'line',
          contains('第 2 行'),
        ),
      ),
    );
  });

  test('ZIP 导入拒绝路径越界及重复条目', () {
    final invalid = Archive()
      ..addFile(ArchiveFile.string('../escape.md', 'escape'));
    expect(
      () => LocalDataTransfer.readSafeZip(ZipEncoder().encode(invalid)),
      throwsFormatException,
    );
    final duplicate = Archive()
      ..addFile(ArchiveFile.string('a.md', 'a'))
      ..addFile(ArchiveFile.string('A.md', 'b'));
    expect(
      () => LocalDataTransfer.readSafeZip(ZipEncoder().encode(duplicate)),
      throwsFormatException,
    );
  });

  test('ZIP 中 Markdown 与附件建立本地引用', () async {
    final archive = Archive()
      ..addFile(ArchiveFile.string('folder/note.md', '![图](image.png)'))
      ..addFile(ArchiveFile.bytes('folder/image.png', <int>[1, 2, 3]));
    final result = await transfer.importZip(ZipEncoder().encode(archive));
    expect(result.imported, 1);
    final row = database.select('SELECT local_path FROM file_objects').single;
    final String path = row['local_path'] as String;
    expect(File(path).readAsBytesSync(), <int>[1, 2, 3]);
    expect(
      database.select('SELECT body FROM content_body_rows').single['body'],
      contains(Uri.file(path).toString()),
    );
    expect(AttachmentInventory(database).scan().single.unreferenced, isFalse);
  });

  test('便携 ZIP 往返保留附件与富文本绝对路径', () async {
    final String path = attachment('file', body: 'portable bytes');
    content(
      'note',
      '富文本',
      body: jsonEncode(<String, Object?>{'path': path, 'fileId': 'file'}),
      format: ContentFormats.richTextJson,
    );
    final String zip = p.join(root.path, 'portable.zip');
    await transfer.exportPortableZip(zip);
    final other = NotemarkDatabase.openSpace(p.join(root.path, 'other.sqlite'));
    try {
      final destination = p.join(root.path, 'other-attachments');
      final imported = await LocalDataTransfer(
        other,
        attachmentsDir: destination,
      ).importZip(File(zip).readAsBytesSync());
      expect(imported.imported, 3);
      final String newPath =
          other
                  .select("SELECT local_path FROM file_objects WHERE id='file'")
                  .single['local_path']
              as String;
      expect(newPath, startsWith(destination));
      expect(File(newPath).readAsStringSync(), 'portable bytes');
      final body =
          jsonDecode(
                other
                        .select(
                          "SELECT body FROM content_body_rows WHERE content_id='note'",
                        )
                        .single['body']
                    as String,
              )
              as Map<String, dynamic>;
      expect(body['path'], newPath);
      final count = Directory(destination).listSync().length;
      final repeated = await LocalDataTransfer(
        other,
        attachmentsDir: destination,
      ).importZip(File(zip).readAsBytesSync());
      expect(repeated.imported, 0);
      expect(repeated.skipped, 3);
      expect(Directory(destination).listSync(), hasLength(count));
      expect(
        other
            .select("SELECT local_path FROM file_objects WHERE id='file'")
            .single['local_path'],
        newPath,
      );
    } finally {
      other.close();
    }
  });

  test('备份恢复到新库保留正文和附件，原空间不被改写', () async {
    final String path = attachment('file', body: 'backup bytes');
    content('note', '原空间', body: '[附件](${Uri.file(path)})');
    final String zip = p.join(root.path, 'backup.zip');
    await transfer.createBackup(zip);
    final String target = p.join(root.path, 'restored', 'space.sqlite');
    final String targetAttachments = p.join(
      root.path,
      'restored',
      'attachments',
    );
    await LocalDataTransfer.restoreBackup(
      File(zip).readAsBytesSync(),
      databaseFile: target,
      attachmentsDir: targetAttachments,
      spaceId: 'restored',
      spaceName: '恢复空间',
    );
    final restored = NotemarkDatabase.openSpace(target);
    try {
      expect(restored.quickCheck(), isEmpty);
      expect(
        restored
            .select("SELECT title FROM content_rows WHERE id='note'")
            .single['title'],
        '原空间',
      );
      final String newPath =
          restored
                  .select("SELECT local_path FROM file_objects WHERE id='file'")
                  .single['local_path']
              as String;
      expect(newPath, startsWith(targetAttachments));
      expect(File(newPath).readAsStringSync(), 'backup bytes');
      expect(
        restored
            .select(
              "SELECT body FROM content_body_rows WHERE content_id='note'",
            )
            .single['body'],
        contains(Uri.file(newPath).toString()),
      );
      expect(
        database
            .select("SELECT local_path FROM file_objects WHERE id='file'")
            .single['local_path'],
        path,
      );
      await expectLater(
        LocalDataTransfer.restoreBackup(
          File(zip).readAsBytesSync(),
          databaseFile: target,
          attachmentsDir: targetAttachments,
          spaceId: 'restored',
          spaceName: '恢复空间',
        ),
        throwsStateError,
      );
    } finally {
      restored.close();
    }
  });
}
