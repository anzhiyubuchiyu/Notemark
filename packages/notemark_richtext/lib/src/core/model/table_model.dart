import 'dart:math';

import 'package:meta/meta.dart';

import 'block_type.dart';
import 'inline_node.dart';

/// 表格单元格。
class TableCell {
  const TableCell({
    this.inlines = const <InlineNode>[],
    this.colSpan = 1,
    this.rowSpan = 1,
    this.hidden = false,
    this.backgroundColor,
  });

  final List<InlineNode> inlines;
  final int colSpan;
  final int rowSpan;

  /// 被合并区域覆盖的单元格；内容已归入锚点单元格。
  final bool hidden;
  final int? backgroundColor;

  String get text => InlineNodes.plainText(inlines);

  bool get isEmpty => text.trim().isEmpty;

  bool get merged => colSpan > 1 || rowSpan > 1;

  TableCell copyWith({
    List<InlineNode>? inlines,
    int? colSpan,
    int? rowSpan,
    bool? hidden,
    int? backgroundColor,
    bool clearBackground = false,
  }) {
    return TableCell(
      inlines: inlines ?? this.inlines,
      colSpan: colSpan ?? this.colSpan,
      rowSpan: rowSpan ?? this.rowSpan,
      hidden: hidden ?? this.hidden,
      backgroundColor: clearBackground
          ? null
          : (backgroundColor ?? this.backgroundColor),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'inlines': <Map<String, dynamic>>[
      for (final InlineNode node in inlines) node.toJson(),
    ],
    if (colSpan != 1) 'colSpan': colSpan,
    if (rowSpan != 1) 'rowSpan': rowSpan,
    if (hidden) 'hidden': true,
    if (backgroundColor != null) 'backgroundColor': backgroundColor,
  };

  factory TableCell.fromJson(
    Map<String, dynamic> json, {
    int maxColSpan = 32,
    int maxRowSpan = 32,
  }) {
    final Object? rawInlines = json['inlines'];
    return TableCell(
      inlines: rawInlines is List
          ? <InlineNode>[
              for (final Object? item in rawInlines)
                if (item is Map<String, dynamic>) InlineNode.fromJson(item),
            ]
          : const <InlineNode>[],
      colSpan: json['colSpan'] is int
          ? (json['colSpan'] as int).clamp(1, maxColSpan)
          : 1,
      rowSpan: json['rowSpan'] is int
          ? (json['rowSpan'] as int).clamp(1, maxRowSpan)
          : 1,
      hidden: json['hidden'] == true,
      backgroundColor: json['backgroundColor'] is int
          ? json['backgroundColor'] as int
          : null,
    );
  }
}

/// 表格里的行列矩形范围（闭区间）。
///
/// 表格选中的铺色与复制都以它为准：拖选覆盖到哪些格就只处理哪些格。
@immutable
class TableRange {
  const TableRange({
    required int startRow,
    required int startColumn,
    required int endRow,
    required int endColumn,
  }) : top = startRow < endRow ? startRow : endRow,
       bottom = startRow < endRow ? endRow : startRow,
       left = startColumn < endColumn ? startColumn : endColumn,
       right = startColumn < endColumn ? endColumn : startColumn;

  /// 范围的四条边：上下左右都是闭区间。
  ///
  /// 拖选方向只影响锚点与末端，边界统一归一成上左下右。
  final int top;
  final int bottom;
  final int left;
  final int right;

  /// 某格是否落在范围内。
  bool contains(int row, int column) =>
      row >= top && row <= bottom && column >= left && column <= right;

  @override
  bool operator ==(Object other) =>
      other is TableRange &&
      other.top == top &&
      other.bottom == bottom &&
      other.left == left &&
      other.right == right;

  @override
  int get hashCode => Object.hash(top, bottom, left, right);
}

/// 表格模型。
class TableModel {
  TableModel({
    required List<List<TableCell>> rows,
    List<double?>? columnWidths,
    List<BlockAlignment>? columnAligns,
    this.headerRows = 1,
  }) : rows = List<List<TableCell>>.unmodifiable(
         rows.map((List<TableCell> row) => List<TableCell>.unmodifiable(row)),
       ),
       columnWidths = List<double?>.unmodifiable(
         columnWidths ?? List<double?>.filled(_widthOf(rows), null),
       ),
       columnAligns = List<BlockAlignment>.unmodifiable(
         columnAligns ??
             List<BlockAlignment>.filled(_widthOf(rows), BlockAlignment.left),
       );

  factory TableModel.empty({int rowCount = 2, int columnCount = 3}) {
    return TableModel(
      rows: List<List<TableCell>>.generate(
        rowCount,
        (_) => List<TableCell>.generate(columnCount, (_) => const TableCell()),
      ),
      columnWidths: List<double?>.filled(columnCount, null),
      columnAligns: List<BlockAlignment>.filled(
        columnCount,
        BlockAlignment.left,
      ),
      headerRows: rowCount > 0 ? 1 : 0,
    );
  }

  final List<List<TableCell>> rows;
  final List<double?> columnWidths;
  final List<BlockAlignment> columnAligns;
  final int headerRows;

  int get rowCount => rows.length;

  int get columnCount => rows.isEmpty ? 0 : rows.first.length;

  static int _widthOf(List<List<TableCell>> rows) =>
      rows.isEmpty ? 0 : rows.first.length;

  TableCell cellAt(int row, int column) {
    if (row < 0 ||
        row >= rows.length ||
        column < 0 ||
        column >= rows[row].length) {
      return const TableCell();
    }
    return rows[row][column];
  }

  bool isVisibleCell(int row, int column) =>
      row >= 0 &&
      row < rowCount &&
      column >= 0 &&
      column < columnCount &&
      column < rows[row].length &&
      !rows[row][column].hidden &&
      !isCovered(row, column);

  TableModel setCell(int row, int column, TableCell cell) {
    final List<List<TableCell>> next = <List<TableCell>>[
      for (int r = 0; r < rows.length; r++)
        <TableCell>[
          for (int c = 0; c < rows[r].length; c++)
            r == row && c == column ? cell : rows[r][c],
        ],
    ];
    return _copy(rows: next);
  }

  TableModel insertRow(int index) {
    return _resize(index.clamp(0, rowCount), vertical: true, insert: true);
  }

  TableModel deleteRow(int index) {
    if (rows.length <= 1 || index < 0 || index >= rows.length) {
      return this;
    }
    return _resize(index, vertical: true, insert: false);
  }

  TableModel insertColumn(int index) {
    return _resize(index.clamp(0, columnCount), vertical: false, insert: true);
  }

  TableModel deleteColumn(int index) {
    if (columnCount <= 1 || index < 0 || index >= columnCount) {
      return this;
    }
    return _resize(index, vertical: false, insert: false);
  }

  TableModel _resize(
    int index, {
    required bool vertical,
    required bool insert,
  }) {
    final delta = insert ? 1 : -1;
    final height = vertical ? rowCount + delta : rowCount;
    final width = vertical ? max(1, columnCount) : columnCount + delta;
    final next = List.generate(
      height,
      (_) => List.filled(width, const TableCell()),
    );
    // 只移动可见格。删除锚点所在行或列时，剩余区域的左上角继承其内容。
    for (int r = 0; r < rowCount; r++) {
      for (int c = 0; c < columnCount; c++) {
        final cell = cellAt(r, c);
        if (cell.hidden || isCovered(r, c)) continue;
        final start = vertical ? r : c;
        final span = vertical ? cell.rowSpan : cell.colSpan;
        final shift = index < start || (insert && index == start);
        final inside = !shift && index < start + span;
        if (inside && !insert && span == 1) continue;
        final row = vertical && shift ? r + delta : r;
        final col = !vertical && shift ? c + delta : c;
        final anchor = !inside
            ? cell
            : cell.copyWith(
                rowSpan: vertical ? span + delta : null,
                colSpan: vertical ? null : span + delta,
              );
        next[row][col] = anchor;
        if (!anchor.merged) continue;
        for (int y = row; y < min(height, row + anchor.rowSpan); y++) {
          for (int x = col; x < min(width, col + anchor.colSpan); x++) {
            if (y != row || x != col) {
              next[y][x] = const TableCell(hidden: true);
            }
          }
        }
      }
    }
    if (vertical) {
      return _copy(rows: next, headerRows: min(headerRows, height));
    }
    final widths = [...columnWidths];
    final aligns = [...columnAligns];
    if (insert) {
      widths.insert(index, null);
      aligns.insert(index, BlockAlignment.left);
    } else {
      widths.removeAt(index);
      aligns.removeAt(index);
    }
    return _copy(rows: next, widths: widths, aligns: aligns);
  }

  TableModel setColumnWidth(int index, double? width) {
    if (index < 0 || index >= columnWidths.length) {
      return this;
    }
    final List<double?> widths = <double?>[...columnWidths]..[index] = width;
    return _copy(rows: rows, widths: widths);
  }

  TableModel setHeaderRows(int value) {
    return _copy(rows: rows, headerRows: value.clamp(0, rows.length));
  }

  /// 表格里的行列矩形范围：拖选两端格给出两个对角。
  TableRange range(int startRow, int startColumn, int endRow, int endColumn) =>
      TableRange(
        startRow: startRow,
        startColumn: startColumn,
        endRow: endRow,
        endColumn: endColumn,
      );

  /// 只保留矩形范围内的格，宽度、对齐与表头语义按范围重算。
  ///
  /// 范围内的合并格若跨出边界，按边界收紧跨度；锚点在范围外、只有被覆盖格
  /// 落在范围内的合并区域按空格输出，避免复制结果带出范围外的文字。
  TableModel sliceRange(TableRange range) {
    final int top = range.top.clamp(0, rowCount - 1);
    final int bottom = range.bottom.clamp(top, rowCount - 1);
    final int left = range.left.clamp(0, columnCount - 1);
    final int right = range.right.clamp(left, columnCount - 1);
    final List<List<TableCell>> next = <List<TableCell>>[];
    for (int r = top; r <= bottom; r++) {
      next.add(<TableCell>[
        for (int c = left; c <= right; c++)
          if (isVisibleCell(r, c))
            cellAt(r, c).copyWith(
              colSpan: min(cellAt(r, c).colSpan, right - c + 1),
              rowSpan: min(cellAt(r, c).rowSpan, bottom - r + 1),
            )
          else
            const TableCell(),
      ]);
    }
    // 范围内保留表头语义：范围首行仍是原表头行时才按表头输出。
    final int headerRows = top < this.headerRows
        ? min(this.headerRows - top, bottom - top + 1)
        : 0;
    return TableModel(
      rows: next,
      columnWidths: <double?>[
        for (int c = left; c <= right; c++)
          c < columnWidths.length ? columnWidths[c] : null,
      ],
      columnAligns: <BlockAlignment>[
        for (int c = left; c <= right; c++)
          c < columnAligns.length ? columnAligns[c] : BlockAlignment.left,
      ],
      headerRows: headerRows,
    );
  }

  /// 矩形范围内的格：整格文本，行内以制表符、行间以换行拼接。
  ///
  /// 与 [sliceRange] 同一口径：这里给出纯文本表示，供剪贴板与选区文本使用。
  String rangeText(TableRange range) {
    final TableModel sliced = sliceRange(range);
    return <String>[
      for (int r = 0; r < sliced.rowCount; r++)
        <String>[
          for (int c = 0; c < sliced.columnCount; c++) sliced.cellAt(r, c).text,
        ].join('\t'),
    ].join('\n');
  }

  /// 合并单元格：范围内文本并入左上角，其余单元格标记为 hidden。
  TableEditResult mergeCells({
    required int startRow,
    required int startColumn,
    required int endRow,
    required int endColumn,
  }) {
    final int top = min(startRow, endRow);
    final int bottom = max(startRow, endRow);
    final int left = min(startColumn, endColumn);
    final int right = max(startColumn, endColumn);
    if (top < 0 || left < 0 || bottom >= rowCount || right >= columnCount) {
      return const TableEditResult(error: '合并范围超出表格边界。');
    }
    if (top == bottom && left == right) {
      return const TableEditResult(error: '请选择至少两个单元格再合并。');
    }
    for (int r = top; r <= bottom; r++) {
      for (int c = left; c <= right; c++) {
        final TableCell cell = rows[r][c];
        if (cell.hidden || cell.merged) {
          return const TableEditResult(error: '选区包含已合并的单元格，请先拆分。');
        }
      }
    }
    for (int r = 0; r < rowCount; r++) {
      for (int c = 0; c < columnCount; c++) {
        final TableCell cell = rows[r][c];
        if (cell.hidden || !cell.merged) {
          continue;
        }
        final int cellBottom = r + cell.rowSpan - 1;
        final int cellRight = c + cell.colSpan - 1;
        final bool intersects =
            !(cellBottom < top || r > bottom || cellRight < left || c > right);
        final bool inside =
            r >= top && cellBottom <= bottom && c >= left && cellRight <= right;
        if (intersects && !inside) {
          return const TableEditResult(error: '选区与已有合并单元格重叠。');
        }
      }
    }
    final merged = <InlineNode>[];
    for (int r = top; r <= bottom; r++) {
      for (int c = left; c <= right; c++) {
        final cell = rows[r][c];
        final text = cell.text;
        final trimmed = text.trim();
        if (trimmed.isEmpty) continue;
        if (merged.isNotEmpty) merged.add(const InlineNode(text: '\n'));
        final start = text.length - text.trimLeft().length;
        merged.addAll(
          InlineNodes.slice(cell.inlines, start, start + trimmed.length),
        );
      }
    }
    final TableCell anchor = TableCell(
      inlines: InlineNodes.normalize(merged),
      colSpan: right - left + 1,
      rowSpan: bottom - top + 1,
      backgroundColor: rows[top][left].backgroundColor,
    );
    final List<List<TableCell>> next = <List<TableCell>>[
      for (int r = 0; r < rowCount; r++)
        <TableCell>[
          for (int c = 0; c < columnCount; c++)
            if (r == top && c == left)
              anchor
            else if (r >= top && r <= bottom && c >= left && c <= right)
              const TableCell(hidden: true)
            else
              rows[r][c],
        ],
    ];
    return TableEditResult(table: _copy(rows: next));
  }

  /// 拆分单元格：复位跨行列并恢复被覆盖的单元格。
  TableEditResult splitCell({required int row, required int column}) {
    if (row < 0 || column < 0 || row >= rowCount || column >= columnCount) {
      return const TableEditResult(error: '单元格超出表格边界。');
    }
    final TableCell cell = rows[row][column];
    if (cell.hidden) {
      return const TableEditResult(error: '该单元格属于合并区域，请拆分锚点单元格。');
    }
    if (!cell.merged) {
      return const TableEditResult(error: '该单元格没有合并。');
    }
    final List<List<TableCell>> next = <List<TableCell>>[
      for (int r = 0; r < rowCount; r++)
        <TableCell>[
          for (int c = 0; c < columnCount; c++)
            if (r >= row &&
                r < row + cell.rowSpan &&
                c >= column &&
                c < column + cell.colSpan)
              rows[r][c].copyWith(colSpan: 1, rowSpan: 1, hidden: false)
            else
              rows[r][c],
        ],
    ];
    return TableEditResult(table: _copy(rows: next));
  }

  // 布局和选择每次遍历整张表，覆盖关系仅需按不可变模型计算一次。
  late final Set<int> _covered = _coveredCells();

  bool isCovered(int row, int column) =>
      column >= 0 &&
      column < columnCount &&
      _covered.contains(row * columnCount + column);

  Set<int> _coveredCells() {
    final result = <int>{};
    for (int r = 0; r < rowCount; r++) {
      for (int c = 0; c < columnCount; c++) {
        final TableCell cell = cellAt(r, c);
        if (cell.hidden || !cell.merged) {
          continue;
        }
        for (int y = r; y < min(rowCount, r + cell.rowSpan); y++) {
          for (int x = c; x < min(columnCount, c + cell.colSpan); x++) {
            if (y != r || x != c) result.add(y * columnCount + x);
          }
        }
      }
    }
    return result;
  }

  TableModel _copy({
    required List<List<TableCell>> rows,
    List<double?>? widths,
    List<BlockAlignment>? aligns,
    int? headerRows,
  }) {
    return TableModel(
      rows: rows,
      columnWidths: widths ?? columnWidths,
      columnAligns: aligns ?? columnAligns,
      headerRows: headerRows ?? this.headerRows,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'rows': <Map<String, dynamic>>[
      for (final List<TableCell> row in rows)
        <String, dynamic>{
          'cells': <Map<String, dynamic>>[
            for (final TableCell cell in row) cell.toJson(),
          ],
        },
    ],
    'columnWidths': columnWidths,
    'columnAligns': <String>[
      for (final BlockAlignment align in columnAligns) align.wireName,
    ],
    'headerRows': headerRows,
  };

  factory TableModel.fromJson(Map<String, dynamic> json) {
    final Object? rawRows = json['rows'];
    final List<List<TableCell>> rows = <List<TableCell>>[];
    if (rawRows is List) {
      for (final Object? row in rawRows) {
        if (row is Map<String, dynamic>) {
          final Object? rawCells = row['cells'];
          if (rawCells is List) {
            final cells = <TableCell>[];
            for (final cell in rawCells) {
              cells.add(
                cell is Map<String, dynamic>
                    ? TableCell.fromJson(
                        cell,
                        maxColSpan: rawCells.length - cells.length,
                        maxRowSpan: rawRows.length - rows.length,
                      )
                    : const TableCell(),
              );
            }
            rows.add(cells);
          }
        }
      }
    }
    if (rows.isEmpty) {
      rows.add(<TableCell>[const TableCell(), const TableCell()]);
      rows.add(<TableCell>[const TableCell(), const TableCell()]);
    }
    final Object? rawWidths = json['columnWidths'];
    final Object? rawAligns = json['columnAligns'];
    return TableModel(
      rows: rows,
      columnWidths: rawWidths is List
          ? <double?>[
              for (final Object? width in rawWidths)
                width is num ? width.toDouble() : null,
            ]
          : null,
      columnAligns: rawAligns is List
          ? <BlockAlignment>[
              for (final Object? align in rawAligns)
                BlockAlignment.fromWire(align is String ? align : null),
            ]
          : null,
      headerRows: json['headerRows'] is int
          ? (json['headerRows'] as int).clamp(0, rows.length)
          : 0,
    );
  }
}

/// 表格编辑结果：成功时带新模型，失败时带中文提示。
class TableEditResult {
  const TableEditResult({this.table, this.error});

  final TableModel? table;
  final String? error;

  bool get ok => table != null;
}
