import 'package:notemark_desktop/features/shell/desktop_activity_bar.dart';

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
import 'package:notemark_desktop/app/app_text_scale.dart';
import 'package:notemark_desktop/app/router.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/documents/documents_page.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_desktop/features/shell/desktop_destinations.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_page.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_navigation_pane.dart';
import 'package:notemark_desktop/features/terminal/terminal_page.dart';
import 'package:notemark_desktop/features/terminal/terminal_navigation_pane.dart';
import 'package:notemark_desktop/features/todos/todos_page.dart';

import 'package:notemark_desktop/features/workbench/editor_columns_layout.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_desktop/shared/desktop_window_frame.dart';

import 'package:notemark_diagnostics/notemark_diagnostics.dart';

void main() {
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    SettingsController? settingsController,
    AppSettings? initialSettings,

    WorkbenchSession? initialSession,
    List<dynamic> extraOverrides = const <dynamic>[],
    double width = 1400,
    double height = 900,
  }) async {
    tester.view.physicalSize = ui.Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_workbench_ui_',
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
    final AssistantService assistantService = AssistantService(
      paths: dependencies.paths,
      secureStorage: _MemorySecureStorage(),
    );
    addTearDown(assistantService.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (initialSettings != null)
            initialAppSettingsProvider.overrideWithValue(initialSettings),
          appDependenciesProvider.overrideWithValue(dependencies),
          if (settingsController != null)
            appSettingsProvider.overrideWith(() => settingsController),
          assistantServiceProvider.overrideWithValue(assistantService),
          workbenchInitialSessionProvider.overrideWithValue(initialSession),
          ...extraOverrides,
        ],
        child: const NotemarkApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    return ProviderScope.containerOf(tester.element(find.byType(DesktopShell)));
  }

  testWidgets('预加载设置直接决定首帧主题', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(
      tester,
      initialSettings: const AppSettings(themePreference: ThemePreference.dark),
    );
    expect(container.read(appSettingsProvider).isLoading, isFalse);
    expect(
      container.read(appSettingsProvider).value?.themePreference,
      ThemePreference.dark,
    );
    expect(
      Theme.of(tester.element(find.byType(DesktopShell))).brightness,
      Brightness.dark,
      reason: '首帧应直接使用启动时读取的主题，而不是异步加载后再切换',
    );
  });

  testWidgets('非外观设置保存时复用已有主题', (WidgetTester tester) async {
    final settings = _CountingSettingsController();
    await pumpApp(tester, settingsController: settings);
    final MaterialApp before = tester.widget<MaterialApp>(
      find.byType(MaterialApp),
    );
    await settings.setCloseToTray(true);
    await tester.pump();
    final MaterialApp after = tester.widget<MaterialApp>(
      find.byType(MaterialApp),
    );
    expect(after.theme, same(before.theme));
    expect(after.darkTheme, same(before.darkTheme));
  });

  testWidgets('切换主题通过全窗口合成过渡并保留工作台状态', (WidgetTester tester) async {
    final settings = _CountingSettingsController();
    final ProviderContainer container = await pumpApp(
      tester,
      settingsController: settings,
    );
    final State<StatefulWidget> shell = tester.state(find.byType(DesktopShell));
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    await settings.setThemePreference(ThemePreference.dark);
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    final Finder overlay = find.byKey(
      const ValueKey<String>('app-theme-transition-overlay'),
    );
    expect(overlay, findsOneWidget);
    expect(tester.getSize(overlay), const ui.Size(1400, 900));
    expect(
      Theme.of(tester.element(find.byType(DesktopShell))).brightness,
      Brightness.dark,
    );
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(overlay, findsNothing);
    expect(tester.state(find.byType(DesktopShell)), same(shell));
    expect(container.read(workbenchTabsProvider), same(session));
    expect(tester.takeException(), isNull);
  });

  testWidgets('减少动态效果时主题立即生效', (WidgetTester tester) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    final settings = _CountingSettingsController();
    await pumpApp(tester, settingsController: settings);
    await settings.setThemePreference(ThemePreference.dark);
    await tester.pump();
    expect(
      Theme.of(tester.element(find.byType(DesktopShell))).brightness,
      Brightness.dark,
    );
    expect(
      find.byKey(const ValueKey<String>('app-theme-transition-overlay')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('导航列表按需挂载，切换与缩放后各自保留搜索词', (WidgetTester tester) async {
    await pumpApp(tester);
    final router = GoRouter.of(tester.element(find.byType(DesktopShell)));
    Finder search(String hint) => find.byWidgetPredicate(
      (Widget widget) =>
          widget is TextField && widget.decoration?.hintText == hint,
    );
    Finder page(ContentKind kind, {bool skipOffstage = true}) =>
        find.byWidgetPredicate(
          (Widget widget) =>
              widget is DocumentsPage &&
              widget.compact &&
              widget.initialKind == kind,
          skipOffstage: skipOffstage,
        );
    router.go(AppRoutes.documents);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    final State documents = tester.state(page(ContentKind.document));
    expect(page(ContentKind.note, skipOffstage: false), findsNothing);
    await tester.enterText(search('搜索知识库…'), '知识库筛选');
    router.go(AppRoutes.notes);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    final State notes = tester.state(page(ContentKind.note));
    await tester.enterText(search('搜索笔记…'), '笔记筛选');
    for (int frame = 0; frame < 10; frame++) {
      tester.view.physicalSize = ui.Size(1420 + frame * 10, 900 + frame * 2);
      await tester.pump(const Duration(milliseconds: 16));
    }
    router.go(AppRoutes.documents);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(tester.state(page(ContentKind.document)), same(documents));
    expect(
      tester.widget<TextField>(search('搜索知识库…')).controller?.text,
      '知识库筛选',
    );
    router.go(AppRoutes.notes);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(tester.state(page(ContentKind.note)), same(notes));
    expect(tester.widget<TextField>(search('搜索笔记…')).controller?.text, '笔记筛选');
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认非正文字号不缩放界面，正文基准字号默认 15', (tester) async {
    await pumpApp(tester);
    final BuildContext shell = tester.element(find.byType(DesktopShell));
    final TextScaler scaler = MediaQuery.textScalerOf(shell);
    expect(
      <double>[scaler.scale(12), scaler.scale(14), scaler.scale(81)],
      <double>[12, 14, 81],
      reason: '非正文字号默认 14，界面文字保持原始尺寸',
    );
    expect(AppBodyFontSize.maybeOf(shell), AppSettings.defaultBodyFontSize);
  });

  testWidgets('非正文字号以 14 为基准缩放界面，正文字号向下传递', (tester) async {
    await pumpApp(
      tester,
      initialSettings: const AppSettings(uiFontSize: 17, bodyFontSize: 20),
    );
    final BuildContext shell = tester.element(find.byType(DesktopShell));
    expect(
      MediaQuery.textScalerOf(shell),
      const TextScaler.linear(17 / 14),
      reason: '非正文字号 17 相对基准 14 放大',
    );
    expect(AppBodyFontSize.maybeOf(shell), 20);
  });

  testWidgets('设置滑块拖动局部预览，释放后只保存最终值', (tester) async {
    final settings = _CountingSettingsController();
    await pumpApp(tester, settingsController: settings);
    final router = GoRouter.of(tester.element(find.byType(DesktopShell)));
    router.go(AppRoutes.settings);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('编辑器').last);
    await tester.pump();
    final sliders = find.byType(Slider);
    expect(sliders, findsNWidgets(2));
    // 两个滑块依次是正文字号与非正文字号；保存合并间隔设置项已删除。
    double storedFor(int index) => switch (index) {
      0 => settings.state.value!.bodyFontSize,
      _ => settings.state.value!.uiFontSize,
    };

    for (int i = 0; i < 2; i++) {
      final slider = sliders.at(i);
      await tester.ensureVisible(slider);
      await tester.pump();
      final rect = tester.getRect(slider);
      final drag = await tester.startGesture(
        rect.center,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset(rect.right - 40, rect.center.dy));
      await tester.pump();
      await drag.moveTo(Offset(rect.right - 28, rect.center.dy));
      await tester.pump();
      expect(settings.saves, i, reason: '拖动中不写入设置存储');
      final preview = tester.widget<Slider>(slider).value;
      await drag.up();
      await tester.pump();
      expect(settings.saves, i + 1);
      expect(storedFor(i), preview);
    }
    for (int i = 0; i < 2; i++) {
      final slider = sliders.at(i);
      await tester.ensureVisible(slider);
      await tester.pump();
      final original = tester.widget<Slider>(slider).value;
      final rect = tester.getRect(slider);
      final drag = await tester.startGesture(
        rect.center,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveTo(Offset(rect.left + 25, rect.center.dy));
      await tester.pump();
      await drag.cancel();
      await tester.pump();
      expect(settings.saves, 2, reason: '取消拖动不保存预览值');
      expect(tester.widget<Slider>(slider).value, original);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动栏拖动顺序应用到显示列表并保存完整顺序', (tester) async {
    final container = await pumpApp(tester);
    final list = tester.widget<ReorderableListView>(
      find.byType(ReorderableListView).first,
    );
    expect(
      container.read(desktopActivityBarProvider).order,
      hasLength(DesktopDestinations.rail.length),
      reason: '活动栏只常驻一级内容入口',
    );
    list.onReorderItem!(4, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final order = container.read(desktopActivityBarProvider).order;
    expect(order, hasLength(DesktopDestinations.rail.length));
    expect(order[1], AppRoutes.files, reason: '本地文件被移到第二位');
    final files = tester.getCenter(
      find.byKey(const ValueKey<String>('desktop-activity-/files')),
    );
    final assistant = tester.getCenter(
      find.byKey(const ValueKey<String>('desktop-activity-/conversations')),
    );
    final notes = tester.getCenter(
      find.byKey(const ValueKey<String>('desktop-activity-/notes')),
    );
    expect(files.dy, greaterThan(assistant.dy), reason: 'AGENT 仍居首');
    expect(files.dy, lessThan(notes.dy), reason: '本地文件已上移到笔记之前');
    expect(tester.takeException(), isNull);
  });

  /// 在编辑区打开一个真实内容页：新建标签并把路由切过去。
  ///
  /// 知识库/笔记/本地文件根列表属于左侧导航枢纽，不会生成标签，
  /// 因此这里使用具体文档路由来验证标签行为。
  Future<void> openInTab(
    WidgetTester tester,
    ProviderContainer container,
    String route,
  ) async {
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    container.read(workbenchTabsProvider.notifier).openPath(route);
    router.go(route);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }

  /// 标签栏验证用的真实内容路由（非导航枢纽）。
  const String contentRoute = '/documents/doc-tab';

  testWidgets('工作台外壳渲染标签栏与分栏容器', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);

    expect(find.byType(WorkbenchTabStrip), findsOneWidget);
    expect(find.byType(EditorColumnsLayout), findsOneWidget);
    expect(container.read(workbenchTabsProvider).tabCount, 1);
    expect(container.read(workbenchTabsProvider).columns, hasLength(1));
  });

  testWidgets('新建标签菜单只列需要开成标签的页面', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);

    await tester.tap(find.byTooltip('新建标签'));
    for (int index = 0; index < 6; index += 1) {
      await tester.pump(const Duration(milliseconds: 80));
    }

    final List<String?> routes = tester
        .widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>))
        .map((PopupMenuItem<String> item) => item.value)
        .toList();
    expect(routes, <String>[
      AppRoutes.dashboard,
      AppRoutes.search,
      AppRoutes.recentNotes,
      AppRoutes.tagsManage,
      AppRoutes.links,
      AppRoutes.noteGraph,
      AppRoutes.attachments,
      AppRoutes.trash,
      AppRoutes.assistantMemoryGraph,
      AppRoutes.recentMessages,
      AppRoutes.dataTransfer,
    ]);
    // 活动栏一级入口、数据空间、设置与主题库已有常驻入口，不在菜单里重复。
    for (final String label in <String>[
      'AGENT',
      '知识库',
      '笔记',
      '本地文件',
      '待办',
      '数据空间',
      '设置',
      '主题库',
    ]) {
      expect(
        find.descendant(
          of: find.byType(PopupMenuItem<String>),
          matching: find.text(label),
        ),
        findsNothing,
        reason: label,
      );
    }
  });

  testWidgets('活动栏只切换左侧导航域，不打开新标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final String activeTabId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .activeTab!
        .id;

    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.tabCount, 1, reason: '点击活动栏不应新建标签');
    expect(session.activeColumn?.activeTab?.id, activeTabId);
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.documents,
      reason: '活动栏切换的是左侧导航域',
    );
    expect(find.byType(DocumentsPage), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动栏入口在鼠标轻微移动下仍可单击切换导航域', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final Finder notes = find.byTooltip('笔记');
    final Offset center = tester.getCenter(notes);
    // 真实鼠标点击常带 1~3px 抖动；立即起拖的排序把手会把这种点击吞成拖拽，
    // 导致切换入口时要连点两次。这里锁住「轻微移动仍然是单击」。
    final TestGesture gesture = await tester.startGesture(
      center,
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(3, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.notes,
      reason: '按下后的小幅抖动不应把点击识别成拖拽排序',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('列表面板可收起与展开，收起后编辑区占满整行', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final Finder resizer = find.byKey(
      const ValueKey<String>('desktop-navigation-resizer'),
    );
    final Finder editor = find.byType(EditorColumnsLayout);
    expect(resizer, findsOneWidget, reason: '默认展开');
    expect(container.read(desktopSidebarExpandedProvider), isTrue);
    final double expandedWidth = tester.getSize(editor).width;

    container.read(desktopSidebarExpandedProvider.notifier).toggle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopSidebarExpandedProvider), isFalse);
    expect(resizer, findsNothing, reason: '收起后面板不再占位');
    expect(
      tester.getSize(editor).width,
      greaterThan(expandedWidth),
      reason: '收起后编辑区向左占满，宽度变大',
    );

    container.read(desktopSidebarExpandedProvider.notifier).toggle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopSidebarExpandedProvider), isTrue);
    expect(resizer, findsOneWidget);
    expect(tester.getSize(editor).width, closeTo(expandedWidth, 0.01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('面板收起时点击导航入口自动展开', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    container.read(desktopSidebarExpandedProvider.notifier).toggle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopSidebarExpandedProvider), isFalse);

    // 收起状态下点活动栏入口：应重新展开，否则界面上没有任何变化。
    await tester.tap(find.byTooltip('待办'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopSidebarExpandedProvider), isTrue);
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.todos);
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动栏一级图标固定为窄条，不再显示文字', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final Finder sidebar = find.byKey(
      const ValueKey<String>('desktop-sidebar'),
    );
    expect(tester.getSize(sidebar).width, AppLayout.sidebarCollapsed);
    // 名称只保留在悬停提示里：活动栏自身的子树不再渲染入口文字。
    for (final DesktopDestination item in DesktopDestinations.rail) {
      expect(
        find.descendant(of: sidebar, matching: find.text(item.label)),
        findsNothing,
        reason: '一级入口 ${item.label} 只保留图标与提示',
      );
      expect(
        find.byTooltip(item.label),
        findsOneWidget,
        reason: '一级入口 ${item.label} 的说明在悬停提示里',
      );
    }
    // 面板展开与否都不改变图标条宽度。
    container.read(desktopSidebarExpandedProvider.notifier).toggle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getSize(sidebar).width, AppLayout.sidebarCollapsed);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击活动栏终端入口切到左侧会话列表并在编辑区打开终端页', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );

    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      router.state.uri.path,
      AppRoutes.terminal,
      reason: '终端画面在编辑区标签里，点击入口应打开或激活它',
    );
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.terminal,
    );
    expect(container.read(workbenchTabsProvider).tabCount, 2);
    // 左侧导航面板承载会话列表，编辑区标签承载终端画面。
    expect(find.byType(TerminalNavigationPane), findsOneWidget);
    expect(find.text('还没有会话。点击右上角的「+」，选择一种终端类型开始。'), findsOneWidget);
    expect(find.byType(TerminalPage), findsOneWidget);
    expect(find.text('还没有终端'), findsOneWidget);

    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      container.read(workbenchTabsProvider).tabCount,
      2,
      reason: '重复点击不应新建标签',
    );
    expect(find.byType(TerminalNavigationPane), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('终端标签已存在时，从其它导航面板点回终端只激活原标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);

    // 先打开终端标签。
    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(workbenchTabsProvider).tabCount, 2);

    // 切到笔记面板：只换左侧列表，编辑区的终端标签保持不动。
    await tester.tap(find.byTooltip('笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.notes);
    expect(container.read(workbenchTabsProvider).tabCount, 2);
    expect(find.byType(TerminalNavigationPane), findsNothing);

    // 点回终端：列表切回来并激活已有的终端标签，不重复新建。
    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(workbenchTabsProvider).tabCount, 2);
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.terminal,
    );
    expect(find.byType(TerminalNavigationPane), findsOneWidget);
    expect(find.byType(TerminalPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从其它导航面板点终端标签，左侧栏跟随回终端入口', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);

    // 先打开终端标签，再切到笔记面板（只换左侧列表，终端标签仍在）。
    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byTooltip('笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.notes);
    expect(find.byType(TerminalNavigationPane), findsNothing);

    // 点终端标签：左侧栏跟随回终端入口，列表重新可见。
    final WorkbenchTab terminalTab = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .tabs
        .firstWhere(
          (WorkbenchTab tab) => tab.kind == WorkbenchTabKind.terminal,
        );
    final Finder tabFinder = find.byWidgetPredicate(
      (Widget widget) =>
          widget is Tooltip && widget.message == terminalTab.title,
    );
    expect(tabFinder, findsWidgets);
    await tester.tap(tabFinder.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.terminal,
      reason: '点终端标签后左侧栏回到终端入口',
    );
    expect(find.byType(TerminalNavigationPane), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击活动栏远程文件入口切到左侧连接面板并在编辑区打开页面', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );

    await tester.tap(find.byTooltip('远程文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(router.state.uri.path, AppRoutes.remoteFiles);
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.remoteFiles,
    );
    expect(container.read(workbenchTabsProvider).tabCount, 2);
    // 左侧导航面板承载当前连接与已保存连接，编辑区标签承载远端目录浏览。
    expect(find.byType(RemoteFilesNavigationPane), findsOneWidget);
    expect(find.byTooltip('新建连接'), findsOneWidget);
    expect(find.byType(RemoteFilesPage), findsOneWidget);
    expect(find.text('还没有连接远程主机'), findsOneWidget);
    // 导航面板与编辑区同高：面板里的动作条要贴在窗口下沿。
    final Rect navRect = tester.getRect(find.byType(RemoteFilesNavigationPane));
    expect(
      navRect.height,
      tester.getRect(find.byType(EditorColumnsLayout)).height,
    );

    await tester.tap(find.byTooltip('远程文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      container.read(workbenchTabsProvider).tabCount,
      2,
      reason: '重复点击不应新建标签',
    );
    expect(find.byType(RemoteFilesNavigationPane), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点远程文件标签后左侧栏跟随回远程文件入口', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);

    await tester.tap(find.byTooltip('远程文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byTooltip('笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.notes);
    expect(find.byType(RemoteFilesNavigationPane), findsNothing);

    final WorkbenchTab remoteTab = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .tabs
        .firstWhere(
          (WorkbenchTab tab) => tab.kind == WorkbenchTabKind.remoteFiles,
        );
    final Finder tabFinder = find.byWidgetPredicate(
      (Widget widget) => widget is Tooltip && widget.message == remoteTab.title,
    );
    expect(tabFinder, findsWidgets);
    await tester.tap(tabFinder.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.remoteFiles,
      reason: '点远程文件标签后左侧栏回到远程文件入口',
    );
    expect(find.byType(RemoteFilesNavigationPane), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('更多菜单在编辑区打开页面并新增标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-navigation-more')),
    );
    await tester.pumpAndSettle();
    expect(find.text('AI 记忆图谱'), findsNothing);
    expect(find.text('主题库'), findsNothing);
    expect(find.text('设置…'), findsNothing);
    expect(find.text('活动栏展开'), findsNothing);
    expect(find.text('活动栏紧凑'), findsNothing);
    await tester.tap(find.text('搜索').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.tabCount, 2);
    expect(
      session.columns.single.tabs.map((WorkbenchTab tab) => tab.path),
      contains(AppRoutes.search),
    );
    expect(
      find.descendant(
        of: find.byType(WorkbenchTabStrip),
        matching: find.text('搜索'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('标签支持鼠标中键关闭', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);
    expect(container.read(workbenchTabsProvider).tabCount, 2);

    final Finder tabTitle = find.descendant(
      of: find.byType(WorkbenchTabStrip),
      matching: find.text('文档'),
    );
    await tester.tap(tabTitle, buttons: kMiddleMouseButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(container.read(workbenchTabsProvider).tabCount, 1);
    expect(find.byType(WorkbenchTabStrip), findsOneWidget);
  });

  testWidgets('标签栏一键关闭全部标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);
    expect(container.read(workbenchTabsProvider).tabCount, 2);

    await tester.tap(find.byTooltip('关闭全部标签'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.tabCount, 1);
    expect(session.columns, hasLength(1));
    expect(session.columns.single.activeTab?.path, AppRoutes.dashboard);
  });

  testWidgets('快捷键 Ctrl+W 关闭当前标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);
    expect(container.read(workbenchTabsProvider).tabCount, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(container.read(workbenchTabsProvider).tabCount, 1);
  });

  testWidgets('拆分分栏与标签分组反映到界面', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);

    final WorkbenchTabsController controller = container.read(
      workbenchTabsProvider.notifier,
    );
    final String columnId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .id;
    final String tabId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .activeTab!
        .id;
    expect(controller.splitColumnToNewColumn(columnId), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.byType(WorkbenchTabStrip), findsNWidgets(2));

    controller.createGroup(<String>[tabId], name: '写作');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('写作'), findsOneWidget);
  });

  testWidgets('关系图谱渲染节点与引用', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle? session = container
        .read(activeSpaceSessionProvider)
        .value;
    expect(session, isNotNull);
    final int now = DateTime.now().millisecondsSinceEpoch;
    await tester.runAsync(() async {
      await session!.content.insert(
        ContentEntity(
          id: 'graph-a',
          kind: ContentKind.document,
          title: '节点 A',
          createdMs: now,
          updatedMs: now,
        ),
      );
      await session.content.insert(
        ContentEntity(
          id: 'graph-b',
          kind: ContentKind.note,
          title: '节点 B',
          createdMs: now,
          updatedMs: now,
        ),
      );
      await session.links.addLink(
        ContentLink(sourceId: 'graph-a', targetId: 'graph-b', createdMs: now),
      );
    });

    appRouter.go(AppRoutes.noteGraph);
    for (int index = 0; index < 12; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    // 默认视图是按笔记列出的引用列表，先切到图谱再验证画布与缩放。
    await tester.tap(find.text('图谱'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    expect(tester.takeException(), isNull);
    expect(find.textContaining('个节点'), findsOneWidget);
    expect(find.textContaining('条引用'), findsOneWidget);
    expect(find.byTooltip('放大'), findsOneWidget);
    expect(find.byTooltip('缩小'), findsOneWidget);
    expect(find.byTooltip('适应窗口'), findsWidgets);

    final InteractiveViewer viewer = tester.widget<InteractiveViewer>(
      find.byType(InteractiveViewer),
    );
    final TransformationController transform = viewer.transformationController!;
    final List<double> beforePan = List<double>.of(transform.value.storage);
    final Offset dragStart =
        tester.getTopLeft(find.byType(InteractiveViewer)) +
        const Offset(24, 24);
    await tester.dragFrom(dragStart, const Offset(90, 60));
    await tester.pump();
    expect(
      transform.value.storage,
      isNot(equals(beforePan)),
      reason: '拖拽空白区域应平移图谱',
    );
    final double beforeZoom = transform.value.storage[0].abs();
    await tester.tap(find.byTooltip('放大'));
    await tester.pump();
    expect(transform.value.storage[0].abs(), greaterThan(beforeZoom));

    await tester.tap(find.text('重新布局'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('个节点'), findsOneWidget);
  });

  testWidgets('保存正文双链后图谱自动刷新', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final SpaceSessionHandle? session = container
        .read(activeSpaceSessionProvider)
        .value;
    expect(session, isNotNull);
    final DocumentsController documents = container.read(
      documentsProvider.notifier,
    );
    final ContentEntity source = (await tester.runAsync(
      () => documents.createNote(title: '链接源'),
    ))!;
    await tester.pump();
    final ContentEntity target = (await tester.runAsync(
      () => documents.createNote(title: '链接目标'),
    ))!;
    await tester.pump();

    appRouter.go(AppRoutes.noteGraph);
    for (int index = 0; index < 10; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    // 默认显示全部节点：还没有引用时两篇笔记也都在图上。
    expect(find.text('2 个节点'), findsOneWidget, reason: '默认显示全部节点');

    await tester.runAsync(() async {
      await session!.content.writeBody(
        ContentBody(
          contentId: source.id,
          body: '[链接目标](notemark://documents/${target.id})',
          updatedMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    });
    container.invalidate(knowledgeSnapshotProvider);
    for (int index = 0; index < 12; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(tester.takeException(), isNull);
    expect(find.text('2 个节点'), findsOneWidget);
    expect(find.text('1 条引用'), findsOneWidget);
  });

  testWidgets('待办可从面板进入新建页面，创建后出现在列表中', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    // 活动栏只切左侧导航域，不新增标签；待办面板在左侧呈现。
    await tester.tap(find.byTooltip('待办'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      container.read(workbenchTabsProvider).tabCount,
      1,
      reason: '活动栏切换不新增标签',
    );
    expect(find.byType(TodosPage), findsOneWidget);

    // 新建入口在面板头部：点击进入独立二级页面，不在面板内就地输入。
    final Finder newTask = find.byKey(const ValueKey<String>('todos-new-task'));
    expect(newTask, findsOneWidget);
    await tester.tap(newTask);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('NEW TASK · 新建待办'), findsNothing);
    expect(find.text('新建待办'), findsWidgets);

    final Finder title = find.byKey(const ValueKey<String>('todo-new-title'));
    expect(title, findsOneWidget);
    await tester.enterText(title, '测试待办');
    await tester.tap(find.byKey(const ValueKey<String>('todo-new-submit')));
    for (int index = 0; index < 10; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }

    expect(tester.takeException(), isNull);
    final AsyncValue<List<TodoItem>> todos = container.read(todosProvider);
    expect(
      todos.value?.any((TodoItem item) => item.title == '测试待办'),
      isTrue,
      reason: '新建的待办应写入数据空间',
    );
    expect(
      find.descendant(of: find.byType(TodosPage), matching: find.text('测试待办')),
      findsOneWidget,
    );
  });

  testWidgets('上下分栏下搜索、文档与待办页面无溢出', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController controller = container.read(
      workbenchTabsProvider.notifier,
    );
    final String columnId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .id;
    expect(
      controller.splitColumnToNewColumn(
        columnId,
        axis: WorkbenchSplitAxis.vertical,
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: '拆分后空栏布局溢出');

    for (final String route in <String>[
      AppRoutes.search,
      AppRoutes.documents,
      AppRoutes.todos,
    ]) {
      controller.openPath(route);
      for (int index = 0; index < 10; index += 1) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(tester.takeException(), isNull, reason: '$route 在上下分栏中溢出');
    }

    // 新建待办走二级页面：从待办面板点新建进入表单页。
    final Finder newTask = find.byKey(const ValueKey<String>('todos-new-task'));
    expect(newTask, findsOneWidget);
    await tester.tap(newTask);
    for (int index = 0; index < 10; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    final Finder composer = find.byKey(
      const ValueKey<String>('todo-new-title'),
    );
    expect(composer, findsOneWidget);
    await tester.enterText(composer, '分栏中的待办');
    await tester.tap(find.byKey(const ValueKey<String>('todo-new-submit')));
    for (int index = 0; index < 10; index += 1) {
      await tester.pump(const Duration(milliseconds: 60));
    }
    expect(tester.takeException(), isNull);
    expect(
      container
          .read(todosProvider)
          .value
          ?.any((TodoItem item) => item.title == '分栏中的待办'),
      isTrue,
    );
  });

  testWidgets('所有标签页在上下分栏下无界面异常', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(
      tester,
      width: 1280,
      height: 860,
    );
    final WorkbenchTabsController controller = container.read(
      workbenchTabsProvider.notifier,
    );
    final String columnId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .id;
    expect(
      controller.splitColumnToNewColumn(
        columnId,
        axis: WorkbenchSplitAxis.vertical,
      ),
      isTrue,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull, reason: '拆分分栏时出现界面异常');

    for (final String route in <String>[
      for (final DesktopDestination item in DesktopDestinations.all) item.route,
    ]) {
      controller.openPath(route);
      for (int index = 0; index < 12; index += 1) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(tester.takeException(), isNull, reason: '打开 $route 时出现界面异常');

      final WorkbenchTab? opened = container
          .read(workbenchTabsProvider)
          .activeColumn
          ?.activeTab;
      if (opened != null) {
        controller.closeTab(opened.id);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(tester.takeException(), isNull, reason: '关闭 $route 后出现界面异常');
    }

    // Riverpod 在容器整棵销毁时会报告仍在加载的跨标签设置流，这是测试收尾事件。
    await tester.pumpWidget(const SizedBox.shrink());
    final Object? shutdownError = tester.takeException();
    if (shutdownError != null) {
      expect(
        shutdownError.toString(),
        contains('disposed during loading state'),
        reason: '销毁测试容器时出现非生命周期异常',
      );
    }
  });

  testWidgets('所有标签页在三栏窄宽度下无界面异常', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(
      tester,
      width: 1280,
      height: 820,
    );
    final WorkbenchTabsController controller = container.read(
      workbenchTabsProvider.notifier,
    );
    final String columnId = container
        .read(workbenchTabsProvider)
        .columns
        .first
        .id;
    for (int index = 0; index < 2; index += 1) {
      expect(controller.splitColumnToNewColumn(columnId), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(container.read(workbenchTabsProvider).columns, hasLength(3));
    expect(tester.takeException(), isNull, reason: '三栏拆分时出现界面异常');

    for (final String route in <String>[
      for (final DesktopDestination item in DesktopDestinations.all) item.route,
    ]) {
      controller.openPath(route);
      for (int index = 0; index < 12; index += 1) {
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(tester.takeException(), isNull, reason: '窄分栏中打开 $route 时出现界面异常');

      final WorkbenchTab? opened = container
          .read(workbenchTabsProvider)
          .activeColumn
          ?.activeTab;
      if (opened != null) {
        controller.closeTab(opened.id);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(tester.takeException(), isNull, reason: '窄分栏中关闭 $route 后出现界面异常');
    }

    await tester.pumpWidget(const SizedBox.shrink());
    final Object? shutdownError = tester.takeException();
    if (shutdownError != null) {
      expect(
        shutdownError.toString(),
        contains('disposed during loading state'),
        reason: '销毁测试容器时出现非生命周期异常',
      );
    }
  });

  testWidgets('标签拖到分组头上即可加入分组', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await openInTab(tester, container, contentRoute);

    final WorkbenchTabsController controller = container.read(
      workbenchTabsProvider.notifier,
    );
    final List<WorkbenchTab> tabsInColumn = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .tabs;
    final WorkbenchTab dashboardTab = tabsInColumn.firstWhere(
      (WorkbenchTab tab) => tab.path == AppRoutes.dashboard,
    );
    final WorkbenchTab documentTab = tabsInColumn.firstWhere(
      (WorkbenchTab tab) => tab.path == contentRoute,
    );
    controller.createGroup(<String>[dashboardTab.id], name: '写作');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final String groupId = container
        .read(workbenchTabsProvider)
        .groups
        .single
        .id;

    final Finder source = find.descendant(
      of: find.byType(WorkbenchTabStrip),
      matching: find.text('文档'),
    );
    final Finder target = find.text('写作');
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(source),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(-24, 0));
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      container.read(workbenchTabsProvider).findTab(documentTab.id)?.groupId,
      groupId,
    );
  });

  testWidgets('恢复上次会话的分栏与标签', (WidgetTester tester) async {
    final WorkbenchSession restored = WorkbenchSession(
      columns: <WorkbenchColumn>[
        WorkbenchColumn(
          id: 'c1',
          tabs: <WorkbenchTab>[
            WorkbenchTab(id: 't1', path: AppRoutes.dashboard, title: '工作台'),
          ],
          activeTabId: 't1',
        ),
        WorkbenchColumn(
          id: 'c2',
          tabs: <WorkbenchTab>[
            WorkbenchTab(id: 't2', path: AppRoutes.todos, title: '待办'),
          ],
          activeTabId: 't2',
          flex: 2,
        ),
      ],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'c2',
    );
    final ProviderContainer container = await pumpApp(
      tester,
      initialSession: restored,
    );

    expect(container.read(workbenchTabsProvider).columns, hasLength(2));
    expect(find.byType(WorkbenchTabStrip), findsNWidgets(2));
    expect(
      container
          .read(workbenchTabsProvider)
          .columns
          .expand((WorkbenchColumn column) => column.tabs)
          .length,
      2,
    );
  });

  testWidgets('侧边栏主要页面可打开且无布局异常', (WidgetTester tester) async {
    await pumpApp(tester);
    expect(find.byTooltip('终端'), findsOneWidget);
    expect(find.byTooltip('任务中心'), findsNothing);
    const List<String> labels = <String>['知识库', '笔记', '终端', '待办', '搜索', '数据空间'];
    for (final String label in labels) {
      if (find.byTooltip(label).evaluate().isEmpty) {
        await tester.tap(
          find.byKey(const ValueKey<String>('desktop-navigation-more')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
      } else {
        await tester.tap(find.byTooltip(label));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.takeException(), isNull, reason: '打开 $label 页面出现异常');
    }
  });

  testWidgets('活动栏底部设置入口打开模态', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-activity-/settings')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('主题模式'), findsOneWidget);
    expect(container.read(workbenchTabsProvider).tabCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最小窗口下主要页面无布局异常', (WidgetTester tester) async {
    await pumpApp(tester, width: 960, height: 620);
    const List<String> labels = <String>['知识库', '笔记', '待办', '搜索', '数据空间'];
    for (final String label in labels) {
      if (find.byTooltip(label).evaluate().isEmpty) {
        await tester.tap(
          find.byKey(const ValueKey<String>('desktop-navigation-more')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(label).last);
      } else {
        await tester.tap(find.byTooltip(label));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 220));
      expect(tester.takeException(), isNull, reason: '最小窗口打开 $label 出现异常');
    }
  });

  testWidgets('多标签时标签宽度在合理区间内压缩', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    for (final String route in <String>[
      AppRoutes.documents,
      AppRoutes.todos,
      AppRoutes.notes,
      AppRoutes.library,
      AppRoutes.settings,
      AppRoutes.search,
    ]) {
      tabs.openPath(route);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String firstId = session.columns.single.tabs.first.id;
    final ui.Size size = tester.getSize(
      find.byKey(ValueKey<String>('workbench-tab-$firstId')),
    );
    expect(size.width, lessThan(232));
    expect(size.width, greaterThanOrEqualTo(120));
  });

  testWidgets('标签溢出时出现左右滚动按钮', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    // 每个路径都是独立标签；14 个足以超出 1400 宽窗口的标签条。
    for (var index = 0; index < 14; index++) {
      tabs.openPath('/settings?section=$index');
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    final Finder rightArrow = find.byKey(
      const ValueKey<String>('tab-scroll-right'),
    );
    expect(rightArrow, findsOneWidget);
    await tester.tap(rightArrow, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    final Finder leftArrow = find.byKey(
      const ValueKey<String>('tab-scroll-left'),
    );
    expect(leftArrow, findsOneWidget);
  });

  testWidgets('Ctrl+Tab 循环切换活动标签', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.documents)
      ..openPath(AppRoutes.todos)
      ..openPath(AppRoutes.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));

    final String? before = container
        .read(workbenchTabsProvider)
        .activeColumn
        ?.activeTabId;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    final String? after = container
        .read(workbenchTabsProvider)
        .activeColumn
        ?.activeTabId;
    expect(after, isNot(before));
  });

  testWidgets('实时缩放窗口时标签宽度直接跟随布局', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    for (int index = 0; index < 5; index++) {
      tabs.openPath('/search?q=resize-$index');
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    final String id = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .activeTabId;
    final Finder chip = find.byKey(ValueKey<String>('workbench-tab-$id'));
    tester.view.physicalSize = const ui.Size(1250, 900);
    await tester.pump();
    final double immediate = tester.getSize(chip).width;
    await tester.pump(const Duration(milliseconds: 320));
    expect(
      tester.getSize(chip).width,
      immediate,
      reason: '窗口每像素更新时不应再为每个标签追加 200ms 宽度动画',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动标签有底部指示线，悬停不改变标签占位也不弹跳', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.documents)
      ..openPath(AppRoutes.todos);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String activeId = session.activeColumn!.activeTabId;
    final Finder chip = find.byKey(ValueKey<String>('workbench-tab-$activeId'));

    // 活动标签的底座有 2px 底部指示线（聚焦分栏）。
    final Finder surface = find.descendant(
      of: chip,
      matching: find.byType(AnimatedContainer),
    );
    final bool hasIndicator = surface.evaluate().any((Element element) {
      final Widget widget = element.widget;
      if (widget is! AnimatedContainer) return false;
      final BoxDecoration? decoration = widget.decoration as BoxDecoration?;
      final BorderSide? bottom = decoration?.border?.bottom;
      return bottom != null && bottom.width > 0;
    });
    expect(hasIndicator, isTrue, reason: '活动标签应有底部选中指示线');

    // 扁平风下悬停只换底色，不做缩放弹跳，也不改变 render box 的布局尺寸。
    expect(
      find.descendant(of: chip, matching: find.byType(AnimatedScale)),
      findsNothing,
      reason: '标签不应保留悬停/按下的缩放弹跳',
    );
    final ui.Size before = tester.getSize(chip);
    final Offset center = tester.getCenter(chip);
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(center);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getSize(chip), before, reason: '悬停不应改变标签占位');
    await gesture.down(center);
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.getSize(chip), before, reason: '按下不应改变标签占位');
    await gesture.up();
    await gesture.removePointer();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签命中区与可见背景一致，上方空隙不触发拖动', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.documents)
      ..openPath(AppRoutes.todos);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String activeId = session.activeColumn!.activeTabId;
    final WorkbenchTab inactive = session.activeColumn!.tabs.firstWhere(
      (WorkbenchTab tab) => tab.id != activeId,
    );
    final Finder chip = find.byKey(
      ValueKey<String>('workbench-tab-${inactive.id}'),
    );

    final RenderBox chipBox = tester.renderObject(chip);
    // 扁平标签本体就是唯一的 AnimatedContainer（有固定高度），没有背景块或圆角。
    final RenderBox visibleBox = tester.renderObject<RenderBox>(
      find.descendant(of: chip, matching: find.byType(AnimatedContainer)).first,
    );
    final Rect visible =
        visibleBox.localToGlobal(Offset.zero) & visibleBox.size;
    // 命中区与可见标签同高：标签上方的透明 margin 已移除，点外围不再算到标签上。
    expect(
      chipBox.size.height,
      closeTo(visible.height, 1),
      reason: '标签命中盒应与可见背景一致，不应多出透明 margin',
    );

    // 在可见背景正上方 2px 的空隙按下并拖动，不应把标签拖成半透明灰。
    final Offset outside = Offset(visible.center.dx, visible.top - 2);
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(outside);
    await tester.pump();
    await gesture.down(outside);
    await tester.pump();
    await gesture.moveBy(const Offset(14, 0));
    await tester.pump();
    expect(
      find.byWidgetPredicate((Widget w) => w is Opacity && w.opacity == 0.35),
      findsNothing,
      reason: '标签上方空隙不属于命中区，按下拖动不应触发标签拖拽变灰',
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('固定标签收缩为图标宽度并保留宽度过渡', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.documents)
      ..openPath(AppRoutes.todos);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String todosId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todos)
        .id;
    final Finder chip = find.byKey(ValueKey<String>('workbench-tab-$todosId'));
    final AnimatedContainer animated = tester.widget<AnimatedContainer>(
      find.descendant(of: chip, matching: find.byType(AnimatedContainer)).first,
    );
    expect(
      animated.duration,
      greaterThanOrEqualTo(const Duration(milliseconds: 200)),
    );

    tabs.togglePinned(todosId);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final WorkbenchTab? pinned = container
        .read(workbenchTabsProvider)
        .findTab(todosId);
    expect(pinned?.pinned, isTrue);
    expect(tester.getSize(chip).width, lessThan(50));
  });

  testWidgets('文档标签未保存时显示圆点', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(
      tester,
      extraOverrides: <dynamic>[
        documentEditorProvider('doc1')
            .overrideWith(() => _DirtyDocumentEditor()),
      ],
    );
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs.openPath('/documents/doc1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String tabId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == '/documents/doc1')
        .id;
    expect(find.byKey(ValueKey<String>('tab-dirty-$tabId')), findsOneWidget);
  });

  testWidgets('保存后圆点延时收起，连续未保存时不闪灭', (WidgetTester tester) async {
    final _ToggleDirtyDocumentEditor editor = _ToggleDirtyDocumentEditor();
    final ProviderContainer container = await pumpApp(
      tester,
      extraOverrides: <dynamic>[
        documentEditorProvider('doc1').overrideWith(() => editor),
      ],
    );
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs.openPath('/documents/doc1');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String tabId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == '/documents/doc1')
        .id;
    final Finder dot = find.byKey(ValueKey<String>('tab-dirty-$tabId'));
    expect(dot, findsOneWidget, reason: '未保存时圆点常亮');

    // 保存完成：圆点不立刻消失，避免逐次保存闪灭。
    editor.markSaved();
    await tester.pump();
    expect(
      container.read(documentEditorProvider('doc1')).value?.dirty,
      isFalse,
      reason: '脏标记已翻转为已保存',
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(dot, findsOneWidget, reason: '保存完成后圆点仍保持一小会儿');

    // 保持时间结束才收起；交叉淡入的旧内容要走完过渡才会离场。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 200));
    expect(dot, findsNothing, reason: '保持时间结束后圆点收起');
  });

  testWidgets('拖标签到空白分栏完成跨栏移动', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs
      ..openPath(AppRoutes.documents)
      ..openPath(AppRoutes.todos);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String sourceColumnId = session.columns.single.id;
    final String todosId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todos)
        .id;
    expect(tabs.splitColumnToNewColumn(sourceColumnId), isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final WorkbenchSession split = container.read(workbenchTabsProvider);
    final String emptyColumnId = split.columns.last.id;
    expect(split.columns.last.tabs, isEmpty);

    final Rect target = tester.getRect(
      find.byKey(ValueKey<String>('workbench-region-$emptyColumnId')),
    );
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(find.byKey(ValueKey<String>('workbench-tab-$todosId'))),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(20, 12));
    await drag.moveTo(target.center);
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));

    final WorkbenchSession after = container.read(workbenchTabsProvider);
    expect(after.columns.length, 2);
    expect(
      after.columns.last.tabs.map((WorkbenchTab tab) => tab.id),
      contains(todosId),
    );
    expect(
      after.columns.first.tabs.map((WorkbenchTab tab) => tab.id),
      isNot(contains(todosId)),
    );
  });
}

class _DirtyDocumentEditor extends DocumentEditorController {
  _DirtyDocumentEditor() : super('doc1');

  @override
  Future<DocumentEditorState> build() async =>
      const DocumentEditorState(dirty: true, loading: false, text: '未保存正文');
}

/// 可在测试里翻转脏标记的文档控制器：用来验证保存后圆点的收起时机。
class _ToggleDirtyDocumentEditor extends DocumentEditorController {
  _ToggleDirtyDocumentEditor() : super('doc1');

  @override
  Future<DocumentEditorState> build() async =>
      const DocumentEditorState(dirty: true, loading: false, text: '未保存正文');

  void markSaved() {
    state = const AsyncData(
      DocumentEditorState(dirty: false, loading: false, text: '未保存正文'),
    );
  }
}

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

class _CountingSettingsController extends SettingsController {
  int saves = 0;

  @override
  Future<AppSettings> build() async => const AppSettings();

  @override
  Future<void> saveSettings(AppSettings settings) async {
    saves++;
    state = AsyncData<AppSettings>(settings);
  }
}
