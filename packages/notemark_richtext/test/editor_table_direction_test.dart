import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:notemark_richtext/src/widgets/table_layout.dart';

/// 跨块拖选经过表格与代码块时的选区行为。
///
/// 表格与代码块都按整体参与选择：鼠标停在块内任意位置，选区端点都吸附到块
/// 靠外的一侧，整块一起选中、复制到全部内容，从下往上与从上往下结果一致。
void main() {
  TableModel twoByTwo() => TableModel(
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

  Future<NotemarkRichTextController> pumpEditor(WidgetTester tester) async {
    // 清空旧树，避免复用上一个编辑器的 State 与输入控制器。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上方段落文字内容')],
        ),
        CodeBlockNode(id: 'code', code: 'var a = 1;\nvar b = 2;'),
        TableBlockNode(id: 'tb', table: twoByTwo()),
        TextBlockNode(
          id: 'p2',
          inlines: const <InlineNode>[InlineNode(text: '下方段落文字内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 700,
              height: 600,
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

  Future<void> dragSelect(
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

  testWidgets('拖到表格任意格都整表选中，不按行列拆分', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    // 表格第一格：块顺序 p0、代码块、表格，表格格从第 2 个输入区开始。
    final Rect cell = tester.getRect(fields.at(2));
    await dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: cell.center,
    );
    final String plain = controller.document.blockAt(2).plainText;
    final DocumentSelection selection = controller.selection;
    expect(selection.start.blockIndex, 0);
    expect(selection.end.blockIndex, 2, reason: '落点在第 2 块：表格');
    expect(selection.end.offset, plain.length, reason: '表格端点吸附到表格尾，整表纳入选区');
    // 整表一起选中：拖到首格中间也能复制到全部格子。
    final String selected = controller.selectedText();
    for (final String cellText in <String>[
      '第一格内容文字',
      '第二格内容文字',
      '第三格内容文字',
      '第四格内容文字',
    ]) {
      expect(selected, contains(cellText), reason: '整表一起选中，不按行列拆分');
    }
  });

  testWidgets('向上拖到同一格得到与向下对称的整表选区', (WidgetTester tester) async {
    // 同一个落点：先向下拖到首格中间取端点，再反向从同一落点拖回段落。
    final NotemarkRichTextController down = await pumpEditor(tester);
    Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    final Rect cell = tester.getRect(fields.at(2));
    await dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: cell.center,
    );
    final String plain = down.document.blockAt(2).plainText;
    // 向下拖：锚点在段落，终点（extent）吸附到表格尾，整表在选区里。
    expect(down.selection.anchor.blockIndex, 0);
    expect(down.selection.extent.blockIndex, 2);
    expect(down.selection.extent.offset, plain.length);
    final int downOffset = down.selection.extent.offset;

    final NotemarkRichTextController up = await pumpEditor(tester);
    fields = find.byType(TextField);
    final Rect paragraphUp = tester.getRect(fields.at(0));
    final Rect cellUp = tester.getRect(fields.at(2));
    await dragSelect(
      tester,
      from: cellUp.center,
      to: Offset(paragraphUp.left + 8, paragraphUp.top + 8),
    );
    // 向上拖：锚点吸附到表格尾，终点（extent）在上方段落，同样整表在选区里。
    expect(up.selection.anchor.blockIndex, 2, reason: '起点在第 2 块：表格');
    expect(up.selection.extent.blockIndex, 0);
    expect(
      up.selection.anchor.offset,
      downOffset,
      reason: '同一落点两个方向应得到同一个整表端点',
    );
    final String upSelected = up.selectedText();
    for (final String cellText in <String>[
      '第一格内容文字',
      '第二格内容文字',
      '第三格内容文字',
      '第四格内容文字',
    ]) {
      expect(upSelected, contains(cellText), reason: '反向拖选同样整表一起选中');
    }
  });

  testWidgets('拖到第二行格内仍是整表，不按行列拆分', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    // 第 2 行第 1 格：输入区序号 4（p0、代码块、首行两格之后）。
    final Rect secondRow = tester.getRect(fields.at(4));
    await dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: Offset(secondRow.center.dx, secondRow.center.dy),
    );
    final String plain = controller.document.blockAt(2).plainText;
    final DocumentSelection selection = controller.selection;
    expect(selection.end.blockIndex, 2);
    expect(selection.end.offset, plain.length, reason: '落点在第二行也吸附到表格尾，整表一起选中');
    final String selected = controller.selectedText();
    expect(selected, contains('第一格内容文字'));
    expect(selected, contains('第四格内容文字'));
  });

  testWidgets('拖到代码块中间整块选中，与表格一致', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pumpEditor(tester);
    final Finder fields = find.byType(TextField);
    final Rect paragraph = tester.getRect(fields.at(0));
    final Rect code = tester.getRect(fields.at(1));
    await dragSelect(
      tester,
      from: Offset(paragraph.left + 8, paragraph.top + 8),
      to: Offset(code.center.dx, code.top + 10),
    );
    final DocumentSelection selection = controller.selection;
    expect(selection.end.blockIndex, 1);
    expect(
      selection.end.offset,
      controller.document.blockAt(1).plainText.length,
      reason: '落点在代码块内时端点吸附到块尾，整块纳入选区',
    );
    expect(
      controller.selectedText(),
      contains('var b = 2;'),
      reason: '整块代码都在选区里，不按落点截断',
    );
  });

  testWidgets('表格单元格跟随正文 textStyle 的字号，不再用界面 bodySmall', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: twoByTwo()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 700,
              height: 600,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
                textStyle: const TextStyle(fontSize: 21, height: 1.7),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 正文 textStyle 的字号应传到每个单元格：表格随「正文字体大小」变化。
    final TextField firstCell = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('table-cell-field-0-0-tb')),
    );
    final TextField secondCell = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('table-cell-field-0-1-tb')),
    );
    expect(firstCell.style?.fontSize, 21, reason: '表头格字号应取正文 textStyle');
    expect(secondCell.style?.fontSize, 21, reason: '正文格字号应取正文 textStyle');
  });

  for (final bool readOnly in <bool>[false, true]) {
    final String mode = readOnly ? '只读' : '编辑';

    testWidgets('$mode：长表横向拇指可拖动，内容移动而表格外框不移动', (WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      final TableModel wide = TableModel(
        rows: <List<TableCell>>[
          <TableCell>[
            for (int column = 0; column < 4; column++)
              TableCell(
                inlines: <InlineNode>[InlineNode(text: 'abcdefghij$column')],
              ),
          ],
          <TableCell>[
            for (int column = 0; column < 4; column++)
              TableCell(
                inlines: <InlineNode>[InlineNode(text: 'klmnopqrst$column')],
              ),
          ],
        ],
        headerRows: 1,
      );
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[
          TableBlockNode(id: 'tb', table: wide),
        ]),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 280,
                height: 420,
                child: NotemarkRichTextEditor(
                  controller: controller,
                  readOnly: readOnly,
                  showToolbar: false,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Finder overflow = find.byType(NotemarkTableOverflow);
      final NotemarkTableOverflowState state = tester
          .state<NotemarkTableOverflowState>(overflow);
      expect(state.maxOffset, greaterThan(0));

      final Finder thumb = find.byWidgetPredicate(
        (Widget widget) =>
            widget.key is ValueKey<String> &&
            (widget.key! as ValueKey<String>).value.startsWith(
              'editor-table-thumb-',
            ),
      );
      final Finder cell = find.byKey(
        const ValueKey<String>('table-cell-tb-0-0'),
      );
      final double cellLeftBefore = tester.getTopLeft(cell).dx;
      final Rect thumbRect = tester.getRect(thumb);
      final TestGesture gesture = await tester.startGesture(
        thumbRect.center,
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(30, 0));
      await gesture.moveBy(const Offset(30, 0));
      await gesture.up();
      await tester.pumpAndSettle();

      expect(state.offset, greaterThan(0));
      expect(tester.getTopLeft(cell).dx, lessThan(cellLeftBefore));
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey<String>('table-cell-field-0-0-tb')),
            )
            .readOnly,
        readOnly,
      );
    });
  }

  testWidgets('表格单元格铺满外框，最后一格贴住右边界', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: twoByTwo()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder firstCell = find.byKey(
      const ValueKey<String>('table-cell-tb-0-0'),
    );
    final Finder lastCell = find.byKey(
      const ValueKey<String>('table-cell-tb-0-1'),
    );
    final Finder block = find
        .ancestor(of: firstCell, matching: find.byType(AnimatedContainer))
        .first;
    final Rect blockRect = tester.getRect(block);
    final Rect firstRect = tester.getRect(firstCell);
    final Rect lastRect = tester.getRect(lastCell);

    expect(
      firstRect.left,
      closeTo(blockRect.left, 3),
      reason: '第一格贴住外框左边界',
    );
    expect(
      lastRect.right,
      closeTo(blockRect.right, 3),
      reason: '内容放得下时列宽按比例铺满外框，最后一格贴住右边界',
    );
    expect(
      lastRect.right - firstRect.left,
      closeTo(blockRect.width, 3),
      reason: '单元格总宽与外框同宽，表格右侧不留空白',
    );
  });

  testWidgets('单行单列时末行末列按钮禁用，外框不与格线叠成双线', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'tb',
          table: TableModel.empty(rowCount: 1, columnCount: 1),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final TextButton lastRow = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '末行'),
    );
    final TextButton lastColumn = tester.widget<TextButton>(
      find.widgetWithText(TextButton, '末列'),
    );
    expect(lastRow.onPressed, isNull);
    expect(lastColumn.onPressed, isNull);

    final Container cell = tester.widget<Container>(
      find.byKey(const ValueKey<String>('table-cell-tb-0-0')),
    );
    final Border border = (cell.decoration! as BoxDecoration).border! as Border;
    expect(border.right.width, 0);
    expect(border.bottom.width, 0);
  });

  testWidgets('聚焦右侧不可见单元格时横向滚动自动把它带回视口', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final TableModel wide = TableModel(
      rows: <List<TableCell>>[
        <TableCell>[
          for (int column = 0; column < 5; column++)
            TableCell(
              inlines: <InlineNode>[InlineNode(text: 'abcdefghij$column')],
            ),
        ],
      ],
      headerRows: 1,
    );
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: wide),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 280,
            height: 420,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder field = find.byKey(
      const ValueKey<String>('table-cell-field-0-4-tb'),
    );
    tester.widget<TextField>(field).focusNode!.requestFocus();
    await tester.pumpAndSettle();

    final NotemarkTableOverflowState state = tester
        .state<NotemarkTableOverflowState>(find.byType(NotemarkTableOverflow));
    expect(state.offset, greaterThan(0));
    final Rect viewport = tester.getRect(find.byType(NotemarkTableOverflow));
    final Rect cell = tester.getRect(
      find.byKey(const ValueKey<String>('table-cell-tb-0-4')),
    );
    expect(cell.left, greaterThanOrEqualTo(viewport.left - 0.1));
    expect(cell.right, lessThanOrEqualTo(viewport.right + 0.1));
  });

  testWidgets('单元格文字按 Markdown 列对齐显示', (WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'tb',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '中')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: '右')]),
              ],
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '甲')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: '乙')]),
              ],
            ],
            columnAligns: <BlockAlignment>[
              BlockAlignment.center,
              BlockAlignment.right,
            ],
            headerRows: 1,
          ),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 400,
            child: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final TextField center = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('table-cell-field-0-0-tb')),
    );
    final TextField right = tester.widget<TextField>(
      find.byKey(const ValueKey<String>('table-cell-field-0-1-tb')),
    );
    expect(center.textAlign, TextAlign.center);
    expect(right.textAlign, TextAlign.right);
  });
}
