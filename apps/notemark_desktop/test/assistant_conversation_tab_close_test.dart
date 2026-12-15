import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_navigation_pane.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/dashboard/dashboard_page.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 删除会话后工作台标签同步关闭的回归测试。
///
/// 覆盖左侧会话导航（应用级：活动标签与后台标签两种情况）、对话页内会话索引
/// 两处删除入口，以及 `/conversations/<id>` 与 `/ai-remote/<id>` 两种会话路径。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 泵若干帧让异步加载与路由回落完成；不使用 pumpAndSettle，
  /// 避免页面里的加载动画阻塞。
  Future<void> pumpFrames(
    WidgetTester tester, {
    int frames = 12,
    int ms = 60,
  }) async {
    for (int index = 0; index < frames; index += 1) {
      await tester.pump(Duration(milliseconds: ms));
    }
  }

  /// 交替推进真实事件循环与帧调度。
  ///
  /// 删除会话会走 Pi 会话清理等真实异步 IO，它们只在 [WidgetTester.runAsync]
  /// 期间推进；异步续体则要靠随后的 pump 在测试区内刷新界面。
  Future<void> letRealAsyncRun(
    WidgetTester tester, {
    int rounds = 10,
    int ms = 40,
  }) async {
    for (int index = 0; index < rounds; index += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(Duration(milliseconds: ms)),
      );
      await tester.pump(Duration(milliseconds: ms));
    }
  }

  /// 启动真实应用外壳，并按需预置该空间里的会话。
  Future<
    ({ProviderContainer container, AssistantService service, String spaceId})
  >
  pumpApp(
    WidgetTester tester, {
    List<({String id, String title})> conversations =
        const <({String id, String title})>[],
  }) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_conversation_tab_close_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
      ),
    ))!;
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    // 删除前会清理 Pi 会话上下文；注入网关工厂让清理直接返回，
    // 测试只验证数据库删除与标签关闭，不启动真实 worker 进程。
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();
    addTearDown(service.dispose);
    final SpaceRegistryDocument document = (await tester.runAsync(
      dependencies.registry.load,
    ))!;
    final String spaceId = document.spaces.first.id;
    for (final ({String id, String title}) item in conversations) {
      await tester.runAsync(
        () => service.createConversation(
          spaceId,
          id: item.id,
          nowMs: 1,
          title: item.title,
        ),
      );
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const NotemarkApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(DesktopShell)),
    );
    await pumpFrames(tester);
    return (container: container, service: service, spaceId: spaceId);
  }

  /// 点击左侧列表里的会话，打开它的工作台标签（生产链路的入口）。
  Future<void> openConversationFromPane(
    WidgetTester tester,
    String title,
  ) async {
    final Finder row = find.descendant(
      of: find.byType(AssistantNavigationPane),
      matching: find.text(title),
    );
    expect(row, findsOneWidget, reason: '左侧会话列表应显示该会话');
    await tester.tap(row);
    await pumpFrames(tester);
    await letRealAsyncRun(tester, rounds: 6);
  }

  /// 通过左侧列表的行内菜单删除会话，并走完确认对话框。
  Future<void> deleteConversationFromPane(
    WidgetTester tester,
    String title,
  ) async {
    final Finder pane = find.byType(AssistantNavigationPane);
    final Finder row = find.descendant(of: pane, matching: find.text(title));
    expect(row, findsOneWidget, reason: '左侧会话列表应显示待删除的会话');
    await tester.ensureVisible(row);
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(row)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final Finder menu = find.descendant(
      of: pane,
      matching: find.byTooltip('会话操作'),
    );
    expect(menu, findsOneWidget, reason: '鼠标悬停后应出现会话操作菜单');
    await tester.tap(menu);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    await tester.tap(find.text('删除').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('删除会话？'), findsOneWidget, reason: '删除会话需要确认');
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await pumpFrames(tester, frames: 18);
    // 删除要落库并清理 Pi 会话，属于真实异步：只推帧拿不到完成后的状态。
    await letRealAsyncRun(tester, rounds: 8);
  }

  List<WorkbenchTab> allTabs(WorkbenchSession session) => <WorkbenchTab>[
    for (final WorkbenchColumn column in session.columns) ...column.tabs,
  ];

  testWidgets('删除活动会话时关闭它的标签并把路由落到相邻标签', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-active', title: '待删会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    final String conversationRoute = AppRoutes.assistantConversation(
      'conv-active',
    );

    await openConversationFromPane(tester, '待删会话');
    expect(
      container.read(workbenchTabsProvider).tabCount,
      2,
      reason: '打开会话后应新增一个标签',
    );
    expect(
      container.read(workbenchTabsProvider).activeColumn?.activeTab?.path,
      conversationRoute,
    );

    await deleteConversationFromPane(tester, '待删会话');

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final List<WorkbenchTab> remaining = allTabs(session);
    expect(session.tabCount, 1, reason: '会话标签应随会话一起关闭');
    expect(
      remaining.map((WorkbenchTab tab) => tab.path),
      isNot(contains(conversationRoute)),
    );
    expect(
      remaining.any(
        (WorkbenchTab tab) =>
            tab.path.startsWith('${AppRoutes.conversations}/'),
      ),
      isFalse,
      reason: '不应留下指向已删会话的标签',
    );
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '活动标签回落到相邻标签',
    );
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(
      router.state.uri.path,
      AppRoutes.dashboard,
      reason: '路由跟随新的活动标签，不停在已删除会话上',
    );
    expect(find.byType(DashboardPage), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(AssistantNavigationPane),
        matching: find.text('待删会话'),
      ),
      findsNothing,
      reason: '列表应移除被删除的会话',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除后台会话标签时同样关闭，活动标签保持不变', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-background', title: '后台会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    final String conversationRoute = AppRoutes.assistantConversation(
      'conv-background',
    );

    await openConversationFromPane(tester, '后台会话');
    expect(container.read(workbenchTabsProvider).tabCount, 2);

    // 再打开待办标签，把会话标签挤到后台。
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs.openPath(AppRoutes.todos);
    router.go(AppRoutes.todos);
    await pumpFrames(tester);

    final WorkbenchSession before = container.read(workbenchTabsProvider);
    expect(before.tabCount, 3);
    final String activeTabId = before.activeColumn!.activeTabId;
    final WorkbenchTab conversationTab = allTabs(
      before,
    ).firstWhere((WorkbenchTab tab) => tab.path == conversationRoute);
    expect(conversationTab.id, isNot(activeTabId), reason: '会话标签此时处于后台');

    await deleteConversationFromPane(tester, '后台会话');

    final WorkbenchSession after = container.read(workbenchTabsProvider);
    expect(after.tabCount, 2, reason: '后台的会话标签也要关闭');
    expect(after.findTab(conversationTab.id), isNull);
    expect(
      allTabs(after).map((WorkbenchTab tab) => tab.path),
      isNot(contains(conversationRoute)),
    );
    expect(
      after.activeColumn?.activeTabId,
      activeTabId,
      reason: '关闭后台标签不改变活动标签',
    );
    expect(router.state.uri.path, AppRoutes.todos, reason: '活动标签的路由保持不变');
    expect(
      find.descendant(
        of: find.byType(AssistantNavigationPane),
        matching: find.text('后台会话'),
      ),
      findsNothing,
      reason: '列表应移除被删除的会话',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话页内会话索引删除会话时关闭它的标签', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_conversation_index_close_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final SpaceDescriptor space = SpaceDescriptor(
      id: 'conversation-index-space',
      name: '测试空间',
      rootPath: paths.spaceRoot('conversation-index-space'),
      createdMs: 1,
      lastOpenedMs: 1,
    );
    final AppDependencies dependencies = AppDependencies(
      environment: AppEnvironment(
        dataRoot: root.path,
        appVersion: 'test',
        platformLabel: 'test',
      ),
      paths: paths,
      registry: _Registry(),
      settings: _Settings(),
      sessions: _Sessions(),
      clock: const _Clock(),
      ids: _Ids(),
    );
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
    );
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();
    addTearDown(service.dispose);
    final AssistantConversation conversation = await service.createConversation(
      space.id,
      id: 'index-conv',
      nowMs: 1,
      title: '索引里的会话',
    );
    final String conversationRoute = AppRoutes.assistantConversation(
      conversation.id,
    );
    final WorkbenchSession initialSession = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'column-1',
          tabs: <WorkbenchTab>[
            WorkbenchTab(
              id: 'tab-dashboard',
              path: AppRoutes.dashboard,
              title: '工作台',
            ),
            WorkbenchTab(
              id: 'tab-conversation',
              path: conversationRoute,
              title: '索引里的会话',
            ),
          ],
          activeTabId: 'tab-conversation',
        ),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'column-1',
    );
    final SpaceRegistryDocument document = SpaceRegistryDocument(
      spaces: <SpaceDescriptor>[space],
      activeId: space.id,
      revision: 1,
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(dependencies),
        assistantServiceProvider.overrideWithValue(service),
        spaceManagerProvider.overrideWith(
          () => _SpaceManager(SpaceState.fromDocument(document)),
        ),
        workbenchInitialSessionProvider.overrideWithValue(initialSession),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    // 页面启动包含设置与消息的异步读取，先让真实异步跑完再泵帧。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
    await pumpFrames(tester, frames: 16);

    // 当前会话行选中时才显示删除按钮。
    expect(find.byTooltip('删除会话'), findsOneWidget, reason: '当前会话行应显示删除按钮');
    await tester.tap(find.byTooltip('删除会话'));
    await pumpFrames(tester, frames: 18);
    // 删除要落库、清理 Pi 会话并回收数据库空闲页：真实异步需要多轮推进，
    // 只等一个固定短延时会在较慢的机器上拿到「标签还没关」的中间态。
    await letRealAsyncRun(tester, rounds: 20, ms: 40);
    await pumpFrames(tester, frames: 4);

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.tabCount, 1, reason: '删除会话后应关闭它的标签');
    expect(session.findTab('tab-conversation'), isNull);
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '活动标签回落到相邻标签',
    );
    expect(
      await service.listConversations(space.id, limit: -1),
      isEmpty,
      reason: '会话已从存储删除',
    );
    expect(tester.takeException(), isNull);
  });

  test('关闭两种会话路径的标签，其他标签保留', () {
    final ProviderContainer container = ProviderContainer();
    addTearDown(container.dispose);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.assistantConversation('conv-x'))
      ..openPath('${AppRoutes.aiRemote}/conv-x')
      ..openPath(AppRoutes.assistantConversation('conv-y'));
    expect(container.read(workbenchTabsProvider).tabCount, 4);

    expect(tabs.closeConversationTabs('conv-x'), 2);

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final List<String> paths = allTabs(
      session,
    ).map((WorkbenchTab tab) => tab.path).toList();
    expect(session.tabCount, 2, reason: '工作台与另一个会话的标签保留');
    expect(paths, contains(AppRoutes.dashboard));
    expect(paths, contains(AppRoutes.assistantConversation('conv-y')));
    expect(paths, isNot(contains(AppRoutes.assistantConversation('conv-x'))));
    expect(paths, isNot(contains('${AppRoutes.aiRemote}/conv-x')));
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.assistantConversation('conv-y'),
      reason: '关闭后的活动标签保持为未受影响的标签',
    );
    expect(tabs.closeConversationTabs('conv-x'), 0, reason: '已无该会话标签');
  });

  test('关闭内容标签时只关掉指向该内容的标签', () {
    final ProviderContainer container = ProviderContainer();
    addTearDown(container.dispose);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.document('doc-x'))
      ..openPath(AppRoutes.document('doc-y'));
    expect(container.read(workbenchTabsProvider).tabCount, 3);

    expect(tabs.closeContentTabs('doc-x'), 1);

    final List<String> paths = allTabs(
      container.read(workbenchTabsProvider),
    ).map((WorkbenchTab tab) => tab.path).toList();
    expect(paths, contains(AppRoutes.document('doc-y')), reason: '其它内容标签保留');
    expect(paths, isNot(contains(AppRoutes.document('doc-x'))));
    // 列表页与具体内容是不同的路径形态，删除内容不应波及列表页标签。
    expect(tabs.closeContentTabs('doc-y'), 1);
    expect(
      allTabs(
        container.read(workbenchTabsProvider),
      ).map((WorkbenchTab tab) => tab.path),
      isNot(contains(AppRoutes.documents)),
    );
    expect(tabs.closeContentTabs('doc-x'), 0, reason: '已无该内容标签');
    expect(tabs.closeContentTabs(''), 0, reason: '空 id 不做任何事');
  });

  /// 左侧列表行是否呈选中态；选中态由当前活动标签推导。
  ///
  /// 选中行同时带品牌色底与描边，未选中行两者都没有：只看底色是否为 null 会
  /// 把描边也算进选中，因此按「底色或描边任一可见」判定。
  bool conversationRowHighlighted(WidgetTester tester, String conversationId) {
    expect(find.byType(AssistantNavigationPane), findsOneWidget);
    final Finder row = find.byKey(
      ValueKey<String>('conversation-row-$conversationId'),
    );
    expect(row, findsOneWidget, reason: '左侧会话列表应显示该会话行');
    final Container container = tester.widget<Container>(row);
    final BoxDecoration? decoration = container.decoration as BoxDecoration?;
    if (decoration == null) return false;
    final bool hasFill =
        decoration.color != null && decoration.color != Colors.transparent;
    final BoxBorder? border = decoration.border;
    final bool hasBorder =
        border is Border && border.top.color != Colors.transparent;
    return hasFill || hasBorder;
  }

  testWidgets('关闭当前会话标签后左侧列表不再高亮已关闭会话', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-close-a', title: '待关会话'),
        (id: 'conv-close-b', title: '其它会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    await openConversationFromPane(tester, '待关会话');
    expect(
      conversationRowHighlighted(tester, 'conv-close-a'),
      isTrue,
      reason: '打开会话后列表应高亮该会话',
    );
    expect(conversationRowHighlighted(tester, 'conv-close-b'), isFalse);

    // Ctrl+W 关闭当前会话标签（生产快捷键路径）。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpFrames(tester, frames: 14);

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '没有其它会话标签时活动标签回落到工作台',
    );
    expect(
      conversationRowHighlighted(tester, 'conv-close-a'),
      isFalse,
      reason: '已关闭的会话不能继续高亮',
    );
    expect(conversationRowHighlighted(tester, 'conv-close-b'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭当前会话标签后选中态跟随新的活动会话标签', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-cycle-a', title: '甲会话'),
        (id: 'conv-cycle-b', title: '乙会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    await openConversationFromPane(tester, '甲会话');
    await openConversationFromPane(tester, '乙会话');
    expect(conversationRowHighlighted(tester, 'conv-cycle-b'), isTrue);
    expect(conversationRowHighlighted(tester, 'conv-cycle-a'), isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await pumpFrames(tester, frames: 14);

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.assistantConversation('conv-cycle-a'),
      reason: '关闭后活动标签回落到上一个会话标签',
    );
    expect(
      conversationRowHighlighted(tester, 'conv-cycle-a'),
      isTrue,
      reason: '选中态应等于新的活动会话标签',
    );
    expect(
      conversationRowHighlighted(tester, 'conv-cycle-b'),
      isFalse,
      reason: '已关闭会话不再高亮',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动标签切到非会话页后左侧列表无选中', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-nav-a', title: '导航会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    await openConversationFromPane(tester, '导航会话');
    expect(conversationRowHighlighted(tester, 'conv-nav-a'), isTrue);

    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    container
        .read(workbenchTabsProvider.notifier)
        .openPath(AppRoutes.dashboard);
    router.go(AppRoutes.dashboard);
    await pumpFrames(tester, frames: 10);

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(
      session.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '活动标签已切到工作台',
    );
    expect(
      conversationRowHighlighted(tester, 'conv-nav-a'),
      isFalse,
      reason: '活动标签不是会话页时列表不能有任何选中项',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭其它标签后左侧列表跟随保留下来的活动标签', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-other-a', title: '甲会话'),
        (id: 'conv-other-b', title: '乙会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    await openConversationFromPane(tester, '甲会话');
    await openConversationFromPane(tester, '乙会话');
    expect(conversationRowHighlighted(tester, 'conv-other-b'), isTrue);

    // 对工作台标签执行「关闭其它标签」：会话标签全部关掉，活动标签留在工作台。
    final WorkbenchSession before = container.read(workbenchTabsProvider);
    final WorkbenchTab dashboardTab = allTabs(
      before,
    ).firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.dashboard);
    container
        .read(workbenchTabsProvider.notifier)
        .closeOtherTabs(dashboardTab.id);
    await pumpFrames(tester, frames: 14);

    final WorkbenchSession after = container.read(workbenchTabsProvider);
    expect(
      after.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '关闭其它标签后活动标签是保留下来的工作台',
    );
    expect(
      allTabs(after).any(
        (WorkbenchTab tab) =>
            tab.path.startsWith('${AppRoutes.conversations}/'),
      ),
      isFalse,
      reason: '会话标签已全部关闭',
    );
    expect(conversationRowHighlighted(tester, 'conv-other-a'), isFalse);
    expect(conversationRowHighlighted(tester, 'conv-other-b'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭分栏后左侧列表跟随新的活动标签', (WidgetTester tester) async {
    final fixture = await pumpApp(
      tester,
      conversations: <({String id, String title})>[
        (id: 'conv-column-a', title: '分栏会话'),
      ],
    );
    final ProviderContainer container = fixture.container;
    await openConversationFromPane(tester, '分栏会话');
    expect(conversationRowHighlighted(tester, 'conv-column-a'), isTrue);

    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    final String sourceColumnId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .id;
    expect(tabs.splitColumnToNewColumn(sourceColumnId), isTrue);
    await pumpFrames(tester, frames: 8);

    // 在空分栏里打开工作台，再把该分栏关掉：合并后的活动标签是工作台。
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    tabs.openPath(AppRoutes.dashboard);
    router.go(AppRoutes.dashboard);
    await pumpFrames(tester, frames: 8);
    final WorkbenchSession split = container.read(workbenchTabsProvider);
    expect(split.columns, hasLength(2));
    final String closingColumnId = split.activeColumn!.id;
    tabs.closeColumn(closingColumnId);
    await pumpFrames(tester, frames: 10);

    final WorkbenchSession merged = container.read(workbenchTabsProvider);
    expect(merged.columns, hasLength(1));
    expect(
      merged.activeColumn?.activeTab?.path,
      AppRoutes.dashboard,
      reason: '关闭分栏后活动标签是合并后保留的工作台标签',
    );
    expect(
      conversationRowHighlighted(tester, 'conv-column-a'),
      isFalse,
      reason: '活动标签不是会话页时列表不能保留旧选中项',
    );
    expect(tester.takeException(), isNull);
  });
}

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _Registry extends Fake implements SpaceRegistry {}

class _Settings extends Fake implements AppSettingsRepository {}

class _Sessions extends Fake implements SpaceSessionFactory {}

class _Clock implements ClockPort {
  const _Clock();

  @override
  DateTime now() => DateTime.fromMillisecondsSinceEpoch(1);

  @override
  int nowMs() => 1;
}

class _Ids implements IdGeneratorPort {
  _Ids();

  int _next = 0;

  @override
  String newId() => 'close-${_next++}';
}

/// 测试用空网关：删除流程只走「已注入网关工厂」这一分支，不发起模型请求。
class _NoopChatGateway extends Fake implements AssistantChatGateway {}

class _SpaceManager extends SpaceManager {
  _SpaceManager(this._state);

  final SpaceState _state;

  @override
  Future<SpaceState> build() async => _state;
}
