import 'package:material_ui/material_ui.dart';

/// 支持的 Mermaid 图表类型。
enum MermaidChartType {
  flowchart,
  sequence,
  gantt,
  kanban,
  mindmap,
  pie,
  radar,
  timeline,
  xyChart,
  unknown,
}

/// 图表基类。
abstract class MermaidChartModel {
  const MermaidChartModel({required this.type, this.title});

  final MermaidChartType type;
  final String? title;
}

enum FlowchartDirection {
  topBottom('TB'),
  bottomTop('BT'),
  leftRight('LR'),
  rightLeft('RL');

  const FlowchartDirection(this.wireName);

  final String wireName;

  static FlowchartDirection fromWire(String? value) {
    switch (value?.toUpperCase()) {
      case 'BT':
        return FlowchartDirection.bottomTop;
      case 'LR':
        return FlowchartDirection.leftRight;
      case 'RL':
        return FlowchartDirection.rightLeft;
      default:
        return FlowchartDirection.topBottom;
    }
  }
}

enum FlowchartNodeShape {
  rectangle,
  rounded,
  stadium,
  subroutine,
  cylinder,
  diamond,
  circle,
  hexagon,
  flag,
}

enum FlowchartEdgeStyle { solid, dashed, thick }

/// 节点样式（来自 style / classDef）。
class MermaidNodeStyle {
  const MermaidNodeStyle({
    this.fill,
    this.stroke,
    this.textColor,
    this.strokeWidth = 1.4,
    this.dashed = false,
  });

  final Color? fill;
  final Color? stroke;
  final Color? textColor;
  final double strokeWidth;
  final bool dashed;

  MermaidNodeStyle merge(MermaidNodeStyle other) => MermaidNodeStyle(
    fill: other.fill ?? fill,
    stroke: other.stroke ?? stroke,
    textColor: other.textColor ?? textColor,
    strokeWidth: other.strokeWidth,
    dashed: other.dashed,
  );
}

class FlowchartNode {
  const FlowchartNode({
    required this.id,
    required this.label,
    this.shape = FlowchartNodeShape.rectangle,
    this.style = const MermaidNodeStyle(),
    this.groupId,
  });

  final String id;
  final String label;
  final FlowchartNodeShape shape;
  final MermaidNodeStyle style;
  final String? groupId;
}

class FlowchartEdge {
  const FlowchartEdge({
    required this.from,
    required this.to,
    this.label,
    this.style = FlowchartEdgeStyle.solid,
    this.bidirectional = false,
    this.arrowStart = false,
    this.arrowEnd = true,
  });

  final String from;
  final String to;
  final String? label;
  final FlowchartEdgeStyle style;
  final bool bidirectional;
  final bool arrowStart;
  final bool arrowEnd;
}

class FlowchartGroup {
  const FlowchartGroup({
    required this.id,
    required this.label,
    required this.nodeIds,
  });

  final String id;
  final String label;
  final List<String> nodeIds;
}

class FlowchartDiagram extends MermaidChartModel {
  const FlowchartDiagram({
    required this.direction,
    required this.nodes,
    required this.edges,
    this.groups = const <FlowchartGroup>[],
    super.title,
  }) : super(type: MermaidChartType.flowchart);

  final FlowchartDirection direction;
  final List<FlowchartNode> nodes;
  final List<FlowchartEdge> edges;
  final List<FlowchartGroup> groups;
}

enum SequenceMessageKind {
  solidArrow,
  dashedArrow,
  cross,
  open,
  solidLine,
  dashedLine,
}

class SequenceParticipant {
  const SequenceParticipant({
    required this.id,
    required this.label,
    this.isActor = false,
  });

  final String id;
  final String label;
  final bool isActor;
}

class SequenceMessage {
  const SequenceMessage({
    required this.from,
    required this.to,
    required this.text,
    this.kind = SequenceMessageKind.solidArrow,
    this.order = 0,
  });

  final String from;
  final String to;
  final String text;
  final SequenceMessageKind kind;
  final int order;
}

class SequenceNote {
  const SequenceNote({
    required this.participantId,
    required this.text,
    this.position = 'right',
    required this.order,
  });

  final String participantId;
  final String text;
  final String position;
  final int order;
}

class SequenceBlock {
  const SequenceBlock({
    required this.kind,
    required this.label,
    required this.startOrder,
    required this.endOrder,
  });

  final String kind;
  final String label;
  final int startOrder;
  final int endOrder;
}

class SequenceDiagram extends MermaidChartModel {
  const SequenceDiagram({
    required this.participants,
    required this.messages,
    required this.notes,
    this.blocks = const <SequenceBlock>[],
    super.title,
  }) : super(type: MermaidChartType.sequence);

  final List<SequenceParticipant> participants;
  final List<SequenceMessage> messages;
  final List<SequenceNote> notes;
  final List<SequenceBlock> blocks;
}

enum GanttStatus { normal, done, active, crit }

class GanttTask {
  const GanttTask({
    required this.id,
    required this.name,
    required this.section,
    required this.start,
    required this.end,
    this.status = GanttStatus.normal,
    this.milestone = false,
    this.after,
  });

  final String id;
  final String name;
  final String section;
  final DateTime start;
  final DateTime end;
  final GanttStatus status;
  final bool milestone;
  final String? after;

  Duration get duration => end.difference(start);
}

class GanttDiagram extends MermaidChartModel {
  const GanttDiagram({
    required this.tasks,
    this.sections = const <String>[],
    super.title,
  }) : super(type: MermaidChartType.gantt);

  final List<GanttTask> tasks;
  final List<String> sections;
}

class KanbanCard {
  const KanbanCard({required this.text, this.metadata});

  final String text;
  final String? metadata;
}

class KanbanColumn {
  const KanbanColumn({required this.title, required this.cards});

  final String title;
  final List<KanbanCard> cards;
}

class KanbanDiagram extends MermaidChartModel {
  const KanbanDiagram({required this.columns, super.title})
    : super(type: MermaidChartType.kanban);

  final List<KanbanColumn> columns;
}

class MindmapNode {
  const MindmapNode({
    required this.id,
    required this.text,
    this.children = const <MindmapNode>[],
    this.depth = 0,
  });

  final String id;
  final String text;
  final List<MindmapNode> children;
  final int depth;

  MindmapNode copyWith({List<MindmapNode>? children, int? depth}) =>
      MindmapNode(
        id: id,
        text: text,
        children: children ?? this.children,
        depth: depth ?? this.depth,
      );
}

class MindmapDiagram extends MermaidChartModel {
  const MindmapDiagram({required this.root, super.title})
    : super(type: MermaidChartType.mindmap);

  final MindmapNode root;
}

class PieSlice {
  const PieSlice({required this.label, required this.value});

  final String label;
  final double value;
}

class PieChartDiagram extends MermaidChartModel {
  const PieChartDiagram({
    required this.slices,
    this.showData = false,
    super.title,
  }) : super(type: MermaidChartType.pie);

  final List<PieSlice> slices;
  final bool showData;
}

class RadarAxis {
  const RadarAxis({required this.label, required this.max});

  final String label;
  final double max;
}

class RadarCurve {
  const RadarCurve({
    required this.name,
    required this.values,
    required this.colorIndex,
  });

  final String name;
  final List<double> values;
  final int colorIndex;
}

class RadarDiagram extends MermaidChartModel {
  const RadarDiagram({required this.axes, required this.curves, super.title})
    : super(type: MermaidChartType.radar);

  final List<RadarAxis> axes;
  final List<RadarCurve> curves;
}

class TimelineEvent {
  const TimelineEvent({required this.period, required this.text});

  final String period;
  final String text;
}

class TimelineSection {
  const TimelineSection({required this.title, required this.events});

  final String title;
  final List<TimelineEvent> events;
}

class TimelineDiagram extends MermaidChartModel {
  const TimelineDiagram({required this.sections, super.title})
    : super(type: MermaidChartType.timeline);

  final List<TimelineSection> sections;
}

class XYSeries {
  const XYSeries({
    required this.name,
    required this.values,
    required this.isBar,
    required this.colorIndex,
  });

  final String name;
  final List<double> values;
  final bool isBar;
  final int colorIndex;
}

class XYChartDiagram extends MermaidChartModel {
  const XYChartDiagram({
    required this.categories,
    required this.series,
    this.yLabel,
    this.yMin = 0,
    this.yMax = 100,
    super.title,
  }) : super(type: MermaidChartType.xyChart);

  final List<String> categories;
  final List<XYSeries> series;
  final String? yLabel;
  final double yMin;
  final double yMax;
}
