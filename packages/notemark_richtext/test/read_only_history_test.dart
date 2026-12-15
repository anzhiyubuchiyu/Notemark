import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  test('重新装载空文档会补可编辑段落、收紧选区并结束组字', () {
    final controller = NotemarkRichTextController()..composing = true;
    addTearDown(controller.dispose);
    controller.loadDocument(
      RichTextDocument.of([]),
      selection: const DocumentSelection(
        DocumentPosition(-1, -1),
        DocumentPosition(9, 9),
      ),
    );
    expect(controller.document.blocks.length, 1);
    expect(controller.selection, DocumentSelection.atStart);
    expect(controller.isComposing, isFalse);
    expect(controller.insertText('可以输入'), isTrue);
  });

  test('只读撤销不改变文档、选区和历史游标', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    controller.insertText('保留输入');
    final RichTextDocument document = controller.document;
    final DocumentSelection selection = controller.selection;
    int notifications = 0;
    controller.addListener(() => notifications++);
    controller.readOnly = true;
    expect(controller.undo(), isFalse);
    expect(controller.document, same(document));
    expect(controller.selection, selection);
    expect(controller.canUndo, isTrue);
    expect(controller.canRedo, isFalse);
    expect(notifications, 0);
    controller.readOnly = false;
    expect(controller.undo(), isTrue);
    expect(controller.document.plainText, isEmpty);
  });

  test('只读重做不消耗历史，恢复可编辑后仍能重做', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    controller.insertText('恢复正文');
    controller.undo();
    final RichTextDocument document = controller.document;
    controller.readOnly = true;
    expect(controller.redo(), isFalse);
    expect(controller.document, same(document));
    expect(controller.canRedo, isTrue);
    controller.readOnly = false;
    expect(controller.redo(), isTrue);
    expect(controller.document.plainText, '恢复正文');
  });

  test('公开命令入口遵循统一历史与只读边界', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    final RichTextDocument original = controller.document;
    expect(controller.executeCommand(const InsertTextCommand('命令输入')), isTrue);
    expect(controller.document.plainText, '命令输入');
    expect(controller.undo(), isTrue);
    expect(controller.document, same(original));
    controller.readOnly = true;
    expect(controller.executeCommand(const InsertTextCommand('只读阻止')), isFalse);
    expect(controller.document, same(original));
  });
}
