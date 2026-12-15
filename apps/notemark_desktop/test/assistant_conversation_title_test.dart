import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_navigation_pane.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

/// 挂住本轮 run 的网关：发送后模型一直「生成中」，用来断言改名不等回复。
class _HoldGateway implements AssistantAgentGateway {
  final Completer<void> started = Completer<void>();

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
    if (!started.isCompleted) started.complete();
    await Completer<void>().future;
  }

  @override
  Future<void> close() async {}
}

/// 立即完成一轮回复的网关：用来验证第二轮不再改标题。
class _CompletingGateway implements AssistantAgentGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '收到', done: true);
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
    final String reply = '收到：${input?.content ?? ''}';
    await onMessage?.call(
      AssistantMessage(
        role: AssistantRole.assistant,
        content: reply,
        createdMs: 5,
      ),
    );
    yield AssistantRunEvent(
      text: reply,
      done: true,
      usage: const AssistantPiUsage(input: 3, output: 2),
    );
  }

  @override
  Future<void> close() async {}
}

/// 模型调用直接失败的网关：标题仍必须先按首条输入改好。
class _ThrowingGateway implements AssistantAgentGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '', done: true);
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
    throw const AssistantChatException('模型调用失败');
  }

  @override
  Future<void> close() async {}
}

const AiProviderConfig _config = AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.invalid/v1',
  model: 'test-model',
);

AssistantAttachmentReference _attachment(String name) =>
    AssistantAttachmentReference(
      id: 'attachment-$name',
      name: name,
      mimeType: 'image/png',
      byteSize: 1,
    );

void main() {
  /// 服务层用例：一个空间库里预置指定标题的会话。
  ({Directory root, NotemarkV2PathsImpl paths, _MemorySecureStorage storage})
  createSpace(String title) {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_conversation_title_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    SqliteAssistantRepository(
      database,
    ).createConversation(id: 'c1', title: title, nowMs: 1);
    database.close();
    return (root: root, paths: paths, storage: _MemorySecureStorage());
  }

  group('会话标题生成规则', () {
    test('空白折叠成单个空格，24 字以内原样使用', () {
      expect(
        AssistantService.assistantConversationTitle('  第一条\n消息  '),
        '第一条 消息',
      );
      expect(
        AssistantService.assistantConversationTitle('abcdefghijklmnopqrstuvwx'),
        'abcdefghijklmnopqrstuvwx',
        reason: '正好 24 字不加省略号',
      );
    });

    test('超过 24 字截断到 24 字并加省略号', () {
      const String long = '一二三四五六七八九十一二三四五六七八九十一二三四五';
      expect(long.length, 25);
      final String title = AssistantService.assistantConversationTitle(long);
      expect(title, '${long.substring(0, 24)}…');
      expect(title.length, 25);
    });

    test('不把代理对字符截成半个', () {
      final String value = '${'一' * 23}😀尾巴';
      expect(
        AssistantService.assistantConversationTitle(value),
        '${'一' * 23}…',
      );
    });

    test('没有正文时用首个附件名兜底，都没有时返回空串', () {
      expect(
        AssistantService.assistantConversationTitle(
          '   ',
          attachments: <AssistantAttachmentReference>[_attachment('截图.png')],
        ),
        '截图.png',
      );
      expect(AssistantService.assistantConversationTitle(''), '');
      expect(
        AssistantService.assistantConversationTitle(
          ' ',
          attachments: <AssistantAttachmentReference>[_attachment('   ')],
        ),
        '',
      );
    });
  });

  group('服务层自动改名', () {
    test('首条消息后库标题按输入更新，后续消息不再改', () async {
      final space = createSpace(AssistantService.defaultConversationTitle);
      final AssistantService service = AssistantService(
        paths: space.paths,
        secureStorage: space.storage,
      );
      addTearDown(service.dispose);

      final String? first = await service.autoTitleFromFirstMessage(
        's1',
        'c1',
        text: '首条消息',
        nowMs: 2,
      );
      expect(first, '首条消息');
      expect((await service.findConversation('s1', 'c1'))!.title, '首条消息');

      final String? second = await service.autoTitleFromFirstMessage(
        's1',
        'c1',
        text: '第二条消息不应改名',
        nowMs: 3,
      );
      expect(second, isNull);
      expect((await service.findConversation('s1', 'c1'))!.title, '首条消息');
    });

    test('超长首条输入写库时截断到 24 字并加省略号', () async {
      final space = createSpace(AssistantService.defaultConversationTitle);
      final AssistantService service = AssistantService(
        paths: space.paths,
        secureStorage: space.storage,
      );
      addTearDown(service.dispose);
      const String long = '这是一条非常长的第一条消息用来验证标题会被截断到二十四个字符';
      final String? title = await service.autoTitleFromFirstMessage(
        's1',
        'c1',
        text: long,
        nowMs: 2,
      );
      final String expected = '${long.substring(0, 24)}…';
      expect(title, expected);
      expect((await service.findConversation('s1', 'c1'))!.title, expected);
    });

    test('空输入且无附件时保持占位标题，不写空标题', () async {
      final space = createSpace(AssistantService.defaultConversationTitle);
      final AssistantService service = AssistantService(
        paths: space.paths,
        secureStorage: space.storage,
      );
      addTearDown(service.dispose);
      final String? title = await service.autoTitleFromFirstMessage(
        's1',
        'c1',
        text: '   ',
        nowMs: 2,
      );
      expect(title, isNull);
      expect(
        (await service.findConversation('s1', 'c1'))!.title,
        AssistantService.defaultConversationTitle,
      );
    });

    test('模型主动改名后不会被自动改名覆盖', () async {
      final space = createSpace('模型起的标题');
      final AssistantService service = AssistantService(
        paths: space.paths,
        secureStorage: space.storage,
      );
      addTearDown(service.dispose);
      final String? title = await service.autoTitleFromFirstMessage(
        's1',
        'c1',
        text: '首条消息',
        nowMs: 2,
      );
      expect(title, isNull, reason: '标题已不是占位名');
      expect((await service.findConversation('s1', 'c1'))!.title, '模型起的标题');
    });
  });

  /// 页面层：交替推进真实异步与界面帧（数据库与网关回包都在真实异步里）。
  Future<void> settleAsync(WidgetTester tester, {int steps = 12}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// 外壳层：让真实异步（建库、读会话、改名）推进后再刷新界面帧。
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

  Future<bool> waitFor(
    WidgetTester tester,
    Future<void> future,
    String label,
  ) async {
    bool done = false;
    unawaited(future.then((_) => done = true));
    for (int i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (done) return true;
    }
    debugPrint('WAIT $label -> timeout');
    return false;
  }

  /// 启动装配后的活动空间 id：会话列表与服务都按它读取。
  Future<String> activeSpaceId(
    WidgetTester tester,
    AppDependencies dependencies,
  ) async {
    final SpaceRegistryDocument document = (await tester.runAsync(
      dependencies.registry.load,
    ))!;
    return document.activeId ?? document.spaces.first.id;
  }

  group('页面层首条消息自动标题', () {
    testWidgets('无 id 新会话发送首条消息：模型还在生成时标题已更新，会话导航数据源同步刷新', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const ui.Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_conversation_title_page_',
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
      final String spaceId = await activeSpaceId(tester, dependencies);
      final _HoldGateway gateway = _HoldGateway();
      final AssistantService service = AssistantService(
        paths: dependencies.paths,
        secureStorage: _MemorySecureStorage(),
      );
      service.gatewayFactory = (AiProviderConfig _) => gateway;
      await tester.runAsync(() => service.saveConfig(_config));

      final List<String> navTitles = <String>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDependenciesProvider.overrideWithValue(dependencies),
            assistantServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (BuildContext context, WidgetRef ref, Widget? child) {
                  final List<AssistantConversation>? conversations = ref
                      .watch(assistantNavigationConversationsProvider)
                      .value;
                  if (conversations != null) {
                    final String snapshot = <String>[
                      for (final AssistantConversation item in conversations)
                        '${item.id}:${item.title}',
                    ].join('|');
                    if (navTitles.isEmpty || navTitles.last != snapshot) {
                      navTitles.add(snapshot);
                    }
                  }
                  return child!;
                },
                child: const AssistantPage(),
              ),
            ),
          ),
        ),
      );
      await settleAsync(tester);

      await tester.enterText(find.byType(TextField), '首条消息');
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      final bool started = await waitFor(
        tester,
        gateway.started.future,
        'gateway started',
      );
      await settleAsync(tester, steps: 6);
      expect(started, isTrue, reason: '第一轮应已进入模型调用');

      // 模型仍在生成中（停止按钮还在），标题已经是首条输入。
      expect(find.byTooltip('停止生成'), findsOneWidget);
      expect(find.text('首条消息'), findsWidgets, reason: '页面标题栏与会话索引都显示首条输入');
      expect(find.text('新会话'), findsNothing);

      final List<AssistantConversation> stored = (await tester.runAsync(
        () => service.listConversations(spaceId),
      ))!;
      expect(stored, hasLength(1), reason: '首条消息创建了唯一会话');
      expect(stored.single.title, '首条消息', reason: '库里标题同步更新');
      expect(
        navTitles.any((String snapshot) => snapshot.contains(':首条消息')),
        isTrue,
        reason: '会话导航数据源被刷新，工作台标签与侧栏能读到新标题',
      );
    });

    testWidgets('模型调用失败时标题仍按首条输入改好', (WidgetTester tester) async {
      tester.view.physicalSize = const ui.Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_conversation_title_failure_',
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
      final String spaceId = await activeSpaceId(tester, dependencies);
      final AssistantService service = AssistantService(
        paths: dependencies.paths,
        secureStorage: _MemorySecureStorage(),
      );
      service.gatewayFactory = (AiProviderConfig _) => _ThrowingGateway();
      await tester.runAsync(() => service.saveConfig(_config));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDependenciesProvider.overrideWithValue(dependencies),
            assistantServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(home: Scaffold(body: AssistantPage())),
        ),
      );
      await settleAsync(tester);

      await tester.enterText(find.byType(TextField), '失败也要有标题');
      await tester.tap(find.byTooltip('发送'));
      await settleAsync(tester, steps: 20);

      expect(find.text('失败也要有标题'), findsWidgets, reason: '标题按首条输入更新');
      final List<AssistantConversation> stored = (await tester.runAsync(
        () => service.listConversations(spaceId),
      ))!;
      expect(stored.single.title, '失败也要有标题');
    });

    testWidgets('第二轮消息不再改标题', (WidgetTester tester) async {
      tester.view.physicalSize = const ui.Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_conversation_title_second_',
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
      final String spaceId = await activeSpaceId(tester, dependencies);
      final AssistantService service = AssistantService(
        paths: dependencies.paths,
        secureStorage: _MemorySecureStorage(),
      );
      service.gatewayFactory = (AiProviderConfig _) => _CompletingGateway();
      await tester.runAsync(() => service.saveConfig(_config));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDependenciesProvider.overrideWithValue(dependencies),
            assistantServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(home: Scaffold(body: AssistantPage())),
        ),
      );
      await settleAsync(tester);

      await tester.enterText(find.byType(TextField), '第一轮标题');
      await tester.tap(find.byTooltip('发送'));
      await settleAsync(tester, steps: 20);
      expect(find.text('第一轮标题'), findsWidgets);

      await tester.enterText(find.byType(TextField), '第二轮不应成为标题');
      await tester.tap(find.byTooltip('发送'));
      await settleAsync(tester, steps: 20);

      final List<AssistantConversation> stored = (await tester.runAsync(
        () => service.listConversations(spaceId),
      ))!;
      expect(stored.single.title, '第一轮标题', reason: '后续消息不改标题');
      expect(find.text('第一轮标题'), findsWidgets, reason: '页面标题仍是首条输入');
    });
  });

  group('工作台外壳会话标题同步', () {
    testWidgets('工作台标签与左侧会话列表在首条消息后一起改名', (WidgetTester tester) async {
      tester.view.physicalSize = const ui.Size(1400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final Directory root = Directory.systemTemp.createTempSync(
        'notemark_conversation_title_shell_',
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
      final String spaceId = await activeSpaceId(tester, dependencies);
      final AssistantService service = AssistantService(
        paths: dependencies.paths,
        secureStorage: _MemorySecureStorage(),
      );
      service.gatewayFactory = (AiProviderConfig _) => _CompletingGateway();
      // 仍是占位标题的会话：标签页与左侧列表都会先显示「新会话」。
      await tester.runAsync(
        () => service.createConversation(spaceId, id: 'c1', nowMs: 1),
      );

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
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await letRealAsyncRun(tester);

      // 从左侧列表打开会话，工作台标签条显示占位标题。
      final Finder paneRow = find.descendant(
        of: find.byType(AssistantNavigationPane),
        matching: find.text(AssistantService.defaultConversationTitle),
      );
      expect(paneRow, findsOneWidget, reason: '左侧列表显示占位标题');
      await tester.tap(paneRow);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      await letRealAsyncRun(tester, rounds: 6);
      expect(
        find.descendant(
          of: find.byType(WorkbenchTabStrip),
          matching: find.text(AssistantService.defaultConversationTitle),
        ),
        findsOneWidget,
        reason: '标签条先显示占位标题',
      );

      // 在对话页发送首条消息。
      final Finder composerField = find.descendant(
        of: find.byType(AssistantComposerInput),
        matching: find.byType(TextField),
      );
      await tester.enterText(composerField, '外壳同步标题');
      await tester.tap(find.byTooltip('发送'));
      await letRealAsyncRun(tester, rounds: 20);

      expect(
        find.descendant(
          of: find.byType(WorkbenchTabStrip),
          matching: find.text('外壳同步标题'),
        ),
        findsOneWidget,
        reason: '工作台标签标题跟随改名刷新',
      );
      expect(
        find.descendant(
          of: find.byType(AssistantNavigationPane),
          matching: find.text('外壳同步标题'),
        ),
        findsOneWidget,
        reason: '左侧会话列表同步显示新标题',
      );
      final List<AssistantConversation> stored = (await tester.runAsync(
        () => service.listConversations(spaceId),
      ))!;
      expect(stored.single.title, '外壳同步标题');
      expect(tester.takeException(), isNull);
    });
  });
}
