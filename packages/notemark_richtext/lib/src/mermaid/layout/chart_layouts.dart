import '../render/render_budget.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../config/responsive_config.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import 'layout_utils.dart';

class PieChartLayout {
  PieChartLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(PieChartDiagram diagram) {
    final double titleHeight = diagram.title == null ? 0 : 28;
    const double margin = 24;
    final double radius = math.min(110, math.max(72, maxWidth / 4));
    final Offset center = Offset(
      margin + radius,
      margin + titleHeight + radius,
    );
    final double total = diagram.slices.fold<double>(
      0,
      (double sum, PieSlice slice) => sum + slice.value,
    );
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }
    final Rect pieRect = Rect.fromCircle(center: center, radius: radius);
    double start = -math.pi / 2;
    for (int i = 0; i < diagram.slices.length; i++) {
      MermaidRenderBudget.check();
      final PieSlice slice = diagram.slices[i];
      final double sweep = total <= 0 ? 0 : slice.value / total * math.pi * 2;
      final Color color = style.paletteAt(i);
      elements.add(
        SceneArc(
          rect: pieRect,
          startAngle: start,
          sweepAngle: sweep,
          fill: color,
          stroke: style.background,
          strokeWidth: 1.5,
        ),
      );
      final double mid = start + sweep / 2;
      final double percent = total <= 0 ? 0 : slice.value / total * 100;
      final String label = '${percent.toStringAsFixed(1)}%';
      final Size labelSize = LayoutText.measure(label, style.smallStyle);
      final Offset labelCenter =
          center +
          Offset(math.cos(mid) * (radius + 16), math.sin(mid) * (radius + 16));
      elements.add(
        SceneText(
          text: label,
          offset: Offset(
            labelCenter.dx - labelSize.width / 2,
            labelCenter.dy - labelSize.height / 2,
          ),
          style: style.smallStyle,
        ),
      );
      start += sweep;
    }

    double legendX = center.dx + radius + 30;
    double legendY = center.dy - radius;
    for (int i = 0; i < diagram.slices.length; i++) {
      MermaidRenderBudget.check();
      final PieSlice slice = diagram.slices[i];
      elements.add(
        SceneRect(
          rect: Rect.fromLTWH(legendX, legendY + 4, 12, 12),
          radius: 3,
          fill: style.paletteAt(i),
        ),
      );
      final String value = diagram.showData
          ? '${slice.label}  ${slice.value}'
          : slice.label;
      elements.add(
        LayoutText.at(Offset(legendX + 20, legendY), value, style.labelStyle),
      );
      legendY += 24;
    }

    final double legendWidth = diagram.slices.isEmpty
        ? 0
        : diagram.slices
              .map(
                (PieSlice slice) =>
                    LayoutText.measure(slice.label, style.labelStyle).width,
              )
              .reduce(math.max);
    final double width = math.max(
      center.dx + radius + 30 + legendWidth + 24,
      260,
    );
    final double height = math.max(
      center.dy + radius + margin,
      legendY + margin,
    );
    return MermaidScene(size: Size(width, height), elements: elements);
  }
}

class RadarLayout {
  RadarLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(RadarDiagram diagram) {
    final int count = diagram.axes.length;
    if (count < 3) {
      return const MermaidScene(
        size: Size(220, 120),
        elements: <MermaidSceneElement>[],
      );
    }
    final double titleHeight = diagram.title == null ? 0 : 28;
    const double margin = 24;
    final double radius = math.min(130, math.max(80, maxWidth / 3.2));
    final Offset center = Offset(
      margin + radius + 30,
      margin + titleHeight + radius + 18,
    );
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }

    List<Offset> pointsFor(double scale) {
      return <Offset>[
        for (int i = 0; i < count; i++)
          Offset(
            center.dx +
                math.cos(-math.pi / 2 + 2 * math.pi * i / count) *
                    radius *
                    scale,
            center.dy +
                math.sin(-math.pi / 2 + 2 * math.pi * i / count) *
                    radius *
                    scale,
          ),
      ];
    }

    for (int level = 1; level <= 4; level++) {
      MermaidRenderBudget.check();
      elements.add(
        ScenePath(
          points: pointsFor(level / 4),
          closed: true,
          stroke: style.outline.withValues(alpha: 0.6),
          strokeWidth: 0.8,
        ),
      );
    }
    final List<Offset> outer = pointsFor(1);
    for (int i = 0; i < count; i++) {
      MermaidRenderBudget.check();
      elements.add(
        SceneLine(
          start: center,
          end: outer[i],
          stroke: style.outline,
          strokeWidth: 0.8,
        ),
      );
      final String label = diagram.axes[i].label;
      final Size size = LayoutText.measure(label, style.smallStyle);
      final Offset direction = outer[i] - center;
      final double length = direction.distance;
      final Offset unit = length == 0 ? Offset.zero : direction / length;
      final Offset labelCenter = outer[i] + unit * 18;
      elements.add(
        SceneText(
          text: label,
          offset: Offset(
            labelCenter.dx - size.width / 2,
            labelCenter.dy - size.height / 2,
          ),
          style: style.smallStyle,
        ),
      );
    }

    for (final RadarCurve curve in diagram.curves) {
      MermaidRenderBudget.check();
      final Color color = style.paletteAt(curve.colorIndex + 1);
      final List<Offset> points = <Offset>[
        for (int i = 0; i < count; i++)
          Offset(
            center.dx +
                math.cos(-math.pi / 2 + 2 * math.pi * i / count) *
                    radius *
                    ((i < curve.values.length ? curve.values[i] : 0) /
                            diagram.axes[i].max)
                        .clamp(0, 1),
            center.dy +
                math.sin(-math.pi / 2 + 2 * math.pi * i / count) *
                    radius *
                    ((i < curve.values.length ? curve.values[i] : 0) /
                            diagram.axes[i].max)
                        .clamp(0, 1),
          ),
      ];
      elements.add(
        ScenePath(
          points: points,
          closed: true,
          fill: color.withValues(alpha: 0.2),
          stroke: color,
          strokeWidth: 1.8,
        ),
      );
    }

    double legendY = center.dy + radius + 30;
    for (int i = 0; i < diagram.curves.length; i++) {
      MermaidRenderBudget.check();
      elements.add(
        SceneRect(
          rect: Rect.fromLTWH(margin, legendY + 3, 10, 10),
          fill: style.paletteAt(diagram.curves[i].colorIndex + 1),
        ),
      );
      elements.add(
        LayoutText.at(
          Offset(margin + 16, legendY),
          diagram.curves[i].name,
          style.smallStyle,
        ),
      );
      legendY += 20;
    }

    final double width = center.dx + radius + 100;
    final double height = math.max(center.dy + radius + 40, legendY + margin);
    return MermaidScene(size: Size(width, height), elements: elements);
  }
}

class GanttLayout {
  GanttLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(GanttDiagram diagram) {
    final List<GanttTask> tasks = <GanttTask>[...diagram.tasks]
      ..sort((GanttTask a, GanttTask b) {
        final int bySection = a.section.compareTo(b.section);
        return bySection != 0 ? bySection : a.start.compareTo(b.start);
      });
    DateTime min = tasks.first.start;
    DateTime max = tasks.first.end;
    for (final GanttTask task in tasks) {
      MermaidRenderBudget.check();
      if (task.start.isBefore(min)) {
        min = task.start;
      }
      if (task.end.isAfter(max)) {
        max = task.end;
      }
    }
    if (!max.isAfter(min)) {
      max = min.add(const Duration(days: 1));
    }
    final int days = math.max(1, max.difference(min).inDays + 1);
    const double margin = 24;
    const double leftWidth = 170;
    const double titleHeight = 30;
    final double chartWidth = math.max(
      420,
      math.min(maxWidth - leftWidth - margin * 2, 860),
    );
    final double dayWidth = chartWidth / days;
    final double top = margin + titleHeight + 26;

    final Map<String, List<GanttTask>> sections = <String, List<GanttTask>>{};
    for (final GanttTask task in tasks) {
      MermaidRenderBudget.check();
      sections
          .putIfAbsent(
            task.section.isEmpty ? '任务' : task.section,
            () => <GanttTask>[],
          )
          .add(task);
    }

    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }

    final int step = math.max(1, days ~/ 8);
    for (int day = 0; day <= days; day += step) {
      MermaidRenderBudget.check();
      final double x = leftWidth + margin + day * dayWidth;
      elements.add(
        SceneLine(
          start: Offset(x, top),
          end: Offset(x, top + sections.length * 24 + tasks.length * 30 + 20),
          stroke: style.outline.withValues(alpha: 0.4),
          strokeWidth: 0.7,
        ),
      );
      final DateTime date = min.add(Duration(days: day));
      final String label =
          '${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
      elements.add(
        LayoutText.at(Offset(x + 2, top - 20), label, style.smallStyle),
      );
    }

    double y = top;
    for (final MapEntry<String, List<GanttTask>> section in sections.entries) {
      MermaidRenderBudget.check();
      elements.add(
        LayoutText.at(
          Offset(margin, y + 4),
          section.key,
          style.labelStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
      elements.add(
        SceneRect(
          rect: Rect.fromLTRB(
            margin,
            y,
            leftWidth + margin + chartWidth,
            y + 24,
          ),
          fill: style.surfaceAlt.withValues(alpha: 0.35),
        ),
      );
      y += 24;
      for (final GanttTask task in section.value) {
        MermaidRenderBudget.check();
        final bool done = task.status == GanttStatus.done;
        final bool active = task.status == GanttStatus.active;
        final bool crit = task.status == GanttStatus.crit;
        final Color color = done
            ? style.paletteAt(4)
            : active
            ? style.paletteAt(0)
            : crit
            ? style.paletteAt(5)
            : style.paletteAt(2);
        final double startDays = task.start.difference(min).inDays.toDouble();
        final double durationDays = math.max(
          1,
          task.end.difference(task.start).inDays.toDouble(),
        );
        final double barX = leftWidth + margin + startDays * dayWidth;
        final double barWidth = math.max(4, durationDays * dayWidth);
        elements.add(
          LayoutText.at(Offset(margin, y + 6), task.name, style.smallStyle),
        );
        if (task.milestone) {
          final Offset center = Offset(barX + 5, y + 15);
          elements.add(
            ScenePath(
              points: <Offset>[
                center + const Offset(0, -7),
                center + const Offset(7, 0),
                center + const Offset(0, 7),
                center + const Offset(-7, 0),
              ],
              closed: true,
              fill: color,
              stroke: color,
            ),
          );
        } else {
          elements.add(
            SceneRect(
              rect: Rect.fromLTWH(barX, y + 8, barWidth, 14),
              radius: 4,
              fill: color.withValues(alpha: 0.85),
              stroke: color,
              strokeWidth: 0.8,
            ),
          );
          if (barWidth > 44) {
            elements.add(
              SceneText(
                text: task.name,
                offset: Offset(barX + 6, y + 9),
                style: style.smallStyle.copyWith(
                  color: Colors.white,
                  fontSize: 10,
                ),
                maxWidth: barWidth - 10,
              ),
            );
          }
        }
        y += 30;
      }
    }

    // 今日线
    final DateTime now = DateTime.now();
    if (!now.isBefore(min) && now.isBefore(max.add(const Duration(days: 1)))) {
      final double x =
          leftWidth + margin + now.difference(min).inDays * dayWidth;
      elements.add(
        SceneLine(
          start: Offset(x, top),
          end: Offset(x, y),
          stroke: style.paletteAt(5),
          strokeWidth: 1.2,
        ),
      );
    }

    final double width = leftWidth + margin * 2 + chartWidth;
    final double height = y + margin;
    return MermaidScene(size: Size(width, height), elements: elements);
  }
}

class KanbanLayout {
  KanbanLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(KanbanDiagram diagram) {
    const double margin = 24;
    const double columnWidth = 204;
    const double gap = 16;
    const double titleHeight = 30;
    final int maxCards = diagram.columns.fold<int>(
      0,
      (int max, KanbanColumn column) => math.max(max, column.cards.length),
    );
    final double width =
        margin * 2 +
        diagram.columns.length * columnWidth +
        (diagram.columns.length - 1) * gap;
    final double height = margin * 2 + titleHeight + 36 + maxCards * 62;
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }
    double x = margin;
    for (int i = 0; i < diagram.columns.length; i++) {
      MermaidRenderBudget.check();
      final KanbanColumn column = diagram.columns[i];
      final Color color = style.paletteAt(i);
      elements.add(
        SceneRect(
          rect: Rect.fromLTWH(
            x,
            margin + titleHeight,
            columnWidth,
            height - margin * 2 - titleHeight,
          ),
          radius: 8,
          fill: style.surfaceAlt.withValues(alpha: 0.45),
          stroke: style.outline,
        ),
      );
      elements.add(
        SceneRect(
          rect: Rect.fromLTWH(x, margin + titleHeight, columnWidth, 30),
          radius: 8,
          fill: color.withValues(alpha: 0.2),
        ),
      );
      elements.add(
        SceneText(
          text: '${column.title}  (${column.cards.length})',
          offset: Offset(x + 10, margin + titleHeight + 7),
          style: style.labelStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
      double y = margin + titleHeight + 38;
      for (final KanbanCard card in column.cards) {
        MermaidRenderBudget.check();
        final Size size = LayoutText.measure(
          card.text,
          style.smallStyle,
          maxWidth: columnWidth - 26,
        );
        final Rect rect = Rect.fromLTWH(
          x + 8,
          y,
          columnWidth - 16,
          math.max(46, size.height + 20),
        );
        elements.add(
          SceneRect(
            rect: rect,
            radius: 6,
            fill: style.surface,
            stroke: style.outline,
            strokeWidth: 0.8,
          ),
        );
        elements.add(
          LayoutText.centeredIn(rect, card.text, style.smallStyle, padding: 8),
        );
        y += rect.height + 8;
      }
      x += columnWidth + gap;
    }
    return MermaidScene(size: Size(width, height), elements: elements);
  }
}

class TimelineLayout {
  TimelineLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(TimelineDiagram diagram) {
    const double margin = 24;
    const double lineX = 150;
    const double titleHeight = 30;
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }
    double y = margin + titleHeight;
    double bottom = y;
    for (int s = 0; s < diagram.sections.length; s++) {
      MermaidRenderBudget.check();
      final TimelineSection section = diagram.sections[s];
      final Color color = style.paletteAt(s);
      elements.add(
        LayoutText.at(
          Offset(margin, y + 4),
          section.title,
          style.labelStyle.copyWith(fontWeight: FontWeight.w700),
        ),
      );
      y += 28;
      for (final TimelineEvent event in section.events) {
        MermaidRenderBudget.check();
        final Size textSize = LayoutText.measure(
          event.text,
          style.labelStyle,
          maxWidth: 360,
        );
        final Rect rect = Rect.fromLTWH(
          lineX + 22,
          y,
          390,
          math.max(38, textSize.height + 18),
        );
        elements.add(
          SceneRect(
            rect: rect,
            radius: 6,
            fill: style.surfaceAlt.withValues(alpha: 0.5),
            stroke: color,
            strokeWidth: 1,
          ),
        );
        elements.add(LayoutText.centeredIn(rect, event.text, style.labelStyle));
        elements.add(
          SceneText(
            text: event.period,
            offset: Offset(margin, y + 10),
            style: style.smallStyle.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
            maxWidth: lineX - margin - 20,
            textAlign: TextAlign.right,
          ),
        );
        elements.add(
          SceneEllipse(
            rect: Rect.fromCenter(
              center: Offset(lineX, y + rect.height / 2),
              width: 10,
              height: 10,
            ),
            fill: color,
          ),
        );
        y += rect.height + 12;
        bottom = y;
      }
      y += 8;
    }
    elements.add(
      SceneLine(
        start: Offset(lineX, margin + titleHeight),
        end: Offset(lineX, bottom),
        stroke: style.outline,
        strokeWidth: 1.4,
      ),
    );
    return MermaidScene(
      size: Size(math.max(430, math.min(maxWidth, 620)), bottom + margin),
      elements: elements,
    );
  }
}

class XYChartLayout {
  XYChartLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(XYChartDiagram diagram) {
    const double margin = 24;
    const double top = 54;
    const double left = 64;
    const double right = 30;
    const double bottom = 42;
    const double titleHeight = 28;
    final double plotWidth = math.max(
      240,
      math.min(maxWidth - left - right - margin * 2, 560),
    );
    const double plotHeight = 250;
    final double width = margin * 2 + left + plotWidth + right;
    final double height = margin * 2 + titleHeight + top + plotHeight + bottom;
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 6), diagram.title!, style.titleStyle),
      );
    }
    final double plotLeft = margin + left;
    final double plotTop = margin + titleHeight + top;
    final double plotRight = plotLeft + plotWidth;
    final double plotBottom = plotTop + plotHeight;
    final double range = math.max(0.0001, diagram.yMax - diagram.yMin);

    // 网格与 Y 轴刻度
    for (int i = 0; i <= 4; i++) {
      MermaidRenderBudget.check();
      final double value = diagram.yMin + range * i / 4;
      final double y = plotBottom - plotHeight * i / 4;
      elements.add(
        SceneLine(
          start: Offset(plotLeft, y),
          end: Offset(plotRight, y),
          stroke: style.outline.withValues(alpha: 0.35),
          strokeWidth: 0.6,
        ),
      );
      final String label = value.abs() >= 100
          ? value.toStringAsFixed(0)
          : value.toStringAsFixed(1);
      elements.add(
        SceneText(
          text: label,
          offset: Offset(margin + left - 10, y - 7),
          style: style.smallStyle,
          maxWidth: left - 12,
          textAlign: TextAlign.right,
        ),
      );
    }
    elements.add(
      SceneLine(
        start: Offset(plotLeft, plotBottom),
        end: Offset(plotRight, plotBottom),
        stroke: style.outline,
        strokeWidth: 1,
      ),
    );
    elements.add(
      SceneLine(
        start: Offset(plotLeft, plotTop),
        end: Offset(plotLeft, plotBottom),
        stroke: style.outline,
        strokeWidth: 1,
      ),
    );

    final int categoryCount = math.max(1, diagram.categories.length);
    final double slot = plotWidth / categoryCount;
    for (int i = 0; i < categoryCount; i++) {
      MermaidRenderBudget.check();
      final double x = plotLeft + slot * (i + 0.5);
      final Size size = LayoutText.measure(
        diagram.categories[i],
        style.smallStyle,
        maxWidth: slot - 4,
      );
      elements.add(
        SceneText(
          text: diagram.categories[i],
          offset: Offset(x - size.width / 2, plotBottom + 8),
          style: style.smallStyle,
          maxWidth: slot - 4,
          textAlign: TextAlign.center,
        ),
      );
    }

    final List<XYSeries> bars = diagram.series
        .where((XYSeries s) => s.isBar)
        .toList();
    final int barCount = math.max(1, bars.length);
    for (int b = 0; b < bars.length; b++) {
      MermaidRenderBudget.check();
      final XYSeries series = bars[b];
      final Color color = style.paletteAt(series.colorIndex);
      final double barWidth = slot / (barCount + 1) * 0.72;
      for (int i = 0; i < series.values.length && i < categoryCount; i++) {
        MermaidRenderBudget.check();
        final double value = series.values[i];
        final double normalized = ((value - diagram.yMin) / range).clamp(0, 1);
        final double h = plotHeight * normalized;
        final double x =
            plotLeft + slot * i + slot * (b + 0.5) / (barCount + 1);
        elements.add(
          SceneRect(
            rect: Rect.fromLTWH(x - barWidth / 2, plotBottom - h, barWidth, h),
            radius: 2,
            fill: color.withValues(alpha: 0.8),
            stroke: color,
            strokeWidth: 0.6,
          ),
        );
      }
    }

    for (final XYSeries series in diagram.series.where(
      (XYSeries s) => !s.isBar,
    )) {
      MermaidRenderBudget.check();
      final Color color = style.paletteAt(series.colorIndex);
      final List<Offset> points = <Offset>[];
      for (int i = 0; i < series.values.length && i < categoryCount; i++) {
        MermaidRenderBudget.check();
        final double normalized = ((series.values[i] - diagram.yMin) / range)
            .clamp(0, 1);
        points.add(
          Offset(
            plotLeft + slot * (i + 0.5),
            plotBottom - plotHeight * normalized,
          ),
        );
      }
      elements.add(ScenePath(points: points, stroke: color, strokeWidth: 2.2));
      for (final Offset point in points) {
        MermaidRenderBudget.check();
        elements.add(
          SceneEllipse(
            rect: Rect.fromCenter(center: point, width: 5, height: 5),
            fill: color,
          ),
        );
      }
    }

    // 图例
    double legendX = plotLeft;
    for (int i = 0; i < diagram.series.length; i++) {
      MermaidRenderBudget.check();
      final XYSeries series = diagram.series[i];
      elements.add(
        SceneRect(
          rect: Rect.fromLTWH(legendX, plotTop - 24, 10, 10),
          fill: style.paletteAt(series.colorIndex),
          radius: 2,
        ),
      );
      elements.add(
        LayoutText.at(
          Offset(legendX + 14, plotTop - 26),
          series.name,
          style.smallStyle,
        ),
      );
      legendX += 54;
    }
    if (diagram.yLabel != null) {
      elements.add(
        LayoutText.at(
          Offset(margin, plotTop - 22),
          diagram.yLabel!,
          style.smallStyle,
        ),
      );
    }

    return MermaidScene(size: Size(width, height), elements: elements);
  }
}
