import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../core/model/table_model.dart';

/// 表格布局：列宽按内容测量，再按理想宽度比例铺满可用宽度。
///
/// 列宽先按各格的最小/理想文字宽度测量：总理想宽度放得下时按理想宽度比例
/// 放大到可用宽度，单元格与外框同宽；只能在可用宽度内放下一部分时按需求比例
/// 压缩；连最小宽度都放不下时保留最小宽度并由调用方提供横向滚动。行高始终
/// 按最终列宽重新测量。
@immutable
class NotemarkTableLayout {
  const NotemarkTableLayout._({
    required this.columnWidths,
    required this.rowHeights,
    required this.columnTops,
    required this.rowTops,
    required this.totalWidth,
    required this.totalHeight,
    required this.overflowsHorizontally,
  });

  final List<double> columnWidths;
  final List<double> rowHeights;
  final List<double> columnTops;
  final List<double> rowTops;
  final double totalWidth;
  final double totalHeight;
  final bool overflowsHorizontally;

  bool get hasColumns => columnWidths.isNotEmpty;
  bool get hasRows => rowHeights.isNotEmpty;

  static NotemarkTableLayout empty() => const NotemarkTableLayout._(
    columnWidths: <double>[],
    rowHeights: <double>[],
    columnTops: <double>[0],
    rowTops: <double>[0],
    totalWidth: 0,
    totalHeight: 0,
    overflowsHorizontally: false,
  );

  Rect cellRect(int row, int column, TableCell cell) {
    if (row < 0 ||
        row >= rowHeights.length ||
        column < 0 ||
        column >= columnWidths.length) {
      return Rect.zero;
    }
    final int rowSpan = cell.rowSpan.clamp(1, rowHeights.length - row);
    final int columnSpan = cell.colSpan.clamp(1, columnWidths.length - column);
    final int lastRow = (row + rowSpan).clamp(row, rowHeights.length);
    final int lastColumn = (column + columnSpan).clamp(
      column,
      columnWidths.length,
    );
    return Rect.fromLTRB(
      columnTops[column],
      rowTops[row],
      columnTops[lastColumn],
      rowTops[lastRow],
    );
  }

  static NotemarkTableLayout measure({
    required TableModel table,
    required double availableWidth,
    required TextStyle Function(int row) styleForRow,
    required TextScaler textScaler,
    required TextDirection textDirection,
    EdgeInsets cellPadding = const EdgeInsets.symmetric(
      horizontal: 10,
      vertical: 8,
    ),
    /// 测行高时从单元格内容宽度里再扣除的余量。可编辑单元格（TextField）
    /// 排版会给光标留出额外宽度；不扣掉就会在宽度卡线处少算一行。
    double cellTextWidthReserve = 0,
    /// 每行的最小高度：调用方按单元格实际排版（而非仅 TextPainter）量出后回填，
    /// 覆盖字体回退、光标余量等预测量与实际渲染的差异，保证文字不被上下裁。
    Map<int, double> rowHeightFloors = const <int, double>{},
  }) {
    final int rowCount = table.rowCount;
    final int columnCount = table.columnCount;
    if (rowCount <= 0 || columnCount <= 0) {
      return empty();
    }

    final List<double> minimumWidths = List<double>.filled(columnCount, 0);
    final List<double> preferredWidths = List<double>.filled(columnCount, 0);
    final TextStyle headerStyle = styleForRow(0);
    final double minimumColumnWidth =
        _measureIntrinsicWidth(
          List<String>.filled(6, '0').join(),
          headerStyle,
          textScaler,
          textDirection,
        ) +
        cellPadding.horizontal;
    final double minimumRowHeight =
        _measureOneLineHeight(headerStyle, textScaler, textDirection) +
        cellPadding.vertical;
    for (int column = 0; column < columnCount; column++) {
      minimumWidths[column] = minimumColumnWidth;
      preferredWidths[column] = minimumColumnWidth;
    }

    final List<
      ({int row, int column, int columnSpan, double minimum, double preferred})
    >
    mergedMeasurements =
        <
          ({
            int row,
            int column,
            int columnSpan,
            double minimum,
            double preferred,
          })
        >[];
    for (int row = 0; row < rowCount; row++) {
      final TextStyle style = styleForRow(row);
      final double cjkCharacterWidth = _measureIntrinsicWidth(
        '国',
        style,
        textScaler,
        textDirection,
      );
      for (int column = 0; column < columnCount; column++) {
        final TableCell cell = table.cellAt(row, column);
        if (cell.hidden || table.isCovered(row, column)) {
          continue;
        }
        final String text = cell.text;
        final double minimum =
            _measureMinimumWidth(
              text,
              style,
              textScaler,
              textDirection,
              cjkCharacterWidth: cjkCharacterWidth,
            ) +
            cellPadding.horizontal;
        final double preferred =
            _measureIntrinsicWidth(text, style, textScaler, textDirection) +
            cellPadding.horizontal;
        final int columnSpan = cell.colSpan.clamp(1, columnCount - column);
        if (columnSpan == 1) {
          minimumWidths[column] = math.max(minimumWidths[column], minimum);
          preferredWidths[column] = math.max(
            preferredWidths[column],
            preferred,
          );
        } else {
          mergedMeasurements.add((
            row: row,
            column: column,
            columnSpan: columnSpan,
            minimum: minimum,
            preferred: preferred,
          ));
        }
      }
    }

    for (final ({
          int row,
          int column,
          int columnSpan,
          double minimum,
          double preferred,
        })
        measurement
        in mergedMeasurements) {
      _growSpanToFit(
        minimumWidths,
        measurement.column,
        measurement.columnSpan,
        measurement.minimum,
      );
      _growSpanToFit(
        preferredWidths,
        measurement.column,
        measurement.columnSpan,
        measurement.preferred,
      );
    }

    for (int column = 0; column < columnCount; column++) {
      final double? stored = column < table.columnWidths.length
          ? table.columnWidths[column]
          : null;
      if (stored == null || !stored.isFinite || stored <= 0) {
        continue;
      }
      final double width = math.max(stored, minimumColumnWidth);
      minimumWidths[column] = math.min(minimumWidths[column], width);
      preferredWidths[column] = width;
    }

    final double minimumTotal = minimumWidths.fold<double>(
      0,
      (double total, double width) => total + width,
    );
    final double preferredTotal = preferredWidths.fold<double>(
      0,
      (double total, double width) => total + width,
    );
    final bool boundedWidth = availableWidth.isFinite && availableWidth > 0;

    late final List<double> columnWidths;
    late final double totalWidth;
    if (!boundedWidth) {
      columnWidths = List<double>.of(preferredWidths);
      totalWidth = preferredTotal;
    } else if (preferredTotal <= availableWidth) {
      // 内容放得下时把各列按理想宽度比例放大到可用宽度：单元格一直铺到外框
      // 边缘，表格右侧不留空白。列与列的相对宽度仍由内容决定。
      final double scale = availableWidth / preferredTotal;
      columnWidths = <double>[];
      double consumed = 0;
      for (int column = 0; column < columnCount; column++) {
        // 末列取剩余宽度，避免逐列取整后总宽与可用宽度差零点几像素。
        final double width = column == columnCount - 1
            ? availableWidth - consumed
            : preferredWidths[column] * scale;
        columnWidths.add(width);
        consumed += width;
      }
      totalWidth = availableWidth;
    } else if (minimumTotal >= availableWidth) {
      columnWidths = List<double>.of(minimumWidths);
      totalWidth = minimumTotal;
    } else {
      final double freeWidth = availableWidth - minimumTotal;
      double demand = 0;
      for (int column = 0; column < columnCount; column++) {
        demand += preferredWidths[column] - minimumWidths[column];
      }
      final double scale = demand <= 0 ? 0 : freeWidth / demand;
      columnWidths = <double>[
        for (int column = 0; column < columnCount; column++)
          minimumWidths[column] +
              (preferredWidths[column] - minimumWidths[column]) * scale,
      ];
      totalWidth = availableWidth;
    }

    final List<double> columnTops = <double>[0];
    for (final double width in columnWidths) {
      columnTops.add(columnTops.last + width);
    }

    final List<double> rowHeights = List<double>.filled(
      rowCount,
      minimumRowHeight,
    );
    for (int row = 0; row < rowCount; row++) {
      final TextStyle style = styleForRow(row);
      for (int column = 0; column < columnCount; column++) {
        final TableCell cell = table.cellAt(row, column);
        if (cell.hidden || table.isCovered(row, column) || cell.rowSpan > 1) {
          continue;
        }
        final int columnSpan = cell.colSpan.clamp(1, columnCount - column);
        final double width = _spanWidth(columnTops, column, columnSpan);
        rowHeights[row] = math.max(
          rowHeights[row],
          _measureCellHeight(
                cell.text,
                style,
                width - cellPadding.horizontal - cellTextWidthReserve,
                textScaler,
                textDirection,
              ) +
              cellPadding.vertical,
        );
      }
    }

    // 调用方按单元格实际排版回填的行高下限：预测量比实际排版矮时，以实际为准，
    // 避免文字上下被裁。
    if (rowHeightFloors.isNotEmpty) {
      for (int row = 0; row < rowCount; row++) {
        final double? floor = rowHeightFloors[row];
        if (floor != null && floor > rowHeights[row]) {
          rowHeights[row] = floor;
        }
      }
    }

    final List<double> rowTops = <double>[0];
    for (final double height in rowHeights) {
      rowTops.add(rowTops.last + height);
    }
    for (int row = 0; row < rowCount; row++) {
      final TextStyle style = styleForRow(row);
      for (int column = 0; column < columnCount; column++) {
        final TableCell cell = table.cellAt(row, column);
        if (cell.hidden || table.isCovered(row, column) || cell.rowSpan <= 1) {
          continue;
        }
        final int rowSpan = cell.rowSpan.clamp(1, rowCount - row);
        final int columnSpan = cell.colSpan.clamp(1, columnCount - column);
        final double width = _spanWidth(columnTops, column, columnSpan);
        final double needed =
            _measureCellHeight(
              cell.text,
              style,
              width - cellPadding.horizontal - cellTextWidthReserve,
              textScaler,
              textDirection,
            ) +
            cellPadding.vertical;
        double covered = 0;
        for (int index = row; index < row + rowSpan; index++) {
          covered += rowHeights[index];
        }
        if (needed > covered) {
          rowHeights[row] += needed - covered;
        }
      }
    }
    final List<double> finalRowTops = <double>[0];
    for (final double height in rowHeights) {
      finalRowTops.add(finalRowTops.last + height);
    }

    return NotemarkTableLayout._(
      columnWidths: List<double>.unmodifiable(columnWidths),
      rowHeights: List<double>.unmodifiable(rowHeights),
      columnTops: List<double>.unmodifiable(columnTops),
      rowTops: List<double>.unmodifiable(finalRowTops),
      totalWidth: totalWidth,
      totalHeight: finalRowTops.last,
      overflowsHorizontally: boundedWidth && totalWidth > availableWidth + 0.5,
    );
  }

  static void _growSpanToFit(
    List<double> widths,
    int start,
    int span,
    double required,
  ) {
    final int end = (start + span).clamp(start, widths.length);
    double current = 0;
    for (int index = start; index < end; index++) {
      current += widths[index];
    }
    if (required <= current || end <= start) {
      return;
    }
    final double delta = (required - current) / (end - start);
    for (int index = start; index < end; index++) {
      widths[index] += delta;
    }
  }

  static double _spanWidth(List<double> tops, int start, int span) =>
      tops[(start + span).clamp(start, tops.length - 1)] - tops[start];

  static double _measureMinimumWidth(
    String text,
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection, {
    required double cjkCharacterWidth,
  }) {
    if (text.isEmpty) {
      return 0;
    }
    double widest = 0;
    final List<int> word = <int>[];

    void measureWord() {
      if (word.isEmpty) return;
      widest = math.max(
        widest,
        _measureIntrinsicWidth(
          String.fromCharCodes(word),
          style,
          textScaler,
          textDirection,
        ),
      );
      word.clear();
    }

    for (final int rune in text.runes) {
      if (_isBreakableSpace(rune)) {
        measureWord();
        continue;
      }
      if (_isCjk(rune)) {
        measureWord();
        widest = math.max(widest, cjkCharacterWidth);
        continue;
      }
      word.add(rune);
    }
    measureWord();
    return widest;
  }

  static bool _isBreakableSpace(int rune) =>
      rune == 0x0009 ||
      rune == 0x000A ||
      rune == 0x000D ||
      rune == 0x0020 ||
      rune == 0x200B ||
      rune == 0x3000;

  static bool _isCjk(int rune) =>
      (rune >= 0x2E80 && rune <= 0x9FFF) ||
      (rune >= 0xAC00 && rune <= 0xD7AF) ||
      (rune >= 0xF900 && rune <= 0xFAFF) ||
      (rune >= 0xFE30 && rune <= 0xFE4F) ||
      (rune >= 0xFF01 && rune <= 0xFF60);

  static double _measureIntrinsicWidth(
    String text,
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    if (text.isEmpty) {
      return 0;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout();
    final double width = painter.maxIntrinsicWidth;
    painter.dispose();
    return width;
  }

  /// 可编辑单元格（TextField/EditableText）排版时会在可用宽度里额外留出的余量
  /// （光标宽 2 加间隔 1）。测行高时必须按“内容宽 - 该余量”量，否则在宽度卡线
  /// 处 TextPainter 会少算一行，而 TextField 实际多折一行，行高不够就把文字
  /// 上下裁掉。只读视图（Text）没有这项保留，传 0 即可。
  static const double textFieldCaretReserve = 3.0;

  static double _measureOneLineHeight(
    TextStyle style,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: 'Hg', style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final double height = painter.height;
    painter.dispose();
    return height;
  }

  static double _measureCellHeight(
    String text,
    TextStyle style,
    double width,
    TextScaler textScaler,
    TextDirection textDirection,
  ) {
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text.isEmpty ? ' ' : text, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      maxLines: null,
    )..layout(maxWidth: math.max(1, width));
    final double height = painter.height;
    painter.dispose();
    return height;
  }
}

/// 表格的横向溢出区。
///
/// 表格文字是可选内容，若直接放进 [Scrollable]，Flutter 会用滚动区的选区
/// 代理把各格合并成一个不可拆分单元，跨格字符选区会退化成整块选择。这里用
/// 一个固定视口平移内容，并自行绘制可拖动拇指：表格仍能参与外层统一选区，
/// 横向滚动也不必嵌套第二个选区容器。
class NotemarkTableOverflow extends StatefulWidget {
  const NotemarkTableOverflow({
    super.key,
    required this.viewportWidth,
    required this.contentWidth,
    required this.contentHeight,
    required this.child,
    this.dragHandleKey,
  });

  final double viewportWidth;
  final double contentWidth;
  final double contentHeight;
  final Widget child;
  final Key? dragHandleKey;

  @override
  State<NotemarkTableOverflow> createState() => NotemarkTableOverflowState();
}

class NotemarkTableOverflowState extends State<NotemarkTableOverflow> {
  double _offset = 0;
  bool _draggingThumb = false;

  @override
  void dispose() {
    if (_draggingThumb) NotemarkDragSession.endDrag();
    super.dispose();
  }

  double get offset => _offset;

  double get maxOffset =>
      math.max(0, widget.contentWidth - widget.viewportWidth);

  /// 横向滚动条占用的高度：内容溢出时才有，否则为 0。
  ///
  /// 调用方用它把「拇指所在的这条带」从文字命中里排掉：滚动条是画在内容之上
  /// 的装饰，不是正文，按在它上面拖动不该拖出正文选区。
  double get scrollbarBand => maxOffset > 0.5 ? AppScrollbar.gap : 0;

  /// 全局落点是否落在横向滚动条带上（含拇指左右两端的轨道）。
  ///
  /// 整条带都算：拇指只占其中一段，按在轨道上拖动也不该变成选字。
  bool hitTestsScrollbar(Offset globalPosition) {
    final double band = scrollbarBand;
    if (band <= 0) return false;
    final RenderObject? object = context.findRenderObject();
    if (object is! RenderBox || !object.attached || !object.hasSize) {
      return false;
    }
    final Offset origin = object.localToGlobal(Offset.zero);
    if (!origin.dx.isFinite || !origin.dy.isFinite) return false;
    final Offset local = object.globalToLocal(globalPosition);
    if (!local.dx.isFinite || !local.dy.isFinite) return false;
    return local.dx >= 0 &&
        local.dx <= object.size.width &&
        local.dy >= object.size.height - band &&
        local.dy <= object.size.height;
  }

  void jumpTo(double value) {
    final double next = value.clamp(0, maxOffset).toDouble();
    if (next == _offset || !mounted) return;
    setState(() => _offset = next);
  }

  /// 把全局矩形滚进当前视口；表格单元格获得焦点时用它跟随光标。
  void revealGlobalRect(Rect globalRect) {
    final RenderObject? object = context.findRenderObject();
    if (object is! RenderBox || !object.attached || !object.hasSize) return;
    final Rect viewport = object.localToGlobal(Offset.zero) & object.size;
    if (globalRect.left < viewport.left) {
      jumpTo(_offset - (viewport.left - globalRect.left));
    } else if (globalRect.right > viewport.right) {
      jumpTo(_offset + (globalRect.right - viewport.right));
    }
  }

  void _scrollBy(double delta) => jumpTo(_offset + delta);

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || maxOffset <= 0) return;
    final Offset scrollDelta = event.scrollDelta;
    final bool horizontalIntent =
        HardwareKeyboard.instance.isShiftPressed ||
        scrollDelta.dx.abs() > scrollDelta.dy.abs();
    if (!horizontalIntent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent _,
    ) {
      final double delta = scrollDelta.dx.abs() > 0
          ? scrollDelta.dx
          : scrollDelta.dy;
      _scrollBy(delta);
    });
  }

  @override
  Widget build(BuildContext context) {
    final double contentWidth = math.max(
      widget.viewportWidth,
      widget.contentWidth,
    );
    final double effectiveOffset = _offset.clamp(0, maxOffset).toDouble();
    if (effectiveOffset != _offset) {
      _offset = effectiveOffset;
    }
    final bool overflows = maxOffset > 0.5;
    final double scrollbarBand = this.scrollbarBand;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: _handlePointerSignal,
      child: SizedBox(
        width: widget.viewportWidth,
        height: widget.contentHeight + scrollbarBand,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            SizedBox(
              height: widget.contentHeight,
              child: ClipRect(
                child: Transform.translate(
                  offset: Offset(-effectiveOffset, 0),
                  child: OverflowBox(
                    alignment: Alignment.topLeft,
                    minWidth: contentWidth,
                    maxWidth: contentWidth,
                    minHeight: widget.contentHeight,
                    maxHeight: widget.contentHeight,
                    child: widget.child,
                  ),
                ),
              ),
            ),
            if (overflows)
              SizedBox(
                height: scrollbarBand,
                child: _HorizontalTableThumb(
                  viewportWidth: widget.viewportWidth,
                  contentWidth: contentWidth,
                  offset: effectiveOffset,
                  dragging: _draggingThumb,
                  dragHandleKey: widget.dragHandleKey,
                  onDragStart: () {
                    if (_draggingThumb) return;
                    setState(() => _draggingThumb = true);
                    NotemarkDragSession.beginDrag();
                  },
                  onDragUpdate: (double delta, double travel) {
                    final double next =
                        _offset + delta * maxOffset / math.max(1, travel);
                    jumpTo(next);
                  },
                  onDragEnd: () {
                    if (!_draggingThumb) return;
                    setState(() => _draggingThumb = false);
                    NotemarkDragSession.endDrag();
                  },
                ),
              )
            else
              SizedBox(height: scrollbarBand),
          ],
        ),
      ),
    );
  }
}

class _HorizontalTableThumb extends StatelessWidget {
  const _HorizontalTableThumb({
    required this.viewportWidth,
    required this.contentWidth,
    required this.offset,
    required this.dragging,
    required this.dragHandleKey,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final double viewportWidth;
  final double contentWidth;
  final double offset;
  final bool dragging;
  final Key? dragHandleKey;
  final VoidCallback onDragStart;
  final void Function(double delta, double travel) onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) => NotemarkHorizontalThumb(
    viewportWidth: viewportWidth,
    contentWidth: contentWidth,
    offset: offset,
    dragging: dragging,
    dragHandleKey: dragHandleKey,
    onDragStart: onDragStart,
    onDragUpdate: onDragUpdate,
    onDragEnd: onDragEnd,
  );
}

/// 贴边横向拇指：内容宽度超过视口时按比例给出可拖动的拇指。
///
/// 表格与代码块的横向溢出区共用这一份：拇指的尺寸、贴边位置、拖动换算与
/// 光标都在这里，调用方只提供宽度、偏移与回调。
class NotemarkHorizontalThumb extends StatelessWidget {
  const NotemarkHorizontalThumb({
    super.key,
    required this.viewportWidth,
    required this.contentWidth,
    required this.offset,
    required this.dragging,
    required this.dragHandleKey,
    required this.onDragStart,
    required this.onDragUpdate,
    required this.onDragEnd,
  });

  final double viewportWidth;
  final double contentWidth;
  final double offset;
  final bool dragging;
  final Key? dragHandleKey;
  final VoidCallback onDragStart;
  final void Function(double delta, double travel) onDragUpdate;
  final VoidCallback onDragEnd;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = math.max(1, constraints.maxWidth);
        final double thumbWidth = math
            .max(32, width * width / math.max(width, contentWidth))
            .clamp(32, width)
            .toDouble();
        final double travel = math.max(0, width - thumbWidth);
        final double maxOffset = math.max(0, contentWidth - viewportWidth);
        final double left = maxOffset <= 0
            ? 0
            : travel * (offset / maxOffset).clamp(0, 1);
        final Color thumbColor = Theme.of(context).colorScheme.onSurfaceVariant
            .withValues(alpha: dragging ? 0.72 : 0.42);
        return Stack(
          children: <Widget>[
            Positioned(
              left: left,
              top: math.max(
                0,
                (constraints.maxHeight - AppScrollbar.thickness) / 2,
              ),
              width: thumbWidth,
              height: AppScrollbar.thickness,
              // 悬停区与拖拽会话共用：拖动中光标回落，不因划过的位置变化。
              child: NotemarkHoverRegion(
                cursor: dragging
                    ? SystemMouseCursors.grabbing
                    : SystemMouseCursors.grab,
                child: GestureDetector(
                  key: dragHandleKey,
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragStart: (_) => onDragStart(),
                  onHorizontalDragUpdate: (DragUpdateDetails details) =>
                      onDragUpdate(details.delta.dx, travel),
                  onHorizontalDragEnd: (_) => onDragEnd(),
                  onHorizontalDragCancel: onDragEnd,
                  child: Container(
                    decoration: BoxDecoration(
                      color: thumbColor,
                      borderRadius: const BorderRadius.all(AppScrollbar.radius),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
