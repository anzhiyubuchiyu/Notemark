import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_team_tools_');
    paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄滞后。
    }
  });

  AssistantTeamCallbacks noopCallbacks() =>
      (operation, args) async => {};

  /// 团队能力由“是否拿到团队回调 + 空间标识”推导：给回调即有，不给就没有。
  DesktopToolExecutor executor({
    bool allowTeam = true,
    AssistantPermissionMode mode = AssistantPermissionMode.readonly,
    bool allowWrites = false,
    bool teamIsLead = true,
    AssistantTeamCallbacks? callbacks,
  }) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    conversationId: 'lead',
    turnId: 'turn',
    teamSpaceId: 's1',
    teamId: 't1',
    teamMemberId: 'lead-lead',
    teamConversationId: 'lead',
    teamIsLead: teamIsLead,
    allowWrites: allowWrites,
    mode: mode,
    teamCallbacks: allowTeam ? (callbacks ?? noopCallbacks()) : null,
  );

  Future<String> call(DesktopToolExecutor executor, String name, String args) =>
      executor.execute(
        AssistantToolCall(id: 'c', name: name, argumentsJson: args),
      );

  test('allowTeam=false 即使 fullAccess+allowWrites 也拒绝 team.*', () async {
    final DesktopToolExecutor tools = executor(
      allowTeam: false,
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
    );
    for (final String name in <String>['team.create_task', 'team.snapshot']) {
      final String result = await call(tools, name, '{}');
      expect(result, contains('未授权'), reason: name);
    }
  });

  test('readonly 主执行器 allowTeam=true 放行 team 但 create_note 拒绝', () async {
    final DesktopToolExecutor tools = executor(
      mode: AssistantPermissionMode.readonly,
      allowWrites: false,
    );
    final String snapshot = await call(tools, 'team.snapshot', '{}');
    expect(jsonDecode(snapshot)['ok'], true);
    final String note = await call(
      tools,
      'create_note',
      '{"title":"x","body":"y"}',
    );
    expect(note, contains('未授权'));
  });

  test('团队操作只接受声明字段，不能伪造身份或操作名', () async {
    final seen = <String>[];
    final tools = executor(
      callbacks: (operation, args) async {
        seen.add(operation);
        return args;
      },
    );
    for (final (tool, body) in [
      ('team.create_team', '{"name":"协作","team_id":"other"}'),
      ('team.create_task', '{"title":"检查","from_member_id":"lead"}'),
      (
        'team.update_task',
        '{"action":"fake","task_id":"id","expected_revision":1}',
      ),
      ('team.mode', '{"action":"fake"}'),
      ('team.manage_member', '{"action":"add","write_scopes":["../out"]}'),
    ]) {
      expect(
        jsonDecode(await call(tools, tool, body))['code'],
        'invalid_arguments',
      );
    }
    expect(seen, isEmpty);
    final result = jsonDecode(
      await call(
        tools,
        'team.create_task',
        '{"title":"检查","assigned_to":"a","notify":true,"write_scopes":["src/a","src/./a"]}',
      ),
    );
    expect(seen, ['team.create_task']);
    expect(result['write_scopes'], ['src/a']);
    expect(result['notify'], isTrue);
    expect(result['assigned_to'], 'a');
  });
  test('常驻成员通过专用工具管理，普通成员不能代行管理', () async {
    final tools = executor(callbacks: (operation, args) async => args);
    const body = '{"action":"add","name":"qa","role":"复核"}';
    expect(
      jsonDecode(await call(tools, 'team.manage_member', body))['role'],
      '复核',
    );
    final member = executor(teamIsLead: false);
    for (final (op, args) in [
      ('team.manage_member', body),
      ('team.mode', '{"action":"close"}'),
      ('team.create_team', '{"name":"test"}'),
      ('team.update_goal', '{"goal_id":"id","expected_revision":1}'),
    ]) {
      expect(
        jsonDecode(await call(member, op, args))['code'],
        'permission_denied',
      );
    }
    expect(
      jsonDecode(
        await call(
          tools,
          'sub_agent',
          '{"tasks":[{"task":"x"}],"persistent":true}',
        ),
      )['code'],
      'invalid_arguments',
    );
  });

  group('sub_agent 派发额度', () {
    late AssistantSubAgentRegistry registry;
    late DesktopToolExecutor executor;
    late List<String> started;

    setUp(() {
      registry = AssistantSubAgentRegistry();
      started = [];
      executor = DesktopToolExecutor(
        paths: paths,
        spaceId: 's1',
        conversationId: 'lead',
        turnId: 'turn',
        mode: AssistantPermissionMode.readonly,
        subAgentRegistry: registry,
        subAgentToolNames: const {'read', 'grep', 'sub_agent'},
        subAgentStarter: (assignment, tools) async {
          final task = assignment.task;
          started.add(task);
          return 'new-${started.length}';
        },
      );
    });
    tearDown(() => registry.dispose());

    Future<Map<String, dynamic>> dispatch(String args) async =>
        jsonDecode(await call(executor, 'sub_agent', args))
            as Map<String, dynamic>;

    test('并发只剩一个位置时整批拒绝两个新任务', () async {
      for (
        var i = 0;
        i < AssistantSubAgentRegistry.defaultConcurrencyLimit - 1;
        i++
      ) {
        registry.registerStart(
          'other-$i',
          conversationId: 'lead',
          turnId: 'old',
        );
      }
      final result = await dispatch(
        '{"tasks":[{"task":"检查界面"},{"task":"检查数据"}]}',
      );
      expect(started, isEmpty);
      expect(result['ok'], isFalse);
      expect(result['error'], contains('并发'));
    });

    test('满额时可复用同一运行，但不能再派发新任务', () async {
      for (var i = 0; i < maxSubAgentDispatchesPerTurn; i++) {
        registry.registerStart(
          'job-$i',
          conversationId: 'lead',
          turnId: 'turn',
          task: '任务$i',
          allowedTools: const {'read', 'grep'},
          forkFrom: jsonEncode(['lead', 'user_history']),
        );
      }
      final reused = await dispatch('{"tasks":[{"task":"任务0"}]}');
      expect(reused['runs'].single['reused'], true);
      expect(reused['runs'].single['run_id'], 'job-0');
      final refused = await dispatch('{"tasks":[{"task":"额外任务"}]}');
      expect(refused['code'], 'turn_limit');
      expect(started, isEmpty);
    });

    test('同批重复任务只占一次额度', () async {
      for (var i = 0; i < maxSubAgentDispatchesPerTurn - 1; i++) {
        registry.registerStart(
          'job-$i',
          conversationId: 'lead',
          turnId: 'turn',
        );
      }
      final result = await dispatch(
        '{"tasks":['
        '{"task":"检查界面"},{"task":"检查界面"}]}',
      );
      expect(started, ['检查界面']);
      expect((result['runs'] as List).map((r) => r['run_id']), [
        'new-1',
        'new-1',
      ]);
      expect((result['runs'] as List).map((r) => r['reused']), [false, true]);
    });

    test('批内任务请求单独授权时，前面的任务也不启动', () async {
      final result = await dispatch(
        '{"tasks":[{"task":"检查界面"},{"task":"其他","allowed_tools":["read"]}]}',
      );
      expect(result['ok'], isFalse);
      expect(started, isEmpty);
    });

    test('混入非对象、非法名称或重复名称不派发半批任务', () async {
      for (final second in [
        'false',
        '{"task":"乙","name":"lead"}',
        '{"task":"乙","name":"first"}',
      ]) {
        final result = await dispatch(
          '{"tasks":[{"task":"甲","name":"first"},$second]}',
        );
        expect(result['ok'], isFalse);
        expect(started, isEmpty);
      }
    });

    test('空上下文派发不复用继承父会话的同文任务', () async {
      registry.registerStart(
        'from-parent',
        conversationId: 'lead',
        turnId: 'turn',
        task: '复核',
        allowedTools: const {'read', 'grep'},
        forkFrom: jsonEncode(['lead', 'user_history']),
      );
      final result = await dispatch(
        '{"tasks":[{"task":"复核","context_from":"none"}]}',
      );
      expect((result['runs'] as List).map((r) => r['run_id']), ['new-1']);
      expect(started, ['复核']);
    });

    Future<List<Map<String, dynamic>>> parallelBatches(int size) async {
      final tools = DesktopToolExecutor(
        paths: paths,
        spaceId: 's1',
        conversationId: 'lead',
        turnId: 'turn',
        mode: AssistantPermissionMode.readonly,
        subAgentRegistry: registry,
        subAgentStarter: (assignment, tools) async {
          final task = assignment.task;
          await Future<void>.delayed(Duration.zero);
          registry.registerStart(task, conversationId: 'lead', turnId: 'turn');
          return task;
        },
      );
      Future<String> batch(String name) => call(
        tools,
        'sub_agent',
        jsonEncode({
          'tasks': [
            for (var i = 0; i < size; i++) {'task': '$name-$i'},
          ],
        }),
      );
      final answers = await Future.wait([batch('A'), batch('B')]);
      return [
        for (final reply in answers) jsonDecode(reply) as Map<String, dynamic>,
      ];
    }

    test('并行派发的两批任务共用同一轮额度', () async {
      final answers = await parallelBatches(4);
      expect(registry.ids, hasLength(4));
      expect(
        answers.map((r) => r['code']),
        unorderedEquals([null, 'turn_limit']),
      );
    });

    test('两批均未超过本轮额度时，旧轮次仍在运行的任务占用并发位置', () async {
      const limit = AssistantSubAgentRegistry.defaultConcurrencyLimit;
      for (var i = 0; i < limit - 3; i++) {
        registry.registerStart('old-$i', conversationId: 'lead', turnId: 'old');
      }
      final answers = await parallelBatches(2);
      final accepted = answers.singleWhere((r) => r['ok'] == true);
      expect(accepted['runs'], hasLength(2));
      final rejected = answers.singleWhere((r) => r['ok'] == false);
      expect(rejected['code'], 'capacity_exceeded');
      expect(rejected['retriable'], isTrue);
      expect(registry.ids, hasLength(limit - 1));
    });

    test('已结束的团队成员不占新一轮的一次性派发额度', () async {
      for (var i = 0; i < maxSubAgentDispatchesPerTurn; i++) {
        registry.registerStart(
          'member-$i',
          conversationId: 'lead',
          kind: AssistantSubAgentKind.team,
        );
        registry.registerResult(
          AssistantSubAgentResult(
            id: 'member-$i',
            text: '已完成',
            toolCalls: 0,
            cancelled: false,
          ),
        );
      }
      final result = await dispatch('{"tasks":[{"task":"检查界面"}]}');
      expect((result['runs'] as List).map((r) => r['run_id']), ['new-1']);
    });
  });

  test('上下文明确解析根会话，跨会话、运行中和未知来源整批拒绝', () async {
    final registry = AssistantSubAgentRegistry();
    addTearDown(registry.dispose);
    registry.registerStart('running', conversationId: 'lead');
    registry.registerStart('foreign', conversationId: 'other');
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'foreign',
        text: '私有',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    final started = <AgentAssignment>[];
    final tools = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'lead',
      subAgentRegistry: registry,
      subAgentStarter: (assignment, _) async {
        started.add(assignment);
        return 'id-${started.length}';
      },
    );
    for (final source in ['running', 'foreign', 'missing']) {
      expect(
        jsonDecode(
          await call(
            tools,
            'sub_agent',
            jsonEncode({
              'tasks': [
                {'task': 'a'},
                {'task': 'b', 'context_from': source},
              ],
            }),
          ),
        )['ok'],
        false,
      );
    }
    expect(started, isEmpty);
    final result = jsonDecode(
      await call(
        tools,
        'sub_agent',
        '{"tasks":[{"task":"a","context_from":"lead","write_scopes":["lib"]},{"task":"b","context_from":"none","write_scopes":["lib/a"]}]}',
      ),
    );
    expect(result['scope_conflicts'], ['lib/a']);
    expect(started.map((a) => a.mode), ['user_history', 'task_only']);
  });

  test('send_message 校验空目标/正文，kind 枚举解析，附件 id 透传给投递', () async {
    final db = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    db.execute(
      "INSERT INTO file_objects(id,created_at,local_path,mime_type,byte_size,sha256,payload) VALUES ('file-a',1,'','text/plain',0,'x','{}')",
    );
    db.close();
    String? capturedKind;
    List<String>? capturedAttachments;
    String? capturedTarget;
    // 目标必须在运行表里：send_message 会先解析再校验存在性。
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart(
        'm1',
        conversationId: 'lead',
        agentName: 'worker',
        task: '待命',
      );
    final DesktopToolExecutor tools = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'lead',
      turnId: 'turn',
      teamSpaceId: 's1',
      teamId: 'team-1',
      teamMemberId: 'lead-lead',
      teamConversationId: 'lead',
      teamProjectId: 'p1',
      teamIsLead: true,
      mode: AssistantPermissionMode.readonly,
      subAgentRegistry: registry,
      agentMessenger:
          (
            String target,
            String text,
            List<String> attachmentIds,
            AssistantTeamMessageKind kind,
          ) async {
            capturedTarget = target;
            capturedKind = kind.wireName;
            capturedAttachments = attachmentIds;
            return 1;
          },
    );
    expect(
      await call(tools, 'send_message', '{"agent":"","message":"x"}'),
      contains('agent'),
    );
    expect(
      await call(tools, 'send_message', '{"agent":"worker","message":"  "}'),
      contains('message'),
    );
    await call(
      tools,
      'send_message',
      '{"agent":"worker","message":"hi","kind":"completion",'
          '"attachments":["file-a"]}',
    );
    expect(capturedTarget, 'm1');
    expect(capturedKind, 'completion');
    expect(capturedAttachments, <String>['file-a']);
  });

  test('send_message 用 all 扇出并回报收件人数', () async {
    final DesktopToolExecutor tools = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'lead',
      turnId: 'turn',
      teamSpaceId: 's1',
      teamId: 'team-1',
      teamMemberId: 'lead-lead',
      teamConversationId: 'lead',
      teamProjectId: 'p1',
      teamIsLead: true,
      mode: AssistantPermissionMode.readonly,
      subAgentRegistry: AssistantSubAgentRegistry(),
      agentMessenger: (
        String target,
        String text,
        List<String> attachmentIds,
        AssistantTeamMessageKind kind,
      ) async => target == 'all' ? 3 : 1,
    );
    final Map<String, dynamic> fan = jsonDecode(
      await call(tools, 'send_message', '{"agent":"all","message":"进度？"}'),
    ) as Map<String, dynamic>;
    expect(fan['delivered'], isTrue);
    expect(fan['recipients'], 3);
  });
  test('团队成员无需单独开关即可用团队工具', () async {
    // 成员执行器：有团队回调与空间标识，没有 lead 身份也不影响协作工具。
    final DesktopToolExecutor member = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'team:t1:member-1',
      teamSpaceId: 's1',
      teamId: 't1',
      teamMemberId: 'member-1',
      teamConversationId: 'team:t1:member-1',
      teamIsLead: false,
      mode: AssistantPermissionMode.readonly,
      teamCallbacks: noopCallbacks(),
    );
    final String snapshotResult = await call(member, 'team.snapshot', '{}');
    expect(
      jsonDecode(snapshotResult)['ok'],
      true,
      reason: '成员必须能读任务板，否则提示词教它认领任务却无工具可用',
    );
    final String claim = await call(
      member,
      'team.update_task',
      '{"task_id":"task-1","expected_revision":1,"action":"claim"}',
    );
    expect(claim, isNot(contains('未授权')), reason: '成员应能认领无主任务');
  });

  test('普通子代理没有团队回调，团队工具一律拒绝', () async {
    final DesktopToolExecutor plain = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1--sub--s1',
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
    );
    for (final String name in <String>['team.snapshot', 'team.update_task']) {
      expect(await call(plain, name, '{}'), contains('未授权'), reason: name);
    }
  });
}
