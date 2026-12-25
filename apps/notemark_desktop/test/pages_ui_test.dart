import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';

import 'package:notemark_desktop/features/documents/document_editor_page.dart';
import 'package:notemark_desktop/features/documents/documents_page.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_desktop/features/settings/settings_page.dart';
import 'package:notemark_desktop/features/todos/todos_page.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 页面层交互回归：命令面板、文档列表与编辑、待办就地编辑。
void main() {
  Future<ProviderContainer> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_pages_',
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

  testWidgets('Ctrl+K 打开命令面板并按名称跳转', (WidgetTester tester) async {
    await pumpApp(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(find.text('跳转到页面或打开内容…'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '待办');
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('待办'), findsWidgets);

    await tester.tap(find.text('待办').last);
    await tester.pumpAndSettle();
    expect(find.text('跳转到页面或打开内容…'), findsNothing);
  });

  /// 列表相关断言限定在知识库/笔记页面内，避免命中首页「最近打开」里的同名标题。
  Finder withinDocuments(Finder matching) =>
      find.descendant(of: find.byType(DocumentsPage), matching: matching);

  /// 通过活动栏「更多」菜单到达不常驻活动栏的一级入口。
  Future<void> openFromMoreMenu(WidgetTester tester, String label) async {
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-navigation-more')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text(label).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('知识库与笔记分离：笔记始终位于根目录', (tester) async {
    final container = await pumpApp(tester);
    final docs = container.read(documentsProvider.notifier);
    await tester.runAsync(() => docs.createDocument(title: '知识库文档'));
    await tester.pump();
    final note = (await tester.runAsync(() => docs.createNote(title: '独立笔记')))!;
    await tester.pump();

    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(withinDocuments(find.text('知识库文档')), findsWidgets);
    expect(withinDocuments(find.text('独立笔记')), findsNothing);
    await tester.tap(find.byTooltip('新建内容'));
    await tester.pumpAndSettle();
    // 只校验菜单项本身，首页快捷入口也有「新建笔记」文案。
    expect(find.widgetWithText(PopupMenuItem<String>, '新建文件夹'), findsOneWidget);
    expect(find.widgetWithText(PopupMenuItem<String>, '新建文档'), findsOneWidget);
    expect(find.widgetWithText(PopupMenuItem<String>, '新建笔记'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('笔记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(withinDocuments(find.text('独立笔记')), findsWidgets);
    expect(withinDocuments(find.text('知识库文档')), findsNothing);
    expect(find.byTooltip('新建笔记'), findsOneWidget);
    expect(find.byTooltip('新建内容'), findsNothing);
    await tester.tap(find.byTooltip('新建笔记'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(PopupMenuItem<String>, '新建笔记'), findsOneWidget);
    expect(find.widgetWithText(PopupMenuItem<String>, '新建文件夹'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    final body = await tester.runAsync(() async {
      final session = container.read(activeSpaceSessionProvider).value;
      return session!.content.readBody(note.id);
    });
    expect(body?.format, ContentFormats.markdown);
    expect(tester.takeException(), isNull);
  });

  testWidgets('知识库文件夹可进入目录，删除后内容回到上级', (tester) async {
    final container = await pumpApp(tester);
    final docs = container.read(documentsProvider.notifier);
    final folder = (await tester.runAsync(
      () => docs.createFolder(title: '项目资料'),
    ))!;
    await tester.runAsync(
      () => docs.createDocument(title: '目录内文档', parentId: folder.id),
    );
    await tester.pump();
    await tester.runAsync(() => docs.createDocument(title: '根目录文档'));
    await tester.runAsync(() => docs.createNote(title: '根目录笔记'));
    await tester.pump();

    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(withinDocuments(find.text('项目资料')), findsWidgets);
    expect(withinDocuments(find.text('根目录文档')), findsWidgets);
    expect(withinDocuments(find.text('目录内文档')), findsNothing);
    expect(withinDocuments(find.text('根目录笔记')), findsNothing);
    await tester.tap(withinDocuments(find.text('项目资料')).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(withinDocuments(find.text('目录内文档')), findsWidgets);
    expect(withinDocuments(find.text('根目录文档')), findsNothing);

    await tester.runAsync(() => docs.deleteFolder(folder.id));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(withinDocuments(find.text('项目资料')), findsNothing);
    expect(withinDocuments(find.text('目录内文档')), findsWidgets);
    expect(withinDocuments(find.text('根目录文档')), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('命令面板旧名称进入笔记筛选，内容菜单可打开图谱', (tester) async {
    final container = await pumpApp(tester);
    await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createDocument(title: '筛选外文档'),
    );
    await tester.pump();
    await tester.runAsync(
      () =>
          container.read(documentsProvider.notifier).createNote(title: '筛选内笔记'),
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField).last, '文字笔记');
    await tester.pump();
    await tester.tap(find.text('笔记').last);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(desktopNavigationSectionProvider), AppRoutes.notes);
    // 笔记同时出现在侧栏列表与首页「最近打开」，断言限定在知识库列表内。
    expect(withinDocuments(find.text('筛选内笔记')), findsOneWidget);
    expect(withinDocuments(find.text('筛选外文档')), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('desktop-activity-/notes')),
      findsWidgets,
    );
    expect(
      find.byKey(const ValueKey<String>('desktop-activity-/note-graph')),
      findsNothing,
    );
    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('知识库视图'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('关系图谱').last);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.noteGraph,
    );
    expect(find.byType(DocumentsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文档列表：选择文档打开编辑器并保留列表', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity document = (await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createDocument(title: '设计复盘'),
    ))!;
    await tester.pump();
    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(withinDocuments(find.text('设计复盘')), findsOneWidget);
    await tester.tap(withinDocuments(find.text('设计复盘')));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentEditorPage), findsOneWidget);
    expect(find.byType(DocumentsPage), findsOneWidget);
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(
      router.routeInformationProvider.value.uri.path,
      AppRoutes.document(document.id),
    );
    expect(find.text('设计复盘'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('文档编辑器右上角可打开关系图谱', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity document = (await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createDocument(title: '图谱入口'),
    ))!;
    await tester.pump();
    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(withinDocuments(find.text('图谱入口')));
    await tester.pumpAndSettle();
    expect(find.byType(DocumentEditorPage), findsOneWidget);

    final Finder graphButton = find.byTooltip('关系图谱');
    expect(graphButton, findsOneWidget);
    await tester.tap(graphButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );
    expect(router.routeInformationProvider.value.uri.path, AppRoutes.noteGraph);
    expect(find.textContaining('个节点'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(document.id, isNotEmpty);
  });

  testWidgets('文档列表：搜索框就地过滤标题', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    for (final String title in <String>['键盘布局草稿', '会议要点']) {
      await tester.runAsync(() async {
        await container
            .read(documentsProvider.notifier)
            .createDocument(title: title);
      });
      await tester.pump();
    }
    await tester.pump();
    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(withinDocuments(find.text('键盘布局草稿')), findsOneWidget);
    await tester.enterText(withinDocuments(find.byType(TextField)).first, '会议');
    await tester.pump(const Duration(milliseconds: 200));
    expect(withinDocuments(find.text('会议要点')), findsOneWidget);
    expect(withinDocuments(find.text('键盘布局草稿')), findsNothing);

    await tester.enterText(withinDocuments(find.byType(TextField)).first, '');
    await tester.pump(const Duration(milliseconds: 200));
    expect(withinDocuments(find.text('键盘布局草稿')), findsOneWidget);
  });

  testWidgets('数据空间不提供多窗口入口', (WidgetTester tester) async {
    await pumpApp(tester);
    await openFromMoreMenu(tester, '数据空间');

    expect(find.text('数据空间'), findsWidgets);
    expect(find.byTooltip('在新窗口打开空间'), findsNothing);
    expect(find.text('空间窗口'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('待办：新建按钮进入二级页面，创建后写入并显示在列表', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await tester.tap(find.byTooltip('待办'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    // 左侧待办面板不再就地录入，只保留清单与新建入口。
    expect(
      find.descendant(
        of: find.byType(TodosPage),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
      reason: '待办面板只剩搜索框，没有添加输入框',
    );
    final Finder newTask = find.byKey(const ValueKey<String>('todos-new-task'));
    expect(newTask, findsOneWidget);
    await tester.tap(newTask);
    await tester.pumpAndSettle();

    // 二级页面：标题输入框、项目、父任务、标签与创建按钮。
    expect(find.text('NEW TASK · 新建待办'), findsNothing);
    expect(find.text('新建待办'), findsWidgets);
    final Finder title = find.byKey(const ValueKey<String>('todo-new-title'));
    expect(title, findsOneWidget);
    await tester.enterText(title, '整理剪贴板');
    await tester.tap(find.byKey(const ValueKey<String>('todo-new-submit')));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(container.read(todosProvider).value ?? <TodoItem>[], hasLength(1));
    expect(find.text('整理剪贴板'), findsWidgets);
  });

  testWidgets('设置：模态内分组索引切换内容', (WidgetTester tester) async {
    await pumpApp(tester);
    await tester.tap(
      find.byKey(const ValueKey<String>('desktop-activity-/settings')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('主题模式'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('settings-rail-data')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('数据根目录'), findsOneWidget);
    expect(find.text('主题模式'), findsNothing);

    // 关闭后回到原页面，不残留遮罩。
    await tester.tap(find.byTooltip('关闭设置'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('知识库行内操作提供重命名与删除', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await tester.runAsync(() async {
      await container
          .read(documentsProvider.notifier)
          .createDocument(title: '悬停样例');
    });
    await tester.pump();
    await tester.tap(find.byTooltip('知识库'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(withinDocuments(find.text('悬停样例')), findsWidgets);
    await tester.tap(find.byTooltip('文档操作'));
    await tester.pumpAndSettle();
    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('移动到文件夹'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('笔记与知识库标签激活不再切换左侧导航域', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createDocument(title: '分类文档'),
    );
    await tester.pump();
    await tester.runAsync(
      () =>
          container.read(documentsProvider.notifier).createNote(title: '随手笔记'),
    );
    await tester.pump();
    container.invalidate(knowledgeSnapshotProvider);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final List<ContentEntity> contents =
        container.read(knowledgeSnapshotProvider).value?.contents ??
        const <ContentEntity>[];
    final ContentEntity note = contents.firstWhere(
      (ContentEntity item) => item.kind == ContentKind.note,
    );
    final ContentEntity document = contents.firstWhere(
      (ContentEntity item) => item.kind == ContentKind.document,
    );
    final GoRouter router = GoRouter.of(
      tester.element(find.byType(DesktopShell)),
    );

    router.go(AppRoutes.document(note.id));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.conversations,
      reason: '笔记详情标签激活不驱动左侧导航域，保持原有入口',
    );

    router.go(AppRoutes.document(document.id));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      container.read(desktopNavigationSectionProvider),
      AppRoutes.conversations,
      reason: '知识库文档标签激活不驱动左侧导航域，保持原有入口',
    );
    expect(tester.takeException(), isNull);
  });
}
