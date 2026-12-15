import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:notemark_richtext/src/widgets/code_highlighting.dart';
import 'package:notemark_richtext/src/widgets/formula_view.dart';

void main() {
  test('选区颜色与背景独立设置、清除和撤销', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[InlineNode(text: 'abcdef')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(0, 4)),
    );
    controller.executeCommand(const SetTextColorCommand(color: 0xff2367ab));
    controller.executeCommand(
      const SetTextColorCommand(color: 0xfff0d0a0, background: true),
    );
    TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(block.inlines.map((InlineNode n) => n.text), <String>[
      'a',
      'bcd',
      'ef',
    ]);
    expect(block.inlines[1].textColor, 0xff2367ab);
    expect(block.inlines[1].backgroundColor, 0xfff0d0a0);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(0, 3)),
    );
    controller.clearTextColor();
    block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.firstWhere((InlineNode n) => n.text == 'c').textColor,
      isNull,
    );
    expect(
      block.inlines.firstWhere((InlineNode n) => n.text == 'c').backgroundColor,
      0xfff0d0a0,
    );
    expect(
      block.inlines.firstWhere((InlineNode n) => n.text == 'b').textColor,
      0xff2367ab,
    );
    expect(
      block.inlines.firstWhere((InlineNode n) => n.text == 'd').textColor,
      0xff2367ab,
    );
    controller.undo();
    block = controller.document.blockAt(0) as TextBlockNode;
    expect(block.inlines[1].text, 'bcd');
    expect(block.inlines[1].textColor, 0xff2367ab);
  });

  test('输入和替换保留所在内联片段的自定义颜色', () {
    const List<InlineNode> nodes = <InlineNode>[
      InlineNode(
        text: 'abc',
        textColor: 0xff123456,
        backgroundColor: 0xffabcdef,
        marks: <InlineMark>{InlineMark.textColor, InlineMark.backgroundColor},
      ),
    ];
    final List<InlineNode> inserted = InlineNodes.insert(nodes, 1, 'X');
    expect(inserted.single.text, 'aXbc');
    expect(inserted.single.textColor, 0xff123456);
    final List<InlineNode> replaced = InlineNodes.replaceRange(
      nodes,
      1,
      2,
      'YY',
    );
    expect(replaced.single.text, 'aYYc');
    expect(replaced.single.backgroundColor, 0xffabcdef);
  });

  test('JSON、Markdown、HTML 往返保留内联颜色、背景、链接与上下标', () {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'p',
        inlines: const <InlineNode>[
          InlineNode(
            text: '彩色链接',
            textColor: 0xff123456,
            backgroundColor: 0x80102030,
            marks: <InlineMark>{
              InlineMark.bold,
              InlineMark.textColor,
              InlineMark.backgroundColor,
            },
            link: 'https://example.com',
          ),
          InlineNode(text: '下标', marks: <InlineMark>{InlineMark.subscript}),
          InlineNode(text: '上标', marks: <InlineMark>{InlineMark.superscript}),
        ],
      ),
    ]);
    final List<RichTextDocument> results = <RichTextDocument>[
      const RichTextJsonCodec().decode(
        const RichTextJsonCodec().encode(source),
      ),
      const MarkdownCodec().decode(const MarkdownCodec().encode(source)),
      const HtmlCodec().decode(const HtmlCodec().encode(source)),
    ];
    for (final RichTextDocument result in results) {
      final TextBlockNode block = result.blockAt(0) as TextBlockNode;
      final InlineNode color = block.inlines.firstWhere(
        (InlineNode n) => n.text == '彩色链接',
      );
      expect(color.textColor, 0xff123456);
      expect(color.backgroundColor, 0x80102030);
      expect(color.link, 'https://example.com');
      expect(color.marks, contains(InlineMark.bold));
      expect(
        block.inlines.firstWhere((InlineNode n) => n.text == '下标').marks,
        contains(InlineMark.subscript),
      );
      expect(
        block.inlines.firstWhere((InlineNode n) => n.text == '上标').marks,
        contains(InlineMark.superscript),
      );
    }
  });

  test('HTML 往返保留行内公式、块级公式与代码语言', () {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'p',
        inlines: const <InlineNode>[
          InlineNode(text: r'\frac{a}{b}', formula: true),
        ],
      ),
      const CodeBlockNode(
        id: 'math',
        type: BlockType.formula,
        code: r'\sum_{i=1}^{n} i',
      ),
      const CodeBlockNode(
        id: 'code',
        code: 'final value = 42;',
        language: 'dart',
      ),
    ]);
    final RichTextDocument result = const HtmlCodec().decode(
      const HtmlCodec().encode(source),
    );
    expect((result.blockAt(0) as TextBlockNode).inlines.single.formula, isTrue);
    expect(result.blockAt(0).plainText, r'\frac{a}{b}');
    final CodeBlockNode formula = result.blocks.items
        .whereType<CodeBlockNode>()
        .firstWhere((CodeBlockNode b) => b.type == BlockType.formula);
    expect(formula.code, r'\sum_{i=1}^{n} i');
    expect(
      result.blocks.items
          .whereType<CodeBlockNode>()
          .firstWhere((CodeBlockNode b) => b.language == 'dart')
          .code,
      'final value = 42;',
    );
  });

  test('数学中的命令、转义括号、换行和美元符号逐字往返', () {
    const String tex = r'\frac{\{x\}}{y}\\z+\$5';
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'math',
        inlines: const <InlineNode>[InlineNode(text: tex, formula: true)],
      ),
    ]);
    for (final RichTextDocument result in <RichTextDocument>[
      const MarkdownCodec().decode(const MarkdownCodec().encode(source)),
      const HtmlCodec().decode(const HtmlCodec().encode(source)),
    ]) {
      expect(
        (result.blockAt(0) as TextBlockNode).inlines.single.formula,
        isTrue,
      );
      expect(result.blockAt(0).plainText, tex);
    }
    final InlineNode styled = const MarkdownCodec()
        .parseInline(r'**a \* b**')
        .single;
    expect(styled.text, 'a * b');
    expect(styled.marks, contains(InlineMark.bold));
    expect(
      const MarkdownCodec().parseInline(r'路径\folder').single.text,
      r'路径\folder',
    );
  });

  test('全部替换按逆序定位并在一次撤销中恢复', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[InlineNode(text: 'cat cat')],
        ),
        const CodeBlockNode(id: 'c', code: 'cat'),
      ]),
    );
    final NotemarkFindReplaceController find = NotemarkFindReplaceController(
      controller,
    );
    addTearDown(() {
      find.dispose();
      controller.dispose();
    });
    find.search('cat');
    expect(find.replaceAll('kitten'), 3);
    expect(controller.document.blockAt(0).plainText, 'kitten kitten');
    expect((controller.document.blockAt(1) as CodeBlockNode).code, 'kitten');
    expect(controller.undoLabel, 'replaceAll');
    controller.undo();
    expect(controller.document.blockAt(0).plainText, 'cat cat');
    expect((controller.document.blockAt(1) as CodeBlockNode).code, 'cat');
    expect(controller.canUndo, isFalse);
  });

  test('Frontmatter 修改可以撤销', () {
    final NotemarkRichTextController controller = NotemarkRichTextController();
    addTearDown(controller.dispose);
    controller.executeCommand(
      const SetFrontmatterCommand('title: 测试\ntags: [a, b]'),
    );
    expect(controller.document.frontmatter, contains('title: 测试'));
    controller.undo();
    expect(controller.document.frontmatter, isNull);
  });

  test('代码高亮保留原文并生成语法色', () {
    const TextStyle style = TextStyle(fontSize: 14, color: Colors.black);
    const String source = 'final value = 42;';
    final TextSpan span = highlightCode(source, 'dart', style, dark: false);
    expect(span.toPlainText(), source);
    expect(
      span.children!.whereType<TextSpan>().any(
        (TextSpan token) =>
            token.style?.color != null && token.style?.color != style.color,
      ),
      isTrue,
    );
    expect(
      highlightCode(
        source,
        'unknown-language',
        style,
        dark: false,
      ).toPlainText(),
      source,
    );
  });

  test('Mermaid 含环流程图在四个方向分层，源边保持不变', () {
    for (final String direction in <String>['TD', 'BT', 'LR', 'RL']) {
      final MermaidRenderResult result = const NativeMermaidRenderService()
          .renderSync(
            'flowchart $direction\nA[起点] --> B[中间]\nB --> C[末尾]\nC --> A',
            style: MermaidStyleConfig.fromTheme(ThemeData.light()),
          );
      final FlowchartDiagram diagram = result.diagram as FlowchartDiagram;
      expect(
        diagram.edges.any(
          (FlowchartEdge edge) => edge.from == 'C' && edge.to == 'A',
        ),
        isTrue,
      );
      final Map<String, Offset> labels = <String, Offset>{
        for (final SceneText text
            in result.scene.elements.whereType<SceneText>())
          text.text: text.offset,
      };
      final double delta = direction == 'LR' || direction == 'RL'
          ? labels['末尾']!.dx - labels['起点']!.dx
          : labels['末尾']!.dy - labels['起点']!.dy;
      expect(
        delta,
        direction == 'BT' || direction == 'RL' ? lessThan(0) : greaterThan(0),
      );
      expect(result.scene.size.isFinite, isTrue);
    }
  });

  test('Mermaid 截止时间耗尽后中止计算', () {
    expect(
      () => const NativeMermaidRenderService().renderSync(
        'pie\n "A" : 1',
        style: MermaidStyleConfig.fromTheme(ThemeData.light()),
        timeout: Duration.zero,
      ),
      throwsA(
        isA<MermaidRenderFailure>().having(
          (MermaidRenderFailure error) => error.code,
          'code',
          'timeout',
        ),
      ),
    );
  });

  testWidgets('空白编辑器没有添加新行入口，正文距左边界32px', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    expect(find.text('添加新行'), findsNothing);
    final Finder input = find.byType(EditableText).first;
    expect(tester.getTopLeft(input).dx, 32);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(10, 400));
    addTearDown(mouse.removePointer);
    final Offset below = Offset(40, tester.getBottomLeft(input).dy + 25);
    await mouse.moveTo(below);
    await tester.pump();
    expect(find.text('添加新行'), findsNothing);
  });

  testWidgets('Ctrl+H 直接打开替换输入，查找命中保持选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[InlineNode(text: 'hello world hello')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
      ),
    );
    await tester.tap(find.byType(EditableText).first);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(find.widgetWithText(TextField, '替换为'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, '查找'), 'hello');
    await tester.pump();
    await tester.tap(find.byTooltip('下一处'));
    await tester.pumpAndSettle();
    expect(controller.selection.start.offset, 12);
    expect(controller.selection.end.offset, 17);
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).last)
          .controller
          .selection,
      const TextSelection(baseOffset: 12, extentOffset: 17),
    );
  });

  testWidgets('公式组件生成数学排版并容忍不完整源码', (WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: FormulaView(source: r'\frac{a}{b}', display: true),
        ),
      ),
    );
    expect(find.byType(FormulaView), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: FormulaView(source: r'\frac{', display: true)),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
