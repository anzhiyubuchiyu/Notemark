import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 换行与回车的输入管线：换行按块类型落到正确的块边界，
/// 光标与焦点停在用户正在写的那一行，既有内容不被搬走。
void main() {
  String show(NotemarkRichTextController controller) => controller
      .document
      .blocks
      .items
      .map(
        (BlockNode block) =>
            '${block.type.name}:{${block.plainText.replaceAll("\n", "⏎")}}',
      )
      .join(' | ');

  NotemarkRichTextController make(List<BlockNode> blocks) {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(blocks),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  TextBlockNode text(
    String id,
    String value, [
    BlockType type = BlockType.paragraph,
  ]) => TextBlockNode(
    id: id,
    type: type,
    inlines: <InlineNode>[InlineNode(text: value)],
  );

  /// 模拟 TextField 的 onChanged：newText 是编辑后的完整文本。
  void type(
    NotemarkRichTextController controller,
    String blockId,
    String newText,
    int caret,
  ) {
    final int index = controller.document.indexOfBlockId(blockId);
    controller.setSelectionSilently(
      DocumentSelection.collapsed(DocumentPosition(index, caret)),
    );
    controller.applyTextEdit(blockId, newText, caretOffset: caret);
  }

  group('段落内换行', () {
    test('末尾回车在下方起新行，原有内容不动', () {
      final controller = make(<BlockNode>[
        text('b0', '第一段'),
        text('b1', '第二段'),
      ]);
      type(controller, 'b0', '第一段\n', 4);

      expect(
        show(controller),
        'paragraph:{第一段} | paragraph:{} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 1);
      expect(controller.selection.caret.offset, 0);
    });

    test('中间回车在光标处断行，光标前留在原块', () {
      final controller = make(<BlockNode>[
        text('b0', '第一段'),
        text('b1', '第二段'),
      ]);
      type(controller, 'b0', '第\n一段', 2);

      expect(
        show(controller),
        'paragraph:{第} | paragraph:{一段} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 1);
      expect(controller.selection.caret.offset, 0);
    });

    test('行首回车在上方起新行，正文与续写互不干扰', () {
      final controller = make(<BlockNode>[
        text('b0', '第一段'),
        text('b1', '第二段'),
      ]);
      type(controller, 'b0', '\n第一段', 1);

      expect(
        show(controller),
        'paragraph:{} | paragraph:{第一段} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 0);
      expect(controller.selection.caret.offset, 0);

      // 在新空行继续输入，原文保持完整。
      type(controller, controller.document.blockAt(0).id, 'X', 1);
      expect(
        show(controller),
        'paragraph:{X} | paragraph:{第一段} | paragraph:{第二段}',
      );
    });

    test('行首换行不改变原块的块类型', () {
      final controller = make(<BlockNode>[
        text('q0', '引用内容', BlockType.quote),
        text('b1', '正文'),
      ]);
      type(controller, 'q0', '\n引用内容', 1);

      expect(show(controller), 'paragraph:{} | quote:{引用内容} | paragraph:{正文}');
    });

    test('一次提交多个换行按行拆分，不丢中间内容', () {
      final controller = make(<BlockNode>[text('b0', '原文')]);
      type(controller, 'b0', 'A\nB\n原文', 4);

      expect(
        show(controller),
        'paragraph:{A} | paragraph:{B} | paragraph:{原文}',
      );
    });

    test('块内已有换行时在行首回车，只加一行不重排全文', () {
      final controller = make(<BlockNode>[text('b0', '第一行\n第二行')]);
      type(controller, 'b0', '\n第一行\n第二行', 1);

      expect(show(controller), 'paragraph:{} | paragraph:{第一行⏎第二行}');
    });

    test('空段落上回车新增空行并跟随新行', () {
      final controller = make(<BlockNode>[
        text('b0', '第一段'),
        TextBlockNode(id: 'b1'),
        text('b2', '第二段'),
      ]);
      type(controller, 'b1', '\n', 1);

      expect(
        show(controller),
        'paragraph:{第一段} | paragraph:{} | paragraph:{} | paragraph:{第二段}',
      );
      expect(
        controller.selection.caret.blockIndex,
        2,
        reason: '光标应落到新起来的空行，而不是停回换行前的那一行',
      );
      expect(controller.selection.caret.offset, 0);
    });

    test('只有空行的文档上回车把光标移到新行', () {
      final controller = make(<BlockNode>[TextBlockNode(id: 'b0')]);
      type(controller, 'b0', '\n', 1);

      expect(show(controller), 'paragraph:{} | paragraph:{}');
      expect(controller.selection.caret.blockIndex, 1);
    });

    test('空行上连续两次回车逐行下移光标', () {
      final controller = make(<BlockNode>[
        TextBlockNode(id: 'b0'),
        text('b1', '第二段'),
      ]);
      type(controller, 'b0', '\n\n', 2);

      expect(
        show(controller),
        'paragraph:{} | paragraph:{} | paragraph:{} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 2);
    });

    test('多行换行只占一次撤销', () {
      final controller = make(<BlockNode>[text('b0', '原文')]);
      type(controller, 'b0', '原文\nA\nB', 5);
      expect(controller.document.blocks.length, 3);

      expect(controller.undo(), isTrue);
      expect(show(controller), 'paragraph:{原文}');
      expect(controller.canUndo, isFalse);
    });
  });

  group('块类型语义', () {
    test('空列表项回车退出列表', () {
      final controller = make(<BlockNode>[
        text('l0', '项目', BlockType.bulletedList),
        TextBlockNode(id: 'l1', type: BlockType.bulletedList),
      ]);
      controller.setCaret(1, 0);
      controller.enter();

      expect(show(controller), 'bulletedList:{项目} | paragraph:{}');
      expect(controller.selection.caret.blockIndex, 1);
    });

    test('标题中间回车后半段回到正文', () {
      final controller = make(<BlockNode>[
        text('h0', '标题文字', BlockType.heading1),
        text('b1', '正文'),
      ]);
      controller.setCaret(0, 2);
      controller.enter();

      expect(
        show(controller),
        'heading1:{标题} | paragraph:{文字} | paragraph:{正文}',
      );
    });

    test('列表项末尾回车延续列表类型', () {
      final controller = make(<BlockNode>[
        text('l0', '项目', BlockType.bulletedList),
        text('b1', '正文'),
      ]);
      controller.setCaret(0, 2);
      controller.enter();

      expect(controller.document.blockAt(1).type, BlockType.bulletedList);
    });

    test('待办换行产生未勾选的新项', () {
      final controller = make(<BlockNode>[
        const TextBlockNode(
          id: 't0',
          type: BlockType.todoList,
          attributes: BlockAttributes(checked: true),
          inlines: <InlineNode>[InlineNode(text: '已办')],
        ),
      ]);
      controller.setCaret(0, 2);
      controller.enter();

      expect(controller.document.blockAt(1).type, BlockType.todoList);
      expect(controller.document.blockAt(1).attributes.checked, isFalse);
    });

    test('代码块内回车留在原块', () {
      final controller = make(<BlockNode>[
        const CodeBlockNode(id: 'c0', code: 'line1'),
        text('b1', '正文'),
      ]);
      type(controller, 'c0', 'line1\n', 6);

      expect(show(controller), 'codeBlock:{line1⏎} | paragraph:{正文}');
      expect(controller.selection.caret.blockIndex, 0);
    });
  });

  group('纯文本粘贴', () {
    test('多行文本在光标处拆段', () {
      final controller = make(<BlockNode>[text('b0', '前后')]);
      controller.setSelection(
        DocumentSelection.collapsed(const DocumentPosition(0, 1)),
      );
      expect(controller.pastePlainText('A\nB'), isTrue);

      expect(show(controller), 'paragraph:{前A} | paragraph:{B后}');
      expect(controller.selection.caret.blockIndex, 1);
      expect(controller.selection.caret.offset, 1);
    });

    test('带选区时先删选区再拆段', () {
      final controller = make(<BlockNode>[text('b0', 'ABCD')]);
      controller.setSelection(
        DocumentSelection(
          const DocumentPosition(0, 1),
          const DocumentPosition(0, 3),
        ),
      );
      expect(controller.pastePlainText('X\nY'), isTrue);

      expect(show(controller), 'paragraph:{AX} | paragraph:{YD}');
    });

    test('CRLF 归一为单换行', () {
      final controller = make(<BlockNode>[TextBlockNode(id: 'b0')]);
      expect(controller.pastePlainText('A\r\nB\r\nC'), isTrue);

      expect(show(controller), 'paragraph:{A} | paragraph:{B} | paragraph:{C}');
    });

    test('代码块内粘贴保留在同一块', () {
      final controller = make(<BlockNode>[
        const CodeBlockNode(id: 'c0', code: 'a'),
        text('b1', '正文'),
      ]);
      controller.setSelection(
        DocumentSelection.collapsed(const DocumentPosition(0, 1)),
      );
      expect(controller.pastePlainText('b\nc'), isTrue);

      expect(show(controller), 'codeBlock:{ab⏎c} | paragraph:{正文}');
    });

    test('空文本不产生变更', () {
      final controller = make(<BlockNode>[text('b0', '原文')]);
      expect(controller.pastePlainText(''), isFalse);
      expect(show(controller), 'paragraph:{原文}');
    });

    test('粘贴后一次撤销整体回退', () {
      final controller = make(<BlockNode>[text('b0', '原文')]);
      controller.setSelection(
        DocumentSelection.collapsed(const DocumentPosition(0, 2)),
      );
      controller.pastePlainText('A\nB\nC');

      expect(controller.undo(), isTrue);
      expect(show(controller), 'paragraph:{原文}');
    });
  });

  group('块 ID', () {
    test('插入表格后块 ID 唯一', () {
      final controller = make(<BlockNode>[text('b0', '正文')]);
      controller.insertTable(rows: 2, columns: 2);

      final List<String> ids = <String>[
        for (final BlockNode block in controller.document.blocks.items)
          block.id,
      ];
      expect(ids.toSet().length, ids.length);
      expect(controller.document.indexOfBlockId('b0'), 0);
    });
  });

  group('Markdown 往返', () {
    test('提示框保存后重新打开不多出空行', () {
      const MarkdownCodec codec = MarkdownCodec();
      final RichTextDocument first = codec.decode('> [!warning]\n> 注意内容');
      expect(first.blockAt(0).plainText, '注意内容');

      final RichTextDocument second = codec.decode(codec.encode(first));
      expect(second.blockAt(0).plainText, '注意内容');
      expect(
        codec.encode(second),
        codec.encode(first),
        reason: '重复保存不应改变 Markdown 源',
      );
    });
  });

  group('空文档', () {
    test('空块列表的文档被补成可编辑的单块', () {
      final controller = make(<BlockNode>[]);

      expect(controller.document.blocks.length, 1);
      expect(controller.insertText('正文'), isTrue);
      expect(controller.document.plainText, '正文');
    });
  });

  group('真实输入通道', () {
    Future<NotemarkRichTextController> pumpEditor(
      WidgetTester tester,
      List<BlockNode> blocks,
    ) async {
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(blocks),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                autofocus: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return controller;
    }

    TextField focusedField(WidgetTester tester) => tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((TextField field) => field.focusNode?.hasFocus ?? false);

    testWidgets('行首回车后焦点与新行绑定，续写不会跑进下一块', (WidgetTester tester) async {
      final controller = await pumpEditor(tester, <BlockNode>[
        text('b0', '第一段'),
        text('b1', '第二段'),
      ]);
      final List<TextField> fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      fields[0].focusNode!.requestFocus();
      await tester.pumpAndSettle();
      fields[0].controller!.selection = const TextSelection.collapsed(
        offset: 0,
      );
      await tester.pumpAndSettle();

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '\n第一段',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        show(controller),
        'paragraph:{} | paragraph:{第一段} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 0);
      expect(focusedField(tester).controller!.text, '');

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'X',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        show(controller),
        'paragraph:{X} | paragraph:{第一段} | paragraph:{第二段}',
      );
    });

    testWidgets('段尾回车后光标落在新行', (WidgetTester tester) async {
      final controller = await pumpEditor(tester, <BlockNode>[
        text('b0', '第一段'),
        text('b1', '第二段'),
      ]);
      final List<TextField> fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      fields[0].focusNode!.requestFocus();
      await tester.pumpAndSettle();
      fields[0].controller!.selection = const TextSelection.collapsed(
        offset: 3,
      );
      await tester.pumpAndSettle();

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '第一段\n',
          selection: TextSelection.collapsed(offset: 4),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        show(controller),
        'paragraph:{第一段} | paragraph:{} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 1);
    });

    testWidgets('空行上回车后焦点跟随到新空行', (WidgetTester tester) async {
      final controller = await pumpEditor(tester, <BlockNode>[
        text('b0', '第一段'),
        TextBlockNode(id: 'b1'),
        text('b2', '第二段'),
      ]);
      final List<TextField> fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      fields[1].focusNode!.requestFocus();
      await tester.pumpAndSettle();
      fields[1].controller!.selection = const TextSelection.collapsed(
        offset: 0,
      );
      await tester.pumpAndSettle();

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: '\n',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        show(controller),
        'paragraph:{第一段} | paragraph:{} | paragraph:{} | paragraph:{第二段}',
      );
      expect(controller.selection.caret.blockIndex, 2, reason: '光标应落到新起来的空行');
      expect(
        focusedField(tester).controller!.text,
        '',
        reason: '焦点也要跟到新空行，否则下一次输入会写回上一行',
      );

      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'X',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        show(controller),
        'paragraph:{第一段} | paragraph:{} | paragraph:{X} | paragraph:{第二段}',
      );
    });

    testWidgets('粘贴外部普通多行文本会落到文档', (WidgetTester tester) async {
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[text('b0', '原文')]),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                autofocus: true,
                onReadRichClipboard: () async =>
                    const RichClipboardData(text: '第一行\n第二行'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final List<TextField> fields = tester
          .widgetList<TextField>(find.byType(TextField))
          .toList();
      fields[0].focusNode!.requestFocus();
      await tester.pumpAndSettle();
      fields[0].controller!.selection = const TextSelection.collapsed(
        offset: 2,
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(show(controller), 'paragraph:{原文第一行} | paragraph:{第二行}');
    });
  });
}
