import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart' show WorkspaceFileWriters;
import 'package:notemark_desktop/features/files/file_drag_source.dart';
import 'package:notemark_desktop/features/files/files_page.dart';
import 'package:notemark_desktop/features/files/local_file_editor.dart';
import 'package:notemark_desktop/features/knowledge/knowledge_providers.dart';
import 'package:notemark_desktop/infrastructure/local_file_workspace.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

void main() {
  test('仅保存成功的磁盘版本登记为 human，草稿与冲突保留其他运行的来源', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final path = harness.file.path;
    final workspace = harness.workspace;
    final writers = WorkspaceFileWriters.shared;
    await harness.file.writeAsString('one\r\ntwo');
    final original = await workspace.readFile(path);
    await workspace.preserveDraft(original, '草稿');
    expect(writers.lookup(path, original.fingerprint, 'r')['source'], 'unknown');
    await harness.file.writeAsString('other');
    final changed = await workspace.readFile(path, recoverDraft: false);
    writers.recordAgent(path, changed.fingerprint, 'worker', 'r');
    await expectLater(
      workspace.saveFile(original, '冲突'),
      throwsA(isA<LocalFileConflict>()),
    );
    expect(writers.lookup(path, changed.fingerprint, 'r')['source'], 'self');
    await workspace.saveFile(original, '用户\n保存', overwrite: true);
    final disk = await workspace.readFile(path, recoverDraft: false);
    expect(await harness.file.readAsString(), '用户\r\n保存');
    expect(writers.lookup(path, disk.fingerprint, 'r')['source'], 'human');
  });

  test('同路径复用编辑状态，不同文件切换保留未保存内容', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final controller = harness.controller;
    await Future.wait([
      controller.open(harness.file.path),
      controller.open(p.join(harness.root.path, '.', '正文.md')),
    ]);
    expect(harness.state.files, hasLength(1));
    controller.edit(harness.file.path, '未保存正文');
    await controller.open(p.join(harness.root.path, '.', '正文.md'));
    expect(harness.state.files, hasLength(1));
    expect(harness.state.active!.dirty, isTrue);
    expect(harness.state.active!.text, '未保存正文');
    final second = File(p.join(harness.root.path, '第二.txt'));
    await second.writeAsString('第二');
    await controller.open(second.path);
    controller.activate(harness.file.path);
    expect(harness.state.files, hasLength(2));
    expect(harness.state.active!.text, '未保存正文');
    expect(await harness.file.readAsString(), '# 磁盘正文');
  });
  test('草稿关闭后再次打开恢复，保存后清除dirty并写入磁盘', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.controller.open(harness.file.path);
    harness.controller.edit(harness.file.path, '恢复正文');
    await harness.controller.preserve(harness.file.path);
    await harness.controller.close(harness.file.path);
    await harness.controller.open(harness.file.path);
    expect(harness.state.active!.document.recovered, isTrue);
    expect(harness.state.active!.dirty, isTrue);
    expect(await harness.controller.save(harness.file.path), isTrue);
    expect(await harness.file.readAsString(), '恢复正文');
    expect(harness.state.active!.dirty, isFalse);
    expect(
      (await harness.workspace.readFile(harness.file.path)).recovered,
      isFalse,
    );
  });
  test('无本地修改时自动重载外部变化，dirty时保留两份并拒绝静默覆盖', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.controller.open(harness.file.path);
    await harness.file.writeAsString('外部一');
    await harness.controller.checkExternalChanges();
    expect(harness.state.active!.text, '外部一');
    expect(harness.state.active!.dirty, isFalse);
    harness.controller.edit(harness.file.path, '本地编辑');
    await harness.file.writeAsString('外部二');
    await harness.controller.checkExternalChanges();
    expect(harness.state.active!.externalChanged, isTrue);
    expect(harness.state.active!.text, '本地编辑');
    await expectLater(
      harness.controller.save(harness.file.path),
      throwsA(isA<LocalFileConflict>()),
    );
    expect(await harness.file.readAsString(), '外部二');
    await harness.controller.save(harness.file.path, overwrite: true);
    expect(harness.state.active!.dirty, isFalse);
    expect(await harness.file.readAsString(), '本地编辑');
  });
  test('保存进行中的新输入仍标记未保存，不允许关闭确认误判', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    await harness.controller.open(harness.file.path);
    harness.controller.edit(harness.file.path, '保存中的版本');
    harness.workspace.saveEntered = Completer<void>();
    harness.workspace.saveGate = Completer<void>();
    final saving = harness.controller.save(harness.file.path);
    await harness.workspace.saveEntered!.future;
    harness.controller.edit(harness.file.path, '保存期间的新输入');
    harness.workspace.saveGate!.complete();
    expect(await saving, isFalse);
    expect(harness.state.active!.dirty, isTrue);
    expect(harness.state.active!.text, '保存期间的新输入');
    expect(await harness.file.readAsString(), '保存中的版本');
    expect(await harness.controller.save(harness.file.path), isTrue);
    expect(await harness.file.readAsString(), '保存期间的新输入');
  });
  test('目录重命名后同步已打开文件路径和草稿', () async {
    final harness = await _Harness.create();
    addTearDown(harness.dispose);
    final directory = await harness.workspace.createEntry(
      harness.root.path,
      '旧目录',
      isDirectory: true,
    );
    final path = await harness.workspace.createEntry(directory, '草稿.md');
    await harness.controller.open(path);
    harness.controller.edit(path, '目录内草稿');
    await harness.controller.preserve(path);
    final target = await harness.workspace.renameEntry(directory, '新目录');
    await harness.controller.rebasePath(directory, target);
    final newPath = p.join(target, '草稿.md');
    expect(harness.state.activePath, newPath);
    expect(harness.state.active!.dirty, isTrue);
    expect((await harness.workspace.readFile(newPath)).text, '目录内草稿');
  });

  testWidgets('本地文件源码/预览/编辑切换与Ctrl+S真实保存', (tester) async {
    final harness = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushIo(tester, harness: harness);
      await tester.runAsync(harness.dispose);
    });
    await tester.runAsync(() => harness.controller.open(harness.file.path));
    await _page(tester, harness);
    // Markdown 默认进预览。
    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('mode-source:${harness.file.path}')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(ValueKey('source:${harness.file.path}')),
      '# 编辑标题\n\n**粗体** 与 \$x^2\$',
    );
    await tester.pump();
    expect(harness.state.active!.dirty, isTrue);
    harness.workspace.saved = Completer<void>();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await _flushIo(
      tester,
      harness: harness,
      complete: () => harness.workspace.saved!.isCompleted,
    );
    await tester.pumpAndSettle();
    expect(harness.state.active!.dirty, isFalse);
    expect(
      await tester.runAsync(() => harness.file.readAsString()),
      contains('编辑标题'),
    );
    await tester.tap(find.byKey(ValueKey('mode-preview:${harness.file.path}')));
    await tester.pumpAndSettle();
    expect(find.byType(LocalFileEditor), findsOneWidget);
    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('取消文件关闭保留脏状态，保留草稿并关闭不改磁盘', (tester) async {
    final harness = (await tester.runAsync(
      () => _Harness.create().timeout(const Duration(seconds: 5)),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushIo(tester, harness: harness);
      await tester.runAsync(
        () => harness.dispose().timeout(const Duration(seconds: 5)),
      );
    });
    await tester.runAsync(
      () => harness.controller
          .open(harness.file.path)
          .timeout(const Duration(seconds: 5)),
    );
    harness.controller.edit(harness.file.path, '草稿内容');
    await _page(tester, harness);
    await tester.tap(find.byTooltip('关闭文件'));
    await tester.pumpAndSettle();
    expect(find.text('此文件有未保存的修改。'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(harness.state.active!.dirty, isTrue);
    await tester.tap(find.byTooltip('关闭文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保留草稿并关闭'));
    await _flushIo(
      tester,
      harness: harness,
      complete: () => harness.state.files.isEmpty,
    );
    expect(harness.state.files, isEmpty);
    expect(await tester.runAsync(() => harness.file.readAsString()), '# 磁盘正文');
    await tester.runAsync(
      () => harness.controller
          .open(harness.file.path)
          .timeout(const Duration(seconds: 5)),
    );
    expect(harness.state.active!.text, '草稿内容');
  });
  testWidgets('保存关闭只在真实文件写入后移除buffer', (tester) async {
    final harness = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushIo(tester, harness: harness);
      await tester.runAsync(harness.dispose);
    });
    await tester.runAsync(() => harness.controller.open(harness.file.path));
    harness.controller.edit(harness.file.path, '保存关闭正文');
    await _page(tester, harness);
    await tester.tap(find.byTooltip('关闭文件'));
    await tester.pumpAndSettle();
    harness.workspace.saved = Completer<void>();
    await tester.tap(find.text('保存并关闭'));
    await _flushIo(
      tester,
      harness: harness,
      complete: () => harness.workspace.saved!.isCompleted,
    );
    await _flushIo(
      tester,
      harness: harness,
      complete: () => harness.state.files.isEmpty,
    );
    expect(harness.state.files, isEmpty);
    expect(await tester.runAsync(() => harness.file.readAsString()), '保存关闭正文');
  });
  testWidgets('无目录空态与窄列布局不溢出', (tester) async {
    final harness = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushIo(tester, harness: harness);
      await tester.runAsync(harness.dispose);
    });
    await tester.runAsync(
      () => harness.workspace.removeRoot(harness.root.path),
    );
    await tester.binding.setSurfaceSize(const Size(260, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _page(tester, harness);
    expect(find.text('打开一个文件夹开始浏览'), findsOneWidget);
    expect(find.text('添加一个本地工作目录，开始第一个项目。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只渲染编辑区时不重复目录树，切换文件后回到旧文件显示其正文', (tester) async {
    final harness = (await tester.runAsync(_Harness.create))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushIo(tester, harness: harness);
      await tester.runAsync(harness.dispose);
    });
    final second = File(p.join(harness.root.path, '第二.md'));
    await tester.runAsync(() => second.writeAsString('# 第二正文'));
    await tester.runAsync(() => harness.controller.open(harness.file.path));
    await tester.runAsync(() => harness.controller.open(second.path));
    await tester.runAsync(() async {
      harness.controller.activate(harness.file.path);
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: const MaterialApp(
          home: Scaffold(body: FilesPage(editorOnly: true)),
        ),
      ),
    );
    await _flushIo(tester, harness: harness);

    // 编辑区不重复目录树，也不渲染项目筛选与添加目录标题。
    expect(find.byType(FileDragSource), findsNothing);
    expect(find.text('全部工作目录'), findsNothing);
    expect(find.text('搜索所有文件…'), findsNothing);
    // 正文文件默认进预览，切到源码后才显示裸文本输入框。
    expect(find.byType(NotemarkMarkdownView), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('mode-source:${harness.file.path}')));
    await tester.pump();
    expect(
      find.byKey(ValueKey<String>('source:${harness.file.path}')),
      findsOneWidget,
    );

    // 内部多文件标签仍可用：切到第二个文件、再切回第一个都显示各自正文。
    harness.controller.activate(second.path);
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('mode-source:${second.path}')));
    await tester.pump();
    final Finder secondField = find.byKey(
      ValueKey<String>('source:${second.path}'),
    );
    expect(secondField, findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: secondField, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      '# 第二正文',
    );

    harness.controller.activate(harness.file.path);
    await tester.pump();
    final Finder firstField = find.byKey(
      ValueKey<String>('source:${harness.file.path}'),
    );
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: firstField, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      '# 磁盘正文',
    );
    // 打开入口只在左侧目录面板，文件区不重复；保存类操作集中在标签栏右侧。
    expect(find.byTooltip('打开文件'), findsNothing);
    expect(find.byTooltip('打开文件夹'), findsNothing);
    expect(find.byTooltip('保存 (Ctrl+S)'), findsOneWidget);
    expect(find.byTooltip('保存全部'), findsOneWidget);
    expect(find.byTooltip('重新载入'), findsOneWidget);
    expect(find.byTooltip('在系统中打开'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _page(WidgetTester tester, _Harness harness) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: const MaterialApp(home: Scaffold(body: FilesPage())),
    ),
  );
  await _flushIo(tester, harness: harness);
  expect(find.byType(LinearProgressIndicator), findsNothing);
  if (harness.workspace.roots.isNotEmpty) {
    expect(harness.workspace.completedDirectoryReads, greaterThan(0));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is FileDragSource &&
            p.equals(widget.path, harness.file.path),
      ),
      findsOneWidget,
    );
  }
}

Future<void> _flushIo(
  WidgetTester tester, {
  required _Harness harness,
  bool Function()? complete,
}) async {
  // 目录定时刷新会重新读取磁盘，交替推进真实 IO 和虚拟时钟。
  await tester.pump(const Duration(milliseconds: 350));
  for (var turn = 0; turn < 200; turn++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (harness.workspace.pendingOperations == 0 &&
        !harness.state.files.any((file) => file.saving) &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty &&
        (complete?.call() ?? true)) {
      return;
    }
  }
  throw TestFailure(
    '本地文件加载或保存未完成：pending=${harness.workspace.pendingOperations}，directoryReads=${harness.workspace.completedDirectoryReads}，saving=${harness.state.files.any((file) => file.saving)}',
  );
}

class _ObservedWorkspace extends LocalFileWorkspace {
  _ObservedWorkspace({required super.stateFile});
  Completer<void>? saved, saveEntered, saveGate;
  int pendingOperations = 0, completedDirectoryReads = 0;
  @override
  Future<List<LocalFileEntry>> listDirectory(String path) async {
    pendingOperations++;
    try {
      final result = await super.listDirectory(path);
      completedDirectoryReads++;
      return result;
    } finally {
      pendingOperations--;
    }
  }

  @override
  Future<void> preserveDraft(LocalFileDocument document, String text) async {
    pendingOperations++;
    try {
      await super.preserveDraft(document, text);
    } finally {
      pendingOperations--;
    }
  }

  @override
  Future<void> discardDraft(String path) async {
    pendingOperations++;
    try {
      await super.discardDraft(path);
    } finally {
      pendingOperations--;
    }
  }

  @override
  Future<LocalFileDocument> saveFile(
    LocalFileDocument original,
    String text, {
    bool overwrite = false,
  }) async {
    if (saveEntered?.isCompleted == false) saveEntered!.complete();
    if (saveGate != null) await saveGate!.future;
    final result = await super.saveFile(original, text, overwrite: overwrite);
    if (saved?.isCompleted == false) saved!.complete();
    return result;
  }
}

class _Harness {
  _Harness(this.scratch, this.root, this.file, this.workspace, this.container);
  final Directory scratch, root;
  final File file;
  final _ObservedWorkspace workspace;
  final ProviderContainer container;
  LocalFilesController get controller =>
      container.read(localFilesControllerProvider.notifier);
  LocalFilesState get state => container.read(localFilesControllerProvider);
  static Future<_Harness> create() async {
    final workspaceRoot =
        p.basename(Directory.current.path) == 'notemark_desktop'
        ? p.normalize(p.join(Directory.current.path, '..', '..'))
        : Directory.current.path;
    final temporary = Directory(p.join(workspaceRoot, 'dshtmp'));
    await temporary.create(recursive: true);
    final scratch = await temporary.createTemp('local-file-ui-');
    final root = await Directory(p.join(scratch.path, '工作目录')).create();
    final file = File(p.join(root.path, '正文.md'));
    await file.writeAsString('# 磁盘正文');
    final workspace = _ObservedWorkspace(
      stateFile: p.join(scratch.path, 'state', 'local-files.json'),
    );
    await workspace.load();
    await workspace.addRoot(root.path);
    final container = ProviderContainer(
      overrides: [
        localFileWorkspaceProvider.overrideWith((ref) async => workspace),
        localFileNativeDragEnabledProvider.overrideWithValue(false),
        knowledgeSnapshotProvider.overrideWith((ref) async => null),
      ],
    );
    await container.read(localFileWorkspaceProvider.future);
    container.read(localFilesControllerProvider);
    return _Harness(scratch, root, file, workspace, container);
  }

  Future<void> dispose() async {
    for (final file in state.files.toList()) {
      await controller.close(file.path);
    }
    container.dispose();
    await workspace.dispose();
    await scratch.delete(recursive: true);
  }
}
