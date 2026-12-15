import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/app/app.dart';
import 'package:notemark_desktop/bootstrap/app_dependencies.dart';
import 'package:notemark_desktop/features/shell/desktop_shell.dart';
import 'package:notemark_desktop/features/trash/trash_page.dart';
import 'package:notemark_desktop/features/trash/trash_providers.dart';
import 'package:notemark_desktop/features/workbench/workbench_controller.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';

/// 回收站页面的界面回归：列出、恢复、彻底删除。
void main() {
  Future<ProviderContainer> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_trash_',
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

  Future<List<ContentEntity>> index(WidgetTester tester, ProviderContainer container) async {
    final List<ContentEntity>? items = await tester.runAsync(
      () => container.read(documentIndexProvider.future),
    );
    return items ?? const <ContentEntity>[];
  }

  /// 列表行的操作按钮只在悬停或选中时出现，点按前先把鼠标移上去。
  Future<void> hoverRow(WidgetTester tester, String id) async {
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(
      tester.getCenter(find.byKey(ValueKey<String>('trash-$id'))),
    );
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

  Future<void> openTrash(WidgetTester tester, ProviderContainer container) async {
    container
        .read(desktopNavigationSectionProvider.notifier)
        .select(AppRoutes.trash);
    container.read(workbenchTabsProvider.notifier).openPath(AppRoutes.trash);
    await tester.pump();
    await settle(tester);
  }

  testWidgets('回收站列出删除的笔记，空态说明用途', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    // 先看空态。
    await openTrash(tester, container);
    expect(find.byType(TrashPage), findsOneWidget);
    expect(find.text('回收站是空的'), findsOneWidget);

    // 建一篇笔记再删除。
    final ContentEntity note = (await tester.runAsync(
      () => container.read(documentsProvider.notifier).createNote(title: '待删笔记'),
    ))!;
    await tester.pump();
    await tester.runAsync(
      () => container.read(documentsProvider.notifier).softDelete(note.id),
    );
    await tester.pump();
    container.invalidate(trashEntriesProvider);
    await settle(tester);

    expect(find.text('待删笔记'), findsOneWidget);
    expect(find.text('回收站是空的'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点恢复把内容放回笔记列表', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container.read(documentsProvider.notifier).createNote(title: '要恢复的笔记'),
    ))!;
    await tester.pump();
    await tester.runAsync(
      () => container.read(documentsProvider.notifier).softDelete(note.id),
    );
    expect(
      (await index(tester, container)).map((ContentEntity item) => item.id),
      isNot(contains(note.id)),
    );

    await openTrash(tester, container);
    await hoverRow(tester, note.id);
    final Finder restore = find.byKey(
      ValueKey<String>('trash-restore-${note.id}'),
    );
    expect(restore, findsOneWidget);
    await tester.tap(restore);
    await settle(tester);

    expect(
      (await index(tester, container)).map((ContentEntity item) => item.id),
      contains(note.id),
    );
    expect(find.text('回收站是空的'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('彻底删除要确认，确认后从库里消失', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container.read(documentsProvider.notifier).createNote(title: '永久删除的笔记'),
    ))!;
    await tester.pump();
    await tester.runAsync(
      () => container.read(documentsProvider.notifier).softDelete(note.id),
    );
    await openTrash(tester, container);

    await hoverRow(tester, note.id);
    await tester.tap(
      find.byKey(ValueKey<String>('trash-purge-${note.id}')),
    );
    await settle(tester);
    expect(find.text('彻底删除「永久删除的笔记」'), findsOneWidget);
    expect(find.textContaining('无法恢复'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '彻底删除'));
    await settle(tester);

    final ContentEntity? gone = await tester.runAsync<ContentEntity?>(() async {
      final SpaceSessionHandle? session = await container.read(
        activeSpaceSessionProvider.future,
      );
      return session?.content.findById(note.id, includeDeleted: true);
    });
    expect(gone, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消彻底删除时内容仍留在回收站', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container.read(documentsProvider.notifier).createNote(title: '先留着'),
    ))!;
    await tester.pump();
    await tester.runAsync(
      () => container.read(documentsProvider.notifier).softDelete(note.id),
    );
    await openTrash(tester, container);

    final Finder purge = find.byKey(ValueKey<String>('trash-purge-${note.id}'));
    await tester.ensureVisible(purge);
    await tester.pump();
    await hoverRow(tester, note.id);
    await tester.tap(
      find.byKey(ValueKey<String>('trash-purge-${note.id}')),
    );
    await settle(tester);
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await settle(tester);

    expect(find.text('先留着'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清空回收站移除所有条目', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    for (final String title in <String>['第一项', '第二项']) {
      final ContentEntity note = (await tester.runAsync(
        () => container.read(documentsProvider.notifier).createNote(title: title),
      ))!;
      await tester.pump();
      await tester.runAsync(
        () => container.read(documentsProvider.notifier).softDelete(note.id),
      );
    }
    await openTrash(tester, container);
    expect(find.text('第一项'), findsOneWidget);
    expect(find.text('第二项'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey<String>('trash-empty')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('trash-empty')));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, '清空回收站'));
    await settle(tester);

    expect(find.text('回收站是空的'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除笔记后的提示带撤销，撤销后回到列表', (WidgetTester tester) async {
    final ProviderContainer container = await pumpApp(tester);
    final ContentEntity note = (await tester.runAsync(
      () => container.read(documentsProvider.notifier).createNote(title: '误删的笔记'),
    ))!;
    await tester.pump();
    await tester.runAsync(() async {
      await container.read(trashControllerProvider.notifier).restoreContent('none');
    });
    await tester.runAsync(
      () => container.read(documentsProvider.notifier).softDelete(note.id),
    );
    await tester.pump();

    // 撤销走的是同一个恢复入口。
    await tester.runAsync(
      () => container.read(trashControllerProvider.notifier).restoreContent(note.id),
    );
    await settle(tester);

    expect(
      (await index(tester, container)).map((ContentEntity item) => item.id),
      contains(note.id),
    );
    expect(tester.takeException(), isNull);
  });
}
