import 'memory.dart';

/// 记忆图谱中的跨来源关系名称。
const String assistantMemoryModuleObjectRelation = '模块归类';
const String assistantMemoryObjectReferenceRelation = '对象引用';

/// 图谱中的节点：项目、模块、记忆与实体。
class AssistantMemoryGraphNode {
  const AssistantMemoryGraphNode({
    required this.id,
    required this.title,
    required this.kind,
    this.module = '',
    this.conversationId = '',
    this.projectId = '',
    this.executing = false,
    this.record,
  });
  final String id;
  final String title;
  final String kind;
  final String module;

  /// 记忆绑定的会话 id（子代理为 `<父会话>--sub--<子代理>`）；非记忆节点为空串。
  final String conversationId;
  final String projectId;
  final bool executing;
  final AssistantMemoryRecord? record;
}

class AssistantMemoryGraphEdge {
  const AssistantMemoryGraphEdge(this.from, this.to, this.relation);
  final String from;
  final String to;
  final String relation;
}

class AssistantActiveTurn {
  const AssistantActiveTurn({
    required this.id,
    required this.conversationId,
    required this.projectId,
    required this.module,
  });
  final String id;
  final String conversationId;
  final String projectId;
  final String module;
}

/// 没有项目归属的数据（记忆、实体）在「未关联项目」作用域下的合成项目 id。
///
/// 与工作空间层 `ProjectDescriptor.defaultId` 使用同一个字面值：页面用这个 id
/// 表示「未关联项目」兜底作用域，只保留没有项目归属的数据。
const String unattributedMemoryProjectId = 'default';

/// 项目根节点的 id。
String _projectNodeId(String projectId) => 'project:$projectId';

/// 项目下模块节点的 id：模块路径按项目隔离，两个项目的同名模块不会合并。
/// 没有项目上下文时退回不带前缀的路径 id。
String _moduleNodeId(String projectId, String modulePath) =>
    projectId.isEmpty ? 'module:$modulePath' : 'module:$projectId/$modulePath';

/// 项目下代表「没有模块归属」的合成模块名。
const String _unclassifiedModuleName = '未分类';

String _unclassifiedModuleNodeId(String projectId) =>
    _moduleNodeId(projectId, _unclassifiedModuleName);

/// 「未关联项目」作用域里把没有项目前缀的模块 id 归到该兜底项目下。
String _unattributedNodeId(String id) {
  const String prefix = 'module:';
  if (!id.startsWith(prefix)) return id;
  final String rest = id.substring(prefix.length);
  if (rest.startsWith('$unattributedMemoryProjectId/')) return id;
  return '$prefix$unattributedMemoryProjectId/$rest';
}

String _normalizeModulePath(String path) => normalizeMemoryModulePath(path);

/// 认知对象节点的 id：模块归类或记忆对象引用在记忆图谱里的节点标识。
String _objectNodeId(String objectId) => 'object:$objectId';

String _projectTitle(Map<String, String> projectNames, String projectId) {
  final String name = (projectNames[projectId] ?? '').trim();
  return name.isEmpty ? projectId : name;
}

AssistantMemoryGraphNode _projectNode(
  String projectId,
  Map<String, String> projectNames,
) => AssistantMemoryGraphNode(
  id: _projectNodeId(projectId),
  title: _projectTitle(projectNames, projectId),
  kind: 'project',
  projectId: projectId,
);

AssistantMemoryGraphNode _unclassifiedNode(String projectId) =>
    AssistantMemoryGraphNode(
      id: _unclassifiedModuleNodeId(projectId),
      title: _unclassifiedModuleName,
      kind: 'module',
      projectId: projectId,
    );

bool _turnCoversModule(
  List<AssistantActiveTurn> turns,
  String projectId,
  String modulePath,
) => turns.any((AssistantActiveTurn turn) {
  if (turn.projectId != projectId) return false;
  final String module = _normalizeModulePath(turn.module);
  return module == modulePath || module.startsWith('$modulePath/');
});

/// 记忆图谱：项目—模块—记忆—实体与项目认知对象。
///
/// 项目根在最上层；模块节点按项目隔离（模块路径的每一段都是模块节点），
/// 没有模块归属或模块不在该项目模块树里的记忆挂到该项目的「未分类」模块下。
/// 对话消息与工具调用不是记忆节点；记忆条目由主模型自主保存的事实、偏好与决定构成，
/// 实体由记忆条目自带；模块归类与对象引用连接到项目认知对象，连线表示归属、提及、共现和显式引用。
class AssistantMemoryGraphSnapshot {
  const AssistantMemoryGraphSnapshot({
    this.nodes = const <AssistantMemoryGraphNode>[],
    this.edges = const <AssistantMemoryGraphEdge>[],
    this.projects = const <String>{},
    this.projectNames = const <String, String>{},
    this._activeTurns = const <AssistantActiveTurn>[],
  });
  final List<AssistantMemoryGraphNode> nodes;
  final List<AssistantMemoryGraphEdge> edges;
  final Set<String> projects;

  /// 项目 id 到显示名；没有登记显示名的项目用 id 作为标题。
  final Map<String, String> projectNames;
  final List<AssistantActiveTurn> _activeTurns;

  /// 用项目显示名替换项目根标题；只改名，不新增项目根。
  AssistantMemoryGraphSnapshot withProjectNames(Map<String, String> names) {
    if (names.isEmpty) return this;
    final Map<String, String> merged = <String, String>{
      ...projectNames,
      ...names,
    };
    return AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in nodes)
          if (node.kind == 'project')
            AssistantMemoryGraphNode(
              id: node.id,
              title: _projectTitle(merged, node.projectId),
              kind: node.kind,
              projectId: node.projectId,
              executing: node.executing,
            )
          else
            node,
      ],
      edges: edges,
      projects: projects,
      projectNames: Map<String, String>.unmodifiable(merged),
      activeTurns: _activeTurns,
    );
  }

  /// 按会话或项目筛选记忆；模块树、项目根与「未分类」模块按项目一并保留。
  AssistantMemoryGraphSnapshot scope({
    String? conversationId,
    String? projectId,
  }) {
    if (conversationId == null && projectId == null) return this;
    // 「未关联项目」兜底作用域：只保留没有项目归属的记忆与实体，并把它们
    // 归到合成的 未关联项目 根下（不再出现「全部项目」这种聚合视图）。
    final bool unattributed = projectId == unattributedMemoryProjectId;
    bool isUnattributed(String id) =>
        id.isEmpty || id == unattributedMemoryProjectId;
    final List<AssistantActiveTurn> turns = <AssistantActiveTurn>[
      for (final AssistantActiveTurn turn in _activeTurns)
        if ((conversationId == null || turn.conversationId == conversationId) &&
            (unattributed
                ? isUnattributed(turn.projectId)
                : projectId == null || turn.projectId == projectId))
          turn,
    ];
    bool keepsRecord(AssistantMemoryRecord record) =>
        (conversationId == null || record.conversationId == conversationId) &&
        (projectId == null
            ? true
            : unattributed
            ? isUnattributed(record.projectId)
            : record.projectId == projectId);
    final Set<String> memoryIds = <String>{
      for (final AssistantMemoryGraphNode node in nodes)
        if (node.record case final AssistantMemoryRecord record)
          if (keepsRecord(record)) node.id,
    };
    final Set<String> projectIds = <String>{
      if (projectId != null && projectId.isNotEmpty) projectId,
      if (!unattributed)
        for (final AssistantMemoryGraphNode node in nodes)
          if (node.record case final AssistantMemoryRecord record)
            if (keepsRecord(record) && record.projectId.isNotEmpty)
              record.projectId,
      if (!unattributed)
        for (final AssistantActiveTurn turn in turns)
          if (turn.projectId.isNotEmpty) turn.projectId,
    };
    final Set<String> entityIds = <String>{
      for (final AssistantMemoryGraphEdge edge in edges)
        if (edge.relation == '提及' &&
            memoryIds.contains(edge.to) &&
            edge.from.startsWith('entity:'))
          edge.from,
    };
    final Map<String, AssistantMemoryGraphNode> kept =
        <String, AssistantMemoryGraphNode>{};
    for (final AssistantMemoryGraphNode node in nodes) {
      final bool keep = switch (node.kind) {
        'memory' ||
        'fact' ||
        'preference' ||
        'decision' => memoryIds.contains(node.id),
        'entity' => entityIds.contains(node.id),
        'project' => projectIds.contains(node.projectId),
        // 模块与索引占位节点只在所属项目里出现：按项目筛选时，没有项目归属
        // 的节点不属于任何项目，不能夹带进该项目的视图；「未关联项目」兜底
        // 作用域恰好相反，只收没有项目归属的节点。
        _ =>
          unattributed
              ? isUnattributed(node.projectId)
              : projectId == null || projectId.isEmpty
              ? node.projectId.isEmpty || projectIds.contains(node.projectId)
              : projectIds.contains(node.projectId),
      };
      if (!keep) continue;
      final String id = unattributed ? _unattributedNodeId(node.id) : node.id;
      final String nodeProject = unattributed && node.projectId.isEmpty
          ? unattributedMemoryProjectId
          : node.projectId;
      kept[id] = node.kind == 'module' && node.module.isNotEmpty
          ? AssistantMemoryGraphNode(
              id: id,
              title: node.title,
              kind: node.kind,
              module: node.module,
              conversationId: node.conversationId,
              projectId: nodeProject,
              executing: _turnCoversModule(turns, nodeProject, node.module),
            )
          : nodeProject == node.projectId && id == node.id
          ? node
          : AssistantMemoryGraphNode(
              id: id,
              title: node.title,
              kind: node.kind,
              module: node.module,
              conversationId: node.conversationId,
              projectId: nodeProject,
              executing: node.executing,
              record: node.record,
            );
    }
    final Map<String, AssistantMemoryGraphEdge> scopedEdges =
        <String, AssistantMemoryGraphEdge>{};
    void keepEdge(AssistantMemoryGraphEdge edge) {
      scopedEdges.putIfAbsent(
        '${edge.from}|${edge.to}|${edge.relation}',
        () => edge,
      );
    }

    for (final AssistantMemoryGraphEdge edge in edges) {
      final String from = unattributed
          ? _unattributedNodeId(edge.from)
          : edge.from;
      final String to = unattributed ? _unattributedNodeId(edge.to) : edge.to;
      if (kept.containsKey(from) && kept.containsKey(to)) {
        keepEdge(
          from == edge.from && to == edge.to
              ? edge
              : AssistantMemoryGraphEdge(from, to, edge.relation),
        );
      }
    }
    for (final String id in projectIds) {
      kept.putIfAbsent(id, () => _projectNode(id, projectNames));
      final String unclassifiedId = _unclassifiedModuleNodeId(id);
      kept.putIfAbsent(unclassifiedId, () => _unclassifiedNode(id));
      // 项目根与「未分类」一起补出时补上项目归属边：未分类是项目下的二级
      // 节点，不是独立根。
      keepEdge(
        AssistantMemoryGraphEdge(_projectNodeId(id), unclassifiedId, '项目归属'),
      );
    }
    if (unattributed) {
      // 没有项目归属的记忆在构图时不会有归属边（归属边只按项目写），这里
      // 把它们统一挂到未关联项目的「未分类」下；已有归属边的记忆保持原样。
      final String unclassifiedId = _unclassifiedModuleNodeId(
        unattributedMemoryProjectId,
      );
      final Set<String> owned = <String>{
        for (final AssistantMemoryGraphEdge edge in scopedEdges.values)
          if (edge.relation == '记忆归属' || edge.relation == '手动归属') edge.to,
      };
      for (final AssistantMemoryGraphNode node in kept.values.toList()) {
        final AssistantMemoryRecord? record = node.record;
        if (record == null || owned.contains(node.id)) continue;
        if (const <String>{
          'project',
          'module',
          'entity',
          'object',
          'code-file',
          'code-symbol',
        }.contains(node.kind)) {
          continue;
        }
        final String moduleId = record.module.isEmpty
            ? unclassifiedId
            : _unattributedNodeId(_moduleNodeId('', record.module));
        final String owner = kept.containsKey(moduleId)
            ? moduleId
            : unclassifiedId;
        keepEdge(
          AssistantMemoryGraphEdge(
            owner,
            node.id,
            record.manualAssignment ? '手动归属' : '记忆归属',
          ),
        );
      }
    }
    return AssistantMemoryGraphSnapshot(
      nodes: kept.values.toList(),
      edges: scopedEdges.values.toList(),
      projects: projects,
      projectNames: projectNames,
      activeTurns: turns,
    );
  }

  AssistantMemoryGraphSnapshot executingOnly() {
    final Set<String> ids = <String>{
      for (final AssistantMemoryGraphNode node in nodes)
        if (node.executing) node.id,
    };

    return AssistantMemoryGraphSnapshot(
      nodes: nodes
          .where((AssistantMemoryGraphNode node) => ids.contains(node.id))
          .toList(),
      edges: edges
          .where(
            (AssistantMemoryGraphEdge edge) =>
                ids.contains(edge.from) && ids.contains(edge.to),
          )
          .toList(),
      projects: projects,
      projectNames: projectNames,
      activeTurns: _activeTurns,
    );
  }

  /// 由记忆记录、模块目录与执行中的回合构建图谱。
  ///
  /// [projectNames] 提供项目根标题。项目根来自记忆记录、执行中的回合与模块行
  /// 三处的项目归属：只有模块、还没有记忆的项目也有项目根。模块节点来自模块
  /// 目录、模块记录和执行中的回合，记录里的模块路径只用于决定记忆挂在哪个
  /// 模块上，不会自行生成模块节点；找不到对应模块节点的记忆挂到该项目的
  /// 「未分类」模块下。模块行按自身的项目归属落到对应项目；没有项目上下文
  /// （整个空间都没有项目归属）时模块路径直接成节点。
  ///
  factory AssistantMemoryGraphSnapshot.fromRecords({
    required List<AssistantMemoryModule> modules,
    required List<AssistantMemoryRecord> records,
    List<AssistantActiveTurn> activeTurns = const <AssistantActiveTurn>[],
    bool includeEmptyModules = true,
    Map<String, String> projectNames = const <String, String>{},
  }) {
    final Map<String, AssistantMemoryGraphNode> nodes =
        <String, AssistantMemoryGraphNode>{};
    final Map<String, AssistantMemoryGraphEdge> edges =
        <String, AssistantMemoryGraphEdge>{};
    final Set<String> projects = <String>{
      for (final AssistantMemoryRecord record in records)
        if (record.projectId.isNotEmpty) record.projectId,
      for (final AssistantActiveTurn turn in activeTurns)
        if (turn.projectId.isNotEmpty) turn.projectId,
      // 模块行自带项目归属：只有模块、还没有记忆的项目同样要有项目根，
      // 否则模块会失去项目前缀，串到别的项目视图里。
      for (final AssistantMemoryModule module in modules)
        if (includeEmptyModules && module.projectId.isNotEmpty)
          module.projectId,
    };
    final List<String> orderedProjects = projects.toList()..sort();
    void edge(String from, String to, String relation) {
      edges['$from|$to|$relation'] = AssistantMemoryGraphEdge(
        from,
        to,
        relation,
      );
    }

    for (final String projectId in orderedProjects) {
      final AssistantMemoryGraphNode project = _projectNode(
        projectId,
        projectNames,
      );
      nodes[project.id] = project;
      final AssistantMemoryGraphNode unclassified = _unclassifiedNode(
        projectId,
      );
      nodes[unclassified.id] = unclassified;
      edge(project.id, unclassified.id, '项目归属');
    }

    /// 模块树按项目建立；路径的每一段都是一个模块节点。
    final Map<String, Set<String>> treePaths = <String, Set<String>>{};
    void addModule(String projectId, String path) {
      final String normalized = _normalizeModulePath(path);
      if (normalized.isEmpty) return;
      final Set<String> known = treePaths[projectId] ??= <String>{};
      final List<String> parts = normalized.split('/');
      var parent = '';
      for (final String part in parts) {
        final String full = parent.isEmpty ? part : '$parent/$part';
        final String id = _moduleNodeId(projectId, full);
        known.add(full);
        nodes.putIfAbsent(
          id,
          () => AssistantMemoryGraphNode(
            id: id,
            title: part,
            kind: 'module',
            module: full,
            projectId: projectId,
            executing: _turnCoversModule(activeTurns, projectId, full),
          ),
        );
        if (parent.isEmpty) {
          if (projectId.isNotEmpty) {
            edge(_projectNodeId(projectId), id, '项目归属');
          }
        } else {
          edge(_moduleNodeId(projectId, parent), id, '模块层级');
        }
        parent = full;
      }
    }

    if (includeEmptyModules) {
      // 模块行按自身项目归属落到对应项目根下；未归属项目的模块行只在整个
      // 空间都没有项目时才按纯路径成节点，否则不进任何项目的模块树。
      for (final AssistantMemoryModule module in modules) {
        if (module.projectId.isEmpty) {
          if (orderedProjects.isEmpty) addModule('', module.name);
          continue;
        }
        addModule(module.projectId, module.name);
      }
    }

    for (final AssistantMemoryRecord record in records) {
      if (record.kind != AssistantMemoryKind.module) continue;
      if (record.projectId.isNotEmpty) {
        addModule(record.projectId, record.module);
      } else if (orderedProjects.isEmpty) {
        addModule('', record.module);
      }
    }
    for (final AssistantActiveTurn turn in activeTurns) {
      if (turn.projectId.isNotEmpty) {
        addModule(turn.projectId, turn.module);
      } else if (orderedProjects.isEmpty) {
        addModule('', turn.module);
      }
    }

    // 模块到认知对象的导航归类：只在模块节点存在的项目里连边，对象节点按
    // 对象 id 合成，投影侧会用索引里的完整信息替换同名节点。
    for (final AssistantMemoryModule module in modules) {
      if (module.projectId.isEmpty || module.name.isEmpty) continue;
      final String moduleId = _moduleNodeId(module.projectId, module.name);
      final AssistantMemoryGraphNode? moduleNode = nodes[moduleId];
      if (moduleNode == null) continue;
      for (final String raw in module.objectRefs) {
        final String objectId = raw.trim();
        if (!isProjectFileRef(objectId)) continue;
        final String target = _objectNodeId(objectId);
        if (!nodes.containsKey(target)) {
          nodes[target] = AssistantMemoryGraphNode(
            id: target,
            title: objectId,
            kind: 'object',
            projectId: module.projectId,
          );
        }
        edge(moduleId, target, assistantMemoryModuleObjectRelation);
      }
    }

    final Map<String, String> entityTitles = <String, String>{};
    final Map<String, Set<String>> memoryEntities = <String, Set<String>>{};
    for (final AssistantMemoryRecord record in records) {
      if (record.kind == AssistantMemoryKind.module) continue;
      final String module = _normalizeModulePath(record.module);
      final String id = 'memory:${record.id}';
      final String text = record.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      nodes[id] = AssistantMemoryGraphNode(
        id: id,
        title: text.runes.length > 50
            ? '${String.fromCharCodes(text.runes.take(50))}…'
            : text,
        kind: record.kind.wireName,
        module: module,
        conversationId: record.conversationId,
        projectId: record.projectId,
        record: record,
      );
      if (record.projectId.isNotEmpty) {
        final Set<String> known =
            treePaths[record.projectId] ?? const <String>{};
        final String owner = module.isNotEmpty && known.contains(module)
            ? _moduleNodeId(record.projectId, module)
            : _unclassifiedModuleNodeId(record.projectId);
        edge(owner, id, record.manualAssignment ? '手动归属' : '记忆归属');
        for (final String raw in record.objectRefs) {
          final String objectId = raw.trim();
          if (!isProjectFileRef(objectId)) continue;
          final String target = _objectNodeId(objectId);
          if (!nodes.containsKey(target)) {
            nodes[target] = AssistantMemoryGraphNode(
              id: target,
              title: objectId,
              kind: 'object',
              projectId: record.projectId,
            );
          }
          edge(id, target, assistantMemoryObjectReferenceRelation);
        }
      }
      final Set<String> entityKeys = <String>{};
      for (final String raw in record.entities) {
        final String name = raw.trim();
        if (name.isEmpty) continue;
        final String key = name.toLowerCase();
        entityTitles.putIfAbsent(key, () => name);
        entityKeys.add(key);
      }
      memoryEntities[id] = entityKeys;
    }

    for (final MapEntry<String, String> entry in entityTitles.entries) {
      nodes['entity:${entry.key}'] = AssistantMemoryGraphNode(
        id: 'entity:${entry.key}',
        title: entry.value,
        kind: 'entity',
      );
    }
    for (final MapEntry<String, Set<String>> entry in memoryEntities.entries) {
      final List<String> keys = entry.value.toList()..sort();
      for (final String key in keys) {
        edge('entity:$key', entry.key, '提及');
      }
      for (var left = 0; left < keys.length; left++) {
        for (var right = left + 1; right < keys.length; right++) {
          edge('entity:${keys[left]}', 'entity:${keys[right]}', '共现');
        }
      }
    }

    return AssistantMemoryGraphSnapshot(
      nodes: nodes.values.toList(),
      edges: edges.values.toList(),
      projects: projects,
      projectNames: Map<String, String>.unmodifiable(projectNames),
      activeTurns: List<AssistantActiveTurn>.unmodifiable(activeTurns),
    );
  }
}
