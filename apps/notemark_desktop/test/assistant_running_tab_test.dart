import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:ui' as ui;
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_run_activity.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';

void main() {
  final WorkbenchTab conversation = WorkbenchTab(
    id: 'tab-conv',
    path: '/conversations/c-1',
    title: 'A',
  );
  final WorkbenchColumn column = WorkbenchColumn(
    id: 'col-1',
    tabs: <WorkbenchTab>[conversation],
    activeTabId: 'tab-conv',
  );
  final WorkbenchSession session = WorkbenchSession(
    columns: <WorkbenchColumn>[column],
    groups: const <WorkbenchTabGroup>[],
    activeColumnId: 'col-1',
  );

  testWidgets('图标主题色只在当前页与运行时出现，且切换即时刷新', (WidgetTester tester) async {
    // 两个会话标签：c-1 为当前活动页，c-2 为非活动页。
    final WorkbenchTab active = WorkbenchTab(
      id: 'tab-active',
      path: '/conversations/c-1',
      title: '当前',
    );
    final WorkbenchTab inactive = WorkbenchTab(
      id: 'tab-inactive',
      path: '/conversations/c-2',
      title: '后台',
    );
    final WorkbenchColumn twoColumn = WorkbenchColumn(
      id: 'col-icon',
      tabs: <WorkbenchTab>[active, inactive],
      activeTabId: 'tab-active',
    );
    final WorkbenchSession twoSession = WorkbenchSession(
      columns: <WorkbenchColumn>[twoColumn],
      groups: const <WorkbenchTabGroup>[],
      activeColumnId: 'col-icon',
    );

    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ProviderContainer container = ProviderContainer(
      overrides: [workbenchInitialSessionProvider.overrideWithValue(twoSession)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(body: WorkbenchTabStrip(column: twoColumn)),
        ),
      ),
    );
    await tester.pump();

    final Color primary = NotemarkTheme.light().colorScheme.primary;
    final Color gray = NotemarkTheme.light().colorScheme.onSurfaceVariant;

    // 取某个标签里静态图标的 IconTheme 颜色。
    Color iconColorOf(String tabId) {
      final Finder chip = find.byKey(ValueKey<String>('workbench-tab-$tabId'));
      final Finder staticIcon = find.descendant(
        of: chip,
        matching: find.byWidgetPredicate(
          (Widget widget) => widget is LucideIcon && widget.name != 'loader-circle',
        ),
      );
      return IconTheme.of(tester.element(staticIcon.first)).color!;
    }

    // 当前活动页主题色，非活动页灰色。
    expect(iconColorOf('tab-active'), primary, reason: '当前页图标应为主题色');
    expect(iconColorOf('tab-inactive'), gray, reason: '非当前页图标应为灰色');

    // 后台会话进入运行态：图标变旋转环且主题色，一次 pump 即刷新。
    container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-2', true);
    await tester.pump();
    final Finder runningInInactive = find.descendant(
      of: find.byKey(const ValueKey<String>('workbench-tab-tab-inactive')),
      matching: find.byWidgetPredicate(
        (Widget widget) => widget is LucideIcon && widget.name == 'loader-circle',
      ),
    );
    expect(runningInInactive, findsOneWidget, reason: '运行中的后台会话应显示旋转环');
    expect(
      IconTheme.of(tester.element(runningInInactive.first)).color,
      primary,
      reason: '运行中图标必须是主题色',
    );

    // 停止后立即回灰色，不卡在主题色。
    container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-2', false);
    await tester.pump();
    expect(iconColorOf('tab-inactive'), gray, reason: '停止运行后应立即恢复灰色，不卡死');

    // 悬停不改变图标颜色：非活动标签悬停、移出都应保持灰色，不能出现
    // 「hover 变主题色、移出后不恢复」的第三种假选中态。
    final TestGesture mouse = await tester.createGesture(
      kind: ui.PointerDeviceKind.mouse,
    );
    final Offset inactiveCenter = tester.getCenter(
      find.byKey(const ValueKey<String>('workbench-tab-tab-inactive')),
    );
    await mouse.addPointer(location: inactiveCenter);
    await mouse.moveTo(inactiveCenter);
    await tester.pump();
    // 先证明 hover 确实生效（关闭按钮出现），再断言图标颜色没被它带偏。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('workbench-tab-tab-inactive')),
        matching: find.byTooltip('关闭标签（鼠标中键）'),
      ),
      findsOneWidget,
      reason: '悬停应让关闭按钮出现，证明 hover 状态真的生效',
    );
    expect(
      iconColorOf('tab-inactive'),
      gray,
      reason: '悬停非活动标签，图标不应变主题色',
    );

    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    expect(
      iconColorOf('tab-inactive'),
      gray,
      reason: '移出后图标应保持灰色，不应卡在悬停色',
    );

    // 活动标签悬停、移出都始终保持主题色。
    final Offset activeCenter = tester.getCenter(
      find.byKey(const ValueKey<String>('workbench-tab-tab-active')),
    );
    await mouse.moveTo(activeCenter);
    await tester.pump();
    expect(
      iconColorOf('tab-active'),
      primary,
      reason: '悬停活动标签，图标仍为主题色',
    );
    await mouse.moveTo(const Offset(2, 2));
    await tester.pump();
    expect(
      iconColorOf('tab-active'),
      primary,
      reason: '移出活动标签，图标仍为主题色',
    );
  });

  testWidgets('助手会话运行时标签显示旋转动效，结束后恢复静态图标', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ProviderContainer container = ProviderContainer(
      overrides: [workbenchInitialSessionProvider.overrideWithValue(session)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(body: WorkbenchTabStrip(column: column)),
        ),
      ),
    );

    final Finder runningIcon = find.byWidgetPredicate(
      (Widget widget) => widget is LucideIcon && widget.name == 'loader-circle',
    );

    // 空闲时是静态图标，没有运行动效图标。
    expect(runningIcon, findsNothing);

    // 标记会话进入运行态后，标签图标切换为旋转环。
    container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-1', true);
    await tester.pump();
    expect(runningIcon, findsOneWidget);
    expect(find.byType(RotationTransition), findsWidgets);

    // 结束后恢复静态图标。
    container
        .read(assistantRunningConversationsProvider.notifier)
        .setRunning('c-1', false);
    await tester.pump();
    expect(runningIcon, findsNothing);
  });
}
