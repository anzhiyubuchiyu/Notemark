import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_team_panel.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 面板测试用的内存 service：记录调用与快照，不触碰数据层。
class _FakeTeamService implements AssistantTeamServicePort {
  _FakeTeamService(this._snapshot);

  AssistantTeamSnapshot _snapshot;
  final StreamController<AssistantTeamChange> _changes =
      StreamController<AssistantTeamChange>.broadcast();

  final StreamController<String> _runs = StreamController<String>.broadcast();
  final Map<String, Map<String, dynamic>> runs = {
    'm-1': {'run_id': 'm-1#1', 'agent_id': 'm-1', 'status': 'running'},
    'm-2': {
      'run_id': 'm-2#2',
      'agent_id': 'm-2',
      'status': 'failed',
      'summary': '连接中断',
    },
  };

  @override
  Stream<String> get runChanges => _runs.stream;

  @override
  Map<String, dynamic>? latestRun(String memberId) => runs[memberId];

  @override
  Future<AssistantTeamMember> setTeamMemberEnabled({
    required String spaceId,
    required String teamId,
    required String memberId,
    required bool enabled,
  }) async {
    calls.add('enable:$spaceId:$teamId:$memberId:$enabled');
    final changed = _snapshot.members
        .singleWhere((m) => m.id == memberId)
        .copyWith(
          status: enabled
              ? AssistantTeamMemberStatus.idle
              : AssistantTeamMemberStatus.disabled,
        );
    _snapshot = _copyWith(
      members: [
        for (final member in _snapshot.members)
          member.id == memberId ? changed : member,
      ],
    );
    return changed;
  }

  @override
  Future<AssistantTeamTask> createTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String title,
    required String description,
    required String assignedTo,
    bool notify = false,
  }) async {
    calls.add('create:$spaceId:$teamId:$actorMemberId:$assignedTo:$notify');
    final task = AssistantTeamTask(
      id: 'created-${_snapshot.tasks.length}',
      teamId: teamId,
      title: title,
      description: description,
      ownerMemberId: assignedTo,
      createdBy: actorMemberId,
      dependsOn: const [],
      createdMs: 1,
      updatedMs: 1,
      revision: 1,
      notification: notify ? 'waiting' : 'none',
    );
    _snapshot = _copyWith(tasks: [..._snapshot.tasks, task]);
    return task;
  }

  @override
  Future<AssistantTeamTask> updateTeamTask({
    required String spaceId,
    required String teamId,
    required String actorMemberId,
    required String taskId,
    required int expectedRevision,
    required AssistantTeamTaskStatus status,
  }) async {
    calls.add(
      'review:$spaceId:$teamId:$actorMemberId:$taskId:$expectedRevision:${status.name}',
    );
    final changed = _snapshot.tasks
        .singleWhere((task) => task.id == taskId)
        .copyWith(status: status, revision: expectedRevision + 1);
    _snapshot = _copyWith(
      tasks: [
        for (final task in _snapshot.tasks) task.id == taskId ? changed : task,
      ],
    );
    return changed;
  }

  final List<String> calls = <String>[];
  String? lastFrom;
  String? lastTo;
  String? lastBody;

  @override
  Stream<AssistantTeamChange> get teamChanges => _changes.stream;

  @override
  Future<AssistantTeamSnapshot> teamSnapshot(
    String spaceId,
    String conversationId,
  ) async => _snapshot;

  @override
  Future<AssistantTeamMessage> sendTeamMessage({
    required String spaceId,
    required String teamId,
    required String fromMemberId,
    required String toMemberId,
    required String body,
    AssistantTeamMessageKind kind = AssistantTeamMessageKind.text,
  }) async {
    calls.add('send');
    lastFrom = fromMemberId;
    lastTo = toMemberId;
    lastBody = body;
    _snapshot = _copyWith(
      messages: <AssistantTeamMessage>[
        ..._snapshot.messages,
        AssistantTeamMessage(
          id: 'msg-2',
          teamId: teamId,
          fromMemberId: fromMemberId,
          toMemberId: toMemberId,
          body: body,
          kind: kind,
          createdMs: 2,
        ),
      ],
    );
    return _snapshot.messages.last;
  }

  @override
  Future<AssistantTeam> pauseTeam(String spaceId, String teamId) async {
    calls.add('pause');
    return _snapshot.team!;
  }

  @override
  Future<AssistantTeam> resumeTeam(
    String spaceId,
    String teamId, {
    AiProviderConfig? config,
  }) async {
    calls.add('resume');
    return _snapshot.team!;
  }

  @override
  Future<AssistantTeam> completeTeam(String spaceId, String teamId) async {
    calls.add('complete');
    return _snapshot.team!;
  }

  void emit(AssistantTeamChange change) => _changes.add(change);

  void setSnapshot(AssistantTeamSnapshot snapshot) => _snapshot = snapshot;

  AssistantTeamSnapshot _copyWith({
    List<AssistantTeamMessage>? messages,
    List<AssistantTeamMember>? members,
    List<AssistantTeamTask>? tasks,
  }) => AssistantTeamSnapshot(
    team: _snapshot.team,
    members: members ?? _snapshot.members,
    tasks: tasks ?? _snapshot.tasks,
    goals: _snapshot.goals,
    messages: messages ?? _snapshot.messages,
  );

  void dispose() {
    _changes.close();
    _runs.close();
  }
}

const AssistantTeam _team = AssistantTeam(
  id: 'team-1',
  spaceId: 'space-1',
  projectId: 'default',
  leadConversationId: 'conv-lead',
  name: '发布团队',
  createdMs: 1,
  updatedMs: 1,
  revision: 1,
);

const List<AssistantTeamMember> _members = <AssistantTeamMember>[
  AssistantTeamMember(
    id: 'm-lead',
    teamId: 'team-1',
    name: '管理者',
    role: AssistantTeamRole.lead,
    conversationId: 'conv-lead',
    status: AssistantTeamMemberStatus.idle,
    lastActiveMs: 1,
    revision: 1,
  ),
  AssistantTeamMember(
    id: 'm-1',
    teamId: 'team-1',
    name: '研究员',
    duties: '资料调研',
    writeScopes: ['docs/', 'notes/'],
    role: AssistantTeamRole.member,
    conversationId: 'conv-1',
    status: AssistantTeamMemberStatus.busy,
    lastActiveMs: 1,
    revision: 1,
  ),
  AssistantTeamMember(
    id: 'm-2',
    teamId: 'team-1',
    name: '校对员',
    role: AssistantTeamRole.member,
    conversationId: 'conv-2',
    status: AssistantTeamMemberStatus.disabled,
    lastActiveMs: 1,
    revision: 1,
  ),
];

AssistantTeamSnapshot _teamSnapshot({
  List<AssistantTeamMessage>? messages,
  List<AssistantTeamTask>? tasks,
  List<AssistantTeamGoal>? goals,
}) => AssistantTeamSnapshot(
  team: _team,
  members: _members,
  goals:
      goals ??
      <AssistantTeamGoal>[
        const AssistantTeamGoal(
          id: 'g-1',
          teamId: 'team-1',
          title: '完成发布',
          description: '共享目标说明',
          status: AssistantGoalStatus.active,
          revision: 1,
          updatedMs: 1,
        ),
      ],
  messages:
      messages ??
      <AssistantTeamMessage>[
        const AssistantTeamMessage(
          id: 'msg-1',
          teamId: 'team-1',
          fromMemberId: 'm-1',
          toMemberId: 'm-lead',
          body: '**调研摘要**已完成\n\n- 第一项\n- 第二项',
          kind: AssistantTeamMessageKind.text,
          createdMs: 1,
        ),
      ],
  tasks:
      tasks ??
      <AssistantTeamTask>[
        const AssistantTeamTask(
          id: 't-1',
          teamId: 'team-1',
          title: '整理资料',
          description: '汇总团队资料',
          ownerMemberId: '',
          createdBy: 'm-lead',
          dependsOn: <String>[],
          createdMs: 1,
          updatedMs: 1,
          revision: 1,
        ),
      ],
);

Widget _panel(
  _FakeTeamService service, {
  AiProviderConfig? config,
  double? width,
  String conversationId = 'conv-lead',
  void Function(AssistantTeamMember member)? onOpenMemberDetail,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: width,
          height: width == null ? null : 720,
          child: AssistantTeamPanel(
            port: service,
            spaceId: 'space-1',
            conversationId: conversationId,
            projectId: 'default',
            config: config,
            onOpenMemberDetail: onOpenMemberDetail,
          ),
        ),
      ),
    ),
  );
}

/// 面板内容较高，测试用桌面尺寸，避免控件落在视口外。
void _setDesktopView(WidgetTester tester) {
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

const AiProviderConfig _writableConfig = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.invalid/v1',
  model: 'test-model',
  mode: AssistantPermissionMode.defaultMode,
);

void main() {
  testWidgets('无团队时提示通过主对话建团', (WidgetTester tester) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(
      const AssistantTeamSnapshot(),
    );
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, config: _writableConfig));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('当前会话尚未加入团队'), findsOneWidget);
    expect(find.textContaining('让主代理创建团队'), findsOneWidget);
    expect(find.text('创建共享目标团队'), findsNothing);
    expect(find.widgetWithText(TextField, '团队名称'), findsNothing);
    expect(find.text('添加成员'), findsNothing);
    expect(find.text('派发任务'), findsNothing);
  });

  testWidgets('面板区分成员身份、最近运行与任务，团队消息使用 Markdown 渲染', (
    WidgetTester tester,
  ) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, config: _writableConfig));
    await tester.pump(const Duration(milliseconds: 50));

    // 共享目标只读展示，不再有编辑输入框。
    expect(find.text('完成发布'), findsOneWidget);
    expect(find.text('共享目标说明'), findsOneWidget);
    expect(find.widgetWithText(TextField, '新标题'), findsNothing);
    expect(find.widgetWithText(TextField, '新说明'), findsNothing);
    expect(find.byTooltip('保存目标'), findsNothing);

    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('已停用'), findsOneWidget);
    expect(find.text('最近运行：失败 · 连接中断'), findsOneWidget);
    expect(find.text('成员 · m-1'), findsOneWidget);
    expect(find.text('职责：资料调研'), findsOneWidget);
    expect(find.text('写入范围：docs/、notes/'), findsOneWidget);
    expect(find.textContaining('研究员'), findsWidgets);
    expect(find.textContaining('可编辑'), findsNothing);
    expect(find.textContaining('只读'), findsNothing);
    expect(find.text('允许编辑（受当前执行模式限制）'), findsNothing);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.widgetWithText(TextField, '成员名称'), findsNothing);

    expect(find.text('新建任务'), findsOneWidget);
    expect(find.text('整理资料'), findsOneWidget);
    expect(find.textContaining('负责人：未认领'), findsOneWidget);
    expect(find.text('认领'), findsNothing);
    expect(find.textContaining('设为'), findsNothing);
    expect(find.widgetWithText(TextField, '任务标题'), findsNothing);
    expect(find.byType(FilterChip), findsNothing);

    // 团队消息作者、收发对象可见，正文与主对话共用 Markdown 渲染。
    expect(find.textContaining('研究员 → 管理者'), findsOneWidget);
    final Finder markdown = find.byWidgetPredicate(
      (Widget widget) =>
          widget is NotemarkMarkdownView && widget.markdown.contains('调研摘要'),
    );
    expect(markdown, findsOneWidget);
    expect(find.textContaining('**调研摘要**'), findsNothing);
  });

  testWidgets('点击非 lead 成员进入其运行详情，lead 行不可点', (WidgetTester tester) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    final List<String> opened = <String>[];
    await tester.pumpWidget(
      _panel(
        service,
        config: _writableConfig,
        onOpenMemberDetail: (AssistantTeamMember member) =>
            opened.add(member.id),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // lead 行标注主 agent，点击不进入子代理详情。
    expect(find.textContaining('lead · 主代理（主对话）'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('team-member-m-lead')));
    await tester.pump();
    expect(opened, isEmpty);

    await tester.tap(find.byKey(const ValueKey<String>('team-member-m-1')));
    await tester.pump();
    expect(opened, <String>['m-1']);
  });

  testWidgets('用户以 lead 身份发消息，toMemberId 为真实成员 id', (
    WidgetTester tester,
  ) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, config: _writableConfig));
    await tester.pump(const Duration(milliseconds: 50));

    // 对话区先选接收人，再输入并发送。
    await tester.tap(find.byKey(const ValueKey<String>('team-recipient')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('研究员').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.enterText(find.widgetWithText(TextField, '给团队成员发消息…'), '请继续');
    await tester.pump();
    await tester.ensureVisible(find.text('发送'));
    await tester.tap(find.text('发送'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(service.calls, contains('send'));
    expect(service.lastFrom, 'm-lead');
    expect(service.lastTo, 'm-1');
    expect(service.lastBody, '请继续');
  });

  testWidgets('停用当前收件人后禁止继续投递，恢复后可选，运行结果独立保留', (tester) async {
    _setDesktopView(tester);
    final service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service));
    await tester.pump();
    expect(find.byKey(const ValueKey('team-toggle-m-lead')), findsNothing);
    await tester.tap(find.text('停用'));
    await tester.pump();
    expect(service.calls, ['enable:space-1:team-1:m-1:false']);
    expect(find.text('已停用'), findsNWidgets(2));
    expect(find.text('暂无可用收件人'), findsOneWidget);
    expect(find.textContaining('研究员 → 管理者'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('team-toggle-m-2')));
    await tester.pump();
    expect(service.calls.last, 'enable:space-1:team-1:m-2:true');
    expect(find.text('最近运行：失败 · 连接中断'), findsOneWidget);
    expect(find.text('空闲'), findsNWidgets(2));
    await tester.enterText(find.widgetWithText(TextField, '给团队成员发消息…'), '已恢复');
    await tester.pump();
    await tester.tap(find.text('发送'));
    await tester.pump();
    expect(service.lastTo, 'm-2');
  });

  testWidgets('成员运行摘要随运行事件更新', (tester) async {
    _setDesktopView(tester);
    final service = _FakeTeamService(_teamSnapshot())..runs.remove('m-1');
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service));
    await tester.pump();
    expect(find.text('暂无运行记录'), findsOneWidget);
    for (final status in {
      'queued': '排队中',
      'running': '运行中',
      'cancelling': '取消中',
      'cancelled': '已取消',
      'interrupted': '已中断',
      'succeeded': '已完成',
    }.entries) {
      service.runs['m-1'] = {
        'status': status.key,
        'agent_id': 'm-1',
        'run_id': 'm-1#4',
      };
      service._runs.add('m-1');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('最近运行：${status.value}'), findsOneWidget);
    }
  });

  testWidgets('验收、重开均使用最新任务修订号和真实主代理身份', (tester) async {
    _setDesktopView(tester);
    final task = _teamSnapshot().tasks.single.copyWith(
      status: AssistantTeamTaskStatus.submitted,
      ownerMemberId: 'm-1',
      revision: 6,
      notification: 'queued',
    );
    final service = _FakeTeamService(_teamSnapshot(tasks: [task]));
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service));
    await tester.pump();
    expect(find.text('待验收'), findsOneWidget);
    expect(find.textContaining('通知已入队'), findsOneWidget);
    await tester.ensureVisible(find.text('验收'));
    await tester.tap(find.text('验收'));
    await tester.pump();
    expect(find.text('已验收'), findsOneWidget);
    expect(find.text('验收'), findsNothing);
    await tester.tap(find.text('重开'));
    await tester.pump();
    expect(find.text('待处理'), findsOneWidget);
    expect(find.text('重开'), findsNothing);
    expect(service.calls, [
      'review:space-1:team-1:m-lead:t-1:6:completed',
      'review:space-1:team-1:m-lead:t-1:7:pending',
    ]);
  });

  testWidgets('非主代理不可操作成员、团队和任务，任务板区分认领、受阻与待验收', (tester) async {
    _setDesktopView(tester);
    final service = _FakeTeamService(
      _teamSnapshot(
        tasks: [
          for (final status in AssistantTeamTaskStatus.values)
            AssistantTeamTask(
              id: status.name,
              teamId: 'team-1',
              title: status.name,
              description: '',
              ownerMemberId: 'm-1',
              createdBy: 'm-lead',
              dependsOn: const [],
              createdMs: 1,
              updatedMs: 1,
              revision: 1,
              status: status,
            ),
        ],
      ),
    );
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, conversationId: 'conv-1'));
    await tester.pump();
    for (final label in ['停用', '恢复', '暂停', '结束', '新建任务', '验收', '重开']) {
      expect(find.text(label), findsNothing);
    }
    for (final label in ['待处理', '已认领', '进行中', '受阻', '待验收', '已验收']) {
      expect(find.text(label), findsWidgets);
    }
  });

  testWidgets('新建任务只可指派给启用成员，通知默认关闭，可显式勾选', (tester) async {
    _setDesktopView(tester);
    final service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service));
    await tester.pump();
    for (final notify in [false, true]) {
      await tester.ensureVisible(find.text('新建任务'));
      await tester.tap(find.text('新建任务'));
      await tester.pump();
      final checkbox = find.byType(CheckboxListTile);
      expect(tester.widget<CheckboxListTile>(checkbox).onChanged, isNull);
      await tester.enterText(
        find.widgetWithText(TextField, '任务标题'),
        '  更新索引  ',
      );
      await tester.pump();
      final assignee = find.byKey(const ValueKey('team-task-owner'));
      await tester.ensureVisible(assignee);
      await tester.tap(assignee);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('校对员'), findsOneWidget);
      await tester.tap(find.text('研究员').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      expect(tester.widget<CheckboxListTile>(checkbox).onChanged, isNotNull);
      if (notify) {
        await tester.ensureVisible(checkbox);
        await tester.tap(find.text('通知负责人'));
        await tester.pump();
      }
      await tester.ensureVisible(find.text('创建任务'));
      await tester.tap(find.text('创建任务'));
      await tester.pump();
      expect(service.calls.last, 'create:space-1:team-1:m-lead:m-1:$notify');
      expect(find.text('更新索引'), findsWidgets);
      expect(
        find.textContaining(notify ? '通知待投递' : '研究员 · 未通知'),
        findsOneWidget,
      );
    }
  });

  testWidgets('团队生命周期按钮保留：暂停会调用对应接口', (WidgetTester tester) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, config: _writableConfig));
    await tester.pump(const Duration(milliseconds: 50));

    final Finder pause = find.widgetWithText(OutlinedButton, '暂停');
    await tester.ensureVisible(pause);
    await tester.tap(pause);
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.calls, contains('pause'));
  });

  testWidgets('teamChanges 事件触发快照刷新，展示新消息', (WidgetTester tester) async {
    _setDesktopView(tester);
    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(_panel(service, config: _writableConfig));
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown.contains('调研摘要'),
      ),
      findsOneWidget,
    );

    service.setSnapshot(
      _teamSnapshot(
        messages: <AssistantTeamMessage>[
          const AssistantTeamMessage(
            id: 'msg-bg',
            teamId: 'team-1',
            fromMemberId: 'm-1',
            toMemberId: 'm-lead',
            body: '后台补发的结论',
            kind: AssistantTeamMessageKind.text,
            createdMs: 3,
          ),
        ],
      ),
    );
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView &&
            widget.markdown.contains('后台补发的结论'),
      ),
      findsNothing,
    );
    service.emit(
      const AssistantTeamChange(
        spaceId: 'space-1',
        teamId: 'team-1',
        conversationId: 'conv-lead',
        kind: AssistantTeamChangeKind.message,
      ),
    );
    // 变更重读已做去抖合并（约 120ms）：等过去抖窗口再断言。
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView &&
            widget.markdown.contains('后台补发的结论'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('400px 窄窗下团队面板可滚动且无溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final _FakeTeamService service = _FakeTeamService(_teamSnapshot());
    addTearDown(service.dispose);
    await tester.pumpWidget(
      _panel(service, config: _writableConfig, width: 400),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // 面板内容超出高度时由自身滚动容器承载，不产生渲染溢出。
    expect(tester.takeException(), isNull);
    expect(find.text('共享任务板（1）'), findsOneWidget);
    final RenderBox dialog = tester.renderObject(find.byType(Dialog));
    expect(dialog.size.width, lessThanOrEqualTo(400));
  });
}
