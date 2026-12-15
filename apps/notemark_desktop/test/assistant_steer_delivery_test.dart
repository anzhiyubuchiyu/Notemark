import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_images.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 1×1 透明 PNG：真实可解码的字节，用于验证缩略图真的渲染出来。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAE'
  'hQGAhKmMIQAAAABJRU5ErkJggg==',
);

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

/// 可控生效的 fake：第一轮挂住，release 后把已投递的引导在步骤边界回显。
///
/// 引导不写进一次性注入：它由 [deliver] 收进会话，再作为一条真实 user 消息
/// （`isSteer`）交给宿主落库，与 Pi 的 steering 行为一致。
class _SteerGateway implements AssistantAgentGateway, AssistantSteeringGateway {
  final Completer<void> started = Completer<void>();
  final Completer<void> prepared = Completer<void>();
  final Completer<void> delivered = Completer<void>();
  final List<List<AssistantMessage>> injections = <List<AssistantMessage>>[];
  final List<AssistantMessage> pendingSteer = <AssistantMessage>[];
  Completer<void>? _release;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
  }

  @override
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  }) async {
    pendingSteer.add(
      AssistantMessage(role: AssistantRole.user, content: text, images: images),
    );
    if (!delivered.isCompleted) delivered.complete();
    return 'queued';
  }

  @override
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  }) async {
    final int index = pendingSteer.indexWhere(
      (AssistantMessage message) => message.content == text,
    );
    if (index < 0) return false;
    pendingSteer.removeAt(index);
    return true;
  }

  @override
  Future<List<String>> takePendingSteering(
    AssistantPiSessionRef session,
  ) async => const <String>[];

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
    _release ??= Completer<void>();
    await _release!.future;
    injections.add(await prepareInject?.call() ?? const <AssistantMessage>[]);
    // 步骤边界：已投递的引导作为真实 user 消息回显给宿主。
    if (pendingSteer.isNotEmpty) {
      final List<AssistantMessage> batch = List<AssistantMessage>.of(
        pendingSteer,
      );
      pendingSteer.clear();
      for (final AssistantMessage message in batch) {
        await onMessage?.call(message.copyWith(isSteer: true));
      }
    }
    if (!prepared.isCompleted) prepared.complete();
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '已回放', done: true);
  }

  void release() {
    if (_release != null && !_release!.isCompleted) _release!.complete();
  }

  @override
  Future<void> close() async {}
}

void main() {
  /// 交替推进真实异步与界面帧，直到 [future] 完成；超时返回 false。
  Future<bool> waitFor(
    WidgetTester tester,
    Future<void> future,
    String label,
  ) async {
    bool done = false;
    unawaited(future.then((_) => done = true));
    for (int i = 0; i < 80; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (done) return true;
    }
    debugPrint('WAIT $label -> timeout');
    return false;
  }

  /// 交替推进真实异步与界面帧，避免只剩单侧推进导致界面状态滞后。
  Future<void> settleAsync(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('插话：投递后停在待发送区可删除，回显后才进入正文', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_steer_delivery_',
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
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    final _SteerGateway gateway = _SteerGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await tester.runAsync(
      () => service.saveConfig(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.invalid/v1',
          model: 'test-model',
          sendWhileRunning: AssistantSendWhileRunning.steer,
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 发起第一轮：fake 挂住 run，界面进入生成中。
    await tester.enterText(find.byType(TextField), '第一轮');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    final bool started = await waitFor(
      tester,
      gateway.started.future,
      'started',
    );
    await settleAsync(tester);
    expect(started, isTrue, reason: '第一轮应已进入 agent 执行');

    // 生成中发送引导：投递后停在待发送区（「已投递」），模型还没收到，
    // 不提前进入正文，也不冒充「已插入本轮」。
    await tester.enterText(find.byType(TextField), '插话内容');
    await tester.pump();
    await tester.tap(find.byTooltip('发送 · 引导（本轮下一步生效）'));
    await settleAsync(tester);
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsOneWidget,
      reason: '回显前引导留在待发送区，供用户删除',
    );
    expect(find.text('引导 · 已投递'), findsOneWidget);
    expect(find.text('引导 · 已插入本轮'), findsNothing, reason: '回显前不冒充已插入');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('assistant-message-list')),
        matching: find.text('插话内容'),
      ),
      findsNothing,
      reason: '模型还没收到，引导不得提前进入正文',
    );

    // 回显：Pi 在步骤边界写进会话，引导才离开待发送区进入正文。
    gateway.release();
    await waitFor(tester, gateway.prepared.future, 'prepared');
    await settleAsync(tester);
    expect(gateway.injections, hasLength(1));
    expect(find.text('引导 · 已插入本轮'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('assistant-message-list')),
        matching: find.text('插话内容'),
      ),
      findsOneWidget,
      reason: '回显后引导才进入正文',
    );
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsNothing,
      reason: '回显后引导离开待发送区',
    );
  });

  testWidgets('插话：回显前可在待发送区删除，模型不会收到', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_steer_cancel_',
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
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    final _SteerGateway gateway = _SteerGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await tester.runAsync(
      () => service.saveConfig(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.invalid/v1',
          model: 'test-model',
          sendWhileRunning: AssistantSendWhileRunning.steer,
        ),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.enterText(find.byType(TextField), '第一轮');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(
      await waitFor(tester, gateway.started.future, 'started'),
      isTrue,
    );
    await settleAsync(tester);

    await tester.enterText(find.byType(TextField), '要删除的引导');
    await tester.pump();
    await tester.tap(find.byTooltip('发送 · 引导（本轮下一步生效）'));
    await settleAsync(tester);
    expect(find.text('引导 · 已投递'), findsOneWidget);
    expect(gateway.pendingSteer, hasLength(1));

    // 中间态点删除：从待发送区与会话待注入队列一起撤掉。
    await tester.tap(find.byTooltip('取消'));
    await settleAsync(tester);
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsNothing,
    );
    expect(gateway.pendingSteer, isEmpty, reason: '模型不应再收到这条引导');

    // 本轮回显时没有引导可插入。
    gateway.release();
    await waitFor(tester, gateway.prepared.future, 'prepared');
    await settleAsync(tester);
    expect(find.text('引导 · 已插入本轮'), findsNothing);
    expect(find.text('要删除的引导'), findsNothing);
  });

  testWidgets('引导只带图片：待发送区可见附件、送达后卡片里显示缩略图', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_steer_image_',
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
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    final _SteerGateway gateway = _SteerGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await tester.runAsync(
      () => service.saveConfig(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.invalid/v1',
          model: 'test-model',
          sendWhileRunning: AssistantSendWhileRunning.steer,
        ),
      ),
    );

    // 真实导入一张 PNG：附件引用与落盘文件都走生产路径。
    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    final File source = File('${root.path}/steer.png')
      ..writeAsBytesSync(_tinyPng);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 第一轮：fake 挂住，界面进入生成中。
    await tester.enterText(find.byType(TextField), '第一轮');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(
      await waitFor(tester, gateway.started.future, 'started'),
      isTrue,
      reason: '第一轮应已进入 agent 执行',
    );
    await settleAsync(tester);

    // 生成中只投递图片、不写文字：必须仍能进入待发送区，并标明带了附件。
    final List<AssistantConversation> conversations = (await tester.runAsync(
      () => service.listConversations(space.id),
    ))!;
    expect(conversations, isNotEmpty, reason: '发送第一轮后应已建好会话');
    final AssistantAttachmentReference image = (await tester.runAsync(
      () => service.importAttachment(space.id, source.path),
    ))!;
    expect(image.mimeType, 'image/png');
    service.steer(
      spaceId: space.id,
      conversationId: conversations.first.id,
      text: '',
      attachments: <AssistantAttachmentReference>[image],
    );
    await settleAsync(tester);
    // 回显前留在待发送区：这一行要能看到附件数量，证明图片随引导一起投递。
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsOneWidget,
      reason: '回显前引导留在待发送区',
    );
    expect(find.text('引导 · 已投递'), findsOneWidget);
    expect(find.text('引导 · 已插入本轮'), findsNothing, reason: '回显前不冒充已插入');
    expect(find.text('1'), findsWidgets, reason: '待发送行显示附件数量');

    // 回显后：引导卡片里必须出现可解码的缩略图，而不是只有标签。
    gateway.release();
    await waitFor(tester, gateway.prepared.future, 'prepared');
    await settleAsync(tester);
    expect(find.text('引导 · 已插入本轮'), findsOneWidget);
    expect(
      find.byType(AssistantMessageImages),
      findsWidgets,
      reason: '回显后卡片必须显示图片缩略图，用户才能确认图片发出去了',
    );
  });
}
