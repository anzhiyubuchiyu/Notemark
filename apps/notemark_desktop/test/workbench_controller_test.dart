import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_desktop/features/workbench/workbench_layout_template_store.dart';
import 'package:notemark_desktop/features/workbench/workbench_session_store.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late WorkbenchSessionStore sessionStore;
  late WorkbenchLayoutTemplateStore templateStore;
  late ProviderContainer container;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_workbench_');
    sessionStore = WorkbenchSessionStore(
      File(p.join(root.path, 'workbench-session.json')),
    );
    templateStore = WorkbenchLayoutTemplateStore(
      File(p.join(root.path, 'layout-templates.json')),
    );
    container = ProviderContainer(
      overrides: [
        workbenchSessionStoreProvider.overrideWithValue(sessionStore),
        workbenchLayoutTemplateStoreProvider.overrideWithValue(templateStore),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    try {
      if (root.existsSync()) {
        root.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // 临时目录由系统清理。
    }
  });

  WorkbenchTabsController tabs() =>
      container.read(workbenchTabsProvider.notifier);

  test('默认会话包含一个工作台标签', () {
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(session.tabCount, 1);
    expect(session.columns.single.activeTab?.path, AppRoutes.dashboard);
  });

  test('同栏重复路径只激活既有标签', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos)
      ..openPath(AppRoutes.document('doc-1'));

    final WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.tabCount, 3);
    expect(session.columns.single.activeTab?.path, AppRoutes.document('doc-1'));
  });

  test('关闭标签与关闭其他标签', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String todosId = session.columns.single.tabs.last.id;

    tabs().closeOtherTabs(todosId);
    expect(container.read(workbenchTabsProvider).tabCount, 1);
    expect(
      container.read(workbenchTabsProvider).columns.single.activeTabId,
      todosId,
    );

    tabs().closeTab(todosId);
    final WorkbenchSession reset = container.read(workbenchTabsProvider);
    expect(reset.tabCount, 1);
    expect(reset.columns.single.activeTab?.path, AppRoutes.dashboard);
  });

  test('关闭全部标签回到单栏工作台并清空分组', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    WorkbenchSession session = container.read(workbenchTabsProvider);
    final String documentsId = session.columns.single.tabs
        .firstWhere(
          (WorkbenchTab tab) => tab.path == AppRoutes.document('doc-1'),
        )
        .id;
    tabs().createGroup(<String>[documentsId], name: '写作');
    expect(tabs().splitColumnToNewColumn(session.columns.single.id), isTrue);
    expect(container.read(workbenchTabsProvider).tabCount, 3);

    final List<WorkbenchTab> removed = tabs().closeAllTabs();
    expect(removed, hasLength(3));

    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(session.tabCount, 1);
    expect(session.columns.single.activeTab?.path, AppRoutes.dashboard);
    expect(session.groups, isEmpty);
    expect(session.layout, isNull);
  });

  test('拖拽排序与跨栏移动', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    WorkbenchSession session = container.read(workbenchTabsProvider);
    final String documentsId = session.columns.single.tabs
        .firstWhere(
          (WorkbenchTab tab) => tab.path == AppRoutes.document('doc-1'),
        )
        .id;
    final String todosId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todos)
        .id;

    tabs().reorderTab(todosId, 0);
    session = container.read(workbenchTabsProvider);
    expect(session.columns.single.tabs.first.id, todosId);

    expect(tabs().splitColumnToNewColumn(session.columns.single.id), isTrue);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    final String rightColumnId = session.columns.last.id;
    expect(session.columns.last.tabs, isEmpty);

    tabs().moveTab(documentsId, targetColumnId: rightColumnId, targetIndex: 0);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    expect(session.columns.last.tabs.single.id, documentsId);

    tabs().moveTab(
      documentsId,
      targetColumnId: session.columns.first.id,
      targetIndex: 2,
    );
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    expect(
      session.columns.first.tabs.map((WorkbenchTab tab) => tab.id),
      contains(documentsId),
    );
    expect(session.columns.last.tabs, isEmpty);
    tabs().closeColumn(session.columns.last.id);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(session.columns.single.tabs.last.id, documentsId);
  });

  test('拆分为空白分栏后关闭空栏仍保留原有标签', () {
    final String dashboardId = container
        .read(workbenchTabsProvider)
        .columns
        .single
        .tabs
        .single
        .id;
    expect(
      tabs().splitColumnToNewColumn(
        container.read(workbenchTabsProvider).columns.single.id,
      ),
      isTrue,
    );
    WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    expect(session.columns.first.tabs.single.id, dashboardId);
    expect(session.columns.last.tabs, isEmpty);

    tabs().closeColumn(session.columns.last.id);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(session.tabCount, 1);
    expect(session.columns.single.activeTab?.path, AppRoutes.dashboard);
  });

  test('最多三栏且可关闭分栏把标签并回相邻栏', () {
    tabs().openPath(AppRoutes.document('doc-1'));
    WorkbenchSession session = container.read(workbenchTabsProvider);

    expect(tabs().splitColumnToNewColumn(session.columns.single.id), isTrue);
    session = container.read(workbenchTabsProvider);
    final String columnId = session.columns.last.id;

    tabs().setColumnFlex(columnId, 4);
    expect(container.read(workbenchTabsProvider).columns.last.flex, 4);

    tabs().closeColumn(columnId);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(
      session.columns.single.tabs.map((WorkbenchTab tab) => tab.path),
      contains(AppRoutes.document('doc-1')),
    );
  });

  test('分组创建、分配、折叠与移除', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final List<String> ids = session.columns.single.tabs
        .map((WorkbenchTab tab) => tab.id)
        .toList();

    final String? groupId = tabs().createGroup(<String>[ids[1]], name: '写作');
    expect(groupId, isNotNull);
    WorkbenchSession grouped = container.read(workbenchTabsProvider);
    expect(grouped.groups.single.name, '写作');
    expect(grouped.findTab(ids[1])?.groupId, groupId);

    tabs().toggleGroupCollapsed(groupId!);
    grouped = container.read(workbenchTabsProvider);
    expect(grouped.groups.single.collapsed, isTrue);

    tabs().assignTabToGroup(ids[0], groupId);
    expect(
      container.read(workbenchTabsProvider).findTab(ids[0])?.groupId,
      groupId,
    );

    tabs().removeGroup(groupId);
    grouped = container.read(workbenchTabsProvider);
    expect(grouped.groups, isEmpty);
    expect(grouped.findTab(ids[0])?.groupId, isNull);
  });

  test('标签分配进分组后紧随同组标签并连续排列', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos)
      ..openPath(AppRoutes.search);
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final List<String> ids = session.columns.single.tabs
        .map((WorkbenchTab tab) => tab.id)
        .toList();

    final String? groupId = tabs().createGroup(<String>[ids[0]], name: '写作');
    expect(groupId, isNotNull);
    tabs().assignTabToGroup(ids[2], groupId);

    final WorkbenchSession grouped = container.read(workbenchTabsProvider);
    final List<String> order = grouped.columns.single.tabs
        .map((WorkbenchTab tab) => tab.id)
        .toList();
    expect(
      order.indexOf(ids[2]),
      order.indexOf(ids[0]) + 1,
      reason: '同组标签应紧邻并连续',
    );
    expect(grouped.findTab(ids[2])?.groupId, groupId);
  });

  test('布局模板只恢复分栏结构与权重并保留内容', () async {
    tabs().openPath(AppRoutes.document('doc-1'));
    final WorkbenchTabsController controller = tabs();
    final WorkbenchSession single = container.read(workbenchTabsProvider);
    final String documentPath = single.columns.single.tabs.last.path;

    // 直接构造双栏模板，验证扩展分栏与合并内容。
    final DesktopLayoutTemplate template = DesktopLayoutTemplate(
      id: 'tpl-1',
      name: '双栏',
      payload: const WorkbenchLayoutTemplatePayload(
        columnFlex: <int>[2, 1],
        activeColumnIndex: 1,
      ).encode(),
      createdMs: 0,
      updatedMs: 0,
    );

    expect(controller.applyLayoutTemplate(template), isTrue);
    WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    expect(session.columns.last.tabs, isEmpty);
    expect(session.activeColumnId, session.columns.last.id);

    final DesktopLayoutTemplate merge = DesktopLayoutTemplate(
      id: 'tpl-2',
      name: '单栏',
      payload: const WorkbenchLayoutTemplatePayload(
        columnFlex: <int>[1],
        activeColumnIndex: 0,
      ).encode(),
      createdMs: 0,
      updatedMs: 0,
    );
    expect(controller.applyLayoutTemplate(merge), isTrue);
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(
      session.columns.single.tabs.map((WorkbenchTab tab) => tab.path),
      contains(documentPath),
    );
  });

  test('布局模板控制器限制数量并持久化', () async {
    final WorkbenchLayoutTemplatesController templates = container.read(
      workbenchLayoutTemplatesProvider.notifier,
    );
    await container.read(workbenchLayoutTemplatesProvider.future);

    for (
      int index = 0;
      index < DesktopLayoutTemplate.maxTemplates;
      index += 1
    ) {
      final DesktopLayoutTemplate? saved = await templates.saveCurrentLayout(
        name: '布局 $index',
      );
      expect(saved, isNotNull, reason: '第 ${index + 1} 个模板应可保存');
    }
    expect(
      (await templateStore.load()).length,
      DesktopLayoutTemplate.maxTemplates,
    );
    expect(await templates.saveCurrentLayout(name: '超出上限'), isNull);

    final DesktopLayoutTemplate first = (await templateStore.load()).first;
    await templates.renameTemplate(first.id, '改名的布局');
    expect(
      (await templateStore.load()).any(
        (DesktopLayoutTemplate template) => template.name == '改名的布局',
      ),
      isTrue,
    );

    await templates.deleteTemplate(first.id);
    expect(
      (await templateStore.load()).length,
      DesktopLayoutTemplate.maxTemplates - 1,
    );
  });

  test('同栏拖放到目标标签前按插入位置排序', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    final WorkbenchTabsController controller = tabs();
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    final String dashboardId = session.columns.single.tabs.first.id;
    final String documentsId = session.columns.single.tabs[1].id;
    final String todosId = session.columns.single.tabs.last.id;

    controller.moveTab(
      dashboardId,
      targetColumnId: session.columns.single.id,
      targetIndex: 2,
    );
    final WorkbenchSession moved = container.read(workbenchTabsProvider);
    expect(
      moved.columns.single.tabs.map((WorkbenchTab tab) => tab.id),
      <String>[documentsId, dashboardId, todosId],
    );
  });

  test('调整相邻分栏权重与合并为单栏', () {
    tabs().openPath(AppRoutes.document('doc-1'));
    final WorkbenchTabsController controller = tabs();
    final WorkbenchSession initial = container.read(workbenchTabsProvider);
    expect(
      controller.splitColumnToNewColumn(initial.columns.single.id),
      isTrue,
    );

    WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(2));
    controller.resizeColumns(
      session.columns.first.id,
      session.columns.last.id,
      1,
    );
    session = container.read(workbenchTabsProvider);
    expect(session.columns.first.flex, 2);
    expect(session.columns.last.flex, 1);

    controller.collapseToSingleColumn();
    session = container.read(workbenchTabsProvider);
    expect(session.columns, hasLength(1));
    expect(session.tabCount, 2);
  });

  test('会话持久化与恢复', () async {
    tabs().openPath(AppRoutes.todos);
    await tabs().persistNow();

    final WorkbenchSession? reloaded = await sessionStore.loadSession();
    expect(reloaded, isNotNull);
    expect(
      reloaded!.columns.single.tabs.map((WorkbenchTab tab) => tab.path),
      contains(AppRoutes.todos),
    );

    await sessionStore.clear();
    expect(await sessionStore.loadSession(), isNull);
  });

  test('跨栏已有同路径时只激活，不重复打开', () {
    tabs().openPath(AppRoutes.document('doc-1'));
    WorkbenchSession session = container.read(workbenchTabsProvider);
    expect(tabs().splitColumnToNewColumn(session.columns.single.id), isTrue);
    session = container.read(workbenchTabsProvider);
    final String firstColumn = session.columns.first.id;
    tabs().activateColumn(firstColumn);

    final int before = container.read(workbenchTabsProvider).tabCount;
    tabs().openPath(AppRoutes.document('doc-1'), title: '文档');
    final WorkbenchSession after = container.read(workbenchTabsProvider);
    expect(after.tabCount, before);
    expect(after.activeColumn?.activeTab?.path, AppRoutes.document('doc-1'));
    expect(after.activeColumn?.activeTab?.title, '文档');
  });

  test('标签身份保留查询参数，同路径不同参数可并存', () {
    tabs().openPath('/files?projectId=p1&path=a');
    WorkbenchSession session = container.read(workbenchTabsProvider);
    final WorkbenchTab tab = session.columns.single.tabs.firstWhere(
      (WorkbenchTab item) => item.path == '/files?projectId=p1&path=a',
    );
    expect(tab.path, '/files?projectId=p1&path=a');

    tabs().openPath('/files?projectId=p1&path=a');
    expect(container.read(workbenchTabsProvider).tabCount, session.tabCount);

    tabs().openPath('/files?projectId=p2&path=a');
    expect(
      container.read(workbenchTabsProvider).tabCount,
      session.tabCount + 1,
    );
  });

  test('拖动排序不改变活动标签', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    WorkbenchSession session = container.read(workbenchTabsProvider);
    final String documentsId = session.columns.single.tabs
        .firstWhere(
          (WorkbenchTab tab) => tab.path == AppRoutes.document('doc-1'),
        )
        .id;
    final String todosId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todos)
        .id;
    tabs().activateTab(documentsId);

    tabs().reorderTab(todosId, 0);

    final WorkbenchSession reordered = container.read(workbenchTabsProvider);
    expect(reordered.columns.single.tabs.first.id, todosId);
    expect(reordered.columns.single.activeTabId, documentsId);
  });

  test('关闭后可重新打开标签', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos);
    WorkbenchSession session = container.read(workbenchTabsProvider);
    final String todosId = session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == AppRoutes.todos)
        .id;

    tabs().closeTab(todosId);
    expect(tabs().hasClosedTabs, isTrue);
    expect(tabs().reopenClosedTab(), isTrue);

    final WorkbenchSession reopened = container.read(workbenchTabsProvider);
    expect(
      reopened.columns.single.tabs.map((WorkbenchTab tab) => tab.path),
      contains(AppRoutes.todos),
    );
    expect(reopened.columns.single.activeTab?.path, AppRoutes.todos);
  });

  test('关闭活动标签后回到最近使用的标签', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos)
      ..openPath(AppRoutes.search);
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    String idOf(String path) => session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == path)
        .id;
    final String documentsId = idOf(AppRoutes.document('doc-1'));
    final String todosId = idOf(AppRoutes.todos);
    final String searchId = idOf(AppRoutes.search);

    tabs().activateTab(documentsId);
    tabs().activateTab(todosId);
    tabs().activateTab(searchId);
    tabs().closeTab(searchId);

    expect(
      container.read(workbenchTabsProvider).columns.single.activeTab?.id,
      todosId,
    );
  });

  test('固定标签进入固定区，取消固定回到非固定区', () {
    tabs()
      ..openPath(AppRoutes.document('doc-1'))
      ..openPath(AppRoutes.todos)
      ..openPath(AppRoutes.search);
    final WorkbenchSession session = container.read(workbenchTabsProvider);
    String idOf(String path) => session.columns.single.tabs
        .firstWhere((WorkbenchTab tab) => tab.path == path)
        .id;
    final String documentsId = idOf(AppRoutes.document('doc-1'));
    final String todosId = idOf(AppRoutes.todos);

    tabs().togglePinned(documentsId);
    tabs().togglePinned(todosId);
    WorkbenchSession pinned = container.read(workbenchTabsProvider);
    expect(
      pinned.columns.single.tabs.take(2).map((WorkbenchTab tab) => tab.id),
      <String>[documentsId, todosId],
    );
    expect(pinned.findTab(documentsId)?.pinned, isTrue);
    expect(pinned.findTab(todosId)?.pinned, isTrue);

    tabs().togglePinned(todosId);
    pinned = container.read(workbenchTabsProvider);
    expect(pinned.columns.single.tabs.first.id, documentsId);
    expect(pinned.columns.single.tabs.first.pinned, isTrue);
    expect(pinned.columns.single.tabs[1].id, todosId);
    expect(pinned.columns.single.tabs[1].pinned, isFalse);
  });
}
