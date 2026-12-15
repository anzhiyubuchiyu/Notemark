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

/// 「重试」只在异常回合出现：正常完成的会话不显示任何按钮。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> settleAsync(WidgetTester tester, {int steps = 8}) async {
    for (int i = 0; i < steps; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> pumpConversation(
    WidgetTester tester,
    String tag,
    List<AssistantMessage> history,
  ) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(tag);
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
    const String conversationId = 'c-turn-actions';
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      dependencies.paths.databaseFile(spaceId),
    );
    try {
      final SqliteAssistantRepository repository = SqliteAssistantRepository(
        database,
      );
      await repository.createConversation(
        id: conversationId,
        title: '按钮',
        nowMs: 1,
      );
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
  }

  testWidgets('正常结束的会话不显示「重试」', (WidgetTester tester) async {
    await pumpConversation(
      tester,
      'notemark_actions_normal_',
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.user,
          content: '你好',
          createdMs: 10,
        ),
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '你好！有什么我可以帮你？',
          model: 'gpt',
          createdMs: 20,
        ),
      ],
    );

    expect(
      find.textContaining('你好！有什么我可以帮你？', findRichText: true),
      findsWidgets,
    );
    expect(find.text('继续'), findsNothing, reason: '不应出现「继续」');
    expect(find.text('重试'), findsNothing, reason: '正常结束时不应出现「重试」');
    expect(find.text('复制'), findsOneWidget, reason: '复制仍可正常使用');
  });

  testWidgets('被截断的回合显示「重试」', (WidgetTester tester) async {
    await pumpConversation(
      tester,
      'notemark_actions_truncated_',
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.user,
          content: '写一篇长文',
          createdMs: 10,
        ),
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '这是已经生成的部分内容……',
          model: 'gpt',
          createdMs: 20,
        ),
        const AssistantMessage(
          role: AssistantRole.system,
          content: '本轮达到运行轮次上限，已停止。',
          createdMs: 30,
          isTruncationNotice: true,
        ),
      ],
    );

    expect(find.text('继续'), findsNothing, reason: '不应出现「继续」');
    expect(find.text('重试'), findsOneWidget, reason: '截断也可「重试」');
  });

  testWidgets('只有思考没有正文的回合不留下空白', (WidgetTester tester) async {
    await pumpConversation(
      tester,
      'notemark_actions_reasoning_only_',
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.user,
          content: '只思考不回答',
          createdMs: 10,
        ),
        // 只有思考、没有正文：保留思考提示，但不再提供续写入口。
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '',
          reasoning: '想了很久，但一个字正文都没写。',
          model: 'gpt',
          createdMs: 20,
        ),
        const AssistantMessage(
          role: AssistantRole.system,
          content: '本轮只产出了思考，没有正文；思考与工具记录已保留。',
          createdMs: 30,
          isTruncationNotice: true,
        ),
      ],
    );

    expect(find.text('继续'), findsNothing, reason: '不应出现「继续」');
    expect(find.textContaining('只产出了思考'), findsWidgets);
  });

  testWidgets('报错的回合只显示「重试」', (WidgetTester tester) async {
    await pumpConversation(
      tester,
      'notemark_actions_error_',
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.user,
          content: '帮我查一下',
          createdMs: 10,
        ),
        const AssistantMessage(
          role: AssistantRole.system,
          content: '连接失败：401 Unauthorized',
          createdMs: 20,
          isErrorNotice: true,
        ),
      ],
    );

    expect(find.text('重试'), findsOneWidget, reason: '报错应可「重试」');
    expect(find.text('继续'), findsNothing, reason: '不应出现「继续」');
  });
}
