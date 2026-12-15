import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _readOnlyEditor(NotemarkRichTextController controller) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: NotemarkRichTextEditor(controller: controller, readOnly: true),
  ),
);

NotemarkRichTextController _listController() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'l0',
        type: BlockType.numberedList,
        inlines: const <InlineNode>[InlineNode(text: '第一条列表项')],
      ),
      TextBlockNode(
        id: 'l1',
        type: BlockType.numberedList,
        inlines: const <InlineNode>[InlineNode(text: '第二条列表项')],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

List<String> _captureClipboard() {
  final List<String> clipboard = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final Object? args = call.arguments;
          if (args is Map && args['text'] is String) {
            clipboard.add(args['text'] as String);
          }
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}

Future<void> _dragAcrossItems(WidgetTester tester) async {
  final Rect a = tester.getRect(find.text('第一条列表项'));
  final Rect b = tester.getRect(find.text('第二条列表项'));
  final TestGesture gesture = await tester.startGesture(
    Offset(a.left + 4, a.center.dy),
  );
  await tester.pump();
  await gesture.moveTo(Offset(a.left + a.width * 0.4, a.center.dy));
  await tester.pump();
  await gesture.moveTo(Offset(b.left + b.width * 0.4, b.center.dy));
  await tester.pump();
  await gesture.up();
  await tester.pump();
}

Future<void> _pressCopy(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

const String _singleBlockText = 'abcdefghijklmnopqrstuvwxyz0123456789';

NotemarkRichTextController _singleBlockController() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'b0',
        inlines: const <InlineNode>[InlineNode(text: _singleBlockText)],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

NotemarkRichTextController _twoParagraphController() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'b0',
        inlines: const <InlineNode>[InlineNode(text: '第一段文字')],
      ),
      TextBlockNode(
        id: 'b1',
        inlines: const <InlineNode>[InlineNode(text: '第二段文字')],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

/// 在单块输入区内部从左向右拖选一段文字。
Future<void> _dragInsideBlock(WidgetTester tester) async {
  final Rect rect = tester.getRect(find.byType(TextField).first);
  final Offset from = Offset(rect.left + 4, rect.center.dy);
  final Offset to = Offset(rect.left + 80, rect.center.dy);
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= 6; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / 6)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump();
}

void main() {
  testWidgets('只读代码块按 Tab 和退格保持输入框内容与选区', (tester) async {
    final controller = NotemarkRichTextController(
      document: RichTextDocument.of([
        const CodeBlockNode(id: 'code', code: '  value'),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_readOnlyEditor(controller));
    final field = find.byType(EditableText).first;
    await tester.tap(field);
    await tester.pump();
    final local = tester.widget<EditableText>(field).controller;
    local.selection = const TextSelection(baseOffset: 2, extentOffset: 7);
    await tester.pump();
    final before = local.value;
    for (final key in [LogicalKeyboardKey.tab, LogicalKeyboardKey.backspace]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(local.value, before);
      expect(controller.document.plainText, '  value');
    }
  });

  testWidgets('只读正文 Ctrl+K 不打开写入对话框', (tester) async {
    final controller = _listController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.tap(find.byType(EditableText).first);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('链接地址'), findsNothing);
  });

  testWidgets('只读编辑器拖选列表时仍能选出跨块选区', (WidgetTester tester) async {
    final controller = _listController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    await _dragAcrossItems(tester);

    final DocumentSelection selection = controller.selection;
    expect(selection.isCollapsed, isFalse, reason: '只读不是禁止选择，只禁止编辑');
    expect(selection.start.blockIndex, 0);
    expect(selection.end.blockIndex, 1);
  });

  testWidgets('只读编辑器复制跨块列表选区', (WidgetTester tester) async {
    final List<String> clipboard = _captureClipboard();
    final controller = _listController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    await _dragAcrossItems(tester);
    await _pressCopy(tester);

    expect(clipboard, hasLength(1));
    expect(clipboard.single, '第一条列表项\n第二条列表项', reason: '只读视图要能复制列表内容');
  });

  testWidgets('只读编辑器拖选不修改文档', (WidgetTester tester) async {
    final controller = _listController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    await _dragAcrossItems(tester);

    expect(controller.document.blocks.length, 2);
    expect(controller.document.blockAt(0).plainText, '第一条列表项');
    expect(controller.document.blockAt(1).plainText, '第二条列表项');
  });

  testWidgets('只读编辑器在单块内拖选与编辑态一致形成选区', (WidgetTester tester) async {
    final controller = _singleBlockController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    await _dragInsideBlock(tester);

    final DocumentSelection selection = controller.selection;
    expect(selection.isCollapsed, isFalse, reason: '块内拖选只产生选区，不写文档，只读态没有理由禁止');
    expect(
      find.byKey(const ValueKey<String>('document-selection-b0')),
      findsOneWidget,
      reason: '原生选区要同步到文档，叠加层才会画出与编辑态同一层底色',
    );
  });

  testWidgets('只读编辑器双击选词与编辑态一致', (WidgetTester tester) async {
    final controller = _singleBlockController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    final Rect rect = tester.getRect(find.byType(TextField).first);
    final TestGesture gesture = await tester.startGesture(
      Offset(rect.left + 20, rect.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.down(Offset(rect.left + 20, rect.center.dy));
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      controller.selection.isCollapsed,
      isFalse,
      reason: '双击选词只是选择，只读态应当与编辑态一样可用',
    );
  });

  testWidgets('只读编辑器拖选后方向键能收缩选区', (WidgetTester tester) async {
    final controller = _twoParagraphController();
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pump();

    final Rect r0 = tester.getRect(find.byType(TextField).at(0));
    final Rect r1 = tester.getRect(find.byType(TextField).at(1));
    // 从行首槽位起拖：这条路径完全由外层接管，抬手后需要把选区交回输入框。
    final TestGesture gesture = await tester.startGesture(
      Offset(r0.left - 6, r0.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(
        Offset(
          r0.left + 20,
          r0.center.dy + (r1.center.dy - r0.center.dy) * i / 8,
        ),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.selection.isCollapsed, isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();

    expect(
      controller.selection.isCollapsed,
      isTrue,
      reason: '抬手后选区要交回输入框，方向键才能像编辑态一样收缩选区',
    );
  });

  testWidgets('只读编辑器失焦后不再接管 Ctrl+C', (WidgetTester tester) async {
    final List<String> written = <String>[];
    final NotemarkRichTextController controller = _twoParagraphController();
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            readOnly: true,
            onWriteRichClipboard: (String html, String text) async =>
                written.add(text),
          ),
        ),
      ),
    );
    await tester.pump();

    final Rect r0 = tester.getRect(find.byType(TextField).at(0));
    final TestGesture gesture = await tester.startGesture(
      Offset(r0.left - 6, r0.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(Offset(r0.left + 20 + i * 2, r0.center.dy + i * 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await _pressCopy(tester);
    await tester.pumpAndSettle();

    expect(written, isEmpty, reason: '编辑器没有焦点时 Ctrl+C 属于别处，编辑器不应再写剪贴板');
  });

  testWidgets('只读编辑器表格单元格拖选与编辑态一致', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'tb',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'A1')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'B1')]),
              ],
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'A2')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'B2')]),
              ],
            ],
            headerRows: 1,
          ),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_readOnlyEditor(controller));
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(
      find.byKey(const ValueKey<String>('table-cell-tb-0-0')),
    );
    final Rect last = tester.getRect(
      find.byKey(const ValueKey<String>('table-cell-tb-1-1')),
    );
    final TestGesture gesture = await tester.startGesture(
      first.center,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await gesture.moveTo(Offset.lerp(first.center, last.center, i / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump();

    bool highlighted(int row, int column) {
      final Finder cell = find.byKey(
        ValueKey<String>('table-cell-tb-$row-$column'),
      );
      final Container container = tester.widget<Container>(cell);
      final Color? color = (container.decoration! as BoxDecoration).color;
      if (color == null) return false;
      return color.toARGB32() ==
          AppSelectionStyle.cellBackground(tester.element(cell)).toARGB32();
    }

    expect(
      <bool>[
        highlighted(0, 0),
        highlighted(0, 1),
        highlighted(1, 0),
        highlighted(1, 1),
      ],
      <bool>[true, true, true, true],
      reason: '单元格矩形拖选只是选择态，只读态也应当与编辑态一样可拖出范围',
    );
    await gesture.up();
    await tester.pump();

    // 拖选过程中不得修改文档。
    expect(controller.document.blockAt(0), isA<TableBlockNode>());
  });
}
