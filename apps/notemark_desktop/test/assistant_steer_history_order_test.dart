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

void main() {
  /// 交替推进真实异步与界面帧，避免只剩单侧推进导致界面状态滞后。
  Future<void> settleAsync(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('历史记录：插话把前后两段分析分开，且排在两段之间', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_steer_history_',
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

    // 预置一段历史：分析甲 → 插话 → 分析乙。正文缺失时两段各自成「已思考」块。
    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final String spaceId = registry.activeId ?? registry.spaces.first.id;
    const String conversationId = 'c-steer-history';
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      dependencies.paths.databaseFile(spaceId),
    );
    try {
      final SqliteAssistantRepository repository = SqliteAssistantRepository(
        database,
      );
      await repository.createConversation(
        id: conversationId,
        title: '插话历史',
        nowMs: 1,
      );
      const List<AssistantMessage> history = <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '原始问题',
          createdMs: 10,
        ),
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          reasoning: '第一段分析',
          createdMs: 20,
        ),
        AssistantMessage(
          role: AssistantRole.user,
          content: '插话内容',
          isSteer: true,
          createdMs: 30,
        ),
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          reasoning: '第二段分析',
          createdMs: 40,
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

    // 两个分析块各有一个折叠头；插话消息夹在两者之间。
    expect(find.text('已思考'), findsNWidgets(2), reason: '插话应把分析切成两块');
    expect(find.text('引导 · 已插入本轮'), findsOneWidget);
    expect(find.text('插话内容'), findsOneWidget);

    final double firstAnalysisY = tester.getTopLeft(find.text('已思考').at(0)).dy;
    final double steerY = tester.getTopLeft(find.text('引导 · 已插入本轮')).dy;
    final double secondAnalysisY = tester.getTopLeft(find.text('已思考').at(1)).dy;
    expect(firstAnalysisY, lessThan(steerY), reason: '第一段分析应在插话之前');
    expect(steerY, lessThan(secondAnalysisY), reason: '插话应排在第二段分析之前');
  });
}
