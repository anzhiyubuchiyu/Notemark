import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _editor(NotemarkRichTextController controller) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
);

NotemarkRichTextController _twoLineController() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '第一段')],
      ),
      TextBlockNode(
        id: 'p1',
        inlines: const <InlineNode>[InlineNode(text: '第二段')],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets('点击正文下方留白进入末尾新行，而不是停在最后一段文本末尾', (
    WidgetTester tester,
  ) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder blank = find.byKey(
      const ValueKey<String>('rich-editor-trailing-blank'),
    );
    expect(blank, findsOneWidget);
    final Rect blankRect = tester.getRect(blank);
    final Rect body = tester.getRect(find.byType(NotemarkRichTextEditor));
    final Offset target = Offset(blankRect.center.dx, blankRect.bottom + 80);
    expect(target.dy < body.bottom, isTrue, reason: '落点要在留白里');

    await tester.tapAt(target);
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 2, reason: '末尾应当补出一个新空行');
    expect(controller.selection.caret.blockIndex, 1, reason: '光标应落在末尾新行');
    expect(controller.selection.caret.offset, 0);
  });

  testWidgets('末尾已是空段落时点下方留白只聚焦，不重复追加空行', (
    WidgetTester tester,
  ) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(id: 'p1'),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('rich-editor-trailing-blank')),
      findsNothing,
    );
    final Rect text = tester.getRect(find.text('第一段'));
    await tester.tapAt(Offset(text.center.dx, text.bottom + 80));
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 2, reason: '不应再多出一行空段落');
    expect(controller.selection.caret.blockIndex, 1);
    expect(controller.selection.caret.offset, 0);
  });

  testWidgets('右方向键在块尾跨到下一块块首', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    // 点在段末：原生输入框的选区落到块尾，右方向键才在边界上。
    final Rect first = tester.getRect(find.text('第一段'));
    await tester.tapAt(Offset(first.right - 1, first.center.dy));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();

    expect(controller.selection.caret.blockIndex, 1);
    expect(controller.selection.caret.offset, 0);
  });

  testWidgets('左方向键在块首跨到上一块块尾', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    // 点在第二段最左侧：原生输入框的选区落到块首，方向键才在边界上。
    final Rect second = tester.getRect(find.text('第二段'));
    await tester.tapAt(Offset(second.left + 1, second.center.dy));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();

    expect(controller.selection.caret.blockIndex, 0);
    expect(controller.selection.caret.offset, 3);
  });

  testWidgets('块内方向键不截断，光标仍在原块内移动', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Rect first = tester.getRect(find.text('第一段'));
    await tester.tapAt(Offset(first.left + 1, first.center.dy));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();

    expect(controller.selection.caret.blockIndex, 0, reason: '块内移动应交给原生');
  });

  testWidgets('下方向键在末行跨到下一块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(find.text('第一段'));
    await tester.pump();
    controller.setCaret(0, 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(controller.selection.caret.blockIndex, 1);
  });

  testWidgets('上方向键在首行跨到上一块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(find.text('第二段'));
    await tester.pump();
    controller.setCaret(1, 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();

    expect(controller.selection.caret.blockIndex, 0);
  });

  testWidgets('Shift+右方向键把选区跨块延伸', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _twoLineController();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(find.text('第一段'));
    await tester.pump();
    controller.setCaret(0, 3);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    final DocumentSelection selection = controller.selection;
    expect(selection.isCollapsed, isFalse);
    expect(selection.start.blockIndex, 0);
    expect(selection.start.offset, 3);
    expect(selection.end.blockIndex, 1);
    expect(selection.end.offset, 0);
  });
}