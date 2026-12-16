import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'package:notemark_desktop/shared/desktop_window_frame.dart';

void main() {
  testWidgets('共用标题栏保持34dip，按主题和激活状态着色', (WidgetTester tester) async {
    final _FakeWindow window = _FakeWindow();
    await _pumpFrame(tester, window: window);
    final Finder bar = find.byKey(const ValueKey<String>('desktop-title-bar'));
    expect(tester.getSize(bar).height, 34);
    expect(tester.widget<Material>(bar).color, AppPalette.lightTitleBar);
    for (final String menu in <String>['文件', '数据', '编辑', '视图', '窗口', '帮助']) {
      expect(find.text(menu), findsOneWidget);
      expect(
        DefaultTextStyle.of(tester.element(find.text(menu))).style.fontFamily,
        NotemarkTheme.bodyFont,
      );
    }
    window.setFocused(false);
    await tester.pump();
    expect(
      tester.widget<Material>(bar).color,
      AppPalette.lightTitleBarInactive,
    );
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(DesktopWindowFrame)),
    );
    await container
        .read(appSettingsProvider.notifier)
        .setThemePreference(ThemePreference.dark);
    await tester.pumpAndSettle();
    expect(tester.widget<Material>(bar).color, AppPalette.darkTitleBarInactive);
    window.setFocused(true);
    await tester.pump();
    expect(tester.widget<Material>(bar).color, AppPalette.darkTitleBar);
  });

  testWidgets('原生按钮和拖动区只调用可注入窗口接口', (WidgetTester tester) async {
    final _FakeWindow window = _FakeWindow();
    await _pumpFrame(tester, window: window);
    await tester.tap(find.byTooltip('最小化'));
    await tester.tap(find.byTooltip('最大化'));
    await tester.pumpAndSettle();
    expect(window.minimizeCalls, 1);
    expect(window.maximized, isTrue);
    await tester.tap(find.byTooltip('还原窗口'));
    await tester.pumpAndSettle();
    expect(window.maximized, isFalse);
    await tester.drag(
      find.byKey(const ValueKey<String>('desktop-title-drag-region')),
      const Offset(60, 0),
    );
    await tester.pumpAndSettle();
    expect(window.dragCalls, 1);
    await tester.tap(find.byTooltip('关闭窗口'));
    await tester.pumpAndSettle();
    expect(window.closeCalls, 1);
  });

  testWidgets('窗口菜单置顶状态和按钮状态同步', (WidgetTester tester) async {
    final _FakeWindow window = _FakeWindow();
    await _pumpFrame(tester, window: window);
    await tester.tap(find.text('窗口'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, '窗口置顶'));
    await tester.pumpAndSettle();
    expect(window.alwaysOnTop, isTrue);
    await tester.tap(find.text('窗口'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MenuItemButton, '取消置顶'), findsOneWidget);
  });

  testWidgets('帮助菜单只保留关于与快捷键', (WidgetTester tester) async {
    await _pumpFrame(tester);
    await tester.tap(find.text('帮助'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(MenuItemButton, '关于 Notemark'), findsOneWidget);
    expect(find.widgetWithText(MenuItemButton, '键盘快捷键'), findsOneWidget);
    expect(find.text('开源许可'), findsNothing);
    expect(find.text('查看许可'), findsNothing);
  });

  testWidgets('前进后退使用真实路由历史', (WidgetTester tester) async {
    final GoRouter router = await _pumpFrame(tester);
    final IconButton back = tester.widget<IconButton>(_windowButton('后退'));
    expect(back.onPressed, isNull);
    await tester.tap(find.text('文件'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, '新建文档'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, '数据空间'));
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.spaces);
    router.go(AppRoutes.search);
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.search);
    await tester.tap(find.byTooltip('后退'));
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.spaces);
    await tester.tap(find.byTooltip('前进'));
    await tester.pumpAndSettle();
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.search);
    await tester.tap(find.byTooltip('后退'));
    await tester.pumpAndSettle();
    router.go(AppRoutes.settings);
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(_windowButton('前进')).onPressed, isNull);
  });

  testWidgets('标题栏侧栏按钮与共用provider同步', (WidgetTester tester) async {
    await _pumpFrame(tester);
    final ProviderContainer container = ProviderScope.containerOf(
      tester.element(find.byType(DesktopWindowFrame)),
    );
    expect(container.read(desktopSidebarExpandedProvider), isTrue);
    await tester.tap(find.byTooltip('收起列表面板'));
    await tester.pumpAndSettle();
    expect(container.read(desktopSidebarExpandedProvider), isFalse);
    expect(find.byTooltip('展开列表面板'), findsOneWidget);
  });

  testWidgets('编辑菜单在失去菜单焦点后仍操作原文本输入', (WidgetTester tester) async {
    final TextEditingController text = TextEditingController();
    addTearDown(text.dispose);
    await _pumpFrame(tester, text: text);
    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '标题栏编辑');
    await tester.pump();
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    final MenuItemButton selectAll = tester.widget<MenuItemButton>(
      find.widgetWithText(MenuItemButton, '全选'),
    );
    expect(selectAll.onPressed, isNotNull);
    await tester.tap(find.widgetWithText(MenuItemButton, '全选'));
    await tester.pumpAndSettle();
    expect(
      text.selection,
      TextSelection(baseOffset: 0, extentOffset: text.text.length),
    );
  });

  testWidgets('系统标题栏平台不增加自绘标题栏', (WidgetTester tester) async {
    await _pumpFrame(tester, visible: false);
    expect(
      find.byKey(const ValueKey<String>('desktop-title-bar')),
      findsNothing,
    );
    expect(find.text('页面 /'), findsOneWidget);
  });
}

Finder _windowButton(String tooltip) => find.byWidgetPredicate(
  (Widget widget) => widget is IconButton && widget.tooltip == tooltip,
);

void _setTestSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<GoRouter> _pumpFrame(
  WidgetTester tester, {
  _FakeWindow? window,
  TextEditingController? text,
  bool visible = true,
}) async {
  _setTestSize(tester);
  final GoRouter router = GoRouter(
    routes: <RouteBase>[
      for (final String path in <String>[
        AppRoutes.dashboard,
        AppRoutes.documents,
        AppRoutes.search,
        AppRoutes.settings,
        AppRoutes.spaces,

        AppRoutes.noteGraph,
      ])
        GoRoute(
          path: path,
          builder: (BuildContext context, GoRouterState state) => Scaffold(
            body: text != null && path == AppRoutes.dashboard
                ? TextField(controller: text)
                : Text('页面 $path'),
          ),
        ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        desktopWindowFrameVisibleProvider.overrideWithValue(visible),
        desktopWindowControllerProvider.overrideWithValue(
          window ?? _FakeWindow(),
        ),
        activeSpaceSessionProvider.overrideWith((Ref ref) async => null),
        appSettingsProvider.overrideWith(_MemorySettings.new),
      ],
      child: _FrameTestApp(router: router),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

class _FrameTestApp extends ConsumerWidget {
  const _FrameTestApp({required this.router});
  final GoRouter router;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ThemePreference? preference = ref
        .watch(appSettingsProvider)
        .value
        ?.themePreference;
    return MaterialApp.router(
      theme: NotemarkTheme.light(),
      darkTheme: NotemarkTheme.dark(),
      themeMode: preference == ThemePreference.dark
          ? ThemeMode.dark
          : ThemeMode.light,
      routerConfig: router,
      builder: (BuildContext context, Widget? child) =>
          DesktopWindowFrame(router: router, child: child!),
    );
  }
}

class _MemorySettings extends SettingsController {
  @override
  Future<AppSettings> build() async => const AppSettings();
  @override
  Future<void> saveSettings(AppSettings settings) async =>
      state = AsyncData<AppSettings>(settings);
}

class _FakeWindow extends DesktopWindowController {
  @override
  bool focused = true;
  @override
  bool maximized = false;
  @override
  bool alwaysOnTop = false;
  int minimizeCalls = 0;
  int dragCalls = 0;
  int closeCalls = 0;
  void setFocused(bool value) {
    focused = value;
    notifyListeners();
  }

  @override
  Future<void> minimize() async => minimizeCalls++;
  @override
  Future<void> startDragging() async => dragCalls++;
  @override
  Future<void> close() async => closeCalls++;
  @override
  Future<void> toggleMaximize() async {
    maximized = !maximized;
    notifyListeners();
  }

  @override
  Future<void> toggleAlwaysOnTop() async {
    alwaysOnTop = !alwaysOnTop;
    notifyListeners();
  }
}
