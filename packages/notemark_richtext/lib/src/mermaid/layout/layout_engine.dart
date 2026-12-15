import 'package:material_ui/material_ui.dart' show Size;

import '../config/responsive_config.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import 'chart_layouts.dart';
import 'flowchart_layout.dart';
import 'mindmap_layout.dart';
import 'sequence_layout.dart';

/// 布局策略分派：把图表模型转换为可绘制场景。
class MermaidLayoutEngine {
  const MermaidLayoutEngine();

  MermaidScene layout(
    MermaidChartModel diagram, {
    required MermaidStyleConfig style,
    required double maxWidth,
  }) {
    final double width = maxWidth <= 0 ? 800 : maxWidth;
    return switch (diagram) {
      FlowchartDiagram() => FlowchartLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      SequenceDiagram() => SequenceLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      GanttDiagram() => GanttLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      KanbanDiagram() => KanbanLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      MindmapDiagram() => MindmapLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      PieChartDiagram() => PieChartLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      RadarDiagram() => RadarLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      TimelineDiagram() => TimelineLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      XYChartDiagram() => XYChartLayout(
        style: style,
        maxWidth: width,
      ).layout(diagram),
      _ => const MermaidScene(
        size: Size(200, 80),
        elements: <MermaidSceneElement>[],
      ),
    };
  }
}
