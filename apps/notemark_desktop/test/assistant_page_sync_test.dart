import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_aoci_graph.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_navigation_pane.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/recent_messages_page.dart';
import 'package:notemark_desktop/infrastructure/wake_lock_service.dart';
import 'package:path/path.dart' as p;

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 使用真实持久化路径，仅记录页面读次数。
class _Service extends AssistantService {
  _Service(NotemarkV2Paths paths)
    : super(
        paths: paths,
        secureStorage: _Storage(),
        wakeLock: WakeLockService(toggle: (_) async {}),
      );

  int recentReads = 0;
  int graphReads = 0;

  @override
  Future<Map<String, List<AssistantMessage>>> allConversationMessages(
    String spaceId, {
    bool includeTools = true,
  }) {
    recentReads++;
    return super.allConversationMessages(spaceId, includeTools: includeTools);
  }

  @override
  Future<AssistantMemoryGraphSnapshot> memoryGraphSnapshot(
    String spaceId, {
    String? conversationId,
    String? projectId,
  }) {
    graphReads++;
    return super.memoryGraphSnapshot(
      spaceId,
      conversationId: conversationId,
      projectId: projectId,
    );
  }
}

/// 让主对话停在工具执行阶段，验证无需等整轮结束就能同步。
class _Gateway implements AssistantAgentGateway {
  final Completer<AssistantToolExecutor> executor =
      Completer<AssistantToolExecutor>();
  final Completer<void> finished = Completer<void>();

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(done: true);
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
    this.executor.complete(executor);
    await finished.future;
    yield const AssistantRunEvent(text: '完成', done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _Service service;

  setUp(() {
    final Directory scratch = Directory(
      p.normalize(p.absolute('../../dshtmp/page-sync')),
    )..createSync(recursive: true);
    root = scratch.createTempSync('fixture-');
    paths = NotemarkV2PathsImpl(root.path);
    service = _Service(paths);
  });

  tearDown(() async {
    await service.dispose();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  const String spaceId = 'sync-space';
  const String conversationId = 'conversation';
  const String memoryText = '同步验证的用户决定';

  Future<void> settle(WidgetTester tester) async {
    for (int step = 0; step < 24; step++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 15)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> create({String directory = ''}) => service
      .createConversation(
        spaceId,
        id: conversationId,
        nowMs: 1,
        title: '同步前的会话',
        workspaceDirectory: directory,
      )
      .then((_) {});

  Future<void> writeMemory({
    String projectId = ProjectDescriptor.defaultId,
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    try {
      await SqliteAssistantMemoryStore(database).write(
        AssistantMemoryRecord(
          id: 'sync-memory',
          kind: AssistantMemoryKind.decision,
          conversationId: conversationId,
          projectId: projectId,
          module: '',
          text: memoryText,
          createdMs: 2,
        ),
      );
    } finally {
      database.close();
    }
  }

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    bool graph = false,
    ValueNotifier<bool>? visible,
    String? projectId,
  }) async {
    tester.view.physicalSize = const ui.Size(1500, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final ProviderContainer container = ProviderContainer(
      overrides: [
        activeSpaceProvider.overrideWithValue(
          const SpaceDescriptor(id: spaceId, name: '同步空间', rootPath: ''),
        ),
        assistantServiceProvider.overrideWithValue(service),
        assistantSettingsProvider.overrideWith(
          (_) => const Stream<AssistantSettingsSnapshot>.empty(),
        ),
        assistantAociGraphProvider.overrideWith(
          (Ref ref, AssistantAociScope scope) async => null,
        ),
      ],
    );
    addTearDown(container.dispose);
    final Widget page = graph
        ? AssistantMemoryGraphPage(
            projectId: projectId,
            onOpenConversation: (_) {},
          )
        : const RecentMessagesPage();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: visible == null
                ? page
                : ValueListenableBuilder<bool>(
                    valueListenable: visible,
                    builder: (_, bool show, _) => Stack(
                      fit: StackFit.expand,
                      children: [
                        NotemarkRetainedPage(visible: show, child: page),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
    await settle(tester);
    return container;
  }

  AssistantMemoryGraph3D graph(WidgetTester tester) =>
      tester.widget(find.byType(AssistantMemoryGraph3D));

  void selectMemory(WidgetTester tester) {
    final AssistantMemoryGraph3D canvas = graph(tester);
    canvas.onSelect!(
      canvas.graph!.nodes.firstWhere((node) => node.kind == 'decision'),
    );
  }

  testWidgets('最近消息即时同步发送、回复、改名与删除，隐藏后仍更新且保留搜索', (tester) async {
    await tester.runAsync(create);
    final ValueNotifier<bool> visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final ProviderContainer container = await mount(tester, visible: visible);
    final subscription = container.listen(
      assistantNavigationConversationsProvider,
      (_, _) {},
    );
    addTearDown(subscription.close);
    await settle(tester);
    expect(find.text('全部消息 0'), findsOneWidget);
    await tester.runAsync(
      () => service.append(
        spaceId,
        conversationId,
        const AssistantMessage(
          role: AssistantRole.user,
          content: '待同步的问题',
          createdMs: 10,
        ),
        nowMs: 10,
      ),
    );
    await settle(tester);
    expect(find.text('全部消息 1'), findsOneWidget);
    expect(find.text('同步前的会话 · 等待回复'), findsOneWidget);
    await tester.tap(find.byTooltip('搜索消息'));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey<String>('recent-messages-search')),
      '待同步',
    );
    await tester.pump();
    final State<StatefulWidget> original = tester.state(
      find.byType(RecentMessagesPage),
    );
    visible.value = false;
    await tester.pump();
    await tester.runAsync(() async {
      await service.append(
        spaceId,
        conversationId,
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '已完成回复',
          createdMs: 11,
        ),
        nowMs: 11,
      );
      await service.rename(spaceId, conversationId, '同步后的会话', nowMs: 12);
      await service.append(
        spaceId,
        conversationId,
        const AssistantMessage(
          role: AssistantRole.user,
          content: '待同步的第二个问题',
          createdMs: 13,
        ),
        nowMs: 13,
      );
    });
    await settle(tester);
    visible.value = true;
    await tester.pump();
    await settle(tester);
    expect(tester.state(find.byType(RecentMessagesPage)), same(original));
    expect(find.text('全部消息 2'), findsOneWidget);
    expect(find.text('同步后的会话 · 已回复'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '待同步',
    );
    expect(
      container
          .read(assistantNavigationConversationsProvider)
          .value!
          .single
          .title,
      '同步后的会话',
    );
    final int reads = service.recentReads;
    await tester.runAsync(
      () =>
          service.createConversation('other-space', id: 'unrelated', nowMs: 20),
    );
    await settle(tester);
    expect(service.recentReads, reads, reason: '其他空间的数据变化不触发当前页面查询');
    await tester.runAsync(() => service.delete(spaceId, conversationId));
    await settle(tester);
    expect(find.text('全部消息 0'), findsOneWidget);
    expect(
      container.read(assistantNavigationConversationsProvider).value,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('图谱来源会话改名即时同步，消息写入不重载图谱', (tester) async {
    final String projectId = service.workspaceProjectId(root.path);
    await tester.runAsync(() async {
      await create(directory: root.path);
      await writeMemory(projectId: projectId);
    });
    await mount(tester, graph: true, projectId: projectId);
    selectMemory(tester);
    await tester.pump();
    expect(find.text('同步前的会话'), findsOneWidget);
    final int reads = service.graphReads;
    await tester.runAsync(
      () => service.append(
        spaceId,
        conversationId,
        const AssistantMessage(
          role: AssistantRole.user,
          content: '普通对话',
          createdMs: 10,
        ),
        nowMs: 10,
      ),
    );
    await settle(tester);
    expect(service.graphReads, reads, reason: '消息追加不影响记忆图谱，不应重查整张图谱');
    await tester.runAsync(
      () => service.rename(spaceId, conversationId, '图谱里的新标题', nowMs: 11),
    );
    await settle(tester);
    expect(find.text('图谱里的新标题'), findsOneWidget);
    expect(graph(tester).selectedId, 'memory:sync-memory');
    expect(tester.takeException(), isNull);
  });

  testWidgets('从未指定目录迁入项目后，会话与已有记忆同步归属', (tester) async {
    final String directory = p.join(root.path, 'project');
    await tester.runAsync(() async {
      Directory(directory).createSync();
      await create();
      await writeMemory();
      // 提前登记，让通知必须来自会话的最终写入，而非项目登记的副作用。
      await service.ensureWorkspaceProject(spaceId, directory);
    });
    await mount(tester, graph: true);
    expect(
      graph(tester).graph!.nodes.map((node) => node.id),
      contains('memory:sync-memory'),
    );
    await tester.runAsync(
      () => service.setConversationWorkspace(
        spaceId,
        conversationId,
        directory,
        nowMs: 20,
      ),
    );
    await settle(tester);
    final String projectId = service.workspaceProjectId(directory);
    expect(
      (await service.findConversation(spaceId, conversationId))!.projectId,
      projectId,
    );
    expect(
      graph(tester).graph!.nodes.map((node) => node.id),
      isNot(contains('memory:sync-memory')),
      reason: '迁走的会话记忆不能残留在未关联项目',
    );
    tester
        .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
        .onChanged!(projectId);
    await settle(tester);
    expect(
      graph(tester).graph!.nodes.map((node) => node.id),
      contains('memory:sync-memory'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('主对话工具写记忆与改名在本轮结束前同步图谱', (tester) async {
    final String projectId = service.workspaceProjectId(root.path);
    await tester.runAsync(() => create(directory: root.path));
    await mount(tester, graph: true, projectId: projectId);
    final _Gateway gateway = (await tester.runAsync(() async => _Gateway()))!;
    service.gatewayFactory = (_) => gateway;
    late Future<List<ChatChunk>> run;
    final AssistantToolExecutor executor = (await tester.runAsync(() async {
      run = service
          .streamReply(
            spaceId: spaceId,
            conversationId: conversationId,
            config: const AiProviderConfig(
              providerId: 'custom',
              protocol: AiProtocol.chatCompletions,
              baseUrl: 'https://example.test/v1',
              model: 'fixture',
              runtimeMemoryEnabled: true,
              allowWrites: true,
              mode: AssistantPermissionMode.fullAccess,
            ),
            history: const <AssistantMessage>[
              AssistantMessage(
                role: AssistantRole.user,
                content: '记住决定并改名',
                createdMs: 10,
              ),
            ],
          )
          .toList();
      return await Future.any<AssistantToolExecutor>([
        gateway.executor.future,
        run.then((_) => throw StateError('主对话在工具执行器就绪前结束')),
      ]).timeout(const Duration(seconds: 5));
    }))!;
    addTearDown(() async {
      if (!gateway.finished.isCompleted) gateway.finished.complete();
      await run;
    });
    final String result = (await tester.runAsync(
      () => executor.execute(
        AssistantToolCall(
          id: 'remember',
          name: 'remember_memory',
          argumentsJson: jsonEncode({'kind': 'decision', 'text': memoryText}),
        ),
      ),
    ))!;
    expect(jsonDecode(result)['id'], isNotNull);
    await settle(tester);
    selectMemory(tester);
    await tester.pump();
    expect(find.text(memoryText), findsWidgets);
    await tester.runAsync(
      () => executor.execute(
        AssistantToolCall(
          id: 'rename',
          name: 'rename_conversation',
          argumentsJson: jsonEncode({'id': conversationId, 'title': '工具更新的标题'}),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('工具更新的标题'), findsOneWidget);
    expect(
      gateway.finished.isCompleted,
      isFalse,
      reason: '工具写入后即时通知，无需等待对话轮次结束',
    );
    gateway.finished.complete();
    await tester.runAsync(() => run);
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}
