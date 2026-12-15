import '../render/render_budget.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../config/responsive_config.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import 'layout_utils.dart';

/// 思维导图布局：中心根节点 + 左右分叉的子树堆叠。
class MindmapLayout {
  MindmapLayout({required this.style, required this.maxWidth});

  final MermaidStyleConfig style;
  final double maxWidth;

  MermaidScene layout(MindmapDiagram diagram) {
    final Map<MindmapNode, Size> sizes = <MindmapNode, Size>{};
    final Map<MindmapNode, double> subtreeHeights = <MindmapNode, double>{};
    _measure(diagram.root, sizes, subtreeHeights);
    final Map<MindmapNode, Rect> rects = <MindmapNode, Rect>{};
    final Map<MindmapNode, Offset> links = <MindmapNode, Offset>{};

    final Size rootSize = sizes[diagram.root]!;
    final Rect rootRect = Rect.fromCenter(
      center: Offset.zero,
      width: rootSize.width,
      height: rootSize.height,
    );
    rects[diagram.root] = rootRect;

    final List<MindmapNode> children = diagram.root.children;
    final List<MindmapNode> right = <MindmapNode>[];
    final List<MindmapNode> left = <MindmapNode>[];
    double leftWeight = 0;
    double rightWeight = 0;
    for (final MindmapNode child in children) {
      MermaidRenderBudget.check();
      final double weight = subtreeHeights[child] ?? 0;
      if (leftWeight <= rightWeight) {
        left.add(child);
        leftWeight += weight;
      } else {
        right.add(child);
        rightWeight += weight;
      }
    }
    _placeChildren(
      left,
      rootRect,
      sizes,
      subtreeHeights,
      rects,
      links,
      side: -1,
    );
    _placeChildren(
      right,
      rootRect,
      sizes,
      subtreeHeights,
      rects,
      links,
      side: 1,
    );

    // 计算包围盒并平移
    Rect bounds = rootRect;
    for (final Rect rect in rects.values) {
      MermaidRenderBudget.check();
      bounds = bounds.expandToInclude(rect);
    }
    const double margin = 28;
    final Offset shift = Offset(margin - bounds.left, margin - bounds.top);
    final Map<MindmapNode, Rect> shifted = <MindmapNode, Rect>{
      for (final MapEntry<MindmapNode, Rect> entry in rects.entries)
        entry.key: entry.value.shift(shift),
    };

    final List<MermaidSceneElement> elements = <MermaidSceneElement>[];
    if (diagram.title != null) {
      elements.add(
        LayoutText.at(Offset(margin, 8), diagram.title!, style.titleStyle),
      );
    }

    // 连线
    final Map<MindmapNode, MindmapNode> parents = <MindmapNode, MindmapNode>{};
    void fillParents(MindmapNode node) {
      for (final MindmapNode child in node.children) {
        MermaidRenderBudget.check();
        parents[child] = node;
        fillParents(child);
      }
    }

    fillParents(diagram.root);
    for (final MapEntry<MindmapNode, Offset> link in links.entries) {
      MermaidRenderBudget.check();
      final Rect? child = shifted[link.key];
      final MindmapNode? parentNode = parents[link.key];
      final Rect? parent = parentNode == null ? null : shifted[parentNode];
      if (child == null || parent == null) {
        continue;
      }
      final Offset start = Offset(
        parent.center.dx +
            (link.value.dx >= 0 ? parent.width / 2 : -parent.width / 2),
        parent.center.dy,
      );
      final Offset end = Offset(
        child.center.dx +
            (link.value.dx >= 0 ? -child.width / 2 : child.width / 2),
        child.center.dy,
      );
      final double midX = (start.dx + end.dx) / 2;
      elements.add(
        ScenePath(
          points: <Offset>[
            start,
            Offset(midX, start.dy),
            Offset(midX, end.dy),
            end,
          ],
          stroke: style.outline,
          strokeWidth: 1.2,
        ),
      );
    }

    for (final MapEntry<MindmapNode, Rect> entry in shifted.entries) {
      MermaidRenderBudget.check();
      final MindmapNode node = entry.key;
      final Rect rect = entry.value;
      final bool root = node.id == diagram.root.id;
      final Color fill = root
          ? style.primary
          : style
                .paletteAt(node.depth)
                .withValues(alpha: style.dark ? 0.28 : 0.16);
      elements.add(
        SceneRect(
          rect: rect,
          radius: root ? 16 : 8,
          fill: fill,
          stroke: root
              ? style.primary
              : style.paletteAt(node.depth).withValues(alpha: 0.7),
          strokeWidth: root ? 1.6 : 1.1,
        ),
      );
      elements.add(
        LayoutText.centeredIn(
          rect,
          node.text,
          style.labelStyle.copyWith(
            color: root ? Colors.white : style.text,
            fontWeight: root ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      );
    }

    return MermaidScene(
      size: Size(
        bounds.width + margin * 2,
        bounds.height + margin * 2 + (diagram.title == null ? 0 : 24),
      ),
      elements: elements,
    );
  }

  void _measure(
    MindmapNode node,
    Map<MindmapNode, Size> sizes,
    Map<MindmapNode, double> subtreeHeights,
  ) {
    for (final MindmapNode child in node.children) {
      MermaidRenderBudget.check();
      _measure(child, sizes, subtreeHeights);
    }
    final Size text = LayoutText.measure(
      node.text,
      style.labelStyle.copyWith(
        fontWeight: node.depth == 0 ? FontWeight.w700 : FontWeight.w500,
      ),
      maxWidth: math.min(180, math.max(100, maxWidth / 4)),
    );
    final double width = math.max(
      72,
      text.width + style.responsive.nodePadding * 2,
    );
    final double height = math.max(
      34,
      text.height + style.responsive.nodePadding * 1.4,
    );
    sizes[node] = Size(width, height);
    if (node.children.isEmpty) {
      subtreeHeights[node] = height + style.responsive.nodeGap;
    } else {
      double total = 0;
      for (final MindmapNode child in node.children) {
        MermaidRenderBudget.check();
        total += subtreeHeights[child] ?? height;
      }
      subtreeHeights[node] = math.max(height, total);
    }
  }

  void _placeChildren(
    List<MindmapNode> children,
    Rect parent,
    Map<MindmapNode, Size> sizes,
    Map<MindmapNode, double> subtreeHeights,
    Map<MindmapNode, Rect> rects,
    Map<MindmapNode, Offset> links, {
    required int side,
  }) {
    if (children.isEmpty) {
      return;
    }
    double totalHeight = 0;
    for (final MindmapNode child in children) {
      MermaidRenderBudget.check();
      totalHeight += subtreeHeights[child] ?? 0;
    }
    final double gap = style.responsive.layerGap;
    double cursor = parent.center.dy - totalHeight / 2;
    for (final MindmapNode child in children) {
      MermaidRenderBudget.check();
      final Size size = sizes[child]!;
      final double subtree = subtreeHeights[child] ?? size.height;
      final double x = side > 0
          ? parent.right + gap
          : parent.left - gap - size.width;
      final double y = cursor + subtree / 2 - size.height / 2;
      final Rect rect = Rect.fromLTWH(x, y, size.width, size.height);
      rects[child] = rect;
      links[child] = Offset(side.toDouble(), 0);
      _placeChildren(
        child.children,
        rect,
        sizes,
        subtreeHeights,
        rects,
        links,
        side: side,
      );
      cursor += subtree;
    }
  }
}
