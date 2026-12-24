import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/settings/ai_settings_page.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;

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

/// 已装配的 AI 设置页环境：依赖与服务在测试结束时随临时目录释放。
class _AiPageHarness {
  _AiPageHarness({
    required this.dependencies,
    required this.service,
    required this.secure,
    required this.piAgentDir,
  });

  final AppDependencies dependencies;
  final AssistantService service;
  final _MemorySecureStorage secure;

  /// 本次装配用的 Pi 全局目录；重建服务时沿用它，才能读到同一份规则文件。
  final String piAgentDir;
}

/// 建一个测试专用的 Pi 全局目录，测试结束随临时目录释放。
String _createPiAgentDir() {
  final Directory directory = Directory.systemTemp.createTempSync(
    'notemark_ai_settings_pi_',
  );
  addTearDown(() {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录由系统清理。
    }
  });
  return directory.path;
}

void main() {
  Future<_AiPageHarness> pumpAiPage(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
    bool routed = false,
    AiSettingsTab initialTab = AiSettingsTab.models,
  }) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_ai_settings_',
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
    final _MemorySecureStorage secure = _MemorySecureStorage();
    // 系统提示词读写 Pi 全局规则文件：注入临时目录，避免落到真实用户主目录。
    final String piAgentDir = _createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: dependencies.paths,
      preferences: dependencies.assistantPreferences,
      secureStorage: secure,
      piGlobalAgentDir: piAgentDir,
    );

    // 跳转类断言用带路由的壳：图谱只渲染占位页，不装配整页依赖。
    final GoRouter? router = routed
        ? GoRouter(
            initialLocation: AppRoutes.settings,
            routes: <RouteBase>[
              GoRoute(
                path: AppRoutes.settings,
                builder: (BuildContext context, GoRouterState state) =>
                    Scaffold(body: AiSettingsPage(initialTab: initialTab)),
              ),
              GoRoute(
                path: AppRoutes.assistantMemoryGraph,
                builder: (BuildContext context, GoRouterState state) => Scaffold(
                  body: Text(
                    'memory-graph:${state.uri.queryParameters['projectId'] ?? ''}',
                  ),
                ),
              ),
            ],
          )
        : null;
    addTearDown(() => router?.dispose());

    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
          ...overrides,
        ],
        child: router == null
            ? MaterialApp(
                theme: NotemarkTheme.light(),
                home: Scaffold(body: AiSettingsPage(initialTab: initialTab)),
              )
            : MaterialApp.router(
                theme: NotemarkTheme.light(),
                routerConfig: router,
              ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    return _AiPageHarness(
      dependencies: dependencies,
      service: service,
      secure: secure,
      piAgentDir: piAgentDir,
    );
  }

  Future<void> settleAsync(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 等待 toast 的 2.6 秒定时器跑完，避免测试结束时仍有挂起的定时器。
  Future<void> drainToast(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('AI 设置：八个标签页存在并可切换', (WidgetTester tester) async {
    await pumpAiPage(tester);

    for (final String tab in <String>[
      '模型配置',
      '用量统计',
      '记忆图谱',
      'MCP 配置',
      'Skill 配置',
      'Pi 兼容',
      '项目指令',
      '内置函数',
    ]) {
      expect(find.text(tab), findsOneWidget, reason: '缺少标签页「$tab」');
    }
    expect(find.text('AI 配置'), findsOneWidget);
    expect(find.text('供应商 1'), findsNothing, reason: '默认档案按预设名显示');

    await tester.tap(find.text('用量统计'));
    await tester.pumpAndSettle();
    expect(find.text('Token 用量'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-usage-refresh')),
      findsOneWidget,
    );

    await tester.tap(find.text('项目指令'));
    await tester.pumpAndSettle();
    expect(find.textContaining('内容读写 Pi 全局规则文件'), findsOneWidget);
    expect(find.text('AI 配置'), findsNothing);

    await tester.tap(find.text('内置函数'));
    await tester.pumpAndSettle();
    expect(find.textContaining('关闭的工具不会发送给模型'), findsOneWidget);
    expect(find.textContaining('内容读写 Pi 全局规则文件'), findsNothing);

    await tester.tap(find.text('模型配置'));
    await tester.pumpAndSettle();
    expect(find.text('AI 配置'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：Pi 兼容标签页展示全局目录计数与扩展授权', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    final Directory agentDir = Directory(harness.piAgentDir);
    Directory(p.join(agentDir.path, 'extensions')).createSync(recursive: true);
    File(
      p.join(agentDir.path, 'extensions', 'demo.ts'),
    ).writeAsStringSync('// demo');
    Directory(
      p.join(agentDir.path, 'skills', 'demo'),
    ).createSync(recursive: true);
    File(p.join(agentDir.path, 'skills', 'demo', 'SKILL.md')).writeAsStringSync(
      '---\nname: demo-skill\ndescription: 演示技能\n---\n# Demo',
    );
    File(p.join(agentDir.path, 'AGENTS.md')).writeAsStringSync('# 全局规则');

    await tester.tap(find.text('Pi 兼容'));
    // 标签切换本身是一段过渡动画，等它结束再看目标页内容。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('兼容 Pi 全局目录'), findsOneWidget);
    // 开关默认关闭：先说明关闭时的行为，不列扩展。
    expect(find.textContaining('关闭时这些技能、MCP 服务与规则都不参与'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('pi-compat-switch')));
    await tester.pump();
    for (int round = 0; round < 20; round += 1) {
      if (find.text('Pi 全局扩展 · 已授权 0 / 1').evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    expect(find.text('技能 1'), findsOneWidget);
    expect(find.text('全局规则'), findsOneWidget);
    expect(find.text('Pi 全局扩展 · 已授权 0 / 1'), findsOneWidget);
    expect(find.textContaining('demo.ts'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('pi-compat-save')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：供应商列表渲染新会话默认并可切换', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      await harness.service.createProviderProfile(
        name: '供应商 A',
        makeActive: true,
      );
      await harness.service.createProviderProfile(name: '供应商 B');
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);

    final AiProviderProfile first = profiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '供应商 A',
    );
    final AiProviderProfile second = profiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '供应商 B',
    );
    expect(find.text('供应商 A'), findsOneWidget);
    expect(find.text('供应商 B'), findsOneWidget);
    expect(find.text('Chat Completions · 未选择模型'), findsWidgets);
    expect(
      find.descendant(
        of: find.byKey(ValueKey<String>('ai-provider-${first.id}')),
        matching: find.text('新会话默认'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('ai-provider-switch-${second.id}')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(ValueKey<String>('ai-provider-switch-${second.id}')),
    );
    await settleAsync(tester);

    expect(
      find.descendant(
        of: find.byKey(ValueKey<String>('ai-provider-${second.id}')),
        matching: find.text('新会话默认'),
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey<String>('ai-provider-switch-${first.id}')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：点击供应商行进入编辑页并可取消返回', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);

    final AiProviderProfile profile = profiles.first;
    await tester.tap(find.byKey(ValueKey<String>('ai-provider-${profile.id}')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );
    expect(find.text('服务地址'), findsOneWidget);
    expect(find.text('模型'), findsOneWidget);
    expect(find.text('上下文窗口'), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('provider-name')), findsOneWidget);
    // 系统提示词已从供应商编辑页移除，只在项目指令里编辑。
    expect(
      find.byKey(const ValueKey<String>('provider-instructions-entry')),
      findsNothing,
    );

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    expect(find.text('AI 配置'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：系统提示词不在供应商编辑页，保存供应商不覆盖系统提示词', (
    WidgetTester tester,
  ) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    // 先写入一份自定义系统提示词，随后保存供应商不应改动它。
    await tester.runAsync(() => harness.service.saveInstructions('固定提示词'));
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);

    await tester.tap(
      find.byKey(ValueKey<String>('ai-provider-${profiles.first.id}')),
    );
    await tester.pumpAndSettle();

    // 编辑页不再提供系统提示词入口或二级页面。
    expect(
      find.byKey(const ValueKey<String>('provider-instructions-entry')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey<String>('ai-provider-instructions-page')),
      findsNothing,
    );

    // 默认档案的地址与模型为空，保存前补齐必填项。
    final Finder baseField = find.byKey(
      const ValueKey<String>('provider-base-url'),
    );
    await tester.ensureVisible(baseField);
    await tester.pumpAndSettle();
    await tester.enterText(baseField, 'https://example.test/v1');
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model')),
      'demo-model',
    );
    await tester.pump();

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('AI 配置'), findsOneWidget);
    final String saved = (await tester.runAsync(
      () => harness.service.loadInstructions(),
    ))!;
    expect(saved, '固定提示词', reason: '保存供应商不应覆盖全局系统提示词');
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：模型配置头部按钮可用，新建配置保存后成为当前使用', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);

    final OutlinedButton importButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('ai-profiles-import')),
    );
    final OutlinedButton exportButton = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('ai-profiles-export')),
    );
    expect(importButton.onPressed, isNotNull);
    expect(exportButton.onPressed, isNotNull);

    await tester.tap(find.byKey(const ValueKey<String>('ai-profiles-new')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );
    expect(find.text('新建供应商'), findsOneWidget);
    // 新建档案的建议名按列表序号生成。
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey<String>('provider-name')),
          )
          .controller
          ?.text,
      '供应商 2',
    );

    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-base-url')),
      'https://example.test/v1',
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model')),
      'demo-model',
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('AI 配置'), findsOneWidget);
    expect(find.text('供应商 2'), findsOneWidget);
    expect(find.text('Chat Completions · demo-model'), findsOneWidget);

    late List<AiProviderProfile> savedProfiles;
    late String activeId;
    await tester.runAsync(() async {
      savedProfiles = await harness.service.loadProviderProfiles();
      activeId = await harness.service.activeProviderId();
    });
    final AiProviderProfile created = savedProfiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '供应商 2',
    );
    expect(created.config.model, 'demo-model');
    expect(created.config.baseUrl, 'https://example.test/v1');
    expect(activeId, created.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：供应商编辑页删除配置需二次确认，删除后回列表并清除密钥', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      await harness.service.createProviderProfile(
        name: '供应商 A',
        makeActive: true,
      );
      await harness.service.createProviderProfile(
        name: '供应商 B',
        config: const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://b.test/v1',
          model: 'b-model',
          apiKey: 'sk-b',
        ),
      );
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);

    final AiProviderProfile removed = profiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '供应商 B',
    );
    expect(harness.secure.values['ai.apiKey.${removed.id}'], 'sk-b');

    await tester.tap(find.byKey(ValueKey<String>('ai-provider-${removed.id}')));
    await tester.pumpAndSettle();

    final Finder deleteButton = find.byKey(
      const ValueKey<String>('ai-provider-delete'),
    );
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    expect(deleteButton, findsOneWidget);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();

    expect(find.text('删除这个供应商配置？'), findsOneWidget);
    expect(find.textContaining('密钥无法恢复'), findsOneWidget);

    // 先取消：配置保留，编辑页仍在。
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextButton, '取消'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );

    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, '删除'),
      ),
    );
    await settleAsync(tester);
    await drainToast(tester);

    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsNothing,
      reason: '删除后回到 AI 配置列表',
    );
    expect(find.text('AI 配置'), findsOneWidget);
    expect(find.text('供应商 B'), findsNothing);
    expect(
      harness.secure.values.containsKey('ai.apiKey.${removed.id}'),
      isFalse,
      reason: '删除档案同时删除它的密钥',
    );
    late List<AiProviderProfile> remaining;
    await tester.runAsync(() async {
      remaining = await harness.service.loadProviderProfiles();
    });
    expect(
      remaining.map((AiProviderProfile profile) => profile.effectiveName),
      isNot(contains('供应商 B')),
    );
    expect(remaining, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：只剩一个供应商配置时「删除配置」禁用并提示至少保留一个', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);
    expect(profiles, hasLength(1));

    await tester.tap(
      find.byKey(ValueKey<String>('ai-provider-${profiles.single.id}')),
    );
    await tester.pumpAndSettle();

    final Finder deleteButton = find.byKey(
      const ValueKey<String>('ai-provider-delete'),
    );
    await tester.ensureVisible(deleteButton);
    await tester.pumpAndSettle();
    expect(deleteButton, findsOneWidget);
    expect(
      tester.widget<OutlinedButton>(deleteButton).onPressed,
      isNull,
      reason: '不允许删除最后一个档案',
    );
    expect(find.byTooltip('至少保留一个供应商配置'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();
    late List<AiProviderProfile> remaining;
    await tester.runAsync(() async {
      remaining = await harness.service.loadProviderProfiles();
    });
    expect(remaining, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：可按初始标签直接定位到记忆图谱', (WidgetTester tester) async {
    await pumpAiPage(tester, initialTab: AiSettingsTab.memory);

    expect(find.text('AI 记忆图谱'), findsOneWidget, reason: '首帧即停在记忆图谱标签');
    expect(
      find.byKey(const ValueKey<String>('ai-memory-graph-open')),
      findsOneWidget,
      reason: '无需先点标签就能看到记忆图谱入口',
    );
  });

  testWidgets('AI 设置：记忆图谱标签页可进入 AI 记忆图谱路由', (WidgetTester tester) async {
    await pumpAiPage(tester, routed: true);

    await tester.tap(find.text('记忆图谱'));
    await tester.pumpAndSettle();
    await settleAsync(tester);
    await tester.pumpAndSettle();

    final Finder openButton = find.byKey(
      const ValueKey<String>('ai-memory-graph-open'),
    );
    await tester.ensureVisible(openButton);
    await tester.pumpAndSettle();
    expect(find.text('打开 AI 记忆图谱'), findsOneWidget);
    expect(
      tester.widget<OutlinedButton>(openButton).onPressed,
      isNotNull,
      reason: '有数据空间时入口可用',
    );

    await tester.tap(openButton);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('memory-graph:'),
      findsOneWidget,
      reason: '跳转到记忆图谱路由',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：没有数据空间时记忆图谱入口禁用并就近说明', (WidgetTester tester) async {
    await pumpAiPage(
      tester,
      routed: true,
      overrides: <Override>[activeSpaceProvider.overrideWithValue(null)],
    );

    await tester.tap(find.text('记忆图谱'));
    await tester.pumpAndSettle();

    final Finder openButton = find.byKey(
      const ValueKey<String>('ai-memory-graph-open'),
    );
    await tester.ensureVisible(openButton);
    await tester.pumpAndSettle();
    expect(
      tester.widget<OutlinedButton>(openButton).onPressed,
      isNull,
      reason: '没有数据空间时置灰',
    );
    expect(find.textContaining('当前没有可用的数据空间'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  /// 走真实页面新建一条供应商配置：名称/地址/模型/密钥后保存并回到列表。
  Future<void> createProfileThroughUi(
    WidgetTester tester,
    _AiPageHarness harness, {
    required String name,
    required String baseUrl,
    required String model,
    required String apiKey,
  }) async {
    await tester.tap(find.byKey(const ValueKey<String>('ai-profiles-new')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-name')),
      name,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-base-url')),
      baseUrl,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-model')),
      model,
    );
    await tester.enterText(
      find.byKey(const ValueKey<String>('provider-api-key')),
      apiKey,
    );
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await settleAsync(tester);
    await drainToast(tester);
    expect(find.text('AI 配置'), findsOneWidget, reason: '保存后回到配置列表');
  }

  testWidgets('AI 设置：可保存多个自定义供应商，各自独立密钥并可切换', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);

    await createProfileThroughUi(
      tester,
      harness,
      name: '自定义一',
      baseUrl: 'https://one.test/v1',
      model: 'model-one',
      apiKey: 'key-one',
    );
    await createProfileThroughUi(
      tester,
      harness,
      name: '自定义二',
      baseUrl: 'https://two.test/v1',
      model: 'model-two',
      apiKey: 'key-two',
    );

    expect(find.text('自定义一'), findsOneWidget);
    expect(find.text('自定义二'), findsOneWidget);
    expect(find.text('Chat Completions · model-one'), findsOneWidget);
    expect(find.text('Chat Completions · model-two'), findsOneWidget);

    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      profiles = await harness.service.loadProviderProfiles();
    });
    final AiProviderProfile one = profiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '自定义一',
    );
    final AiProviderProfile two = profiles.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '自定义二',
    );
    expect(one.id, isNot(two.id), reason: '多条自定义供应商各有稳定 id');
    expect(harness.secure.values['ai.apiKey.${one.id}'], 'key-one');
    expect(harness.secure.values['ai.apiKey.${two.id}'], 'key-two');
    expect(
      harness.secure.values['ai.provider.baseUrl.${one.id}'],
      'https://one.test/v1',
    );
    expect(
      harness.secure.values['ai.provider.baseUrl.${two.id}'],
      'https://two.test/v1',
    );

    await tester.tap(
      find.byKey(ValueKey<String>('ai-provider-switch-${one.id}')),
    );
    await settleAsync(tester);
    late String activeId;
    await tester.runAsync(() async {
      activeId = await harness.service.activeProviderId();
    });
    expect(activeId, one.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：可把现有供应商复制成新的配置', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    await createProfileThroughUi(
      tester,
      harness,
      name: '自定义一',
      baseUrl: 'https://one.test/v1',
      model: 'model-one',
      apiKey: 'key-one',
    );
    late List<AiProviderProfile> before;
    await tester.runAsync(() async {
      before = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);
    final AiProviderProfile source = before.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '自定义一',
    );

    await tester.tap(
      find.byKey(ValueKey<String>('ai-provider-duplicate-${source.id}')),
    );
    await settleAsync(tester);
    await settleAsync(tester);
    await drainToast(tester);

    expect(find.text('自定义一 副本'), findsOneWidget);
    late List<AiProviderProfile> after;
    await tester.runAsync(() async {
      after = await harness.service.loadProviderProfiles();
    });
    final AiProviderProfile copy = after.firstWhere(
      (AiProviderProfile profile) => profile.effectiveName == '自定义一 副本',
    );
    expect(copy.id, isNot(source.id));
    expect(copy.config.model, 'model-one');
    expect(copy.config.baseUrl, 'https://one.test/v1');
    expect(
      harness.secure.values['ai.apiKey.${copy.id}'],
      'key-one',
      reason: '复制出的配置带自己的密钥副本',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：再次进入直接用已读档案渲染首帧，首帧无加载态', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);
    expect(profiles, hasLength(1));
    expect(
      harness.service.cachedProviderProfiles,
      isNotNull,
      reason: '首次进入后进程内已有档案快照',
    );

    // 换一棵全新的组件树重新挂载，模拟关闭设置后再从设置进入 AI。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(harness.dependencies),
          assistantServiceProvider.overrideWithValue(harness.service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    // 首帧（真实 I/O 尚未完成）就必须是真实卡片，没有骨架、没有转圈。
    await tester.pump();
    expect(
      find.byType(NotemarkSkeleton),
      findsNothing,
      reason: '已有档案快照时首帧直接渲染列表',
    );
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      find.byKey(ValueKey<String>('ai-provider-${profiles.first.id}')),
      findsOneWidget,
    );
    expect(find.text('AI 配置'), findsOneWidget);
    await settleAsync(tester);
    expect(
      find.byKey(ValueKey<String>('ai-provider-${profiles.first.id}')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：首次读档的骨架行与真实卡片同一版式，行距一致', (WidgetTester tester) async {
    // 档案已存盘但服务尚未读进内存：冷启动后第一次进入 AI 分区。
    final _AiPageHarness cold = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      await cold.service.createProviderProfile(name: '供应商 A', makeActive: true);
      await cold.service.createProviderProfile(name: '供应商 B');
      profiles = await cold.service.loadProviderProfiles();
    });
    await settleAsync(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    // 未读档的服务实例，且偏好读取先挂起，让骨架帧稳定可断言。
    final _SlowPreferences slow = _SlowPreferences(
      cold.dependencies.assistantPreferences!,
    );
    final AssistantService fresh = AssistantService(
      paths: cold.dependencies.paths,
      preferences: slow,
      secureStorage: cold.secure,
      piGlobalAgentDir: cold.piAgentDir,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(cold.dependencies),
          assistantServiceProvider.overrideWithValue(fresh),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    await tester.pump();
    final Finder skeletonCards = find.byType(NotemarkSkeleton);
    expect(skeletonCards, findsWidgets, reason: '未读档时先显示骨架');
    // 骨架第一块是 32px 的图标块，与真实卡片的图标块同尺寸同位置。
    final Rect firstSkeletonTile = tester.getRect(skeletonCards.first);
    expect(firstSkeletonTile.size, const ui.Size(32, 32));
    // 三行骨架的垂直间距：换成真实卡片后行距必须一致，否则下方会跳。
    final double skeletonPitch =
        tester.getRect(skeletonCards.at(6)).top -
        tester.getRect(skeletonCards.first).top;

    // 放行读档，等骨架换成真实卡片。
    slow.release();
    for (int attempt = 0; attempt < 30; attempt += 1) {
      if (find.byType(NotemarkSkeleton).evaluate().isEmpty) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      find.byType(NotemarkSkeleton),
      findsNothing,
      reason: '读档完成后骨架换成真实卡片',
    );

    final List<Rect> cardRects = <Rect>[
      for (final AiProviderProfile profile in profiles)
        tester.getRect(
          find.byKey(ValueKey<String>('ai-provider-${profile.id}')),
        ),
    ];
    expect(cardRects, hasLength(profiles.length));
    final double cardPitch = cardRects[1].top - cardRects[0].top;
    expect(
      skeletonPitch,
      closeTo(cardPitch, 0.5),
      reason: '骨架行距与真实卡片行距一致，加载完成时列表不位移',
    );
    // 骨架图标块落在真实卡片图标块的纵向范围内。
    final Rect firstCardTile = tester.getRect(
      find.descendant(
        of: find.byKey(ValueKey<String>('ai-provider-${profiles.first.id}')),
        matching: find.byType(NotemarkIconTile),
      ),
    );
    expect(
      firstSkeletonTile.top,
      closeTo(firstCardTile.top, 1.5),
      reason: '骨架图标块与真实卡片图标块纵向对齐',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 设置：预热后进入首帧即真实内容，偏好入口可用且无加载态', (WidgetTester tester) async {
    final _AiPageHarness harness = await pumpAiPage(tester);
    late List<AiProviderProfile> profiles;
    await tester.runAsync(() async {
      // 模拟打开设置时预热：档案、当前配置与提示词一次性读进内存。
      await harness.service.prefetchSettings();
      profiles = await harness.service.loadProviderProfiles();
    });
    await settleAsync(tester);
    expect(harness.service.cachedProviderProfiles, isNotNull);
    expect(harness.service.cachedActiveConfig, isNotNull);
    expect(harness.service.cachedInstructions, isNotNull);

    // 换一棵全新的组件树重新挂载，模拟从外观分区切到 AI 分区的那一帧。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          appDependenciesProvider.overrideWithValue(harness.dependencies),
          assistantServiceProvider.overrideWithValue(harness.service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: const Scaffold(body: AiSettingsPage()),
        ),
      ),
    );
    // 首帧（设置流尚未发值）就必须用缓存渲染：无骨架、无转圈、偏好入口可点。
    await tester.pump();
    expect(find.byType(NotemarkSkeleton), findsNothing, reason: '预热后首帧不出现骨架');
    expect(
      find.byType(CircularProgressIndicator),
      findsNothing,
      reason: '预热后首帧不出现转圈',
    );
    expect(
      find.byKey(ValueKey<String>('ai-provider-${profiles.first.id}')),
      findsOneWidget,
    );
    final OutlinedButton preferences = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('ai-preferences-open')),
    );
    final OutlinedButton permissions = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey<String>('ai-permissions-open')),
    );
    expect(preferences.onPressed, isNotNull, reason: '缓存配置可用，偏好入口首帧即可点');
    expect(permissions.onPressed, isNotNull);
    await settleAsync(tester);
    expect(tester.takeException(), isNull);
  });
}

/// 偏好读取先挂起的包装：让首帧骨架稳定可见，便于断言加载态与真实版式一致。
///
/// 不放定时器：读取返回未完成的 Future，测试结束后随组件树一起丢弃，不会留下
/// 挂起的 Timer 影响其它用例。
class _SlowPreferences implements AssistantPreferencesPort {
  _SlowPreferences(this._inner);

  final AssistantPreferencesPort _inner;

  final Completer<void> _gate = Completer<void>();

  /// 放行读取，让服务把档案读进内存。
  void release() {
    if (!_gate.isCompleted) _gate.complete();
  }

  @override
  Future<String?> read(String key) async {
    await _gate.future;
    return _inner.read(key);
  }

  @override
  Future<void> write(String key, String value) async {
    await _gate.future;
    return _inner.write(key, value);
  }

  @override
  Future<void> delete(String key) async {
    await _gate.future;
    return _inner.delete(key);
  }
}
