import 'dart:async';
import 'dart:io';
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
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_navigation_pane.dart';
import 'package:notemark_desktop/features/assistant/assistant_run_activity.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel fileSelector = MethodChannel(
    'plugins.flutter.io/file_selector',
  );

  Future<
    ({
      Directory root,
      AppDependencies deps,
      AssistantService service,
      SpaceDescriptor space,
      ProviderContainer container,
    })
  >
  setup({
    required WidgetTester tester,
    List<({String title, String workspace})> conversations =
        const <({String title, String workspace})>[],
  }) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_nav_pane_',
    );
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final SpaceDescriptor space = SpaceDescriptor(
      id: 'nav-pane-space',
      name: '测试空间',
      rootPath: paths.spaceRoot('nav-pane-space'),
      createdMs: 1,
      lastOpenedMs: 1,
    );
    final AppDependencies deps = AppDependencies(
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
    // 删除路径会尝试重置 Pi 会话：测试里给空网关，不拉起 worker。
    service.gatewayFactory = (AiProviderConfig _) => _NoopChatGateway();
    for (final ({String title, String workspace}) item in conversations) {
      await service.createConversation(
        space.id,
        id: 'c-${item.title}',
        nowMs: 1,
        title: item.title,
        workspaceDirectory: item.workspace,
      );
    }
    final SpaceRegistryDocument document = SpaceRegistryDocument(
      spaces: <SpaceDescriptor>[space],
      activeId: space.id,
      revision: 1,
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(deps),
        assistantServiceProvider.overrideWithValue(service),
        spaceManagerProvider.overrideWith(
          () => _SpaceManager(SpaceState.fromDocument(document)),
        ),
      ],
    );
    addTearDown(() {
      container.dispose();
      service.dispose();
      try {
        root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用。
      }
    });
    return (
      root: root,
      deps: deps,
      service: service,
      space: space,
      container: container,
    );
  }

  Future<void> pumpPane(
    WidgetTester tester,
    ProviderContainer container, {
    List<String> opened = const <String>[],
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          // 应用根在 app.dart 里挂同一个指针会话域：按下即屏蔽划过的悬停反馈。
          // 面板测试也带上它，否则测不到按住期间的真实悬停行为。
          home: NotemarkDragScope(
            child: Scaffold(
              body: SizedBox(
                width: 260,
                height: 600,
                child: AssistantNavigationPane(
                  onOpenConversation: (String id) => opened.add(id),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> refreshConversations(
    WidgetTester tester,
    ProviderContainer container,
  ) async {
    container.invalidate(assistantNavigationConversationsProvider);
    await tester.pumpAndSettle();
  }

  testWidgets('顶部工具栏移除新对话按钮，各分组标题显示新建按钮并显式传目录', (WidgetTester tester) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '甲会话', workspace: r'C:\work\alpha'),
        (title: '无目录会话', workspace: ''),
      ],
    );
    await pumpPane(tester, fixture.container);

    expect(find.byTooltip('新对话'), findsNothing, reason: '顶部的全局新对话按钮已移除');
    expect(find.byTooltip('添加工作目录'), findsOneWidget);
    expect(
      find.byTooltip('在此目录新建对话'),
      findsNWidgets(2),
      reason: '每个工作目录分组（含未指定目录）各有一个新建按钮',
    );

    await tester.tap(find.byTooltip('在此目录新建对话').first);
    await tester.pumpAndSettle();

    final List<AssistantConversation> all = await fixture.service
        .listConversations(fixture.space.id, limit: -1);
    final AssistantConversation created = all.firstWhere(
      (AssistantConversation c) => c.title == '新会话',
    );
    expect(
      created.workspaceDirectory,
      r'C:\work\alpha',
      reason: '分组按钮必须把该分组目录显式传给 createConversation',
    );
  });

  testWidgets('添加工作目录后立即出现空分组，在其中新建后空分组由会话分组接管', (WidgetTester tester) async {
    final fixture = await setup(tester: tester);
    await pumpPane(tester, fixture.container);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      fileSelector,
      (MethodCall call) async {
        expect(call.method, 'getDirectoryPath');
        return r'D:\new-workspace';
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        fileSelector,
        null,
      ),
    );

    await tester.tap(find.byTooltip('添加工作目录'));
    await tester.pumpAndSettle();

    expect(
      find.text('new-workspace'),
      findsOneWidget,
      reason: '选中的目录应立刻作为空分组出现在列表',
    );
    expect(find.byTooltip('在此目录新建对话'), findsNWidgets(1));
    expect(
      (await fixture.service.listConversations(fixture.space.id, limit: -1)),
      isEmpty,
      reason: '仅添加目录不应创建垃圾会话',
    );
    final List<ProjectDescriptor> projects = await fixture.service.listProjects(
      fixture.space.id,
    );
    expect(
      projects.map((ProjectDescriptor project) => project.name),
      contains('new-workspace'),
      reason: '添加目录即登记项目，记忆图谱的项目下拉与左侧分组看到同一目录',
    );
    expect(
      projects.map((ProjectDescriptor project) => project.rootPath),
      contains(r'D:\new-workspace'),
    );

    await tester.tap(find.byTooltip('在此目录新建对话'));
    await tester.pumpAndSettle();
    await refreshConversations(tester, fixture.container);

    final List<AssistantConversation> all = await fixture.service
        .listConversations(fixture.space.id, limit: -1);
    expect(all, hasLength(1));
    expect(all.first.workspaceDirectory, r'D:\new-workspace');
    expect(
      all.first.projectId,
      fixture.service.workspaceProjectId(r'D:\new-workspace'),
      reason: '首个会话沿用添加目录时登记的项目',
    );
    expect(find.text('new-workspace'), findsOneWidget);
    expect(find.text('新会话'), findsOneWidget);
    expect(
      await fixture.service.listProjects(fixture.space.id),
      hasLength(1),
      reason: '添加目录与首个会话登记的是同一个项目，不产生重复项目',
    );
  });

  testWidgets('添加工作目录后本空间收到项目清单通知，页面据此重读清单即可看到新项目', (
    WidgetTester tester,
  ) async {
    final fixture = await setup(tester: tester);
    await pumpPane(tester, fixture.container);

    // 记忆图谱页在 initState 订阅 memoryChanges，按空间 id 过滤后重载并重读
    // listProjects；该页不在本任务可写范围，这里断言页面刷新所需的两件事：
    // 通知载荷是本空间 id，且收到通知后重读的项目清单已含新目录。
    final List<String> notified = <String>[];
    final StreamSubscription<String> subscription = fixture
        .service
        .memoryChanges
        .listen(notified.add);
    addTearDown(subscription.cancel);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      fileSelector,
      (MethodCall call) async => r'E:\sync-workspace',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        fileSelector,
        null,
      ),
    );

    await tester.tap(find.byTooltip('添加工作目录'));
    await tester.pumpAndSettle();

    expect(
      notified,
      contains(fixture.space.id),
      reason: '项目登记必须沿 memoryChanges 通知到本空间',
    );
    expect(
      (await fixture.service.listProjects(
        fixture.space.id,
      )).map((ProjectDescriptor project) => project.name),
      contains('sync-workspace'),
      reason: '页面收到通知后重读清单就能拿到新项目',
    );
    expect(
      find.text('sync-workspace'),
      findsOneWidget,
      reason: '面板自身的空分组与项目登记同时生效',
    );
  });

  testWidgets('登记项目失败时仍保留空分组，并把原因写在面板内', (WidgetTester tester) async {
    final fixture = await setup(tester: tester);
    final _FailingProjectService failing = _FailingProjectService(
      paths: fixture.service.paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(failing.dispose);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(fixture.deps),
        assistantServiceProvider.overrideWithValue(failing),
        spaceManagerProvider.overrideWith(
          () => _SpaceManager(
            SpaceState(
              registry: SpaceRegistryDocument(
                spaces: <SpaceDescriptor>[fixture.space],
                activeId: fixture.space.id,
                revision: 1,
              ),
              active: fixture.space,
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await pumpPane(tester, container);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      fileSelector,
      (MethodCall call) async => r'F:\broken-workspace',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        fileSelector,
        null,
      ),
    );

    await tester.tap(find.byTooltip('添加工作目录'));
    await tester.pumpAndSettle();

    expect(
      find.text('broken-workspace'),
      findsOneWidget,
      reason: '登记失败只降级，目录仍作为空分组出现',
    );
    expect(
      find.textContaining('登记工作目录项目失败'),
      findsOneWidget,
      reason: '失败原因写在面板内，便于排查',
    );
    expect(find.byType(AlertDialog), findsNothing, reason: '失败不弹错误框');
    expect(
      await failing.listProjects(fixture.space.id),
      isEmpty,
      reason: '登记失败不影响服务本身',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('hover 会话后可打开操作菜单并触发删除确认，invalidate 后列表刷新', (
    WidgetTester tester,
  ) async {
    final fixture = await setup(tester: tester);
    final _DeletingAssistantService deleting = _DeletingAssistantService(
      paths: fixture.service.paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(deleting.dispose);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(fixture.deps),
        assistantServiceProvider.overrideWithValue(deleting),
        spaceManagerProvider.overrideWith(
          () => _SpaceManager(
            SpaceState(
              registry: SpaceRegistryDocument(
                spaces: <SpaceDescriptor>[fixture.space],
                activeId: fixture.space.id,
                revision: 1,
              ),
              active: fixture.space,
            ),
          ),
        ),
        assistantNavigationConversationsProvider.overrideWith(
          (Ref ref) async => <AssistantConversation>[
            AssistantConversation(
              id: 'to-delete',
              title: '待删除会话',
              createdMs: 1,
              updatedMs: 1,
            ),
          ],
        ),
      ],
    );
    addTearDown(container.dispose);

    await pumpPane(tester, container);

    final Finder row = find.text('待删除会话');
    await tester.ensureVisible(row);
    final Offset center = tester.getCenter(row);
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.pumpAndSettle();

    expect(
      find.byTooltip('会话操作'),
      findsOneWidget,
      reason: 'hover 后应渲染会话操作菜单按钮',
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('会话操作'));
    await tester.pumpAndSettle();
    expect(find.text('在记忆图谱查看'), findsNothing, reason: '记忆图谱入口属于分组，不在会话操作菜单里');
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('删除会话？'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();

    expect(
      deleting.deletedId,
      'to-delete',
      reason: '菜单 onSelected 必须把 delete 调用到 service',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('按住操作按钮的整段时长内按钮常驻，抬手后菜单正常弹出', (WidgetTester tester) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '按住会话', workspace: ''),
      ],
    );
    await pumpPane(tester, fixture.container);

    final Finder row = find.text('按住会话');
    await tester.ensureVisible(row);
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(row)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('会话操作'), findsOneWidget, reason: '悬停后按钮出现');

    final Offset button = tester.getCenter(find.byTooltip('会话操作'));
    await tester.sendEventToBinding(pointer.down(button));
    // 真实点击会在按下与抬起之间停留一段时间；这段时长内按钮被卸载则点击丢失。
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.byTooltip('会话操作'),
      findsOneWidget,
      reason: '按住期间按钮不能被卸载，否则抬手时 tap 丢失',
    );

    await tester.sendEventToBinding(pointer.up());
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget, reason: '抬手后菜单弹出');
    expect(find.text('删除'), findsOneWidget, reason: '删除入口在菜单里可达');
    expect(tester.takeException(), isNull);
  });

  testWidgets('添加的空分组可以移除，移除后不留下项目登记', (WidgetTester tester) async {
    final fixture = await setup(tester: tester);
    await pumpPane(tester, fixture.container);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      fileSelector,
      (MethodCall call) async => r'D:\new-workspace',
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        fileSelector,
        null,
      ),
    );

    await tester.tap(find.byTooltip('添加工作目录'));
    await tester.pumpAndSettle();
    expect(find.text('new-workspace'), findsOneWidget);

    expect(find.byTooltip('分组操作'), findsOneWidget, reason: '可移除的分组要有操作入口');
    await tester.tap(find.byTooltip('分组操作'));
    await tester.pumpAndSettle();
    expect(find.text('在记忆图谱查看'), findsOneWidget, reason: '分组操作里提供记忆图谱入口');
    expect(
      tester.getTopLeft(find.text('在记忆图谱查看')).dy,
      lessThan(tester.getTopLeft(find.text('移除分组')).dy),
      reason: '分组菜单顺序：在记忆图谱查看 / 移除分组',
    );
    await tester.tap(find.text('移除分组'));
    await tester.pumpAndSettle();

    expect(find.text('移除分组？'), findsOneWidget);
    expect(
      find.textContaining('不删除磁盘文件'),
      findsOneWidget,
      reason: '确认文案必须说明只移除分组',
    );
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    await refreshConversations(tester, fixture.container);

    expect(find.text('new-workspace'), findsNothing, reason: '空分组应消失');
    expect(find.text('还没有会话'), findsOneWidget, reason: '列表应回到空态而不是停在加载中');
    expect(find.byTooltip('分组操作'), findsNothing);
    expect(
      await fixture.service.listProjects(fixture.space.id),
      isEmpty,
      reason: '仅添加的目录没有项目登记，移除后清单里也不应有该项目',
    );
    expect(
      await fixture.service.listConversations(fixture.space.id, limit: -1),
      isEmpty,
      reason: '移除分组不应创建或删除任何会话',
    );
  });

  testWidgets('移除有会话的分组：确认阐明组内会话会删除，并把移除意图交给服务', (WidgetTester tester) async {
    final fixture = await setup(tester: tester);
    final _DeletingAssistantService deleting = _DeletingAssistantService(
      paths: fixture.service.paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(deleting.dispose);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        appDependenciesProvider.overrideWithValue(fixture.deps),
        assistantServiceProvider.overrideWithValue(deleting),
        spaceManagerProvider.overrideWith(
          () => _SpaceManager(
            SpaceState(
              registry: SpaceRegistryDocument(
                spaces: <SpaceDescriptor>[fixture.space],
                activeId: fixture.space.id,
                revision: 1,
              ),
              active: fixture.space,
            ),
          ),
        ),
        assistantNavigationConversationsProvider.overrideWith(
          (Ref ref) async => <AssistantConversation>[
            AssistantConversation(
              id: 'c-alpha',
              title: '甲会话',
              createdMs: 1,
              updatedMs: 1,
              workspaceDirectory: r'C:\work\alpha',
            ),
          ],
        ),
        assistantNavigationWorkspaceProjectsProvider.overrideWith(
          (Ref ref) async => <ProjectDescriptor>[
            ProjectDescriptor(
              id: 'ws-alpha',
              name: 'alpha',
              spaceId: fixture.space.id,
              rootPath: r'C:\work\alpha',
              createdMs: 1,
            ),
          ],
        ),
      ],
    );
    addTearDown(container.dispose);
    await pumpPane(tester, container);

    expect(find.text('alpha'), findsOneWidget);
    await tester.tap(find.byTooltip('分组操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除分组'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('1 个会话会连同消息一起删除'),
      findsOneWidget,
      reason: '确认文案要说明组内会话会被删除',
    );
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(find.text('移除分组？'), findsNothing, reason: '确认后对话框关闭');
    expect(
      deleting.removedWorkspace,
      r'C:\work\alpha',
      reason: '移除分组把目录交给服务，组内会话由服务一并删除',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除最后一条会话后分组保留、计数归零且分组顺序不变', (WidgetTester tester) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '甲会话', workspace: r'C:\work\alpha'),
        (title: '乙会话', workspace: r'C:\work\beta'),
        (title: '无目录会话', workspace: ''),
      ],
    );
    await pumpPane(tester, fixture.container);

    Future<void> refreshGroups() async {
      fixture.container.invalidate(assistantNavigationConversationsProvider);
      fixture.container.invalidate(
        assistantNavigationWorkspaceProjectsProvider,
      );
      await tester.pumpAndSettle();
    }

    // 删除走真实服务：会话与消息一起清掉，分组由目录登记决定。
    Future<void> deleteConversation(String id) async {
      await tester.runAsync(() => fixture.service.delete(fixture.space.id, id));
      await refreshGroups();
    }

    final double alphaTop = tester.getTopLeft(find.text('alpha')).dy;
    expect(
      tester.getTopLeft(find.text('beta')).dy,
      greaterThan(alphaTop),
      reason: '分组按目录登记先后排列',
    );
    await deleteConversation('c-甲会话');

    expect(find.text('甲会话'), findsNothing);
    expect(
      find.text('alpha'),
      findsOneWidget,
      reason: '组内会话删光后分组仍然在，不随最后一条会话消失',
    );
    expect(
      tester.getTopLeft(find.text('alpha')).dy,
      alphaTop,
      reason: '删除会话不重排分组',
    );
    expect(
      tester.getTopLeft(find.text('beta')).dy,
      greaterThan(tester.getTopLeft(find.text('alpha')).dy),
      reason: '其余分组仍在首组之后，顺序不变',
    );
    expect(
      find.descendant(
        of: find
            .ancestor(of: find.text('alpha'), matching: find.byType(InkWell))
            .first,
        matching: find.text('0'),
      ),
      findsOneWidget,
      reason: '空分组的会话计数为 0',
    );

    // 所有分组都空掉：分组仍在，列表不退回「还没有会话」。
    await deleteConversation('c-乙会话');
    await deleteConversation('c-无目录会话');
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('beta'), findsOneWidget);
    expect(find.text('未指定工作目录'), findsNothing, reason: '没有无目录会话时不留兜底分组');
    expect(find.text('还没有会话'), findsNothing, reason: '还有分组，不显示空态');

    // 逐组移除后列表才回到空态，且不残留任何会话。
    await tester.runAsync(() async {
      await fixture.service.removeWorkspaceGroup(
        fixture.space.id,
        r'C:\work\alpha',
      );
      await fixture.service.removeWorkspaceGroup(
        fixture.space.id,
        r'C:\work\beta',
      );
    });
    await refreshGroups();

    expect(find.text('还没有会话'), findsOneWidget, reason: '没有任何分组时回到空态');
    expect(
      await fixture.service.listConversations(fixture.space.id, limit: -1),
      isEmpty,
      reason: '不留任何会话信息',
    );
    expect(
      await fixture.service.listProjects(fixture.space.id),
      isEmpty,
      reason: '分组登记一并清除',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消移除分组后分组与会话归属不变', (WidgetTester tester) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '甲会话', workspace: r'C:\work\alpha'),
      ],
    );
    await pumpPane(tester, fixture.container);

    await tester.tap(find.byTooltip('分组操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除分组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('alpha'), findsOneWidget);
    final List<AssistantConversation> all = await fixture.service
        .listConversations(fixture.space.id, limit: -1);
    expect(all.single.workspaceDirectory, r'C:\work\alpha');
  });

  testWidgets('分组菜单「在记忆图谱查看」按工作目录项目打开，未指定目录按未关联项目', (
    WidgetTester tester,
  ) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '甲会话', workspace: r'C:\work\alpha'),
        (title: '无目录会话', workspace: ''),
      ],
    );
    final GoRouter router = GoRouter(
      initialLocation: '/',
      routes: <RouteBase>[
        GoRoute(
          path: '/',
          builder: (BuildContext context, GoRouterState state) => Scaffold(
            body: SizedBox(
              width: 260,
              height: 600,
              child: AssistantNavigationPane(onOpenConversation: (_) {}),
            ),
          ),
        ),
        GoRoute(
          path: AppRoutes.assistantMemoryGraph,
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: Text('记忆图谱')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();

    // 第一个分组是目录分组：用该目录登记后的项目打开图谱。
    await tester.tap(find.byTooltip('分组操作').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('在记忆图谱查看'));
    await tester.pumpAndSettle();
    expect(find.text('记忆图谱'), findsOneWidget);
    expect(
      router.routeInformationProvider.value.uri.queryParameters['projectId'],
      fixture.service.workspaceProjectId(r'C:\work\alpha'),
      reason: '分组入口用该工作目录对应的项目打开记忆图谱',
    );

    // 回到列表，第二个分组是「未指定工作目录」：按未关联项目打开。
    router.go('/');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('分组操作').last);
    await tester.pumpAndSettle();
    expect(find.text('移除分组'), findsNothing, reason: '「未指定工作目录」分组不能移除，只提供图谱入口');
    await tester.tap(find.text('在记忆图谱查看'));
    await tester.pumpAndSettle();
    expect(
      router.routeInformationProvider.value.uri.queryParameters['projectId'],
      ProjectDescriptor.defaultId,
      reason: '「未指定工作目录」分组按未关联项目打开',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('运行中的会话在列表里有持续动效，结束后消失', (WidgetTester tester) async {
    final fixture = await setup(
      tester: tester,
      conversations: <({String title, String workspace})>[
        (title: '运行中会话', workspace: r'C:\work\alpha'),
        (title: '空闲会话', workspace: r'C:\work\alpha'),
      ],
    );
    await pumpPane(tester, fixture.container);
    const ValueKey<String> runningKey = ValueKey<String>(
      'conversation-running-c-运行中会话',
    );
    const ValueKey<String> idleKey = ValueKey<String>(
      'conversation-running-c-空闲会话',
    );
    expect(find.byKey(runningKey), findsNothing);

    fixture.container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-运行中会话', true);
    await tester.pump();
    expect(find.byKey(runningKey), findsOneWidget);
    expect(find.byKey(idleKey), findsNothing, reason: '只有运行中的会话显示动效');

    double opacityOf(Finder dot) => tester
        .widget<FadeTransition>(
          find.ancestor(of: dot, matching: find.byType(FadeTransition)).first,
        )
        .opacity
        .value;
    final double before = opacityOf(find.byKey(runningKey));
    await tester.pump(const Duration(milliseconds: 260));
    expect(
      opacityOf(find.byKey(runningKey)),
      isNot(before),
      reason: '呼吸动效持续推进，而不是静态圆点',
    );

    fixture.container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-运行中会话', false);
    await tester.pump();
    expect(find.byKey(runningKey), findsNothing);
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

/// 网关空实现：删除流程只用它跳过 Pi worker 的上下文重置。
class _NoopChatGateway implements AssistantChatGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      const Stream<ChatChunk>.empty();

  @override
  Future<void> close() async {}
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
  String newId() => 'nav-${_next++}';
}

/// 记录 delete 调用的假服务：UI 删除链路只关心服务被调用与列表 invalidate。
class _DeletingAssistantService extends AssistantService {
  _DeletingAssistantService({
    required super.paths,
    required super.secureStorage,
  });

  String? deletedId;
  final List<String> deletedIds = <String>[];
  String? removedWorkspace;

  @override
  Future<void> delete(String spaceId, String conversationId) async {
    deletedId = conversationId;
    deletedIds.add(conversationId);
  }

  /// 移除分组即删除组内会话：UI 只把目录交给服务，数据删除由服务测覆盖。
  @override
  Future<void> removeWorkspaceGroup(
    String spaceId,
    String workspaceDirectory,
  ) async {
    removedWorkspace = workspaceDirectory;
  }

  @override
  Future<String> ensureWorkspaceProject(
    String spaceId,
    String workspaceDirectory,
  ) async {
    return workspaceProjectId(workspaceDirectory);
  }
}

/// 登记项目直接抛错的假服务：验证添加目录失败时的静默降级。
class _FailingProjectService extends AssistantService {
  _FailingProjectService({required super.paths, required super.secureStorage});

  @override
  Future<String> ensureWorkspaceProject(
    String spaceId,
    String workspaceDirectory,
  ) async {
    throw StateError('项目存储打不开');
  }
}

class _SpaceManager extends SpaceManager {
  _SpaceManager(this._state);

  final SpaceState _state;

  @override
  Future<SpaceState> build() async => _state;
}
