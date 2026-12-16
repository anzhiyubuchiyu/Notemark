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

  AssistantTeamCallbacks noopCallbacks() => AssistantTeamCallbacks(
    createTeam: (String name, String goal) async => '{}',
    snapshot: () async => '{}',
    addMember: (String name) async => '{}',
    createTask:
        (
          String title,
          String description,
          List<String> dependsOn,
          String assignedTo,
          List<String> writeScopes,
        ) async => '{}',
    claimTask: (String taskId, int expectedRevision) async => '{}',
    updateTask:
        (
          String taskId,
          int expectedRevision,
          AssistantTeamTaskStatus? status,
          String? title,
          String? description,
          String? ownerMemberId,
        ) async => '{}',
    updateGoal:
        (
          String goalId,
          int expectedRevision,
          String? title,
          String? description,
          AssistantGoalStatus? status,
        ) async => '{}',
    updateStatus: (AssistantTeamStatus status) async => '{}',
  );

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
    expect(snapshot, '{}');
    final String note = await call(
      tools,
      'create_note',
      '{"title":"x","body":"y"}',
    );
    expect(note, contains('未授权'));
  });

  test('create_team 透传 name/goal，忽略伪造的 team_id/from_member_id', () async {
    String? capturedName;
    String? capturedGoal;
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      createTeam: (String name, String goal) async {
        capturedName = name;
        capturedGoal = goal;
        return '{"id":"t2"}';
      },
    );
    final DesktopToolExecutor tools = executor(
      callbacks: callbacks,
    );
    final String result = await call(
      tools,
      'team.create_team',
      '{"name":"发布团队","goal":"完成发布","team_id":"evil","from_member_id":"evil"}',
    );
    expect(result, '{"id":"t2"}');
    expect(capturedName, '发布团队');
    expect(capturedGoal, '完成发布');
  });

  test('team.update_task 把 action 映射成状态与 owner', () async {
    final List<String> seen = <String>[];
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      claimTask: (String taskId, int expectedRevision) async {
        seen.add('claim:$taskId:$expectedRevision');
        return '{}';
      },
      updateTask:
          (
            String taskId,
            int expectedRevision,
            AssistantTeamTaskStatus? status,
            String? title,
            String? description,
            String? ownerMemberId,
          ) async {
            seen.add(
              'update:${status?.wireName}:${ownerMemberId ?? '<null>'}:'
              '${title ?? ''}',
            );
            return '{}';
          },
    );
    final DesktopToolExecutor tools = executor(
      callbacks: callbacks,
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"claim"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"start"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"complete"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"reopen"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"release"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"reassign",'
          '"owner":"reviewer"}',
    );
    await call(
      tools,
      'team.update_task',
      '{"task_id":"t1","expected_revision":3,"action":"edit","title":"新标题"}',
    );
    expect(seen, <String>[
      'claim:t1:3',
      'update:inProgress:<null>:',
      'update:completed:<null>:',
      'update:pending:<null>:',
      // release 用空串清空 owner，与「不动 owner」的 null 区分。
      'update:pending::',
      'update:null:reviewer:',
      'update:null:<null>:新标题',
    ]);
  });

  test('team.update_task 拒绝未知 action', () async {
    final DesktopToolExecutor tools = executor(allowTeam: true);
    final Map<String, dynamic> result =
        jsonDecode(
              await call(
                tools,
                'team.update_task',
                '{"task_id":"t1","expected_revision":1,"action":"bogus"}',
              ),
            )
            as Map<String, dynamic>;
    expect(result['ok'], isFalse);
    expect(result['code'], 'invalid_action');
  });

  test('team.mode 把 action 映射成团队状态', () async {
    final List<String> seen = <String>[];
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      updateStatus: (AssistantTeamStatus status) async {
        seen.add(status.wireName);
        return '{}';
      },
    );
    final DesktopToolExecutor tools = executor(
      callbacks: callbacks,
    );
    await call(tools, 'team.mode', '{"action":"pause"}');
    await call(tools, 'team.mode', '{"action":"resume"}');
    await call(tools, 'team.mode', '{"action":"close"}');
    expect(seen, <String>['paused', 'active', 'completed']);
  });

  test('team.mode 拒绝未知 action', () async {
    final DesktopToolExecutor tools = executor(allowTeam: true);
    final Map<String, dynamic> result =
        jsonDecode(await call(tools, 'team.mode', '{"action":"bogus"}'))
            as Map<String, dynamic>;
    expect(result['ok'], isFalse);
    expect(result['code'], 'invalid_action');
  });

  test('sub_agent 的 persistent 只建成员并投消息，不自己跑模型', () async {
    final List<String> delivered = <String>[];
    String? seenTarget;
    AssistantTeamMessageKind? seenKind;
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      addMember: (String name) async =>
          jsonEncode(<String, dynamic>{'id': 'member-x', 'name': name}),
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
      subAgentRegistry: AssistantSubAgentRegistry(),
      teamCallbacks: callbacks,
      agentMessenger:
          (
            String targetId,
            String text,
            List<String> attachmentIds,
            AssistantTeamMessageKind kind,
          ) async {
            seenTarget = targetId;
            seenKind = kind;
            delivered.add(text);
            return 1;
          },
      // 成员是子代理：派发方不再直接启动它，这个回调不该被调用。
      subAgentStarter:
          (task, allowed, attachmentIds, agentName, runId, forkFrom) async {
            fail('persistent 派发不应直接启动子代理运行');
          },
    );
    final Map<String, dynamic> result =
        jsonDecode(
              await call(
                tools,
                'sub_agent',
                '{"action":"run","task":"实现登录","name":"coder",'
                    '"persistent":true}',
              ),
            )
            as Map<String, dynamic>;
    expect(result['ids'], <String>['member-x']);
    expect(seenTarget, 'member-x', reason: '任务投给刚建好的成员');
    expect(seenKind, AssistantTeamMessageKind.taskAssignment);
    expect(delivered, <String>['实现登录']);
    for (final option in ['"allowed_tools":[]', '"fork_from":"none"']) {
      final refused =
          jsonDecode(
                await call(
                  tools,
                  'sub_agent',
                  '{"action":"run","task":"受限任务","persistent":true,$option}',
                ),
              )
              as Map<String, dynamic>;
      expect(refused['code'], 'invalid_persistent');
    }
    expect(delivered, <String>['实现登录']);
  });

  test('persistent 只支持 action=run，且需要团队上下文', () async {
    // delegate + persistent：即便派发本身可用，也应先被 persistent 的形态校验拒绝。
    final DesktopToolExecutor withTeam = DesktopToolExecutor(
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
      teamCallbacks: noopCallbacks(),
      agentMessenger:
          (
            String targetId,
            String text,
            List<String> attachmentIds,
            AssistantTeamMessageKind kind,
          ) async => 1,
      subAgentStarter:
          (
            String task,
            Set<String> allowed,
            List<String> attachmentIds,
            String? agentName,
            String? runId,

            String? forkFrom,
          ) async => 'sub-1',
    );
    final Map<String, dynamic> delegate =
        jsonDecode(
              await call(
                withTeam,
                'sub_agent',
                '{"action":"delegate","tasks":[{"task":"a"}],"persistent":true}',
              ),
            )
            as Map<String, dynamic>;
    expect(delegate['ok'], isFalse);
    expect(delegate['code'], 'invalid_persistent');

    // 没有团队上下文的执行器：persistent 明确拒绝而不是静默降级。
    final DesktopToolExecutor noTeam = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'lead',
      turnId: 'turn',
      mode: AssistantPermissionMode.readonly,
      subAgentRegistry: AssistantSubAgentRegistry(),
      subAgentStarter:
          (
            String task,
            Set<String> allowed,
            List<String> attachmentIds,
            String? agentName,
            String? runId,

            String? forkFrom,
          ) async => 'sub-1',
    );
    final Map<String, dynamic> missing =
        jsonDecode(
              await call(
                noTeam,
                'sub_agent',
                '{"action":"run","task":"a","persistent":true}',
              ),
            )
            as Map<String, dynamic>;
    expect(missing['ok'], isFalse);
    expect(missing['code'], 'missing_team');
  });

  test('team.create_task 透传 write_scopes', () async {
    List<String>? seen;
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      createTask:
          (
            String title,
            String description,
            List<String> dependsOn,
            String assignedTo,
            List<String> writeScopes,
          ) async {
            seen = writeScopes;
            return '{}';
          },
    );
    final DesktopToolExecutor tools = executor(
      callbacks: callbacks,
    );
    await call(
      tools,
      'team.create_task',
      '{"title":"改登录","write_scopes":["lib/auth","lib/session"]}',
    );
    expect(seen, <String>['lib/auth', 'lib/session']);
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
        subAgentStarter: (task, tools, attachments, name, runId, fork) async {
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
        '{"action":"delegate","tasks":[{"task":"检查界面"},{"task":"检查数据"}]}',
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
        );
      }
      final reused = await dispatch('{"task":"任务0","allowed_tools":[]}');
      expect(reused['reused'], ['job-0']);
      final refused = await dispatch('{"task":"额外任务"}');
      expect(refused['remaining'], 0);
      expect(started, isEmpty);
    });

    test('同批重复任务只占一次额度，顺序不同的同一组工具可复用', () async {
      for (var i = 0; i < maxSubAgentDispatchesPerTurn - 1; i++) {
        registry.registerStart(
          'job-$i',
          conversationId: 'lead',
          turnId: 'turn',
        );
      }
      final result = await dispatch(
        '{"action":"delegate","tasks":['
        '{"task":"检查界面","allowed_tools":["read","grep"]},'
        '{"task":"检查界面","allowed_tools":["grep","read"]}]}',
      );
      expect(started, ['检查界面']);
      expect(result['ids'], ['new-1', 'new-1']);
      expect(result['reused'], ['new-1']);
    });

    test('批内后续任务参数无效时，前面的任务也不启动', () async {
      final result = await dispatch(
        '{"action":"delegate","tasks":[{"task":"检查界面"},{"task":"其他","allowed_tools":"read"}]}',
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
          '{"action":"delegate","tasks":[{"task":"甲","name":"first"},$second]}',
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
      );
      final result = await dispatch(
        '{"task":"复核","allowed_tools":[],"fork_from":"none"}',
      );
      expect(result['ids'], ['new-1']);
      expect(started, ['复核']);
    });

    test('并行派发的两批任务共用同一轮额度', () async {
      final tools = DesktopToolExecutor(
        paths: paths,
        spaceId: 's1',
        conversationId: 'lead',
        turnId: 'turn',
        mode: AssistantPermissionMode.readonly,
        subAgentRegistry: registry,
        subAgentStarter: (task, tools, attachments, name, runId, fork) async {
          await Future<void>.delayed(Duration.zero);
          registry.registerStart(task, conversationId: 'lead', turnId: 'turn');
          return task;
        },
      );
      Future<String> batch(String name) => call(
        tools,
        'sub_agent',
        jsonEncode({
          'action': 'delegate',
          'tasks': [
            for (var i = 0; i < 4; i++) {'task': '$name-$i'},
          ],
        }),
      );
      final answers = await Future.wait([batch('A'), batch('B')]);
      expect(registry.ids, hasLength(4));
      expect(answers.where((value) => value.contains('派发额度')), hasLength(1));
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
      final result = await dispatch('{"task":"检查界面"}');
      expect(result['ids'], ['new-1']);
    });
  });

  test('sub_agent 把 fork_from 交给宿主解析', () async {
    String? seenFork;
    final DesktopToolExecutor tools = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'lead',
      turnId: 'turn',
      mode: AssistantPermissionMode.readonly,
      subAgentRegistry: AssistantSubAgentRegistry(),
      subAgentStarter:
          (
            String task,
            Set<String> allowed,
            List<String> attachmentIds,
            String? agentName,
            String? runId,
            String? forkFrom,
          ) async {
            seenFork = forkFrom;
            return 'sub-1';
          },
    );
    await call(
      tools,
      'sub_agent',
      '{"action":"run","task":"接着做","fork_from":"reviewer"}',
    );
    expect(seenFork, 'reviewer');

    // 省略 fork_from 时保持默认（继承父会话），不传值给宿主。
    await call(tools, 'sub_agent', '{"action":"run","task":"新任务"}');
    expect(seenFork, isNull);
  });

  test('非 lead 的 teamIsLead 无法创建团队', () async {
    var called = false;
    final AssistantTeamCallbacks callbacks = noopCallbacks().copyWith(
      createTeam: (String name, String goal) async {
        called = true;
        return '{}';
      },
    );
    final DesktopToolExecutor tools = executor(
      teamIsLead: false,
      callbacks: callbacks,
    );
    final String result = await call(tools, 'team.create_team', '{"name":"x"}');
    expect(result, contains('仅团队负责人'));
    expect(called, isFalse);
  });

  test('send_message 校验空目标/正文，kind 枚举解析，附件 id 透传给投递', () async {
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
      agentMessenger:
          (
            String target,
            String text,
            List<String> attachmentIds,
            AssistantTeamMessageKind kind,
          ) async => target == 'all' ? 3 : 1,
    );
    final Map<String, dynamic> fan =
        jsonDecode(
              await call(
                tools,
                'send_message',
                '{"agent":"all","message":"进度？"}',
              ),
            )
            as Map<String, dynamic>;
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
      snapshotResult,
      '{}',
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
