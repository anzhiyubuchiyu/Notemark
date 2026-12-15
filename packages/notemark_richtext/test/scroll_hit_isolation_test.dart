import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 滚动条与正文的命中隔离。
///
/// 滚动条、横向拇指是画在内容之上的装饰，不属于文字排版。按住它们拖动只能
/// 滚动：既不该拖出正文选区，也不该把输入光标塞进表格或代码块。这一组用例
/// 覆盖三种拖动源（编辑区纵向条、表格横向拇指、代码块横向拇指）。

const String _longCode =
    'const value = "abcdefghijklmnopqrstuvwxyz0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ";';

TableModel _wideTable() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      for (int c = 0; c < 6; c++)
        TableCell(inlines: <InlineNode>[InlineNode(text: 'abcdefghij$c')]),
    ],
    <TableCell>[
      for (int c = 0; c < 6; c++)
        TableCell(inlines: <InlineNode>[InlineNode(text: 'klmnopqrst$c')]),
    ],
  ],
  headerRows: 1,
);

Future<NotemarkRichTextController> _pump(
  WidgetTester tester,
  List<BlockNode> blocks, {
  double width = 320,
  double height = 700,
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(blocks),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    NotemarkDragScope(
      child: MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              height: height,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

/// 从 [from] 按住并沿 [delta] 拖 [steps] 步。
Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset delta, {
  int steps = 6,
}) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= steps; i++) {
    await gesture.moveBy(delta);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('拖动编辑区纵向滚动条不拖出正文选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      for (int i = 0; i < 40; i++)
        TextBlockNode(
          id: 'p$i',
          inlines: <InlineNode>[InlineNode(text: '第 $i 段正文文字内容，写长一点便于观察')],
        ),
    ], width: 400, height: 300);

    final Rect bar = tester.getRect(find.byType(NotemarkScrollbar).first);
    await _drag(
      tester,
      Offset(bar.right - 2, bar.top + 150),
      const Offset(0, 12),
      steps: 8,
    );

    expect(
      controller.selection.isCollapsed,
      isTrue,
      reason: '按住滚动条拖动只滚动，不应拖出选区（实际 ${controller.selection.start}'
          ' -> ${controller.selection.end}）',
    );
    expect(controller.selectedText(), isEmpty);
  });

  testWidgets('拖动表格横向拇指不把光标塞进表格', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      TableBlockNode(id: 'tb', table: _wideTable()),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);

    final Finder thumb = find.byWidgetPredicate(
      (Widget widget) =>
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith(
            'editor-table-thumb-',
          ),
    );
    expect(thumb, findsOneWidget);
    await _drag(tester, tester.getRect(thumb).center, const Offset(20, 0));

    expect(
      controller.selection.isCollapsed,
      isTrue,
      reason: '拖拇指只横向滚动表格，不应改写文档选区',
    );
    expect(
      controller.selection.start.blockIndex,
      0,
      reason: '光标仍停在原处，没有被带进表格块',
    );
  });

  testWidgets('拖动代码块横向拇指不选中代码', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
      ),
      CodeBlockNode(
        id: 'code',
        code: '$_longCode\n$_longCode\n$_longCode',
        attributes: const BlockAttributes(
          extra: <String, Object?>{'wrap': false},
        ),
      ),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
      ),
    ]);

    final Finder thumb = find.byKey(
      const ValueKey<String>('editor-code-thumb-code'),
    );
    expect(thumb, findsOneWidget);
    final double before = tester.getTopLeft(thumb).dx;
    await _drag(tester, tester.getRect(thumb).center, const Offset(20, 0));

    expect(
      controller.selection.isCollapsed,
      isTrue,
      reason: '拖代码块横向拇指只滚动，不应选中代码文字',
    );
    expect(controller.selectedText(), isEmpty);
    expect(tester.getTopLeft(thumb).dx, greaterThan(before));
  });

  testWidgets('代码块不溢出时没有横向拇指', (WidgetTester tester) async {
    await _pump(tester, <BlockNode>[
      const CodeBlockNode(id: 'code', code: 'var a = 1;'),
    ]);

    expect(
      find.byKey(const ValueKey<String>('editor-code-thumb-code')),
      findsNothing,
      reason: '内容放得下时不该出现拇指与那条留白带',
    );
  });
}
