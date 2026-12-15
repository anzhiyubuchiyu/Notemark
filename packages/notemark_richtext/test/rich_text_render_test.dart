import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:notemark_richtext/src/widgets/formula_view.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 验证「输入即预览」：TextField 实际渲染出的 TextSpan 必须带样式。
void main() {
  Future<NotemarkRichTextController> pump(WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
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

  List<TextSpan> renderedSpans(WidgetTester tester) {
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    final InlineSpan span = editable.controller.buildTextSpan(
      context: tester.element(find.byType(EditableText).first),
      withComposing: false,
    );
    final List<TextSpan> result = <TextSpan>[];
    span.visitChildren((InlineSpan child) {
      if (child is TextSpan && (child.text?.isNotEmpty ?? false)) {
        result.add(child);
      }
      return true;
    });
    return result;
  }

  testWidgets('输入 **粗体** 后渲染粗体样式', (WidgetTester tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField).first, '**粗体**');
    await tester.pumpAndSettle();

    final List<TextSpan> spans = renderedSpans(tester);
    expect(
      spans.any(
        (TextSpan span) =>
            span.text == '粗体' && span.style?.fontWeight == FontWeight.w700,
      ),
      isTrue,
    );
  });

  testWidgets('输入 *斜体* 后渲染斜体样式', (WidgetTester tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField).first, '*斜体*');
    await tester.pumpAndSettle();

    final List<TextSpan> spans = renderedSpans(tester);
    expect(
      spans.any(
        (TextSpan span) =>
            span.text == '斜体' && span.style?.fontStyle == FontStyle.italic,
      ),
      isTrue,
    );
  });

  testWidgets('输入 ~~删除~~ 后渲染删除线', (WidgetTester tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField).first, '~~删除~~');
    await tester.pumpAndSettle();

    final List<TextSpan> spans = renderedSpans(tester);
    expect(
      spans.any(
        (TextSpan span) =>
            span.text == '删除' &&
            span.style?.decoration == TextDecoration.lineThrough,
      ),
      isTrue,
    );
  });

  testWidgets('右键菜单加粗后渲染粗体样式', (WidgetTester tester) async {
    await pump(tester);
    await tester.enterText(find.byType(TextField).first, '你好呀');
    await tester.pumpAndSettle();

    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    editable.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 3,
    );
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText).first) + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加粗'));
    await tester.pumpAndSettle();

    final List<TextSpan> spans = renderedSpans(tester);
    expect(
      spans.any(
        (TextSpan span) =>
            span.text == '你好呀' && span.style?.fontWeight == FontWeight.w700,
      ),
      isTrue,
    );
  });

  for (final Brightness brightness in Brightness.values) {
    testWidgets('仅传字号时继承${brightness.name}主题字体颜色且正文不继承表单边框', (
      WidgetTester tester,
    ) async {
      final ThemeData theme = ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.blue,
          brightness: brightness,
        ),
        fontFamily: 'ReaderFont',
        inputDecorationTheme: const InputDecorationTheme(
          filled: true,
          contentPadding: EdgeInsets.all(14),
          border: OutlineInputBorder(),
          enabledBorder: OutlineInputBorder(),
          focusedBorder: OutlineInputBorder(),
          disabledBorder: OutlineInputBorder(),
          errorBorder: OutlineInputBorder(),
          focusedErrorBorder: OutlineInputBorder(),
        ),
      );
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[
          const TextBlockNode(
            id: 'paragraph',
            inlines: <InlineNode>[
              InlineNode(text: '粗体', marks: <InlineMark>{InlineMark.bold}),
              InlineNode(text: '正文'),
            ],
          ),
          const TextBlockNode(id: 'empty'),
          const CodeBlockNode(id: 'code', code: 'const value = 1;'),
          const CodeBlockNode(
            id: 'formula',
            type: BlockType.formula,
            code: 'x^2',
          ),
          TableBlockNode(
            id: 'table',
            table: TableModel.empty(rowCount: 1, columnCount: 1),
          ),
        ]),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
              textStyle: const TextStyle(fontSize: 18),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder editables = find.byType(EditableText);
      expect(editables, findsNWidgets(4));
      final FormulaView formula = tester.widget<FormulaView>(
        find.byType(FormulaView),
      );
      expect(formula.source, 'x^2');
      expect(formula.display, isTrue);
      final Math math = tester.widget<Math>(find.byType(Math));
      expect(math.textStyle?.fontFamily, 'ReaderFont');
      expect(math.textStyle?.fontSize, 18);
      expect(math.textStyle?.color, theme.colorScheme.onSurface);
      for (int index = 0; index < 4; index++) {
        final Finder finder = editables.at(index);
        final EditableText editable = tester.widget<EditableText>(finder);
        final bool code = editable.controller.text == 'const value = 1;';
        final String family = code ? 'Consolas' : 'ReaderFont';
        expect(editable.style.fontFamily, family);
        expect(editable.style.color, theme.colorScheme.onSurface);
        if (code) expect(editable.style.fontSize, 14);
        final TextSpan rendered =
            tester.state<EditableTextState>(finder).renderEditable.text
                as TextSpan;
        expect(rendered.style?.fontFamily, family);
        expect(rendered.style?.color, editable.style.color);
        if (code) expect(rendered.style?.fontSize, 14);
        if (editable.controller.text == '粗体正文') {
          expect(rendered.style?.fontSize, 18);
          final TextSpan bold = rendered.children!.first as TextSpan;
          expect(bold.style?.fontWeight, FontWeight.w700);
          expect(bold.style?.fontFamily, family);
          expect(bold.style?.color, editable.style.color);
        }
      }

      final Iterable<InputDecorator> decorations = tester
          .widgetList<InputDecorator>(find.byType(InputDecorator));
      expect(decorations, hasLength(4));
      for (final InputDecorator input in decorations) {
        final InputDecoration decoration = input.decoration;
        expect(decoration.filled, isFalse);
        expect(decoration.contentPadding, EdgeInsets.zero);
        expect(decoration.border, InputBorder.none);
        expect(decoration.enabledBorder, InputBorder.none);
        expect(decoration.focusedBorder, InputBorder.none);
        expect(decoration.disabledBorder, InputBorder.none);
        expect(decoration.errorBorder, InputBorder.none);
        expect(decoration.focusedErrorBorder, InputBorder.none);
      }
    });
  }
}
