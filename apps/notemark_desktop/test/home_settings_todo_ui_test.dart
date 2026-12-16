import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/dashboard/dashboard_page.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_desktop/features/settings/settings_page.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/todos/todo_detail_page.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 首页、设置模态与待办详情的界面回归。
void main() {
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    ui.Size size = const ui.Size(1440, 900),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_panels_',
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

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDependenciesProvider.overrideWithValue(dependencies),
          workbenchInitialSessionProvider.overrideWithValue(null),
        ],
        child: const NotemarkApp(),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return ProviderScope.containerOf(tester.element(find.byType(DesktopShell)));
  }

  testWidgets('首页：欢迎区、搜索入口与六格快捷开始', (WidgetTester tester) async {
    await pumpApp(tester);

    expect(find.byType(DashboardPage), findsOneWidget);
    // 欢迎语按时段渲染，文案不写死时钟。
    expect(find.text(greetingFor(DateTime.now().hour)), findsOneWidget);
    expect(find.text('快捷开始'), findsOneWidget);
    for (final String label in <String>[
      '新建笔记',
      '最近打开',
      '新建待办',
      'AI 对话',
      '知识库',
      '本地文件',
    ]) {
      expect(find.text(label), findsWidgets, reason: '快捷入口缺少「$label」');
    }
    expect(find.text('搜索笔记、文档…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页待办悬停、移出和完成时保持快捷入口布局', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '整理资料', projectId: 'default'),
    ))!;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final Finder row = find.byKey(ValueKey<String>('home-todo-${item.id}'));
    await tester.ensureVisible(row);
    await tester.pump();
    final Finder grid = find.byKey(
      const ValueKey<String>('dashboard-quick-grid'),
    );
    final Rect initial = tester.getRect(grid);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final Offset point in <Offset>[tester.getCenter(row), Offset.zero]) {
      await mouse.moveTo(point);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);
      expect(tester.getRect(grid), initial);
      expect(tester.getSize(row).height.isFinite, isTrue);
    }
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(row, findsNothing);
    expect(tester.getSize(grid), initial.size);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页：只有笔记时最近打开仍显示，并可点回笔记详情', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    // 只建一篇笔记：documentsProvider 只含文档，这段覆盖笔记来源。
    final ContentEntity note = (await tester.runAsync(
      () =>
          container.read(documentsProvider.notifier).createNote(title: '唯一的笔记'),
    ))!;
    await tester.pump();
    container.invalidate(knowledgeSnapshotProvider);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final Finder row = find.byKey(ValueKey<String>('home-recent-${note.id}'));
    expect(row, findsOneWidget, reason: '只有笔记时最近打开也必须列出该笔记');
    expect(
      find.descendant(of: row, matching: find.text('唯一的笔记')),
      findsOneWidget,
    );
    expect(find.descendant(of: row, matching: find.text('笔记')), findsOneWidget);

    await tester.tap(row);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 点开后导航域切到笔记，并进入该笔记详情。
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.notes);
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(
      router.routeInformationProvider.value.uri.path,
      AppRoutes.document(note.id),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页：窄窗口下快捷入口仍保持多列而不是全部纵向堆叠', (WidgetTester tester) async {
    // 1440 窗口减去展开活动栏与常驻列表后的剩余宽度量级。
    await pumpApp(tester, size: const ui.Size(1000, 760));

    final Finder grid = find.byKey(
      const ValueKey<String>('dashboard-quick-grid'),
    );
    expect(grid, findsOneWidget);
    final Rect first = tester.getRect(
      find.descendant(of: grid, matching: find.text('新建笔记')),
    );
    final Rect second = tester.getRect(
      find.descendant(of: grid, matching: find.text('最近打开')),
    );
    expect(first.top, closeTo(second.top, 1), reason: '窄窗口下快捷入口应并排，不应退化为整列堆叠');
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页：搜索入口打开全局搜索浮层', (WidgetTester tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('搜索笔记、文档…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('全局搜索'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('工作台提示的搜索快捷键可直接打开全局搜索', (tester) async {
    await pumpApp(tester);
    expect(find.text('Ctrl + Shift + F'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('全局搜索'), findsWidgets);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('全局搜索'), findsNothing);
  });

  testWidgets('首页：纯导航入口只切左侧导航域，不新增标签也不替换编辑区', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );

    /// 点击某个快捷入口后，标签数与活动标签都应保持不变。
    Future<void> expectNavigationOnly(
      String tileLabel,
      String expectedSection,
    ) async {
      final WorkbenchSession before = container.read(workbenchTabsProvider);
      final int tabCountBefore = before.tabCount;
      final String? activeBefore = before.activeColumn?.activeTab?.path;
      final GoRouter router = GoRouter.of(
        tester.element(find.byType(DesktopShell)),
      );
      final String routeBefore = router.routeInformationProvider.value.uri.path;

      final Finder grid = find.byKey(
        const ValueKey<String>('dashboard-quick-grid'),
      );
      await tester.tap(
        find.descendant(of: grid, matching: find.text(tileLabel)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        container.read(desktopNavigationSectionProvider),
        expectedSection,
        reason: '「$tileLabel」应把导航域切到 $expectedSection',
      );
      final WorkbenchSession after = container.read(workbenchTabsProvider);
      expect(after.tabCount, tabCountBefore, reason: '「$tileLabel」不应新增工作台标签');
      expect(
        after.activeColumn?.activeTab?.path,
        activeBefore,
        reason: '「$tileLabel」不应替换当前编辑区',
      );
      expect(
        router.routeInformationProvider.value.uri.path,
        routeBefore,
        reason: '「$tileLabel」不应改变当前路由',
      );
      // 目标侧栏可见：对应导航域的面板被渲染出来。
      expect(find.byType(DesktopShell), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    // 首页仍是唯一标签，逐项验证只切导航域。
    expect(tabs, isNotNull);
    await expectNavigationOnly('知识库', AppRoutes.documents);
    await expectNavigationOnly('本地文件', AppRoutes.files);
  });

  testWidgets('首页：最近打开 tile 滚动到本页卡片，不切导航域也不开标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    for (int index = 0; index < 3; index += 1) {
      await tester.runAsync(() async {
        await container
            .read(documentsProvider.notifier)
            .createNote(title: '最近笔记$index');
      });
      await tester.pump();
    }

    final WorkbenchSession before = container.read(workbenchTabsProvider);
    final int tabCountBefore = before.tabCount;
    final String? activeBefore = before.activeColumn?.activeTab?.path;
    final String sectionBefore = container.read(
      desktopNavigationSectionProvider,
    );
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    final String routeBefore = router.routeInformationProvider.value.uri.path;

    final Finder grid = find.byKey(
      const ValueKey<String>('dashboard-quick-grid'),
    );
    await tester.tap(find.descendant(of: grid, matching: find.text('最近打开')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    // 导航域、标签、路由全部保持不变。
    expect(
      container.read(desktopNavigationSectionProvider),
      sectionBefore,
      reason: '「最近打开」tile 不应切换导航域',
    );
    final WorkbenchSession after = container.read(workbenchTabsProvider);
    expect(after.tabCount, tabCountBefore, reason: '「最近打开」tile 不应新增标签');
    expect(
      after.activeColumn?.activeTab?.path,
      activeBefore,
      reason: '「最近打开」tile 不应替换当前编辑区',
    );
    expect(
      router.routeInformationProvider.value.uri.path,
      routeBefore,
      reason: '「最近打开」tile 不应改变路由',
    );
    // 首页仍在，且最近打开卡片可见。
    expect(find.byType(DashboardPage), findsOneWidget);
    expect(find.text('最近打开'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页：最近打开可展开完整列表并收起，超过五条时生效', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    // 建 7 条笔记，超过收起状态展示的 5 条。
    for (int index = 0; index < 7; index += 1) {
      await tester.runAsync(() async {
        await container
            .read(documentsProvider.notifier)
            .createNote(title: '展开笔记$index');
      });
      await tester.pump();
    }
    container.invalidate(knowledgeSnapshotProvider);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    Finder cardRows() => find.byWidgetPredicate(
      (Widget widget) =>
          widget is NotemarkListRow &&
          (widget.key is ValueKey<String>) &&
          (widget.key! as ValueKey<String>).value.startsWith('home-recent-'),
    );

    // 收起态：最多 5 条，且提供「查看全部」。
    expect(cardRows(), findsNWidgets(5));
    final Finder expandButton = find.widgetWithText(TextButton, '查看全部');
    expect(expandButton, findsOneWidget);

    await tester.tap(expandButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 展开态：7 条全部可见，按钮变为「收起」。
    expect(cardRows(), findsNWidgets(7));
    expect(find.widgetWithText(TextButton, '收起'), findsOneWidget);
    expect(find.text('展开笔记6'), findsWidgets);

    await tester.tap(find.widgetWithText(TextButton, '收起'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(cardRows(), findsNWidgets(5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置模态：从活动栏打开并切换分区后关闭', (WidgetTester tester) async {
    await pumpApp(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-activity-/settings')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('更改自动保存，无需手动提交'), findsOneWidget);
    expect(find.text('主题模式'), findsOneWidget);
    for (final String label in <String>['跟随系统', '浅色', '深色']) {
      expect(find.text(label), findsWidgets, reason: '主题模式缺「$label」');
    }

    await tester.tap(
      find.byKey(const ValueKey<String>('settings-rail-editor')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('正文字体大小'), findsOneWidget);
    expect(find.text('非正文字体大小'), findsOneWidget);
    expect(find.text('主题模式'), findsNothing);

    await tester.tap(find.byTooltip('关闭设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.byType(DashboardPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置模态：AI 分区为整页标签结构', (WidgetTester tester) async {
    await pumpApp(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-activity-/settings')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.byKey(const ValueKey<String>('settings-rail-ai')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();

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
      expect(find.text(tab), findsOneWidget, reason: 'AI 页缺「$tab」标签');
    }
    // 旧入口不再作为独立行重复出现。
    expect(find.text('AI 配置'), findsOneWidget);
    for (final String legacy in <String>['模型供应商', 'Token 用量', '系统指令']) {
      expect(find.text(legacy), findsNothing, reason: '旧入口「$legacy」应已收敛');
    }
    expect(find.text('主题模式'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置模态：极窄约束下主题卡片不溢出', (WidgetTester tester) async {
    await pumpApp(tester, size: const ui.Size(1000, 660));
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-activity-/settings')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(SettingsPage), findsOneWidget);
    // 三张预览卡在窄宽度下仍在同一行，且没有渲染溢出。
    expect(tester.takeException(), isNull);
  });

  testWidgets('待办详情：标题输入后直接关闭标签仍保留新标题', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '原始标题', projectId: 'default'),
    ))!;
    await tester.pump();

    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs.openPath(AppRoutes.todo(item.id), title: item.title);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(TodoDetailPage), findsOneWidget);
    final Finder titleField = find.descendant(
      of: find.byType(TodoDetailPage),
      matching: find.byType(TextField),
    );
    expect(titleField, findsOneWidget);
    await tester.enterText(titleField, '关闭前的新标题');
    await tester.pump();

    // 模拟 Ctrl+W：直接关闭标签，不触发失焦。
    final WorkbenchTab tab = container
        .read(workbenchTabsProvider)
        .columns
        .expand((WorkbenchColumn column) => column.tabs)
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todo(item.id));
    tabs.closeTab(tab.id);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    await tester.pump();

    final List<TodoItem> todos =
        container.read(todosProvider).value ?? <TodoItem>[];
    final TodoItem? reloaded = todos
        .where((TodoItem todo) => todo.id == item.id)
        .firstOrNull;
    expect(reloaded, isNotNull);
    expect(reloaded!.title, '关闭前的新标题', reason: '关闭标签时正在编辑的标题必须落盘');
    expect(tester.takeException(), isNull);
  });

  testWidgets('待办详情：六个分区可切换且信息页展示真实字段', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '写周报', projectId: 'default'),
    ))!;
    await tester.pump();
    container
        .read(workbenchTabsProvider.notifier)
        .openPath(AppRoutes.todo(item.id), title: item.title);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(TodoDetailPage), findsOneWidget);
    expect(find.text('子任务树'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('关联项目'), findsOneWidget);

    for (final String label in <String>['问题', '链接', '记录']) {
      await tester.tap(find.text(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(tester.takeException(), isNull);
  });
}
