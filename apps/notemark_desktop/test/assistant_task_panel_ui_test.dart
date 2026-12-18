import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:notemark_desktop/features/assistant/assistant_activity_sidebar.dart';
import 'package:notemark_desktop/features/assistant/assistant_agent_detail_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_agent_runs_panel.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_images.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_task_tree.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript_view.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

class _RunsService extends Fake implements AssistantService {
  final _registries = <String, AssistantSubAgentRegistry>{};

  @override
  AssistantSubAgentRegistry subAgentRegistryFor(String spaceId) =>
      _registries.putIfAbsent(spaceId, AssistantSubAgentRegistry.new);

  @override
  Future<void> restoreSubAgents(String spaceId, String conversationId) async {}
}

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

AssistantService _service() {
  final Directory root = Directory.systemTemp.createTempSync(
    'notemark_panel_ui_',
  );
  addTearDown(() => root.deleteSync(recursive: true));
  return AssistantService(
    paths: NotemarkV2PathsImpl(root.path),
    secureStorage: _MemorySecureStorage(),
  );
}

void main() {
  testWidgets('点击普通子代理携带其 runId 打开对应详情', (WidgetTester tester) async {
    final AssistantService service = _service();
    service
        .subAgentRegistryFor('space-1')
        .registerStart('run-a', conversationId: 'conv-1');
    service
        .subAgentRegistryFor('space-1')
        .registerStart('run-b', conversationId: 'conv-1');
    String? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: AssistantTaskTree(
                spaceId: 'space-1',
                service: service,
                conversationId: 'conv-1',
                onOpenSubAgent: () {},
                onOpenAgentDetail: (String runId) => opened = runId,
                onOpenTeam: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 每个普通子代理行点开时携带自己的 runId，而不是统一落到第一个。
    await tester.tap(find.text('子代理 run-b'));
    await tester.pump();
    expect(opened, 'run-b');

    await tester.tap(find.text('子代理 run-a'));
    await tester.pump();
    expect(opened, 'run-a');
  });

  testWidgets('后台任务层级展示状态点、当前工具与耗时，整行可点', (WidgetTester tester) async {
    final AssistantService service = _service();
    service.subAgentRegistryFor('space-1')
      ..registerStart('run-1', conversationId: 'conv-1')
      ..recordEvent(
        'run-1',
        const AssistantRunEvent(
          toolName: 'search_library',
          toolCallId: 'c1',
          toolArguments: '{}',
          toolStatus: '正在调用工具 search_library',
        ),
      )
      ..registerResult(
        const AssistantSubAgentResult(
          id: 'run-1',
          text: '第一层报告',
          toolCalls: 1,
          cancelled: false,
        ),
      );
    service.subAgentRegistryFor('space-1')
      ..registerStart('run-2', conversationId: 'conv-1')
      ..recordEvent(
        'run-2',
        const AssistantRunEvent(
          toolName: 'read_note',
          toolCallId: 'c2',
          toolStatus: '正在调用工具 read_note',
        ),
      );

    int clicked = 0;
    int teamClicked = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: AssistantTaskTree(
                spaceId: 'space-1',
                service: service,
                conversationId: 'conv-1',
                onOpenSubAgent: () => clicked++,
                onOpenTeam: () => teamClicked++,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 任务区只列真实运行：没有运行记录时不伪造「子代理 / 团队协作」两行入口。
    expect(find.text('子代理'), findsNothing);
    expect(find.byType(AssistantTaskRow), findsWidgets);
    // 运行结束后当前工具清空，保留调用次数和最终状态。
    final completed = tester
        .widget<AssistantTaskRow>(find.byType(AssistantTaskRow).first)
        .node;
    expect(completed.status, AssistantTaskStatus.completed);
    expect(completed.detail, contains('1 次工具'));
    expect(find.textContaining('search_library'), findsNothing);
    expect(find.textContaining('read_note'), findsWidgets);
    expect(find.textContaining('已完成'), findsWidgets);
    expect(find.textContaining('运行中'), findsWidgets);

    // 未加入团队时团队入口以「团队协作」一处呈现，点它进入团队面板。
    expect(find.text('团队协作'), findsOneWidget);
    await tester.tap(find.text('团队协作'));
    await tester.pump();
    expect(teamClicked, 1);

    await tester.tap(find.byType(AssistantTaskRow).at(1));
    await tester.pump();
    expect(clicked, 1);
  });

  testWidgets('只读详情按历史渲染用户、助手正文与分析步骤，无运行按钮', (WidgetTester tester) async {
    final AssistantService service = _service();
    service
        .subAgentRegistryFor('space-1')
        .registerStart('run-md', conversationId: 'conv-1', task: '【团队事件】整理资料');
    service
        .subAgentRegistryFor('space-1')
        .recordMessage(
          'run-md',
          const AssistantMessage(
            role: AssistantRole.user,
            content: '【团队事件】整理资料',
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .recordEvent(
          'run-md',
          const AssistantRunEvent(text: '# 标题\n\n**加粗**正文', done: true),
        );
    service
        .subAgentRegistryFor('space-1')
        .recordEvent(
          'run-md',
          const AssistantRunEvent(
            toolName: 'search_library',
            toolCallId: 'c1',
            toolStatus: '正在调用工具 search_library',
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .recordEvent(
          'run-md',
          const AssistantRunEvent(
            toolName: 'search_library',
            toolCallId: 'c1',
            toolStatus: '工具完成 search_library',
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .recordMessage(
          'run-md',
          const AssistantMessage(
            role: AssistantRole.assistant,
            content: '# 标题\n\n**加粗**正文',
            reasoning: '先查再写',
            toolCalls: <AssistantToolCall>[
              AssistantToolCall(
                id: 'c1',
                name: 'search_library',
                argumentsJson: '{"query":"a"}',
              ),
            ],
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .recordMessage(
          'run-md',
          const AssistantMessage(
            role: AssistantRole.tool,
            content: '工具结果正文',
            toolCallId: 'c1',
            toolName: 'search_library',
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'run-md',
            text: '# 标题\n\n**加粗**正文',
            toolCalls: 1,
            cancelled: false,
          ),
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-md',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('运行'), findsNothing);
    expect(find.text('只读工具'), findsNothing);
    expect(find.text('子任务'), findsNothing);
    expect(find.text('补充子任务消息'), findsNothing);
    expect(find.byTooltip('关闭'), findsOneWidget);
    // 历史用户输入（团队事件）独立成块；思考在正文之前、工具在正文之后。
    expect(find.text('团队事件'), findsOneWidget);
    expect(find.text('已思考'), findsOneWidget);
    expect(find.text('已调用工具'), findsOneWidget);
    expect(find.textContaining('思考 · 先查再写'), findsNothing, reason: '历史分析块默认折叠');
    // 与主页面一致：正文由 NotemarkMarkdownView 渲染，而非 SelectableText 简化版。
    expect(find.byType(NotemarkMarkdownView), findsWidgets);
    // 工具调用收在正文之后的分析块里；展开折叠头后显示一行紧凑步骤行。
    await tester.tap(find.text('已调用工具'));
    await tester.pumpAndSettle();
    expect(find.textContaining('search_library · a'), findsOneWidget);
    // 分析块不使用工具大卡片；具体参数与结果在点开该步骤行后原位展开。
    expect(find.byType(AssistantToolCallCard), findsNothing);
    await tester.tap(find.textContaining('search_library · a'));
    await tester.pump();
    expect(find.text('参数'), findsOneWidget);
    expect(find.textContaining('工具结果正文'), findsOneWidget);
    // 已完成的历史不会重复渲染成流式气泡。
    expect(find.textContaining('正在生成'), findsNothing);
  });

  testWidgets('400px 窄屏层级任务与详情无渲染溢出异常', (WidgetTester tester) async {
    final AssistantService service = _service();
    service.subAgentRegistryFor('space-1')
      ..registerStart('run-narrow', conversationId: 'conv-1')
      ..recordEvent(
        'run-narrow',
        const AssistantRunEvent(
          toolName:
              'a_very_long_tool_name_that_must_not_overflow_narrow_screen',
          toolCallId: 'c1',
          toolStatus: '正在调用工具 a_very_long_tool_name_that_must_not_overflow_narrow_screen',
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: AssistantTaskTree(
                spaceId: 'space-1',
                service: service,
                conversationId: 'conv-1',
                onOpenSubAgent: () {},
                onOpenTeam: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: AssistantAgentDetailView(
              spaceId: 'space-1',
              service: service,
              conversationId: 'conv-1',
              runId: 'run-narrow',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('团队层级展示成员与 lead 状态', (WidgetTester tester) async {
    final AssistantService service = _service();
    const List<AssistantTeamMember> members = <AssistantTeamMember>[
      AssistantTeamMember(
        id: 'm-lead',
        teamId: 'team-1',
        name: '主控',
        role: AssistantTeamRole.lead,
        conversationId: 'conv-1',
        status: AssistantTeamMemberStatus.idle,
        lastActiveMs: 1,
        revision: 1,
      ),
      AssistantTeamMember(
        id: 'm-worker',
        teamId: 'team-1',
        name: '执行者',
        role: AssistantTeamRole.member,
        conversationId: 'conv-worker',
        status: AssistantTeamMemberStatus.busy,
        lastActiveMs: 1,
        revision: 1,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantTaskTree(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            onOpenSubAgent: () {},
            onOpenTeam: () {},
            teamMembers: members,
            teamName: '写作团队',
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('写作团队'), findsOneWidget);
    // leader 是主 agent，不列入后台任务；成员行来自快照（尚未进入注册表时补齐）。
    expect(find.textContaining('主控'), findsNothing);
    expect(find.text('执行者'), findsOneWidget);
    expect(find.textContaining('运行中'), findsWidgets);
    // 建队后不再出现第二个创建入口。
    expect(find.text('创建团队'), findsNothing);
  });

  testWidgets('注册表与快照成员按 id 去重，且排除 leader', (WidgetTester tester) async {
    final AssistantService service = _service();
    // 团队成员按身份合并到一行，每次运行都有独立标识。
    service
        .subAgentRegistryFor('space-1')
        .registerStart(
          'm-worker',
          conversationId: 'conv-1',
          kind: AssistantSubAgentKind.team,
          name: '执行者',
          task: '【团队事件】整理资料',
        );
    int memberOpened = 0;
    const List<AssistantTeamMember> members = <AssistantTeamMember>[
      AssistantTeamMember(
        id: 'm-lead',
        teamId: 'team-1',
        name: '主控',
        role: AssistantTeamRole.lead,
        conversationId: 'conv-1',
        status: AssistantTeamMemberStatus.idle,
        lastActiveMs: 1,
        revision: 1,
      ),
      AssistantTeamMember(
        id: 'm-worker',
        teamId: 'team-1',
        name: '执行者',
        role: AssistantTeamRole.member,
        conversationId: 'team:team-1:m-worker',
        status: AssistantTeamMemberStatus.busy,
        lastActiveMs: 1,
        revision: 1,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantTaskTree(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            onOpenSubAgent: () {},
            onOpenTeam: () {},
            onOpenMemberDetail: (_) => memberOpened++,
            teamMembers: members,
            teamName: '写作团队',
          ),
        ),
      ),
    );
    await tester.pump();

    // 团队根节点一行 + 注册表成员一行；不出现 leader 行，也不重复成员行。
    expect(find.text('写作团队'), findsOneWidget);
    expect(find.text('执行者'), findsOneWidget);
    expect(find.textContaining('主控'), findsNothing);
    expect(find.text('创建团队'), findsNothing);

    final worker = tester
        .widget<AssistantTaskRow>(find.byType(AssistantTaskRow).last)
        .node;
    expect(
      worker.id,
      service.subAgentRegistryFor('space-1').runIdOf('m-worker'),
    );
    expect(worker.id, isNot('m-worker'));
    expect(worker.detail, contains('最近运行：排队中'));
    await tester.tap(find.text('执行者'));
    await tester.pump();
    expect(memberOpened, 1);
  });

  testWidgets('切换数据空间时，同名会话的运行列表和后续事件相互隔离', (tester) async {
    final service = _RunsService();
    Future<void> open(String space) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AssistantAgentRunsPanel(
              service: service,
              spaceId: space,
              conversationId: 'conv',
            ),
          ),
        ),
      );
      await tester.pump();
    }

    service
        .subAgentRegistryFor('a')
        .registerStart('run-one', conversationId: 'conv');
    await open('a');
    expect(find.text('运行 ID：run-one'), findsOneWidget);
    await open('b');
    expect(find.text('运行 ID：run-one'), findsNothing);
    expect(find.text('本会话暂无后台运行记录。'), findsOneWidget);
    service
        .subAgentRegistryFor('b')
        .registerStart('run-two', conversationId: 'conv');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('运行 ID：run-two'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('运行面板在窄窗跟随选中成员的新一轮，排除仅登记的成员', (tester) async {
    tester.view.physicalSize = const Size(400, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = _RunsService();
    final registry = service.subAgentRegistryFor('space-1');
    registry.restore('empty', {
      'id': 'empty',
      'name': '未派工',
      'kind': 'team',
      'conversationId': 'conv-1',
      'finished': true,
    });
    registry.registerStart(
      'other',
      conversationId: 'conv-1',
      kind: AssistantSubAgentKind.team,
      name: 'A',
    );
    void start() => registry.registerStart(
      'worker',
      conversationId: 'conv-1',
      kind: AssistantSubAgentKind.team,
      name: 'B',
    );
    start();
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'worker',
        text: '已交付',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    final first = registry.runIdOf('worker')!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentRunsPanel(
            service: service,
            spaceId: 'space-1',
            conversationId: 'conv-1',
            initialRunId: first,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('未派工'), findsNothing);
    expect(find.text('运行 ID：$first'), findsOneWidget);
    expect(find.textContaining('最近运行：已完成'), findsOneWidget);
    start();
    final second = registry.runIdOf('worker')!;
    expect(second, isNot(first));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text('运行 ID：$second'), findsOneWidget);
    expect(find.textContaining('最近运行：排队中'), findsOneWidget);
    registry.recordEvent('worker', const AssistantRunEvent(text: '本轮输出'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.textContaining('最近运行：运行中'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is NotemarkMarkdownView && widget.markdown == '本轮输出',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('旧历史无事件时，新 started/response 仍即时显示当前流', (
    WidgetTester tester,
  ) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    // 旧的一轮：canonical 历史有正文，但事件早已裁剪/未恢复。
    registry.registerStart('run-wake', conversationId: 'conv-1');
    registry.recordMessage(
      'run-wake',
      const AssistantMessage(role: AssistantRole.user, content: '旧任务'),
    );
    registry.recordMessage(
      'run-wake',
      const AssistantMessage(role: AssistantRole.assistant, content: '旧的已完成回复'),
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'run-wake',
        text: '旧的已完成回复',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    // 新一次唤醒：历史保留，进入运行态并产生新的流式正文。
    registry.registerStart('run-wake', conversationId: 'conv-1');
    registry.recordEvent('run-wake', const AssistantRunEvent(text: '新一轮实时正文'));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-wake',
          ),
        ),
      ),
    );
    await tester.pump();

    // 历史仍在，新流不被旧历史前缀比较吞掉，立即可见。
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown == '旧的已完成回复',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown == '新一轮实时正文',
      ),
      findsOneWidget,
    );
  });

  testWidgets('助手消息提交后流尾清空，下一轮正文不重复上一轮流式内容', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-turn', conversationId: 'conv-1');
    registry.recordEvent('run-turn', const AssistantRunEvent(text: '第一轮流式正文'));
    // 提交第一条助手消息：registry 会发出 assistant_committed 清理当前流尾。
    registry.recordMessage(
      'run-turn',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '第一轮已提交正文',
      ),
    );
    registry.recordEvent('run-turn', const AssistantRunEvent(text: '第二轮实时正文'));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-turn',
          ),
        ),
      ),
    );
    await tester.pump();

    // 已提交的历史只出现一次，流只展示提交后的新正文。
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown == '第一轮已提交正文',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown == '第二轮实时正文',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is NotemarkMarkdownView && widget.markdown == '第一轮流式正文',
      ),
      findsNothing,
    );
  });

  testWidgets('完成态状态区分已取消与失败', (WidgetTester tester) async {
    final AssistantService service = _service();
    service
        .subAgentRegistryFor('space-1')
        .registerStart('run-cancel', conversationId: 'c9');
    service
        .subAgentRegistryFor('space-1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'run-cancel',
            text: '',
            toolCalls: 0,
            cancelled: true,
          ),
        );
    service
        .subAgentRegistryFor('space-1')
        .registerStart('run-fail', conversationId: 'c9');
    service
        .subAgentRegistryFor('space-1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'run-fail',
            text: '',
            toolCalls: 0,
            cancelled: false,
            error: '连接中断',
          ),
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'c9',
            runId: 'run-cancel',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('已取消'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'c9',
            runId: 'run-fail',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('失败'), findsOneWidget);
    expect(find.text('连接中断'), findsOneWidget);
  });

  testWidgets('旧历史与新流使用同名工具时各自成块，不互相吞掉', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    // 旧的一轮：read_note 已提交到 canonical 并带工具结果，run 已结束。
    registry.registerStart('run-scope', conversationId: 'conv-1');
    registry.recordMessage(
      'run-scope',
      const AssistantMessage(role: AssistantRole.user, content: '旧任务'),
    );
    registry.recordMessage(
      'run-scope',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(
            id: 'c-old',
            name: 'read_note',
            argumentsJson: '{"id":"old"}',
          ),
        ],
      ),
    );
    registry.recordMessage(
      'run-scope',
      const AssistantMessage(
        role: AssistantRole.tool,
        content: '旧工具结果',
        toolCallId: 'c-old',
        toolName: 'read_note',
      ),
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'run-scope',
        text: '',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    // 新一次唤醒：没有新的 canonical，只有当前流里的 read_note 调用。
    registry.registerStart('run-scope', conversationId: 'conv-1');
    registry.recordEvent(
      'run-scope',
      const AssistantRunEvent(
        toolName: 'read_note',
        toolCallId: 'c-new',
        toolStatus: '正在调用工具 read_note',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-scope',
          ),
        ),
      ),
    );
    await tester.pump();

    // 旧历史的 read_note 不应把新一轮同名工具误判为“已提交”而隐藏：
    // 历史块与当前流块各一个，两个折叠头都概括为「已调用工具」。
    expect(find.text('已调用工具'), findsNWidgets(2));
    expect(find.textContaining('read_note · old'), findsNothing);
    // 两块都默认折叠：历史与当前流的步骤行都不可见。
    expect(find.text('read_note'), findsNothing);
    // 展开历史块只显示历史步骤行，当前流块仍折叠。
    await tester.tap(find.text('已调用工具').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('read_note · old'), findsOneWidget);
    expect(find.text('read_note'), findsNothing, reason: '当前流块仍按默认折叠');
    // 展开当前流块：同名工具的紧凑步骤行在运行块内独立显示。
    await tester.tap(find.text('已调用工具').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('read_note'), findsOneWidget);
    expect(find.byType(AssistantToolCallCard), findsNothing);
  });

  testWidgets('运行中已提交的工具步骤与流式思考合成同一个分析块', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-live', conversationId: 'conv-1');
    registry.recordMessage(
      'run-live',
      const AssistantMessage(role: AssistantRole.user, content: '派工任务'),
    );
    // 子代理每收到一次模型响应就写入历史：这一步只有工具调用，没有正文。
    registry.recordMessage(
      'run-live',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(
            id: 'c-live',
            name: 'read',
            argumentsJson: '{"path":"a.md"}',
          ),
        ],
      ),
    );
    // 流式尾部接着输出新的思考：它与上一步的工具调用属于同一轮同一条时间线。
    registry.recordEvent(
      'run-live',
      const AssistantRunEvent(reasoning: '继续思考'),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-live',
          ),
        ),
      ),
    );
    await tester.pump();

    // 「分析」块只按正文分隔：提交边界不把同一轮切成两个折叠头。
    expect(find.text('已搜索代码并读取文件'), findsOneWidget);
    expect(find.text('已思考'), findsNothing);
    // 派工任务仍是历史里的独立条目，不被并进时间线。
    expect(find.text('派工任务'), findsOneWidget);
  });

  testWidgets('后台常驻命令展示命令、状态与残留进程数，并给出停止入口', (WidgetTester tester) async {
    int stopped = 0;
    // 命令已返回、进程还在：这是唯一会进入后台任务的形态。
    const AssistantBackgroundCommand leftover = AssistantBackgroundCommand(
      id: 'cmd-2',
      conversationId: 'conv-1',
      toolName: 'bash',
      command: 'python -m http.server 8000',
      startedAtMs: 1000,
      endedAtMs: 3100,
      status: AssistantCommandStatus.done,
      leftovers: <AssistantCommandProcess>[
        AssistantCommandProcess(pid: 201, name: 'python.exe'),
        AssistantCommandProcess(pid: 202, name: 'conhost.exe'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantCommandRow(command: leftover, onStop: () => stopped++),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('python -m http.server 8000'), findsOneWidget);
    // 命令已返回但进程还在：必须标出进程数，用户才知道还能停。
    expect(find.textContaining('命令已返回 · 2 个进程仍在跑'), findsOneWidget);
    expect(find.byTooltip('停止并结束它的进程'), findsOneWidget);

    await tester.tap(find.byTooltip('停止并结束它的进程'));
    await tester.pump();
    expect(stopped, 1);
  });

  testWidgets('子代理详情复用主对话的时间线、分析块与状态行', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-reuse', conversationId: 'conv-1');
    registry.recordMessage(
      'run-reuse',
      const AssistantMessage(role: AssistantRole.user, content: '【团队事件】整理资料'),
    );
    registry.recordMessage(
      'run-reuse',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '已完成整理',
        reasoning: '先看目录',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(
            id: 'c-reuse',
            name: 'read',
            argumentsJson: '{"path":"a.md"}',
          ),
        ],
      ),
    );
    registry.recordMessage(
      'run-reuse',
      const AssistantMessage(
        role: AssistantRole.tool,
        content: '文件内容',
        toolCallId: 'c-reuse',
        toolName: 'read',
      ),
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'run-reuse',
        text: '已完成整理',
        toolCalls: 1,
        cancelled: false,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-reuse',
          ),
        ),
      ),
    );
    await tester.pump();

    // 助手回复走主对话的时间线与「分析」折叠块，详情不自绘平行实现。
    expect(find.byType(AssistantTimelineView), findsOneWidget);
    expect(find.byType(AssistantAnalysisBlock), findsNWidgets(2));
    // 结束态状态行与流式气泡共用同一个组件。
    expect(find.byType(AssistantRunStatusRow), findsOneWidget);
    expect(find.textContaining('已完成'), findsWidgets);
    expect(find.textContaining('次工具'), findsOneWidget);
    // 只读：不出现任何发送、运行或停止入口。
    expect(find.byTooltip('停止生成'), findsNothing);
    expect(find.byTooltip('发送'), findsNothing);
  });

  testWidgets('子代理增量超过事件窗口，丢帧和重新打开都能还原分析块且不重复', (tester) async {
    final service = _service();
    final registry = service.subAgentRegistryFor('space-1');
    const id = 'live-overflow';
    registry.registerStart(id, conversationId: 'conv-1');
    Widget page() => MaterialApp(
      home: Scaffold(
        body: AssistantAgentDetailView(
          spaceId: 'space-1',
          service: service,
          conversationId: 'conv-1',
          runId: id,
        ),
      ),
    );
    await tester.pumpWidget(page());
    registry.recordEvent(id, const AssistantRunEvent(reasoning: '开头'));
    await tester.pump();
    await tester.pump();
    registry.recordEvent(id, const AssistantRunEvent(reasoning: '续段'));
    registry.recordEvent(id, const AssistantRunEvent(text: '正文'));
    registry.recordEvent(id, const AssistantRunEvent(reasoning: '第二步'));
    const count = AssistantSubAgentRegistry.eventHistoryLimit + 5;
    for (int i = 0; i < count; i++) {
      registry.recordEvent(id, const AssistantRunEvent(text: '字'));
    }
    await tester.pump();
    await tester.pump();
    expect(
      registry.events(id),
      hasLength(AssistantSubAgentRegistry.eventHistoryLimit),
    );
    void checkLive() {
      final blocks = tester.widgetList<AssistantAnalysisBlock>(
        find.byType(AssistantAnalysisBlock),
      );
      expect(blocks.map((block) => block.steps.single.reasoning), [
        '开头续段',
        '第二步',
      ]);
      expect(find.text('正文'), findsOneWidget);
      expect(find.text('字' * count), findsOneWidget);
    }

    checkLive();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tester.pump();
    checkLive();

    registry.recordMessage(
      id,
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '最终结果',
        reasoning: '完整分析',
      ),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(page());
    await tester.pump();
    expect(
      tester
          .widget<AssistantAnalysisBlock>(find.byType(AssistantAnalysisBlock))
          .steps
          .single
          .reasoning,
      '完整分析',
    );
    expect(find.text('最终结果'), findsOneWidget);
    expect(find.text('正文'), findsNothing);
  });

  testWidgets('子代理重试不重放已提交正文，工具与新分析仍在原位', (tester) async {
    final service = _service();
    const id = 'live-retry';
    service.subAgentRegistryFor('space-1')
      ..registerStart(id, conversationId: 'conv-1')
      ..recordMessage(
        id,
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '说明',
          toolCalls: [
            AssistantToolCall(id: 'read-1', name: 'read', argumentsJson: '{}'),
          ],
        ),
      )
      ..recordEvent(
        id,
        const AssistantRunEvent(
          toolName: 'read',
          toolCallId: 'read-1',
          toolStatus: '工具完成：read',
        ),
      )
      ..recordEvent(id, const AssistantRunEvent(reasoning: '继续分析'))
      ..recordEvent(id, const AssistantRunEvent(text: '草稿'))
      ..recordEvent(id, const AssistantRunEvent(textReplacement: '说明'))
      ..recordEvent(id, const AssistantRunEvent(text: '结论'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: id,
          ),
        ),
      ),
    );
    await tester.pump();
    final block = tester.widget<AssistantAnalysisBlock>(
      find.byType(AssistantAnalysisBlock),
    );
    expect(block.steps, hasLength(2));
    expect(block.steps.first.activity?.toolCallId, 'read-1');
    expect(block.steps.last.reasoning, '继续分析');
    expect(find.text('说明'), findsOneWidget);
    expect(find.text('草稿'), findsNothing);
    expect(find.text('结论'), findsOneWidget);
  });

  testWidgets('重新唤醒子代理时旧轮工具标识不能吞掉本轮分析块', (tester) async {
    final service = _service();
    const id = 'reused-tool';
    service.subAgentRegistryFor('space-1')
      ..registerStart(id, conversationId: 'conv-1')
      ..recordMessage(
        id,
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          toolCalls: [
            AssistantToolCall(id: 'call', name: 'read', argumentsJson: '{}'),
          ],
        ),
      )
      ..registerStart(id, conversationId: 'conv-1')
      ..recordMessage(
        id,
        const AssistantMessage(role: AssistantRole.user, content: '新任务'),
      )
      ..recordEvent(
        id,
        const AssistantRunEvent(
          toolName: 'read',
          toolCallId: 'call',
          toolStatus: '正在调用工具：read',
        ),
      );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: id,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AssistantAnalysisBlock), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(AssistantStreamingBubble),
        matching: find.text('已搜索代码并读取文件'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('子代理连续追加正文和思考只更新气泡，历史提交时刷新列表', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    const String id = 'live-history';
    registry.registerStart(id, conversationId: 'conv-1');
    for (int i = 0; i < 100; i++) {
      registry.recordMessage(
        id,
        AssistantMessage(
          role: AssistantRole.user,
          content: '任务 $i',
          createdMs: i + 1,
        ),
      );
    }
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: id,
          ),
        ),
      ),
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final Finder transcript = find.byType(AssistantTranscriptView);
    final AssistantTranscriptView before = tester.widget(transcript);
    for (int i = 0; i < 20; i++) {
      registry.recordEvent(id, const AssistantRunEvent(reasoning: '检查'));
    }
    registry.recordEvent(id, const AssistantRunEvent(text: '末尾结果'));
    await tester.pump();
    await tester.pump();
    expect(find.text('末尾结果'), findsOneWidget);
    expect(tester.widget(transcript), same(before));
    registry.recordMessage(
      id,
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '提交结果',
        createdMs: 101,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('提交结果'), findsOneWidget);
    expect(find.text('末尾结果'), findsNothing);
  });

  testWidgets('运行中的子代理详情共用流式气泡并在追加内容时贴底', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-tail', conversationId: 'conv-1');
    registry.recordMessage(
      'run-tail',
      const AssistantMessage(role: AssistantRole.user, content: '【团队事件】长任务'),
    );
    registry.recordEvent(
      'run-tail',
      AssistantRunEvent(
        text: List<String>.generate(40, (int i) => '流式正文第 $i 行。').join('\n\n'),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-tail',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 运行中：流式气泡与状态行都是主对话的共用组件。
    expect(find.byType(AssistantStreamingBubble), findsOneWidget);
    expect(find.byType(AssistantRunStatusRow), findsOneWidget);
    // 详情与主对话共用同一个滚动列表：控制器取自同一条 CustomScrollView。
    final Finder listFinder = find.byKey(
      const ValueKey<String>('assistant-message-list'),
    );
    final ScrollController detailScroll = tester
        .widget<CustomScrollView>(listFinder)
        .controller!;
    await tester.pump();
    expect(
      detailScroll.offset,
      closeTo(detailScroll.position.maxScrollExtent, 1),
      reason: '运行中的新内容到达时详情跟随尾部',
    );

    // 用户上滑离开底部后，后续追加不再抢回滚动位置。
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(listFinder),
        scrollDelta: const Offset(0, -240),
      ),
    );
    await tester.pump();
    final double readingOffset = detailScroll.offset;
    expect(readingOffset, lessThan(detailScroll.position.maxScrollExtent));
    registry.recordEvent(
      'run-tail',
      AssistantRunEvent(
        text: List<String>.generate(40, (int i) => '追加上文第 $i 行。').join('\n\n'),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(detailScroll.offset, closeTo(readingOffset, 1));
  });

  testWidgets('空态与失败态用设计系统组件表达', (WidgetTester tester) async {
    final AssistantService service = _service();
    service.subAgentRegistryFor('space-1')
      ..registerStart('run-empty', conversationId: 'conv-9')
      ..registerResult(
        const AssistantSubAgentResult(
          id: 'run-empty',
          text: '',
          toolCalls: 0,
          cancelled: false,
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-9',
            runId: 'run-empty',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(NotemarkEmptyState), findsOneWidget);
    expect(find.text('暂无运行记录'), findsOneWidget);

    service.subAgentRegistryFor('space-1')
      ..registerStart('run-error', conversationId: 'conv-9')
      ..registerResult(
        const AssistantSubAgentResult(
          id: 'run-error',
          text: '',
          toolCalls: 0,
          cancelled: false,
          error: '连接中断',
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-9',
            runId: 'run-error',
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(NotemarkBanner), findsOneWidget);
    expect(find.text('连接中断'), findsOneWidget);
    expect(find.textContaining('失败'), findsWidgets);
  });

  testWidgets('只读详情与主对话共用滚动反馈：离开底部出现「回到最新」并可一键回到底部', (
    WidgetTester tester,
  ) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-latest', conversationId: 'conv-1');
    for (int i = 0; i < 30; i++) {
      registry.recordMessage(
        'run-latest',
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '第 $i 段回复正文。',
          createdMs: 1000 + i,
        ),
      );
    }
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'run-latest',
        text: '完成',
        toolCalls: 0,
        cancelled: false,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-latest',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    // 停在底部时不显示「回到最新」。
    expect(find.byTooltip('回到最新'), findsNothing);

    final Finder listFinder = find.byKey(
      const ValueKey<String>('assistant-message-list'),
    );
    final ScrollController controller = tester
        .widget<CustomScrollView>(listFinder)
        .controller!;
    controller.jumpTo(controller.position.maxScrollExtent - 320);
    await tester.pump();
    expect(find.byTooltip('回到最新'), findsOneWidget, reason: '离开底部后常驻回到最新');

    await tester.tap(find.byTooltip('回到最新'));
    await tester.pumpAndSettle();
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
      reason: '点击后回到底部',
    );
    expect(find.byTooltip('回到最新'), findsNothing);
  });

  testWidgets('只读详情与主对话共用滚动位置记忆：切走后回来仍停在原处', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    registry.registerStart('run-mem', conversationId: 'conv-1');
    for (int i = 0; i < 30; i++) {
      registry.recordMessage(
        'run-mem',
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '第 $i 段回复正文。',
          createdMs: 1000 + i,
        ),
      );
    }
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'run-mem',
        text: '完成',
        toolCalls: 0,
        cancelled: false,
      ),
    );

    Widget build() => MaterialApp(
      home: Scaffold(
        body: AssistantAgentDetailView(
          spaceId: 'space-1',
          service: service,
          conversationId: 'conv-1',
          runId: 'run-mem',
        ),
      ),
    );

    await tester.pumpWidget(build());
    await tester.pump();
    await tester.pump();

    final Finder listFinder = find.byKey(
      const ValueKey<String>('assistant-message-list'),
    );
    final ScrollController first = tester
        .widget<CustomScrollView>(listFinder)
        .controller!;
    first.jumpTo(first.position.maxScrollExtent - 400);
    await tester.pump();
    final double expected = first.offset;
    expect(expected, lessThan(first.position.maxScrollExtent));

    // 切走再回来：详情重建后回到上次离开的位置。
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pump();
    await tester.pumpWidget(build());
    await tester.pump();
    await tester.pump();

    final ScrollController second = tester
        .widget<CustomScrollView>(listFinder)
        .controller!;
    expect(second.offset, closeTo(expected, 2), reason: '重新打开同一运行应恢复上次离开的偏移量');
    expect(find.byTooltip('回到最新'), findsOneWidget);
  });

  testWidgets('只读详情把工具产出的图片内联到对应工具步骤，与主对话同一规则', (WidgetTester tester) async {
    final AssistantService service = _service();
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      'space-1',
    );
    const String pngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    registry
      ..registerStart('run-img', conversationId: 'conv-1')
      ..recordMessage(
        'run-img',
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '截图已生成。',
          createdMs: 1000,
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(
              id: 'shot-1',
              name: 'screenshot',
              argumentsJson: '{}',
            ),
          ],
        ),
      )
      ..recordMessage(
        'run-img',
        const AssistantMessage(
          role: AssistantRole.tool,
          content: '已截图',
          toolCallId: 'shot-1',
          toolName: 'screenshot',
          images: <AssistantImage>[
            AssistantImage(mimeType: 'image/png', dataBase64: pngBase64),
          ],
        ),
      )
      ..registerResult(
        const AssistantSubAgentResult(
          id: 'run-img',
          text: '截图已生成。',
          toolCalls: 1,
          cancelled: false,
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AssistantAgentDetailView(
            spaceId: 'space-1',
            service: service,
            conversationId: 'conv-1',
            runId: 'run-img',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(
      find.byType(AssistantImageSummary),
      findsOneWidget,
      reason: '工具产出图片内联为工具步骤下的折叠摘要，不再丢失',
    );
    expect(find.textContaining('已查看'), findsWidgets);
  });

  testWidgets('后台任务行与后台终端行用类型前缀区分', (WidgetTester tester) async {
    final JobView job = JobView(
      id: 'bash-1',
      kind: 'bash',
      label: 'dart test',
      owner: 'space\u0001conv-1',
      status: JobStatus.completed,
      startedAt: 1000,
      finishedAt: 40000,
    );
    final TerminalSession session = TerminalSession(
      id: 'term-1',
      kind: TerminalKind.systemDefault,
      title: 'PowerShell',
      columns: 80,
      lines: 24,
      origin: TerminalOrigin.agent,
      ownerConversationId: 'conv-1',
      startedAtMs: DateTime.now().millisecondsSinceEpoch - 2000,
    )..status = TerminalSessionStatus.running;
    addTearDown(session.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AssistantJobRow(job: job, onStop: () {}),
              AssistantTerminalRow(session: session, onStop: () {}),
            ],
          ),
        ),
      ),
    );
    await tester.pump();

    // 任务行：任务 · 状态 · 耗时；终端行：终端 · 类型 · 状态 · 耗时。
    expect(find.text('任务 · 已完成 · 00:39'), findsOneWidget);
    expect(find.textContaining('终端 · PowerShell · 运行中'), findsOneWidget);
  });
}
