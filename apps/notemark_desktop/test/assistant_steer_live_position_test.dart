import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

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

/// 让引导在「本轮仍在生成」的过程中送达，前后各有一次模型响应。
///
/// 与真实 Pi 一致：每次模型响应各落一条助手消息（`onMessage`），引导在两次响应
/// 之间的步骤边界以真实 user 消息回显。这样既能看到运行中的实时位置，也能校验
/// 本轮结束后历史里的位置与实时一致。
class _MidStreamSteerGateway
    implements AssistantAgentGateway, AssistantSteeringGateway {
  final Completer<void> firstSegmentDone = Completer<void>();
  final Completer<void> steerDelivered = Completer<void>();
  final List<AssistantMessage> pendingSteer = <AssistantMessage>[];
  Completer<void>? _resume;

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
  ) async {
    final List<String> texts = <String>[
      for (final AssistantMessage message in pendingSteer) message.content,
    ];
    pendingSteer.clear();
    return texts;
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
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '前半段输出。');
    // 第一次模型响应结束：与 Pi 一样按响应落一条助手消息。
    await onMessage?.call(
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '前半段输出。',
        model: 'test-model',
        createdMs: nowMs,
      ),
    );
    if (!firstSegmentDone.isCompleted) firstSegmentDone.complete();
    // 挂住本轮：等用户在本轮生成中投递引导。
    _resume = Completer<void>();
    await _resume!.future;
    // 步骤边界：已投递的引导作为真实 user 消息回显给宿主（仍在同一轮生成内）。
    if (pendingSteer.isNotEmpty) {
      final List<AssistantMessage> batch = List<AssistantMessage>.of(
        pendingSteer,
      );
      pendingSteer.clear();
      for (final AssistantMessage message in batch) {
        await onMessage?.call(message.copyWith(isSteer: true));
      }
    }
    if (!steerDelivered.isCompleted) steerDelivered.complete();
    yield const AssistantRunEvent(text: '后半段输出。');
    // 第二次模型响应结束：再落一条助手消息。
    await onMessage?.call(
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '后半段输出。',
        model: 'test-model',
        createdMs: nowMs + 1,
      ),
    );
    yield const AssistantRunEvent(done: true);
  }

  /// 放行本轮，让它继续吐后半段正文。
  void resume() {
    if (_resume != null && !_resume!.isCompleted) _resume!.complete();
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

  Future<void> settleAsync(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('运行中送达的引导直接插到流式输出的中间位置', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_steer_live_',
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
    final _MidStreamSteerGateway gateway = _MidStreamSteerGateway();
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

    await tester.enterText(find.byType(TextField), '原始问题');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(
      await waitFor(tester, gateway.firstSegmentDone.future, 'first segment'),
      isTrue,
      reason: '第一轮应先吐出前半段正文并挂住',
    );
    await settleAsync(tester);

    // 生成中投递引导：回显前停在待发送区，不提前进入正文。
    await tester.enterText(find.byType(TextField), '插话内容');
    await tester.pump();
    await tester.tap(find.byTooltip('发送 · 引导（本轮下一步生效）'));
    await settleAsync(tester);
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsOneWidget,
      reason: '回显前引导停在待发送区',
    );
    expect(
      find.text('引导 · 已投递'),
      findsOneWidget,
      reason: '已投递但模型还没收到',
    );
    expect(find.text('引导 · 已插入本轮'), findsNothing);

    // 放行本轮：引导在步骤边界回显，占位替换成「已插入本轮」。
    gateway.resume();
    expect(
      await waitFor(tester, gateway.steerDelivered.future, 'steer delivered'),
      isTrue,
    );
    await settleAsync(tester);

    // 实时位置：前半段正文 → 引导（此时后半段还没到）。
    expect(find.text('引导 · 已插入本轮'), findsOneWidget, reason: '送达后立刻出现在消息流');
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsNothing,
      reason: '送达后应离开待发送区',
    );
    final double liveBeforeY = tester
        .getTopLeft(find.textContaining('前半段输出。'))
        .dy;
    final double liveSteerY = tester.getTopLeft(find.text('引导 · 已插入本轮')).dy;
    expect(liveBeforeY, lessThan(liveSteerY), reason: '送达时引导必须落在已生成的前半段输出之后');

    // 本轮结束后：历史里的顺序与实时一致，引导仍夹在两段输出之间。
    await settleAsync(tester, steps: 20);
    final double beforeY = tester.getTopLeft(find.textContaining('前半段输出。')).dy;
    final double steerY = tester.getTopLeft(find.text('引导 · 已插入本轮')).dy;
    final double afterY = tester.getTopLeft(find.textContaining('后半段输出。')).dy;
    expect(beforeY, lessThan(steerY), reason: '引导应落在前半段输出之后');
    expect(steerY, lessThan(afterY), reason: '引导应落在后半段输出之前');
  });
}
