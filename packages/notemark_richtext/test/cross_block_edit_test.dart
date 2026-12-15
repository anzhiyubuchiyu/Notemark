import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 跨块选区上的编辑必须与普通选区一致：
/// 退格删除整段，而不是只删掉末端输入框里的那一行。
void main() {
  NotemarkRichTextController twoBlocks() => NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'a',
        inlines: const <InlineNode>[InlineNode(text: '第一行')],
      ),
      TextBlockNode(
        id: 'b',
        inlines: const <InlineNode>[InlineNode(text: '第二行')],
      ),
    ]),
  );

  Future<void> pumpEditor(
    WidgetTester tester,
    NotemarkRichTextController controller,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> focusBlock(
    WidgetTester tester,
    int index,
    String text,
  ) async {
    // 按键只发给真正持有焦点的输入框；先像用户一样点进这一行。
    final Rect rect = tester.getRect(find.text(text));
    await tester.tapAt(rect.center);
    await tester.pump();
  }

  testWidgets('跨块选区按退格删除整段', (WidgetTester tester) async {
    final controller = twoBlocks();
    addTearDown(controller.dispose);
    await pumpEditor(tester, controller);
    await focusBlock(tester, 0, '第一行');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(1, 0)),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();

    expect(controller.document.blocks.length, 1, reason: '选中两行的整段内容都要删除');
    expect(controller.document.plainText, '第二行', reason: '起点之前的内容保留，终点之后的块并入');
    expect(controller.selection.caret.blockIndex, 0);
    expect(controller.selection.caret.offset, 0);
  });

  testWidgets('跨块选区按 Delete 同样删除整段', (WidgetTester tester) async {
    final controller = twoBlocks();
    addTearDown(controller.dispose);
    await pumpEditor(tester, controller);
    await focusBlock(tester, 1, '第二行');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(1, 0)),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();

    expect(controller.document.blocks.length, 1);
    expect(controller.document.plainText, '第二行');
  });

  testWidgets('跨块选区上键入替换整段选区', (WidgetTester tester) async {
    final controller = twoBlocks();
    addTearDown(controller.dispose);
    await pumpEditor(tester, controller);
    await focusBlock(tester, 1, '第二行');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(1, 0)),
    );
    await tester.pump();

    await tester.enterText(find.byType(TextField).at(1), '第二行改');
    await tester.pump();

    expect(controller.document.blocks.length, 1, reason: '选区被替换后只应留下起始块');
    expect(controller.document.plainText, '改第二行');
  });
}
