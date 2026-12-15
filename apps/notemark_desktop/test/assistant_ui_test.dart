import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show DropRegion;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/app/app_text_scale.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_team_conversation_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_user_question_dialog.dart';
import 'package:notemark_desktop/features/settings/settings_page.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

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

/// 输入胶囊的稳定锚点：卡片宽度按内容区收敛并居中，几何断言按它定位。
const ValueKey<String> _composerCapsuleKey = ValueKey<String>(
  'assistant-composer-capsule',
);

void main() {
  testWidgets('AI 对话页渲染会话标签条、空态与圆角输入区', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_ui_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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

    // 会话标题条已取消：对话页顶部不再重复会话名，导出入口一并移除。
    expect(find.byTooltip('导出会话'), findsNothing);
    expect(find.byTooltip('新会话'), findsNothing);
    // 工作目录入口只保留在左侧导航；对话页顶部与输入框内不再重复。
    expect(find.byTooltip('工作目录'), findsNothing);
    expect(find.byTooltip('工作空间'), findsNothing);
    // 会话名只出现在左侧导航里，顶部不再重复一份。
    expect(find.text('新对话'), findsNothing);
    expect(find.text('探索未至之境'), findsOneWidget);
    expect(find.text('从一个想法开始'), findsNothing);
    expect(find.text('随心输入，/ 唤起命令'), findsOneWidget);
    expect(find.text('笔记与文档'), findsNothing);
    expect(find.text('待办与计划'), findsNothing);
    expect(find.text('项目与代码'), findsNothing);
    expect(find.text('搜索与问答'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('连接器'), findsNothing);
    expect(find.text('MCP 服务'), findsNothing);
    // 活动栏默认收起：其中的「后台任务」区块不占正文，展开后才出现。
    expect(find.text('后台任务'), findsNothing);
    // 待确认提案功能已移除：工具栏与右侧活动栏都不再有入口。
    expect(find.byTooltip('待确认提案'), findsNothing);
    expect(find.text('待确认提案'), findsNothing);
    expect(find.text('变更'), findsNothing);
  });

  testWidgets('输入区是居中悬浮胶囊，正文底部带渐进渐隐', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1600, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_capsule_',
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(body: AssistantPage(showConversationList: false)),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 胶囊：一块实心填充加极大圆角，不描边也不投影。
    final Finder capsule = find.byKey(_composerCapsuleKey);
    expect(capsule, findsOneWidget);
    final Container capsuleBox = tester.widget<Container>(capsule);
    final BoxDecoration decoration = capsuleBox.decoration! as BoxDecoration;
    expect(
      decoration.borderRadius,
      BorderRadius.circular(AppRadius.capsule),
      reason: '输入条用极大圆角构成胶囊，而非普通输入框',
    );
    expect(decoration.border, isNull, reason: '胶囊不描边：层次只靠填充色与画布的明度差');
    expect(decoration.boxShadow, isNull, reason: '胶囊不投影：避免与正文之间出现硬边阴影');
    expect(capsuleBox.clipBehavior, Clip.antiAlias);

    // 宽度按内容区收敛并居中：两侧留白相等，且不拉成通栏。
    final Rect capsuleRect = tester.getRect(capsule);
    expect(
      capsuleRect.width,
      lessThanOrEqualTo(AppLayout.assistantComposer + 1),
      reason: '超宽窗口下卡片不再铺满整行',
    );
    final Rect pageRect = tester.getRect(find.byType(AssistantPage));
    expect(
      capsuleRect.center.dx,
      closeTo(pageRect.center.dx, 1),
      reason: '卡片居中',
    );

    // 左侧「+」无底色，与右侧发送分列卡片两端。
    final Rect plusRect = tester.getRect(find.byTooltip('添加附件'));
    expect(plusRect.width, closeTo(plusRect.height, 0.5), reason: '方形热区');
    expect(plusRect.left, greaterThanOrEqualTo(capsuleRect.left));
    final Rect sendRect = tester.getRect(find.byTooltip('发送'));
    expect(sendRect.center.dx, greaterThan(plusRect.center.dx));

    // 空输入时发送按钮只留一枚无底色的箭头，不抢注意力。
    final AnimatedContainer sendSurface = tester.widget<AnimatedContainer>(
      find
          .descendant(
            of: find.byTooltip('发送'),
            matching: find.byType(AnimatedContainer),
          )
          .first,
    );
    expect(
      (sendSurface.decoration! as BoxDecoration).color,
      Colors.transparent,
      reason: '空输入时发送按钮不填底色',
    );

    // 模型入口是纯文字名加一枚下拉箭头，不给标签加底色或描边。
    final Finder modelPill = find.byTooltip('模型与推理档位');
    expect(
      find.descendant(
        of: modelPill,
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is LucideIcon && widget.name == 'chevron-down',
        ),
      ),
      findsOneWidget,
      reason: '模型标签后跟下拉箭头',
    );

    // 单行胶囊：「+」、占位输入、模型下拉、发送同处一行，四者纵向重叠。
    for (final Finder part in <Finder>[
      find.byType(TextField),
      modelPill,
      find.byTooltip('发送'),
    ]) {
      expect(
        find.ancestor(of: part, matching: find.byKey(_composerCapsuleKey)),
        findsOneWidget,
        reason: '胶囊内应同时包含占位输入、模型下拉与发送',
      );
    }
    final Rect inputRect = tester.getRect(find.byType(TextField));
    final Rect modelRect = tester.getRect(modelPill);
    // 单行判据：四者纵向范围互相重叠，且自左向右排列。
    for (final Rect part in <Rect>[inputRect, modelRect, sendRect, plusRect]) {
      expect(
        part.center.dy,
        inInclusiveRange(capsuleRect.top, capsuleRect.bottom),
        reason: '每个控件都落在胶囊内',
      );
    }
    expect(inputRect.top, lessThan(modelRect.bottom));
    expect(modelRect.top, lessThan(inputRect.bottom));
    expect(modelRect.top, lessThan(sendRect.bottom));
    expect(inputRect.left, greaterThan(plusRect.right));
    expect(modelRect.left, greaterThan(inputRect.right));
    expect(sendRect.left, greaterThan(modelRect.right));
    // 胶囊高度贴近单行高度：不是纵向堆叠的多行卡片。
    expect(
      capsuleRect.height,
      lessThan(AppControlHeight.large * 2),
      reason: '单行胶囊高度应远小于两行控件高度之和',
    );

    // 权限入口仍在，且移到卡片下方、居中。
    final Finder permissionChip = find.byKey(
      const ValueKey<String>('assistant-permission-chip'),
    );
    expect(permissionChip, findsOneWidget);
    expect(
      tester.getRect(permissionChip).top,
      greaterThan(capsuleRect.bottom),
      reason: '权限入口不再挤占胶囊内的正文宽度',
    );
    expect(
      find.ancestor(
        of: permissionChip,
        matching: find.byKey(_composerCapsuleKey),
      ),
      findsNothing,
    );

    // 卡片下方不再有免责说明行：只保留权限入口与（可选的）状态行。
    expect(
      find.byKey(const ValueKey<String>('assistant-composer-disclaimer')),
      findsNothing,
    );
    expect(find.textContaining('AI 生成内容可能不准确'), findsNothing);

    // 正文滚动区覆盖了一层渐隐遮罩，遮罩带贴底；空态滚动区同样应带遮罩。
    final Finder fade = find.byType(NotemarkContentFade);
    expect(fade, findsOneWidget);
    expect(
      tester.widget<NotemarkContentFade>(fade).edge,
      NotemarkFadeEdge.bottom,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入胶囊在深色主题下仍有可见的填充底色', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_capsule_dark_',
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: NotemarkTheme.dark(),
          home: const Scaffold(
            body: AssistantPage(showConversationList: false),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Container capsuleBox = tester.widget<Container>(
      find.byKey(_composerCapsuleKey),
    );
    final BoxDecoration decoration = capsuleBox.decoration! as BoxDecoration;
    final ColorScheme scheme = NotemarkTheme.dark().colorScheme;
    // 不描边也不投影，卡片只能靠填充色与画布拉开层次：必须比画布亮。
    expect(
      decoration.color,
      isNot(scheme.surfaceContainerLowest),
      reason: '深色下用极淡前景叠层把卡片从画布上提起来',
    );
    expect(
      decoration.color!.computeLuminance(),
      greaterThan(scheme.surfaceContainerLowest.computeLuminance()),
      reason: '卡片比画布更亮，层次方向正确',
    );
    expect(decoration.border, isNull);
    expect(decoration.boxShadow, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('消息滚动区底部留出渐隐带高度的内边距', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_fade_list_',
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
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    await tester.runAsync(() async {
      final AssistantConversation conversation = await service
          .createConversation(
            space.id,
            id: 'conversation-fade',
            nowMs: 1,
            title: '渐隐测试',
          );
      await service.append(
        space.id,
        conversation.id,
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '正文内容，用于验证滚动区底部的渐隐与内边距。',
          createdMs: 2,
        ),
        nowMs: 2,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: AssistantPage(
              conversationId: 'conversation-fade',
              showConversationList: false,
            ),
          ),
        ),
      ),
    );
    for (int round = 0; round < 40; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find
          .byKey(const ValueKey<String>('assistant-message-list'))
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }
    final CustomScrollView view = tester.widget<CustomScrollView>(
      find.byKey(const ValueKey<String>('assistant-message-list')),
    );
    final SliverPadding padding = view.slivers
        .whereType<SliverPadding>()
        .first;
    expect(
      (padding.padding as EdgeInsets).bottom,
      AppSpacing.xl,
      reason: '主页面底部是内联的工作清单与输入区，只留一小段呼吸距离，不留大片空白',
    );
    expect(find.byType(NotemarkContentFade), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AGENT 历史消息展示工具、MCP、技能与子代理调用', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_tools_ui_',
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
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    final AssistantConversation conversation = (await tester.runAsync(
      () => service.createConversation(
        space.id,
        id: 'conversation-tools',
        nowMs: 1,
      ),
    ))!;
    await tester.runAsync(() async {
      await service.append(
        space.id,
        conversation.id,
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: '已检索并整理结果。',
          reasoning: '先看资料，再确认外部能力。',
          model: 'fixture',
          createdMs: 1,
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(
              id: 'call-search',
              name: 'search_library',
              argumentsJson: '{"query":"鹦鹉"}',
            ),
            AssistantToolCall(
              id: 'call-mcp',
              name: 'mcp.github__search',
              argumentsJson: '{"query":"pelican"}',
            ),
            AssistantToolCall(
              id: 'call-sub',
              name: 'sub_agent',
              argumentsJson: '{"action":"run","task":"检查项目文件"}',
            ),
            AssistantToolCall(
              id: 'call-skill',
              name: 'skill',
              argumentsJson: '{"name":"markdown"}',
            ),
          ],
        ),
        nowMs: 1,
      );
      for (final ({String id, String name, String result}) item
          in <({String id, String name, String result})>[
            (id: 'call-search', name: 'search_library', result: '在知识库找到 1 条结果'),
            (id: 'call-mcp', name: 'mcp.github__search', result: 'MCP 结果'),
            (id: 'call-sub', name: 'sub_agent', result: '子代理已完成'),
            (
              id: 'call-skill',
              name: 'skill',
              result: List.filled(120, '技能正文').join('\n'),
            ),
          ]) {
        await service.append(
          space.id,
          conversation.id,
          AssistantMessage(
            role: AssistantRole.tool,
            content: item.result,
            toolCallId: item.id,
            toolName: item.name,
            createdMs: 2,
          ),
          nowMs: 2,
        );
      }
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: Scaffold(body: AssistantPage())),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    expect(find.text('已检索并整理结果。'), findsOneWidget);
    // 思考在正文之前、工具在正文之后：两个分析块夹着正文，历史默认折叠。
    expect(find.text('已思考'), findsOneWidget);
    expect(find.text('已调用工具'), findsOneWidget);
    expect(find.textContaining('思考 · '), findsNothing);
    await tester.tap(find.text('已调用工具'));
    await tester.pumpAndSettle();

    // 展开后每步一行「动作名 · 摘要」：未映射的宿主工具保留原始工具名。
    expect(find.textContaining('search_library'), findsWidgets);
    expect(find.textContaining('mcp.github__search'), findsWidgets);
    expect(find.textContaining('sub_agent'), findsWidgets);
    expect(find.textContaining('skill'), findsWidgets);

    // 思考行原位展开全文；工具行原位展开参数与结果。
    await tester.tap(find.text('已思考'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('思考 · '));
    await tester.pumpAndSettle();
    expect(find.text('先看资料，再确认外部能力。'), findsOneWidget);

    await tester.tap(find.textContaining('skill'));
    await tester.pumpAndSettle();
    expect(find.text('参数'), findsOneWidget);
    expect(find.textContaining('技能正文'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AI 对话页展示会话索引并可收起', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_list_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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
    final SpaceRegistryDocument document = await dependencies.registry.load();
    final String spaceId = document.activeSpace!.id;
    await service.createConversation(spaceId, id: 'conversation-1', nowMs: 1);
    await service.rename(spaceId, 'conversation-1', '接口评审', nowMs: 2);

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

    expect(find.text('会话索引'), findsOneWidget);
    // 会话名一处：索引行；顶部标题条已取消，不再重复。
    expect(find.text('接口评审'), findsOneWidget);
    expect(find.text('暂无会话'), findsNothing);
    expect(find.text('01'), findsNWidgets(2));

    // 会话索引可见性由页面参数决定，顶部工具栏已移除，不再有开关按钮。
    expect(find.byTooltip('隐藏会话列表'), findsNothing);
    expect(find.byTooltip('显示会话列表'), findsNothing);
  });

  testWidgets('AI 空态左对齐文本列，composer 独立成框并保留权限与模型入口', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_composer_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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

    // 空态：大字标语在正文区域居中，旧说明列表已移除。
    final Finder title = find.text('探索未至之境');
    expect(title, findsOneWidget);
    final Offset titleCenter = tester.getCenter(title);
    expect(titleCenter.dx, closeTo(800, 40));
    expect(find.text('从一个想法开始'), findsNothing);
    expect(find.text('笔记与文档'), findsNothing);
    expect(find.text('开始一段新对话'), findsNothing);

    // composer：工作空间条 + 输入区 + 权限标签 + 模型 pill + 发送。
    expect(find.text('随心输入，/ 唤起命令'), findsOneWidget);
    expect(find.byTooltip('执行权限 · 只读'), findsOneWidget);
    expect(find.byTooltip('模型与推理档位'), findsOneWidget);
    expect(find.byTooltip('添加附件'), findsOneWidget);
    expect(find.byTooltip('发送'), findsOneWidget);

    // 模型胶囊可展开思考档位弹层，再次点击收起。
    expect(
      find.byKey(const ValueKey<String>('assistant-model-menu-trigger')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsNothing,
    );
    // 点空白处收起，且浮层不遮挡下层页面。
    await tester.tap(find.byTooltip('模型与推理档位'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(40, 40));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('assistant-reasoning-slider')),
      findsNothing,
    );
    // 空态下活动栏默认收起，只在内容右上缘留一枚贴边徽标。
    expect(find.byTooltip('更多'), findsNothing);
    expect(find.text('AGENT 状态'), findsNothing);
    expect(find.byTooltip('显示侧栏'), findsOneWidget);

    await tester.tap(find.byTooltip('显示侧栏'));
    await tester.pump();
    expect(find.text('AGENT 状态'), findsOneWidget);
    // 工作清单已移到输入框内联任务条，不再出现在侧栏浮层。
    expect(find.text('目标与工作清单'), findsNothing);
    expect(find.text('原始报文'), findsOneWidget);
    // 子代理没有运行记录时不伪造状态行，入口收在「后台任务」区块的查看按钮上。
    expect(find.text('子代理'), findsNothing);
    expect(find.text('查看'), findsWidgets);
    expect(find.text('AI 设置'), findsNothing);
  });

  testWidgets('活动栏为浮层：默认收起，贴边徽标可展开与关闭', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_sidebar_entry_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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

    // 1100 逻辑宽时右栏默认收起，入口只剩工具栏的侧栏开关。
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

    // 活动栏默认收起；浮层不占布局宽度，收起时只有一枚贴边徽标。
    expect(find.text('AGENT 状态'), findsNothing);
    expect(find.byTooltip('显示侧栏'), findsOneWidget);

    await tester.tap(find.byTooltip('显示侧栏'));
    await tester.pump();
    expect(find.text('AGENT 状态'), findsOneWidget);

    // 团队协作只有一处：未加入团队时以「团队协作」入口呈现，没有第二处同名入口。
    expect(find.text('团队协作'), findsOneWidget);
    expect(find.text('创建团队'), findsNothing);

    // 指针移出浮层后延迟收起：浮层内容消失、贴边徽标重新出现。
    final TestGesture mouse = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: tester.getCenter(find.text('AGENT 状态')));
    await tester.pump();
    await mouse.moveTo(const Offset(20, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('AGENT 状态'), findsNothing);
    expect(find.byTooltip('显示侧栏'), findsOneWidget);
  });

  testWidgets('悬停徽标后鼠标快速移走，浮层不会停在屏幕上', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_sidebar_race_',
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

    expect(find.text('AGENT 状态'), findsNothing);
    final Finder badge = find.byTooltip('显示侧栏');
    expect(badge, findsOneWidget);

    final TestGesture mouse = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    // hover 徽标打开浮层，浮层要下一帧才 mount；在这之前鼠标已快速移走，
    // 浮层的 MouseRegion 收不到 onEnter，也就不会有 onExit 触发收起。
    await mouse.moveTo(tester.getCenter(badge));
    await mouse.moveTo(const Offset(20, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.text('AGENT 状态'),
      findsNothing,
      reason: '指针从未进入浮层时，打开时的兜底定时器也要把它收起',
    );
    expect(find.byTooltip('显示侧栏'), findsOneWidget);
    await mouse.removePointer();
  });

  testWidgets('悬停徽标后鼠标停留，浮层保持展开不被兜底误收', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(1100, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_sidebar_hover_stay_',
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

    final TestGesture mouse = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    // hover 徽标打开浮层后停在原地：浮层 mount 后收到 onEnter，取消兜底。
    await mouse.moveTo(tester.getCenter(find.byTooltip('显示侧栏')));
    await tester.pump();
    await mouse.moveTo(tester.getCenter(find.text('AGENT 状态')));
    await tester.pump();
    // 越过兜底时长（200ms）后浮层仍应在。
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.text('AGENT 状态'),
      findsOneWidget,
      reason: '指针停在浮层内，兜底定时器应被 onEnter 取消',
    );
    await mouse.removePointer();
  });

  testWidgets('窄窗下活动栏不可用时徽标也不显示，放大后行为一致', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(500, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_sidebar_narrow_window_',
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

    // 500 逻辑宽：面板不可用，徽标也不该出现，避免留下「可展开」的错觉。
    expect(find.text('AGENT 状态'), findsNothing);
    expect(find.byTooltip('显示侧栏'), findsNothing);

    // 放大到阈值以上：同一份状态直接显示徽标，点击可正常展开面板。
    tester.view.physicalSize = const ui.Size(1100, 820);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byTooltip('显示侧栏'), findsOneWidget);
    await tester.tap(find.byTooltip('显示侧栏'));
    await tester.pump();
    expect(find.text('AGENT 状态'), findsOneWidget);
  });

  testWidgets('活动栏浮层与贴边徽标都和消息滚动条保持距离', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_sidebar_scrollbar_',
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
    await tester.runAsync(
      () => service.saveConfig(
        const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.invalid/v1',
          model: 'test-model',
        ),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(body: AssistantPage(showConversationList: false)),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Rect page = tester.getRect(find.byType(AssistantPage));

    // 收起态：徽标右缘与滚动区外缘之间要留出拇指宽度之外的间距，
    // 否则滚动条一出现就会和徽标贴在一起。
    final Rect badge = tester.getRect(find.byTooltip('显示侧栏'));
    final double badgeGap = page.right - badge.right;
    expect(
      badgeGap,
      greaterThanOrEqualTo(AppScrollbar.thickness + AppSpacing.sm),
      reason: '徽标要让开贴边的滚动条拇指',
    );

    // 展开态：浮层右缘同样让开。
    await tester.tap(find.byTooltip('显示侧栏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    final Rect agentTitle = tester.getRect(find.text('AGENT 状态'));
    // 浮层右缘比标题右缘更靠右（标题有内边距），这里按浮层卡片本身定位。
    final Finder panel = find.ancestor(
      of: find.text('AGENT 状态'),
      matching: find.byType(Container),
    );
    double? panelRight;
    for (final Element element in panel.evaluate()) {
      final Container container = element.widget as Container;
      if (container.constraints?.maxWidth != 292) continue;
      final RenderBox box = element.renderObject! as RenderBox;
      final Offset origin = box.localToGlobal(Offset.zero);
      panelRight = origin.dx + box.size.width;
      break;
    }
    expect(panelRight, isNotNull, reason: '应能找到活动栏浮层卡片');
    expect(
      page.right - panelRight!,
      greaterThanOrEqualTo(AppScrollbar.thickness + AppSpacing.sm),
      reason: '浮层右缘要让开贴边的滚动条拇指',
    );
    expect(
      agentTitle.right,
      lessThanOrEqualTo(panelRight),
      reason: '标题在浮层内，不越出浮层右缘',
    );
  });

  testWidgets('360 逻辑宽侧栏下长模型名与长工作目录省略显示且入口仍可点', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_narrow_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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
    // 长供应商名 + 长模型名 + 深目录，模拟真实侧栏最坏情况。
    await service.saveConfig(
      const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.invalid/v1',
        model: 'deepseek-v4.1-flash-preview-extended-context',
        mode: AssistantPermissionMode.fullAccess,
        reasoningEffort: 'high',
        workspaceDirectory:
            r'C:\Users\Administrator\Desktop\Test\unknown-name3\apps\notemark_desktop\build\very-long-workspace-name',
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                height: 720,
                // 与 workbench 右侧栏一致：导航列在 shell 里，页面自身不重复。
                child: AssistantPage(showConversationList: false),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 溢出栅格不会触发异常，输入区入口都仍在。
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('执行权限 · 全部权限'), findsOneWidget);
    expect(find.byTooltip('模型与推理档位'), findsOneWidget);
    expect(find.byTooltip('发送'), findsOneWidget);

    // 长文本被省略而不是撑破 360 宽侧栏。
    final Rect composerRect = tester.getRect(find.byType(DropRegion));
    final Rect modelRect = tester.getRect(find.byTooltip('模型与推理档位'));
    expect(modelRect.right, lessThanOrEqualTo(composerRect.right));
    expect(tester.getSize(find.byType(AssistantPage)).width, 360);

    // 发送按钮贴住输入胶囊的内右边缘：不描边，只有卡片内边距 8。
    final Rect capsuleRect = tester.getRect(find.byKey(_composerCapsuleKey));
    final Rect sendRect = tester.getRect(find.byTooltip('发送'));
    expect(sendRect.right, closeTo(capsuleRect.right - AppSpacing.sm, 2.5));
  });

  testWidgets('900 宽侧栏下发送按钮同样贴住 composer 内右边缘', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_medium_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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
    await service.saveConfig(
      const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.invalid/v1',
        model: 'deepseek-v4.1-flash',
        mode: AssistantPermissionMode.fullAccess,
        reasoningEffort: 'high',
        workspaceDirectory:
            r'C:\Users\Administrator\Desktop\Test\unknown-name3\apps\notemark_desktop',
      ),
    );

    const double width = 900;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                height: 720,
                child: AssistantPage(showConversationList: false),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(tester.takeException(), isNull);
    expect(find.byTooltip('模型与推理档位'), findsOneWidget);
    expect(find.byTooltip('执行权限 · 全部权限'), findsOneWidget);
    expect(find.byTooltip('发送'), findsOneWidget);

    // 宽侧栏不允许出现发送按钮右侧成片空白：按输入胶囊的实际矩形定位。
    final Rect capsuleRect = tester.getRect(find.byKey(_composerCapsuleKey));
    final Rect sendRect = tester.getRect(find.byTooltip('发送'));
    expect(sendRect.right, closeTo(capsuleRect.right - AppSpacing.sm, 2.5));
  });

  testWidgets('模型配置页进入供应商编辑页并展示三种协议', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_provider_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SettingsPage(
              embedded: true,
              initialSection: SettingsSection.ai,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 供应商配置收敛进 AI 标签页：列表行进入编辑页，不再弹「模型供应商」对话框。
    expect(find.text('AI 配置'), findsOneWidget);
    expect(find.text('模型供应商'), findsNothing);
    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('ai-provider-editor')),
      findsOneWidget,
    );

    await tester.tap(find.text('Chat Completions').last);
    await tester.pumpAndSettle();
    expect(find.text('Responses'), findsWidgets);
    expect(find.text('Messages'), findsWidgets);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('provider-preset')));
    await tester.pumpAndSettle();
    expect(find.text('ChatGPT 登录'), findsWidgets);
    expect(find.text('OpenAI'), findsNothing);
    expect(find.text('DeepSeek'), findsNothing);
  });

  testWidgets('输入框 Enter 发送，Shift+Enter 换行', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_enter_',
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

    final Finder input = find.byType(TextField);
    // Shift+Enter 只换行，不触发发送：内容保留、换行符写入。
    await tester.enterText(input, '第一行');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    final TextField field = tester.widget<TextField>(input);
    expect(
      field.controller?.text,
      contains('第一行'),
      reason: 'Shift+Enter 不发送，已输入内容保留',
    );

    // Enter 发送：输入框被清空。
    await tester.enterText(input, '直接发送');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final TextField after = tester.widget<TextField>(find.byType(TextField));
    expect(after.controller?.text, isEmpty, reason: 'Enter 触发发送后输入框清空');
    expect(find.text('直接发送'), findsWidgets, reason: '消息已进入会话');
  });

  testWidgets('输入换行后工具栏下沉到第二行，单行时仍在同一行', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_composer_wrap_',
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(
          home: Scaffold(body: AssistantPage(showConversationList: false)),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Finder input = find.byType(TextField);
    final Finder plus = find.byTooltip('添加附件');
    final Finder model = find.byTooltip('模型与推理档位');
    final Finder send = find.byTooltip('发送');

    // 单行：输入与工具在同一行，四者纵向重叠。
    await tester.enterText(input, '短输入');
    await tester.pumpAndSettle();
    final Rect inlineInput = tester.getRect(input);
    final Rect inlinePlus = tester.getRect(plus);
    expect(
      inlinePlus.center.dy,
      inInclusiveRange(inlineInput.top, inlineInput.bottom),
      reason: '单行时「+」与输入在同一行',
    );

    // 换行：输入占满整条卡片宽度，工具行整体落到输入下方。
    await tester.enterText(input, 'a' * 110);
    await tester.pumpAndSettle();
    final Rect wrappedInput = tester.getRect(input);
    final Rect wrappedPlus = tester.getRect(plus);
    final Rect wrappedModel = tester.getRect(model);
    final Rect wrappedSend = tester.getRect(send);
    for (final Rect tool in <Rect>[wrappedPlus, wrappedModel, wrappedSend]) {
      expect(
        tool.top,
        greaterThanOrEqualTo(wrappedInput.bottom),
        reason: '换行后工具栏整行下沉到输入下方',
      );
    }
    expect(
      wrappedPlus.center.dy,
      closeTo(wrappedSend.center.dy, 2),
      reason: '沉底后的工具行内各控件对齐',
    );
    // 正文不再被工具压缩：输入宽度接近整条卡片内宽。
    final Rect capsule = tester.getRect(find.byKey(_composerCapsuleKey));
    expect(
      wrappedInput.width,
      greaterThan(capsule.width * 0.9),
      reason: '换行后正文改用整条卡片宽度',
    );

    // 渐变回单行：工具行回到同一行，焦点与内容都不丢。
    await tester.enterText(input, '短输入');
    await tester.pumpAndSettle();
    final Rect backInput = tester.getRect(find.byType(TextField));
    final Rect backPlus = tester.getRect(plus);
    expect(
      backPlus.center.dy,
      inInclusiveRange(backInput.top, backInput.bottom),
      reason: '内容缩回一行后工具栏回到同一行',
    );
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText),
    );
    expect(editable.controller.text, '短输入', reason: '布局切换不丢输入内容');
    expect(editable.focusNode.hasFocus, isTrue, reason: '布局切换不丢焦点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('页面接线：userQuestionPrompter 在 composer 位置显示底部问答面板', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const ui.Size(1200, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_question_',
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

    // 复用发送 fixture：发送后页面把 userQuestionPrompter 绑到当前会话。
    await tester.enterText(find.byType(TextField), '我要提问');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    // 等待本轮（无真实模型后端）结束，避免提问面板被收尾清空。
    for (int i = 0; i < 60; i++) {
      if (find.widgetWithText(TextField, '随心输入，/ 唤起命令').evaluate().isNotEmpty) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 50));
    }

    final Future<List<AssistantQuestionAnswer>> Function(
      List<AssistantQuestionPrompt>,
    )?
    prompter = service.userQuestionPrompter;
    expect(prompter, isNotNull, reason: '页面挂载后完成提问回调绑定');

    // 模拟模型一次提两个问题：面板逐页展示，翻到末页整批提交。
    List<AssistantQuestionAnswer>? answers;
    bool completed = false;
    final Future<List<AssistantQuestionAnswer>> pending = prompter!(
      const <AssistantQuestionPrompt>[
        AssistantQuestionPrompt(
          question: '这个周末完全不用工作，你最想怎么安排？',
          options: <String>['去户外走走', '在家看电影'],
        ),
        AssistantQuestionPrompt(
          question: '需要我顺便订餐厅吗？',
          header: '订餐',
          options: <String>['需要', '不需要'],
        ),
      ],
    );
    pending.then((List<AssistantQuestionAnswer> value) {
      answers = value;
      completed = true;
    });
    await tester.pump();

    expect(find.byType(AssistantQuestionPanel), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);
    expect(find.text('提交'), findsNothing);
    expect(find.widgetWithText(TextField, '随心输入，/ 唤起命令'), findsNothing);

    // 第一问选候选；作答不会提前结束等待。
    await tester.tap(find.text('去户外走走'));
    await tester.pump();
    expect(completed, isFalse, reason: '仅作答不应完成 Future');

    // 翻到第二问：主按钮变「提交」，第二问自定义填写。
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('2/2'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, '填写第 2 个问题的答案，可粘贴图片（Ctrl+V）'),
      '不需要',
    );
    await tester.pump();

    await tester.tap(find.text('提交'));
    await tester.pump();
    expect(completed, isTrue);
    expect(answers!.length, 2);
    expect(answers![0].text, '去户外走走');
    expect(answers![1].text, '不需要');
    // 面板关闭后恢复 composer。
    expect(find.byType(AssistantQuestionPanel), findsNothing);
    expect(find.byType(TextField), findsOneWidget);

    // 并发提问合并到同一个面板：后到的问题追加在末尾，已填内容保留。
    final Future<List<AssistantQuestionAnswer>> first = prompter(
      const <AssistantQuestionPrompt>[
        AssistantQuestionPrompt(
          question: '第一问：选一个方向',
          options: <String>['方向 A'],
        ),
      ],
    );
    await tester.pump();
    await tester.tap(find.text('方向 A'));
    await tester.pump();
    final Future<List<AssistantQuestionAnswer>> second = prompter(
      const <AssistantQuestionPrompt>[
        AssistantQuestionPrompt(
          question: '第二问：重新选择',
          options: <String>['方向 B'],
        ),
      ],
    );
    await tester.pump();
    // 追加后仍是第一页，翻到第二页才看到新问题，再整批提交。
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.text('下一题'));
    await tester.pump();
    expect(find.text('方向 B'), findsOneWidget);
    await tester.tap(find.text('提交'));
    await tester.pump();
    expect((await first).single.text, '方向 A');
    expect((await second).single.text, '', reason: '第二问未答按跳过处理');
  });

  testWidgets('用户消息正文使用正文字号，正文树内复位文字缩放', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_assistant_user_body_',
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
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;
    final AssistantConversation conversation = (await tester.runAsync(
      () => service.createConversation(
        space.id,
        id: 'conversation-user-body',
        nowMs: 1,
      ),
    ))!;
    await tester.runAsync(() async {
      await service.append(
        space.id,
        conversation.id,
        const AssistantMessage(
          role: AssistantRole.user,
          content: '这是用户自己的问题正文。',
          createdMs: 1,
        ),
        nowMs: 1,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: AppBodyFontSize(
          bodyFontSize: 20,
          child: MaterialApp(
            home: Scaffold(
              body: AssistantPage(conversationId: conversation.id),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final Finder body = find.byWidgetPredicate(
      (Widget widget) =>
          widget is SelectableText && widget.data == '这是用户自己的问题正文。',
    );
    expect(body, findsOneWidget);
    final SelectableText text = tester.widget<SelectableText>(body);
    expect(text.style?.fontSize, 20, reason: '用户消息正文取「正文字体大小」');
    expect(
      MediaQuery.textScalerOf(tester.element(body)),
      TextScaler.noScaling,
      reason: '用户消息正文不受非正文字号二次放大',
    );
  });

  testWidgets('团队会话正文使用正文字号，收发对象与时间保持次要信息', (WidgetTester tester) async {
    const AssistantTeamMember sender = AssistantTeamMember(
      id: 'm1',
      teamId: 't1',
      name: '甲',
      role: AssistantTeamRole.lead,
      conversationId: 'c1',
      lastActiveMs: 1,
      revision: 1,
    );
    const AssistantTeamMember receiver = AssistantTeamMember(
      id: 'm2',
      teamId: 't1',
      name: '乙',
      role: AssistantTeamRole.member,
      conversationId: 'c2',
      lastActiveMs: 1,
      revision: 1,
    );
    await tester.pumpWidget(
      AppBodyFontSize(
        bodyFontSize: 20,
        child: MaterialApp(
          home: Scaffold(
            body: AssistantTeamConversationView(
              members: <AssistantTeamMember>[sender, receiver],
              messages: <AssistantTeamMessage>[
                const AssistantTeamMessage(
                  id: 'msg1',
                  teamId: 't1',
                  fromMemberId: 'm1',
                  toMemberId: 'm2',
                  body: '团队消息正文。**加粗**',
                  kind: AssistantTeamMessageKind.text,
                  createdMs: 1,
                ),
              ],
              currentMemberId: 'm1',
              recipient: 'm2',
              onRecipientChanged: (_) {},
              onSend: (String body, String to) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder body = find.byWidgetPredicate(
      (Widget widget) =>
          widget is NotemarkMarkdownView && widget.markdown == '团队消息正文。**加粗**',
    );
    expect(body, findsOneWidget);
    final NotemarkMarkdownView view = tester.widget<NotemarkMarkdownView>(body);
    expect(view.baseStyle?.fontSize, 20, reason: '团队消息正文取「正文字体大小」');
    expect(
      MediaQuery.textScalerOf(tester.element(body)),
      TextScaler.noScaling,
      reason: '团队消息正文不受非正文字号二次放大',
    );
    // 正文由 Markdown 渲染，原始标记不会作为纯文本展示。
    expect(find.textContaining('**加粗**'), findsNothing);

    // 收发对象属于次要信息，不在正文作用域内。
    final Finder header = find.text('甲 → 乙');
    expect(header, findsOneWidget);
    expect(
      find.ancestor(of: header, matching: find.byType(AppBodyTextScale)),
      findsNothing,
    );
  });

  testWidgets('输入区切换供应商后再次打开弹层仍停在该供应商（会话级模型）', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_model_switch_',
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
    addTearDown(service.dispose);

    final SpaceRegistryDocument registry = (await tester.runAsync(
      () => dependencies.registry.load(),
    ))!;
    final SpaceDescriptor space = registry.activeSpace ?? registry.spaces.first;

    late final AiProviderProfile profileA;
    late final AiProviderProfile profileB;
    late final AssistantConversation conversation;
    await tester.runAsync(() async {
      profileA = await service.createProviderProfile(
        name: '供应商 A',
        config: const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.test/v1',
          model: 'model-a',
        ),
        makeActive: true,
      );
      profileB = await service.createProviderProfile(
        name: '供应商 B',
        config: const AiProviderConfig(
          providerId: 'custom',
          protocol: AiProtocol.chatCompletions,
          baseUrl: 'https://example.test/v1',
          model: 'model-b',
        ),
      );
      conversation = await service.createConversation(
        space.id,
        id: 'conversation-model-switch',
        nowMs: 1,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          assistantServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(body: AssistantPage(conversationId: conversation.id)),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    Future<void> openProfilesPage() async {
      await tester.tap(find.byTooltip('模型与推理档位'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey<String>('assistant-model-menu-row')),
      );
      await tester.pumpAndSettle();
    }

    Finder checkOf(AiProviderProfile profile) => find.descendant(
      of: find.byKey(ValueKey<String>('assistant-model-profile-${profile.id}')),
      matching: find.byWidgetPredicate(
        (Widget widget) => widget is LucideIcon && widget.name == 'check',
      ),
    );

    // 打开弹层切到供应商 B。
    await openProfilesPage();
    await tester.tap(
      find.byKey(ValueKey<String>('assistant-model-profile-${profileB.id}')),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    // 再次打开弹层：应仍停在 B，而不应被刷回全局当前使用的 A。
    await openProfilesPage();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();

    expect(checkOf(profileB), findsOneWidget, reason: '切换后应停在供应商 B');
    expect(checkOf(profileA), findsNothing, reason: '不应跳回供应商 A');
  });
}
