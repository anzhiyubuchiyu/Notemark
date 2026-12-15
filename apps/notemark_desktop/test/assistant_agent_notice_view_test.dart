import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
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

/// 代理消息（isAgentNotice）在 AGENT 会话里以独立的左对齐卡片渲染：
/// 与「引导」「回答提问」区分，不套用户气泡，也不落进待发送区。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 交替推进真实异步与界面帧，避免只剩单侧推进导致界面状态滞后。
  Future<void> settleAsync(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('代理消息渲染为独立左对齐卡片，可展开且在待发送区之外', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_agent_notice_',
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

    // 多行正文：显式换行，超过折叠阈值后应出现「展开」按钮。
    final String noticeBody = <String>[
      for (int i = 1; i <= 20; i++) '第 $i 行：子代理正在同步进展，这里是第 $i 段说明文字。',
    ].join('\n');
    expect(noticeBody.split('\n').first, startsWith('第 1 行'));
    expect(noticeBody.split('\n').last, startsWith('第 20 行'));

    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final String spaceId = registry.activeId ?? registry.spaces.first.id;
    const String conversationId = 'c-agent-notice';
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      dependencies.paths.databaseFile(spaceId),
    );
    try {
      final SqliteAssistantRepository repository = SqliteAssistantRepository(
        database,
      );
      await repository.createConversation(
        id: conversationId,
        title: '代理消息',
        nowMs: 1,
      );
      final List<AssistantMessage> history = <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '派个子代理去做事',
          createdMs: 10,
        ),
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '已派发子代理。',
          model: 'fixture',
          createdMs: 20,
        ),
        AssistantMessage(
          role: AssistantRole.system,
          isAgentNotice: true,
          agentName: 'sub-y',
          content: noticeBody,
          createdMs: 30,
        ),
      ];
      for (final AssistantMessage message in history) {
        await repository.appendMessage(
          conversationId,
          message,
          nowMs: message.createdMs,
        );
      }
    } finally {
      database.close();
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await settleAsync(tester, steps: 16);

    // 顶部标签带来源：出现「代理消息 · 来自 sub-y」。
    expect(find.text('代理消息 · 来自 sub-y'), findsOneWidget);

    final Finder bodyFinder = find.byKey(
      const ValueKey<String>('agent-notice-body'),
    );
    expect(bodyFinder, findsOneWidget);
    // 正文按 Markdown 渲染成富文本，内容可选中复制。
    expect(
      find.textContaining('第 1 行', findRichText: true),
      findsWidgets,
      reason: '代理消息正文应以富文本渲染',
    );

    // 折叠态：正文裁到 8 行并露出「展开全文」。
    expect(find.text('展开全文'), findsOneWidget);
    final double collapsedHeight = tester.getSize(bodyFinder).height;

    // 左对齐卡片：正文从内容列左侧起排，而不是右对齐用户气泡那样贴右。
    expect(
      tester.getTopLeft(bodyFinder).dx,
      lessThan(700),
      reason: '代理消息应是左对齐卡片，不是右对齐用户气泡',
    );
    expect(
      tester.getSize(bodyFinder).width,
      greaterThan(600),
      reason: '代理消息卡片应占满内容列宽度',
    );

    // 展开后正文不再裁剪，高度变大，按钮文案变为「收起」。
    await tester.tap(find.text('展开全文'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    final double expandedHeight = tester.getSize(bodyFinder).height;
    expect(
      expandedHeight,
      greaterThan(collapsedHeight),
      reason: '展开后应显示更多行，正文高度变大',
    );

    // 不在待发送区：没有待发送面板。
    expect(
      find.byKey(const ValueKey<String>('pending-queue-panel')),
      findsNothing,
    );
  });

  testWidgets('运行失败提示以错误行渲染在会话历史中', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_error_notice_',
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

    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final String spaceId = registry.activeId ?? registry.spaces.first.id;
    const String conversationId = 'c-error-notice';
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      dependencies.paths.databaseFile(spaceId),
    );
    try {
      final SqliteAssistantRepository repository = SqliteAssistantRepository(
        database,
      );
      await repository.createConversation(
        id: conversationId,
        title: '错误提示',
        nowMs: 1,
      );
      final List<AssistantMessage> history = <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '帮我查一下',
          createdMs: 10,
        ),
        AssistantMessage(
          role: AssistantRole.system,
          isErrorNotice: true,
          content: '连接失败：401 Unauthorized',
          createdMs: 20,
        ),
      ];
      for (final AssistantMessage message in history) {
        await repository.appendMessage(
          conversationId,
          message,
          nowMs: message.createdMs,
        );
      }
    } finally {
      database.close();
    }

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await settleAsync(tester, steps: 16);

    expect(
      find.textContaining('连接失败：401 Unauthorized', findRichText: true),
      findsWidgets,
      reason: '错误提示应作为会话历史条目渲染，重启后仍在',
    );
    expect(
      find.byKey(const ValueKey<String>('agent-notice-body')),
      findsNothing,
      reason: '错误提示不是代理消息，不应渲染成代理卡片',
    );
  });
}
