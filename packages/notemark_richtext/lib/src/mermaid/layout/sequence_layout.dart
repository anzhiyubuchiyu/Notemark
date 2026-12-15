import '../render/render_budget.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../config/responsive_config.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import 'layout_utils.dart';

/// 时序图布局：参与者列 + 消息行 + 嵌套块框。
class SequenceLayout {
  SequenceLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(SequenceDiagram diagram) {
    final List<SequenceParticipant> participants = diagram.participants;
    if (participants.isEmpty) {
      return const MermaidScene(
        size: Size(240, 80),
        elements: <MermaidSceneElement>[],
      );
    }
    final double margin = 24;
    final double titleHeight = diagram.title == null ? 0 : 30;
    final Map<String, double> widths = <String, double>{};
    for (final SequenceParticipant participant in participants) {
      MermaidRenderBudget.check();
      final Size size = LayoutText.measure(participant.label, style.labelStyle);
      widths[participant.id] = math.max(112, size.width + 28);
    }
    final double gap = 40;
    final Map<String, double> centers = <String, double>{};
    double x = margin;
    for (final SequenceParticipant participant in participants) {
      MermaidRenderBudget.check();
      final double width = widths[participant.id]!;
      centers[participant.id] = x + width / 2;
      x += width + gap;
    }
    final double width = x - gap + margin;

    final double headerTop = margin + titleHeight;
    const double headerHeight = 36;
    final double headerBottom = headerTop + headerHeight;

    // 行位置
    final List<_SequenceItem> items = <_SequenceItem>[
      for (final SequenceMessage message in diagram.messages)
        _SequenceItem(message: message, order: message.order),
      for (final SequenceNote note in diagram.notes)
        _SequenceItem(note: note, order: note.order),
    ]..sort((_SequenceItem a, _SequenceItem b) => a.order.compareTo(b.order));
    double y = headerBottom + 30;
    final Map<int, double> orderY = <int, double>{};
    for (final _SequenceItem item in items) {
      MermaidRenderBudget.check();
      orderY[item.order] = y;
      y += item.note != null ? 48 : 40;
    }
    final double height = y + 16;

    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 8), diagram.title!, style.titleStyle),
      );
    }

    // 块框（背景）
    for (final SequenceBlock block in diagram.blocks) {
      MermaidRenderBudget.check();
      final double top = (orderY[block.startOrder] ?? headerBottom + 40) - 22;
      final double bottom = (orderY[block.endOrder] ?? y) + 14;
      final Rect rect = Rect.fromLTRB(
        margin + 6,
        top,
        width - margin - 6,
        bottom,
      );
      elements.add(
        SceneRect(
          rect: rect,
          radius: 4,
          fill: style.paletteAt(0).withValues(alpha: 0.05),
          stroke: style.outline,
          strokeWidth: 1,
        ),
      );
      final String label = block.label.isEmpty
          ? block.kind
          : '${block.kind} ${block.label}';
      elements.add(
        LayoutText.at(
          rect.topLeft + const Offset(8, 4),
          label,
          style.smallStyle,
        ),
      );
    }

    // 生命线
    for (final SequenceParticipant participant in participants) {
      MermaidRenderBudget.check();
      final double cx = centers[participant.id]!;
      elements.add(
        SceneLine(
          start: Offset(cx, headerBottom),
          end: Offset(cx, height - 10),
          stroke: style.outline,
          strokeWidth: 1,
          dashed: true,
        ),
      );
    }

    // 参与者头部
    for (final SequenceParticipant participant in participants) {
      MermaidRenderBudget.check();
      final double cx = centers[participant.id]!;
      final double w = widths[participant.id]!;
      final Rect rect = Rect.fromLTWH(cx - w / 2, headerTop, w, headerHeight);
      elements.add(
        SceneRect(
          rect: rect,
          radius: 5,
          fill: style.surfaceAlt,
          stroke: style.outline,
          strokeWidth: 1.2,
        ),
      );
      if (participant.isActor) {
        elements.add(
          SceneEllipse(
            rect: Rect.fromCenter(
              center: Offset(cx, headerTop - 8),
              width: 12,
              height: 12,
            ),
            fill: style.primary,
          ),
        );
      }
      elements.add(
        LayoutText.centeredIn(rect, participant.label, style.labelStyle),
      );
    }

    // 消息与注释
    for (final _SequenceItem item in items) {
      MermaidRenderBudget.check();
      final double rowY = orderY[item.order]!;
      final SequenceMessage? message = item.message;
      if (message != null) {
        _paintMessage(elements, message, centers, rowY);
      }
      final SequenceNote? note = item.note;
      if (note != null) {
        _paintNote(elements, note, centers, rowY);
      }
    }

    return MermaidScene(size: Size(width, height), elements: elements);
  }

  void _paintMessage(
    List<MermaidSceneElement> elements,
    SequenceMessage message,
    Map<String, double> centers,
    double y,
  ) {
    final double? from = centers[message.from];
    final double? to = centers[message.to];
    if (from == null || to == null) {
      return;
    }
    final bool dashed =
        message.kind == SequenceMessageKind.dashedArrow ||
        message.kind == SequenceMessageKind.dashedLine;
    final bool arrow =
        message.kind == SequenceMessageKind.solidArrow ||
        message.kind == SequenceMessageKind.dashedArrow;

    if (message.from == message.to) {
      final List<Offset> loop = <Offset>[
        Offset(from + 4, y - 10),
        Offset(from + 48, y - 10),
        Offset(from + 48, y + 10),
        Offset(from + 4, y + 10),
      ];
      elements.add(
        ScenePath(
          points: loop,
          stroke: style.outline,
          strokeWidth: 1.3,
          dashed: dashed,
          arrowEnd: arrow,
        ),
      );
      final Offset labelOffset = Offset(from + 54, y - 9);
      elements.add(LayoutText.at(labelOffset, message.text, style.smallStyle));
      return;
    }

    elements.add(
      SceneLine(
        start: Offset(from, y),
        end: Offset(to, y),
        stroke: style.outline,
        strokeWidth: 1.3,
        dashed: dashed,
        arrowEnd: arrow,
      ),
    );
    if (message.kind == SequenceMessageKind.cross) {
      const double size = 5;
      elements.add(
        SceneLine(
          start: Offset(to - size, y - size),
          end: Offset(to + size, y + size),
          stroke: style.outline,
        ),
      );
      elements.add(
        SceneLine(
          start: Offset(to - size, y + size),
          end: Offset(to + size, y - size),
          stroke: style.outline,
        ),
      );
    } else if (message.kind == SequenceMessageKind.open) {
      const double size = 6;
      final double direction = to >= from ? -1 : 1;
      elements.add(
        SceneLine(
          start: Offset(to, y),
          end: Offset(to + direction * size, y - size),
          stroke: style.outline,
        ),
      );
      elements.add(
        SceneLine(
          start: Offset(to, y),
          end: Offset(to + direction * size, y + size),
          stroke: style.outline,
        ),
      );
    }
    if (message.text.isNotEmpty) {
      final Offset middle = Offset((from + to) / 2, y - 10);
      final double textWidth = math.min((to - from).abs() - 12, 240);
      final Size size = LayoutText.measure(
        message.text,
        style.smallStyle,
        maxWidth: math.max(40, textWidth),
      );
      final Rect rect = Rect.fromCenter(
        center: middle,
        width: size.width + 8,
        height: size.height + 2,
      );
      elements.add(
        SceneText(
          text: message.text,
          offset: Offset(
            rect.center.dx - size.width / 2,
            rect.center.dy - size.height / 2,
          ),
          style: style.smallStyle,
          maxWidth: rect.width,
          textAlign: TextAlign.center,
        ),
      );
    }
  }

  void _paintNote(
    List<MermaidSceneElement> elements,
    SequenceNote note,
    Map<String, double> centers,
    double y,
  ) {
    final double? center = centers[note.participantId];
    if (center == null) {
      return;
    }
    const double width = 188;
    final double left = note.position == 'left'
        ? center - width - 26
        : note.position == 'right'
        ? center + 26
        : center - width / 2;
    final Rect rect = Rect.fromLTWH(left, y - 18, width, 38);
    elements.add(
      SceneRect(
        rect: rect,
        radius: 4,
        fill: style.paletteAt(4).withValues(alpha: style.dark ? 0.22 : 0.12),
        stroke: style.paletteAt(4).withValues(alpha: 0.6),
        strokeWidth: 1,
      ),
    );
    elements.add(
      LayoutText.centeredIn(rect, note.text, style.smallStyle, padding: 6),
    );
  }
}

class _SequenceItem {
  _SequenceItem({required this.order, this.message, this.note});

  final int order;
  final SequenceMessage? message;
  final SequenceNote? note;
}
