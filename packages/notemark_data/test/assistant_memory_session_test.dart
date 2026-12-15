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
  late SqliteAssistantRepository repository;
  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    store = SqliteAssistantMemoryStore(database);
    repository = SqliteAssistantRepository(database);
  });
  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  Future<void> save(
    String id, {
    required String conversation,
    String text = '会话记忆',
    String module = '项目/编辑器',
    String project = 'p1',
    String turn = 't1',
  }) => store.write(
    AssistantMemoryRecord(
      id: id,
      conversationId: conversation,
      kind: AssistantMemoryKind.fact,
      module: module,
      text: text,
      createdMs: 1,
      projectId: project,
      turnId: turn,
    ),
  );

  int turnMemoryRows(String conversationId) => (database
          .select(
            'SELECT COUNT(*) AS c FROM turn_previews '
            "WHERE module='memory' AND conversation_id=?",
            <Object?>[conversationId],
          )
          .first['c']
      as num)
      .toInt();

  /// 某会话（含子代理子会话）绑定的记忆 id，用于断言删除范围。
  Future<Set<String>> sessionMemoryIds(String session) async => <String>{
    for (final AssistantMemoryRecord record
        in await store.search(query: '', conversationId: session, limit: -1))
      record.id,
  };

  test('删除会话只清理它自己与子代理子会话的记忆，其它会话保留', () async {
    await repository.createConversation(id: 'A', title: '会话 A', nowMs: 1);
    await repository.createConversation(id: 'B', title: '会话 B', nowMs: 2);
    await save('a-main', conversation: 'A', text: 'A 主会话记忆');
    await save(
      'a-sub',
      conversation: 'A--sub--sub-1',
      text: 'A 子代理记忆',
    );
    await save('b-main', conversation: 'B', text: 'B 主会话记忆');

    expect(await sessionMemoryIds('A'), <String>{'a-main', 'a-sub'});
    expect(await sessionMemoryIds('B'), <String>{'b-main'});

    final int removed = await store.deleteConversationsMemory(<String>['A']);

    expect(removed, 2);
    expect(await store.read('a-main'), isNull);
    expect(await store.read('a-sub'), isNull);
    expect(await sessionMemoryIds('A'), isEmpty);
    final AssistantMemoryRecord? kept = await store.read('b-main');
    expect(kept?.conversationId, 'B');
    expect(await sessionMemoryIds('B'), <String>{'b-main'});
  });

  test('会话删除同时清掉轮次预览里的记忆行', () async {
    await repository.createConversation(id: 'A', title: '会话 A', nowMs: 1);
    await repository.createConversation(
      id: 'A--sub--sub-1',
      title: '子代理子会话',
      nowMs: 2,
    );
    await store.attachTurnMemory(
      conversationId: 'A',
      turnId: 'turn-a',
      module: '项目/编辑器',
      payload: const <String, dynamic>{'ids': <String>['a-main']},
    );
    await store.attachTurnMemory(
      conversationId: 'A--sub--sub-1',
      turnId: 'turn-a-sub',
      module: '项目/编辑器',
      payload: const <String, dynamic>{'ids': <String>['a-sub']},
    );
    await save('a-main', conversation: 'A');
    await save('a-sub', conversation: 'A--sub--sub-1');
    expect(turnMemoryRows('A'), 1);
    expect(turnMemoryRows('A--sub--sub-1'), 1);

    await store.deleteConversationsMemory(<String>['A']);

    expect(turnMemoryRows('A'), 0);
    expect(turnMemoryRows('A--sub--sub-1'), 0);
  });

  test('删除主会话时子代理子会话与团队成员记忆一并删除', () async {
    await repository.createConversation(id: 'A', title: '会话 A', nowMs: 1);
    await repository.createConversation(id: 'B', title: '会话 B', nowMs: 2);
    database
      ..execute(
        'INSERT INTO team_rows('
        'id,space_id,project_id,lead_conversation_id,name,status,'
        'created_ms,updated_ms,revision'
        ") VALUES ('team-1','s1','p1','A','协作团队','active',1,1,1)",
      )
      ..execute(
        'INSERT INTO team_members('
        'id,team_id,name,role,conversation_id,status,last_active_ms,revision'
        ") VALUES ('member-1','team-1','成员','member','team:team-1:member-1',"
        "'idle',1,1)",
      );
    await save('a-main', conversation: 'A');
    await save('a-sub', conversation: 'A--sub--sub-1');
    await save('a-member', conversation: 'team:team-1:member-1');
    await save('b-main', conversation: 'B');

    await repository.deleteConversation('A');

    expect(await store.read('a-main'), isNull);
    expect(await store.read('a-sub'), isNull);
    expect(await store.read('a-member'), isNull);
    expect(await store.read('b-main'), isNotNull);
    expect(await repository.findConversation('A'), isNull);
    expect(await repository.findConversation('B'), isNotNull);
  });

  test('会话检索按归属会话展开子代理子会话记忆', () async {
    await save('a-main', conversation: 'A');
    await save('a-sub', conversation: 'A--sub--sub-1');
    await save('b-main', conversation: 'B');

    final List<AssistantMemoryRecord> scoped = await store.search(
      query: '',
      conversationId: 'A',
    );
    expect(
      scoped.map((AssistantMemoryRecord record) => record.id).toSet(),
      <String>{'a-main', 'a-sub'},
    );
  });
}