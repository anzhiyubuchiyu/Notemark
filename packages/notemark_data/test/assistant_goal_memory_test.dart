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
  late SqliteAssistantRepository conversations;

  setUp(() async {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    conversations = SqliteAssistantRepository(database);
    await conversations.createConversation(id: 'c1', title: '会话', nowMs: 1);
  });

  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });

  test('目标与计划存储', () async {
    final SqliteAssistantGoalStore store = SqliteAssistantGoalStore(database);
    const AssistantGoal goal = AssistantGoal(
      id: 'g1',
      title: '完成补全',
      description: '按阶段推进',
      createdMs: 1,
      updatedMs: 1,
    );
    await store.saveGoal('c1', goal);
    expect((await store.activeGoal('c1'))!.id, 'g1');
    expect(await store.activeGoalCount('c1'), 1);

    await store.saveGoal(
      'c1',
      goal.copyWith(status: AssistantGoalStatus.completed),
    );
    expect(await store.activeGoal('c1'), isNull);
    expect(await store.activeGoalCount('c1'), 0);
    expect(await store.listGoals('c1'), hasLength(1));

    const AssistantWorklist worklist = AssistantWorklist(
      goalId: 'g1',
      items: <AssistantWorkItem>[
        AssistantWorkItem(title: '步骤一', status: AssistantWorkStatus.inProgress),
        AssistantWorkItem(title: '步骤二'),
      ],
      updatedMs: 2,
    );
    await store.saveWorklist('c1', worklist);
    final AssistantWorklist? loaded = await store.worklist('c1');
    expect(loaded, isNotNull);
    expect(loaded!.items, hasLength(2));
    expect(loaded.items.first.title, '步骤一');
  });

  test('保存计划不会覆盖同目标的目标记录，更新目标仍保留计划', () async {
    final store = SqliteAssistantGoalStore(database);
    const goal = AssistantGoal(
      id: 'shared-goal',
      title: '进行中的目标',
      description: '目标与计划同时存在',
      createdMs: 10,
      updatedMs: 10,
    );
    const worklist = AssistantWorklist(
      goalId: 'shared-goal',
      items: <AssistantWorkItem>[AssistantWorkItem(title: '第一步')],
      updatedMs: 11,
    );
    await store.saveGoal('c1', goal);
    await store.saveWorklist('c1', worklist);
    expect((await store.activeGoal('c1'))?.id, goal.id);
    expect((await store.listGoals('c1')).single.title, goal.title);
    expect((await store.worklist('c1'))?.goalId, goal.id);
    expect(
      database
          .select("SELECT module FROM turn_previews WHERE id='shared-goal'")
          .single['module'],
      'goal',
    );
    await store.saveGoal(
      'c1',
      goal.copyWith(status: AssistantGoalStatus.completed),
    );
    expect((await store.worklist('c1'))?.items.single.title, '第一步');
  });

  test('记忆写入、关键词检索与类型过滤', () async {
    final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
      database,
    );
    await store.write(
      const AssistantMemoryRecord(
        id: 'm1',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: 'notes',
        text: '关于项目笔记的历史回复',
        createdMs: 10,
      ),
    );
    await store.write(
      const AssistantMemoryRecord(
        id: 'm2',
        conversationId: 'c1',
        kind: AssistantMemoryKind.preference,
        module: 'todos',
        text: '待办事项请求',
        createdMs: 20,
      ),
    );

    final List<AssistantMemoryRecord> hits = await store.search(query: '笔记 项目');
    expect(hits, hasLength(1));
    expect(hits.single.id, 'm1');

    final List<AssistantMemoryRecord> replies = await store.search(
      query: '',
      kinds: <AssistantMemoryKind>{AssistantMemoryKind.fact},
    );
    expect(replies.single.id, 'm1');

    final List<AssistantMemoryRecord> limited = await store.search(
      query: '',
      limit: 1,
    );
    expect(limited, hasLength(1));
    expect(limited.single.id, 'm2');
  });

  test('本轮记忆写入 turn_previews.memory_payload', () async {
    final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
      database,
    );
    await store.attachTurnMemory(
      conversationId: 'c1',
      turnId: 'turn-1',
      module: 'notes',
      payload: <String, dynamic>{'module': 'notes', 'matched': 2},
    );
    final String raw =
        database
                .select(
                  "SELECT memory_payload FROM turn_previews WHERE id='turn-1'",
                )
                .first['memory_payload']
            as String;
    final Map<String, dynamic> decoded =
        jsonDecode(raw) as Map<String, dynamic>;
    expect(decoded['module'], 'notes');
    expect(decoded['matched'], 2);
  });
}
