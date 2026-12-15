import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  test('行首回车在原文之上插入空行，原文不被搬走', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '我')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    // 模拟在行首（offset 0）按回车：文本由「我」变为「\n我」，光标移到 1。
    controller.applyTextEdit('b1', '\n我', caretOffset: 1);

    final List<BlockNode> blocks = controller.document.blocks.items;
    expect(blocks, hasLength(2), reason: '应插入一个空行块');
    expect(blocks[0].plainText, '', reason: '新空行在上');
    expect(blocks[1].plainText, '我', reason: '原文完整保留在下');
    expect(controller.selection.caret.blockIndex, 0, reason: '光标停在新插入的空行');
  });

  test('行中回车按位置分割，不产生空行', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '你好')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    controller.applyTextEdit('b1', '你\n好', caretOffset: 1);

    final List<BlockNode> blocks = controller.document.blocks.items;
    expect(blocks, hasLength(2));
    expect(blocks[0].plainText, '你');
    expect(blocks[1].plainText, '好');
    expect(controller.selection.caret.blockIndex, 1);
  });
}
