import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_run_activity.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 可控节奏的假网关：发送后保持「生成中」，分片由测试手动投递。
class _StreamingGateway implements AssistantAgentGateway {
  final Completer<void> started = Completer<void>();
  final StreamController<AssistantRunEvent> events =
      StreamController<AssistantRunEvent>();

  /// 投递一个正文分片。
  void emit(String text) => events.add(AssistantRunEvent(text: text));

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
  }

  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxTurns,
    required int maxRepeatedCalls,
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage message)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    // 模拟网关保持流式输出，收到运行取消后必须让消费端退出。
    cancellation?.whenCancelled.then((_) => events.close());
    if (!started.isCompleted) started.complete();
    await for (final AssistantRunEvent event in events.stream) {
      yield event;
    }
  }

  @override
  Future<void> close() async {}
}

typedef _Workbench = ({
  ProviderContainer container,
  AssistantService service,
  _StreamingGateway gateway,
  String spaceId,
});

void main() {
  const String conversationTabId = 'conv';
  const String dashboardTabId = 'dash';

  final Finder composer = find.descendant(
    of: find.byType(AssistantComposerInput),
    matching: find.byType(TextField),
  );

  Finder tab(String id) => find.byKey(ValueKey<String>('workbench-tab-$id'));

  /// 标签条上正在运行的会话图标（旋转环）。
  final Finder runningTabIcon = find.descendant(
    of: find.byType(WorkbenchTabStrip),
    matching: find.byWidgetPredicate(
      (Widget widget) => widget is LucideIcon && widget.name == 'loader-circle',
    ),
  );

  /// 交替推进真实异步与界面帧：真实数据库/文件 IO 需要 runAsync，界面刷新需要 pump。
  Future<void> settle(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 交替推进直到 [finder] 命中或超时。
  Future<bool> waitForFinder(
    WidgetTester tester,
    Finder finder, {
    int tries = 100,
  }) async {
    for (int i = 0; i < tries; i++) {
      if (finder.evaluate().isNotEmpty) return true;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    return finder.evaluate().isNotEmpty;
  }

  Future<bool> waitForFuture(
    WidgetTester tester,
    Future<void> future, {
    int tries = 100,
  }) async {
    bool done = false;
    unawaited(future.then((_) => done = true));
    for (int i = 0; i < tries; i++) {
      if (done) return true;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    return done;
  }

  /// 启动整套应用：一个分栏里放「工作台 + 会话」两个标签，会话标签处于选中态。
  Future<_Workbench> pumpWorkbench(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_tab_drag_state_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDiagnostics diagnostics = AppDiagnostics();
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        diagnostics,
      ),
    ))!;
    // 运行态由服务层统一上报；测试自建服务，要手动接到运行态集合上，
    // 否则标签条拿不到「正在运行」的会话，旋转图标不会出现。
    void Function(String conversationId, bool running)? reportRunning;
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _Storage(),
      onRunningChanged: (String conversationId, bool running) =>
          reportRunning?.call(conversationId, running),
    );

    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    await tester.runAsync(
      () => service.createConversation(
        space.id,
        id: 'c-stream',
        nowMs: 1,
        title: '流式会话',
      ),
    );
    final _StreamingGateway gateway = _StreamingGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await tester.runAsync(
      () => service.saveConfig(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.invalid/v1',
          model: 'test-model',
        ),
      ),
    );

    final WorkbenchSession session = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'workbench-left',
          tabs: <WorkbenchTab>[
            WorkbenchTab(
              id: dashboardTabId,
              path: AppRoutes.dashboard,
              title: '工作台',
            ),
            WorkbenchTab(
              id: conversationTabId,
              path: '/conversations/c-stream',
              title: '流式会话',
            ),
          ],
          activeTabId: conversationTabId,
        ),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'workbench-left',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
          workbenchInitialSessionProvider.overrideWithValue(session),
        ],
        child: const NotemarkApp(),
      ),
    );
    await settle(tester, steps: 20);

    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(DesktopShell)),
    );
    reportRunning = (String conversationId, bool running) => container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning(conversationId, running);
    expect(
      container.read(activeSpaceProvider)?.id,
      space.id,
      reason: '测试创建的会话必须落在应用当前激活空间，否则会话页会显示空态',
    );
    expect(
      await waitForFinder(tester, composer),
      isTrue,
      reason: '会话页应完成引导并渲染输入框',
    );
    return (
      container: container,
      service: service,
      gateway: gateway,
      spaceId: space.id,
    );
  }

  /// 发起一轮流式回复：假网关挂住本轮，界面进入「生成中」。
  Future<void> startStreaming(
    WidgetTester tester,
    _StreamingGateway gateway,
  ) async {
    await tester.enterText(composer, '请开始流式回复');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(
      await waitForFuture(tester, gateway.started.future),
      isTrue,
      reason: '发送后应进入 agent 执行',
    );
    await settle(tester, steps: 4);
    expect(find.text('正在生成…'), findsOneWidget, reason: '流式气泡应显示生成中');
  }

  String draftOf(WidgetTester tester) =>
      tester.widget<TextField>(composer).controller?.text ?? '';

  void testStreaming(
    String title,
    Future<void> Function(WidgetTester, _Workbench) body,
  ) {
    testWidgets(title, (tester) async {
      final harness = await pumpWorkbench(tester);
      try {
        await startStreaming(tester, harness.gateway);
        await body(tester, harness);
      } finally {
        // 运行与订阅使用测试时钟，交替推进帧与真实 IO 直到收尾结束。
        expect(await waitForFuture(tester, harness.service.dispose()), isTrue);
      }
    });
  }

  testStreaming('会话流式输出中在栏内拖动标签重排：回复继续、草稿与页面 State 保留', (
    tester,
    harness,
  ) async {
    harness.gateway.emit('第一段输出');
    await settle(tester, steps: 4);
    expect(find.textContaining('第一段输出'), findsWidgets);

    // 生成期间在输入框里留下未发送草稿，用于验证输入内容不被重置。
    await tester.enterText(composer, '未发送的草稿');
    await tester.pump();
    final State pageBefore = tester.state(find.byType(AssistantPage));

    // 把会话标签拖到工作台标签左侧：栏内重排。
    final Rect dashboardRect = tester.getRect(tab(dashboardTabId));
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(tab(conversationTabId)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveBy(const Offset(24, 0));
    await tester.pump();
    await drag.moveTo(Offset(dashboardRect.left + 6, dashboardRect.center.dy));
    await tester.pump(const Duration(milliseconds: 80));
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));

    expect(
      harness.container
          .read(workbenchTabsProvider)
          .columns
          .first
          .tabs
          .map((WorkbenchTab item) => item.id),
      <String>[conversationTabId, dashboardTabId],
      reason: '拖动会话标签应完成栏内重排',
    );
    expect(
      identical(pageBefore, tester.state(find.byType(AssistantPage))),
      isTrue,
      reason: '重排只改变标签顺序，不能重建会话页 State（否则 initState 会重新引导并清掉流式状态）',
    );
    expect(draftOf(tester), '未发送的草稿', reason: '重排后输入框内容应保留');
    expect(find.text('正在生成…'), findsOneWidget, reason: '重排后仍处于生成中');
    expect(runningTabIcon, findsOneWidget, reason: '重排后标签仍应显示旋转的运行中图标');

    harness.gateway.emit('第二段输出');
    await settle(tester, steps: 6);
    expect(
      find.textContaining('第二段输出'),
      findsWidgets,
      reason: '重排后新的流式分片应继续显示在对话里',
    );
    expect(tester.takeException(), isNull);
  });

  testStreaming('会话隐藏期间连续缩放窗口：后台回复继续且草稿与页面状态保留', (tester, harness) async {
    harness.gateway.emit('隐藏前输出');
    await settle(tester, steps: 4);
    await tester.enterText(composer, '窗口缩放期间的草稿');
    await tester.pump();
    final State page = tester.state(find.byType(AssistantPage));
    final WorkbenchTabsController tabs = harness.container.read(
      workbenchTabsProvider.notifier,
    );
    Future<void> verifyTransition() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final opacities = tester
          .widgetList<NotemarkRetainedPage>(find.byType(NotemarkRetainedPage))
          .where((page) => page.visible)
          .map((page) => page.child)
          .whereType<FadeTransition>()
          .map((fade) => fade.opacity.value);
      expect(opacities, contains(1.0), reason: '过渡中底层保持不透明');
      expect(opacities, contains(inExclusiveRange(0, 1)));
    }

    tabs.activateTab(dashboardTabId);
    await verifyTransition();
    await settle(tester, steps: 8);
    expect(find.byType(AssistantPage), findsNothing);
    final Finder retained = find.byType(AssistantPage, skipOffstage: false);
    expect(tester.state(retained), same(page));
    expect(TickerMode.valuesOf(tester.element(retained)).enabled, isFalse);
    harness.gateway.emit('隐藏期间继续输出');
    for (int frame = 0; frame < 20; frame++) {
      tester.view.physicalSize = ui.Size(1500 + frame * 8, 900 + frame * 2);
      await tester.pump(const Duration(milliseconds: 16));
    }
    tabs.activateTab(conversationTabId);
    await verifyTransition();
    await settle(tester, steps: 6);
    expect(tester.state(find.byType(AssistantPage)), same(page));
    expect(draftOf(tester), '窗口缩放期间的草稿');
    expect(find.textContaining('隐藏期间继续输出'), findsWidgets);
    expect(find.text('正在生成…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testStreaming('会话流式输出中跨栏移动标签：页面 State 复用、回复继续输出', (tester, harness) async {
    harness.gateway.emit('跨栏前输出');
    await settle(tester, steps: 4);
    expect(find.textContaining('跨栏前输出'), findsWidgets);
    await tester.enterText(composer, '未发送的草稿');
    await tester.pump();
    final State pageBefore = tester.state(find.byType(AssistantPage));

    // 在右侧新建空白分栏；分栏结构变化不应重建会话页。
    final WorkbenchTabsController controller = harness.container.read(
      workbenchTabsProvider.notifier,
    );
    final String sourceColumnId = harness.container
        .read(workbenchTabsProvider)
        .columns
        .first
        .id;
    expect(controller.splitColumnToNewColumn(sourceColumnId), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(
      identical(pageBefore, tester.state(find.byType(AssistantPage))),
      isTrue,
      reason: '拆分分栏只是页面元素搬到新位置，不能重建会话页 State',
    );
    final String targetColumnId = harness.container
        .read(workbenchTabsProvider)
        .columns
        .last
        .id;

    // 把会话标签拖到空白分栏的内容区：跨栏移动。
    final Rect target = tester.getRect(
      find.byKey(ValueKey<String>('workbench-region-$targetColumnId')),
    );
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(tab(conversationTabId)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveBy(const Offset(24, 12));
    await tester.pump();
    await drag.moveTo(target.center);
    await tester.pump(const Duration(milliseconds: 80));
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    expect(
      harness.container
          .read(workbenchTabsProvider)
          .columns
          .last
          .tabs
          .map((WorkbenchTab item) => item.id),
      <String>[conversationTabId],
      reason: '跨栏移动应把会话标签放进目标分栏',
    );
    expect(
      identical(pageBefore, tester.state(find.byType(AssistantPage))),
      isTrue,
      reason: '跨栏移动必须复用同一个会话页 State，换父不能重建页面',
    );
    expect(draftOf(tester), '未发送的草稿', reason: '跨栏后输入框内容应保留');
    expect(find.text('正在生成…'), findsOneWidget, reason: '跨栏后仍处于生成中');
    expect(runningTabIcon, findsOneWidget, reason: '跨栏移动后标签仍应显示旋转的运行中图标');

    harness.gateway.emit('跨栏后输出');
    await settle(tester, steps: 6);
    expect(
      find.textContaining('跨栏后输出'),
      findsWidgets,
      reason: '跨栏移动后新的流式分片应继续显示',
    );
    expect(tester.takeException(), isNull);
  });
}
