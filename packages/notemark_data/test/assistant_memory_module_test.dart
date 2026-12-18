import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;
  late SqliteAssistantMemoryStore memories;
  late SqliteAssistantMemoryModuleStore modules;

  setUp(() async {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    memories = SqliteAssistantMemoryStore(database);
    modules = SqliteAssistantMemoryModuleStore(database);
    await memories.write(
      const AssistantMemoryRecord(
        id: 'm1',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '第一条记忆',
        createdMs: 1,
      ),
    );
    await memories.write(
      const AssistantMemoryRecord(
        id: 'm2',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '第二条记忆',
        createdMs: 2,
      ),
    );
  });

  tearDown(() {
    database.close();
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上文件句柄释放偶尔滞后，忽略清理失败。
    }
  });

  test('创建模块、查看列表与改名', () async {
    final AssistantMemoryModule first = await modules.create(
      name: '项目甲',
      nowMs: 10,
    );
    await modules.create(name: '项目乙', nowMs: 20);

    List<AssistantMemoryModule> listed = await modules.list();
    expect(listed.map((AssistantMemoryModule m) => m.name).toList(), <String>[
      '项目乙',
      '项目甲',
    ]);

    await modules.rename(first.id, '项目甲', '项目甲-改名', nowMs: 30);
    listed = await modules.list();
    expect(listed.map((AssistantMemoryModule m) => m.name).toList(), <String>[
      '项目甲-改名',
      '项目乙',
    ]);
    final AssistantMemoryModule renamed = listed.firstWhere(
      (AssistantMemoryModule m) => m.id == first.id,
    );
    expect(renamed.updatedMs, 30);
  });

  test('消息归属、模块计数与扁平化', () async {
    await modules.create(name: '项目甲', nowMs: 10);

    await modules.assignMessage('m1', '项目甲');
    expect(await modules.countMessages('项目甲'), 1);
    expect(await modules.countMessages(''), 1);

    await modules.moveMessages(<String>['m2'], '项目甲');
    expect(await modules.countMessages('项目甲'), 2);
    expect(await modules.countMessages(''), 0);

    await modules.flatten('项目甲');
    expect(await modules.countMessages('项目甲'), 0);
    expect(await modules.countMessages(''), 2);
    // 扁平化只清空消息归属，模块节点保留。
    expect(await modules.list(), hasLength(1));
  });

  test('合并模块把消息迁移到目标模块并移除来源', () async {
    final AssistantMemoryModule source = await modules.create(
      name: '旧模块',
      nowMs: 10,
    );
    await modules.create(name: '新模块', nowMs: 20);
    await modules.assignMessage('m1', '旧模块');
    await modules.assignMessage('m2', '旧模块');

    await modules.merge(source.id, '旧模块', '新模块', nowMs: 30);

    expect(await modules.countMessages('新模块'), 2);
    expect(await modules.countMessages('旧模块'), 0);
    final List<AssistantMemoryModule> listed = await modules.list();
    expect(listed.map((AssistantMemoryModule m) => m.name).toList(), <String>[
      '新模块',
    ]);
  });

  test('删除模块把消息恢复为未分类', () async {
    final AssistantMemoryModule module = await modules.create(
      name: '待删模块',
      nowMs: 10,
    );
    await modules.assignMessage('m1', '待删模块');

    await modules.delete(module.id, '待删模块', nowMs: 20);

    expect(await modules.list(), isEmpty);
    expect(await modules.countMessages('待删模块'), 0);
    expect(await modules.countMessages(''), 2);
  });

  test('手动归属在删除与扁平化后撤销，分配时标记为手动', () async {
    final AssistantMemoryModule module = await modules.create(
      name: '待处理',
      nowMs: 10,
    );
    await modules.assignMessage('m1', '待处理');
    expect((await memories.read('m1'))!.manualAssignment, isTrue);

    await modules.flatten('待处理');
    final AssistantMemoryRecord flattened = (await memories.read('m1'))!;
    expect(flattened.module, '');
    expect(flattened.manualAssignment, isFalse);

    await modules.assignMessage('m1', '待处理');
    await modules.delete(module.id, '待处理', nowMs: 20);
    final AssistantMemoryRecord deleted = (await memories.read('m1'))!;
    expect(deleted.module, '');
    expect(deleted.manualAssignment, isFalse);
  });

  test('模块 payload 读写项目归属与说明，listForProject 按项目筛选并按路径排序', () async {
    await modules.create(
      name: '研发/编辑器',
      nowMs: 10,
      projectId: 'p1',
      summary: '编辑器与文档渲染',
    );
    await modules.create(name: '研发/索引', nowMs: 20, projectId: 'p1');
    await modules.create(name: '运营', nowMs: 30, projectId: 'p2');
    final AssistantMemoryModule legacy = await modules.create(
      name: '旧模块',
      nowMs: 40,
    );

    final List<AssistantMemoryModule> all = await modules.list();
    expect(all, hasLength(4));
    final AssistantMemoryModule editor = all.firstWhere(
      (AssistantMemoryModule m) => m.name == '研发/编辑器',
    );
    expect(editor.projectId, 'p1');
    expect(editor.summary, '编辑器与文档渲染');

    final List<AssistantMemoryModule> project1 = await modules.listForProject(
      'p1',
    );
    expect(project1.map((AssistantMemoryModule m) => m.name).toList(), <String>[
      '研发/索引',
      '研发/编辑器',
    ]);
    expect(
      project1.every((AssistantMemoryModule m) => m.projectId == 'p1'),
      isTrue,
    );
    expect(await modules.listForProject('p2'), hasLength(1));
    expect(legacy.projectId, isEmpty);
    expect(await modules.listForProject(''), hasLength(1));
  });

  test('改名与删除只影响模块所属项目的记忆', () async {
    await memories.write(
      const AssistantMemoryRecord(
        id: 'p1-record',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '研发',
        text: '项目一记忆',
        createdMs: 3,
        projectId: 'p1',
      ),
    );
    await memories.write(
      const AssistantMemoryRecord(
        id: 'p2-record',
        conversationId: 'c2',
        kind: AssistantMemoryKind.fact,
        module: '研发',
        text: '项目二记忆',
        createdMs: 4,
        projectId: 'p2',
      ),
    );
    final AssistantMemoryModule p1 = await modules.create(
      name: '研发',
      nowMs: 10,
      projectId: 'p1',
    );
    await modules.create(name: '研发', nowMs: 20, projectId: 'p2');

    await modules.rename(p1.id, '研发', '研发/编辑器', nowMs: 30);
    expect((await memories.read('p1-record'))!.module, '研发/编辑器');
    expect((await memories.read('p2-record'))!.module, '研发');

    await modules.delete(p1.id, '研发/编辑器', nowMs: 40);
    expect((await memories.read('p1-record'))!.module, '');
    expect((await memories.read('p2-record'))!.module, '研发');
  });

  test('覆盖项目模块只软删该项目旧行，保留其它项目与记忆归属', () async {
    await memories.write(
      const AssistantMemoryRecord(
        id: 'keep',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '研发',
        text: '保留归属',
        createdMs: 3,
        projectId: 'p1',
      ),
    );
    await modules.create(name: '研发', nowMs: 10, projectId: 'p1');
    await modules.create(name: '研发', nowMs: 20, projectId: 'p1');
    final AssistantMemoryModule other = await modules.create(
      name: '运营',
      nowMs: 30,
      projectId: 'p2',
    );

    final List<AssistantMemoryModule> written = await modules.replaceForProject(
      projectId: 'p1',
      modules: <({String name, String summary, List<String> objectRefs})>[
        (
          name: '研发/编辑器',
          summary: '编辑器',
          objectRefs: <String>['code:lib/editor.go'],
        ),
        (name: '研发', summary: '研发总览', objectRefs: const <String>[]),
      ],
      nowMs: 40,
    );
    expect(written.map((AssistantMemoryModule m) => m.name).toList(), <String>[
      '研发',
      '研发/编辑器',
    ]);
    expect(
      written.every((AssistantMemoryModule m) => m.projectId == 'p1'),
      isTrue,
    );
    expect(
      written
          .firstWhere((AssistantMemoryModule m) => m.name == '研发/编辑器')
          .objectRefs,
      <String>['code:lib/editor.go'],
    );
    expect(
      (await modules.listForProject('p1'))
          .map((AssistantMemoryModule m) => m.name)
          .toList(),
      <String>['研发', '研发/编辑器'],
    );
    expect((await modules.listForProject('p2')).single.id, other.id);
    expect((await memories.read('keep'))!.module, '研发', reason: '覆盖模块行不改写记忆记录');
  });

  test('清空项目模块只软删该项目行', () async {
    await modules.create(name: '研发', nowMs: 10, projectId: 'p1');
    await modules.create(name: '运营', nowMs: 20, projectId: 'p2');
    await modules.deleteForProject('p1', nowMs: 30);
    expect(await modules.listForProject('p1'), isEmpty);
    expect(await modules.listForProject('p2'), hasLength(1));
  });

  test('模块行 payload 保存归类对象，读回时去掉空白与重复项', () async {
    final AssistantMemoryModule kept = await modules.create(
      name: '研发/编辑器',
      nowMs: 10,
      projectId: 'p1',
      objectRefs: <String>[
        'code:lib/persist/session_store.dart',
        ' code:lib/persist/schema.dart ',
        'not-a-file',
        'code:lib/persist/session_store.dart',
        ' ',
      ],
    );
    expect(kept.objectRefs, <String>[
      'code:lib/persist/session_store.dart',
      'code:lib/persist/schema.dart',
    ]);

    final rows = database.select(
      'SELECT payload FROM learning_objects '
      "WHERE kind='collection' AND id=?",
      <Object?>[kept.id],
    );
    final Map<String, dynamic> payload =
        jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>;
    expect(payload['objectRefs'], <String>[
      'code:lib/persist/session_store.dart',
      'code:lib/persist/schema.dart',
    ]);

    final AssistantMemoryModule restored = (await modules.listForProject('p1'))
        .single;
    expect(restored.objectRefs, kept.objectRefs);
    final AssistantMemoryModule listed = (await modules.list()).single;
    expect(listed.objectRefs, kept.objectRefs);
  });

  test('没有归类对象的旧模块行读回空列表', () async {
    final AssistantMemoryModule legacy = await modules.create(
      name: '旧模块',
      nowMs: 10,
      projectId: 'p1',
    );
    expect(legacy.objectRefs, isEmpty);
    database.execute(
      'UPDATE learning_objects SET payload=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[
        jsonEncode(<String, dynamic>{
          'id': legacy.id,
          'name': '旧模块',
          'updatedMs': 10,
          'projectId': 'p1',
          'summary': '',
        }),
        legacy.id,
      ],
    );
    final AssistantMemoryModule restored = (await modules.listForProject('p1'))
        .single;
    expect(restored.objectRefs, isEmpty);
    expect(restored.name, '旧模块');
  });
}
