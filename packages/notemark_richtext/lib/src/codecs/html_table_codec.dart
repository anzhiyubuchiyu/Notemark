import 'dart:math' as math;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../core/model/block_type.dart';
import '../core/model/table_model.dart';
import 'html_inline_codec.dart';
import 'inline_color_codec.dart';

/// HTML 剪贴板与 Markdown 独立表格块共用的网格表示。
abstract final class HtmlTableCodec {
  static String encode(TableModel table) {
    final buffer = StringBuffer('<table>');
    BlockAlignment alignment(int c) => c < table.columnAligns.length
        ? table.columnAligns[c]
        : BlockAlignment.left;
    String align(int c) => alignment(c) == BlockAlignment.left
        ? ''
        : ' align="${alignment(c).wireName}"';
    // 整列被合并时没有单元格承载该列的对齐属性。
    if (table.columnWidths.any((w) => w != null) ||
        table.columnAligns.any((a) => a != BlockAlignment.left)) {
      buffer.write('<colgroup>');
      for (int c = 0; c < table.columnCount; c++) {
        final width = c < table.columnWidths.length
            ? table.columnWidths[c]
            : null;
        buffer.write(
          '<col${align(c)}${width == null ? '' : ' width="$width"'}>',
        );
      }
      buffer.write('</colgroup>');
    }
    if (table.headerRows > 1) buffer.write('<thead>');
    for (int r = 0; r < table.rowCount; r++) {
      final tag = r < table.headerRows ? 'th' : 'td';
      buffer.write('<tr>');
      for (int c = 0; c < table.columnCount; c++) {
        final cell = table.cellAt(r, c);
        if (cell.hidden || table.isCovered(r, c)) continue;
        buffer.write('<$tag${align(c)}');
        if (cell.rowSpan > 1) buffer.write(' rowspan="${cell.rowSpan}"');
        if (cell.colSpan > 1) buffer.write(' colspan="${cell.colSpan}"');
        if (cell.backgroundColor != null) {
          buffer.write(
            ' style="background-color:${InlineColorCodec.encode(cell.backgroundColor!)}"',
          );
        }
        buffer.write('>${encodeHtmlInlines(cell.inlines)}</$tag>');
      }
      buffer.write('</tr>');
      if (table.headerRows > 1 && r + 1 == table.headerRows) {
        buffer.write('</thead>');
      }
    }
    buffer.write('</table>');
    return buffer.toString();
  }

  // 限制跨度展开后的网格，异常输入由调用方原样保留。
  static const int _maxCells = 100000;

  static TableModel? decode(String source) {
    final fragment = html.parseFragment(source);
    if (fragment.children.length != 1 ||
        fragment.nodes.any((n) => n is dom.Text && n.data.trim().isNotEmpty)) {
      return null;
    }
    final table = fragment.children.single;
    if (table.localName != 'table' || table.querySelector('table') != null) {
      return null;
    }
    final rows = <dom.Element>[
      for (final group in table.children)
        if (group.localName == 'tr')
          group
        else if (const {'thead', 'tbody', 'tfoot'}.contains(group.localName))
          ...group.children.where((e) => e.localName == 'tr'),
    ];
    if (rows.isEmpty || rows.length > _maxCells) return null;
    final columns = table.querySelectorAll('col');
    final grid = List.generate(rows.length, (_) => <TableCell?>[]);
    final aligns = <int, BlockAlignment>{};
    int headerRows = 0;
    int width = 0;
    for (int r = 0; r < rows.length; r++) {
      final cells = rows[r].children.where(
        (e) => e.localName == 'th' || e.localName == 'td',
      );
      if (r == headerRows &&
          (rows[r].parent?.localName == 'thead' ||
              cells.isNotEmpty && cells.every((e) => e.localName == 'th'))) {
        headerRows++;
      }
      int c = 0;
      for (final element in cells) {
        while (c < grid[r].length && grid[r][c] != null) {
          c++;
        }
        int span(String name) =>
            math.max(1, int.tryParse(element.attributes[name] ?? '') ?? 1);
        final h = math.min(span('rowspan'), rows.length - r);
        final w = span('colspan');
        if (w > _maxCells ~/ rows.length - c) return null;
        width = math.max(width, c + w);
        for (int y = r; y < r + h; y++) {
          final row = grid[y];
          if (row.length < c + w) row.length = c + w;
          for (int x = c; x < c + w; x++) {
            if (row[x] != null) return null;
            row[x] = const TableCell(hidden: true);
          }
        }
        final align = element.attributes['align'];
        if (align != null) {
          aligns.putIfAbsent(
            c,
            () => BlockAlignment.fromWire(align.toLowerCase()),
          );
        }
        grid[r][c] = TableCell(
          inlines: decodeHtmlCellInlines(element),
          rowSpan: h,
          colSpan: w,
          backgroundColor: InlineColorCodec.fromStyle(
            element.attributes['style'] ?? '',
            'background-color',
          ),
        );
        c += w;
      }
    }
    if (width == 0) return null;
    double? columnWidth(int c) {
      if (c >= columns.length) return null;
      final value = double.tryParse(columns[c].attributes['width'] ?? '');
      return value != null && value.isFinite && value > 0 ? value : null;
    }

    return TableModel(
      rows: [
        for (final row in grid)
          List.generate(
            width,
            (c) => c < row.length
                ? row[c] ?? const TableCell()
                : const TableCell(),
          ),
      ],
      columnAligns: List.generate(
        width,
        (c) =>
            aligns[c] ??
            BlockAlignment.fromWire(
              c < columns.length ? columns[c].attributes['align'] : null,
            ),
      ),
      columnWidths: List.generate(width, columnWidth),
      headerRows: headerRows,
    );
  }
}
