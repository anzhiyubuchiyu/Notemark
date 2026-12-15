import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/workbench/editor_columns_layout.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';

WorkbenchSession initialSession() => WorkbenchSession(
  columns: <WorkbenchColumn>[
    WorkbenchColumn(
      id: 'left',
      tabs: <WorkbenchTab>[
        for (final String id in <String>['document', 'graph', 'todo'])
          WorkbenchTab(id: id, path: '/documents/$id', title: id),
      ],
      activeTabId: 'document',
    ),
  ],
  groups: const <WorkbenchTabGroup>[],
  activeColumnId: 'left',
);

void buildReferenceLayout(ProviderContainer container) {
  final WorkbenchTabsController tabs = container.read(
    workbenchTabsProvider.notifier,
  );
  expect(tabs.splitColumnToNewColumn('left'), isTrue);
  final String rightId = container.read(workbenchTabsProvider).columns.last.id;
  tabs.moveTab('graph', targetColumnId: rightId, targetIndex: 0);
  expect(
    tabs.splitColumnToNewColumn(rightId, axis: WorkbenchSplitAxis.vertical),
    isTrue,
  );
  final String bottomId = container.read(workbenchTabsProvider).columns.last.id;
  tabs.moveTab('todo', targetColumnId: bottomId, targetIndex: 0);
}

void main() {
  test('左右分区内再上下拆分，合并时保留所有原有标签', () {
    final ProviderContainer container = ProviderContainer(
      overrides: [
        workbenchInitialSessionProvider.overrideWithValue(initialSession()),
      ],
    );
    addTearDown(container.dispose);
    buildReferenceLayout(container);
    final WorkbenchSession split = container.read(workbenchTabsProvider);
    expect(split.columns, hasLength(3));
    expect(split.effectiveLayout.axis, WorkbenchSplitAxis.horizontal);
    expect(split.effectiveLayout.second!.axis, WorkbenchSplitAxis.vertical);
    expect(split.effectiveLayout.first!.columnId, 'left');
    expect(split.tabCount, 3);
    container
        .read(workbenchTabsProvider.notifier)
        .closeColumn(split.columns.last.id);
    final WorkbenchSession closed = container.read(workbenchTabsProvider);
    expect(closed.effectiveLayout.second!.isLeaf, isTrue);
    expect(closed.tabCount, 3);
    expect(closed.findTab('todo'), isNotNull);
  });

  test('恢复嵌套布局模板只改变分区，不复制页面或覆盖内容', () {
    final ProviderContainer container = ProviderContainer(
      overrides: [
        workbenchInitialSessionProvider.overrideWithValue(initialSession()),
      ],
    );
    addTearDown(container.dispose);
    buildReferenceLayout(container);
    final WorkbenchLayoutTemplatePayload payload =
        WorkbenchLayoutTemplatePayload.fromSession(
          container.read(workbenchTabsProvider),
        );
    final WorkbenchTabsController tabs = container.read(
      workbenchTabsProvider.notifier,
    );
    tabs.collapseToSingleColumn();
    expect(
      tabs.applyLayoutTemplate(
        DesktopLayoutTemplate(
          id: 'reference',
          name: '原分区',
          payload: payload.encode(),
          createdMs: 1,
          updatedMs: 1,
        ),
      ),
      isTrue,
    );
    final WorkbenchSession restored = container.read(workbenchTabsProvider);
    expect(restored.columns, hasLength(3));
    expect(restored.effectiveLayout.second!.axis, WorkbenchSplitAxis.vertical);
    expect(restored.tabCount, 3);
    expect(
      restored.columns.first.tabs.map((WorkbenchTab tab) => tab.id).toSet(),
      <String>{'document', 'graph', 'todo'},
    );
    expect(
      restored.columns
          .skip(1)
          .every((WorkbenchColumn column) => column.tabs.isEmpty),
      isTrue,
    );
  });

  testWidgets('左侧整栏与右侧上下分区真实排列，内部分隔条可独立拖动', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const WorkbenchLayoutNode layout = WorkbenchLayoutNode.split(
      direction: WorkbenchSplitAxis.horizontal,
      leading: WorkbenchLayoutNode.leaf('left'),
      trailing: WorkbenchLayoutNode.split(
        direction: WorkbenchSplitAxis.vertical,
        leading: WorkbenchLayoutNode.leaf('top'),
        trailing: WorkbenchLayoutNode.leaf('bottom'),
      ),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: [
        activeSpaceSessionProvider.overrideWith((Ref ref) async => null),
        appSettingsProvider.overrideWith(_LayoutSettings.new),
        workbenchInitialSessionProvider.overrideWithValue(
          WorkbenchSession(
            columns: <WorkbenchColumn>[
              for (final String id in layout.columnIds)
                WorkbenchColumn(
                  id: id,
                  tabs: <WorkbenchTab>[
                    WorkbenchTab(
                      id: 'tab-$id',
                      path: '/documents/$id',
                      title: id,
                    ),
                  ],
                  activeTabId: 'tab-$id',
                ),
            ],
            groups: const <WorkbenchTabGroup>[],
            activeColumnId: 'top',
            layout: layout,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(
            body: EditorColumnsLayout(hasDocumentListPanel: true),
          ),
        ),
      ),
    );
    Rect pane(String id) =>
        tester.getRect(find.byKey(ValueKey<String>('workbench-region-$id')));
    final Rect left = pane('left');
    final Rect top = pane('top');
    final Rect bottom = pane('bottom');
    expect(left.height, 800);
    expect(top.left, bottom.left);
    expect(top.width, bottom.width);
    expect(bottom.top, greaterThan(top.bottom));
    expect(top.left, greaterThan(left.right));
    final double oldHeight = top.height;
    int sessionUpdates = 0;
    final subscription = container.listen(workbenchTabsProvider, (_, _) {
      sessionUpdates++;
    });
    addTearDown(subscription.close);
    final TestGesture gesture = await tester.startGesture(
      tester.getCenter(
        find.byKey(const ValueKey<String>('workbench-divider-1')),
      ),
    );
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    final double dragStartHeight = pane('top').height;
    for (int i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(0, 6));
    }
    await tester.pump();
    expect(
      pane('top').height - dragStartHeight,
      closeTo(48, 0.1),
      reason: '同一帧内的连续移动必须累计，不能只保留最后一段增量',
    );
    expect(sessionUpdates, 0, reason: '拖动预览不应反复更新整个工作台会话');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(sessionUpdates, 1, reason: '松手后只提交一次最终布局');
    expect(pane('top').height, greaterThan(oldHeight));
    expect(container.read(workbenchTabsProvider).effectiveLayout.fraction, 0.5);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _LayoutSettings extends SettingsController {
  @override
  Future<AppSettings> build() async => const AppSettings();
}
