import '../render/render_budget.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../config/responsive_config.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import 'layout_utils.dart';

/// 流程图分层布局（去环 → 分层 → 重心排序 → 坐标分配）。
class FlowchartLayout {
  FlowchartLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(FlowchartDiagram diagram) {
    final List<FlowchartNode> nodes = diagram.nodes;
    if (nodes.isEmpty) {
      return const MermaidScene(
        size: Size(200, 100),
        elements: <MermaidSceneElement>[],
      );
    }
    final double titleHeight = diagram.title == null ? 0 : 28;
    final double margin = 24;
    final ResponsiveConfig responsive = style.responsive;

    // 1. 节点尺寸
    final Map<String, Size> sizes = <String, Size>{};
    for (final FlowchartNode node in nodes) {
      MermaidRenderBudget.check();
      final Size textSize = LayoutText.measure(
        node.label,
        style.labelStyle,
        maxWidth: math.max(80, math.min(240, maxWidth - 120)),
      );
      double width = math.max(84, textSize.width + responsive.nodePadding * 2);
      double height = math.max(
        40,
        textSize.height + responsive.nodePadding * 1.6,
      );
      switch (node.shape) {
        case FlowchartNodeShape.diamond:
          width += 28;
          height += 12;
        case FlowchartNodeShape.circle:
          final double diameter = math.max(width, height) + 8;
          width = diameter;
          height = diameter;
        case FlowchartNodeShape.hexagon:
          width += 20;
        case FlowchartNodeShape.flag:
          width += 18;
        default:
          break;
      }
      sizes[node.id] = Size(width, height);
    }

    // 2. DFS 识别回边；仅在分层图中反向，绘制保留原始箭头方向。
    final Map<String, List<FlowchartEdge>> outgoing =
        <String, List<FlowchartEdge>>{
          for (final FlowchartNode node in nodes) node.id: <FlowchartEdge>[],
        };
    for (final FlowchartEdge edge in diagram.edges) {
      MermaidRenderBudget.check();
      if (edge.from != edge.to && outgoing.containsKey(edge.to)) {
        outgoing[edge.from]?.add(edge);
      }
    }
    final Set<String> visited = <String>{};
    final Set<String> active = <String>{};
    final Set<FlowchartEdge> reversed = <FlowchartEdge>{};
    for (final FlowchartNode root in nodes) {
      MermaidRenderBudget.check();
      if (!visited.add(root.id)) continue;
      active.add(root.id);
      final List<(String, int)> stack = <(String, int)>[(root.id, 0)];
      while (stack.isNotEmpty) {
        MermaidRenderBudget.check();
        final (String, int) frame = stack.last;
        final List<FlowchartEdge> edges = outgoing[frame.$1]!;
        if (frame.$2 >= edges.length) {
          active.remove(frame.$1);
          stack.removeLast();
          continue;
        }
        stack[stack.length - 1] = (frame.$1, frame.$2 + 1);
        final FlowchartEdge edge = edges[frame.$2];
        if (active.contains(edge.to)) {
          reversed.add(edge);
        } else if (visited.add(edge.to)) {
          active.add(edge.to);
          stack.add((edge.to, 0));
        }
      }
    }
    final Map<String, List<String>> predecessors = <String, List<String>>{
      for (final FlowchartNode node in nodes) node.id: <String>[],
    };
    final Map<String, List<String>> successors = <String, List<String>>{
      for (final FlowchartNode node in nodes) node.id: <String>[],
    };
    for (final FlowchartEdge edge in diagram.edges) {
      MermaidRenderBudget.check();
      final String from = reversed.contains(edge) ? edge.to : edge.from;
      final String to = reversed.contains(edge) ? edge.from : edge.to;
      if (from == to ||
          !successors.containsKey(from) ||
          !predecessors.containsKey(to)) {
        continue;
      }
      successors[from]!.add(to);
      predecessors[to]!.add(from);
    }
    final Map<String, int> rank = <String, int>{
      for (final FlowchartNode node in nodes) node.id: 0,
    };
    final Map<String, int> incoming = <String, int>{
      for (final FlowchartNode node in nodes)
        node.id: predecessors[node.id]!.length,
    };
    final List<String> ready = <String>[
      for (final FlowchartNode node in nodes)
        if (incoming[node.id] == 0) node.id,
    ];
    for (int cursor = 0; cursor < ready.length; cursor++) {
      MermaidRenderBudget.check();
      final String id = ready[cursor];
      for (final String to in successors[id]!) {
        MermaidRenderBudget.check();
        rank[to] = math.max(rank[to]!, rank[id]! + 1);
        incoming[to] = incoming[to]! - 1;
        if (incoming[to] == 0) ready.add(to);
      }
    }

    final Map<int, List<FlowchartNode>> layers = <int, List<FlowchartNode>>{};
    for (final FlowchartNode node in nodes) {
      MermaidRenderBudget.check();
      layers.putIfAbsent(rank[node.id]!, () => <FlowchartNode>[]).add(node);
    }
    final List<int> layerKeys = layers.keys.toList()..sort();
    final Map<String, int> orderIndex = <String, int>{};
    for (final List<FlowchartNode> layer in layers.values) {
      MermaidRenderBudget.check();
      for (int index = 0; index < layer.length; index++) {
        MermaidRenderBudget.check();
        orderIndex[layer[index].id] = index;
      }
    }
    // 下行与上行重心扫描减少交叉；同分节点保持当前层顺序。
    for (int pass = 0; pass < 8; pass++) {
      MermaidRenderBudget.check();
      final bool downward = pass.isEven;
      for (final int key in downward ? layerKeys : layerKeys.reversed) {
        MermaidRenderBudget.check();
        final List<FlowchartNode> layer = layers[key]!;
        final Map<String, int> previous = <String, int>{
          for (final FlowchartNode node in layer) node.id: orderIndex[node.id]!,
        };
        final Map<String, double> barycenter = <String, double>{};
        for (final FlowchartNode node in layer) {
          MermaidRenderBudget.check();
          final List<String> adjacent = (downward
              ? predecessors
              : successors)[node.id]!;
          double sum = 0;
          for (final String id in adjacent) {
            MermaidRenderBudget.check();
            sum += orderIndex[id]!;
          }
          barycenter[node.id] = adjacent.isEmpty
              ? previous[node.id]!.toDouble()
              : sum / adjacent.length;
        }
        layer.sort((FlowchartNode a, FlowchartNode b) {
          final int byBary = barycenter[a.id]!.compareTo(barycenter[b.id]!);
          return byBary == 0
              ? previous[a.id]!.compareTo(previous[b.id]!)
              : byBary;
        });
        for (int index = 0; index < layer.length; index++) {
          MermaidRenderBudget.check();
          orderIndex[layer[index].id] = index;
        }
      }
    }

    // 3. 坐标分配
    final Map<String, Rect> rects = <String, Rect>{};
    final bool horizontal =
        diagram.direction == FlowchartDirection.leftRight ||
        diagram.direction == FlowchartDirection.rightLeft;
    double crossExtent = 0;
    final Map<int, double> layerCross = <int, double>{};
    final Map<int, double> layerMain = <int, double>{};
    for (final int key in layerKeys) {
      MermaidRenderBudget.check();
      final List<FlowchartNode> layer = layers[key]!;
      double mainSize = 0;
      double crossSize = 0;
      for (final FlowchartNode node in layer) {
        MermaidRenderBudget.check();
        final Size size = sizes[node.id]!;
        mainSize = math.max(mainSize, horizontal ? size.width : size.height);
        crossSize += horizontal ? size.height : size.width;
      }
      crossSize += responsive.nodeGap * (layer.length - 1);
      layerMain[key] = mainSize;
      layerCross[key] = crossSize;
      crossExtent = math.max(crossExtent, crossSize);
    }
    double mainCursor = margin + (diagram.title == null ? 0 : titleHeight);
    final Map<int, double> layerMainStart = <int, double>{};
    for (final int key in layerKeys) {
      MermaidRenderBudget.check();
      layerMainStart[key] = mainCursor;
      mainCursor += layerMain[key]! + responsive.layerGap;
    }
    final double mainExtent = mainCursor - responsive.layerGap + margin;
    final double crossOrigin = margin;

    for (final int key in layerKeys) {
      MermaidRenderBudget.check();
      final List<FlowchartNode> layer = layers[key]!;
      double crossCursor = crossOrigin + (crossExtent - layerCross[key]!) / 2;
      for (final FlowchartNode node in layer) {
        MermaidRenderBudget.check();
        final Size size = sizes[node.id]!;
        if (horizontal) {
          double x = layerMainStart[key]!;
          if (diagram.direction == FlowchartDirection.rightLeft) {
            x = mainExtent - layerMainStart[key]! - size.width;
          }
          rects[node.id] = Rect.fromLTWH(
            x,
            crossCursor,
            size.width,
            size.height,
          );
          crossCursor += size.height + responsive.nodeGap;
        } else {
          double y = layerMainStart[key]!;
          if (diagram.direction == FlowchartDirection.bottomTop) {
            y = mainExtent - layerMainStart[key]! - size.height;
          }
          rects[node.id] = Rect.fromLTWH(
            crossCursor,
            y,
            size.width,
            size.height,
          );
          crossCursor += size.width + responsive.nodeGap;
        }
      }
    }

    final double width = horizontal
        ? mainExtent + margin
        : crossExtent + margin * 2;
    final double height = horizontal
        ? crossExtent + margin * 2
        : mainExtent + margin;

    // 4. 场景
    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 8), diagram.title!, style.titleStyle),
      );
    }

    // 分组框
    for (final FlowchartGroup group in diagram.groups) {
      MermaidRenderBudget.check();
      final List<Rect> groupRects = <Rect>[
        for (final String id in group.nodeIds)
          if (rects[id] != null) rects[id]!,
      ];
      if (groupRects.isEmpty) {
        continue;
      }
      Rect bounds = groupRects.first;
      for (final Rect rect in groupRects.skip(1)) {
        MermaidRenderBudget.check();
        bounds = bounds.expandToInclude(rect);
      }
      bounds = bounds.inflate(14);
      elements.add(
        SceneRect(
          rect: bounds,
          radius: 6,
          fill: style.surfaceAlt.withValues(alpha: 0.25),
          stroke: style.outline,
          strokeWidth: 1,
          dashed: true,
        ),
      );
      elements.add(
        LayoutText.at(
          bounds.topLeft + const Offset(8, 5),
          group.label,
          style.smallStyle,
        ),
      );
    }

    for (final FlowchartNode node in nodes) {
      MermaidRenderBudget.check();
      final Rect rect = rects[node.id]!;
      _paintNode(elements, node, rect);
    }

    for (final FlowchartEdge edge in diagram.edges) {
      MermaidRenderBudget.check();
      final Rect? from = rects[edge.from];
      final Rect? to = rects[edge.to];
      if (from == null || to == null) {
        continue;
      }
      _paintEdge(elements, edge, from, to, diagram.direction);
    }

    return MermaidScene(size: Size(width, height), elements: elements);
  }

  void _paintNode(
    List<MermaidSceneElement> elements,
    FlowchartNode node,
    Rect rect,
  ) {
    final Color fill = node.style.fill ?? style.surfaceAlt;
    final Color stroke = node.style.stroke ?? style.outline;
    final TextStyle textStyle = style.labelStyle.copyWith(
      color: node.style.textColor ?? style.text,
    );
    switch (node.shape) {
      case FlowchartNodeShape.rectangle:
        elements.add(
          SceneRect(
            rect: rect,
            radius: 4,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.rounded:
        elements.add(
          SceneRect(
            rect: rect,
            radius: 14,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.stadium:
        elements.add(
          SceneRect(
            rect: rect,
            radius: rect.height / 2,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.subroutine:
        elements.add(
          SceneRect(
            rect: rect,
            radius: 2,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
        elements.add(
          SceneLine(
            start: Offset(rect.left + 8, rect.top),
            end: Offset(rect.left + 8, rect.bottom),
            stroke: stroke,
          ),
        );
        elements.add(
          SceneLine(
            start: Offset(rect.right - 8, rect.top),
            end: Offset(rect.right - 8, rect.bottom),
            stroke: stroke,
          ),
        );
      case FlowchartNodeShape.cylinder:
        elements.add(
          SceneRect(
            rect: rect,
            radius: 8,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
        elements.add(
          SceneEllipse(
            rect: Rect.fromLTWH(rect.left, rect.top - 5, rect.width, 12),
            fill: fill,
            stroke: stroke,
          ),
        );
      case FlowchartNodeShape.diamond:
        elements.add(
          ScenePath(
            points: <Offset>[
              Offset(rect.center.dx, rect.top),
              Offset(rect.right, rect.center.dy),
              Offset(rect.center.dx, rect.bottom),
              Offset(rect.left, rect.center.dy),
            ],
            closed: true,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.circle:
        elements.add(
          SceneEllipse(
            rect: rect,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.hexagon:
        final double inset = rect.width * 0.16;
        elements.add(
          ScenePath(
            points: <Offset>[
              Offset(rect.left + inset, rect.top),
              Offset(rect.right - inset, rect.top),
              Offset(rect.right, rect.center.dy),
              Offset(rect.right - inset, rect.bottom),
              Offset(rect.left + inset, rect.bottom),
              Offset(rect.left, rect.center.dy),
            ],
            closed: true,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
      case FlowchartNodeShape.flag:
        elements.add(
          ScenePath(
            points: <Offset>[
              Offset(rect.left, rect.top),
              Offset(rect.right, rect.top),
              Offset(rect.right - 10, rect.center.dy),
              Offset(rect.right, rect.bottom),
              Offset(rect.left, rect.bottom),
            ],
            closed: true,
            fill: fill,
            stroke: stroke,
            strokeWidth: node.style.strokeWidth,
          ),
        );
    }
    elements.add(
      LayoutText.centeredIn(rect, node.label, textStyle, padding: 6),
    );
  }

  void _paintEdge(
    List<MermaidSceneElement> elements,
    FlowchartEdge edge,
    Rect from,
    Rect to,
    FlowchartDirection direction,
  ) {
    final Offset fromCenter = from.center;
    final Offset toCenter = to.center;
    final bool horizontal =
        direction == FlowchartDirection.leftRight ||
        direction == FlowchartDirection.rightLeft;
    Offset start;
    Offset end;
    if (horizontal) {
      start = toCenter.dx >= fromCenter.dx
          ? Offset(from.right, fromCenter.dy)
          : Offset(from.left, fromCenter.dy);
      end = toCenter.dx >= fromCenter.dx
          ? Offset(to.left, toCenter.dy)
          : Offset(to.right, toCenter.dy);
    } else {
      start = toCenter.dy >= fromCenter.dy
          ? Offset(fromCenter.dx, from.bottom)
          : Offset(fromCenter.dx, from.top);
      end = toCenter.dy >= fromCenter.dy
          ? Offset(toCenter.dx, to.top)
          : Offset(toCenter.dx, to.bottom);
    }
    final bool dashed = edge.style == FlowchartEdgeStyle.dashed;
    final double width = edge.style == FlowchartEdgeStyle.thick ? 2.6 : 1.5;
    elements.add(
      SceneLine(
        start: start,
        end: end,
        stroke: style.outline,
        strokeWidth: width,
        dashed: dashed,
        arrowStart: edge.arrowStart || edge.bidirectional,
        arrowEnd: edge.arrowEnd,
      ),
    );
    if (edge.label != null && edge.label!.isNotEmpty) {
      final Offset middle = Offset(
        (start.dx + end.dx) / 2,
        (start.dy + end.dy) / 2,
      );
      final Size size = LayoutText.measure(edge.label!, style.smallStyle);
      final Rect labelRect = Rect.fromCenter(
        center: middle,
        width: size.width + 10,
        height: size.height + 4,
      );
      elements.add(
        SceneRect(
          rect: labelRect,
          fill: style.background,
          stroke: style.outline,
          strokeWidth: 0.6,
          radius: 3,
        ),
      );
      elements.add(
        LayoutText.centeredIn(
          labelRect,
          edge.label!,
          style.smallStyle,
          padding: 2,
        ),
      );
    }
  }
}
