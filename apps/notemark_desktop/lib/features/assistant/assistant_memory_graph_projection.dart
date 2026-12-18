import 'package:notemark_ai/notemark_ai.dart';

import 'codebase_graph.dart';

enum AssistantGraphLens { all, memory, cognition }

/// 由已按页面范围过滤的记忆和单个仓库的项目认知构成的只读投影。
class AssistantMemoryGraphProjection {
  factory AssistantMemoryGraphProjection({
    required AssistantMemoryGraphSnapshot memory,
    CodeSnapshot? cognition,
  }) {
    final Map<String, AssistantMemoryGraphNode> nodes =
        <String, AssistantMemoryGraphNode>{
          for (final AssistantMemoryGraphNode node in memory.nodes)
            node.id: node,
        };
    final edges = <(String, String, String), AssistantMemoryGraphEdge>{};
    void addEdge(AssistantMemoryGraphEdge edge) {
      edges.putIfAbsent((edge.from, edge.to, edge.relation), () => edge);
    }

    for (final AssistantMemoryGraphEdge edge in memory.edges) {
      if (const <String>{
            '项目归属',
            '模块层级',
            '模块归类',
            '记忆归属',
            '手动归属',
            '提及',
            '对象引用',
          }.contains(edge.relation) &&
          nodes.containsKey(edge.from) &&
          nodes.containsKey(edge.to)) {
        addEdge(edge);
      }
    }

    final entries = <String, CodeEntry>{};
    for (final entry in cognition?.entries ?? const <CodeEntry>[]) {
      final id = 'object:${entry.id}';
      entries[id] = entry;
      nodes[id] = AssistantMemoryGraphNode(
        id: id,
        title: entry.title,
        kind: entry.symbol ? 'code-symbol' : 'code-file',
        module: entry.id,
      );
    }
    for (final link in cognition?.links ?? const <CodeRelation>[]) {
      addEdge(
        AssistantMemoryGraphEdge(
          'object:${link.from}',
          'object:${link.to}',
          link.label,
        ),
      );
    }
    final relations = <String, List<AssistantMemoryGraphEdge>>{};
    for (final AssistantMemoryGraphEdge edge in edges.values) {
      (relations[edge.from] ??= <AssistantMemoryGraphEdge>[]).add(edge);
      if (edge.from != edge.to) {
        (relations[edge.to] ??= <AssistantMemoryGraphEdge>[]).add(edge);
      }
    }

    return AssistantMemoryGraphProjection._(
      AssistantMemoryGraphSnapshot(
        nodes: List<AssistantMemoryGraphNode>.unmodifiable(nodes.values),
        edges: List<AssistantMemoryGraphEdge>.unmodifiable(edges.values),
        projects: Set<String>.unmodifiable(memory.projects),
        // 项目显示名随快照一起带上：画布与思维导图合成项目根时按它取标题。
        projectNames: Map<String, String>.unmodifiable(memory.projectNames),
      ),
      Map<String, AssistantMemoryGraphNode>.unmodifiable(nodes),
      Map<String, CodeEntry>.unmodifiable(entries),
      <String, List<AssistantMemoryGraphEdge>>{
        for (final item in relations.entries)
          item.key: List<AssistantMemoryGraphEdge>.unmodifiable(item.value),
      },
    );
  }

  const AssistantMemoryGraphProjection._(
    this.graph,
    this.byId,
    this.entriesByNodeId,
    this._relationsByNodeId,
  );

  final AssistantMemoryGraphSnapshot graph;
  final Map<String, AssistantMemoryGraphNode> byId;
  final Map<String, CodeEntry> entriesByNodeId;
  final Map<String, List<AssistantMemoryGraphEdge>> _relationsByNodeId;

  /// 所有进入和离开该节点的图谱边，保留原方向。
  List<AssistantMemoryGraphEdge> relationsOf(String id) =>
      _relationsByNodeId[id] ?? const <AssistantMemoryGraphEdge>[];

  /// 查阅指定视角的目录，可按节点证据进行不区分大小写的搜索。
  List<AssistantMemoryGraphNode> browse({
    String query = '',
    AssistantGraphLens lens = AssistantGraphLens.all,
  }) {
    final String term = query.trim().toLowerCase();
    return <AssistantMemoryGraphNode>[
      for (final AssistantMemoryGraphNode node in graph.nodes)
        if (_inLens(node.id, lens) && (term.isEmpty || _matches(node, term)))
          node,
    ];
  }

  /// 从当前视角的候选生成画布。有焦点时优先保留跨来源的直接邻居。
  /// 目录搜索可独立调用 [browse]，画布候选仅受视角限制。
  AssistantMemoryGraphSnapshot canvas({
    required List<AssistantMemoryGraphNode> candidates,
    String? focusId,
    bool focusOnly = true,
    int limit = 64,
  }) {
    final candidateIds = <String>{
      for (final AssistantMemoryGraphNode node in candidates)
        if (byId.containsKey(node.id)) node.id,
    };
    final AssistantMemoryGraphNode? focus = byId[focusId];
    final selected = <String>{};
    if (focus != null) {
      selected.add(focus.id);
      final bool focusIsCognition = entriesByNodeId.containsKey(focus.id);
      final sameSourceNeighbors = <String>{};
      for (final AssistantMemoryGraphEdge edge in relationsOf(focus.id)) {
        final String neighbor = edge.from == focus.id ? edge.to : edge.from;
        if (entriesByNodeId.containsKey(neighbor) != focusIsCognition) {
          selected.add(neighbor);
        } else if (candidateIds.contains(neighbor)) {
          sameSourceNeighbors.add(neighbor);
        }
      }
      selected.addAll(sameSourceNeighbors);
    }
    if (focus == null || !focusOnly) selected.addAll(candidateIds);

    final int capacity = limit > 0 ? limit : (focus == null ? 0 : 1);
    final Set<String> visible = <String>{...selected.take(capacity)};
    // 聚焦画布仍要保留项目显示名：项目根常常不在裁剪后的一跳邻居里，思维导图
    // 据此合成项目根，缺了显示名就只能拿项目 id 当标题。
    return AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        for (final String id in visible) byId[id]!,
      ],
      edges: <AssistantMemoryGraphEdge>[
        for (final AssistantMemoryGraphEdge edge in graph.edges)
          if (visible.contains(edge.from) && visible.contains(edge.to)) edge,
      ],
      projects: graph.projects,
      projectNames: graph.projectNames,
    );
  }

  bool _inLens(String id, AssistantGraphLens lens) => switch (lens) {
    AssistantGraphLens.all => true,
    AssistantGraphLens.memory => !entriesByNodeId.containsKey(id),
    AssistantGraphLens.cognition => entriesByNodeId.containsKey(id),
  };

  bool _matches(AssistantMemoryGraphNode node, String term) {
    final AssistantMemoryRecord? record = node.record;
    final CodeEntry? entry = entriesByNodeId[node.id];
    return <String>[
      node.title,
      node.module,
      node.conversationId,
      node.projectId,
      if (record != null) ...<String>[
        record.text,
        record.module,
        record.conversationId,
        record.projectId,
        ...record.entities,
        ...record.objectRefs,
      ],
      if (entry != null) ...<String>[entry.path, entry.type, entry.id],
    ].any((String field) => field.toLowerCase().contains(term));
  }
}
