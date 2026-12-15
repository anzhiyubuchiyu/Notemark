import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 容器块（表格、代码块）在文档选区里的行为。
///
/// 两者都是自带背景与边框的容器：只要选区碰到就整块选中，鼠标停在块内任意
/// 位置结果相同，从下往上与从上往下一致。选中只换颜色，不改变布局尺寸，
/// 页面与块内内容不会跟着挪位。

TableModel _twoByTwo() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: '第一格内容文字')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: '第二格内容文字')]),
    ],
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: '第三格内容文字')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: '第四格内容文字')]),
    ],
  ],
  headerRows: 1,
);

const String _code = 'var a = 1;\nvar b = 2;\nvar c = 3;';

Future<NotemarkRichTextController> _pump(
  WidgetTester tester,
  List<BlockNode> blocks,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(blocks),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 700,
            height: 620,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _dragSelect(
  WidgetTester tester, {
  required Offset from,
  required Offset to,
}) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= 10; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

/// 包住 [field] 的容器是否铺了「整块选中」底色。
bool _containerFilled(WidgetTester tester, Finder field) {
  final Iterable<Element> containers = find
      .ancestor(of: field, matching: find.byType(AnimatedContainer))
      .evaluate();
  final BuildContext fieldContext = tester.element(field);
  final int expected = AppSelectionStyle.blockSurfaceFill(
    fieldContext,
  ).toARGB32();
  for (final Element element in containers) {
    final AnimatedContainer container = element.widget as AnimatedContainer;
    final Decoration? decoration = container.decoration;
    if (decoration is! BoxDecoration) continue;
    if (decoration.color?.toARGB32() == expected) return true;
  }
  return false;
}

/// 包住 [field] 的容器边框宽度。
double? _containerBorderWidth(WidgetTester tester, Finder field) {
  final Iterable<Element> containers = find
      .ancestor(of: field, matching: find.byType(AnimatedContainer))
      .evaluate();
  for (final Element element in containers) {
    final AnimatedContainer container = element.widget as AnimatedContainer;
    final Decoration? decoration = container.decoration;
    if (decoration is! BoxDecoration) continue;
    final BoxBorder? border = decoration.border;
    if (border is! Border) continue;
    return border.top.width;
  }
  return null;
}

void main() {
  testWidgets('拖选经过代码块时整块选中，与表格一致', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      const CodeBlockNode(id: 'code', code: _code),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);
    final Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    final Rect code = tester.getRect(fields.at(1));
    // 落点在代码块中间：整块都应被选中，不按落点拆开。
    await _dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: Offset(code.center.dx, code.center.dy),
    );

    final DocumentSelection selection = controller.selection;
    expect(selection.start.blockIndex, 0);
    expect(selection.end.blockIndex, 1, reason: '落点在代码块');
    expect(
      selection.end.offset,
      _code.length,
      reason: '端点吸附到代码块末尾，整块纳入选区（实际 ${selection.end.offset}）',
    );
    expect(
      controller.selectedText(),
      contains('var c = 3;'),
      reason: '整块代码都在选区里，落点在中段也不能只选到一半',
    );
    expect(
      _containerFilled(tester, fields.at(1)),
      isTrue,
      reason: '代码块容器铺满选中底色',
    );
  });

  testWidgets('向上拖选经过代码块同样整块选中', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      const CodeBlockNode(id: 'code', code: _code),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);
    final Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    final Rect code = tester.getRect(fields.at(1));
    // 从下方段落往代码块中间拖：端点吸附到块首，同样整块。
    await _dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: Offset(code.center.dx, code.center.dy),
    );
    final int downwardOffset = controller.selection.end.offset;

    final NotemarkRichTextController up = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      const CodeBlockNode(id: 'code', code: _code),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);
    final Finder fieldsUp = find.byType(TextField);
    final Rect paragraphUp = tester.getRect(fieldsUp.at(0));
    final Rect codeUp = tester.getRect(fieldsUp.at(1));
    await _dragSelect(
      tester,
      from: Offset(codeUp.center.dx, codeUp.center.dy),
      to: Offset(paragraphUp.left + 8, paragraphUp.top + 8),
    );
    expect(up.selection.anchor.blockIndex, 1, reason: '起点在代码块');
    expect(
      up.selection.anchor.offset,
      downwardOffset,
      reason: '同一落点两个方向应得到同一个整块端点',
    );
    expect(
      up.selectedText(),
      contains('var c = 3;'),
      reason: '反向拖选同样整块选中',
    );
  });

  testWidgets('表格进入文档选区不改变布局：内容与后续块零位移', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      TableBlockNode(id: 'tb', table: _twoByTwo()),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);
    final Finder fields = find.byType(TextField);
    List<Rect> measure() => <Rect>[
      for (int i = 0; i < fields.evaluate().length; i++)
        tester.getRect(fields.at(i)),
    ];

    final List<Rect> before = measure();
    final double? borderBefore = _containerBorderWidth(tester, fields.at(1));

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 2)),
    );
    await tester.pumpAndSettle();

    final List<Rect> after = measure();
    expect(
      _containerFilled(tester, fields.at(1)),
      isTrue,
      reason: '整张表在选区里时应铺满选中底色',
    );
    expect(
      _containerBorderWidth(tester, fields.at(1)),
      borderBefore,
      reason: '选中只换描边颜色，边框宽度不能变：宽度会算进容器内边距，一变就推挤内容',
    );
    for (int i = 0; i < before.length; i++) {
      expect(
        after[i],
        before[i],
        reason: '第 $i 个输入区在选中前后必须原地不动：$before -> $after',
      );
    }
  });

  testWidgets('代码块进入文档选区同样不改变布局', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      const CodeBlockNode(id: 'code', code: _code),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);
    final Finder fields = find.byType(TextField);
    List<Rect> measure() => <Rect>[
      for (int i = 0; i < fields.evaluate().length; i++)
        tester.getRect(fields.at(i)),
    ];

    final List<Rect> before = measure();
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 2)),
    );
    await tester.pumpAndSettle();
    final List<Rect> after = measure();
    expect(_containerFilled(tester, fields.at(1)), isTrue);
    for (int i = 0; i < before.length; i++) {
      expect(after[i], before[i], reason: '第 $i 个输入区不应因选中而位移');
    }
  });
}
