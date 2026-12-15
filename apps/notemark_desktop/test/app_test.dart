import 'package:material_ui/material_ui.dart';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/shell/desktop_destinations.dart';
import 'package:notemark_desktop/shared/desktop_window_frame.dart';
import 'package:notemark_desktop/shared/format.dart';

void main() {
  test('时间格式化', () {
    final int now = DateTime.now().millisecondsSinceEpoch;
    expect(formatTimestamp(0), '—');
    expect(formatTimestamp(now - 5000), '刚刚');
    expect(formatTimestamp(now - 5 * 60 * 1000), '5 分钟前');
  });

  test('主题构建', () {
    expect(NotemarkTheme.light().colorScheme.brightness, Brightness.light);
    expect(NotemarkTheme.dark().colorScheme.brightness, Brightness.dark);
  });

  test('启动装配创建默认空间', () async {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_bootstrap_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用，临时目录交由系统清理。
      }
    });
    final AppDiagnostics diagnostics = AppDiagnostics();
    final AppEnvironment environment = AppEnvironment(
      dataRoot: root.path,
      appVersion: 'test',
      platformLabel: 'test',
    );

    final AppDependencies dependencies = await createDependencies(
      environment,
      diagnostics,
    );
    final SpaceRegistryDocument document = await dependencies.registry.load();
    expect(document.spaces, hasLength(1));
    expect(document.activeId, document.spaces.single.id);
    expect(document.spaces.single.name, '我的空间');
    expect(File(p.join(root.path, 'registry.db')).existsSync(), isTrue);
    expect(File(p.join(root.path, 'user-settings.db')).existsSync(), isTrue);

    final AppDependencies second = await createDependencies(
      environment,
      diagnostics,
    );
    expect(
      (await second.registry.load()).spaces,
      hasLength(1),
      reason: '重复启动不应重复建空间',
    );
  });

  testWidgets('应用壳渲染工作台', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final Directory root = Directory.systemTemp.createTempSync('notemark_ui_');
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用，临时目录交由系统清理。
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
          desktopWindowFrameVisibleProvider.overrideWithValue(true),
          desktopWindowControllerProvider.overrideWithValue(_FakeWindow()),
        ],
        child: const NotemarkApp(),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('收起列表面板'), findsOneWidget);
    // 活动栏常驻内容入口：AGENT、笔记、知识库、待办、本地文件，只有图标。
    for (final String route in DesktopDestinations.railRoutes) {
      expect(
        find.byKey(ValueKey<String>('desktop-activity-$route')),
        findsOneWidget,
        reason: '活动栏常驻入口 $route',
      );
    }
    expect(find.text('主题库'), findsNothing);
    expect(find.text('全部标签'), findsNothing);
    // 其余一级入口（数据空间、搜索等）在「更多」菜单内可达。
    final Finder more = find.byKey(
      const ValueKey<String>('desktop-navigation-more'),
    );
    expect(more, findsOneWidget);
    await tester.tap(more, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('数据空间'), findsWidgets);
    expect(find.text('设置…'), findsNothing);
  });
}

class _FakeWindow extends DesktopWindowController {
  @override
  bool focused = true;
  @override
  bool maximized = false;
  @override
  bool alwaysOnTop = false;
  @override
  Future<void> startDragging() async {}
  @override
  Future<void> minimize() async {}
  @override
  Future<void> toggleMaximize() async => maximized = !maximized;
  @override
  Future<void> toggleAlwaysOnTop() async => alwaysOnTop = !alwaysOnTop;
  @override
  Future<void> close() async {}
}
