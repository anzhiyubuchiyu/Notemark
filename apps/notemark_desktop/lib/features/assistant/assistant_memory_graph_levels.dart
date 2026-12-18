import 'package:notemark_ai/notemark_ai.dart';

/// 记忆图谱的层级：项目节点零级，模块一级，记忆二级，实体与认知对象三级。
///
/// 层级只在「归属」关系上成立：项目根统领模块与「未分类」，模块统领子模块与
/// 挂在它下面的记忆，记忆再带出它提及的实体和它引用的认知对象。所以层级从
/// 归属边给出的父子链往上走出来的，不按节点类型硬编码；只有链推不出来时
/// （节点没有归属边、父节点不在快照里、链成环或链顶不是项目根），才按节点
/// 类型兜底一个层级。
///
/// 页面标题的层级文案只用这里的纯函数：本文件只依赖 `notemark_ai` 的快照
/// 类型，不引 Flutter，可以脱离界面单独测试。

/// 归属关系集：边的 `from` 是上级、`to` 是下级。
///
/// 「提及」是唯一方向相反的归属关系：边从实体指向记忆（记忆提及实体），
/// 建父子表时按记忆在上、实体在下还原；其余六种关系都是上级指向下级。
const Set<String> memoryGraphLevelRelations = <String>{
  '项目归属',
  '模块层级',
  '记忆归属',
  '手动归属',
  '模块归类',
  '对象引用',
  '提及',
};

/// 「提及」边：实体 → 记忆，父节点在 `to` 侧。
const String _mentionRelation = '提及';

/// 项目根节点的 id 前缀：归属链走到这里就到顶了。
const String _projectNodePrefix = 'project:';

/// 节点是不是项目根：按类型或 id 前缀判断。
bool memoryGraphIsProjectNode(AssistantMemoryGraphNode node) =>
    node.kind == 'project' || node.id.startsWith(_projectNodePrefix);

/// 按归属关系建 childId → parentId 表。
///
/// 同一子节点只记一次（先到的父边优先，保证同一份图谱得到同一棵树）；自环、
/// 两端不在快照里的边丢掉；「提及」边是实体→记忆，父子方向反过来。
Map<String, String> memoryGraphOwnershipParents(
  AssistantMemoryGraphSnapshot graph,
) {
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in graph.nodes) node.id: node,
      };
  final Map<String, String> parents = <String, String>{};
  for (final AssistantMemoryGraphEdge edge in graph.edges) {
    if (!memoryGraphLevelRelations.contains(edge.relation)) continue;
    if (edge.from == edge.to) continue;
    if (!byId.containsKey(edge.from) || !byId.containsKey(edge.to)) continue;
    final bool mention = edge.relation == _mentionRelation;
    final String parentId = mention ? edge.to : edge.from;
    final String childId = mention ? edge.from : edge.to;
    parents.putIfAbsent(childId, () => parentId);
  }
  return parents;
}

/// 归属关系的子节点表：parentId → 子节点 id（同一父下按边的出现顺序去重）。
Map<String, List<String>> memoryGraphOwnershipChildren(
  AssistantMemoryGraphSnapshot graph,
) {
  final Map<String, String> parents = memoryGraphOwnershipParents(graph);
  final Map<String, List<String>> children = <String, List<String>>{};
  for (final MapEntry<String, String> entry in parents.entries) {
    (children[entry.value] ??= <String>[]).add(entry.key);
  }
  return children;
}

/// 层级数字的中文写法：零级到九级各一个字，十级及以上写成「10级」。
const List<String> _levelNames = <String>[
  '零',
  '一',
  '二',
  '三',
  '四',
  '五',
  '六',
  '七',
  '八',
  '九',
];

/// 节点在归属链里的层级：项目根零级，每向下一层加一。
///
/// 先用归属关系建 childId → parentId 表（同一子节点只记一次，先到的父边
/// 优先，自环与两端不在快照里的边直接丢掉），再从 [nodeId] 一路向上走到
/// 没有父节点为止：
/// - 走到项目根（`kind` 为 `project` 或 id 以 `project:` 开头）时，层级就是
///   走过的步数；
/// - 链走不通、链顶不是项目根或链成环时，按被查节点的类型兜底：
///   项目 0、模块 1、记忆 2、实体 3、认知对象 2。
int memoryGraphNodeLevel(AssistantMemoryGraphSnapshot graph, String nodeId) {
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in graph.nodes) node.id: node,
      };
  final AssistantMemoryGraphNode? start = byId[nodeId];
  if (start == null) return 0;

  final Map<String, String> parents = memoryGraphOwnershipParents(graph);

  AssistantMemoryGraphNode current = start;
  final Set<String> visited = <String>{current.id};
  var steps = 0;
  if (memoryGraphIsProjectNode(current)) return steps;
  while (true) {
    final String? parentId = parents[current.id];
    final AssistantMemoryGraphNode? parent = parentId == null
        ? null
        : byId[parentId];
    // 没有父节点，或父节点已经走过（链成环）就到顶了。
    if (parent == null || !visited.add(parent.id)) break;
    current = parent;
    steps += 1;
    if (memoryGraphIsProjectNode(current)) return steps;
  }
  return _fallbackLevel(start);
}

/// 层级的中文文案：0 是「零级」、1 是「一级」……9 是「九级」，十级及以上
/// 写成「10级」这种数字形式。
String memoryGraphLevelLabel(int level) =>
    level >= 0 && level < _levelNames.length
    ? '${_levelNames[level]}级'
    : '$level级';

/// 节点层级文案：[nodeId] 在 [graph] 归属链里的层级，如「二级」。
String memoryGraphLevelText(
  AssistantMemoryGraphSnapshot graph,
  String nodeId,
) => memoryGraphLevelLabel(memoryGraphNodeLevel(graph, nodeId));

/// 归属链走到顶也不是项目根时，按节点类型兜底层级。
///
/// 兜底看被查节点自己的类型，不看链顶：链断在哪里不影响它本来属于哪一层。
int _fallbackLevel(AssistantMemoryGraphNode node) => switch (node.kind) {
  'project' => 0,
  'module' => 1,
  'memory' || 'fact' || 'preference' || 'decision' => 2,
  'entity' => 3,
  'object' || 'code-file' || 'code-symbol' => 2,
  // 其它类型按记忆层兜底：图谱里的节点类型只有上面几类，这里只防新增类型漏配。
  _ => 2,
};
