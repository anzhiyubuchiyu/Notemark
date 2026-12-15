import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/shell/resizable_navigation_pane.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';

void main() {
  testWidgets('侧栏累计位移、取消恢复、释放只保存一次', (tester) async {
    final List<double> commits = <double>[];
    int contentBuilds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.centerLeft,
            child: ResizableNavigationPane(
              savedWidth: 280,
              maximumWidth: 600,
              onCommit: commits.add,
              child: Builder(
                builder: (_) {
                  contentBuilds++;
                  return const ColoredBox(color: Colors.white);
                },
              ),
            ),
          ),
        ),
      ),
    );
    final Finder pane = find.byType(ResizableNavigationPane);
    final Finder handle = find.byKey(
      const ValueKey<String>('desktop-navigation-resizer'),
    );
    final TestGesture cancel = await tester.startGesture(
      tester.getCenter(handle),
      kind: PointerDeviceKind.mouse,
    );
    await cancel.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(tester.getSize(pane).width, closeTo(310, .1));
    for (int i = 0; i < 8; i++) {
      await cancel.moveBy(const Offset(6, 0));
    }
    await tester.pump();
    expect(tester.getSize(pane).width, closeTo(358, .1));
    expect(commits, isEmpty);
    expect(contentBuilds, 1);
    await cancel.cancel();
    await tester.pump();
    expect(tester.getSize(pane).width, 280);
    expect(commits, isEmpty);
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(handle),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(80, 0));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(commits, <double>[360]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  Future<ProviderContainer> pumpTabs(
    WidgetTester tester, {
    int count = 3,
    bool twoColumns = false,
  }) async {
    final ProviderContainer container = ProviderContainer(
      overrides: [
        workbenchInitialSessionProvider.overrideWithValue(
          WorkbenchSession(
            columns: <WorkbenchColumn>[
              WorkbenchColumn(
                id: 'left',
                tabs: <WorkbenchTab>[
                  for (int i = 0; i < count; i++)
                    WorkbenchTab(
                      id: 'tab-$i',
                      path: '/documents/$i',
                      title: '页 $i',
                    ),
                ],
                activeTabId: 'tab-0',
              ),
              if (twoColumns)
                WorkbenchColumn(
                  id: 'right',
                  tabs: <WorkbenchTab>[
                    WorkbenchTab(
                      id: 'target',
                      path: '/documents/target',
                      title: '目标文档',
                    ),
                  ],
                  activeTabId: 'target',
                ),
            ],
            groups: const <WorkbenchTabGroup>[],
            activeColumnId: 'left',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                final WorkbenchSession session = ref.watch(
                  workbenchTabsProvider,
                );
                return Column(
                  children: <Widget>[
                    for (final WorkbenchColumn column in session.columns)
                      SizedBox(
                        width: 700,
                        child: WorkbenchTabStrip(column: column),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return container;
  }

  Finder tab(String id) => find.byKey(ValueKey<String>('workbench-tab-$id'));

  testWidgets('标签上带轻微抖动的点击仍激活标签，不被吞成拖拽', (tester) async {
    final ProviderContainer container = await pumpTabs(tester);

    final TestGesture click = await tester.startGesture(
      tester.getCenter(tab('tab-1')),
      kind: PointerDeviceKind.mouse,
    );
    // 真实鼠标点击的 1~3px 抖动：旧识别器会把它当成拖拽，抬手后不激活标签。
    await click.moveBy(const Offset(3, 1));
    await tester.pump();
    await click.up();
    await tester.pump();

    expect(
      container.read(workbenchTabsProvider).columns.first.activeTabId,
      'tab-1',
      reason: '轻微移动不应把点击识别成拖拽',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签整体接收拖放且插入提示不推动目标', (tester) async {
    final ProviderContainer container = await pumpTabs(tester);
    final Rect before = tester.getRect(tab('tab-1'));
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(tab('tab-0')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(20, 0));
    await drag.moveTo(Offset(before.right - 12, before.center.dy));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getRect(tab('tab-1')), before);
    expect(
      container.read(workbenchTabsProvider).columns.first.tabs.first.id,
      'tab-0',
    );
    await drag.up();
    await tester.pump();
    expect(
      container
          .read(workbenchTabsProvider)
          .columns
          .first
          .tabs
          .map((tab) => tab.id),
      <String>['tab-1', 'tab-0', 'tab-2'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签可跨栏移动且取消时顺序保持', (tester) async {
    final ProviderContainer container = await pumpTabs(
      tester,
      twoColumns: true,
    );
    final Rect target = tester.getRect(tab('target'));
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(tab('tab-0')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveTo(Offset(target.right - 12, target.center.dy));
    await tester.pump();
    await drag.up();
    await tester.pump();
    expect(
      container
          .read(workbenchTabsProvider)
          .columns
          .last
          .tabs
          .map((tab) => tab.id),
      <String>['target', 'tab-0'],
    );
    final TestGesture cancel = await tester.startGesture(
      tester.getCenter(tab('tab-1')),
      kind: PointerDeviceKind.mouse,
    );
    await cancel.moveTo(tester.getCenter(tab('target')));
    await tester.pump();
    await cancel.cancel();
    await tester.pump();
    expect(
      container
          .read(workbenchTabsProvider)
          .columns
          .first
          .tabs
          .map((tab) => tab.id),
      <String>['tab-1', 'tab-2'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签停在边缘持续滚动，取消后停止', (tester) async {
    await pumpTabs(tester, count: 18);
    final Finder scroll = find.descendant(
      of: find.byType(WorkbenchTabStrip),
      matching: find.byType(SingleChildScrollView),
    );
    final ScrollController controller = tester
        .widget<SingleChildScrollView>(scroll)
        .controller!;
    final Rect viewport = tester.getRect(scroll);
    final TestGesture drag = await tester.startGesture(
      tester.getCenter(tab('tab-0')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(20, 0));
    await drag.moveTo(Offset(viewport.right - 8, viewport.center.dy));
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, greaterThan(40));
    final double first = controller.offset;
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, greaterThan(first + 40));
    await drag.cancel();
    await tester.pump();
    final double stopped = controller.offset;
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.offset, stopped);
    expect(tester.takeException(), isNull);
  });
  testWidgets('标签在边缘滚动后松手使用当前落点', (tester) async {
    final container = await pumpTabs(tester, count: 18);
    final scroll = find.descendant(
      of: find.byType(WorkbenchTabStrip),
      matching: find.byType(SingleChildScrollView),
    );
    final viewport = tester.getRect(scroll);
    final pointer = Offset(viewport.right - 8, viewport.center.dy);
    final drag = await tester.startGesture(
      tester.getCenter(tab('tab-0')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(20, 0));
    await drag.moveTo(pointer);
    for (int i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    int insertion = 18;
    for (int i = 0; i < 18; i++) {
      if (pointer.dx < tester.getRect(tab('tab-$i')).center.dx) {
        insertion = i;
        break;
      }
    }
    expect(insertion, greaterThan(2));
    await drag.up();
    await tester.pump();
    final tabs = container.read(workbenchTabsProvider).columns.first.tabs;
    expect(tabs.indexWhere((tab) => tab.id == 'tab-0'), insertion - 1);
    expect(tester.takeException(), isNull);
  });
}
