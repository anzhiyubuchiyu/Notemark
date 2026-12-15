import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  test('会话创建、消息追加、标题与删除', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      p.join(root.path, 'space.db'),
    );
    addTearDown(database.close);
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );

    final AssistantConversation conversation = await repository
        .createConversation(id: 'c1', title: '新会话', nowMs: 1000);
    expect(conversation.title, '新会话');
    expect(await repository.listConversations(), hasLength(1));

    await repository.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: '你好',
        createdMs: 1001,
      ),
      nowMs: 1001,
    );
    await repository.appendMessage(
      'c1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '你好，有什么可以帮你？',
        model: 'test-model',
        createdMs: 1002,
        promptTokens: 2,
        completionTokens: 4,
      ),
      nowMs: 1002,
    );

    final List<AssistantMessage> messages = await repository.listMessages('c1');
    expect(messages.map((AssistantMessage m) => m.role), <AssistantRole>[
      AssistantRole.user,
      AssistantRole.assistant,
    ]);
    expect(messages.last.model, 'test-model');
    expect(messages.last.completionTokens, 4);

    await repository.renameConversation('c1', '问候', nowMs: 1003);
    expect((await repository.findConversation('c1'))!.title, '问候');

    await repository.deleteConversation('c1');
    expect(await repository.listConversations(), isEmpty);
    expect(await repository.listMessages('c1'), isEmpty);
  });

  test('子代理记录按会话隔离、稳定标识更新并随会话删除', () async {
    final root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    addTearDown(database.close);
    final repository = SqliteAssistantRepository(database);
    await repository.createConversation(id: 'c1', title: '主会话', nowMs: 1);
    await repository.saveAgentRun('member', 'c1', <String, dynamic>{
      'id': 'member',
      'history': <String>['第一轮'],
    });
    await repository.saveAgentRun('member', 'c1', <String, dynamic>{
      'id': 'member',
      'history': <String>['第一轮', '第二轮'],
    });
    expect(await repository.agentRuns('other'), isEmpty);
    expect((await repository.agentRuns('c1')).single['history'], <String>[
      '第一轮',
      '第二轮',
    ]);
    await repository.deleteConversation('c1');
    expect(await repository.agentRuns('c1'), isEmpty);
  });

  test('会话按创建顺序倒序排列', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      p.join(root.path, 'space.db'),
    );
    addTearDown(database.close);
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );

    await repository.createConversation(id: 'a', title: 'A', nowMs: 1);
    await repository.createConversation(id: 'b', title: 'B', nowMs: 2);
    final List<AssistantConversation> conversations = await repository
        .listConversations();
    expect(conversations.map((AssistantConversation c) => c.id), <String>[
      'b',
      'a',
    ]);
  });

  test('删除会话同时清理记忆与轮次预览', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      p.join(root.path, 'space.db'),
    );
    addTearDown(database.close);
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );
    final SqliteAssistantMemoryStore memory = SqliteAssistantMemoryStore(
      database,
    );
    await repository.createConversation(id: 'c1', title: '会话', nowMs: 1);
    await memory.write(
      const AssistantMemoryRecord(
        id: 'm1',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '',
        text: '待清理记忆',
        createdMs: 2,
        turnId: 't1',
      ),
    );
    await memory.attachTurnMemory(
      conversationId: 'c1',
      turnId: 't1',
      module: '',
      payload: const <String, dynamic>{'ok': true},
    );

    await repository.deleteConversation('c1');

    expect(await memory.read('m1'), isNull);
    expect(
      database
          .select(
            "SELECT COUNT(*) AS c FROM turn_previews WHERE conversation_id='c1'",
          )
          .first['c'],
      0,
    );
  });

  test('删除会话时一并清理子代理会话行与消息', () async {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      p.join(root.path, 'space.db'),
    );
    addTearDown(database.close);
    final SqliteAssistantRepository repository = SqliteAssistantRepository(
      database,
    );
    await repository.createConversation(id: 'c1', title: '主会话', nowMs: 1);
    await repository.createConversation(
      id: 'c1--sub--s1',
      title: '子代理会话',
      nowMs: 2,
    );
    await repository.appendMessage(
      'c1--sub--s1',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '子代理回复',
        model: 'm1',
        promptTokens: 10,
        completionTokens: 5,
      ),
      nowMs: 3,
    );

    await repository.deleteConversation('c1');

    expect(await repository.findConversation('c1--sub--s1'), isNull);
    expect(await repository.listMessages('c1--sub--s1'), isEmpty);
    expect(await repository.listConversations(), isEmpty);
  });
}
