import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
  createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_goal_tools_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用，临时目录交由系统清理。
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return (root: root, paths: paths, skillRoot: root.path);
  }

  Future<void> prepareConversation(
    ({Directory root, NotemarkV2PathsImpl paths, String skillRoot}) space,
  ) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    final SqliteAssistantRepository conversations = SqliteAssistantRepository(
      database,
    );
    await conversations.createConversation(id: 'c1', title: '会话', nowMs: 1);
    database.close();
  }

  Future<Map<String, dynamic>> call(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> args,
  ) async =>
      jsonDecode(
            await executor.execute(
              AssistantToolCall(
                id: 'call',
                name: name,
                argumentsJson: jsonEncode(args),
              ),
            ),
          )
          as Map<String, dynamic>;

  test('目标工具受守卫约束并可更新状态', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    final Map<String, dynamic> goal = await call(
      executor,
      'create_goal',
      <String, dynamic>{'objective': '完成补全'},
    );
    expect(goal['status'], 'active');
    expect(goal['title'], '完成补全');
    expect(goal['revision'], 1);
    final String goalId = goal['id'] as String;

    final String second = await executor.execute(
      const AssistantToolCall(
        id: 'second',
        name: 'create_goal',
        argumentsJson: '{"objective":"第二个目标"}',
      ),
    );
    expect(second, contains('已有进行中的目标'));

    // get_goal 是 update_goal 取 revision 的唯一来源。
    final Map<String, dynamic> current = await call(
      executor,
      'get_goal',
      <String, dynamic>{},
    );
    expect(current['ok'], isTrue);
    final Map<String, dynamic> currentGoal =
        current['goal'] as Map<String, dynamic>;
    expect(currentGoal['id'], goalId);
    expect(currentGoal['revision'], 1);

    // 过期的 revision 被 CAS 拒绝，不写入任何改动。
    final String stale = await executor.execute(
      AssistantToolCall(
        id: 'stale',
        name: 'update_goal',
        argumentsJson: jsonEncode(<String, dynamic>{
          'goal_id': goalId,
          'revision': 99,
          'action': 'complete',
        }),
      ),
    );
    expect(stale, contains('修订号已过期'));

    final Map<String, dynamic> updated = await call(
      executor,
      'update_goal',
      <String, dynamic>{'goal_id': goalId, 'revision': 1, 'action': 'complete'},
    );
    expect(updated['status'], 'completed');
    expect(updated['revision'], 2);
  });

  test('update_goal 的 action 枚举与 blocked_reason 约束', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final Map<String, dynamic> goal = await call(
      executor,
      'create_goal',
      <String, dynamic>{'objective': '长期目标'},
    );
    final String goalId = goal['id'] as String;

    // blocked 必须给出具体原因，否则拒绝。
    final String noReason = await executor.execute(
      AssistantToolCall(
        id: 'blocked',
        name: 'update_goal',
        argumentsJson: jsonEncode(<String, dynamic>{
          'goal_id': goalId,
          'revision': 1,
          'action': 'blocked',
        }),
      ),
    );
    expect(noReason, contains('blocked_reason'));

    // pause 后可 resume，revision 逐次加一。
    final Map<String, dynamic> paused = await call(
      executor,
      'update_goal',
      <String, dynamic>{'goal_id': goalId, 'revision': 1, 'action': 'pause'},
    );
    expect(paused['status'], 'paused');
    final Map<String, dynamic> resumed = await call(
      executor,
      'update_goal',
      <String, dynamic>{
        'goal_id': goalId,
        'revision': paused['revision'],
        'action': 'resume',
      },
    );
    expect(resumed['status'], 'active');
    expect(resumed['revision'], 3);
  });

  test('update_goal 的 schema 使用实现支持的 blocked 动作', () {
    final AssistantTool updateGoal = desktopAssistantTools.firstWhere(
      (AssistantTool tool) => tool.name == 'update_goal',
    );
    final Map<String, dynamic> properties =
        updateGoal.parameters['properties'] as Map<String, dynamic>;
    final Map<String, dynamic> action =
        properties['action'] as Map<String, dynamic>;
    final List<String> values = (action['enum'] as List<dynamic>)
        .cast<String>();

    expect(values, contains('blocked'));
    expect(values, isNot(contains('block')));
  });

  test('工作清单守卫拒绝多个进行中步骤', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );

    final String invalid = await executor.execute(
      const AssistantToolCall(
        id: 'plan1',
        name: 'worklist_write',
        argumentsJson:
            '{"items":[{"title":"a","status":"in_progress"},{"title":"b","status":"in_progress"}]}',
      ),
    );
    expect(invalid, contains('只能有一个进行中的步骤'));

    final Map<String, dynamic> valid = await call(
      executor,
      'worklist_write',
      <String, dynamic>{
        'items': <Map<String, dynamic>>[
          <String, dynamic>{'title': 'a', 'status': 'completed'},
          <String, dynamic>{'title': 'b', 'status': 'in_progress'},
        ],
      },
    );
    // 结果回显口径与入参一致：title/status，状态用下划线。
    final List<dynamic> items = valid['items'] as List<dynamic>;
    expect(items, hasLength(2));
    expect((items[1] as Map<String, dynamic>)['title'], 'b');
    expect((items[1] as Map<String, dynamic>)['status'], 'in_progress');
  });

  test('write_instructions 写入系统提示词', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    String? written;
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      instructionsWriter: (String value) async => written = value,
    );
    final Map<String, dynamic> saved = await call(
      executor,
      'write_instructions',
      <String, dynamic>{'instructions': '新的系统提示词'},
    );
    expect(saved['saved'], isTrue);
    expect(written, '新的系统提示词');
  });

  test('记忆工具写入与检索', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    const String turnId = 'turn-1';
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      space.paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryStore(database).write(
      const AssistantMemoryRecord(
        id: 'memory-1',
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: 'notes',
        text: '关于项目笔记的历史回复',
        createdMs: 1000,
        turnId: turnId,
      ),
    );
    database.close();
    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: turnId,
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );

    // 先按 id 读取本轮节点，工具才会记住"已确认"，允许后续调整归属。
    final List<dynamic> confirmed =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'read-confirm',
                  name: 'read_memory_graph',
                  argumentsJson: '{"id":"memory-1"}',
                ),
              ),
            )
            as List<dynamic>;
    expect(confirmed, hasLength(1));

    final Map<String, dynamic> written = await call(
      executor,
      'write_memory_graph',
      <String, dynamic>{'id': 'memory-1', 'module': 'notes/项目'},
    );
    expect(written['module'], 'notes/项目');

    final List<dynamic> hits =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'search',
                  name: 'search_memory_graph',
                  argumentsJson: '{"query":"笔记"}',
                ),
              ),
            )
            as List<dynamic>;
    expect(hits, hasLength(1));

    final List<dynamic> recent =
        jsonDecode(
              await executor.execute(
                const AssistantToolCall(
                  id: 'read',
                  name: 'read_memory_graph',
                  argumentsJson: '{"limit":5}',
                ),
              ),
            )
            as List<dynamic>;
    expect(recent, hasLength(1));
    expect(recent.first['module'], 'notes/项目');
  });

  test('skill 按名字加载技能并拒绝清单外的名字', () async {
    final ({Directory root, NotemarkV2PathsImpl paths, String skillRoot})
    space = createSpace();
    await prepareConversation(space);
    final Directory skill = Directory('${space.skillRoot}/a')
      ..createSync(recursive: true);
    File(
      '${skill.path}/SKILL.md',
    ).writeAsStringSync('---\nname: skill-a\ndescription: 描述A\n---\n# 技能A');

    final DesktopToolExecutor executor = DesktopToolExecutor(
      paths: space.paths,
      spaceId: 's1',
      conversationId: 'c1',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      skillRoots: <String>[space.skillRoot, 'relative/skills'],
    );
    final String loaded = await executor.execute(
      const AssistantToolCall(
        id: 'skill1',
        name: 'skill',
        argumentsJson: '{"name":"skill-a"}',
      ),
    );
    expect(loaded, contains('# 技能A'));

    // 清单之外的名字（含路径试图越界）一律拒绝。
    final String missing = await executor.execute(
      const AssistantToolCall(
        id: 'skill2',
        name: 'skill',
        argumentsJson: '{"name":"../../etc/passwd"}',
      ),
    );
    expect(missing, contains('未找到技能'));
  });
}
