import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/src/core/model/inline_node.dart';
import 'package:notemark_richtext/src/core/model/table_model.dart';
import 'package:notemark_richtext/src/widgets/table_layout.dart';

void main() {
  const TextStyle style = TextStyle(fontSize: 16, height: 1.3);

  NotemarkTableLayout measure(
    TableModel table, {
    double availableWidth = 600,
  }) => NotemarkTableLayout.measure(
    table: table,
    availableWidth: availableWidth,
    styleForRow: (_) => style,
    textScaler: TextScaler.noScaling,
    textDirection: TextDirection.ltr,
  );

  test('短表列宽按理想宽度比例铺满可用宽度', () {
    final TableModel table = TableModel(
      rows: <List<TableCell>>[
        const <TableCell>[
          TableCell(inlines: <InlineNode>[InlineNode(text: '短')]),
          TableCell(inlines: <InlineNode>[InlineNode(text: '稍长一些再多几个字')]),
        ],
        const <TableCell>[
          TableCell(inlines: <InlineNode>[InlineNode(text: '一')]),
          TableCell(inlines: <InlineNode>[InlineNode(text: '二三四五六七八九')]),
        ],
      ],
      headerRows: 1,
    );

    final NotemarkTableLayout layout = measure(table);

    expect(layout.overflowsHorizontally, isFalse);
    expect(
      layout.totalWidth,
      closeTo(600, 0.01),
      reason: '内容放得下时也铺满可用宽度，单元格与外框同宽',
    );
    expect(
      layout.columnWidths[1],
      greaterThan(layout.columnWidths[0]),
      reason: '列间比例仍由内容决定',
    );
  });

  test('内容仍能折行时压缩到可用宽度，不提前出现横向滚动', () {
    final String longText = List<String>.filled(80, '长内容').join();
    final TableModel table = TableModel(
      rows: <List<TableCell>>[
        <TableCell>[
          TableCell(inlines: <InlineNode>[InlineNode(text: longText)]),
          const TableCell(inlines: <InlineNode>[InlineNode(text: '说明')]),
        ],
        const <TableCell>[
          TableCell(inlines: <InlineNode>[InlineNode(text: '值')]),
          TableCell(inlines: <InlineNode>[InlineNode(text: '备注')]),
        ],
      ],
      headerRows: 1,
    );

    final NotemarkTableLayout layout = measure(table, availableWidth: 360);

    expect(layout.overflowsHorizontally, isFalse);
    expect(layout.totalWidth, closeTo(360, 0.01));
    expect(layout.rowHeights.first, greaterThan(style.fontSize! * 2));
  });

  test('最小列宽总和超过视口时保留内容宽度并允许横向滚动', () {
    final TableModel table = TableModel(
      rows: <List<TableCell>>[
        <TableCell>[
          for (int column = 0; column < 6; column++)
            TableCell(inlines: <InlineNode>[InlineNode(text: 'abcdefghij')]),
        ],
        <TableCell>[
          for (int column = 0; column < 6; column++)
            TableCell(inlines: <InlineNode>[InlineNode(text: 'klmnopqrst')]),
        ],
      ],
      headerRows: 1,
    );

    final NotemarkTableLayout layout = measure(table, availableWidth: 260);

    expect(layout.overflowsHorizontally, isTrue);
    expect(layout.totalWidth, greaterThan(260));
  });

  test('合并单元格按跨列宽度定位，重复不再拆回单列矩形', () {
    final TableCell merged = const TableCell(
      colSpan: 2,
      inlines: <InlineNode>[InlineNode(text: '跨两列的内容')],
    );
    final TableModel table = TableModel(
      rows: <List<TableCell>>[
        <TableCell>[merged, const TableCell(hidden: true)],
        const <TableCell>[
          TableCell(inlines: <InlineNode>[InlineNode(text: '甲')]),
          TableCell(inlines: <InlineNode>[InlineNode(text: '乙')]),
        ],
      ],
      headerRows: 1,
    );

    final NotemarkTableLayout layout = measure(table);
    final Rect mergedRect = layout.cellRect(0, 0, merged);

    expect(
      mergedRect.width,
      closeTo(layout.totalWidth, 0.01),
      reason: '跨两列合并格应覆盖整行宽度',
    );
    expect(mergedRect.height, greaterThan(0));
  });
}
