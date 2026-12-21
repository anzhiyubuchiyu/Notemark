import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 表格行列选区：铺色与复制同源，只含拖选覆盖到的格。
void main() {
  TableModel sampleTable() => TableModel(
    rows: <List<TableCell>>[
      <TableCell>[
        TableCell(inlines: <InlineNode>[const InlineNode(text: '止损距离')]),
        TableCell(inlines: <InlineNode>[const InlineNode(text: '数量')]),
      ],
      <TableCell>[
        TableCell(inlines: <InlineNode>[const InlineNode(text: '15 点')]),
        TableCell(inlines: <InlineNode>[const InlineNode(text: '0.161')]),
      ],
      <TableCell>[
        TableCell(inlines: <InlineNode>[const InlineNode(text: '20 点')]),
        TableCell(inlines: <InlineNode>[const InlineNode(text: '0.162')]),
      ],
      <TableCell>[
        TableCell(inlines: <InlineNode>[const InlineNode(text: '30 点')]),
        TableCell(inlines: <InlineNode>[const InlineNode(text: '0.100')]),
      ],
    ],
    headerRows: 1,
  );

  NotemarkRichTextController makeController() {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: sampleTable()),
      ]),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Finder cellFinder(int row, int column) =>
      find.byKey(ValueKey<String>('table-cell-tb-$row-$column'));

  Future<void> dragSelect(WidgetTester tester, Offset from, Offset to) async {
    final TestGesture gesture = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    for (int i = 1; i <= 12; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Future<void> pumpEditor(
    WidgetTester tester,
    NotemarkRichTextController controller, {
    void Function(String html, String text)? onWrite,
    bool readOnly = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 720,
              height: 420,
              child: NotemarkRichTextEditor(
                controller: controller,
                readOnly: readOnly,
                showToolbar: false,
                onWriteRichClipboard: onWrite == null
                    ? null
                    : (String html, String text) async => onWrite(html, text),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Color? cellFill(WidgetTester tester, int row, int column) {
    final Container container = tester.widget<Container>(
      cellFinder(row, column),
    );
    return (container.decoration! as BoxDecoration).color;
  }

  Color rangeHighlight(WidgetTester tester) =>
      AppSelectionStyle.cellBackground(tester.element(cellFinder(0, 0)));

  for (final bool readOnly in <bool>[true, false]) {
    testWidgets('拖过一整列：只这一列铺色，复制的纯文本只含这一列（只读：$readOnly）', (
      WidgetTester tester,
    ) async {
      String? html;
      String? text;
      final NotemarkRichTextController controller = makeController();
      await pumpEditor(
        tester,
        controller,
        readOnly: readOnly,
        onWrite: (String h, String t) {
          html = h;
          text = t;
        },
      );

      final Rect first = tester.getRect(cellFinder(0, 0));
      final Rect last = tester.getRect(cellFinder(3, 0));
      await dragSelect(
        tester,
        Offset(first.left + 16, first.center.dy),
        Offset(last.left + 16, last.center.dy),
      );

      final Color highlight = rangeHighlight(tester);
      for (int row = 0; row <= 3; row++) {
        expect(
          cellFill(tester, row, 0)?.toARGB32(),
          highlight.toARGB32(),
          reason: '第 $row 行第一列在拖选范围内，整格铺色',
        );
        expect(
          cellFill(tester, row, 1)?.toARGB32(),
          isNot(highlight.toARGB32()),
          reason: '第 $row 行第二列没被拖到，不铺色',
        );
      }

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(text, '止损距离\n15 点\n20 点\n30 点', reason: '只复制这一列的整格文字');
      expect(html, contains('<table>'));
      expect(html, contains('<th>止损距离</th>'), reason: '被选中的表头行保留表头语义');
      expect(html, contains('<td>15 点</td>'));
      expect(html, isNot(contains('数量')), reason: '范围外的列不进 HTML');
      expect(html, isNot(contains('0.16')), reason: '范围外的格不进 HTML');
    });
  }

  testWidgets('拖过两行两列：矩形内整格铺色，复制只含该矩形', (WidgetTester tester) async {
    String? text;
    final NotemarkRichTextController controller = makeController();
    await pumpEditor(
      tester,
      controller,
      onWrite: (String h, String t) => text = t,
    );

    final Rect first = tester.getRect(cellFinder(1, 0));
    final Rect last = tester.getRect(cellFinder(2, 1));
    await dragSelect(
      tester,
      Offset(first.left + 16, first.center.dy),
      Offset(last.left + 16, last.center.dy),
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(text, '15 点\t0.161\n20 点\t0.162', reason: '只取矩形的两行两列');
  });

  testWidgets('宽表斜向拖选：铺色与复制都只含行列矩形', (WidgetTester tester) async {
    String? text;
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'tb',
          table: TableModel(
            rows: <List<TableCell>>[
              for (final List<String> row in <List<String>>[
                <String>['A1', 'B1', 'C1'],
                <String>['A2', 'B2', 'C2'],
                <String>['A3', 'B3', 'C3'],
              ])
                <TableCell>[
                  for (final String cell in row)
                    TableCell(inlines: <InlineNode>[InlineNode(text: cell)]),
                ],
            ],
            headerRows: 1,
          ),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await pumpEditor(
      tester,
      controller,
      readOnly: false,
      onWrite: (String h, String t) => text = t,
    );

    // 从第二列首行拖到第一列末行：矩形是 A1..B3 两列三行，第三列不在里面。
    final Rect first = tester.getRect(cellFinder(0, 1));
    final Rect last = tester.getRect(cellFinder(2, 0));
    await dragSelect(
      tester,
      Offset(first.left + 16, first.center.dy),
      Offset(last.left + 16, last.center.dy),
    );

    final Color highlight = rangeHighlight(tester);
    for (int row = 0; row <= 2; row++) {
      for (int column = 0; column <= 1; column++) {
        expect(
          cellFill(tester, row, column)?.toARGB32(),
          highlight.toARGB32(),
          reason: '第 $row 行第 $column 列在矩形里，整格铺色',
        );
      }
      expect(
        cellFill(tester, row, 2)?.toARGB32(),
        isNot(highlight.toARGB32()),
        reason: '第 $row 行第三列不在矩形里，不铺色',
      );
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(
      text,
      'A1\tB1\nA2\tB2\nA3\tB3',
      reason: '复制只含铺了色的那些格：$text',
    );
  });

  testWidgets('跨格拖回起点格后按字符选：格内选字不铺整格底色', (WidgetTester tester) async {
    final NotemarkRichTextController controller = makeController();
    await pumpEditor(tester, controller, readOnly: false);

    final Rect first = tester.getRect(cellFinder(1, 0));
    final Rect second = tester.getRect(cellFinder(1, 1));
    final Offset start = Offset(first.left + 16, first.center.dy);
    final TestGesture gesture = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(Offset(second.left + 16, second.center.dy));
    await tester.pump();
    // 回到起点格内部继续拖：这一段应退回格内字符选区。
    await gesture.moveTo(Offset(first.left + 40, first.center.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final Color highlight = rangeHighlight(tester);
    expect(
      cellFill(tester, 1, 0)?.toARGB32(),
      isNot(highlight.toARGB32()),
      reason: '回到格内后不铺整格色，只看得到字符选区',
    );
    final TextField field = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('table-cell-field-1-0-tb')),
    );
    expect(
      field.controller!.selection.isCollapsed,
      isFalse,
      reason: '格内仍按字符选中一段',
    );
  });
}
