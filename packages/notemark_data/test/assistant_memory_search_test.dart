import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;
  late SqliteAssistantMemoryStore store;
  late SqliteAssistantMemoryModuleStore modules;
  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    store = SqliteAssistantMemoryStore(database);
    modules = SqliteAssistantMemoryModuleStore(database);
  });
  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });
  Future<void> save(
    String id, {
    String text = 'Alpha 快照',
    String module = '项目/编辑器',
    String conversation = 'c1',
    String project = 'p1',
    String turn = 't1',
    AssistantMemoryKind kind = AssistantMemoryKind.fact,
    int created = 1,
  }) => store.write(
    AssistantMemoryRecord(
      id: id,
      conversationId: conversation,
      kind: kind,
      module: module,
      text: text,
      createdMs: created,
      projectId: project,
      turnId: turn,
    ),
  );

  test('记忆检索摘要按Unicode字符截取且保留命中位置', () async {
    await save(
      'emoji',
      text:
          '${List<String>.filled(100, '😀').join()}${List<String>.filled(59, 'a').join()}目标${List<String>.filled(200, '😀').join()}',
    );
    final AssistantMemorySearchMatch hit = (await store.searchMatches(
      query: '目标',
    )).single;
    expect(hit.snippet, contains('目标'));
    expect(
      hit.snippet.runes.any((int rune) => rune >= 0xd800 && rune <= 0xdfff),
      isFalse,
    );
    expect(hit.snippet.runes.length, lessThanOrEqualTo(242));
  });

  test('所有词跨字段大小写不敏感匹配并返回命中证据', () async {
    await save('both');
    await save('partial', text: 'Alpha');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: 'ALPHA  快照 编辑器',
    );
    expect(
      hits.map((AssistantMemorySearchMatch match) => match.record.id),
      <String>['both'],
    );
    expect(hits.single.matchedFields, <String>['text', 'module']);
    expect(hits.single.matchedTerms, <String>['alpha', '快照', '编辑器']);
    expect(hits.single.score, 23);
    expect(hits.single.snippetField, 'text');
    expect(hits.single.toJson().containsKey('text'), isFalse);
  });

  test('模块包含后代但不误匹配同名前缀，并应用项目和轮次排除', () async {
    await save('child');
    await save('prefix', module: '项目甲/编辑器');
    await save('project', project: 'p2');
    await save('running', turn: 'running');
    final List<AssistantMemoryRecord> hits = await store.search(
      query: '',
      module: '项目',
      projectId: 'p1',
      excludeTurnId: 'running',
    );
    expect(hits.map((AssistantMemoryRecord record) => record.id), <String>[
      'child',
    ]);
    expect(
      (await store.search(
        query: '',
        module: '项目',
        projectId: 'p1',
        excludeRecordIds: <String>{'child', 'running'},
      )),
      isEmpty,
    );
  });

  test('会话范围只返回本会话消息，不展开模块目录', () async {
    await modules.create(name: '项目', nowMs: 10);
    await modules.create(name: '未引用模块', nowMs: 20);
    await save('first');
    await save('other', conversation: 'c2');
    expect(
      (await store.search(
        query: '',
        conversationId: 'c1',
      )).map((AssistantMemoryRecord record) => record.id),
      <String>['first'],
    );
    final List<AssistantMemoryRecord> catalog = await store.search(
      query: '',
      projectId: 'p1',
      kinds: <AssistantMemoryKind>{AssistantMemoryKind.module},
    );
    expect(
      catalog.map((AssistantMemoryRecord record) => record.module),
      <String>['项目'],
    );
    expect(
      await store.search(
        query: '',
        conversationId: 'c1',
        kinds: <AssistantMemoryKind>{AssistantMemoryKind.module},
      ),
      isEmpty,
    );
  });

  test('相关度与最近时间排序独立，分页不截断到500条', () async {
    for (var i = 0; i < 505; i++) {
      await save(
        'r$i',
        created: i,
        module: i == 0 ? 'Alpha/编辑器' : '项目',
        text: 'Alpha',
      );
    }
    expect((await store.search(query: 'alpha', limit: 1)).single.id, 'r0');
    expect(
      (await store.search(query: 'alpha', order: 'recent', limit: 1)).single.id,
      'r504',
    );
    expect(
      (await store.search(
        query: 'alpha',
        order: 'recent',
        offset: 500,
        limit: -1,
      )).map((AssistantMemoryRecord record) => record.id),
      <String>['r4', 'r3', 'r2', 'r1', 'r0'],
    );
    expect(await store.search(query: '', limit: 0), isEmpty);
  });

  test('类型过滤与直接读取保留归属元数据，片段长度有界', () async {
    await save('request', kind: AssistantMemoryKind.preference);
    await save(
      'tool',
      kind: AssistantMemoryKind.decision,
      text:
          '${List<String>.filled(300, '字').join()}needle${List<String>.filled(300, '后').join()}',
    );
    final AssistantMemoryRecord original = (await store.read('tool'))!;
    await store.write(
      original.copyWith(module: '手动/目录', manualAssignment: true),
    );
    final AssistantMemoryRecord loaded = (await store.read('tool'))!;
    expect(loaded.manualAssignment, isTrue);
    expect(loaded.turnId, 't1');
    expect(loaded.projectId, 'p1');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: 'needle',
      kinds: <AssistantMemoryKind>{AssistantMemoryKind.decision},
    );
    expect(hits.single.record.id, 'tool');
    expect(hits.single.snippet.length, lessThanOrEqualTo(242));
    expect(hits.single.snippet, contains('needle'));
    expect(await store.read('missing'), isNull);
  });

  test('中文整句未精确命中时按双字滑窗回退检索', () async {
    await save('theme', text: '用户偏好使用深色主题阅读', module: '', project: 'p1');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: '深色主题设置',
      projectId: 'p1',
    );
    expect(hits.map((AssistantMemorySearchMatch hit) => hit.record.id),
        contains('theme'));
    expect(hits.first.matchedTerms, contains('深色'));
  });

  test('限制消息类型时不混入模块目录记录', () async {
    await save('m1');
    await modules.create(name: '笔记', nowMs: 10);
    final List<AssistantMemoryRecord> records = await store.search(
      query: '',
      kinds: <AssistantMemoryKind>{
        AssistantMemoryKind.preference,
        AssistantMemoryKind.fact,
        AssistantMemoryKind.decision,
      },
    );
    expect(records.map((AssistantMemoryRecord record) => record.id),
        contains('m1'));
    expect(
      records.where(
        (AssistantMemoryRecord record) =>
            record.kind == AssistantMemoryKind.module,
      ),
      isEmpty,
    );
  });
}
