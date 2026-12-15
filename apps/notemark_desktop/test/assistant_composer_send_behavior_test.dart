import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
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

/// 挂住第一轮 run 的 fake：发送后界面保持生成中，直到测试结束。
///
/// 同时实现运行中插入：生成中投递的输入先停在待发送区，不提前落进消息流。
class _HoldGateway implements AssistantAgentGateway, AssistantSteeringGateway {
  final Completer<void> started = Completer<void>();
  final List<String> pendingSteer = <String>[];

  @override
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  }) async {
    pendingSteer.add(text);
    return 'queued';
  }

  @override
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  }) async {
    final int index = pendingSteer.indexOf(text);
    if (index < 0) return false;
    pendingSteer.removeAt(index);
    return true;
  }

  @override
  Future<List<String>> takePendingSteering(
    AssistantPiSessionRef session,
  ) async => const <String>[];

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

/// 输入胶囊的稳定锚点：卡片宽度按内容区收敛并居中，几何断言按它定位。
const ValueKey<String> _composerCapsuleKey = ValueKey<String>(
  'assistant-composer-capsule',
);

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
      if (done) {
        debugPrint('WAIT $label -> done@$i');
        return true;
      }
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

  /// 推进有限帧，避免 pumpAndSettle 被进行中动效挂住。
  Future<void> pumpFrames(WidgetTester tester, {int count = 6}) async {
    for (int i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('生成中不出现引导/排队按钮，发送按钮按设置排队或引导', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_composer_send_',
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
    final _HoldGateway gateway = _HoldGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    const AiProviderConfig config = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.invalid/v1',
      model: 'test-model',
      sendWhileRunning: AssistantSendWhileRunning.queue,
    );
    await tester.runAsync(() => service.saveConfig(config));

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

    expect(find.byTooltip('发送'), findsOneWidget);

    // 发起第一轮：fake 挂住 run，界面进入生成中。
    await tester.enterText(find.byType(TextField), '第一轮');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    final bool started = await waitFor(
      tester,
      gateway.started.future,
      'gateway started',
    );
    await pumpFrames(tester);
    expect(started, isTrue, reason: '第一轮应已进入 agent 执行');

    // 引导/排队不再以独立按钮出现，也不再有独立的停止按钮。
    expect(find.text('引导'), findsNothing);
    expect(find.text('排队'), findsNothing);
    expect(find.widgetWithText(TextButton, '引导'), findsNothing);
    expect(find.widgetWithText(TextButton, '排队'), findsNothing);

    // 生成中且输入为空：合并按钮显示为中断（停止）。
    expect(find.byTooltip('停止生成'), findsOneWidget);
    expect(find.byTooltip('发送 · 排队（本轮结束后发送）'), findsNothing);
    expect(find.byTooltip('发送 · 引导（本轮下一步生效）'), findsNothing);
    // 按钮贴住输入胶囊的内右边缘（不描边，只有卡片内边距 8）。
    final Rect stopRect = tester.getRect(find.byTooltip('停止生成'));
    final Rect capsuleRect = tester.getRect(find.byKey(_composerCapsuleKey));
    expect(stopRect.right, closeTo(capsuleRect.right - AppSpacing.sm, 2.5));

    // 生成中输入文字：同一个按钮自然切换为发送，默认按排队投递待发送项。
    await tester.enterText(find.byType(TextField), '排队内容');
    await pumpFrames(tester);
    expect(find.byTooltip('停止生成'), findsNothing);
    expect(find.byTooltip('发送 · 排队（本轮结束后发送）'), findsOneWidget);
    // 有可发送内容时按钮变为主色实心圆。
    final AnimatedContainer sendSurface = tester.widget<AnimatedContainer>(
      find
          .descendant(
            of: find.byTooltip('发送 · 排队（本轮结束后发送）'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect(
      (sendSurface.decoration! as BoxDecoration).color,
      isNot(Colors.transparent),
      reason: '有输入时发送按钮是主色实心圆',
    );
    await tester.tap(find.byTooltip('发送 · 排队（本轮结束后发送）'));
    await settleAsync(tester);
    final Finder pendingPanel = find.byKey(
      const ValueKey<String>('pending-queue-panel'),
    );
    expect(pendingPanel, findsOneWidget);
    expect(
      find.descendant(of: pendingPanel, matching: find.text('排队内容')),
      findsOneWidget,
    );
    // 待发送区用类型标签区分排队与引导。
    expect(
      find.descendant(of: pendingPanel, matching: find.text('排队')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pendingPanel, matching: find.text('引导')),
      findsNothing,
    );
    // 发送后输入被清空，按钮切回中断。
    expect(find.byTooltip('停止生成'), findsOneWidget);

    // 设置改为引导后，输入文字时同一个按钮改为一次性注入。
    await tester.runAsync(
      () => service.saveConfig(
        config.copyWith(sendWhileRunning: AssistantSendWhileRunning.steer),
      ),
    );
    await settleAsync(tester);
    expect(find.byTooltip('停止生成'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '引导内容');
    await pumpFrames(tester);
    expect(find.byTooltip('发送 · 引导（本轮下一步生效）'), findsOneWidget);
    await tester.tap(find.byTooltip('发送 · 引导（本轮下一步生效）'));
    await settleAsync(tester);
    // 引导已投递但还没回显：留在待发送区，标为「已投递」。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('pending-queue-panel')),
        matching: find.text('引导内容'),
      ),
      findsOneWidget,
      reason: '回显前引导留在待发送区',
    );
    expect(find.text('引导 · 已投递'), findsOneWidget);
    expect(find.text('引导 · 已插入本轮'), findsNothing);
  });
}
