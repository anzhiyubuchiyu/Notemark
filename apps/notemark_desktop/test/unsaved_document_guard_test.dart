import 'dart:async' show Completer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';

import 'package:notemark_desktop/features/workbench/unsaved_document_guard.dart';

void main() {
  test('文档标签解析实体 ID，非文档与缺少实体的标签不参与确认', () {
    expect(
      documentIdForTab(
        WorkbenchTab(
          id: 'encoded',
          path: '/documents/doc%20id?column=second',
          title: '文档',
        ),
      ),
      'doc id',
    );
    expect(
      documentIdForTab(
        WorkbenchTab(id: 'settings', path: '/settings', title: '设置'),
      ),
      isNull,
    );
    expect(
      documentIdForTab(
        WorkbenchTab(
          id: 'empty',
          path: '/documents',
          title: '空文档',
          kind: WorkbenchTabKind.document,
        ),
      ),
      isNull,
    );
  });

  testWidgets('clean 文档直接允许关闭，不显示弹窗也不保存', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc', dirty: false);
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);

    expect(result.value, isTrue);
    expect(find.byType(AlertDialog), findsNothing);
    expect(editor.saveCalls, 0);
    expect(editor.preserveCalls, 0);
  });

  testWidgets('dirty 文档取消关闭返回 false，不触发任何写入', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc');
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);

    expect(result.value, isNull);
    expect(find.text('标题 doc'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(result.value, isFalse);
    expect(editor.saveCalls, 0);
    expect(editor.preserveCalls, 0);
  });

  testWidgets('保存失败返回 false 并展示编辑器错误', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor(
      'doc',
      saveSucceeded: false,
      error: '保存正文失败',
    );
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isFalse);
    expect(find.widgetWithText(SnackBar, '保存正文失败'), findsOneWidget);
    expect(editor.saveCalls, 1);
    expect(editor.preserveCalls, 0);
  });

  testWidgets('保存失败没有具体错误时展示默认提示', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc', saveSucceeded: false);
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isFalse);
    expect(find.widgetWithText(SnackBar, '未能保存，请重试。'), findsOneWidget);
  });

  testWidgets('保存成功才允许关闭', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc');
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isTrue);
    expect(editor.saveCalls, 1);
    expect(editor.preserveCalls, 0);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('保留草稿失败返回 false 并显示失败原因', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor(
      'doc',
      preserveSucceeded: false,
      error: '草稿写入失败',
    );
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保留草稿并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isFalse);
    expect(find.widgetWithText(SnackBar, '草稿写入失败'), findsOneWidget);
    expect(editor.preserveCalls, 1);
    expect(editor.saveCalls, 0);
  });

  testWidgets('保留草稿成功允许关闭，不保存正文', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc');
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保留草稿并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isTrue);
    expect(editor.preserveCalls, 1);
    expect(editor.saveCalls, 0);
  });

  testWidgets('requireSaved 只允许保存或取消，不提供保留草稿', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc');
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[
      editor,
    ], requireSaved: true);

    expect(find.text('保留草稿并关闭'), findsNothing);
    expect(find.text('保存并关闭'), findsNothing);
    expect(find.text('此窗口有未保存的修改。保存后可在新窗口打开。'), findsOneWidget);
    await tester.tap(find.text('保存并打开'));
    await tester.pumpAndSettle();

    expect(result.value, isTrue);
    expect(editor.saveCalls, 1);
    expect(editor.preserveCalls, 0);
  });

  testWidgets('待确认草稿即使 clean 也禁止 detach，不弹出普通保存确认', (
    WidgetTester tester,
  ) async {
    final _FakeEditor editor = _FakeEditor(
      'doc',
      dirty: false,
      recoveryDraft: const DocumentDraft(
        spaceId: 'space',
        contentId: 'doc',
        text: '尚未确认恢复的草稿',
        format: ContentFormats.markdown,
        baseSavedMs: 1,
        updatedMs: 2,
      ),
    );
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[
      editor,
    ], requireSaved: true);

    expect(result.value, isFalse);
    expect(
      find.widgetWithText(SnackBar, '请先确认恢复或放弃此窗口的草稿，再在新窗口打开。'),
      findsOneWidget,
    );
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('保存并打开'), findsNothing);
    expect(editor.saveCalls, 0);
    expect(editor.preserveCalls, 0);
  });

  testWidgets('延迟保存期间保留 modal 并阻挡外部交互，成功后才允许关闭', (WidgetTester tester) async {
    final Completer<bool> save = Completer<bool>();
    final _FakeEditor editor = _FakeEditor('doc', saveCompleter: save);
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);
    await tester.tap(find.text('保存并关闭'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(editor.saveCalls, 1);
    expect(save.isCompleted, isFalse);
    expect(result.value, isNull);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('正在保存…'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '保存并关闭'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '取消'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '保留草稿并关闭'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('外部操作'), warnIfMissed: false);
    await tester.pump();
    expect(result.outsideInteractions, 0);
    expect(result.value, isNull);
    expect(find.byType(AlertDialog), findsOneWidget);

    save.complete(true);
    await tester.pumpAndSettle();
    expect(result.value, isTrue);
    expect(editor.saveCalls, 1);
    expect(editor.preserveCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
    await tester.tap(find.text('外部操作'));
    await tester.pump();
    expect(result.outsideInteractions, 1);
  });

  testWidgets('仍在保存的文档即使 dirty 为 false 也需确认', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc', dirty: false, saving: true);
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[editor]);

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(result.value, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result.value, isFalse);
  });

  testWidgets('多个未保存文档合并为一个确认对话框', (WidgetTester tester) async {
    final _FakeEditor first = _FakeEditor('first');
    final _FakeEditor second = _FakeEditor('second');
    final _FakeEditor third = _FakeEditor('third');
    final _GuardResult result = await _openGuard(tester, <_FakeEditor>[
      first,
      second,
      third,
    ]);

    expect(find.text('关闭未保存的文档'), findsOneWidget);
    expect(find.text('• 标题 first'), findsOneWidget);
    expect(find.text('• 标题 second'), findsOneWidget);
    expect(find.text('• 标题 third'), findsOneWidget);
    await tester.tap(find.text('保存并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isTrue);
    expect(first.saveCalls, 1);
    expect(second.saveCalls, 1);
    expect(third.saveCalls, 1);
    expect(first.preserveCalls, 0);
    expect(second.preserveCalls, 0);
    expect(third.preserveCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('同一文档的重复标签只确认一次，非文档标签跳过', (WidgetTester tester) async {
    final _FakeEditor editor = _FakeEditor('doc');
    final _GuardResult result = await _openGuard(
      tester,
      <_FakeEditor>[editor],
      tabs: <WorkbenchTab>[
        WorkbenchTab(id: 'settings', path: '/settings', title: '设置'),
        _tab('doc'),
        WorkbenchTab(id: 'duplicate', path: '/documents/doc', title: '重复标签'),
      ],
    );
    await tester.tap(find.text('保留草稿并关闭'));
    await tester.pumpAndSettle();

    expect(result.value, isTrue);
    expect(editor.preserveCalls, 1);
    expect(editor.saveCalls, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });
}

WorkbenchTab _tab(String id) =>
    WorkbenchTab(id: 'tab-$id', path: '/documents/$id', title: '标签 $id');

class _GuardResult {
  bool? value;
  int outsideInteractions = 0;
}

Future<_GuardResult> _openGuard(
  WidgetTester tester,
  List<_FakeEditor> editors, {
  bool requireSaved = false,
  List<WorkbenchTab>? tabs,
}) async {
  final _GuardResult result = _GuardResult();
  final List<WorkbenchTab> candidates =
      tabs ??
      <WorkbenchTab>[
        for (final _FakeEditor editor in editors) _tab(editor.documentId),
      ];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        for (final _FakeEditor editor in editors)
          documentEditorProvider(editor.documentId).overrideWith(() => editor),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Consumer(
            builder: (BuildContext context, WidgetRef ref, Widget? child) {
              for (final _FakeEditor editor in editors) {
                ref.watch(documentEditorProvider(editor.documentId));
              }
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  TextButton(
                    onPressed: () async {
                      result.value = await confirmClosingDocuments(
                        context,
                        ref,
                        candidates,
                        requireSaved: requireSaved,
                      );
                    },
                    child: const Text('请求关闭'),
                  ),
                  TextButton(
                    onPressed: () => result.outsideInteractions++,
                    child: const Text('外部操作'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('请求关闭'));
  await tester.pumpAndSettle();
  return result;
}

class _FakeEditor extends DocumentEditorController {
  _FakeEditor(
    super.documentId, {
    this.dirty = true,
    this.saving = false,
    this.saveSucceeded = true,
    this.preserveSucceeded = true,
    this.error,
    this.recoveryDraft,
    this.saveCompleter,
  });

  final bool dirty;
  final bool saving;
  final bool saveSucceeded;
  final bool preserveSucceeded;
  final String? error;
  final DocumentDraft? recoveryDraft;
  final Completer<bool>? saveCompleter;
  int saveCalls = 0;
  int preserveCalls = 0;

  @override
  Future<DocumentEditorState> build() async => DocumentEditorState(
    content: ContentEntity(
      id: documentId,
      kind: ContentKind.document,
      title: '标题 $documentId',
      createdMs: 1,
      updatedMs: 1,
    ),
    text: '文档正文',
    loading: false,
    dirty: dirty,
    saving: saving,
    recoveryDraft: recoveryDraft,
  );

  @override
  Future<bool> save({bool refreshIndexes = true, bool silent = false}) async {
    saveCalls++;
    final bool succeeded = saveCompleter == null
        ? saveSucceeded
        : await saveCompleter!.future;
    state = AsyncData(
      state.requireValue.copyWith(
        dirty: !succeeded,
        saving: false,
        error: error,
      ),
    );
    return succeeded;
  }

  @override
  Future<bool> preserveDraft() async {
    preserveCalls++;
    state = AsyncData(state.requireValue.copyWith(error: error));
    return preserveSucceeded;
  }
}
