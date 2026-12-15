import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 内联 Markdown 快捷输入：转换生效与防误判。
void main() {
  Future<NotemarkRichTextController> pumpEditor(WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  ({String text, List<String> marks}) snapshot(
    NotemarkRichTextController controller,
  ) {
    final BlockNode block = controller.document.blocks.items.first;
    if (block is! TextBlockNode) {
      return (text: '', marks: <String>[]);
    }
    final StringBuffer text = StringBuffer();
    final List<String> marks = <String>[];
    for (final InlineNode node in block.inlines) {
      text.write(node.text);
      marks.addAll(node.marks.map((InlineMark mark) => mark.name));
      if (node.link != null) {
        marks.add('link');
      }
      if (node.formula) {
        marks.add('formula');
      }
    }
    return (text: text.toString(), marks: marks);
  }

  void expectNoConversion(NotemarkRichTextController controller, String label) {
    expect(snapshot(controller).marks, isEmpty, reason: label);
  }

  testWidgets('乘法表达式 2 * 3 不应转换为斜体', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '2 * 3 * 4');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '乘法表达式');
    expect(controller.document.plainText, '2 * 3 * 4');
  });

  testWidgets('单个星号 a*b 不应转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, 'a*b');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '单个星号');
  });

  testWidgets('空内容 **** 不应转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '****');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '空内容');
  });

  testWidgets('普通中文段落不转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '这是一段普通的中文文字');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '普通中文');
  });

  testWidgets('非法链接 [text] 不转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '[一些文字]');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '无地址链接');
  });

  testWidgets(r'转义 \*星号\* 不转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, r'\*不转换\*');
    await tester.pumpAndSettle();
    expectNoConversion(controller, '转义星号');
  });

  testWidgets('正常粗体仍然转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '**粗体**');
    await tester.pumpAndSettle();
    final ({String text, List<String> marks}) result = snapshot(controller);
    expect(result.text, '粗体');
    expect(result.marks, contains('bold'));
  });

  testWidgets('列表中逐字符输入粗体也转换', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder field = find.byType(TextField).first;
    await tester.enterText(field, '- ');
    await tester.pumpAndSettle();

    final StringBuffer typed = StringBuffer();
    for (final String char in '**粗体项**'.split('')) {
      typed.write(char);
      await tester.enterText(field, typed.toString());
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final BlockNode block = controller.document.blocks.items.first;
    expect(block, isA<TextBlockNode>());
    final TextBlockNode textBlock = block as TextBlockNode;
    expect(textBlock.type, BlockType.bulletedList);
    expect(textBlock.plainText, '粗体项');
    expect(
      textBlock.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.bold),
      ),
      isTrue,
    );
  });

  testWidgets('逐字符键入 **粗体** 转为粗体', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder field = find.byType(TextField).first;
    final StringBuffer typed = StringBuffer();
    for (final String char in '**粗体**'.split('')) {
      typed.write(char);
      await tester.enterText(field, typed.toString());
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final ({String text, List<String> marks}) result = snapshot(controller);
    expect(result.text, '粗体');
    expect(result.marks, contains('bold'));
  });

  testWidgets('逐字符键入 *斜体* 转为斜体', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder field = find.byType(TextField).first;
    final StringBuffer typed = StringBuffer();
    for (final String char in '*斜体*'.split('')) {
      typed.write(char);
      await tester.enterText(field, typed.toString());
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final ({String text, List<String> marks}) result = snapshot(controller);
    expect(result.text, '斜体');
    expect(result.marks, contains('italic'));
    expect(result.marks, isNot(contains('bold')));
  });

  testWidgets('一次性提交 **粗体** 转粗体', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '**粗体**');
    await tester.pumpAndSettle();
    expect(snapshot(controller).marks, contains('bold'));
  });

  testWidgets('一次性提交 `code` 转行内代码', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '`code`');
    await tester.pumpAndSettle();
    expect(snapshot(controller).marks, contains('code'));
  });

  testWidgets('一次性提交 ~~删除~~ 转删除线', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '~~删除~~');
    await tester.pumpAndSettle();
    expect(snapshot(controller).marks, contains('strikethrough'));
  });

  testWidgets('一次性提交 [文字](url) 转链接', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '[文字](https://a.com)');
    await tester.pumpAndSettle();
    final BlockNode block = controller.document.blocks.items.first;
    expect(block, isA<TextBlockNode>());
    final TextBlockNode textBlock = block as TextBlockNode;
    expect(textBlock.plainText, '文字');
    expect(
      textBlock.inlines.any((InlineNode node) => node.link == 'https://a.com'),
      isTrue,
    );
  });

  testWidgets('一次性提交 ==高亮== 转高亮', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    await tester.enterText(find.byType(TextField).first, '==高亮==');
    await tester.pumpAndSettle();
    expect(snapshot(controller).marks, contains('highlight'));
  });
}
