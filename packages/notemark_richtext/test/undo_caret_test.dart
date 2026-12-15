import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 撤销/重做必须把光标一起带回。
///
/// 文档与选区在历史快照里成对保存，输入框回写正文时必须以文档选区为准，
/// 不能只按前后公共前后缀平移输入框自己的旧光标：撤销一次删除时，旧光标
/// 正好落在删除点上，平移后会停在原地，看起来就是「文字回来了、光标没回来」。
void main() {
  Future<NotemarkRichTextController> pump(
    WidgetTester tester,
    String text,
  ) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: <InlineNode>[InlineNode(text: text)],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  /// 正文块的输入框控制器。
  TextEditingController fieldOf(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText).first).controller;

  /// 把光标放到块内指定偏移，并确认已同步到文档选区。
  Future<void> placeCaret(
    WidgetTester tester,
    NotemarkRichTextController controller,
    int offset,
  ) async {
    fieldOf(tester).selection = TextSelection.collapsed(offset: offset);
    await tester.pumpAndSettle();
    expect(controller.selection.caret.offset, offset);
  }

  testWidgets('撤销一次退格删除后，输入框光标回到补回的文字之后', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好世界');
    await placeCaret(tester, controller, 4);

    controller.deleteBackward();
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世');
    expect(fieldOf(tester).selection.extentOffset, 3);

    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世界');
    expect(controller.selection.caret.offset, 4);
    expect(
      fieldOf(tester).selection.extentOffset,
      4,
      reason: '撤销后输入框光标必须跟到恢复的文档选区，而不是停在删除点',
    );
  });

  testWidgets('撤销块中间的删除后，光标回到被删文字之后', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好世界');
    await placeCaret(tester, controller, 2);

    controller.deleteBackward();
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你世界');

    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世界');
    expect(controller.selection.caret.offset, 2);
    expect(fieldOf(tester).selection.extentOffset, 2);
  });

  testWidgets('撤销一次插入后，光标回到插入前的落点', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好');
    await placeCaret(tester, controller, 2);

    controller.insertText('世界');
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世界');
    expect(fieldOf(tester).selection.extentOffset, 4);

    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好');
    expect(fieldOf(tester).selection.extentOffset, 2);
  });

  testWidgets('重做一次删除后，光标跟到删除后的落点', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好世界');
    await placeCaret(tester, controller, 4);

    controller.deleteBackward();
    await tester.pumpAndSettle();
    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(fieldOf(tester).selection.extentOffset, 4);

    expect(controller.redo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世');
    expect(controller.selection.caret.offset, 3);
    expect(fieldOf(tester).selection.extentOffset, 3);
  });

  testWidgets('没有光标时 Ctrl+Z 也能撤销（编辑区根焦点接键）', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好');
    await placeCaret(tester, controller, 2);
    controller.insertText('世界');
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '你好世界');

    // 把焦点从正文输入框移走：模拟「没有光标」但是仍在编辑区。
    fieldOf(tester).selection = const TextSelection.collapsed(offset: 4);
    await tester.pumpAndSettle();
    final Rect editorRect = tester.getRect(find.byType(NotemarkRichTextEditor));
    await tester.tapAt(Offset(editorRect.left + 4, editorRect.top + 4));
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(controller.document.plainText, '你好', reason: '没有正文光标时，编辑区本身也要能接住撤销');
  });

  testWidgets('撤销删除块后，焦点回到恢复后的光标块', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const TextBlockNode(
          id: 'a',
          inlines: <InlineNode>[InlineNode(text: '你好')],
        ),
        const TextBlockNode(
          id: 'b',
          inlines: <InlineNode>[InlineNode(text: '世界')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder fields = find.byType(EditableText);
    await tester.tap(fields.at(1));
    await tester.pumpAndSettle();
    tester.widget<EditableText>(fields.at(1)).controller.selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pumpAndSettle();
    // 在第二块行首退格：两块合并成一块，焦点块被拆掉。
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(controller.document.blocks.length, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 2);
    final bool focused = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .any((EditableText field) => field.focusNode.hasFocus);
    expect(focused, isTrue, reason: '撤销恢复块后必须有输入框重新持焦，光标不能消失');
  });

  testWidgets('撤销一次行首前向删除后，光标回到恢复的文字之后', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '1111');
    await placeCaret(tester, controller, 0);

    expect(controller.deleteForward(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '111');

    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '1111');
    expect(controller.selection.caret.offset, 1);
    expect(
      fieldOf(tester).selection.extentOffset,
      1,
      reason: '撤销删除后光标要落到恢复的字符之后，不能停在字符前面',
    );
  });

  testWidgets('撤销一次行首删词后，光标回到恢复文字之后', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '1111');
    await placeCaret(tester, controller, 0);

    expect(controller.deleteWordForward(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, isEmpty);

    expect(controller.undo(), isTrue);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '1111');
    expect(controller.selection.caret.offset, 4);
    expect(fieldOf(tester).selection.extentOffset, 4);
  });

  testWidgets('行首按 Delete 删字后按 Ctrl+Z，光标落到恢复文字之后', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '1111');
    await placeCaret(tester, controller, 0);
    // 真实按键要落在输入框上：先让输入框持焦，否则 Delete 不会进入原生编辑。
    final EditableText field = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    field.focusNode.requestFocus();
    await tester.pump();
    field.controller.selection = const TextSelection.collapsed(offset: 0);
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pumpAndSettle();
    expect(controller.document.plainText, '111');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(controller.document.plainText, '1111');
    expect(controller.selection.caret.offset, 1);
    expect(
      fieldOf(tester).selection.extentOffset,
      1,
      reason: '真实快捷键链路也要把光标放到恢复文字之后',
    );
  });
}
