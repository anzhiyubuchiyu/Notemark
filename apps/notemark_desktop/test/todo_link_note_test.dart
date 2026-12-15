import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/todos/todo_detail_page.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 待办「关联笔记」：复用全局搜索浮层挑选既有笔记或文档。
void main() {
  Future<ProviderContainer> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_todo_note_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final AppDependencies dependencies = (await tester.runAsync(
      () => createDependencies(
        AppEnvironment(
          dataRoot: root.path,
          appVersion: 'test',
          platformLabel: 'test',
        ),
        AppDiagnostics(),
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

  /// 列表行的操作按钮只在悬停时出现并可点，先把鼠标移上去。
  Future<void> hover(WidgetTester tester, Finder target) async {
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
    for (int index = 0; index < 6; index += 1) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> openTodo(
    WidgetTester tester,
    ProviderContainer container,
    TodoItem item,
  ) async {
    container
        .read(workbenchTabsProvider.notifier)
        .openPath(AppRoutes.todo(item.id), title: item.title);
    await tester.pump();
    await settle(tester);
    await tester.tap(find.text('笔记'));
    await settle(tester);
  }

  testWidgets('笔记分区有新建与关联两个入口', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '整理测试报告', projectId: 'default'),
    ))!;
    await tester.pump();
    await openTodo(tester, container, item);

    expect(find.text('新建笔记'), findsOneWidget);
    expect(find.text('关联笔记'), findsOneWidget);
    expect(find.text('还没有笔记。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关联笔记用全局搜索挑选，选中后出现在笔记分区', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createNote(title: '终端排查记录'),
    ))!;
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '整理测试报告', projectId: 'default'),
    ))!;
    await tester.pump();
    await openTodo(tester, container, item);

    await tester.tap(find.text('关联笔记'));
    await settle(tester);
    // 弹出的是全局搜索浮层：有搜索框与输入提示。
    expect(find.text('搜索笔记、文档的标题与正文'), findsOneWidget);
    expect(find.text('输入关键词开始搜索'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '终端');
    await settle(tester);
    await settle(tester);
    expect(find.text('终端排查记录'), findsWidgets);

    await tester.tap(find.text('终端排查记录').last);
    await settle(tester);

    // 关联行显示在待办详情里，类型标记为已关联的笔记。
    expect(find.byType(TodoDetailPage), findsOneWidget);
    expect(find.text('终端排查记录'), findsOneWidget);
    expect(find.text('已关联的笔记'), findsOneWidget);
    final TodoDetailsSnapshot? details = container
        .read(todoDetailsProvider(item.id))
        .value;
    expect(details?.noteIds, contains(note.id));
    expect(tester.takeException(), isNull);
  });

  testWidgets('关联来的笔记可解除关联，笔记本身留在库里', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container
          .read(documentsProvider.notifier)
          .createNote(title: '共享的排查记录'),
    ))!;
    final TodoItem item = (await tester.runAsync(
      () => container
          .read(todosProvider.notifier)
          .add(title: '整理测试报告', projectId: 'default'),
    ))!;
    await tester.pump();
    await tester.runAsync(() async {
      final KnowledgeStore store = (await container.read(
        knowledgeStoreProvider.future,
      ))!;
      TodoDetailsStore(store.database).attach(
        item.id,
        'note',
        note.id,
        1000,
      );
    });
    await openTodo(tester, container, item);
    expect(find.text('共享的排查记录'), findsOneWidget);
    expect(find.text('已关联的笔记'), findsOneWidget);

    await hover(tester, find.text('共享的排查记录'));
    await tester.tap(find.byTooltip('解除关联'));
    await settle(tester);

    // 提示条里也会出现标题，因此按数据而非文字判断关联是否已解除。
    final TodoDetailsSnapshot? after = await tester.runAsync<TodoDetailsSnapshot?>(
      () => container.read(todoDetailsProvider(item.id).future),
    );
    expect(after?.noteIds, isNot(contains(note.id)));
    expect(find.text('已关联的笔记'), findsNothing);
    // 解除关联不影响笔记本身。
    final List<ContentEntity> index =
        (await tester.runAsync(
          () => container.read(documentIndexProvider.future),
        )) ??
        const <ContentEntity>[];
    expect(index.map((ContentEntity item) => item.id), contains(note.id));
    expect(tester.takeException(), isNull);
  });


}
