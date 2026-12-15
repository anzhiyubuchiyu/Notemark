import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/aoci_graph_source.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_projection.dart';

const String _codeId = 'code:internal/store.go';
const String _databaseId = 'database://primary/public/store';
const String _codeNodeId = 'aoci:$_codeId';
const String _databaseNodeId = 'aoci:$_databaseId';
const String _projectId = 'note-project-a';
const String _projectNodeId = 'project:$_projectId';
const String _unclassifiedNodeId = 'module:$_projectId/未分类';

void main() {
  test('AOCI 强关系按完整标识解析，保留方向并列出悬挂引用', () {
    final AociGraphEntry code = _entry(
      _codeId,
      relations: <String>[
        _databaseId,
        _databaseId,
        _codeId,
        'Store',
        'database://primary/archive/store',
        'DATABASE://primary/public/store',
      ],
    );
    final AociGraphEntry database = _entry(
      _databaseId,
      kind: AociObjectKind.database,
      relations: <String>[_codeId],
    );
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(
          memory: const AssistantMemoryGraphSnapshot(),
          cognition: _cognition(<AociGraphEntry>[code, database]),
        );

    expect(projection.byId[_codeNodeId]?.kind, 'aoci-code');
    expect(projection.byId[_databaseNodeId]?.kind, 'aoci-database');
    expect(projection.byId[_codeNodeId]?.title, 'Store');
    expect(projection.byId[_databaseNodeId]?.title, 'Store');
    expect(projection.byId[_codeNodeId]?.module, _codeId);
    expect(projection.byId[_databaseNodeId]?.module, _databaseId);
    expect(projection.entriesByNodeId[_codeNodeId], same(code));
    expect(projection.entriesByNodeId[_databaseNodeId], same(database));
    expect(
      _edgeKeys(projection.graph.edges),
      unorderedEquals(<(String, String, String)>[
        (_codeNodeId, _databaseNodeId, 'AOCI 强关系'),
        (_databaseNodeId, _codeNodeId, 'AOCI 强关系'),
      ]),
    );
    expect(projection.relationsOf(_codeNodeId), hasLength(2));
    expect(projection.relationsOf(_databaseNodeId), hasLength(2));
    expect(projection.unresolvedOf(_codeNodeId), <String>[
      'Store',
      'database://primary/archive/store',
      'DATABASE://primary/public/store',
    ]);
    expect(projection.unresolvedOf(_databaseNodeId), isEmpty);
    expect(projection.relationsOf('missing'), isEmpty);
    expect(projection.unresolvedOf('missing'), isEmpty);
  });

  test('对象引用使用显式 objectRefs，并保留原始记忆边', () {
    final AssistantMemoryRecord matching = _record(
      'exact',
      objectRefs: <String>[_codeId, _codeId],
      entities: <String>['Store'],
      manualAssignment: true,
    );
    final AssistantMemoryGraphSnapshot memory = _memory(<AssistantMemoryRecord>[
      matching,
      _record(
        'description',
        text: '查询 $_databaseId 的结论',
        entities: <String>['Store', ' $_databaseId', _codeId.toUpperCase()],
      ),
      _record(
        'other',
        projectId: 'note-project-b',
        entities: <String>[_codeId],
      ),
      _record(
        'uppercase',
        projectId: _projectId.toUpperCase(),
        entities: <String>[_codeId],
      ),
      _record('unassigned', projectId: '', entities: <String>[_codeId]),
    ]);
    final AociGraphSnapshot cognition = _cognition(<AociGraphEntry>[
      _entry(_codeId),
      _entry(_databaseId, kind: AociObjectKind.database),
    ]);
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(memory: memory, cognition: cognition);

    expect(
      _edgeKeys(projection.relationsOf(_codeNodeId)),
      <(String, String, String)>[('memory:exact', _codeNodeId, '对象引用')],
    );
    expect(projection.relationsOf(_databaseNodeId), isEmpty);
    expect(projection.byId['memory:exact']?.record, same(matching));
    expect(projection.graph.projects, memory.projects);
    // 记录里的模块路径不在项目模块树里，记忆统一挂在项目的「未分类」模块下；
    // 项目到模块的「项目归属」边同样进入投影。
    expect(
      projection.graph.edges
          .map((AssistantMemoryGraphEdge edge) => edge.relation)
          .toSet(),
      <String>{'项目归属', '记忆归属', '手动归属', '提及', '对象引用'},
    );
    expect(
      memory.edges.map((AssistantMemoryGraphEdge edge) => edge.relation),
      contains('共现'),
    );
  });

  test('目录按视角搜索记忆全文以及 AOCI 路径和 FRAS 证据', () {
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(
          memory: _memory(<AssistantMemoryRecord>[
            _record(
              'search',
              conversationId: 'Review-Session-26',
              projectId: 'Receipts-Project-42',
              module: 'Finance/Verification',
              text:
                  'This introduction is long enough to be shortened in the '
                  'directory title. The evidence keyword is ReversalMarker.',
              entities: <String>['StoreAlias'],
            ),
          ]),
          cognition: _cognition(<AociGraphEntry>[
            _entry(
              _codeId,
              tag: 'ReceiptsTag',
              purpose: 'Normalize incoming receipts',
              relations: <String>['code:internal/absent_route.go'],
              access: 'SubmitReceipts API',
              constraint: 'Forbid mutable currencies',
              volumePath: '.aoci/code/ledger.assets',
            ),
          ]),
        );

    expect(
      projection.byId['memory:search']?.title,
      isNot(contains('ReversalMarker')),
    );
    for (final String query in <String>[
      '  REVERSALMARKER ',
      'storealias',
      'FINANCE/VERIFICATION',
      'review-session-26',
      'receipts-PROJECT-42',
    ]) {
      expect(
        _nodeIds(
          projection.browse(query: query, lens: AssistantGraphLens.memory),
        ),
        contains('memory:search'),
        reason: query,
      );
    }
    for (final String query in <String>[
      'CODE:INTERNAL/STORE.GO',
      'LEDGER.ASSETS',
      'receiptstag',
      'NORMALIZE INCOMING RECEIPTS',
      'ABSENT_ROUTE.GO',
      'SUBMITRECEIPTS',
      'mutable CURRENCIES',
    ]) {
      expect(
        _nodeIds(
          projection.browse(query: query, lens: AssistantGraphLens.cognition),
        ),
        <String>[_codeNodeId],
        reason: query,
      );
    }
    expect(
      _nodeIds(projection.browse(query: 'STORE')),
      containsAll(<String>['memory:search', 'entity:storealias', _codeNodeId]),
    );
    expect(
      _nodeIds(projection.browse(lens: AssistantGraphLens.memory)),
      isNot(contains(_codeNodeId)),
    );
    expect(
      projection.browse(
        query: 'ReversalMarker',
        lens: AssistantGraphLens.cognition,
      ),
      isEmpty,
    );
    expect(projection.relationsOf(_codeNodeId), isEmpty);
  });

  test('聚焦画布按候选取一跳，优先绘制跨来源的直接邻居', () {
    const String distant = 'code:internal/archive.go';
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(
          memory: _memory(<AssistantMemoryRecord>[
            _record('linked', objectRefs: <String>[_codeId]),
            _record('unrelated'),
          ]),
          cognition: _cognition(<AociGraphEntry>[
            _entry(_codeId, relations: <String>[_databaseId]),
            _entry(
              _databaseId,
              kind: AociObjectKind.database,
              relations: <String>[distant],
            ),
            _entry(distant),
          ]),
        );
    final List<AssistantMemoryGraphNode> projectNodes = projection.browse(
      lens: AssistantGraphLens.cognition,
    );
    final AssistantMemoryGraphSnapshot neighborhood = projection.canvas(
      candidates: projectNodes,
      focusId: _codeNodeId,
    );
    expect(
      _nodeIds(neighborhood.nodes),
      unorderedEquals(<String>[_codeNodeId, _databaseNodeId, 'memory:linked']),
    );

    final AssistantMemoryGraphSnapshot limited = projection.canvas(
      candidates: projectNodes,
      focusId: _codeNodeId,
      limit: 2,
    );
    expect(_nodeIds(limited.nodes), <String>[_codeNodeId, 'memory:linked']);
    expect(_edgeKeys(limited.edges), <(String, String, String)>[
      ('memory:linked', _codeNodeId, '对象引用'),
    ]);
    expect(projection.relationsOf(_codeNodeId), hasLength(2));
    expect(neighborhood.edges.length - limited.edges.length, 1);
    expect(limited.projects, projection.graph.projects);

    final List<AssistantMemoryGraphNode> noMatches = projection.browse(
      query: '无结果',
    );
    expect(noMatches, isEmpty);
    expect(
      _nodeIds(
        projection.canvas(candidates: noMatches, focusId: _codeNodeId).nodes,
      ),
      <String>[_codeNodeId, 'memory:linked'],
    );
    expect(
      _nodeIds(
        projection
            .canvas(candidates: noMatches, focusId: _codeNodeId, limit: 0)
            .nodes,
      ),
      <String>[_codeNodeId],
    );
    expect(
      _nodeIds(
        projection
            .canvas(
              candidates: projection.browse(lens: AssistantGraphLens.memory),
              focusId: 'memory:linked',
            )
            .nodes,
      ),
      contains(_codeNodeId),
    );
  });

  test('全景对候选确定性截断，并为有效焦点保留位置', () {
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(
          memory: _memory(<AssistantMemoryRecord>[
            _record('first', module: ''),
            _record('second', module: ''),
            _record('last', module: ''),
          ]),
        );
    final List<AssistantMemoryGraphNode> candidates = projection.browse();
    // 项目根与「未分类」模块也在目录里，画布候选按节点顺序截断。
    expect(candidates, hasLength(5));
    expect(
      _nodeIds(projection.canvas(candidates: candidates, limit: 2).nodes),
      <String>[_projectNodeId, _unclassifiedNodeId],
    );
    expect(
      _nodeIds(
        projection
            .canvas(candidates: candidates, focusId: 'stale', limit: 2)
            .nodes,
      ),
      <String>[_projectNodeId, _unclassifiedNodeId],
    );
    expect(
      _nodeIds(
        projection
            .canvas(
              candidates: candidates,
              focusId: 'memory:last',
              focusOnly: false,
              limit: 2,
            )
            .nodes,
      ),
      <String>['memory:last', _unclassifiedNodeId],
    );
  });

  test('模块到认知对象的模块归类经投影保留，索引条目覆盖占位节点', () {
    const String modulePath = 'Ops/Store';
    const String moduleNodeId = 'module:$_projectId/$modulePath';
    final AssistantMemoryGraphSnapshot memory =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm',
              name: modulePath,
              updatedMs: 1,
              projectId: _projectId,
              objectRefs: <String>[_codeId, _databaseId],
            ),
          ],
          records: <AssistantMemoryRecord>[_record('a', module: modulePath)],
        );
    final AociGraphSnapshot cognition = _cognition(<AociGraphEntry>[
      _entry(_codeId),
      _entry(_databaseId, kind: AociObjectKind.database),
    ]);

    // 没有接入索引时对象节点是占位节点，模块归类边仍然在。
    final AssistantMemoryGraphProjection placeholder =
        AssistantMemoryGraphProjection(memory: memory);
    expect(placeholder.byId[_codeNodeId]?.kind, 'aoci');
    expect(
      _edgeKeys(placeholder.relationsOf(moduleNodeId)),
      containsAll(<(String, String, String)>[
        (moduleNodeId, _codeNodeId, '模块归类'),
        (moduleNodeId, _databaseNodeId, '模块归类'),
      ]),
    );

    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(memory: memory, cognition: cognition);
    expect(projection.byId[_codeNodeId]?.kind, 'aoci-code');
    expect(projection.byId[_databaseNodeId]?.kind, 'aoci-database');
    expect(projection.entriesByNodeId.containsKey(_codeNodeId), isTrue);
    expect(
      _edgeKeys(projection.relationsOf(moduleNodeId)),
      containsAll(<(String, String, String)>[
        (moduleNodeId, _codeNodeId, '模块归类'),
        (moduleNodeId, _databaseNodeId, '模块归类'),
      ]),
    );
    expect(
      projection.graph.edges.map(
        (AssistantMemoryGraphEdge edge) => edge.relation,
      ),
      contains('模块归类'),
    );
    // 记忆轴上看得到模块与记忆，认知对象归到项目认知轴。
    expect(
      projection
          .browse(lens: AssistantGraphLens.memory)
          .map((AssistantMemoryGraphNode node) => node.id),
      containsAll(<String>[moduleNodeId, 'memory:a']),
    );
    expect(
      projection
          .browse(lens: AssistantGraphLens.cognition)
          .map((AssistantMemoryGraphNode node) => node.id),
      containsAll(<String>[_codeNodeId, _databaseNodeId]),
    );
  });

  test('切项目后投影按项目重算：根标题是项目名，另一项目的模块不出现', () {
    // 真实应用库的形态：项目只有模块行、没有记忆条目。
    const String pelican = 'ws-pelican';
    const String senbonix = 'ws-senbonix';
    final AssistantMemoryGraphSnapshot memory =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm1',
              name: '供应链/物料',
              updatedMs: 1,
              projectId: senbonix,
            ),
            AssistantMemoryModule(
              id: 'm2',
              name: '供应链/报价',
              updatedMs: 2,
              projectId: senbonix,
            ),
          ],
          records: const <AssistantMemoryRecord>[],
        ).withProjectNames(const <String, String>{
          pelican: '鹈鹕测试',
          senbonix: 'senbonix',
        });
    List<AssistantMemoryGraphNode> modulesOf(
      AssistantMemoryGraphProjection projection,
    ) => projection
        .browse(lens: AssistantGraphLens.memory)
        .where((AssistantMemoryGraphNode node) => node.kind == 'module')
        .toList();

    final AssistantMemoryGraphProjection pelicanView =
        AssistantMemoryGraphProjection(
          memory: memory.scope(projectId: pelican),
        );
    expect(_nodeIds(modulesOf(pelicanView)), <String>[
      'module:$pelican/未分类',
    ], reason: '没有模块的项目只剩合成的未分类模块');
    expect(pelicanView.byId['project:$pelican']?.title, '鹈鹕测试');
    expect(
      pelicanView.byId.keys.where(
        (String id) => id.startsWith('module:$senbonix/'),
      ),
      isEmpty,
      reason: '另一项目的模块不进入本项目的画布与目录',
    );
    expect(
      _edgeKeys(pelicanView.graph.edges),
      contains(('project:$pelican', 'module:$pelican/未分类', '项目归属')),
    );

    final AssistantMemoryGraphProjection senbonixView =
        AssistantMemoryGraphProjection(
          memory: memory.scope(projectId: senbonix),
        );
    expect(modulesOf(senbonixView), hasLength(4), reason: '3 个模块 + 未分类');
    expect(senbonixView.byId['project:$senbonix']?.title, 'senbonix');
    expect(_nodeIds(modulesOf(senbonixView)), contains('module:$senbonix/未分类'));
    expect(
      senbonixView.byId.keys.where(
        (String id) => id.startsWith('module:$pelican/'),
      ),
      isEmpty,
    );
  });

  test('聚焦画布与投影快照都保留项目显示名', () {
    final AssistantMemoryGraphSnapshot memory =
        _memory(<AssistantMemoryRecord>[_record('a')]).withProjectNames(
          const <String, String>{_projectId: '工作台', 'note-project-b': '归档项目'},
        );
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(memory: memory);

    // 投影重建快照时也带项目显示名，否则按项目 id 合成的根只能显示裸标识。
    expect(projection.graph.projectNames, containsPair(_projectId, '工作台'));
    expect(projection.byId[_projectNodeId]?.title, '工作台');

    final AssistantMemoryGraphSnapshot canvas = projection.canvas(
      candidates: projection.browse(),
      focusId: 'memory:a',
    );
    expect(
      _nodeIds(canvas.nodes),
      isNot(contains(_projectNodeId)),
      reason: '聚焦画布裁成一跳邻居，项目根不在其中',
    );
    expect(
      canvas.projectNames,
      containsPair(_projectId, '工作台'),
      reason: '聚焦画布保留项目显示名，思维导图据此合成项目根',
    );
    expect(canvas.projects, projection.graph.projects);

    final AssistantMemoryGraphSnapshot all = projection.canvas(
      candidates: projection.browse(),
    );
    expect(all.projectNames, projection.graph.projectNames);
  });

  test('项目根与项目归属边经投影保留', () {
    final AssistantMemoryGraphSnapshot memory =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _record('a', projectId: 'p1'),
            _record('b', projectId: 'p2'),
          ],
        ).withProjectNames(const <String, String>{'p1': '工作台', 'p2': '其他项目'});
    final AssistantMemoryGraphProjection projection =
        AssistantMemoryGraphProjection(memory: memory);

    expect(projection.byId['project:p1']?.title, '工作台');
    expect(projection.byId['project:p1']?.kind, 'project');
    expect(projection.byId['project:p2']?.title, '其他项目');
    expect(
      _edgeKeys(projection.graph.edges),
      containsAll(<(String, String, String)>[
        ('project:p1', 'module:p1/未分类', '项目归属'),
        ('module:p1/未分类', 'memory:a', '记忆归属'),
        ('project:p2', 'module:p2/未分类', '项目归属'),
        ('module:p2/未分类', 'memory:b', '记忆归属'),
      ]),
    );
    expect(
      _nodeIds(projection.browse(lens: AssistantGraphLens.memory)),
      containsAll(<String>['project:p1', 'project:p2']),
    );
  });
}

List<String> _nodeIds(Iterable<AssistantMemoryGraphNode> nodes) => <String>[
  for (final AssistantMemoryGraphNode node in nodes) node.id,
];

AssistantMemoryRecord _record(
  String id, {
  String projectId = _projectId,
  String conversationId = 'conversation-a',
  String module = 'Ops/Store',
  String text = 'Receipt history',
  List<String> entities = const <String>[],
  List<String> objectRefs = const <String>[],
  bool manualAssignment = false,
}) => AssistantMemoryRecord(
  id: id,
  projectId: projectId,
  conversationId: conversationId,
  kind: AssistantMemoryKind.fact,
  module: module,
  text: text,
  createdMs: 1,
  entities: entities,
  objectRefs: objectRefs,
  manualAssignment: manualAssignment,
);

AssistantMemoryGraphSnapshot _memory(List<AssistantMemoryRecord> records) =>
    AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: records,
    );

AociGraphEntry _entry(
  String id, {
  AociObjectKind kind = AociObjectKind.code,
  String title = 'Store',
  List<String> relations = const <String>[],
  String tag = '',
  String purpose = '',
  String access = '',
  String constraint = '',
  String volumePath = '.aoci/code/objects.aoci',
}) => AociGraphEntry(
  id: id,
  kind: kind,
  title: title,
  tag: tag,
  purpose: purpose,
  relations: relations,
  access: access,
  constraint: constraint,
  volumePath: volumePath,
  lineNumber: 3,
);

AociGraphSnapshot _cognition(List<AociGraphEntry> entries) => AociGraphSnapshot(
  rootPath: 'C:/work/receipt-repository',
  project: 'receipt-repository',
  entries: entries,
);

List<(String, String, String)> _edgeKeys(
  Iterable<AssistantMemoryGraphEdge> edges,
) => <(String, String, String)>[
  for (final AssistantMemoryGraphEdge edge in edges)
    (edge.from, edge.to, edge.relation),
];
