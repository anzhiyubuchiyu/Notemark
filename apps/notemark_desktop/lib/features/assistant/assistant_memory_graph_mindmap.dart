import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 思维导图缩放的上下限：滚轮与按钮都停在这段区间内。
@visibleForTesting
const double memoryGraphMindMapMinScale = .4;

@visibleForTesting
const double memoryGraphMindMapMaxScale = 2.5;

/// 滚轮缩放灵敏度：滚动量 120 约放大 1.2 倍。
const double _zoomSensitivity = .0015;

/// 「适应窗口」最多放大的倍数：对象很少时不把内容撑满整屏。
const double _fitMaxScale = 1.6;

/// 空白处平移手势接受的指针类型：触摸与鼠标拖拽。
///
/// 触控板双指平移/缩放由画布外层的 Listener 统一换算成增量；这里排除
/// [PointerDeviceKind.trackpad]，同一个手势不会被两层各应用一次。
const Set<PointerDeviceKind> _pointerDragDevices = <PointerDeviceKind>{
  PointerDeviceKind.touch,
  PointerDeviceKind.mouse,
  PointerDeviceKind.stylus,
  PointerDeviceKind.invertedStylus,
  PointerDeviceKind.unknown,
};

/// 根节点、一级模块与其余节点的行高。
const double _rootHeight = 46;
const double _branchModuleHeight = 36;
const double _nodeHeight = 34;

/// 兄弟节点之间与相邻项目簇之间的纵向间隔。
const double _siblingGap = 10;
const double _projectGap = 40;

/// 每层列宽与列间横向间隔：父节点右缘到子节点左缘之间留给曲线。
const double _rootColumnWidth = 208;
const double _branchColumnWidth = 250;
const double _leafColumnWidth = 224;
const double _columnGap = 64;

/// 画布四周留白。
const double _canvasPadding = 36;

/// 折叠按钮占用的右侧宽度与按钮直径。
const double _collapseZone = 22;
const double _collapseDiameter = 18;

/// 分支配色阶梯的槽位数：与 `memoryGraphMindMapBranchColors` 一一对应。
const int _branchToneCount = 8;

/// 没有项目根可用时的根节点标题。
const String _unspecifiedProjectTitle = '未关联项目';

/// 工作目录派生项目的标识前缀：`ws-` 加目录路径哈希，不是给人读的名字。
const String _workspaceProjectPrefix = 'ws-';

/// 参与思维导图的记忆节点类型。
const Set<String> _memoryKinds = <String>{
  'memory',
  'fact',
  'preference',
  'decision',
};

/// 认知对象节点类型。
const Set<String> _cognitionKinds = <String>{
  'object',
  'code-file',
  'code-symbol',
};

/// 归属类关系：边的两端就是父子。
const Set<String> _ownershipRelations = <String>{
  '项目归属',
  '模块层级',
  '记忆归属',
  '手动归属',
};

/// 对象关系：模块是导航归类的父节点，记忆是对象引用的父节点，认知对象是子节点。
const Set<String> _objectRelations = <String>{'模块归类', '对象引用'};

/// 实体挂到记忆上的关系名。
const String _mentionRelation = '提及';

/// 项目根节点的 id 前缀。
const String _projectPrefix = 'project:';

/// 模块节点的 id 前缀。
const String _modulePrefix = 'module:';

/// 模块路径的规范形式：统一分隔符、去掉空段。
String _normalizeModulePath(String path) {
  final List<String> parts = <String>[
    for (final String part in path.trim().replaceAll('\\', '/').split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ];
  return parts.join('/');
}

/// 项目下的模块节点 id：模块路径按项目隔离。
String _moduleNodeId(String projectId, String modulePath) => projectId.isEmpty
    ? '$_modulePrefix$modulePath'
    : '$_modulePrefix$projectId/$modulePath';

bool _isProjectNode(AssistantMemoryGraphNode node) =>
    node.kind == 'project' || node.id.startsWith(_projectPrefix);

bool _isModuleNode(AssistantMemoryGraphNode node) =>
    node.kind == 'module' || node.id.startsWith(_modulePrefix);

bool _isMemoryNode(AssistantMemoryGraphNode node) =>
    _memoryKinds.contains(node.kind) || node.record != null;

bool _isEntityNode(AssistantMemoryGraphNode node) => node.kind == 'entity';

/// 思维导图里的一格：节点矩形、层级、父节点与所属分支。
class MemoryGraphMindMapNode {
  const MemoryGraphMindMapNode({
    required this.id,
    required this.title,
    required this.kind,
    required this.rect,
    required this.depth,
    required this.parentId,
    required this.colorIndex,
    required this.collapsed,
    required this.hasChildren,
  });

  final String id;
  final String title;
  final String kind;

  /// 节点在画布坐标里的矩形；根节点是文本块，其余是 pill。
  final Rect rect;

  /// 层级：项目根 0，一级模块 1，逐层加一。
  final int depth;

  /// 父节点 id；项目根为空。
  final String? parentId;

  /// 一级分支的调色索引；子孙沿用所属一级分支的索引，根节点为 -1。
  final int colorIndex;

  /// 该节点当前是否折叠。
  final bool collapsed;

  /// 该节点在完整树里是否有子节点：折叠后依然为 true。
  final bool hasChildren;

  @override
  bool operator ==(Object other) =>
      other is MemoryGraphMindMapNode &&
      other.id == id &&
      other.title == title &&
      other.kind == kind &&
      other.rect == rect &&
      other.depth == depth &&
      other.parentId == parentId &&
      other.colorIndex == colorIndex &&
      other.collapsed == collapsed &&
      other.hasChildren == hasChildren;

  @override
  int get hashCode => Object.hash(
    id,
    title,
    kind,
    rect,
    depth,
    parentId,
    colorIndex,
    collapsed,
    hasChildren,
  );
}

/// 思维导图的一条树线：父节点右缘到子节点左缘。
class MemoryGraphMindMapEdge {
  const MemoryGraphMindMapEdge({
    required this.fromId,
    required this.toId,
    required this.colorIndex,
  });

  final String fromId;
  final String toId;

  /// 曲线使用的分支配色索引。
  final int colorIndex;

  @override
  bool operator ==(Object other) =>
      other is MemoryGraphMindMapEdge &&
      other.fromId == fromId &&
      other.toId == toId &&
      other.colorIndex == colorIndex;

  @override
  int get hashCode => Object.hash(fromId, toId, colorIndex);
}

/// 一次布局的结果：可见节点、树线与画布尺寸。
class MemoryGraphMindMapLayout {
  const MemoryGraphMindMapLayout({
    required this.nodes,
    required this.edges,
    required this.size,
  });

  final List<MemoryGraphMindMapNode> nodes;
  final List<MemoryGraphMindMapEdge> edges;

  /// 画布内容的整体尺寸，已包含四周留白。
  final Size size;

  MemoryGraphMindMapNode? nodeOf(String id) {
    for (final MemoryGraphMindMapNode node in nodes) {
      if (node.id == id) return node;
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (other is! MemoryGraphMindMapLayout) return false;
    if (other.size != size ||
        other.nodes.length != nodes.length ||
        other.edges.length != edges.length) {
      return false;
    }
    for (int index = 0; index < nodes.length; index++) {
      if (nodes[index] != other.nodes[index]) return false;
    }
    for (int index = 0; index < edges.length; index++) {
      if (edges[index] != other.edges[index]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(Object.hashAll(nodes), Object.hashAll(edges), size);
}

/// 分支配色表：收敛为单陶土主色与中性灰的 8 档明度阶梯，保留 0–7 索引契约。
@visibleForTesting
List<Color> memoryGraphMindMapBranchColors(ColorScheme colors) => <Color>[
  colors.primary,
  Color.lerp(colors.surfaceContainerLowest, colors.onSurfaceVariant, 0.85)!,
  Color.lerp(colors.surfaceContainerLowest, colors.primary, 0.72)!,
  Color.lerp(colors.surfaceContainerLowest, colors.onSurfaceVariant, 0.68)!,
  Color.lerp(colors.surfaceContainerLowest, colors.primary, 0.56)!,
  Color.lerp(colors.surfaceContainerLowest, colors.onSurface, 0.62)!,
  Color.lerp(colors.surfaceContainerLowest, colors.primary, 0.42)!,
  Color.lerp(colors.surfaceContainerLowest, colors.onSurfaceVariant, 0.52)!,
];

/// 滚轮滚动量换算成缩放倍数。
@visibleForTesting
double memoryGraphMindMapZoomFactor(double scrollDelta) =>
    math.exp(-scrollDelta * _zoomSensitivity);

/// 拖动平移（含从卡片上起拖）期间生效的选中 id：拖动中按未选中绘制。
///
/// 拖动时画面要读成「在搬画布」而不是「在拖元素」，所以 pill 与项目根大字都不画
/// 选中配色与描边；松手后原样返回，页面级选中状态与右侧证据侧栏不受影响。
@visibleForTesting
String? memoryGraphMindMapEffectiveSelectedId({
  required String? selectedId,
  required bool dragging,
}) => dragging ? null : selectedId;

/// 项目标识是不是给人读的：工作目录派生的 id 是路径哈希，不是给人读的名字。
bool _isOpaqueProjectId(String projectId) =>
    projectId.startsWith(_workspaceProjectPrefix);

/// 一个候选项目名能不能直接当根标题：空串与项目裸标识都不算可读。
bool _isReadableProjectTitle(String candidate, String projectId) {
  final String name = candidate.trim();
  if (name.isEmpty || name == projectId) return false;
  return !_isOpaqueProjectId(name);
}

/// 项目根的显示标题：取第一个可读的候选，没有可读名时用可读兜底。
///
/// 候选顺序是登记的项目显示名 → 节点现用标题；都没有可读名时，「未关联项目」
/// 用固定文案，工作目录派生的 `ws-` 哈希标识只留末尾 4 位（「项目 5fch」），
/// 其余标识原样显示。任何情况下都不把完整的 `ws-` 裸标识当标题。
@visibleForTesting
String memoryGraphMindMapProjectTitle({
  required String projectId,
  Map<String, String> projectNames = const <String, String>{},
  String? currentTitle,
}) {
  for (final String? candidate in <String?>[
    projectNames[projectId],
    currentTitle,
  ]) {
    if (candidate != null && _isReadableProjectTitle(candidate, projectId)) {
      return candidate.trim();
    }
  }
  final String id = projectId.trim();
  if (id.isEmpty || id == ProjectDescriptor.defaultId) {
    return _unspecifiedProjectTitle;
  }
  if (_isOpaqueProjectId(id)) {
    return '项目 ${id.substring(math.max(0, id.length - 4))}';
  }
  return id;
}

/// 树里的一个节点：节点数据、层级、分支与已展开的子节点。
class _MindMapItem {
  _MindMapItem({
    required this.node,
    required this.depth,
    required this.colorIndex,
    required this.parentId,
    required this.hasChildren,
  });

  final AssistantMemoryGraphNode node;
  final int depth;
  final int colorIndex;
  final String? parentId;

  /// 完整树里的子节点数量标记：折叠时子节点不展开，标记仍保留。
  final bool hasChildren;
  final List<_MindMapItem> children = <_MindMapItem>[];
}

/// 项目根：显式项目节点；没有项目节点时按项目归属合成一个根。
List<AssistantMemoryGraphNode> _mindMapRoots(
  Map<String, AssistantMemoryGraphNode> byId,
  AssistantMemoryGraphSnapshot graph,
) {
  if (byId.isEmpty) return const <AssistantMemoryGraphNode>[];
  final List<AssistantMemoryGraphNode> explicit =
      <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in byId.values)
          if (_isProjectNode(node)) node,
      ]..sort(
        (AssistantMemoryGraphNode left, AssistantMemoryGraphNode right) =>
            left.id.compareTo(right.id),
      );
  if (explicit.isNotEmpty) {
    return <AssistantMemoryGraphNode>[
      for (final AssistantMemoryGraphNode node in explicit)
        AssistantMemoryGraphNode(
          id: node.id,
          title: memoryGraphMindMapProjectTitle(
            projectId: node.projectId,
            projectNames: graph.projectNames,
            currentTitle: node.title,
          ),
          kind: node.kind,
          projectId: node.projectId,
          executing: node.executing,
        ),
    ];
  }

  // 聚焦画布可能只截取了某次聚焦的邻居节点：项目根不在其中时按节点或快照里的
  // 项目归属补出根，否则整张图会没有起点。根标题按项目显示名取，聚焦画布
  // 仍要保留项目显示名，思维导图据此合成项目根。
  final Set<String> projectIds = <String>{
    for (final AssistantMemoryGraphNode node in byId.values)
      if (node.projectId.isNotEmpty && !_isProjectNode(node)) node.projectId,
  };
  if (projectIds.isEmpty) projectIds.addAll(graph.projects);
  final List<String> ordered = projectIds.toList()..sort();
  if (ordered.isEmpty) {
    // 快照里连项目归属也没有：补一个兜底根，对象仍然可见可点。
    return const <AssistantMemoryGraphNode>[
      AssistantMemoryGraphNode(
        id: 'project:',
        title: _unspecifiedProjectTitle,
        kind: 'project',
      ),
    ];
  }
  return <AssistantMemoryGraphNode>[
    for (final String projectId in ordered)
      AssistantMemoryGraphNode(
        id: '$_projectPrefix$projectId',
        title: memoryGraphMindMapProjectTitle(
          projectId: projectId,
          projectNames: graph.projectNames,
        ),
        kind: 'project',
        projectId: projectId,
      ),
  ];
}

/// 节点挂到本簇项目的根：优先按项目归属找根，只有一个根时就用它。
AssistantMemoryGraphNode? _projectRootFor(
  AssistantMemoryGraphNode node,
  List<AssistantMemoryGraphNode> roots,
) {
  if (roots.isEmpty) return null;
  if (node.projectId.isNotEmpty) {
    for (final AssistantMemoryGraphNode root in roots) {
      if (root.projectId == node.projectId ||
          root.id == '$_projectPrefix${node.projectId}') {
        return root;
      }
    }
  }
  return roots.first;
}

/// 从归属边推出父子关系；先到的父边优先，保证同一输入得到同一棵树。
Map<String, String> _resolveMindMapParents(
  AssistantMemoryGraphSnapshot graph,
  Map<String, AssistantMemoryGraphNode> byId,
  List<AssistantMemoryGraphNode> roots,
) {
  final Map<String, String> parents = <String, String>{};

  void link(String? parentId, String? childId) {
    if (parentId == null || childId == null || parentId == childId) return;
    if (!byId.containsKey(parentId) || !byId.containsKey(childId)) return;
    if (_isProjectNode(byId[childId]!)) return;
    parents.putIfAbsent(childId, () => parentId);
  }

  void linkEdge(AssistantMemoryGraphEdge edge) {
    final AssistantMemoryGraphNode? from = byId[edge.from];
    final AssistantMemoryGraphNode? to = byId[edge.to];
    if (from == null || to == null || from.id == to.id) return;
    switch (edge.relation) {
      case '项目归属':
        if (_isProjectNode(from) && !_isProjectNode(to)) {
          link(from.id, to.id);
        } else if (_isProjectNode(to) && !_isProjectNode(from)) {
          link(to.id, from.id);
        }
      case '模块层级':
        // 模块路径更短的一侧是父级；路径不可比时沿用边的方向。
        if (from.module.isNotEmpty &&
            to.module.isNotEmpty &&
            from.module.startsWith('${to.module}/')) {
          link(to.id, from.id);
        } else if (from.module.isNotEmpty &&
            to.module.isNotEmpty &&
            to.module.startsWith('${from.module}/')) {
          link(from.id, to.id);
        } else {
          link(from.id, to.id);
        }
      case '记忆归属':
      case '手动归属':
        if (_isModuleNode(from)) {
          link(from.id, to.id);
        } else if (_isModuleNode(to)) {
          link(to.id, from.id);
        }
      case '模块归类':
        if (_isModuleNode(from)) {
          link(from.id, to.id);
        } else if (_isModuleNode(to)) {
          link(to.id, from.id);
        }
      case '对象引用':
        if (_isMemoryNode(from)) {
          link(from.id, to.id);
        } else if (_isMemoryNode(to)) {
          link(to.id, from.id);
        }
      case _mentionRelation:
        // 「提及」边的方向是实体 → 记忆：父是记忆。
        if (_isMemoryNode(to)) {
          link(to.id, from.id);
        } else if (_isMemoryNode(from)) {
          link(from.id, to.id);
        }
    }
  }

  for (final AssistantMemoryGraphEdge edge in graph.edges) {
    if (_ownershipRelations.contains(edge.relation)) linkEdge(edge);
  }
  for (final AssistantMemoryGraphEdge edge in graph.edges) {
    if (_objectRelations.contains(edge.relation)) linkEdge(edge);
  }
  for (final AssistantMemoryGraphEdge edge in graph.edges) {
    if (edge.relation == _mentionRelation) linkEdge(edge);
  }

  // 没有父边的节点挂到本簇项目根：模块先按已存在的模块前缀找父级，
  // 其余的（记忆、实体、认知对象与找不到父模块的模块）落到项目根。
  final List<AssistantMemoryGraphNode> ordered = byId.values.toList()
    ..sort(
      (AssistantMemoryGraphNode left, AssistantMemoryGraphNode right) =>
          left.id.compareTo(right.id),
    );
  for (final AssistantMemoryGraphNode node in ordered) {
    if (_isProjectNode(node) || parents.containsKey(node.id)) continue;
    if (_isModuleNode(node) && node.module.isNotEmpty) {
      final AssistantMemoryGraphNode? ancestor = _moduleAncestorOf(node, byId);
      if (ancestor != null) {
        link(ancestor.id, node.id);
        continue;
      }
    }
    final AssistantMemoryGraphNode? root = _projectRootFor(node, roots);
    link(root?.id, node.id);
  }
  return parents;
}

/// 模块路径里已存在的最近一层父模块。
AssistantMemoryGraphNode? _moduleAncestorOf(
  AssistantMemoryGraphNode node,
  Map<String, AssistantMemoryGraphNode> byId,
) {
  final List<String> parts = node.module.split('/');
  for (int length = parts.length - 1; length >= 1; length--) {
    final String path = parts.take(length).join('/');
    final String id = _moduleNodeId(node.projectId, _normalizeModulePath(path));
    final AssistantMemoryGraphNode? candidate = byId[id];
    if (candidate != null && candidate.id != node.id) return candidate;
  }
  return null;
}

/// 兄弟节点的固定顺序：模块按路径在前，记忆、实体与对象按 id 在后。
int _compareMindMapSiblings(
  AssistantMemoryGraphNode left,
  AssistantMemoryGraphNode right,
) {
  int rank(AssistantMemoryGraphNode node) {
    if (_isModuleNode(node)) return 0;
    if (_isMemoryNode(node)) return 1;
    if (_isEntityNode(node)) return 2;
    return 3;
  }

  final int byRank = rank(left).compareTo(rank(right));
  if (byRank != 0) return byRank;
  if (_isModuleNode(left) && _isModuleNode(right)) {
    final int byPath = left.module.compareTo(right.module);
    if (byPath != 0) return byPath;
  }
  return left.id.compareTo(right.id);
}

/// 按层级取列宽。
double _columnWidthOf(int depth) => switch (depth) {
  0 => _rootColumnWidth,
  1 => _branchColumnWidth,
  _ => _leafColumnWidth,
};

/// 列起点：根在最左，每层向右累加列宽与间隔。
double _columnXOf(int depth) {
  double x = _canvasPadding;
  for (int level = 0; level < depth; level++) {
    x += _columnWidthOf(level) + _columnGap;
  }
  return x;
}

/// 节点矩形的宽度：根节点整列，其余为折叠按钮留出右侧空间。
double _rectWidthOf(int depth) =>
    depth == 0 ? _rootColumnWidth : _columnWidthOf(depth) - _collapseZone;

/// 节点矩形的高度。
double _heightOfNode(_MindMapItem item) => switch (item.depth) {
  0 => _rootHeight,
  1 => _isModuleNode(item.node) ? _branchModuleHeight : _nodeHeight,
  _ => _nodeHeight,
};

/// 横向思维导图布局：项目根在左，模块与叶子逐列向右展开。
///
/// 纯函数：同一份图谱与同一个折叠集合总得到同一份布局；折叠节点的子孙
/// 不出现在结果里，节点的 [MemoryGraphMindMapNode.hasChildren] 仍保留。
@visibleForTesting
MemoryGraphMindMapLayout layoutMemoryGraphMindMap({
  required AssistantMemoryGraphSnapshot graph,
  Set<String> collapsed = const <String>{},
}) {
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in graph.nodes) node.id: node,
      };
  final List<AssistantMemoryGraphNode> roots = _mindMapRoots(byId, graph);
  if (roots.isEmpty) {
    return const MemoryGraphMindMapLayout(
      nodes: <MemoryGraphMindMapNode>[],
      edges: <MemoryGraphMindMapEdge>[],
      size: Size.square(_canvasPadding * 2),
    );
  }
  // 根节点是思维导图里项目标题的唯一来源：显式项目节点也换成归一过标题的那份，
  // 布局与点击都不会再读到裸标识。
  for (final AssistantMemoryGraphNode root in roots) {
    byId[root.id] = root;
  }

  final Map<String, String> parents = _resolveMindMapParents(
    graph,
    byId,
    roots,
  );
  final Map<String, List<String>> childrenOf = <String, List<String>>{
    for (final String id in byId.keys) id: <String>[],
  };
  for (final MapEntry<String, String> entry in parents.entries) {
    if (!byId.containsKey(entry.key) || !byId.containsKey(entry.value)) {
      continue;
    }
    childrenOf[entry.value]!.add(entry.key);
  }
  for (final List<String> children in childrenOf.values) {
    children.sort(
      (String left, String right) =>
          _compareMindMapSiblings(byId[left]!, byId[right]!),
    );
  }

  final Map<String, _MindMapItem> items = <String, _MindMapItem>{};
  final List<_MindMapItem> forest = <_MindMapItem>[];
  final Set<String> visited = <String>{};

  /// 折叠节点的子孙：不进入布局，也不再被后补成孤儿挂回项目根。
  final Set<String> hidden = <String>{};

  _MindMapItem wrap(String id, int depth, int colorIndex, [String? parentId]) =>
      items[id] = _MindMapItem(
        node: byId[id]!,
        depth: depth,
        colorIndex: colorIndex,
        parentId: parentId,
        hasChildren: childrenOf[id]!.isNotEmpty,
      );

  void markHidden(String id) {
    for (final String childId in childrenOf[id]!) {
      if (hidden.add(childId)) markHidden(childId);
    }
  }

  void expand(_MindMapItem item) {
    if (collapsed.contains(item.node.id)) {
      markHidden(item.node.id);
      return;
    }
    final List<String> children = childrenOf[item.node.id]!;
    for (int index = 0; index < children.length; index++) {
      final String childId = children[index];
      if (visited.contains(childId) || hidden.contains(childId)) continue;
      visited.add(childId);
      // 一级分支各取一种颜色，更深层沿用所属一级分支的颜色。
      final int colorIndex = item.depth == 0
          ? index % _branchToneCount
          : item.colorIndex;
      final _MindMapItem child = wrap(
        childId,
        item.depth + 1,
        colorIndex,
        item.node.id,
      );
      item.children.add(child);
      expand(child);
    }
  }

  for (final AssistantMemoryGraphNode root in roots) {
    if (visited.contains(root.id)) continue;
    visited.add(root.id);
    final _MindMapItem item = wrap(root.id, 0, -1);
    forest.add(item);
    expand(item);
  }

  // 缺父边或成环而没被任何根连到的节点挂到第一个项目根，保证不丢节点。
  final List<String> orphans =
      <String>[
        for (final AssistantMemoryGraphNode node in byId.values)
          if (!visited.contains(node.id) &&
              !hidden.contains(node.id) &&
              !_isProjectNode(node))
            node.id,
      ]..sort(
        (String left, String right) =>
            _compareMindMapSiblings(byId[left]!, byId[right]!),
      );
  if (orphans.isNotEmpty && forest.isNotEmpty) {
    final _MindMapItem root = forest.first;
    for (final String id in orphans) {
      if (visited.contains(id) || hidden.contains(id)) continue;
      visited.add(id);
      final _MindMapItem item = wrap(
        id,
        1,
        root.children.length % _branchToneCount,
        root.node.id,
      );
      root.children.add(item);
      expand(item);
    }
    root.children.sort(
      (_MindMapItem left, _MindMapItem right) =>
          _compareMindMapSiblings(left.node, right.node),
    );
  }

  final Map<String, Rect> rects = <String, Rect>{};
  final Map<String, double> extents = <String, double>{};

  double measure(_MindMapItem item) {
    final double height = _heightOfNode(item);
    if (item.children.isEmpty) return extents[item.node.id] = height;
    double total = 0;
    for (int index = 0; index < item.children.length; index++) {
      total += measure(item.children[index]) + (index == 0 ? 0 : _siblingGap);
    }
    return extents[item.node.id] = math.max(height, total);
  }

  final List<MemoryGraphMindMapEdge> edges = <MemoryGraphMindMapEdge>[];

  void place(_MindMapItem item, double top) {
    final double height = _heightOfNode(item);
    final double extent = extents[item.node.id]!;
    double centerY;
    if (item.children.isEmpty) {
      centerY = top + extent / 2;
    } else {
      double childTotal = 0;
      for (int index = 0; index < item.children.length; index++) {
        childTotal +=
            extents[item.children[index].node.id]! +
            (index == 0 ? 0 : _siblingGap);
      }
      double cursor = top + (extent - childTotal) / 2;
      double firstCenter = 0;
      double lastCenter = 0;
      for (int index = 0; index < item.children.length; index++) {
        final _MindMapItem child = item.children[index];
        edges.add(
          MemoryGraphMindMapEdge(
            fromId: item.node.id,
            toId: child.node.id,
            colorIndex: child.colorIndex,
          ),
        );
        place(child, cursor);
        final double childExtent = extents[child.node.id]!;
        final double childCenter = cursor + childExtent / 2;
        if (index == 0) firstCenter = childCenter;
        lastCenter = childCenter;
        cursor += childExtent + _siblingGap;
      }
      centerY = (firstCenter + lastCenter) / 2;
    }
    rects[item.node.id] = Rect.fromLTWH(
      _columnXOf(item.depth),
      centerY - height / 2,
      _rectWidthOf(item.depth),
      height,
    );
  }

  final List<MemoryGraphMindMapNode> nodes = <MemoryGraphMindMapNode>[];
  void collect(_MindMapItem item) {
    final Rect rect = rects[item.node.id]!;
    nodes.add(
      MemoryGraphMindMapNode(
        id: item.node.id,
        title: item.node.title,
        kind: item.node.kind,
        rect: rect,
        depth: item.depth,
        parentId: item.parentId,
        colorIndex: item.colorIndex,
        collapsed: collapsed.contains(item.node.id),
        hasChildren: item.hasChildren,
      ),
    );
    for (final _MindMapItem child in item.children) {
      collect(child);
    }
  }

  double cursorTop = _canvasPadding;
  for (final _MindMapItem root in forest) {
    measure(root);
    place(root, cursorTop);
    cursorTop += extents[root.node.id]! + _projectGap;
    collect(root);
  }

  double maxRight = 0;
  double maxBottom = 0;
  for (final MapEntry<String, Rect> entry in rects.entries) {
    final _MindMapItem? item = items[entry.key];
    final double right =
        entry.value.right + ((item?.hasChildren ?? false) ? _collapseZone : 0);
    maxRight = math.max(maxRight, right);
    maxBottom = math.max(maxBottom, entry.value.bottom);
  }
  final Size size = Size(
    maxRight + _canvasPadding,
    math.max(maxBottom + _canvasPadding, _canvasPadding * 2),
  );
  return MemoryGraphMindMapLayout(
    nodes: List<MemoryGraphMindMapNode>.unmodifiable(nodes),
    edges: List<MemoryGraphMindMapEdge>.unmodifiable(edges),
    size: size,
  );
}

/// 横向思维导图：根节点纯文本，一级分支是模块，叶子是记忆、实体与认知对象。
///
/// 画布只读同一份图谱快照：项目根在最左列，模块按路径逐层向右，记忆挂在
/// 所属模块，实体挂在提及它的记忆，认知对象挂在模块或记忆上。有子节点的
/// 节点右侧有加减号圆钮，折叠后子孙整体隐藏。滚轮以指针为锚点缩放、拖拽
/// 平移、双击空白或右下角按钮回到适应窗口。
class AssistantMemoryGraphMindMap extends StatefulWidget {
  const AssistantMemoryGraphMindMap({
    super.key,
    required this.graph,
    this.selectedId,
    this.onSelect,
    this.onRefresh,
    this.showRelations = true,
  });

  final AssistantMemoryGraphSnapshot graph;
  final String? selectedId;
  final ValueChanged<AssistantMemoryGraphNode>? onSelect;
  final VoidCallback? onRefresh;

  /// 是否在树线之外额外画出非树关系（对象引用、共现等）。
  final bool showRelations;

  @override
  State<AssistantMemoryGraphMindMap> createState() =>
      _AssistantMemoryGraphMindMapState();
}

class _AssistantMemoryGraphMindMapState
    extends State<AssistantMemoryGraphMindMap> {
  /// 已折叠的节点 id：折叠后子孙不出现在布局里。
  final Set<String> _collapsed = <String>{};

  double _scale = 1;
  Offset _pan = Offset.zero;
  Size _viewport = Size.zero;
  String? _fitKey;
  MemoryGraphMindMapLayout? _layout;
  bool _dragging = false;

  /// 触控板双指手势的上一帧状态：收缩/平移都按增量应用。
  double _gestureScale = 1;
  Offset _gesturePan = Offset.zero;

  /// 双击落点：双击空白复位视图时用它判断有没有点在节点上。
  Offset _lastTapPosition = Offset.zero;

  @override
  void didUpdateWidget(covariant AssistantMemoryGraphMindMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.graph, widget.graph)) {
      final Set<String> ids = <String>{
        for (final AssistantMemoryGraphNode node in widget.graph.nodes) node.id,
      };
      _collapsed.removeWhere((String id) => !ids.contains(id));
    }
  }

  void _applyFit(Size layoutSize, Size viewport) {
    final double width = math.max(layoutSize.width, 1);
    final double height = math.max(layoutSize.height, 1);
    final double fit = math.min(
      math.min(viewport.width / width, viewport.height / height),
      _fitMaxScale,
    );
    _scale = fit.clamp(memoryGraphMindMapMinScale, memoryGraphMindMapMaxScale);
    _pan = Offset(
      (viewport.width - width * _scale) / 2,
      (viewport.height - height * _scale) / 2,
    );
  }

  void _fitToViewport() {
    final MemoryGraphMindMapLayout? layout = _layout;
    if (layout == null || _viewport.isEmpty) return;
    setState(() => _applyFit(layout.size, _viewport));
  }

  void _zoomAt(Offset focal, double factor) {
    if (!factor.isFinite || factor <= 0) return;
    final double next = (_scale * factor).clamp(
      memoryGraphMindMapMinScale,
      memoryGraphMindMapMaxScale,
    );
    if (next == _scale) return;
    // 以指针为锚点：指针下的画布内容在缩放前后停在同一位置。
    final Offset anchor = (focal - _pan) / _scale;
    setState(() {
      _scale = next;
      _pan = focal - anchor * next;
    });
  }

  void _zoomBy(double factor) {
    if (_viewport.isEmpty) return;
    _zoomAt(_viewport.center(Offset.zero), factor);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final Offset focal = event.localPosition;
    final double delta = event.scrollDelta.dy;
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      if (resolved is! PointerScrollEvent) return;
      _zoomAt(focal, memoryGraphMindMapZoomFactor(delta));
    });
  }

  /// 触控板双指手势开始：记录起点状态，后续按增量应用。
  void _handlePanZoomStart(PointerPanZoomStartEvent event) {
    _gestureScale = 1;
    _gesturePan = Offset.zero;
    setState(() => _dragging = true);
  }

  /// 触控板双指：`scale` 是累计缩放，`pan` 是累计平移，都换算成增量。
  void _handlePanZoomUpdate(PointerPanZoomUpdateEvent event) {
    final double scale = event.scale.isFinite && event.scale > 0
        ? event.scale
        : 1;
    final Offset pan = event.pan;
    final double scaleDelta = scale / (_gestureScale <= 0 ? 1 : _gestureScale);
    final Offset panDelta = pan - _gesturePan;
    _gestureScale = scale;
    _gesturePan = pan;
    if (scaleDelta != 1) {
      _zoomAt(event.localPosition, scaleDelta);
    }
    if (panDelta != Offset.zero) {
      setState(() => _pan += panDelta);
    }
  }

  void _handlePanZoomEnd(PointerPanZoomEndEvent event) {
    _gestureScale = 1;
    _gesturePan = Offset.zero;
    setState(() => _dragging = false);
  }

  void _toggleCollapsed(String id) {
    setState(() {
      if (!_collapsed.remove(id)) _collapsed.add(id);
    });
  }

  void _select(AssistantMemoryGraphNode node) => widget.onSelect?.call(node);

  /// 双击空白回到适应窗口；点在节点上时不复位，避免点选被顶掉。
  void _handleDoubleTap(Offset position) {
    final MemoryGraphMindMapLayout? layout = _layout;
    if (layout == null) return;
    final Offset point = (position - _pan) / _scale;
    for (final MemoryGraphMindMapNode node in layout.nodes) {
      final Rect rect = node.rect;
      if (rect.inflate(2).contains(point)) return;
    }
    _fitToViewport();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final List<Color> branchColors = memoryGraphMindMapBranchColors(colors);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints bounds) {
        final Size viewport = Size(bounds.maxWidth, bounds.maxHeight);
        _viewport = viewport;
        final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
          graph: widget.graph,
          collapsed: _collapsed,
        );
        _layout = layout;
        final String fitKey =
            '${_nodeIdsKey(widget.graph)}|'
            '${viewport.width.toStringAsFixed(1)}x'
            '${viewport.height.toStringAsFixed(1)}';
        if (_fitKey != fitKey) {
          _fitKey = fitKey;
          // 首次出现、换数据与窗口尺寸变化时适应窗口；选中与折叠不跳视图。
          _applyFit(layout.size, viewport);
        }
        if (layout.nodes.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Text(
                '当前范围没有对象。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          );
        }
        final Map<String, AssistantMemoryGraphNode> byId =
            <String, AssistantMemoryGraphNode>{
              for (final AssistantMemoryGraphNode node in widget.graph.nodes)
                node.id: node,
            };
        final Matrix4 viewTransform = Matrix4.identity()
          ..setEntry(0, 0, _scale)
          ..setEntry(1, 1, _scale)
          ..setEntry(0, 3, _pan.dx)
          ..setEntry(1, 3, _pan.dy);
        return Listener(
          onPointerSignal: _handlePointerSignal,
          onPointerPanZoomStart: _handlePanZoomStart,
          onPointerPanZoomUpdate: _handlePanZoomUpdate,
          onPointerPanZoomEnd: _handlePanZoomEnd,
          child: ClipRect(
            child: Stack(
              children: <Widget>[
                Positioned.fill(
                  child: NotemarkHoverRegion(
                    cursor: _dragging
                        ? SystemMouseCursors.grabbing
                        : SystemMouseCursors.grab,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // 触控板双指平移/缩放由外层 Listener 统一换算成增量；这里
                      // 只接鼠标与触摸拖拽，避免同一个触控板手势被应用两次。
                      supportedDevices: _pointerDragDevices,
                      onPanStart: (DragStartDetails _) {
                        NotemarkDragSession.beginDrag();
                        setState(() => _dragging = true);
                      },
                      onPanEnd: (DragEndDetails _) {
                        NotemarkDragSession.endDrag();
                        setState(() => _dragging = false);
                      },
                      onPanCancel: () {
                        NotemarkDragSession.endDrag();
                        setState(() => _dragging = false);
                      },
                      onPanUpdate: (DragUpdateDetails details) =>
                          setState(() => _pan += details.delta),
                      onDoubleTapDown: (TapDownDetails details) =>
                          _lastTapPosition = details.localPosition,
                      onDoubleTap: () => _handleDoubleTap(_lastTapPosition),
                      child: ColoredBox(color: colors.surfaceContainerLow),
                    ),
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  child: Transform(
                    transform: viewTransform,
                    alignment: Alignment.topLeft,
                    child: Stack(
                      children: <Widget>[
                        // 树线与关系线只是绘制层：CustomPaint 默认整块命中，会
                        // 吞掉画布内空白处的指针，让底下的平移/双击手势层收不到。
                        // 用 IgnorePointer 让它不参与命中，空白事件回到背景手势。
                        IgnorePointer(
                          child: CustomPaint(
                            size: layout.size,
                            painter: _MindMapEdgePainter(
                              layout: layout,
                              graph: widget.graph,
                              branchColors: branchColors,
                              colors: colors,
                              showRelations: widget.showRelations,
                            ),
                          ),
                        ),
                        for (final MemoryGraphMindMapNode node in layout.nodes)
                          Positioned(
                            left: node.rect.left,
                            top: node.rect.top,
                            width:
                                node.rect.width +
                                (node.hasChildren ? _collapseZone : 0),
                            height: node.rect.height,
                            child: _nodeWidget(
                              theme,
                              colors,
                              branchColors,
                              node,
                              byId[node.id],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  left: AppSpacing.md,
                  top: AppSpacing.xs,
                  child: IgnorePointer(
                    child: Text(
                      '拖拽移动 · 滚轮缩放 · 点选节点',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: AppSpacing.md,
                  bottom: AppSpacing.sm,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (widget.onRefresh != null) ...<Widget>[
                        _roundAction(
                          '刷新图谱',
                          'refresh-cw',
                          widget.onRefresh,
                          colors,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                      ],
                      _zoomBar(theme, colors),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _nodeIdsKey(AssistantMemoryGraphSnapshot graph) {
    final List<String> ids = <String>[
      for (final AssistantMemoryGraphNode node in graph.nodes) node.id,
    ]..sort();
    return ids.join(',');
  }

  Widget _nodeWidget(
    ThemeData theme,
    ColorScheme colors,
    List<Color> branchColors,
    MemoryGraphMindMapNode node,
    AssistantMemoryGraphNode? graphNode,
  ) {
    // 拖动中按未选中绘制：pill 与项目根大字都不画选中配色与描边。
    final bool selected =
        node.id ==
        memoryGraphMindMapEffectiveSelectedId(
          selectedId: widget.selectedId,
          dragging: _dragging,
        );
    final Color branch = node.colorIndex < 0
        ? colors.primary
        : branchColors[node.colorIndex % branchColors.length];
    void select() {
      final AssistantMemoryGraphNode payload =
          graphNode ??
          AssistantMemoryGraphNode(
            id: node.id,
            title: node.title,
            kind: node.kind,
          );
      _select(payload);
    }

    return Stack(
      key: ValueKey<String>('mindmap-node-${node.id}'),
      clipBehavior: Clip.none,
      children: <Widget>[
        Positioned(
          left: 0,
          top: 0,
          width: node.rect.width,
          height: node.rect.height,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            // 触控板双指平移/缩放由外层 Listener 统一换算成增量：卡片这里只接
            // 鼠标与触摸拖拽，同一个触控板手势不会被节点与画布各应用一次。
            supportedDevices: _pointerDragDevices,
            onTap: select,
            // 从卡片上起拖时事件由节点自己接管，页面级的 onPanStart 收不到，
            // 这里同步拖动状态，保证拖着节点平移画布时也释放选中特效。
            onPanStart: (DragStartDetails _) {
              NotemarkDragSession.beginDrag();
              setState(() => _dragging = true);
            },
            onPanEnd: (DragEndDetails _) {
              NotemarkDragSession.endDrag();
              setState(() => _dragging = false);
            },
            onPanCancel: () {
              NotemarkDragSession.endDrag();
              setState(() => _dragging = false);
            },
            onPanUpdate: (DragUpdateDetails details) =>
                setState(() => _pan += details.delta),
            // 光标同样遵循拖拽隔离：拖动画布经过节点时回落到默认。
            child: NotemarkHoverRegion(
              cursor: SystemMouseCursors.click,
              child: node.depth == 0
                  ? _rootLabel(theme, colors, node, selected)
                  : _pill(theme, colors, branch, node, selected),
            ),
          ),
        ),
        if (node.hasChildren)
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            child: Center(child: _collapseButton(colors, node)),
          ),
      ],
    );
  }

  /// 项目根：纯文本大字，不画外框。
  Widget _rootLabel(
    ThemeData theme,
    ColorScheme colors,
    MemoryGraphMindMapNode node,
    bool selected,
  ) => Center(
    child: Text(
      node.title,
      key: ValueKey<String>('mindmap-title-${node.id}'),
      textAlign: TextAlign.center,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: (theme.textTheme.titleLarge ?? const TextStyle()).copyWith(
        fontSize: AppTextSize.pageTitle,
        height: 1.25,
        fontWeight: FontWeight.w600,
        color: selected ? colors.primary : colors.onSurface,
      ),
    ),
  );

  /// 模块、记忆、实体与认知对象的圆角 pill。
  Widget _pill(
    ThemeData theme,
    ColorScheme colors,
    Color branch,
    MemoryGraphMindMapNode node,
    bool selected,
  ) {
    final bool module = node.kind == 'module';
    final Color border = selected
        ? colors.primary
        : module
        ? branch.withValues(alpha: .36)
        : colors.onSurface.withValues(
            alpha: colors.brightness == Brightness.light ? 0.08 : 0.07,
          );
    return Container(
      decoration: BoxDecoration(
        color: selected
            ? colors.primaryContainer
            : Color.alphaBlend(
                branch.withValues(alpha: module ? .06 : .03),
                colors.surface,
              ),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: border, width: selected ? 1.5 : 1),
        boxShadow: colors.brightness == Brightness.light
            ? <BoxShadow>[
                BoxShadow(
                  color: colors.shadow.withValues(alpha: .06),
                  blurRadius: 4,
                  offset: const Offset(0, 1),
                ),
              ]
            : null,
      ),
      child: Row(
        children: <Widget>[
          if (module)
            Padding(
              padding: const EdgeInsets.only(left: AppSpacing.xxs),
              child: Container(
                width: 3,
                height: node.rect.height - 14,
                decoration: BoxDecoration(
                  color: branch,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          const SizedBox(width: AppSpacing.sm),
          LucideIcon(
            _iconOf(node),
            size: 13,
            color: module ? branch : colors.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.xs + AppSpacing.xxs),
          Expanded(
            child: Text(
              node.title,
              key: ValueKey<String>('mindmap-title-${node.id}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (theme.textTheme.labelMedium ?? const TextStyle())
                  .copyWith(
                    fontSize: AppTextSize.footnote,
                    color: selected
                        ? colors.onPrimaryContainer
                        : colors.onSurface,
                  ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ],
      ),
    );
  }

  /// 折叠按钮：有子节点的节点右侧的加减号圆钮。
  Widget _collapseButton(ColorScheme colors, MemoryGraphMindMapNode node) =>
      Tooltip(
        message: node.collapsed ? '展开分支' : '折叠分支',
        child: GestureDetector(
          key: ValueKey<String>('mindmap-collapse-${node.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => _toggleCollapsed(node.id),
          child: SizedBox(
            width: _collapseZone,
            height: _collapseZone,
            child: Center(
              child: Container(
                width: _collapseDiameter,
                height: _collapseDiameter,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.surface,
                  border: Border.all(
                    color: colors.onSurface.withValues(
                      alpha: colors.brightness == Brightness.light
                          ? 0.09
                          : 0.1,
                    ),
                  ),
                ),
                child: Center(
                  child: LucideIcon(
                    node.collapsed ? 'plus' : 'minus',
                    size: 12,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  /// 右下角缩放控件：− / 百分比 / + / 适应窗口。
  Widget _zoomBar(ThemeData theme, ColorScheme colors) => Container(
    height: AppControlHeight.small,
    decoration: BoxDecoration(
      color: colors.surface,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      border: Border.all(
        color: colors.onSurface.withValues(
          alpha: colors.brightness == Brightness.light ? 0.07 : 0.08,
        ),
      ),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _zoomAction('缩小', 'minus', () => _zoomBy(.8), colors),
        Text(
          '${(_scale * 100).round()}%',
          key: const ValueKey<String>('mindmap-zoom-label'),
          style: theme.textTheme.labelSmall?.copyWith(
            color: colors.onSurfaceVariant,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        _zoomAction('放大', 'plus', () => _zoomBy(1.25), colors),
        Container(
          width: 1,
          height: 14,
          color: colors.onSurface.withValues(
            alpha: colors.brightness == Brightness.light ? 0.07 : 0.08,
          ),
        ),
        _zoomAction('适应窗口', 'maximize', _fitToViewport, colors),
      ],
    ),
  );

  Widget _zoomAction(
    String tooltip,
    String icon,
    VoidCallback onPressed,
    ColorScheme colors,
  ) => Tooltip(
    message: tooltip,
    child: InkWell(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      onTap: onPressed,
      child: SizedBox(
        width: AppControlHeight.small,
        height: AppControlHeight.small,
        child: Center(
          child: LucideIcon(icon, size: 12, color: colors.onSurfaceVariant),
        ),
      ),
    ),
  );

  Widget _roundAction(
    String tooltip,
    String icon,
    VoidCallback? onPressed,
    ColorScheme colors,
  ) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: LucideIcon(icon, size: 14),
    style: IconButton.styleFrom(
      shape: const CircleBorder(),
      fixedSize: const Size.square(26),
      minimumSize: const Size.square(26),
      padding: EdgeInsets.zero,
      backgroundColor: colors.surfaceContainerHighest,
      foregroundColor: colors.onSurfaceVariant,
      side: BorderSide(
        color: colors.onSurface.withValues(
          alpha: colors.brightness == Brightness.light ? 0.07 : 0.08,
        ),
      ),
    ),
  );
}

/// 节点的图标：模块用文件夹、记忆用星火、实体用标签、认知对象用代码与表。
String _iconOf(MemoryGraphMindMapNode node) {
  if (node.kind == 'module') return 'folder';
  if (_memoryKinds.contains(node.kind)) return 'sparkles';
  if (node.kind == 'entity') return 'tag';
  if (_cognitionKinds.contains(node.kind)) {
    return switch (node.kind) {
      'code-file' => 'code',
      'code-symbol' => 'function-square',
      _ => 'package',
    };
  }
  return 'circle';
}

/// 树线与可选的非树关系线。
class _MindMapEdgePainter extends CustomPainter {
  _MindMapEdgePainter({
    required this.layout,
    required this.graph,
    required this.branchColors,
    required this.colors,
    required this.showRelations,
  });

  final MemoryGraphMindMapLayout layout;
  final AssistantMemoryGraphSnapshot graph;
  final List<Color> branchColors;
  final ColorScheme colors;
  final bool showRelations;

  /// 节点右缘：有折叠按钮时从按钮右侧出发，曲线不压在按钮上。
  Offset _outgoingPoint(MemoryGraphMindMapNode node) => Offset(
    node.rect.right + (node.hasChildren ? _collapseZone : 0),
    node.rect.center.dy,
  );

  Path _curve(Offset from, Offset to) {
    final double midX = (from.dx + to.dx) / 2;
    return Path()
      ..moveTo(from.dx, from.dy)
      ..cubicTo(midX, from.dy, midX, to.dy, to.dx, to.dy);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Paint treePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    for (final MemoryGraphMindMapEdge edge in layout.edges) {
      final MemoryGraphMindMapNode? parent = layout.nodeOf(edge.fromId);
      final MemoryGraphMindMapNode? child = layout.nodeOf(edge.toId);
      if (parent == null || child == null) continue;
      final Color color = branchColors[edge.colorIndex % branchColors.length];
      treePaint.color = color.withValues(alpha: .72);
      canvas.drawPath(
        _curve(_outgoingPoint(parent), child.rect.centerLeft),
        treePaint,
      );
    }
    if (!showRelations) return;
    final Set<String> treePairs = <String>{
      for (final MemoryGraphMindMapEdge edge in layout.edges)
        '${edge.fromId}|${edge.toId}',
    };
    final Paint relationPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = colors.onSurfaceVariant.withValues(alpha: .42);
    for (final AssistantMemoryGraphEdge edge in graph.edges) {
      if (edge.from == edge.to) continue;
      if (treePairs.contains('${edge.from}|${edge.to}')) continue;
      if (treePairs.contains('${edge.to}|${edge.from}')) continue;
      final MemoryGraphMindMapNode? left = layout.nodeOf(edge.from);
      final MemoryGraphMindMapNode? right = layout.nodeOf(edge.to);
      if (left == null || right == null) continue;
      final bool forward = left.rect.left <= right.rect.left;
      final MemoryGraphMindMapNode from = forward ? left : right;
      final MemoryGraphMindMapNode to = forward ? right : left;
      _drawDashed(
        canvas,
        _curve(_outgoingPoint(from), to.rect.centerLeft),
        relationPaint,
      );
    }
  }

  void _drawDashed(Canvas canvas, Path path, Paint paint) {
    const double dash = 5;
    const double gap = 4;
    for (final PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double end = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MindMapEdgePainter oldDelegate) =>
      oldDelegate.layout != layout ||
      oldDelegate.showRelations != showRelations ||
      oldDelegate.colors != colors ||
      oldDelegate.graph != graph;
}
