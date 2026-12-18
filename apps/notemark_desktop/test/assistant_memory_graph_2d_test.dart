import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_2d.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';
import 'package:path/path.dart' as p;

const Key _previewKey = ValueKey<String>('memory-graph-2d-preview');
const bool _capturePreview = bool.fromEnvironment('GRAPH_2D_PREVIEW');

/// 与组件实现一致的底部状态行高度，标签不能压到它。
const double _footerHeight = 34;

/// 布局结果的类型别名：目标坐标、半径、层级、父节点与入场起点。
typedef _Layout = ({
  Map<String, Offset> positions,
  Map<String, double> radii,
  Map<String, int> levels,
  Map<String, String> parents,
  Map<String, Offset> anchors,
});

AssistantMemoryGraphNode _node(
  String id,
  String kind, {
  String? title,
  bool executing = false,
}) => AssistantMemoryGraphNode(
  id: id,
  title: title ?? id,
  kind: kind,
  executing: executing,
);

/// 五种节点类型 + 一条到 项目认知 对象的连线。
AssistantMemoryGraphSnapshot _sample() => AssistantMemoryGraphSnapshot(
  nodes: <AssistantMemoryGraphNode>[
    _node('project:project', 'project', title: '工作台'),
    _node('module:project/未分类', 'module', title: '未分类'),
    _node('memory:one', 'fact', title: '会话提交完成后再更新标签页'),
    _node('entity:code:lib/a.dart', 'entity', title: 'lib/a.dart'),
    _node('object:code:lib/b.dart', 'code-file', title: 'lib/b.dart'),
    _node('object:db:orders', 'code-symbol', title: 'orders'),
  ],
  edges: const <AssistantMemoryGraphEdge>[
    AssistantMemoryGraphEdge('project:project', 'module:project/未分类', '项目归属'),
    AssistantMemoryGraphEdge('module:project/未分类', 'memory:one', '记忆归属'),
    AssistantMemoryGraphEdge('entity:code:lib/a.dart', 'memory:one', '提及'),
    AssistantMemoryGraphEdge('memory:one', 'object:code:lib/b.dart', '对象引用'),
  ],
);

/// 目视检查用的中等规模图谱：两个项目、六个模块、十条记忆、六个实体与五个对象。
AssistantMemoryGraphSnapshot _previewGraph() {
  const List<(String, String)> modules = <(String, String)>[
    ('workbench/会话恢复', '会话恢复'),
    ('workbench/编辑器', '编辑器'),
    ('workbench/知识图谱', '知识图谱'),
    ('trading/策略与风控', '策略与风控'),
    ('trading/行情接入', '行情接入'),
    ('trading/回测', '回测'),
  ];
  const List<(String, String)> memories = <(String, String)>[
    ('fact', '会话提交完成后再更新当前标签页'),
    ('decision', '恢复失败时保留原有视图'),
    ('preference', '图谱默认展开一跳关系'),
    ('fact', '编辑器保存走事务日志'),
    ('decision', '搜索先过滤视角再匹配全文'),
    ('preference', '标签固定宽度并省略'),
    ('fact', '模块树按项目隔离'),
    ('decision', '未分类模块兜底归属'),
    ('fact', '风控阈值按交易日刷新'),
    ('preference', '回测结果保留十年'),
  ];
  const List<String> entities = <String>[
    'code:lib/persist/session_store.dart',
    'code:lib/editor/command_stack.dart',
    'code:lib/graph/projection.dart',
    'code:lib/risk/threshold.dart',
    'code:lib/quote/tick_stream.dart',
    'code:lib/backtest/report.dart',
  ];
  const List<String> objects = <String>[
    'code:lib/persist/recovery_log.dart',
    'code:lib/graph/canvas.dart',
    'code:lib/quote/session.dart',
    'db:orders',
    'db:ticks',
  ];
  final List<AssistantMemoryGraphNode> nodes = <AssistantMemoryGraphNode>[
    _node('project:workbench', 'project', title: '工作台'),
    _node('project:trading', 'project', title: '交易引擎'),
    for (final (String path, String name) in modules)
      _node(
        'module:$path',
        'module',
        title: name,
        executing: path == 'trading/行情接入',
      ),
    for (int index = 0; index < memories.length; index++)
      _node('memory:$index', memories[index].$1, title: memories[index].$2),
    for (final String entity in entities)
      _node(
        'entity:$entity',
        'entity',
        title: entity.replaceFirst('code:', ''),
      ),
    for (final String object in objects)
      _node(
        'object:$object',
        object.startsWith('db:') ? 'code-symbol' : 'code-file',
        title: object.replaceFirst(RegExp('^(code|db):'), ''),
      ),
  ];
  String projectOf(int moduleIndex) =>
      moduleIndex < 3 ? 'project:workbench' : 'project:trading';
  final List<AssistantMemoryGraphEdge> edges = <AssistantMemoryGraphEdge>[
    for (int index = 0; index < modules.length; index++)
      AssistantMemoryGraphEdge(
        projectOf(index),
        'module:${modules[index].$1}',
        '项目归属',
      ),
    for (int index = 0; index < memories.length; index++)
      AssistantMemoryGraphEdge(
        'module:${modules[index % modules.length].$1}',
        'memory:$index',
        '记忆归属',
      ),
    for (int index = 0; index < memories.length; index++)
      AssistantMemoryGraphEdge(
        'entity:${entities[index % entities.length]}',
        'memory:$index',
        '提及',
      ),
    for (int index = 0; index < memories.length; index++)
      AssistantMemoryGraphEdge(
        'memory:$index',
        'object:${objects[index % objects.length]}',
        '对象引用',
      ),
  ];
  return AssistantMemoryGraphSnapshot(
    nodes: nodes,
    edges: edges,
    projects: const <String>{'workbench', 'trading'},
  );
}

/// 密集图谱：1 个项目、8 个模块、10 条记忆、8 个认知对象。
///
/// 用来验证标签取舍与圆点不重叠：节点多到画布上必须分散落位。
AssistantMemoryGraphSnapshot _denseGraph() {
  final List<AssistantMemoryGraphNode> nodes = <AssistantMemoryGraphNode>[
    _node('project:dense', 'project', title: '密集项目'),
    for (int index = 0; index < 8; index++)
      _node('module:dense/模块$index', 'module', title: '模块$index'),
    for (int index = 0; index < 10; index++)
      _node(
        'memory:$index',
        index.isEven ? 'fact' : 'decision',
        title: '记忆条目$index',
      ),
    for (int index = 0; index < 8; index++)
      _node(
        'object:code:lib/f$index.dart',
        index.isEven ? 'code-file' : 'code-symbol',
        title: 'lib/f$index.dart',
      ),
  ];
  final List<AssistantMemoryGraphEdge> edges = <AssistantMemoryGraphEdge>[
    for (int index = 0; index < 8; index++)
      AssistantMemoryGraphEdge(
        'project:dense',
        'module:dense/模块$index',
        '项目归属',
      ),
    for (int index = 0; index < 10; index++)
      AssistantMemoryGraphEdge(
        'module:dense/模块${index % 8}',
        'memory:$index',
        '记忆归属',
      ),
    for (int index = 0; index < 8; index++)
      AssistantMemoryGraphEdge(
        'memory:${index % 10}',
        'object:code:lib/f$index.dart',
        '对象引用',
      ),
  ];
  return AssistantMemoryGraphSnapshot(nodes: nodes, edges: edges);
}

/// 宽图谱：1 个项目、36 个模块，用来验证节点多时仍然散布且不越界。
AssistantMemoryGraphSnapshot _wideGraph() {
  final List<AssistantMemoryGraphNode> nodes = <AssistantMemoryGraphNode>[
    _node('project:wide', 'project', title: '宽项目'),
    for (int index = 0; index < 36; index++)
      _node('module:wide/模块$index', 'module', title: '模块$index'),
  ];
  final List<AssistantMemoryGraphEdge> edges = <AssistantMemoryGraphEdge>[
    for (int index = 0; index < 36; index++)
      AssistantMemoryGraphEdge('project:wide', 'module:wide/模块$index', '项目归属'),
  ];
  return AssistantMemoryGraphSnapshot(nodes: nodes, edges: edges);
}

_Layout _layout(AssistantMemoryGraphSnapshot graph, Size size) =>
    layoutMemoryGraph2D(nodes: graph.nodes, edges: graph.edges, size: size);

/// 圆点与矩形是否相交：圆心到矩形的最近点距离小于半径即认为压住。
bool _rectHitsCircle(Rect rect, Offset center, double radius) {
  final double dx =
      center.dx - center.dx.clamp(rect.left, rect.right).toDouble();
  final double dy =
      center.dy - center.dy.clamp(rect.top, rect.bottom).toDouble();
  return dx * dx + dy * dy < radius * radius;
}

/// 标签落在圆点的哪一侧：left、right、down、up，压住圆点时返回 overlap。
String _labelSide(Rect rect, Offset center, double radius) {
  if (rect.right <= center.dx - radius + .01) return 'left';
  if (rect.left >= center.dx + radius - .01) return 'right';
  if (rect.top >= center.dy + radius - .01) return 'down';
  if (rect.bottom <= center.dy - radius + .01) return 'up';
  return 'overlap';
}

/// 节点到某点的距离按 8 档分桶，用来证明节点不是排在同一半径上。
List<int> _distanceBuckets(
  Iterable<double> distances, {
  int buckets = 8,
  double? maxDistance,
}) {
  final List<double> values = distances.toList();
  if (values.isEmpty) return <int>[];
  final double max = maxDistance ?? values.reduce(math.max);
  if (max <= 0) return <int>[];
  final List<int> counts = List<int>.filled(buckets, 0);
  for (final double distance in values) {
    final int index = ((distance / max) * buckets).floor().clamp(
      0,
      buckets - 1,
    );
    counts[index]++;
  }
  return counts;
}

/// 一组坐标两两不重叠：任意两个圆点之间的距离不小于半径之和。
void _expectNoOverlap(
  _Layout layout,
  List<AssistantMemoryGraphNode> nodes, {
  String reason = '',
}) {
  for (int left = 0; left < nodes.length; left++) {
    final String idA = nodes[left].id;
    for (int right = left + 1; right < nodes.length; right++) {
      final String idB = nodes[right].id;
      final double distance =
          (layout.positions[idA]! - layout.positions[idB]!).distance;
      final double required = layout.radii[idA]! + layout.radii[idB]!;
      expect(
        distance,
        greaterThanOrEqualTo(required - .01),
        reason: '$reason $idA 与 $idB 的圆点重叠：间距 $distance，需要 $required',
      );
    }
  }
}

/// 全部圆点整圆落在画布内。
void _expectInsideCanvas(
  _Layout layout,
  List<AssistantMemoryGraphNode> nodes,
  Size size, {
  String reason = '',
}) {
  for (final AssistantMemoryGraphNode node in nodes) {
    final Offset position = layout.positions[node.id]!;
    final double radius = layout.radii[node.id]!;
    expect(
      position.dx - radius,
      greaterThanOrEqualTo(-.01),
      reason: '$reason ${node.id} 越出画布左边',
    );
    expect(
      position.dy - radius,
      greaterThanOrEqualTo(-.01),
      reason: '$reason ${node.id} 越出画布上边',
    );
    expect(
      position.dx + radius,
      lessThanOrEqualTo(size.width + .01),
      reason: '$reason ${node.id} 越出画布右边',
    );
    expect(
      position.dy + radius,
      lessThanOrEqualTo(size.height + .01),
      reason: '$reason ${node.id} 越出画布下边',
    );
  }
}

/// 默认 640×480 的二维画布；[disableAnimations] 对应系统的「减少动态效果」。
Widget _harness({
  required AssistantMemoryGraphSnapshot graph,
  ValueChanged<AssistantMemoryGraphNode>? onSelect,
  String? selectedId,
  bool disableAnimations = false,
  bool showRelations = true,
  Size size = const Size(640, 480),
  VoidCallback? onRefresh,
}) => MaterialApp(
  theme: NotemarkTheme.dark(),
  home: Scaffold(
    body: SizedBox(
      width: size.width,
      height: size.height,
      child: Builder(
        builder: (BuildContext context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: disableAnimations),
          child: AssistantMemoryGraph2D(
            graph: graph,
            selectedId: selectedId,
            onSelect: onSelect,
            showRelations: showRelations,
            onRefresh: onRefresh,
          ),
        ),
      ),
    ),
  ),
);

/// 精确拖动一段位移：鼠标指针的平移阈值是 2 像素，第一笔越过阈值并在起点被
/// 吞掉，第二笔完整进入平移，因此画布平移量正好等于 [delta]。
Future<void> _panBy(WidgetTester tester, Offset from, Offset delta) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.moveBy(const Offset(4, 0));
  await gesture.moveBy(delta);
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_capturePreview) {
    setUpAll(() async {
      final FontLoader fonts = FontLoader(NotemarkTheme.bodyFont)
        ..addFont(
          rootBundle.load(
            'packages/notemark_design_system/assets/fonts/NotoSansSC-Regular.ttf',
          ),
        )
        ..addFont(
          rootBundle.load(
            'packages/notemark_design_system/assets/fonts/NotoSansSC-Bold.ttf',
          ),
        );
      await fonts.load();
    });
  }

  test('节点圆点半径按层级与度数取值', () {
    final List<AssistantMemoryGraphNode> nodes = <AssistantMemoryGraphNode>[
      _node('p', 'project'),
      _node('m1', 'module'),
      _node('m2', 'module'),
      _node('mem', 'decision'),
      _node('ent', 'entity'),
      _node('code', 'code-file'),
      _node('db', 'code-symbol'),
    ];
    // 只有 m1 有连线：度数最高的模块到上限，孤立模块停在 14。
    final List<AssistantMemoryGraphEdge> edges = <AssistantMemoryGraphEdge>[
      const AssistantMemoryGraphEdge('p', 'm1', '项目归属'),
      const AssistantMemoryGraphEdge('m1', 'mem', '记忆归属'),
    ];
    final Map<String, double> radii = memoryGraph2DNodeRadii(nodes, edges);
    expect(radii['p'], 22);
    expect(radii['m1'], 20);
    expect(radii['m2'], 14);
    expect(radii['mem'], 9);
    expect(radii['ent'], 6);
    expect(radii['code'], 7);
    expect(radii['db'], 7);
  });

  test('四类计数把项目、模块、记忆与其他对象分开', () {
    expect(memoryGraph2DStats(_sample()), '1 个项目 · 1 个模块 · 1 条记忆 · 3 个对象');
    expect(
      memoryGraph2DStats(const AssistantMemoryGraphSnapshot()),
      '0 个项目 · 0 个模块 · 0 条记忆 · 0 个对象',
    );
  });

  test('散布布局铺满画布：圆点两两不重叠、整圆落在画布内', () {
    final List<({AssistantMemoryGraphSnapshot graph, Size size})> cases =
        <({AssistantMemoryGraphSnapshot graph, Size size})>[
          (graph: _sample(), size: const Size(640, 480)),
          (graph: _denseGraph(), size: const Size(1220, 760)),
          (graph: _wideGraph(), size: const Size(1220, 760)),
        ];
    for (final ({AssistantMemoryGraphSnapshot graph, Size size}) item
        in cases) {
      final _Layout layout = _layout(item.graph, item.size);
      expect(
        layout.positions,
        hasLength(item.graph.nodes.length),
        reason: '${item.size} 下每个节点都要有落点',
      );
      for (final AssistantMemoryGraphNode node in item.graph.nodes) {
        expect(layout.radii[node.id], isNotNull);
      }
      _expectNoOverlap(layout, item.graph.nodes, reason: '${item.size}');
      _expectInsideCanvas(
        layout,
        item.graph.nodes,
        item.size,
        reason: '${item.size}',
      );
    }
  });

  test('散布布局不均等排布：节点到画布中心的距离落在多个档位上', () {
    const Size size = Size(1220, 760);
    final AssistantMemoryGraphSnapshot graph = _denseGraph();
    final _Layout layout = _layout(graph, size);
    final Offset center = size.center(Offset.zero);
    final List<double> distances = <double>[
      for (final AssistantMemoryGraphNode node in graph.nodes)
        (layout.positions[node.id]! - center).distance,
    ];
    final List<int> buckets = _distanceBuckets(distances);
    final int occupied = buckets.where((int count) => count > 0).length;
    expect(
      occupied,
      greaterThanOrEqualTo(3),
      reason: '距离至少落在 3 个档位上，证明不是同一半径的环：$buckets',
    );
    final double maxDistance = distances.reduce(math.max);
    final double minDistance = distances.reduce(math.min);
    expect(maxDistance, greaterThan(0));
    expect(
      maxDistance - minDistance,
      greaterThan(size.shortestSide * .35),
      reason: '最近的节点与最远的节点要相距足够远，不能全挤在一个圆上',
    );
    final double outerHalf = distances
        .where((double distance) => distance > maxDistance / 2)
        .length
        .toDouble();
    expect(
      outerHalf / distances.length,
      greaterThan(.3),
      reason: '超过三分之一的节点落在远离中心的位置；同心环布局不会这样',
    );
  });

  test('项目圆点最大，模块按度数落在 14~20 之间', () {
    final AssistantMemoryGraphSnapshot graph = _denseGraph();
    final _Layout layout = _layout(graph, const Size(1220, 760));
    final double projectRadius = layout.radii['project:dense']!;
    for (final AssistantMemoryGraphNode node in graph.nodes) {
      if (node.kind == 'project') continue;
      expect(
        layout.radii[node.id]!,
        lessThan(projectRadius),
        reason: '${node.id} 的圆点不能比项目大',
      );
      switch (node.kind) {
        case 'module':
          expect(
            layout.radii[node.id]!,
            inInclusiveRange(13.1, 20.9),
            reason: '模块圆点按度数在 14~20 之间，只带透视的轻微缩放',
          );
        case 'entity':
          expect(layout.radii[node.id]!, inInclusiveRange(5.1, 6.9));
        case 'code-file' || 'code-symbol':
          expect(layout.radii[node.id]!, inInclusiveRange(6.1, 7.9));
        default:
          expect(
            layout.radii[node.id]!,
            inInclusiveRange(8.1, 9.9),
            reason: '记忆圆点约 9',
          );
      }
    }
  });

  test('多个项目按项目分簇，簇内仍是散布网络', () {
    const Size size = Size(1220, 760);
    final AssistantMemoryGraphSnapshot graph = _previewGraph();
    final _Layout layout = _layout(graph, size);
    final double middle = size.width / 2;
    // 项目按 id 排序后各占一格：trading 在左半、workbench 在右半。
    for (final AssistantMemoryGraphNode node in graph.nodes) {
      final Offset position = layout.positions[node.id]!;
      if (node.id == 'project:trading' ||
          node.id.startsWith('module:trading/')) {
        expect(position.dx, lessThan(middle), reason: '${node.id} 落在交易引擎那一格');
      }
      if (node.id == 'project:workbench' ||
          node.id.startsWith('module:workbench/')) {
        expect(position.dx, greaterThan(middle), reason: '${node.id} 落在工作台那一格');
      }
    }
    _expectNoOverlap(layout, graph.nodes);
    _expectInsideCanvas(layout, graph.nodes, size);
    for (final String projectId in <String>[
      'project:trading',
      'project:workbench',
    ]) {
      final Offset origin = layout.positions[projectId]!;
      final List<double> distances = <double>[
        for (final MapEntry<String, Offset> entry in layout.positions.entries)
          (entry.value - origin).distance,
      ];
      final List<int> buckets = _distanceBuckets(distances);
      expect(
        buckets.where((int count) => count > 0).length,
        greaterThanOrEqualTo(3),
        reason: '$projectId 簇内的节点同样是散布的：$buckets',
      );
    }
  });

  test('标签按左 → 右 → 下 → 上的顺序取第一个空位', () {
    const Size size = Size(800, 600);
    const Size label = Size(100, 13);
    final List<({String id, Rect rect})> drawn = layoutMemoryGraph2DLabels(
      items: <MemoryGraph2DLabel>[
        for (int index = 0; index < 5; index++)
          (
            id: 'n-$index',
            center: const Offset(400, 300),
            radius: 9,
            size: label,
            priority: 0,
            required: false,
            visible: true,
          ),
      ],
      size: size,
    );
    expect(drawn, hasLength(4), reason: '四个方位各放一个，第五个无处可放');
    const Offset center = Offset(400, 300);
    expect(_labelSide(drawn[0].rect, center, 9), 'left', reason: '第一个标签放左侧');
    expect(_labelSide(drawn[1].rect, center, 9), 'right', reason: '左侧被占后放右侧');
    expect(_labelSide(drawn[2].rect, center, 9), 'down', reason: '左右都被占后放下方');
    expect(_labelSide(drawn[3].rect, center, 9), 'up', reason: '只剩上方');
    for (int left = 0; left < drawn.length; left++) {
      for (int right = left + 1; right < drawn.length; right++) {
        expect(
          drawn[left].rect.inflate(-.01).overlaps(drawn[right].rect),
          isFalse,
          reason: '被画的标签互不相交',
        );
      }
    }
  });

  test('贴底的圆点让开底部状态行，标签改到上方', () {
    const Size size = Size(400, 300);
    // 圆点中心在状态行上方：左右两侧够放，正下方会被底部状态行挡住。
    const Offset center = Offset(200, 255);
    final List<({String id, Rect rect})> drawn = layoutMemoryGraph2DLabels(
      items: <MemoryGraph2DLabel>[
        for (int index = 0; index < 3; index++)
          (
            id: 'n-$index',
            center: center,
            radius: 6,
            size: const Size(80, 13),
            priority: 0,
            required: false,
            visible: true,
          ),
      ],
      size: size,
    );
    expect(drawn, hasLength(3), reason: '左侧、右侧与上方各放得下一个标签');
    expect(_labelSide(drawn[0].rect, center, 6), 'left');
    expect(_labelSide(drawn[1].rect, center, 6), 'right');
    expect(
      _labelSide(drawn[2].rect, center, 6),
      'up',
      reason: '下方被底部状态行挡住，标签改放到上方',
    );
    for (final ({String id, Rect rect}) item in drawn) {
      expect(item.rect.top, greaterThanOrEqualTo(0));
      expect(item.rect.bottom, lessThanOrEqualTo(size.height - _footerHeight));
      expect(item.rect.left, greaterThanOrEqualTo(0));
      expect(item.rect.right, lessThanOrEqualTo(size.width));
    }
  });

  test('密集图谱的标签互不相交，压在节点四周且不碰状态行', () {
    final AssistantMemoryGraphSnapshot snapshot = _denseGraph();
    final Set<String> placements = <String>{};
    for (final Size size in <Size>[
      const Size(1220, 760),
      const Size(640, 480),
    ]) {
      final List<({String id, Rect rect})> drawn = memoryGraph2DPlacedLabels(
        nodes: snapshot.nodes,
        edges: snapshot.edges,
        size: size,
      );
      final _Layout layout = _layout(snapshot, size);
      expect(drawn, isNotEmpty, reason: '$size 下至少画出项目与模块标签');
      for (int left = 0; left < drawn.length; left++) {
        final Rect rect = drawn[left].rect;
        expect(rect.left, greaterThanOrEqualTo(-.01));
        expect(rect.top, greaterThanOrEqualTo(-.01));
        expect(rect.right, lessThanOrEqualTo(size.width + .01));
        expect(
          rect.bottom,
          lessThanOrEqualTo(size.height - _footerHeight + .01),
          reason: '$size 下 ${drawn[left].id} 的标签压到底部状态行',
        );
        for (int right = left + 1; right < drawn.length; right++) {
          expect(
            rect.inflate(-.01).overlaps(drawn[right].rect),
            isFalse,
            reason: '$size 下 ${drawn[left].id} 与 ${drawn[right].id} 的标签相交',
          );
        }
        for (final AssistantMemoryGraphNode node in snapshot.nodes) {
          if (node.id == drawn[left].id) continue;
          expect(
            _rectHitsCircle(
              rect,
              layout.positions[node.id]!,
              layout.radii[node.id]!,
            ),
            isFalse,
            reason: '$size 下 ${drawn[left].id} 的标签压住 ${node.id} 的圆点',
          );
        }
      }
      // 标签落在节点四周，而不是一律挂在下方。
      final Set<String> sides = <String>{
        for (final ({String id, Rect rect}) label in drawn)
          _labelSide(
            label.rect,
            layout.positions[label.id]!,
            layout.radii[label.id]!,
          ),
      };
      expect(sides, isNot(contains('overlap')), reason: '标签不能压住自己的圆点');
      placements.addAll(sides);
      expect(
        sides.any((String side) => side == 'left' || side == 'right'),
        isTrue,
        reason: '$size 下至少有标签放在节点的左侧或右侧：$sides',
      );
    }
    expect(placements.length, greaterThanOrEqualTo(2), reason: '画布变窄时应能换边避让');
  });

  test('选中与悬停的标签始终画出', () {
    final AssistantMemoryGraphSnapshot snapshot = _denseGraph();
    final List<({String id, Rect rect})> drawn = memoryGraph2DPlacedLabels(
      nodes: snapshot.nodes,
      edges: snapshot.edges,
      size: const Size(420, 320),
      selectedId: 'memory:3',
      hoveredId: 'object:code:lib/f2.dart',
    );
    final Set<String> ids = <String>{
      for (final ({String id, Rect rect}) label in drawn) label.id,
    };
    expect(ids, contains('memory:3'), reason: '选中节点的标签必须有');
    expect(ids, contains('object:code:lib/f2.dart'), reason: '悬停节点的标签必须有');
  });

  test('节点中心移出视口后不画它的标签', () {
    const Size size = Size(640, 480);
    final AssistantMemoryGraphSnapshot snapshot = _denseGraph();
    final _Layout layout = _layout(snapshot, size);
    // 整幅画布向下平移一屏：所有节点中心都离开可视区，一条标签都不画。
    final List<({String id, Rect rect})> offscreen = memoryGraph2DPlacedLabels(
      nodes: snapshot.nodes,
      edges: snapshot.edges,
      size: size,
      viewport: const MemoryGraph2DViewport(pan: Offset(0, 600)),
    );
    expect(offscreen, isEmpty, reason: '节点中心在视口外时不画标签');

    // 只把一部分节点移出画布：画出来的标签只属于还在可视区内的节点。
    const MemoryGraph2DViewport viewport = MemoryGraph2DViewport(
      pan: Offset(0, 220),
    );
    final List<({String id, Rect rect})> partial = memoryGraph2DPlacedLabels(
      nodes: snapshot.nodes,
      edges: snapshot.edges,
      size: size,
      viewport: viewport,
    );
    final Offset center = size.center(Offset.zero);
    final double footerTop = size.height - _footerHeight;
    for (final ({String id, Rect rect}) label in partial) {
      final Offset screen = viewport.toScreen(
        layout.positions[label.id]!,
        center,
      );
      expect(
        screen.dy,
        inInclusiveRange(0, footerTop),
        reason: '${label.id} 的中心在视口外却画了标签',
      );
    }
    final List<String> hidden = <String>[
      for (final AssistantMemoryGraphNode node in snapshot.nodes)
        if (!partial.any((({String id, Rect rect}) item) => item.id == node.id))
          node.id,
    ];
    expect(hidden, isNotEmpty, reason: '平移后必然有节点离开可视区且没有标签');
  });

  test('标签优先级：选中与悬停最高，其次项目、模块、记忆、实体与对象', () {
    final AssistantMemoryGraphNode project = _node('p', 'project');
    final AssistantMemoryGraphNode module = _node('m', 'module');
    final AssistantMemoryGraphNode memory = _node('mem', 'fact');
    final AssistantMemoryGraphNode entity = _node('e', 'entity');
    final AssistantMemoryGraphNode object = _node('a', 'code-file');
    expect(memoryGraph2DLabelPriority(project), 3);
    expect(memoryGraph2DLabelPriority(module), 2);
    expect(memoryGraph2DLabelPriority(memory), 1);
    expect(memoryGraph2DLabelPriority(entity), 0);
    expect(memoryGraph2DLabelPriority(object), 0);
    expect(
      memoryGraph2DLabelPriority(project, selectedId: 'p'),
      4,
      reason: '选中节点的标签最高优先',
    );
    expect(
      memoryGraph2DLabelPriority(memory, hoveredId: 'mem'),
      4,
      reason: '悬停节点的标签同样最高优先',
    );
  });

  test('拖动平移中生效的选中与悬停都为空，松手后原样返回', () {
    final ({String? selectedId, String? hoveredId}) idle =
        memoryGraph2DEffectiveFocus(
          dragging: false,
          selectedId: 'memory:one',
          hoveredId: 'entity:code:lib/a.dart',
        );
    expect(idle.selectedId, 'memory:one');
    expect(idle.hoveredId, 'entity:code:lib/a.dart');

    final ({String? selectedId, String? hoveredId}) dragging =
        memoryGraph2DEffectiveFocus(
          dragging: true,
          selectedId: 'memory:one',
          hoveredId: 'entity:code:lib/a.dart',
        );
    expect(dragging.selectedId, isNull, reason: '拖动中不画选中特效');
    expect(dragging.hoveredId, isNull, reason: '拖动中不画悬停特效');

    final ({String? selectedId, String? hoveredId}) idleEmpty =
        memoryGraph2DEffectiveFocus(dragging: false);
    expect(idleEmpty.selectedId, isNull);
    expect(idleEmpty.hoveredId, isNull);
  });

  test('三维画布拖动旋转时同样释放选中特效，松手后恢复', () {
    // 三维画布与二维共用同一条「拖动中把选中当空」的规则，绘制时都经过它。
    expect(
      memoryGraphEffectiveSelectedId(dragging: false, selectedId: 'memory:one'),
      'memory:one',
    );
    expect(
      memoryGraphEffectiveSelectedId(dragging: true, selectedId: 'memory:one'),
      isNull,
      reason: '旋转画布期间不画选中环、半径加成与边强调',
    );
    expect(
      memoryGraphEffectiveSelectedId(dragging: false, selectedId: null),
      isNull,
    );
    expect(
      memoryGraphEffectiveSelectedId(dragging: true, selectedId: null),
      isNull,
    );
  });

  test('视图变换以指针为锚点缩放，缩放夹在 0.4~3 之间', () {
    const Offset center = Offset(320, 240);
    const Offset focal = Offset(400, 300);
    const MemoryGraph2DViewport viewport = MemoryGraph2DViewport.identity;
    final MemoryGraph2DViewport zoomed = viewport.zoomedAt(
      focal: focal,
      center: center,
      factor: 2,
    );
    expect(zoomed.scale, 2);
    expect(
      zoomed.toCanvas(focal, center),
      viewport.toCanvas(focal, center),
      reason: '指针下的画布内容在缩放前后不动',
    );
    expect(
      viewport.zoomedAt(focal: focal, center: center, factor: 100).scale,
      memoryGraph2DMaxScale,
    );
    expect(
      viewport.zoomedAt(focal: focal, center: center, factor: .001).scale,
      memoryGraph2DMinScale,
    );

    final MemoryGraph2DViewport panned = zoomed.panned(const Offset(10, -6));
    expect(panned.scale, zoomed.scale, reason: '平移不改缩放');
    expect(
      panned.toCanvas(focal, center) - zoomed.toCanvas(focal, center),
      const Offset(-5, 3),
      reason: '平移按缩放折算到画布坐标',
    );

    expect(memoryGraph2DZoomFactor(-120), greaterThan(1), reason: '上滚放大');
    expect(memoryGraph2DZoomFactor(120), lessThan(1), reason: '下滚缩小');
    expect(memoryGraph2DZoomFactor(0), 1);
  });

  testWidgets('二维视图渲染统计、标签与圆形按钮，点选回调命中圆点', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    var refreshed = false;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
        onRefresh: () => refreshed = true,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('个项目 · '), findsOneWidget);
    expect(find.textContaining('个对象'), findsWidgets);
    expect(find.byTooltip('复位视图'), findsOneWidget);
    expect(find.byTooltip('刷新图谱'), findsOneWidget);
    expect(find.text('工作台'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final _Layout layout = _layout(snapshot, tester.getSize(canvas));
    expect(layout.positions.containsKey('memory:one'), isTrue);
    await tester.tapAt(
      tester.getTopLeft(canvas) + layout.positions['memory:one']!,
    );
    await tester.pump();
    expect(tapped?.id, 'memory:one');

    await tester.tap(find.byTooltip('刷新图谱'));
    expect(refreshed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚轮缩放后同一节点相对画布中心的距离按比例变化', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final Offset center = size.center(Offset.zero);
    final _Layout layout = _layout(snapshot, size);
    final double factor = memoryGraph2DZoomFactor(-120);
    Offset scaled(Offset point) => center + (point - center) * factor;
    // 选择放大后仍在画布内，且旧位置已离开所有节点命中区的样本。
    final target = layout.positions.entries.firstWhere((candidate) {
      return (Offset.zero & size).contains(scaled(candidate.value)) &&
          layout.positions.entries.every((entry) {
            final radius = math.max(
              12.0,
              (layout.radii[entry.key]! + 5) * factor,
            );
            return (candidate.value - scaled(entry.value)).distance > radius;
          });
    });
    final Offset node = target.value;

    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(topLeft + center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pump();

    final Offset zoomed = scaled(node);
    expect((zoomed - center).distance, greaterThan((node - center).distance));

    tapped = null;
    await tester.tapAt(topLeft + node);
    await tester.pump();
    expect(tapped, isNull, reason: '放大后原来的位置已经不在命中半径内');

    await tester.tapAt(topLeft + zoomed);
    await tester.pump();
    expect(tapped?.id, target.key, reason: '缩放后节点落在按比例换算的位置上');
    expect(tester.takeException(), isNull);
  });

  testWidgets('缩放后标签只跟着节点移动，字号保持不变', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    // 选中项目根，它的标签必定绘制，方便观察缩放前后的字号与位置。
    await tester.pumpWidget(
      _harness(graph: snapshot, selectedId: 'project:project'),
    );
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final Size labelBefore = tester.getSize(find.text('工作台'));
    final Offset labelTopLeftBefore = tester.getTopLeft(find.text('工作台'));
    final TextStyle styleBefore = tester.widget<Text>(find.text('工作台')).style!;
    final TextStyle leafStyle = tester
        .widget<Text>(find.text('会话提交完成后再更新标签页'))
        .style!;
    expect(
      styleBefore.fontSize,
      greaterThan(leafStyle.fontSize!),
      reason: '项目标签字号比叶子大 1~2 号',
    );
    expect(styleBefore.fontWeight, FontWeight.w700, reason: '项目标签加粗');

    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    // 缩小视图：节点向指针锚点收拢，项目根的标签位置跟着变化且仍在画布内。
    final Offset focal = topLeft + Offset(size.width * .22, size.height * .24);
    await tester.sendEventToBinding(pointer.hover(focal));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pumpAndSettle();

    expect(find.text('工作台'), findsOneWidget);
    expect(tester.getSize(find.text('工作台')), labelBefore, reason: '标签字号不随缩放变化');
    expect(
      tester.getTopLeft(find.text('工作台')),
      isNot(equals(labelTopLeftBefore)),
      reason: '标签跟着节点一起移动',
    );
    expect(
      tester.widget<Text>(find.text('工作台')).style!.fontSize,
      styleBefore.fontSize,
      reason: '缩放不改变标签字号',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('悬停让被省略的标签重新显示，移开后再次省略', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _denseGraph();
    await tester.pumpWidget(
      _harness(graph: snapshot, size: const Size(420, 320)),
    );
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final _Layout layout = _layout(snapshot, size);
    final List<AssistantMemoryGraphNode> hidden = <AssistantMemoryGraphNode>[
      for (final AssistantMemoryGraphNode node in snapshot.nodes)
        if (find.text(node.title).evaluate().isEmpty) node,
    ];
    expect(hidden, isNotEmpty, reason: '密集小画布上必然有标签因放不下被省略');
    // 选一个位置上最近节点就是自己的节点，悬停不会被别的圆点抢走。
    final AssistantMemoryGraphNode target = hidden.firstWhere((
      AssistantMemoryGraphNode candidate,
    ) {
      final Offset position = layout.positions[candidate.id]!;
      var best = candidate.id;
      var bestDistance = double.infinity;
      for (final AssistantMemoryGraphNode other in snapshot.nodes) {
        final double distance =
            (layout.positions[other.id]! - position).distance;
        if (distance < bestDistance) {
          bestDistance = distance;
          best = other.id;
        }
      }
      return best == candidate.id;
    }, orElse: () => hidden.first);

    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(topLeft + layout.positions[target.id]!),
    );
    await tester.pump();
    expect(find.text(target.title), findsOneWidget, reason: '悬停节点的标签必须显示');

    await tester.sendEventToBinding(
      pointer.hover(topLeft + const Offset(2, 2)),
    );
    await tester.pump();
    expect(find.text(target.title), findsNothing, reason: '移开后回到省略状态');
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中与悬停的标签画在最上层', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    await tester.pumpWidget(
      _harness(graph: snapshot, selectedId: 'memory:one'),
    );
    await tester.pumpAndSettle();

    final List<String> order = <String>[
      for (final Element element in find.byType(Text).evaluate())
        if ((element.widget as Text).data case final String data) data,
    ];
    final int selected = order.indexOf('会话提交完成后再更新标签页');
    expect(selected, isNot(-1), reason: '选中的标签必须画出');
    for (final AssistantMemoryGraphNode node in snapshot.nodes) {
      if (node.id == 'memory:one') continue;
      final int other = order.indexOf(node.title);
      if (other == -1) continue;
      expect(
        selected,
        greaterThan(other),
        reason: '${node.title} 的标签应先画，选中的标签压在最上层',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖动平移时释放选中特效，松手后立即恢复', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    final List<String> selected = <String>[];
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        selectedId: 'memory:one',
        onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
      ),
    );
    await tester.pumpAndSettle();

    final ColorScheme colors = NotemarkTheme.dark().colorScheme;
    const String memoryTitle = '会话提交完成后再更新标签页';
    Color? labelColor() =>
        tester.widget<Text>(find.text(memoryTitle)).style?.color;
    expect(labelColor(), colors.onSurface, reason: '选中节点的标签用主文字色');

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Offset topLeft = tester.getTopLeft(canvas);
    final TestGesture drag = await tester.startGesture(
      topLeft + const Offset(24, 24),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(labelColor(), colors.onSurfaceVariant, reason: '拖动中按未选中绘制');
    expect(selected, isEmpty, reason: '拖动不回调 onSelect');

    await drag.up();
    await tester.pumpAndSettle();
    expect(labelColor(), colors.onSurface, reason: '松手后重新画选中特效');
    expect(selected, isEmpty, reason: '拖动结束也不把拖动当点选');
    expect(tester.takeException(), isNull);
  });

  testWidgets('空白拖拽只改变平移，复位视图后节点回到初始位置', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final _Layout layout = _layout(snapshot, size);
    const Offset delta = Offset(40, -24);
    final Offset node = layout.positions['memory:one']!;
    expect(node.dx + delta.dx, inInclusiveRange(20, size.width - 20));
    expect(node.dy + delta.dy, inInclusiveRange(20, size.height - 20));

    await _panBy(tester, topLeft + const Offset(30, 30), delta);

    tapped = null;
    await tester.tapAt(topLeft + node + delta);
    await tester.pump();
    expect(tapped?.id, 'memory:one', reason: '拖拽只搬动画布，节点跟着一起移动');

    await tester.tap(find.byTooltip('复位视图'));
    await tester.pumpAndSettle();
    tapped = null;
    await tester.tapAt(topLeft + node);
    await tester.pump();
    expect(tapped?.id, 'memory:one', reason: '复位后节点回到布局原位');

    tapped = null;
    await tester.tapAt(topLeft + node + delta);
    await tester.pump();
    expect(tapped, isNull, reason: '复位后不再保留拖动位移');
    expect(tester.takeException(), isNull);
  });

  testWidgets('空白处双击复位缩放与平移', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final _Layout layout = _layout(snapshot, size);
    final Offset node = layout.positions['memory:one']!;

    await _panBy(tester, topLeft + const Offset(30, 30), const Offset(-30, 20));
    // 叠加一次滚轮放大，双击空白要把缩放和平移一起复位。
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(topLeft + size.center(Offset.zero)),
    );
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pump();

    // 找一个没有圆点的空白点双击。
    Offset blank = const Offset(8, 6);
    for (final Offset candidate in <Offset>[
      const Offset(6, 6),
      Offset(size.width - 12, 6),
      Offset(6, size.height - 60),
    ]) {
      final bool hits = snapshot.nodes.any(
        (AssistantMemoryGraphNode item) =>
            (layout.positions[item.id]! - candidate).distance <
            layout.radii[item.id]! + 12,
      );
      if (hits) continue;
      blank = candidate;
      break;
    }
    await tester.tapAt(topLeft + blank);
    await tester.pump();
    await tester.tapAt(topLeft + blank);
    await tester.pumpAndSettle();

    tapped = null;
    await tester.tapAt(topLeft + node);
    await tester.pump();
    expect(tapped?.id, 'memory:one', reason: '双击空白复位到布局初始位置');
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口尺寸变化后重新布局并动画过渡', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        size: const Size(720, 560),
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    expect(tester.hasRunningAnimations, isTrue, reason: '尺寸变化后同样播放入场缓动');
    await tester.pumpAndSettle();

    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final _Layout layout = _layout(snapshot, tester.getSize(canvas));
    tapped = null;
    await tester.tapAt(
      tester.getTopLeft(canvas) + layout.positions['memory:one']!,
    );
    await tester.pump();
    expect(tapped?.id, 'memory:one', reason: '新尺寸下的布局目标位置可命中');
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion 下首帧即最终位置，不跑入场动画', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        disableAnimations: true,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final _Layout layout = _layout(snapshot, size);
    expect(tester.hasRunningAnimations, isFalse, reason: '减少动态效果时不跑入场动画');
    await tester.tapAt(
      tester.getTopLeft(canvas) + layout.positions['memory:one']!,
    );
    await tester.pump();
    expect(tapped?.id, 'memory:one', reason: '首帧就是最终位置');
    expect(tester.takeException(), isNull);
  });

  testWidgets('入场动画从簇中心缓动到目标位置，结束后不再跑帧', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    AssistantMemoryGraphNode? tapped;
    await tester.pumpWidget(
      _harness(
        graph: snapshot,
        onSelect: (AssistantMemoryGraphNode node) => tapped = node,
      ),
    );
    expect(tester.hasRunningAnimations, isTrue, reason: '入场缓动在首帧开始播放');
    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final _Layout layout = _layout(snapshot, size);
    final Offset center = size.center(Offset.zero);
    // 挑一个目标离簇中心最远的节点：动画首帧它还在中心，点目标位置点不中。
    final AssistantMemoryGraphNode far = snapshot.nodes.reduce(
      (AssistantMemoryGraphNode a, AssistantMemoryGraphNode b) =>
          (layout.positions[a.id]! - center).distance >
              (layout.positions[b.id]! - center).distance
          ? a
          : b,
    );
    final Offset farTarget = layout.positions[far.id]!;
    expect((farTarget - center).distance, greaterThan(24));
    await tester.tapAt(tester.getTopLeft(canvas) + farTarget);
    await tester.pump();
    expect(tapped, isNull, reason: '动画中间态里节点还没到目标位置');

    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse, reason: '动画结束后不再持续跑帧');
    tapped = null;
    await tester.tapAt(tester.getTopLeft(canvas) + farTarget);
    await tester.pump();
    expect(tapped?.id, far.id);
    expect(tester.takeException(), isNull);
  });

  testWidgets('平移把节点移出视口后不再画它的标签，复位后恢复', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    await tester.pumpWidget(_harness(graph: snapshot));
    await tester.pumpAndSettle();
    final Finder canvas = find.byType(AssistantMemoryGraph2D);
    final Size size = tester.getSize(canvas);
    final Offset topLeft = tester.getTopLeft(canvas);
    final _Layout layout = _layout(snapshot, size);
    expect(find.text('工作台'), findsOneWidget);

    await _panBy(tester, topLeft + const Offset(20, 20), const Offset(0, 480));

    final List<AssistantMemoryGraphNode> visible = <AssistantMemoryGraphNode>[
      for (final AssistantMemoryGraphNode node in snapshot.nodes)
        if (layout.positions[node.id]!.dy + 480 <=
                size.height - _footerHeight &&
            layout.positions[node.id]!.dy + 480 >= 0 &&
            layout.positions[node.id]!.dx >= 0 &&
            layout.positions[node.id]!.dx <= size.width)
          node,
    ];
    for (final AssistantMemoryGraphNode node in snapshot.nodes) {
      final bool shown = find.text(node.title).evaluate().isNotEmpty;
      final bool inView = visible.any(
        (AssistantMemoryGraphNode item) => item.id == node.id,
      );
      if (shown) {
        expect(inView, isTrue, reason: '${node.title} 在视口外却仍画了标签');
      }
    }
    expect(
      visible.length,
      lessThan(snapshot.nodes.length),
      reason: '平移后应有节点离开视口',
    );

    await tester.tap(find.byTooltip('复位视图'));
    await tester.pumpAndSettle();
    expect(find.text('工作台'), findsOneWidget, reason: '复位视图后标签重新出现');
    expect(tester.takeException(), isNull);
  });

  testWidgets('二维视图选中节点与拖动画布后复位都不抛异常', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot snapshot = _sample();
    Widget build(String? selectedId) => _harness(
      graph: snapshot,
      selectedId: selectedId,
      showRelations: selectedId == null,
    );
    await tester.pumpWidget(build(null));
    await tester.pumpAndSettle();
    await tester.pumpWidget(build('memory:one'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.drag(
      find.byType(AssistantMemoryGraph2D),
      const Offset(24, -14),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('复位视图'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('二维视图在没有对象时给出空状态', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SizedBox(
            width: 420,
            height: 320,
            child: AssistantMemoryGraph2D(
              graph: AssistantMemoryGraphSnapshot(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('当前范围没有对象。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('二维图谱按主题渲染并输出预览', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1220, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final List<(ThemeData, String, AssistantMemoryGraphSnapshot)> shots =
        <(ThemeData, String, AssistantMemoryGraphSnapshot)>[
          (
            NotemarkTheme.dark(),
            'memory-graph-2d-scatter-dense-dark.png',
            _denseGraph(),
          ),
          (
            NotemarkTheme.light(),
            'memory-graph-2d-scatter-dense-light.png',
            _denseGraph(),
          ),
          (
            NotemarkTheme.dark(),
            'memory-graph-2d-scatter-wide-dark.png',
            _wideGraph(),
          ),
          (
            NotemarkTheme.light(),
            'memory-graph-2d-scatter-wide-light.png',
            _wideGraph(),
          ),
        ];
    for (final (
          ThemeData theme,
          String name,
          AssistantMemoryGraphSnapshot graph,
        )
        in shots) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: RepaintBoundary(
              key: _previewKey,
              child: AssistantMemoryGraph2D(graph: graph),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // 主题切换走的是动效过渡，等过渡结束再取颜色。
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('个项目 · '), findsOneWidget);
      if (!_capturePreview) continue;
      await tester.runAsync(() async {
        final RenderRepaintBoundary boundary = tester
            .renderObject<RenderRepaintBoundary>(find.byKey(_previewKey));
        final ui.Image image = await boundary.toImage();
        try {
          final ByteData? data = await image.toByteData(
            format: ui.ImageByteFormat.png,
          );
          expect(data, isNotNull);
          final Directory output = Directory(
            p.normalize(p.absolute('../../dshtmp')),
          );
          await output.create(recursive: true);
          await File(p.join(output.path, name)).writeAsBytes(
            data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
        } finally {
          image.dispose();
        }
      });
    }
  });

  group('悬停树路径高亮', () {
    test('悬停深层节点：项目根经祖先链到该节点，再亮到全部子孙', () {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final path = memoryGraph2DHoverPath(snapshot, 'memory:one')!;
      expect(path.nodes, <String>{
        'project:project',
        'module:project/未分类',
        'memory:one',
        'entity:code:lib/a.dart',
        'object:code:lib/b.dart',
      }, reason: '祖先链 + 悬停节点 + 全部子孙，未相连的 db 对象不在路径上');
      expect(path.edges, <(String, String, String)>{
        ('project:project', 'module:project/未分类', '项目归属'),
        ('module:project/未分类', 'memory:one', '记忆归属'),
        // 提及边是实体→记忆，方向不变，仍按边本身进高亮集合。
        ('entity:code:lib/a.dart', 'memory:one', '提及'),
        ('memory:one', 'object:code:lib/b.dart', '对象引用'),
      });
    });

    test('悬停叶子节点只亮它到项目根的祖先链', () {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final path = memoryGraph2DHoverPath(snapshot, 'entity:code:lib/a.dart')!;
      expect(path.nodes, <String>{
        'project:project',
        'module:project/未分类',
        'memory:one',
        'entity:code:lib/a.dart',
      });
      expect(path.edges, hasLength(3), reason: '提及 + 记忆归属 + 项目归属');
    });

    test('悬停项目根时亮出整棵归属树，未归类的节点不在路径上', () {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final path = memoryGraph2DHoverPath(snapshot, 'project:project')!;
      expect(path.nodes, isNot(contains('object:db:orders')));
      expect(
        path.nodes,
        containsAll(<String>[
          'module:project/未分类',
          'memory:one',
          'entity:code:lib/a.dart',
          'object:code:lib/b.dart',
        ]),
      );
    });

    test('节点不在归属链上时退化为该节点与直接邻居', () {
      final AssistantMemoryGraphSnapshot loose = AssistantMemoryGraphSnapshot(
        nodes: <AssistantMemoryGraphNode>[
          _node('project:p', 'project', title: '项目'),
          _node('memory:m', 'fact', title: '记忆'),
          _node('entity:e', 'entity', title: '实体'),
        ],
        edges: const <AssistantMemoryGraphEdge>[
          AssistantMemoryGraphEdge('project:p', 'memory:m', '共现'),
          AssistantMemoryGraphEdge('entity:e', 'memory:m', '共现'),
        ],
      );
      final path = memoryGraph2DHoverPath(loose, 'memory:m')!;
      expect(path.nodes, <String>{'memory:m', 'project:p', 'entity:e'});
      expect(path.edges, hasLength(2), reason: '退化时高亮它相连的全部边');
      expect(memoryGraph2DHoverPath(loose, 'project:p')!.nodes, <String>{
        'project:p',
      }, reason: '没有归属子节点时路径只有它自己');
    });

    test('悬停节点为空或不在快照里时不淡化', () {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      expect(memoryGraph2DHoverPath(snapshot, null), isNull);
      expect(memoryGraph2DHoverPath(snapshot, 'missing'), isNull);
    });

    test('淡化插值：半程处于中间值，终态是 0.3', () {
      expect(memoryGraph2DHoverDim(0), 1);
      expect(memoryGraph2DHoverDim(1), closeTo(0.3, 1e-9));
      expect(memoryGraph2DHoverDim(.5), closeTo(0.65, 1e-9));
      // 超出区间夹取，避免动画末帧因反弹越过目标。
      expect(memoryGraph2DHoverDim(-1), 1);
      expect(memoryGraph2DHoverDim(2), closeTo(0.3, 1e-9));
    });

    testWidgets('悬停后路径内标签保持不透明，其它标签过渡到淡化终态', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      await tester.pumpWidget(_harness(graph: snapshot));
      await tester.pumpAndSettle();

      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);

      double labelOpacity(String text) => tester
          .widget<Opacity>(
            find
                .ancestor(of: find.text(text), matching: find.byType(Opacity))
                .first,
          )
          .opacity;

      expect(labelOpacity('orders'), 1, reason: '没有悬停时全部不透明');

      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        pointer.hover(topLeft + layout.positions['memory:one']!),
      );
      await tester.pump();
      // 过渡半程：淡化中的标签处于中间值。
      await tester.pump(const Duration(milliseconds: 80));
      final double mid = labelOpacity('orders');
      expect(mid, greaterThan(0.3), reason: '半程还没到终态');
      expect(mid, lessThan(1), reason: '半程已经开始淡化');
      expect(labelOpacity('会话提交完成后再更新标签页'), 1, reason: '路径上的标签不淡化');

      await tester.pumpAndSettle();
      expect(labelOpacity('orders'), closeTo(0.3, 1e-6));
      expect(labelOpacity('工作台'), 1, reason: '祖先链上的项目标签不淡化');
      expect(labelOpacity('会话提交完成后再更新标签页'), 1);

      await tester.sendEventToBinding(
        pointer.hover(topLeft + const Offset(2, 2)),
      );
      await tester.pumpAndSettle();
      expect(labelOpacity('orders'), 1, reason: '移开悬停后恢复');
      expect(tester.takeException(), isNull);
    });

    testWidgets('减少动态效果时悬停淡化立即到终态', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      await tester.pumpWidget(
        _harness(graph: snapshot, disableAnimations: true),
      );
      await tester.pumpAndSettle();
      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      double labelOpacity(String text) => tester
          .widget<Opacity>(
            find
                .ancestor(of: find.text(text), matching: find.byType(Opacity))
                .first,
          )
          .opacity;

      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        pointer.hover(topLeft + layout.positions['memory:one']!),
      );
      await tester.pump();
      expect(labelOpacity('orders'), closeTo(0.3, 1e-6), reason: '直接切换');
      await tester.sendEventToBinding(
        pointer.hover(topLeft + const Offset(2, 2)),
      );
      await tester.pump();
      expect(labelOpacity('orders'), 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('悬停淡化不削弱选中节点的标签', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      await tester.pumpWidget(
        _harness(graph: snapshot, selectedId: 'memory:one'),
      );
      await tester.pumpAndSettle();
      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      double labelOpacity(String text) => tester
          .widget<Opacity>(
            find
                .ancestor(of: find.text(text), matching: find.byType(Opacity))
                .first,
          )
          .opacity;

      final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
      // 悬停一个与选中节点不相连的节点：其余元素（含选中节点）按悬停淡化。
      await tester.sendEventToBinding(
        pointer.hover(topLeft + layout.positions['object:db:orders']!),
      );
      await tester.pumpAndSettle();
      expect(labelOpacity('会话提交完成后再更新标签页'), 1, reason: '选中态优先，悬停淡化不削弱选中节点');
      expect(labelOpacity('orders'), 1, reason: '被悬停的节点本身不淡化');
      expect(labelOpacity('工作台'), closeTo(0.3, 1e-6), reason: '选中与悬停之外的元素淡化');
      expect(tester.takeException(), isNull);
    });
  });

  group('拖动节点', () {
    testWidgets('拖动节点只移动该节点：其它节点不动、不触发点选', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final List<String> selected = <String>[];
      await tester.pumpWidget(
        _harness(
          graph: snapshot,
          onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
        ),
      );
      await tester.pumpAndSettle();
      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      const Offset delta = Offset(46, -34);
      final Offset node = layout.positions['memory:one']!;

      final TestGesture drag = await tester.startGesture(
        topLeft + node,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(4, 0));
      await drag.moveBy(delta);
      await tester.pump();
      expect(selected, isEmpty, reason: '拖动节点不触发点选');
      await drag.up();
      await tester.pumpAndSettle();

      // 节点停在新位置：点新位置选中它，点旧位置不再命中。
      await tester.tapAt(topLeft + node + delta);
      await tester.pump();
      expect(selected, <String>['memory:one'], reason: '节点留在拖动后的位置');
      selected.clear();
      await tester.tapAt(topLeft + node);
      await tester.pump();
      expect(selected, isEmpty, reason: '旧位置已经没有节点');

      // 其它节点没有跟着动：仍能在原位置点中。
      await tester.tapAt(topLeft + layout.positions['object:db:orders']!);
      await tester.pump();
      expect(selected, <String>['object:db:orders'], reason: '其它节点不动');
      expect(tester.takeException(), isNull);
    });

    testWidgets('空白拖动仍然只平移整幅画布', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final List<String> selected = <String>[];
      await tester.pumpWidget(
        _harness(
          graph: snapshot,
          onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
        ),
      );
      await tester.pumpAndSettle();
      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      const Offset delta = Offset(34, 22);

      await _panBy(tester, topLeft + const Offset(30, 30), delta);

      // 平移后节点整体跟着移动：在原位置加位移处点得中。
      await tester.tapAt(topLeft + layout.positions['memory:one']! + delta);
      await tester.pump();
      expect(selected, <String>['memory:one'], reason: '空白拖动只平移画布');
      expect(tester.takeException(), isNull);
    });

    testWidgets('复位视图与刷新图谱都会清掉节点位移', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final List<String> selected = <String>[];
      var refreshed = false;
      await tester.pumpWidget(
        _harness(
          graph: snapshot,
          onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
          onRefresh: () => refreshed = true,
        ),
      );
      await tester.pumpAndSettle();
      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      const Offset delta = Offset(40, 26);
      final Offset node = layout.positions['memory:one']!;

      Future<void> dragNode() async {
        final TestGesture drag = await tester.startGesture(
          topLeft + node,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveBy(const Offset(4, 0));
        await drag.moveBy(delta);
        await drag.up();
        await tester.pumpAndSettle();
      }

      await dragNode();
      selected.clear();
      await tester.tapAt(topLeft + node + delta);
      await tester.pump();
      expect(selected, <String>['memory:one'], reason: '先确认节点已被拖动');

      await tester.tap(find.byTooltip('复位视图'));
      await tester.pumpAndSettle();
      selected.clear();
      await tester.tapAt(topLeft + node);
      await tester.pump();
      expect(selected, <String>['memory:one'], reason: '复位视图清掉节点位移');

      await dragNode();
      await tester.tap(find.byTooltip('刷新图谱'));
      await tester.pumpAndSettle();
      expect(refreshed, isTrue);
      selected.clear();
      await tester.tapAt(topLeft + node);
      await tester.pump();
      expect(selected, <String>['memory:one'], reason: '刷新图谱清掉节点位移');
      expect(tester.takeException(), isNull);
    });

    testWidgets('拖动节点过程中释放选中/悬停特效，松手不抖', (WidgetTester tester) async {
      final AssistantMemoryGraphSnapshot snapshot = _sample();
      final List<String> selected = <String>[];
      await tester.pumpWidget(
        _harness(
          graph: snapshot,
          selectedId: 'memory:one',
          onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
        ),
      );
      await tester.pumpAndSettle();
      final ColorScheme colors = NotemarkTheme.dark().colorScheme;
      const String memoryTitle = '会话提交完成后再更新标签页';
      Color? labelColor() =>
          tester.widget<Text>(find.text(memoryTitle)).style?.color;
      expect(labelColor(), colors.onSurface, reason: '选中时用主文字色');

      final Finder canvas = find.byType(AssistantMemoryGraph2D);
      final Size size = tester.getSize(canvas);
      final Offset topLeft = tester.getTopLeft(canvas);
      final _Layout layout = _layout(snapshot, size);
      final Offset node = layout.positions['memory:one']!;
      final TestGesture drag = await tester.startGesture(
        topLeft + node,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(4, 0));
      await drag.moveBy(const Offset(18, 12));
      await tester.pump();
      expect(labelColor(), colors.onSurfaceVariant, reason: '拖动中释放选中特效');
      expect(selected, isEmpty);

      await drag.up();
      await tester.pumpAndSettle();
      expect(labelColor(), colors.onSurface, reason: '松手后恢复选中特效');
      // 松手后位置保持稳定：再等一帧不会跳回原位。
      final Offset settled = tester.getTopLeft(find.text(memoryTitle));
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getTopLeft(find.text(memoryTitle)), settled);
      expect(tester.takeException(), isNull);
    });
  });
}
