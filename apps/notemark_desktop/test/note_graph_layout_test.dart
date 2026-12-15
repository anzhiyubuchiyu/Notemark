import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/note_graph/note_graph_layout.dart';

void main() {
  test('单节点居中', () {
    final List<NoteGraphNode> nodes = <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
    ];
    NoteGraphLayout.compute(
      nodes,
      const <NoteGraphEdge>[],
      width: 800,
      height: 600,
    );
    expect(nodes.single.x, 400);
    expect(nodes.single.y, 300);
  });

  test('坐标保持在画布边界内且同一种子结果确定', () {
    final List<NoteGraphEdge> edges = <NoteGraphEdge>[
      const NoteGraphEdge(sourceId: 'a', targetId: 'b'),
      const NoteGraphEdge(sourceId: 'b', targetId: 'c'),
      const NoteGraphEdge(sourceId: 'c', targetId: 'd'),
    ];
    List<NoteGraphNode> build() => <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
      NoteGraphNode(id: 'b', title: 'B', kind: 'document'),
      NoteGraphNode(id: 'c', title: 'C', kind: 'document'),
      NoteGraphNode(id: 'd', title: 'D', kind: 'document'),
    ];

    final List<NoteGraphNode> first = build();
    final List<NoteGraphNode> second = build();
    NoteGraphLayout.compute(
      first,
      edges,
      width: 900,
      height: 700,
      iterations: 60,
    );
    NoteGraphLayout.compute(
      second,
      edges,
      width: 900,
      height: 700,
      iterations: 60,
    );

    for (int i = 0; i < first.length; i += 1) {
      expect(first[i].x, second[i].x);
      expect(first[i].y, second[i].y);
      expect(
        first[i].x,
        inInclusiveRange(
          NoteGraphLayout.padding,
          900 - NoteGraphLayout.padding,
        ),
      );
      expect(
        first[i].y,
        inInclusiveRange(
          NoteGraphLayout.padding,
          700 - NoteGraphLayout.padding,
        ),
      );
    }
  });

  test('连接度按无向边累计，自环与缺失端点被忽略', () {
    final List<NoteGraphNode> nodes = <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
      NoteGraphNode(id: 'b', title: 'B', kind: 'document'),
      NoteGraphNode(id: 'c', title: 'C', kind: 'document'),
    ];
    NoteGraphLayout.compute(
      nodes,
      const <NoteGraphEdge>[
        NoteGraphEdge(sourceId: 'a', targetId: 'b'),
        NoteGraphEdge(sourceId: 'a', targetId: 'a'),
        NoteGraphEdge(sourceId: 'a', targetId: 'missing'),
        NoteGraphEdge(sourceId: 'b', targetId: 'a'),
      ],
      width: 800,
      height: 600,
      iterations: 40,
    );
    expect(nodes[0].degree, 1);
    expect(nodes[1].degree, 1);
    expect(nodes[2].degree, 0);
  });

  test('有连接的节点比孤立节点更靠近图心', () {
    final List<NoteGraphNode> nodes = <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
      NoteGraphNode(id: 'b', title: 'B', kind: 'document'),
      NoteGraphNode(id: 'lonely', title: 'L', kind: 'document'),
    ];
    NoteGraphLayout.compute(
      nodes,
      const <NoteGraphEdge>[NoteGraphEdge(sourceId: 'a', targetId: 'b')],
      width: 1000,
      height: 800,
      iterations: 200,
    );
    double distanceToCenter(NoteGraphNode node) =>
        math.sqrt(math.pow(node.x - 500, 2) + math.pow(node.y - 400, 2));
    final double linkedAverage =
        (distanceToCenter(nodes[0]) + distanceToCenter(nodes[1])) / 2;
    expect(linkedAverage, lessThan(distanceToCenter(nodes[2])));
  });

  test('空图不写入坐标也不抛错', () {
    NoteGraphLayout.compute(
      <NoteGraphNode>[],
      const <NoteGraphEdge>[],
      width: 100,
      height: 100,
    );
  });

  test('连线箭头指向目标节点，尖端留在目标圆外', () {
    final NoteGraphEdgeArrow? arrow = noteGraphEdgeArrow(
      from: const Offset(100, 200),
      to: const Offset(500, 200),
      fromRadius: 8,
      toRadius: 12,
    );
    expect(arrow, isNotNull);
    final NoteGraphEdgeArrow value = arrow!;
    // 起点在来源圆外沿，尖端在目标圆外沿再留 2px：箭头整体落在节点圆外。
    expect((value.start - const Offset(100, 200)).distance, closeTo(8, 0.001));
    expect((value.tip - const Offset(500, 200)).distance, closeTo(14, 0.001));
    // 线段沿两圆心连线：箭头方向就是 source → target。
    expect(value.start.dy, closeTo(200, 0.001));
    expect(value.tip.dy, closeTo(200, 0.001));
    // 箭头是实心三角形：长 9、总宽 8，两翼在尖端后方并左右对称。
    expect(value.leftWing.dy, closeTo(204, 0.001));
    expect(value.rightWing.dy, closeTo(196, 0.001));
    expect(
      ((value.leftWing + value.rightWing) / 2 - value.tip).distance,
      closeTo(9, 0.001),
    );
    expect((value.leftWing - value.rightWing).distance, closeTo(8, 0.001));
    expect(value.triangle, hasLength(3));
    expect(value.triangle.first, value.tip);
  });

  test('两端圆相接或重合时不画箭头', () {
    // 圆心重合。
    expect(
      noteGraphEdgeArrow(
        from: const Offset(40, 40),
        to: const Offset(40, 40),
        fromRadius: 6,
        toRadius: 6,
      ),
      isNull,
    );
    // 两圆心距离小于两个半径加箭头长度：没有画箭头的空间。
    expect(
      noteGraphEdgeArrow(
        from: Offset.zero,
        to: const Offset(20, 0),
        fromRadius: 8,
        toRadius: 8,
      ),
      isNull,
    );
  });

  test('稀疏图两个节点收成画布中部的紧凑簇', () {
    final List<NoteGraphNode> nodes = <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
      NoteGraphNode(id: 'b', title: 'B', kind: 'document'),
    ];
    NoteGraphLayout.compute(
      nodes,
      const <NoteGraphEdge>[NoteGraphEdge(sourceId: 'a', targetId: 'b')],
      width: 1600,
      height: 1100,
    );

    final double spanX = (nodes[0].x - nodes[1].x).abs();
    final double spanY = (nodes[0].y - nodes[1].y).abs();
    final double extent = math.max(spanX, spanY);
    // 紧凑簇最长边占画布短边的一半：不再是摊到画布两端的长线。
    expect(extent, closeTo(1100 * NoteGraphLayout.compactExtentRatio, 0.001));
    // 包围盒中心对齐画布中心。
    expect((nodes[0].x + nodes[1].x) / 2, closeTo(800, 0.001));
    expect((nodes[0].y + nodes[1].y) / 2, closeTo(550, 0.001));
    // 两点拉开的距离不超过紧凑簇对角线与最小间距的区间：不重叠也不成一条长线。
    final double distance = math.sqrt(spanX * spanX + spanY * spanY);
    expect(distance, greaterThanOrEqualTo(NoteGraphLayout.compactMinGap));
    expect(
      distance,
      lessThanOrEqualTo(
        1100 * math.sqrt2 * NoteGraphLayout.compactExtentRatio + 0.001,
      ),
    );
    // 节点仍在画布留白内，标签不会出画布。
    for (final NoteGraphNode node in nodes) {
      expect(
        node.x,
        inInclusiveRange(
          NoteGraphLayout.padding,
          1600 - NoteGraphLayout.padding,
        ),
      );
      expect(
        node.y,
        inInclusiveRange(
          NoteGraphLayout.padding,
          1100 - NoteGraphLayout.padding,
        ),
      );
    }
  });

  test('稀疏图的紧凑簇在同一输入下结果确定', () {
    List<NoteGraphNode> build() => <NoteGraphNode>[
      NoteGraphNode(id: 'a', title: 'A', kind: 'document'),
      NoteGraphNode(id: 'b', title: 'B', kind: 'document'),
      NoteGraphNode(id: 'c', title: 'C', kind: 'document'),
      NoteGraphNode(id: 'd', title: 'D', kind: 'document'),
    ];
    const List<NoteGraphEdge> edges = <NoteGraphEdge>[
      NoteGraphEdge(sourceId: 'a', targetId: 'b'),
      NoteGraphEdge(sourceId: 'b', targetId: 'c'),
      NoteGraphEdge(sourceId: 'c', targetId: 'd'),
    ];
    final List<NoteGraphNode> first = build();
    final List<NoteGraphNode> second = build();
    NoteGraphLayout.compute(first, edges, width: 1600, height: 1100);
    NoteGraphLayout.compute(second, edges, width: 1600, height: 1100);
    for (int i = 0; i < first.length; i += 1) {
      expect(first[i].x, second[i].x);
      expect(first[i].y, second[i].y);
    }
    // 四个节点同样收在中部：包围盒中心对齐画布中心。
    double left = double.infinity, top = double.infinity;
    double right = -double.infinity, bottom = -double.infinity;
    for (final NoteGraphNode node in first) {
      left = math.min(left, node.x);
      top = math.min(top, node.y);
      right = math.max(right, node.x);
      bottom = math.max(bottom, node.y);
    }
    expect((left + right) / 2, closeTo(800, 0.001));
    expect((top + bottom) / 2, closeTo(550, 0.001));
  });

  test('强调集合是焦点节点加它的直接邻居', () {
    const List<NoteGraphEdge> edges = <NoteGraphEdge>[
      NoteGraphEdge(sourceId: 'a', targetId: 'b'),
      NoteGraphEdge(sourceId: 'c', targetId: 'a'),
      NoteGraphEdge(sourceId: 'd', targetId: 'e'),
    ];
    expect(noteGraphEmphasisNodes(edges: edges, focusId: 'a'), <String>{
      'a',
      'b',
      'c',
    });
    expect(noteGraphEmphasisNodes(edges: edges, focusId: 'd'), <String>{
      'd',
      'e',
    }, reason: '反向的边同样算直接相连');
    expect(
      noteGraphEmphasisNodes(edges: edges, focusId: null),
      isEmpty,
      reason: '没有焦点就不分主次',
    );
    expect(noteGraphEmphasisNodes(edges: edges, focusId: 'missing'), <String>{
      'missing',
    }, reason: '孤立焦点只有自己');
  });

  test('淡化不透明度与过渡时长在约定区间', () {
    expect(noteGraphDimmedAlpha, inInclusiveRange(.25, .35));
    expect(
      noteGraphEmphasisTransition.inMilliseconds,
      inInclusiveRange(120, 200),
    );
    expect(noteGraphEmphasisOpacity(previous: 1, next: .3, progress: 0), 1);
    expect(
      noteGraphEmphasisOpacity(previous: 1, next: .3, progress: 1),
      closeTo(.3, 1e-9),
    );
    expect(
      noteGraphEmphasisOpacity(previous: 1, next: .3, progress: .5),
      closeTo(.65, 1e-9),
    );
    expect(
      noteGraphEmphasisOpacity(previous: .3, next: 1, progress: 2),
      1,
      reason: '进度夹在 0–1',
    );
  });
}
