import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 页面里除正文之外的一块可点区域，用来模拟「点击编辑区之外」。
Widget _outsideArea() => Container(
  height: 80,
  alignment: Alignment.center,
  child: const Text('页面其他区域'),
);

TableModel _twoByTwo() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'A1')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'B1')]),
    ],
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'A2')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'B2')]),
    ],
  ],
  headerRows: 1,
);

NotemarkRichTextController _controller() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'p0',
        inlines: const <InlineNode>[InlineNode(text: '上方正文')],
      ),
      TableBlockNode(id: 'tb', table: _twoByTwo()),
      TextBlockNode(
        id: 'p2',
        inlines: const <InlineNode>[InlineNode(text: '下方正文')],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

Widget _page(
  NotemarkRichTextController controller, {
  required bool readOnly,
}) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: Column(
      children: <Widget>[
        Expanded(
          child: SizedBox(
            width: 700,
            height: 500,
            child: NotemarkRichTextEditor(
              controller: controller,
              readOnly: readOnly,
              showToolbar: false,
            ),
          ),
        ),
        _outsideArea(),
      ],
    ),
  ),
);

Finder _cell(int row, int column) =>
    find.byKey(ValueKey<String>('table-cell-tb-$row-$column'));

/// 单元格底色是否为表格行列选区色。
bool _highlighted(WidgetTester tester, int row, int column) {
  final Container cell = tester.widget<Container>(_cell(row, column));
  final Color? color = (cell.decoration! as BoxDecoration).color;
  if (color == null) return false;
  return color.toARGB32() ==
      AppSelectionStyle.cellBackground(tester.element(_cell(row, column)))
          .toARGB32();
}

List<bool> _allHighlighted(WidgetTester tester) => <bool>[
  _highlighted(tester, 0, 0),
  _highlighted(tester, 0, 1),
  _highlighted(tester, 1, 0),
  _highlighted(tester, 1, 1),
];

/// 从左上格拖到右下格，选中 2×2 整个范围；抬手由调用方负责。
Future<TestGesture> _dragCellRange(WidgetTester tester) async {
  final Rect first = tester.getRect(_cell(0, 0));
  final Rect last = tester.getRect(_cell(1, 1));
  final TestGesture gesture = await tester.startGesture(
    first.center,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= 8; i++) {
    await gesture.moveTo(Offset.lerp(first.center, last.center, i / 8)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pump();
  return gesture;
}

Future<void> _selectRange(WidgetTester tester) async {
  final TestGesture gesture = await _dragCellRange(tester);
  await gesture.up();
  await tester.pumpAndSettle();
  expect(
    _allHighlighted(tester),
    <bool>[true, true, true, true],
    reason: '拖选之后四格都应进入行列选区',
  );
}

void main() {
  for (final bool readOnly in <bool>[false, true]) {
    final String mode = readOnly ? '只读' : '编辑';

    testWidgets('$mode：点击正文别处后表格行列选区消失', (WidgetTester tester) async {
      final NotemarkRichTextController controller = _controller();
      await tester.pumpWidget(_page(controller, readOnly: readOnly));
      await tester.pumpAndSettle();
      await _selectRange(tester);

      await tester.tapAt(tester.getRect(find.text('下方正文')).center);
      await tester.pumpAndSettle();

      expect(
        _allHighlighted(tester),
        <bool>[false, false, false, false],
        reason: '$mode 下点表格之外的行，表格行列选区应当收起，不留在表上',
      );
    });
  }

  testWidgets('只读：点击编辑区之外后表格行列选区消失', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: true));
    await tester.pumpAndSettle();
    await _selectRange(tester);

    await tester.tapAt(tester.getRect(find.text('页面其他区域')).center);
    await tester.pumpAndSettle();

    expect(
      _allHighlighted(tester),
      <bool>[false, false, false, false],
      reason: '只读态没有输入框接替焦点，点击编辑区之外也得收起行列选区',
    );
  });

  testWidgets('只读：单击表格内的另一格同样收起行列选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: true));
    await tester.pumpAndSettle();
    await _selectRange(tester);

    await tester.tapAt(tester.getRect(_cell(1, 0)).center);
    await tester.pumpAndSettle();

    expect(
      _allHighlighted(tester),
      <bool>[false, false, false, false],
      reason: '没有拖动的一段按下—抬起就是单击：行列选区在这一刻收起',
    );
  });

  testWidgets('只读：点击表格工具条不收起行列选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: true));
    await tester.pumpAndSettle();
    await _selectRange(tester);

    // 表格工具条与格子都在表格自身的矩形里：收起选区之后用户还要能点
    // 「合并」「拆分」，点在表格身上不能让选区先消失。
    await tester.tapAt(tester.getRect(find.text('合并')).center);
    await tester.pumpAndSettle();

    expect(
      _allHighlighted(tester),
      <bool>[true, true, true, true],
      reason: '点表格自己的工具条属于表内操作，行列选区要留着',
    );
  });
}