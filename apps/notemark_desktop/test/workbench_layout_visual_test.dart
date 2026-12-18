import 'dart:async';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/app/router.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/documents/document_editor_page.dart';
import 'package:notemark_desktop/features/assistant/assistant_navigation_pane.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';
import 'package:notemark_desktop/features/todos/todo_detail_page.dart';
import 'package:notemark_desktop/features/todos/todos_page.dart';
import 'package:notemark_desktop/features/files/files_page.dart';
import 'package:notemark_desktop/features/files/file_drag_source.dart';
import 'package:notemark_desktop/features/files/local_file_editor.dart';
import 'package:notemark_desktop/features/search/search_page.dart';
import 'package:notemark_desktop/features/documents/documents_page.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_navigation_pane.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_page.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/terminal/terminal_navigation_pane.dart';
import 'package:notemark_desktop/features/terminal/terminal_page.dart';
import 'package:notemark_desktop/features/workbench/editor_columns_layout.dart';
import 'package:notemark_desktop/features/workbench/editor_tab_strip.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_desktop/shared/desktop_window_frame.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

const Key _captureKey = ValueKey<String>('workbench-visual');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory workspace;

  setUpAll(() async {
    workspace = _findWorkspace();
    final File baselineFont = File('C:/Windows/Fonts/STZHONGS.TTF');
    expect(baselineFont.existsSync(), isTrue, reason: '视觉基线所选华文中宋字体应已安装');
    await (FontLoader('NotemarkVisualSong')..addFont(
          baselineFont.readAsBytes().then(
            (bytes) => ByteData.sublistView(bytes),
          ),
        ))
        .load();
    final File headings = File('C:/Windows/Fonts/simsun.ttc');
    if (headings.existsSync()) {
      await (FontLoader(NotemarkTheme.editorialFont)..addFont(
            headings.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
          ))
          .load();
    }
    final FontLoader body = FontLoader(NotemarkTheme.bodyFont)
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
        ),
      )
      ..addFont(
        rootBundle.load(
          'packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
        ),
      );
    final FontLoader icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    final FontLoader mono = FontLoader(NotemarkTheme.monoFont)
      ..addFont(
        File('C:/Windows/Fonts/CascadiaMono.ttf')
            .readAsBytes()
            .then((bytes) => ByteData.sublistView(bytes)),
      );
    await Future.wait<void>(<Future<void>>[
      _withRealTimeout('加载 NotoSansSC Regular/Bold', body.load),
      _withRealTimeout('加载 MaterialIcons', icons.load),
      _withRealTimeout('加载 Cascadia Mono', mono.load),
    ]);
  });

  for (final _Scene scene in <_Scene>[
    const _Scene(
      name: '1400x900 浅色单文档显示常驻列表',
      size: ui.Size(1400, 900),
      brightness: Brightness.light,
      filename: 'workbench-light-1400x900.png',
    ),
    const _Scene(
      name: '1400x900 深色单文档显示常驻列表',
      size: ui.Size(1400, 900),
      brightness: Brightness.dark,
      filename: 'workbench-dark-1400x900.png',
    ),
    const _Scene(
      name: '1000x760 双文档收折列表面板',
      size: ui.Size(1000, 760),
      brightness: Brightness.light,
      filename: 'workbench-split-expanded-1000x760.png',
      split: true,
      panelVisible: false,
    ),
  ]) {
    testWidgets(scene.name, (WidgetTester tester) async {
      final _Fixture fixture = await _pumpApp(tester, workspace, scene);
      final ProviderContainer container = fixture.container;
      final int columnCount = scene.split ? 2 : 1;
      final Finder compactList = find.byWidgetPredicate(
        (Widget widget) => widget is DocumentsPage && widget.compact,
      );
      final Finder retainedCompactList = find.byWidgetPredicate(
        (Widget widget) => widget is DocumentsPage && widget.compact,
        skipOffstage: false,
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(DesktopWindowFrame), findsOneWidget);
      expect(find.byType(WorkbenchColumnView), findsNWidgets(columnCount));
      expect(find.byType(WorkbenchTabStrip), findsNWidgets(columnCount));
      expect(find.byType(NotemarkRichTextEditor), findsNWidgets(columnCount));
      expect(container.read(workbenchTabsProvider).columns.length, columnCount);
      expect(container.read(workbenchTabsProvider).tabCount, columnCount);
      expect(
        container.read(desktopSidebarExpandedProvider),
        scene.panelVisible,
        reason: '二级导航面板的展开状态独立于一级图标条',
      );
      expect(
        Theme.of(tester.element(find.byType(DocumentEditorPage).first))
            .brightness,
        scene.brightness,
      );
      expect(
        tester.getSize(find.byKey(_captureKey)),
        scene.size,
        reason: '后台截图必须覆盖含标题栏的完整测试窗口',
      );

      final EditorColumnsLayout layout = tester.widget<EditorColumnsLayout>(
        find.byType(EditorColumnsLayout),
      );
      expect(layout.hasDocumentListPanel, !scene.split);
      expect(
        retainedCompactList,
        scene.split ? findsNothing : findsOneWidget,
        reason: '仅挂载已经显示的导航面板，未打开的列表不参与布局',
      );
      if (scene.split) {
        expect(compactList, findsNothing);
        expect(find.text('2 分栏'), findsNothing, reason: '状态栏已移除，不再显示分栏计数');
      } else {
        expect(compactList, findsOneWidget);
        expect(tester.getSize(compactList).width, AppLayout.listPanel);
        final Rect listRect = tester.getRect(compactList);
        final Rect editorRect = tester.getRect(
          find.byType(WorkbenchColumnView).first,
        );
        expect(listRect.left, AppLayout.sidebarCollapsed);
        expect(listRect.right, closeTo(editorRect.left, 0.01));
      }
      for (final Element column
          in find.byType(WorkbenchColumnView).evaluate()) {
        expect(
          (column.renderObject! as RenderBox).size.width,
          greaterThanOrEqualTo(AppLayout.editorMin),
          reason: '列表收折后，每个编辑栏必须保留最小阅读宽度',
        );
      }
      for (final ContentEntity document in fixture.documents) {
        final DocumentEditorState editor = container
            .read(documentEditorProvider(document.id))
            .requireValue;
        expect(editor.content?.title, document.title);
        expect(editor.format, ContentFormats.richTextJson);
        expect(editor.dirty, isFalse);
        expect(
          const RichTextJsonCodec().decode(editor.text).plainText,
          contains(
            document.id == fixture.documents.first.id
                ? '把重要的内容写下来'
                : '检查双栏中的阅读与操作空间',
          ),
        );
      }
      expect(fixture.window.nativeCalls, 0);
      await _capture(tester, workspace, scene);
      expect(tester.takeException(), isNull);
    });
  }

  for (final _Scene scene in <_Scene>[
    const _Scene(
      name: '1000x660 浅色首页与设置浮层',
      size: ui.Size(1000, 660),
      brightness: Brightness.light,
      filename: 'home-light-1000x660.png',
    ),
    const _Scene(
      name: '1400x900 深色首页与设置浮层',
      size: ui.Size(1400, 900),
      brightness: Brightness.dark,
      filename: 'home-dark-1400x900.png',
    ),
  ]) {
    testWidgets(scene.name, (WidgetTester tester) async {
      final _Fixture fixture = await _pumpApp(tester, workspace, scene);
      final ProviderContainer container = fixture.container;
      final WorkbenchSession before = container.read(workbenchTabsProvider);
      final String? activeId = before.activeColumn?.activeTab?.id;

      for (final String route in <String>[
        AppRoutes.notes,
        AppRoutes.todos,
        AppRoutes.files,
      ]) {
        await tester.tap(
          find.byKey(ValueKey<String>('desktop-activity-$route')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(container.read(desktopNavigationSectionProvider), route);
        final WorkbenchSession after = container.read(workbenchTabsProvider);
        expect(after.tabCount, before.tabCount);
        expect(after.activeColumn?.activeTab?.id, activeId);
        expect(find.byType(NotemarkRichTextEditor), findsOneWidget);
        if (route == AppRoutes.todos) {
          expect(find.byType(TodosPage), findsOneWidget);
        } else if (route == AppRoutes.files) {
          expect(find.byType(FilesPage), findsOneWidget);
        } else {
          expect(find.byType(DocumentsPage), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      }

      for (final String route in <String>[
        AppRoutes.notes,
        AppRoutes.documents,
        AppRoutes.files,
        '${AppRoutes.files}?projectId=folder-filter',
      ]) {
        appRouter.go(route);
        await _pumpUntil(
          tester,
          () =>
              container.read(desktopNavigationSectionProvider) ==
              Uri.parse(route).path,
          reason: '目录入口仅切换左侧导航',
        );
        await tester.pump(const Duration(milliseconds: 250));
        final WorkbenchSession after = container.read(workbenchTabsProvider);
        expect(after.tabCount, before.tabCount);
        expect(after.activeColumn?.activeTab?.id, activeId);
        expect(find.byType(NotemarkRichTextEditor), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      container
          .read(workbenchTabsProvider.notifier)
          .openPath(AppRoutes.dashboard);
      appRouter.go(AppRoutes.dashboard);
      await _pumpUntil(
        tester,
        () => find.text('快捷开始').evaluate().isNotEmpty,
        reason: '首页快捷入口可见',
      );
      await tester.pump(const Duration(milliseconds: 400));
      final Finder newNote = find.text('新建笔记').first;
      final Finder newTodo = find.text('新建待办').first;
      expect(
        tester.getTopLeft(newNote).dy,
        closeTo(tester.getTopLeft(newTodo).dy, 2),
        reason: '常见桌面宽度的快捷入口保持三列',
      );
      expect(tester.takeException(), isNull);
      await _capture(tester, workspace, scene);

      final int tabsBeforeSettings = container
          .read(workbenchTabsProvider)
          .tabCount;
      if (scene.brightness == Brightness.dark) {
        await tester.tap(find.text('视图'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(MenuItemButton, '设置'));
      } else {
        await tester.tap(find.byTooltip('设置').first);
      }
      await _pumpUntil(
        tester,
        () => find.byType(Dialog).evaluate().isNotEmpty,
        reason: '设置入口打开浮层',
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        container.read(workbenchTabsProvider).tabCount,
        tabsBeforeSettings,
      );
      expect(tester.takeException(), isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsNothing);
      expect(
        container.read(workbenchTabsProvider).tabCount,
        tabsBeforeSettings,
      );
      expect(find.text('快捷开始'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _runReal<void>(
        tester,
        '保留独立搜索页的查询',
        () => container.read(searchProvider.notifier).search('原页面查询'),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('desktop-title-search')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.text('输入关键词开始搜索'), findsOneWidget);
      final Finder query = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(TextField),
      );
      final ContentEntity document = fixture.documents.first;
      await tester.enterText(query, '清空待处理查询');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byTooltip('清空'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<TextField>(query).controller!.text, isEmpty);
      expect(find.text('输入关键词开始搜索'), findsOneWidget);
      await tester.enterText(query, document.title);
      final Finder result = find.byKey(
        ValueKey<String>('search-${document.id}'),
      );
      await _pumpUntil(
        tester,
        () => result.evaluate().isNotEmpty,
        reason: '浮层检索真实知识库结果',
      );
      expect(container.read(searchProvider).query, '原页面查询');
      expect(
        container.read(workbenchTabsProvider).tabCount,
        tabsBeforeSettings,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 500));
      await _capture(
        tester,
        workspace,
        _Scene(
          name: '${scene.name}搜索浮层',
          size: scene.size,
          brightness: scene.brightness,
          filename: 'search-${scene.filename}',
        ),
      );
      expect(tester.widget<TextField>(query).focusNode!.hasFocus, isTrue);
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.escape), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('快捷开始'), findsOneWidget);
      expect(container.read(searchProvider).query, '原页面查询');

      await tester.tap(find.text('搜索笔记、文档…'));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.enterText(query, document.title);
      await _pumpUntil(
        tester,
        () => result.evaluate().isNotEmpty,
        reason: '再次打开搜索后可检索并进入结果',
      );
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.enter), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(Dialog), findsNothing);
      expect(
        container.read(workbenchTabsProvider).activeColumn?.activeTab?.path,
        AppRoutes.document(document.id),
      );
      expect(tester.takeException(), isNull);

      appRouter.go(AppRoutes.search);
      await _pumpUntil(
        tester,
        () => find.byType(SearchPage).evaluate().isNotEmpty,
        reason: '打开独立搜索页核验 Esc 清空',
      );
      final Finder pageQuery = find.descendant(
        of: find.byType(SearchPage),
        matching: find.byType(TextField),
      );
      await tester.enterText(pageQuery, '清空后不应重新出现的查询');
      await tester.pump(const Duration(milliseconds: 100));
      expect(await tester.sendKeyEvent(LogicalKeyboardKey.escape), isTrue);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.widget<TextField>(pageQuery).controller!.text, isEmpty);
      expect(container.read(searchProvider).query, isEmpty);
      expect(find.byType(SearchPage), findsOneWidget);

      final Directory fileRoot = Directory(
        p.join(fixture.root.path, 'local-smoke'),
      );
      final File smoke = File(p.join(fileRoot.path, 'sidebar-smoke.md'));
      const String fileText = '# 文件侧栏验收\n\n右侧只显示已打开文件的内容。';
      await _runReal<void>(tester, '准备真实本地文件', () async {
        await fileRoot.create(recursive: true);
        await smoke.writeAsString(fileText);
      });
      final localWorkspace = await _runReal(
        tester,
        '加载本地文件工作区',
        () => container.read(localFileWorkspaceProvider.future),
      );
      bool rootAdded = false;
      Object? addRootError;
      unawaited(
        localWorkspace!
            .addRoot(fileRoot.path)
            .then<void>(
              (_) => rootAdded = true,
              onError: (Object error, StackTrace stack) {
                addRootError = error;
                rootAdded = true;
              },
            ),
      );
      await _pumpUntil(tester, () => rootAdded, reason: '将验收目录加入左侧文件树');
      expect(addRootError, isNull);
      await tester.tap(
        find.byKey(const ValueKey<String>('desktop-activity-/files')),
      );
      await _pumpUntil(
        tester,
        () => find.text('sidebar-smoke.md').evaluate().isNotEmpty,
        reason: '左侧目录显示真实文件',
      );
      await tester.tap(find.text('sidebar-smoke.md'));
      await _pumpUntil(
        tester,
        () => find
            .byWidgetPredicate(
              (Widget widget) =>
                  widget is LocalFileEditor &&
                  p.equals(widget.file.path, smoke.path) &&
                  widget.file.text == fileText,
            )
            .evaluate()
            .isNotEmpty,
        reason: '选择文件后激活右侧真实编辑内容',
      );
      expect(
        find.byWidgetPredicate(
          (Widget widget) =>
              widget is FileDragSource && p.equals(widget.path, smoke.path),
        ),
        findsOneWidget,
        reason: '目录树只出现在左侧，编辑区不重复目录',
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('三分区保留独立会话导航并打开待办详情', (WidgetTester tester) async {
    const _Scene scene = _Scene(
      name: '三分区嵌套',
      size: ui.Size(1590, 891),
      brightness: Brightness.dark,
      filename: 'workbench-nested-1590x891.png',
      empty: true,
    );
    final _Fixture fixture = await _pumpApp(tester, workspace, scene);
    final ProviderContainer container = fixture.container;
    final dependencies = container.read(appDependenciesProvider);
    final session = container.read(activeSpaceSessionProvider).requireValue!;
    container
        .read(desktopNavigationSectionProvider.notifier)
        .select(AppRoutes.conversations);
    await _runReal(
      tester,
      '创建导航会话',
      () => container
          .read(assistantServiceProvider)
          .createConversation(
            session.space.id,
            id: dependencies.ids.newId(),
            nowMs: dependencies.clock.nowMs(),
          ),
    );
    container.invalidate(assistantNavigationConversationsProvider);
    await _runReal<void>(
      tester,
      '创建真实待办',
      () => container.read(todosProvider.notifier).add(title: '新待办'),
    );
    await _pumpUntil(
      tester,
      () =>
          !container.read(todosProvider).isLoading &&
          (container.read(todosProvider).value?.isNotEmpty ?? false) &&
          (container
                  .read(assistantNavigationConversationsProvider)
                  .value
                  ?.isNotEmpty ??
              false),
      reason: '加载会话与待办',
    );
    final controller = container.read(workbenchTabsProvider.notifier);
    final String documentColumn = container
        .read(workbenchTabsProvider)
        .activeColumnId;
    final String documentTab = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .activeTab!
        .id;
    await _runReal<void>(tester, '创建真实记忆模块层级', () async {
      final service = container.read(assistantServiceProvider);
      for (final path in <String>[
        'autotrate/咨询层/策略与风控/风控与交易日状态',
        'autotrate/咨询层/策略与风控/LLM 判读与决策树',
        'autotrate/咨询层/交易领域模型',
        'autotrate/咨询层/咨询编排与推单链路',
        'autotrate/交易引擎/研究与回测工作台',
        'autotrate/交易引擎/策略信号与执行规则',
        'autotrate/基础设施与数据/配置端口与安全基础',
        'autotrate/基础设施与数据/提示词决策树资产',
        'autotrate/基础设施与数据/应用编排与舰队',
        'autotrate/基础设施与数据/SQLite 持久化与仓储',
        'autotrate/基础设施与数据/IPC 契约与命令',
        'autotrate/基础设施与数据/舰队监督器与 Sidecar',
        'autotrate/桌面端应用/终端网关',
        'autotrate/桌面端应用/应用服务编排',
        'autotrate/桌面端应用/飞书推送通知',
        'autotrate/引擎执行核与生命周期/测试体系',
        'autotrate/引擎执行核与生命周期/运维脚本与探针',
      ]) {
        await service.createMemoryModule(session.space.id, path);
      }
    });
    controller.openPath(AppRoutes.assistantMemoryGraph);
    final WorkbenchColumn graphColumn = container
        .read(workbenchTabsProvider)
        .activeColumn!;
    final String graphTabId = graphColumn.activeTab!.id;
    expect(controller.splitColumnToNewColumn(graphColumn.id), isTrue);
    final String graphTargetId = container
        .read(workbenchTabsProvider)
        .columns
        .last
        .id;
    controller.moveTab(
      graphTabId,
      targetColumnId: graphTargetId,
      targetIndex: 0,
    );
    controller.openPath(
      AppRoutes.todo(container.read(todosProvider).requireValue.last.id),
    );
    final String todoTabId = container
        .read(workbenchTabsProvider)
        .activeColumn!
        .activeTab!
        .id;
    expect(
      controller.splitColumnToNewColumn(
        graphTargetId,
        axis: WorkbenchSplitAxis.vertical,
      ),
      isTrue,
    );
    final String todoTargetId = container
        .read(workbenchTabsProvider)
        .columns
        .last
        .id;
    controller.moveTab(todoTabId, targetColumnId: todoTargetId, targetIndex: 0);
    controller.resizeSplit(<int>[1], 0.55);
    controller.activateTab(documentTab);
    appRouter.go(AppRoutes.document(fixture.documents.first.id));
    await _pumpUntil(
      tester,
      () =>
          find.byType(TodoDetailPage).evaluate().isNotEmpty &&
          find.text('子任务树').evaluate().isNotEmpty &&
          find.byType(WorkbenchColumnView).evaluate().length == 3,
      reason: '三分区实际内容全部就绪',
    );
    for (int i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final Rect navigation = tester.getRect(
      find.byType(AssistantNavigationPane),
    );
    final Rect editor = tester.getRect(
      find.byKey(ValueKey<String>('workbench-region-$documentColumn')),
    );
    expect(navigation.width, closeTo(220, 0.01));
    expect(navigation.left, closeTo(52, 0.01));
    expect(editor.left, closeTo(navigation.right, 0.01));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.conversations,
    );
    expect(find.text('信息'), findsOneWidget);
    expect(find.text('问题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(fixture.window.nativeCalls, 0);
    await _capture(tester, workspace, scene);
    final Finder graph = find.byType(AssistantMemoryGraph3D);
    expect(tester.widget<AssistantMemoryGraph3D>(graph).showRelations, isTrue);
    await tester.tap(
      find.byKey(const ValueKey<String>('memory-graph-more-actions')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐藏关系连线'));
    await tester.pumpAndSettle();
    expect(tester.widget<AssistantMemoryGraph3D>(graph).showRelations, isFalse);
    await tester.tap(
      find.byKey(const ValueKey<String>('memory-graph-more-actions')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示关系连线'));
    await tester.pumpAndSettle();
    expect(tester.widget<AssistantMemoryGraph3D>(graph).showRelations, isTrue);
    expect(
      find.byTooltip('聚焦图谱'),
      findsNothing,
      reason: '复位视角只在画布右下提供一次，工具栏不再重复入口',
    );
    expect(find.byTooltip('复位视图'), findsOneWidget);
    await tester.tap(find.byTooltip('复位视图'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('搜索图谱'));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '风控与交易日状态',
    );
    await tester.pump();
    final Finder match = find.descendant(
      of: find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListView),
      ),
      matching: find.text('风控与交易日状态'),
    );
    expect(match, findsOneWidget);
    await tester.tap(match);
    await tester.pumpAndSettle();
    expect(
      tester.widget<AssistantMemoryGraph3D>(graph).selectedId,
      // 这个夹具里的模块行没有项目归属，页面兜底到「未关联项目」，
      // 模块 id 带兜底项目前缀。
      'module:default/autotrate/咨询层/策略与风控/风控与交易日状态',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('终端与远程文件：列表在左侧导航面板，内容在编辑区', (WidgetTester tester) async {
    const _Scene scene = _Scene(
      name: '1400x900 深色终端工作区',
      size: ui.Size(1400, 900),
      brightness: Brightness.dark,
      filename: 'workbench-terminal-1400x900.png',
    );
    const _Scene remoteScene = _Scene(
      name: '1400x900 深色远程文件工作区',
      size: ui.Size(1400, 900),
      brightness: Brightness.dark,
      filename: 'workbench-remote-files-1400x900.png',
    );
    final _Fixture fixture = await _pumpApp(tester, workspace, scene);
    final ProviderContainer container = fixture.container;

    // 终端：活动栏点击切到左侧会话列表，同时在编辑区打开终端标签。
    await tester.tap(find.byTooltip('终端'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.terminal,
    );
    expect(find.byType(TerminalNavigationPane), findsOneWidget);
    expect(find.byType(TerminalPage), findsOneWidget);
    expect(find.text('还没有终端'), findsOneWidget);
    final Rect terminalPage = tester.getRect(find.byType(TerminalPage));
    expect(terminalPage.height, greaterThan(0));
    // 标签切换的淡入在下一帧才启动，截图前再推进一次让它结束。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final Rect terminalNav = tester.getRect(
      find.byType(TerminalNavigationPane),
    );
    expect(terminalNav.left, AppLayout.sidebarCollapsed);
    expect(terminalNav.width, AppLayout.listPanel);
    expect(
      terminalNav.right,
      closeTo(tester.getRect(find.byType(TerminalPage)).left, 0.5),
      reason: '会话列表与终端画面之间不再有页面内边栏',
    );
    await _capture(tester, workspace, scene);

    // 远程文件：当前连接与已保存连接在左侧面板，编辑区只承载目录浏览。
    await tester.tap(find.byTooltip('远程文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.remoteFiles,
    );
    expect(find.byType(RemoteFilesNavigationPane), findsOneWidget);
    expect(find.byType(RemoteFilesPage), findsOneWidget);
    expect(find.byTooltip('新建连接'), findsOneWidget);
    // 面板首次显示时从仓储读取连接清单，等真实 I/O 完成再截图。
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    final Rect remoteNav = tester.getRect(
      find.byType(RemoteFilesNavigationPane),
    );
    expect(remoteNav.left, AppLayout.sidebarCollapsed);
    expect(remoteNav.width, AppLayout.listPanel);
    expect(
      remoteNav.right,
      closeTo(tester.getRect(find.byType(RemoteFilesPage)).left, 0.5),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await _capture(tester, workspace, remoteScene);
    expect(tester.takeException(), isNull);
  });
}

Future<_Fixture> _pumpApp(
  WidgetTester tester,
  Directory workspace,
  _Scene scene,
) async {
  tester.view.physicalSize = scene.size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final Directory temp = Directory(p.join(workspace.path, 'dshtmp'))
    ..createSync(recursive: true);
  final Directory root = temp.createTempSync('notemark_layout_visual_');
  addTearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 的 SQLite 连接可能尚在释放，临时数据保留在 dshtmp。
    }
  });
  final AppDiagnostics diagnostics = AppDiagnostics();
  final AppDependencies dependencies = await _runReal(
    tester,
    '${scene.name}：创建 SQLite 应用依赖',
    () => createDependencies(
      AppEnvironment(
        dataRoot: root.path,
        appVersion: 'test',
        platformLabel: 'test',
      ),
      diagnostics,
    ),
  );
  await _runReal<void>(
    tester,
    '${scene.name}：写入主题设置',
    () => dependencies.settings.save(
      AppSettings(
        themePreference: scene.brightness == Brightness.dark
            ? ThemePreference.dark
            : ThemePreference.light,
        updatedMs: dependencies.clock.nowMs(),
        extra: <String, dynamic>{
          if (scene.empty) ...<String, dynamic>{
            'listPanelWidth': 220,
            'activeThemeId': 'visual-appearance',
            'themeLibrary': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'visual-appearance',
                'name': '视觉基线外观',
                'colors': <String, dynamic>{
                  'light': <String, String>{},
                  'dark': <String, String>{},
                },
                'typography': <String, dynamic>{
                  'fontFamilyName': 'NotemarkVisualSong',
                  'fontScale': 1.15,
                },
              },
            ],
          },
        },
      ),
    ),
  );
  final _FakeWindow window = _FakeWindow();
  addTearDown(window.dispose);
  appRouter.go(AppRoutes.dashboard);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDependenciesProvider.overrideWithValue(dependencies),
        localFileNativeDragEnabledProvider.overrideWithValue(false),
        assistantSettingsProvider.overrideWith(
          (Ref ref) => Stream.value((
            config: const AiProviderConfig(
              providerId: 'custom',
              protocol: AiProtocol.chatCompletions,
              baseUrl: '',
              model: '',
              mode: AssistantPermissionMode.acceptEdits,
            ),
            instructions: '',
          )),
        ),
        desktopWindowFrameVisibleProvider.overrideWithValue(true),
        desktopWindowControllerProvider.overrideWithValue(window),
      ],
      child: const RepaintBoundary(key: _captureKey, child: NotemarkApp()),
    ),
  );
  await tester.pump();
  final ProviderContainer container = ProviderScope.containerOf(
    tester.element(find.byType(DesktopShell)),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  await _pumpUntil(
    tester,
    () =>
        container.read(appSettingsProvider).hasValue &&
        !container.read(appSettingsProvider).isLoading &&
        container.read(activeSpaceSessionProvider).value != null &&
        !container.read(activeSpaceSessionProvider).isLoading &&
        container.read(documentsProvider).hasValue &&
        !container.read(documentsProvider).isLoading,
    reason: '${scene.name}：加载设置、非空空间会话与文档列表',
  );
  final SpaceSessionHandle session = container
      .read(activeSpaceSessionProvider)
      .requireValue!;
  final List<ContentEntity> documents = <ContentEntity>[];
  for (int index = 0; index < (scene.split ? 2 : 1); index++) {
    final int now = dependencies.clock.nowMs();
    final ContentEntity entity = ContentEntity(
      id: dependencies.ids.newId(),
      kind: ContentKind.document,
      title: scene.empty
          ? '未命名笔记'
          : (index == 0 ? '深度工作：让笔记成为思考的起点' : '工作台界面验证清单'),
      createdMs: now,
      updatedMs: now,
    );
    final RichTextDocument rich = const MarkdownCodec().decode(
      scene.empty ? '' : (index == 0 ? _writingSample : _checklistSample),
    );
    final ContentBody body = ContentBody(
      contentId: entity.id,
      body: const RichTextJsonCodec().encode(rich),
      format: ContentFormats.richTextJson,
      updatedMs: now,
    );
    final ContentEntity document = await _runReal(
      tester,
      '${scene.name}：SQLite 写入文档 ${index + 1}',
      () => session.content.insert(entity, body: body),
    );
    documents.add(document);
  }
  container.invalidate(documentIndexProvider);
  container.invalidate(documentsProvider);
  await _pumpUntil(tester, () {
    final AsyncValue<List<ContentEntity>> value = container.read(
      documentsProvider,
    );
    return !value.isLoading &&
        value.hasValue &&
        documents.every(
          (ContentEntity document) => value.requireValue.any(
            (ContentEntity item) => item.id == document.id,
          ),
        );
  }, reason: '${scene.name}：通过测试帧刷新已写入的文档列表');

  container
      .read(desktopNavigationSectionProvider.notifier)
      .select(AppRoutes.documents);
  final WorkbenchTabsController controller = container.read(
    workbenchTabsProvider.notifier,
  );
  final List<String> dashboardIds = <String>[
    for (final WorkbenchColumn column
        in container.read(workbenchTabsProvider).columns)
      for (final WorkbenchTab tab in column.tabs)
        if (tab.kind == WorkbenchTabKind.dashboard) tab.id,
  ];
  if (container.read(desktopSidebarExpandedProvider) != scene.panelVisible) {
    container.read(desktopSidebarExpandedProvider.notifier).toggle();
  }
  for (final ContentEntity document in documents) {
    controller.openPath(AppRoutes.document(document.id), title: document.title);
  }
  for (final String id in dashboardIds) {
    controller.closeTab(id);
  }
  if (scene.split) {
    final WorkbenchColumn source = container
        .read(workbenchTabsProvider)
        .activeColumn!;
    final String tabId = source.activeTab!.id;
    expect(controller.splitColumnToNewColumn(source.id), isTrue);
    final String targetId = container
        .read(workbenchTabsProvider)
        .columns
        .last
        .id;
    controller.moveTab(tabId, targetColumnId: targetId, targetIndex: 0);
  }
  final String path = AppRoutes.document(documents.last.id);
  appRouter.go(path);
  await _pumpUntil(
    tester,
    () =>
        appRouter.routeInformationProvider.value.uri.path == path &&
        find.byType(NotemarkRichTextEditor).evaluate().length ==
            documents.length &&
        !container.read(documentsProvider).isLoading,
    reason: '${scene.name}：通过测试帧加载文档编辑器与工作台路由',
  );
  for (int index = 0; index < 4; index++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return _Fixture(container, documents, window, root);
}

const Duration _realTimeout = Duration(seconds: 10);

Future<T> _withRealTimeout<T>(String stage, Future<T> Function() operation) =>
    operation().timeout(
      _realTimeout,
      onTimeout: () =>
          throw TimeoutException('真实异步阶段「$stage」超过 10 秒', _realTimeout),
    );

Future<T> _runReal<T>(
  WidgetTester tester,
  String stage,
  Future<T> Function() operation, {
  bool trace = true,
}) async {
  if (trace) debugPrint('[layout] 开始：$stage');
  final ({T value})? result = await tester.runAsync(() async {
    final T value = await _withRealTimeout(stage, operation);
    return (value: value);
  });
  if (result == null) throw StateError('真实异步阶段失败：$stage');
  if (trace) debugPrint('[layout] 完成：$stage');
  return result.value;
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  required String reason,
}) async {
  debugPrint('[layout] 开始：$reason');
  final Stopwatch elapsed = Stopwatch()..start();
  for (
    int attempt = 0;
    attempt < 1000 && elapsed.elapsed < _realTimeout;
    attempt++
  ) {
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) {
      debugPrint('[layout] 完成：$reason');
      return;
    }
    await _runReal<void>(
      tester,
      '$reason：等待真实 I/O',
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
      trace: false,
    );
  }
  throw TimeoutException('测试帧等待阶段「$reason」超过真实 10 秒', _realTimeout);
}

Future<void> _capture(
  WidgetTester tester,
  Directory workspace,
  _Scene scene,
) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_captureKey));
  final ui.Image image = await _runReal(
    tester,
    '${scene.name}：渲染整窗缓冲区',
    () => boundary.toImage(pixelRatio: 1),
  );
  try {
    expect(image.width, scene.size.width.toInt());
    expect(image.height, scene.size.height.toInt());
    final ByteData? bytes = await _runReal(
      tester,
      '${scene.name}：编码 PNG',
      () => image.toByteData(format: ui.ImageByteFormat.png),
    );
    if (bytes == null) throw StateError('无法编码工作台 PNG：${scene.filename}');
    final File output = File(
      p.join(
        workspace.path,
        'dshtmp',
        'visual-baseline',
        'visual',
        scene.filename,
      ),
    );
    final int written = await _runReal(
      tester,
      '${scene.name}：写入 ${scene.filename}',
      () async {
        await output.parent.create(recursive: true);
        await output.writeAsBytes(
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          flush: true,
        );
        return output.length();
      },
    );
    expect(written, greaterThan(0));
  } finally {
    image.dispose();
  }
}

Directory _findWorkspace() {
  Directory directory = Directory.current;
  for (int index = 0; index < 7; index++) {
    if (File(p.join(directory.path, 'apps', 'notemark_desktop', 'pubspec.yaml'))
        .existsSync()) {
      return directory;
    }
    directory = directory.parent;
  }
  throw StateError('找不到工作区根（apps/notemark_desktop/pubspec.yaml）');
}

class _Scene {
  const _Scene({
    required this.name,
    required this.size,
    required this.brightness,
    required this.filename,
    this.split = false,
    this.panelVisible = true,
    this.empty = false,
  });

  final String name;
  final ui.Size size;
  final Brightness brightness;
  final String filename;
  final bool split;
  final bool panelVisible;
  final bool empty;
}

class _Fixture {
  const _Fixture(this.container, this.documents, this.window, this.root);

  final ProviderContainer container;
  final List<ContentEntity> documents;
  final _FakeWindow window;
  final Directory root;
}

class _FakeWindow extends DesktopWindowController {
  int nativeCalls = 0;

  @override
  bool get focused => true;
  @override
  bool get maximized => false;
  @override
  bool get alwaysOnTop => false;

  @override
  Future<void> startDragging() async => nativeCalls++;
  @override
  Future<void> minimize() async => nativeCalls++;
  @override
  Future<void> close() async => nativeCalls++;
  @override
  Future<void> toggleMaximize() async => nativeCalls++;
  @override
  Future<void> toggleAlwaysOnTop() async => nativeCalls++;
}

const String _writingSample = '''
# 把重要的内容写下来

让笔记成为思考的起点，而不是信息的终点。今天留出一段完整的时间，整理问题、连接想法，再把下一步写清楚。

## 本周的三个重点

- 保持清晰的阅读层级，让标题和正文各得其所。
- 把复杂任务拆成具体行动，每次只推进一个目标。
- 在一天结束前回顾记录，为明天留下明确的起点。

> 真正有价值的记录，能帮助我们在需要时重新进入思考。

## 留一点空间给灵感

好的工具应该安静地陪伴写作。活动栏帮助切换工作，文档列表保留上下文，画布把注意力交还给内容。

**今天的行动：**完成一次专注写作，再用几句话记录收获。
''';

const String _checklistSample = '''
# 检查双栏中的阅读与操作空间

同时打开两份文档，比较左侧的写作内容与右侧的验证清单。展开活动栏后，编辑区域仍应保持清晰可读。

## 布局检查

- 两个编辑栏都能显示标题、正文和工具栏。
- 窄窗口优先保留编辑宽度，常驻文档列表自动收折。
- 保存、重命名与导出操作仍然可以找到。

## 阅读体验

正文行距应舒适，标题层级应清楚。切换浅色与深色主题时，文字与界面边界都需要保持足够对比。
''';
