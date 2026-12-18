import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AssistantMemoryRecord _record(
  String id, {
  String project = 'p1',
  String conversation = 'c1',
  String module = '',
  String text = '一条记忆',
  List<String> entities = const <String>[],
  List<String> objectRefs = const <String>[],
  bool manualAssignment = false,
}) => AssistantMemoryRecord(
  id: id,
  conversationId: conversation,
  kind: AssistantMemoryKind.decision,
  module: module,
  text: text,
  createdMs: 1,
  entities: entities,
  objectRefs: objectRefs,
  projectId: project,
  manualAssignment: manualAssignment,
);

AssistantMemoryRecord _moduleRecord(
  String module, {
  String project = 'p1',
  String conversation = 'c1',
}) => AssistantMemoryRecord(
  id: 'module-${project}_$module',
  conversationId: conversation,
  kind: AssistantMemoryKind.module,
  module: module,
  text: module,
  createdMs: 1,
  projectId: project,
);

List<(String, String, String)> _edgeKeys(AssistantMemoryGraphSnapshot graph) =>
    <(String, String, String)>[
      for (final AssistantMemoryGraphEdge edge in graph.edges)
        (edge.from, edge.to, edge.relation),
    ];

List<String> _nodeIds(Iterable<AssistantMemoryGraphNode> nodes) => <String>[
  for (final AssistantMemoryGraphNode node in nodes) node.id,
];

void main() {
  test('未关联项目同时接收空标识与 default 标识的记忆及活动轮次', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'default-module',
              name: '执行模块',
              updatedMs: 1,
              projectId: unattributedMemoryProjectId,
            ),
          ],
          records: <AssistantMemoryRecord>[
            _record('legacy', project: ''),
            _record('ordinary', project: unattributedMemoryProjectId),
            _record('attributed', project: 'p1'),
          ],
          activeTurns: const <AssistantActiveTurn>[
            AssistantActiveTurn(
              id: 'running',
              conversationId: 'c1',
              projectId: unattributedMemoryProjectId,
              module: '执行模块',
            ),
          ],
        ).scope(projectId: unattributedMemoryProjectId);
    expect(
      _nodeIds(graph.nodes),
      containsAll(<String>['memory:legacy', 'memory:ordinary']),
    );
    expect(_nodeIds(graph.nodes), isNot(contains('memory:attributed')));
    expect(
      graph.nodes
          .singleWhere((node) => node.id == 'module:default/执行模块')
          .executing,
      isTrue,
    );
  });

  test('项目根下是模块与未分类模块，项目到模块用项目归属', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm',
              name: '研发/编辑器',
              updatedMs: 1,
              projectId: 'p1',
            ),
          ],
          records: <AssistantMemoryRecord>[
            _record('a', module: '研发/编辑器'),
            _record('b'),
          ],
          projectNames: const <String, String>{'p1': '工作台'},
        );

    final Map<String, AssistantMemoryGraphNode> byId =
        <String, AssistantMemoryGraphNode>{
          for (final AssistantMemoryGraphNode node in graph.nodes)
            node.id: node,
        };
    expect(byId['project:p1']?.kind, 'project');
    expect(byId['project:p1']?.title, '工作台');
    expect(byId['project:p1']?.projectId, 'p1');
    expect(byId['module:p1/未分类']?.kind, 'module');
    expect(byId['module:p1/未分类']?.title, '未分类');
    expect(byId['module:p1/未分类']?.projectId, 'p1');
    expect(byId['module:p1/研发']?.title, '研发');
    expect(byId['module:p1/研发/编辑器']?.title, '编辑器');
    expect(byId['module:p1/研发/编辑器']?.module, '研发/编辑器');
    expect(_nodeIds(graph.nodes), isNot(contains('module:研发/编辑器')));

    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('project:p1', 'module:p1/未分类', '项目归属'),
        ('project:p1', 'module:p1/研发', '项目归属'),
        ('module:p1/研发', 'module:p1/研发/编辑器', '模块层级'),
        ('module:p1/研发/编辑器', 'memory:a', '记忆归属'),
      ]),
    );
    expect(graph.projects, <String>{'p1'});
  });

  test('没有模块归属的记忆挂到该项目的未分类模块', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(id: 'm', name: '研发', updatedMs: 1),
          ],
          records: <AssistantMemoryRecord>[
            _record('empty'),
            _record('stale', module: 'notes'),
            _record('manual', module: '', manualAssignment: true),
          ],
        );

    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('module:p1/未分类', 'memory:empty', '记忆归属'),
        ('module:p1/未分类', 'memory:stale', '记忆归属'),
        ('module:p1/未分类', 'memory:manual', '手动归属'),
      ]),
    );
    expect(_nodeIds(graph.nodes), isNot(contains('module:p1/notes')));
  });

  test('两个项目的同名模块各自成节点，记忆不会串到别的项目', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _moduleRecord('研发/编辑器', project: 'p1'),
            _moduleRecord('研发/编辑器', project: 'p2'),
            _record('a', project: 'p1', module: '研发/编辑器'),
            _record('b', project: 'p2', conversation: 'c2', module: '研发/编辑器'),
          ],
        );

    final List<AssistantMemoryGraphNode> leaves = graph.nodes
        .where(
          (AssistantMemoryGraphNode node) =>
              node.kind == 'module' && node.module == '研发/编辑器',
        )
        .toList();
    expect(leaves, hasLength(2));
    expect(
      leaves.map((AssistantMemoryGraphNode node) => node.projectId),
      unorderedEquals(<String>['p1', 'p2']),
    );
    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('module:p1/研发/编辑器', 'memory:a', '记忆归属'),
        ('module:p2/研发/编辑器', 'memory:b', '记忆归属'),
        ('project:p1', 'module:p1/研发', '项目归属'),
        ('project:p2', 'module:p2/研发', '项目归属'),
      ]),
    );
    expect(
      _edgeKeys(graph),
      isNot(contains(('module:p1/研发/编辑器', 'memory:b', '记忆归属'))),
    );
  });

  test('单项目筛选保留项目根与未分类，不夹带其他项目', () {
    final AssistantMemoryGraphSnapshot full =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _moduleRecord('研发', project: 'p1'),
            _record('a', project: 'p1', module: '研发'),
            _record('b', project: 'p2', conversation: 'c2'),
          ],
        );
    final AssistantMemoryGraphSnapshot scoped = full.scope(projectId: 'p1');

    expect(
      _nodeIds(scoped.nodes),
      containsAll(<String>[
        'project:p1',
        'module:p1/未分类',
        'module:p1/研发',
        'memory:a',
      ]),
    );
    expect(
      _nodeIds(scoped.nodes),
      isNot(anyOf(contains('project:p2'), contains('memory:b'))),
    );
    expect(
      _edgeKeys(scoped),
      contains(('project:p1', 'module:p1/未分类', '项目归属')),
    );
    expect(scoped.projects, <String>{'p1', 'p2'});

    final AssistantMemoryGraphSnapshot empty = full.scope(projectId: 'p9');
    expect(
      _nodeIds(empty.nodes),
      unorderedEquals(<String>['project:p9', 'module:p9/未分类']),
      reason: '项目没有记忆时仍保留项目根与未分类模块',
    );
  });

  test('未关联项目作用域只保留没有项目归属的记忆，挂到未关联项目的未分类下', () {
    final AssistantMemoryGraphSnapshot full =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _record('a', project: 'p1'),
            _record('loose', project: '', conversation: ''),
            _record('b', project: 'p2', conversation: 'c2'),
          ],
        );
    final AssistantMemoryGraphSnapshot fallback = full.scope(
      projectId: unattributedMemoryProjectId,
    );
    expect(
      _nodeIds(fallback.nodes),
      containsAll(<String>[
        'project:default',
        'module:default/未分类',
        'memory:loose',
      ]),
    );
    expect(
      _nodeIds(fallback.nodes),
      isNot(anyOf(contains('memory:a'), contains('memory:b'))),
      reason: '有项目归属的记忆不进未关联项目',
    );
    expect(fallback.projectNames['default'] ?? 'default', isNot(isEmpty));
    expect(
      _edgeKeys(fallback),
      containsAll(<(String, String, String)>[
        ('project:default', 'module:default/未分类', '项目归属'),
        ('module:default/未分类', 'memory:loose', '记忆归属'),
      ]),
    );
    // 未关联项目的根标题由页面提供显示名；没有名字时退回 id。
    expect(
      fallback.nodes
          .firstWhere((AssistantMemoryGraphNode node) => node.kind == 'project')
          .title,
      'default',
    );
  });

  test('项目显示名只改项目根标题，不会凭空加出项目根', () {
    final AssistantMemoryGraphSnapshot plain =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[_record('a')],
        );
    expect(
      plain.nodes
          .firstWhere((AssistantMemoryGraphNode node) => node.kind == 'project')
          .title,
      'p1',
    );

    final AssistantMemoryGraphSnapshot named = plain.withProjectNames(
      const <String, String>{'p1': '工作台', 'p9': '未使用项目'},
    );
    expect(
      named.nodes
          .firstWhere((AssistantMemoryGraphNode node) => node.kind == 'project')
          .title,
      '工作台',
    );
    expect(_nodeIds(named.nodes), isNot(contains('project:p9')));
    expect(
      named
          .scope(projectId: 'p1')
          .nodes
          .firstWhere((AssistantMemoryGraphNode node) => node.kind == 'project')
          .title,
      '工作台',
      reason: '筛选后项目根仍用显示名',
    );
  });

  test('没有项目上下文时只按模块列表构建，模块路径直接成节点', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(id: 'a', name: '研发/编辑器', updatedMs: 1),
            AssistantMemoryModule(id: 'b', name: '空模块', updatedMs: 0),
          ],
          records: const <AssistantMemoryRecord>[],
        );
    expect(
      _nodeIds(graph.nodes),
      unorderedEquals(<String>['module:研发', 'module:研发/编辑器', 'module:空模块']),
    );
    expect(
      graph.nodes.any(
        (AssistantMemoryGraphNode node) => node.kind == 'project',
      ),
      isFalse,
    );
    expect(_edgeKeys(graph), <(String, String, String)>[
      ('module:研发', 'module:研发/编辑器', '模块层级'),
    ]);
    expect(graph.projects, isEmpty);
  });

  test('只有模块行、没有记忆时，模块按自身项目归属落到项目根下', () {
    // 应用库里会出现「有模块、还没有任何记忆」的项目：模块行自带项目归属，
    // 项目根因此也要由模块行提供，否则模块会丢项目前缀变成跨项目的公共节点。
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm1',
              name: '品牌/视觉规范',
              updatedMs: 2,
              projectId: 'p1',
            ),
            AssistantMemoryModule(
              id: 'm2',
              name: '供应链/物料',
              updatedMs: 1,
              projectId: 'p2',
            ),
          ],
          records: const <AssistantMemoryRecord>[],
        );

    final Map<String, AssistantMemoryGraphNode> byId =
        <String, AssistantMemoryGraphNode>{
          for (final AssistantMemoryGraphNode node in graph.nodes)
            node.id: node,
        };
    expect(
      _nodeIds(graph.nodes),
      containsAll(<String>[
        'project:p1',
        'module:p1/未分类',
        'module:p1/品牌',
        'module:p1/品牌/视觉规范',
        'project:p2',
        'module:p2/未分类',
        'module:p2/供应链',
        'module:p2/供应链/物料',
      ]),
    );
    expect(
      _nodeIds(graph.nodes),
      isNot(anyOf(contains('module:品牌/视觉规范'), contains('module:供应链/物料'))),
      reason: '模块路径带项目前缀，两个项目的同名模块不会共用节点',
    );
    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('project:p1', 'module:p1/品牌', '项目归属'),
        ('module:p1/品牌', 'module:p1/品牌/视觉规范', '模块层级'),
        ('project:p2', 'module:p2/未分类', '项目归属'),
        ('project:p2', 'module:p2/供应链', '项目归属'),
      ]),
    );
    expect(graph.projects, <String>{'p1', 'p2'});
    expect(byId['module:p1/未分类']?.projectId, 'p1');
    expect(byId['module:p1/未分类']?.kind, 'module');
    expect(
      graph.nodes
          .where((AssistantMemoryGraphNode node) => node.kind == 'project')
          .map((AssistantMemoryGraphNode node) => node.id),
      unorderedEquals(<String>['project:p1', 'project:p2']),
      reason: '「未分类」是模块节点，项目根只有项目名的那两个',
    );
  });

  test('单项目筛选不夹带没有项目归属的模块节点', () {
    // 未归属项目的历史模块行只在空间没有项目时按纯路径成节点；
    // 一旦按项目筛选，它们不属于任何项目，不能夹带进该项目视图。
    final AssistantMemoryGraphSnapshot orphanOnly =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(id: 'legacy', name: '旧模块/子项', updatedMs: 1),
          ],
          records: const <AssistantMemoryRecord>[],
        );
    expect(
      _nodeIds(orphanOnly.nodes),
      unorderedEquals(<String>['module:旧模块', 'module:旧模块/子项']),
    );

    final AssistantMemoryGraphSnapshot scoped = orphanOnly.scope(
      projectId: 'p1',
    );
    expect(
      _nodeIds(scoped.nodes),
      unorderedEquals(<String>['project:p1', 'module:p1/未分类']),
      reason: '没有项目归属的模块不进任何单项目视图',
    );
    expect(_edgeKeys(scoped), <(String, String, String)>[
      ('project:p1', 'module:p1/未分类', '项目归属'),
    ], reason: '「未分类」是项目根下的二级节点，项目根只连到它');
  });

  test('模块行按项目归属落到对应项目，未归属的行不进项目树', () {
    final List<AssistantMemoryRecord> records = <AssistantMemoryRecord>[
      _record('a', project: 'p1'),
      _record('b', project: 'p2', conversation: 'c2'),
    ];
    final AssistantMemoryGraphSnapshot scoped =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm1',
              name: '研发',
              updatedMs: 1,
              projectId: 'p1',
              objectRefs: <String>['code:lib/dev.go'],
            ),
            AssistantMemoryModule(
              id: 'm2',
              name: '研发',
              updatedMs: 2,
              projectId: 'p2',
            ),
          ],
          records: records,
        );
    expect(
      _nodeIds(scoped.nodes),
      containsAll(<String>['module:p1/研发', 'module:p2/研发']),
    );
    expect(
      _edgeKeys(scoped),
      containsAll(<(String, String, String)>[
        ('project:p1', 'module:p1/研发', '项目归属'),
        ('project:p2', 'module:p2/研发', '项目归属'),
      ]),
    );

    final AssistantMemoryGraphSnapshot legacy =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(id: 'legacy', name: '旧模块', updatedMs: 1),
          ],
          records: records,
        );
    expect(
      _nodeIds(legacy.nodes),
      isNot(anyOf(contains('module:p1/旧模块'), contains('module:p2/旧模块'))),
      reason: '未归属项目的旧模块行不进任何项目的模块树',
    );

    final AssistantMemoryGraphSnapshot closed =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm1',
              name: '研发',
              updatedMs: 1,
              projectId: 'p1',
              objectRefs: <String>['code:lib/dev.go'],
            ),
          ],
          records: records,
          includeEmptyModules: false,
        );
    expect(_nodeIds(closed.nodes), isNot(contains('module:p1/研发')));
    expect(
      _nodeIds(closed.nodes),
      containsAll(<String>['module:p1/未分类', 'module:p2/未分类']),
    );
  });

  test('模块到认知对象产出模块归类边，缺失的模块与空对象不产出', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm',
              name: '研发/编辑器',
              updatedMs: 1,
              projectId: 'p1',
              objectRefs: <String>[
                'code:lib/editor.go',
                'code:lib/store.go',
                'invalid-ref',
                ' ',
              ],
            ),
            AssistantMemoryModule(
              id: 'legacy-object',
              name: '旧模块',
              updatedMs: 2,
              objectRefs: <String>['code:lib/legacy.go'],
            ),
          ],
          records: <AssistantMemoryRecord>[_record('a', module: '研发/编辑器')],
        );

    final Map<String, AssistantMemoryGraphNode> byId =
        <String, AssistantMemoryGraphNode>{
          for (final AssistantMemoryGraphNode node in graph.nodes)
            node.id: node,
        };
    expect(byId['object:code:lib/editor.go']?.kind, 'object');
    expect(byId['object:code:lib/store.go']?.kind, 'object');
    expect(byId.containsKey('object:invalid-ref'), isFalse);
    expect(
      byId.containsKey('object:code:lib/legacy.go'),
      isFalse,
      reason: '没有项目归属的模块不生成模块归类对象',
    );
    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('module:p1/研发/编辑器', 'object:code:lib/editor.go', '模块归类'),
        ('module:p1/研发/编辑器', 'object:code:lib/store.go', '模块归类'),
      ]),
    );
    expect(byId.containsKey('object:'), isFalse, reason: '空白对象 id 不产出节点与边');
    expect(
      _edgeKeys(graph),
      isNot(contains(('module:p1/不存在的模块', 'object:code:lib/other.go', '模块归类'))),
      reason: '模块节点不存在时不产出模块归类边',
    );
    expect(
      byId.containsKey('object:code:lib/other.go'),
      isFalse,
      reason: '缺失模块的对象不产出节点',
    );
  });

  test('记忆 objectRefs 产出对象引用边，entities 不会隐式指向项目文件', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[],
          records: <AssistantMemoryRecord>[
            _record(
              'linked',
              project: 'p1',
              objectRefs: <String>[
                'code:lib/editor.go',
                'code:lib/store.go',
                ' ',
              ],
              entities: <String>['code:lib/implicit.go'],
            ),
            _record(
              'unassigned',
              project: '',
              objectRefs: <String>['code:lib/unassigned.go'],
            ),
          ],
        );
    final List<(String, String, String)> edges = _edgeKeys(graph);
    expect(
      edges,
      containsAll(<(String, String, String)>[
        ('memory:linked', 'object:code:lib/editor.go', '对象引用'),
        ('memory:linked', 'object:code:lib/store.go', '对象引用'),
      ]),
    );
    expect(
      edges,
      isNot(contains(('memory:linked', 'object:code:lib/implicit.go', '对象引用'))),
    );
    expect(
      edges,
      isNot(
        contains((
          'memory:unassigned',
          'object:code:lib/unassigned.go',
          '对象引用',
        )),
      ),
      reason: '没有项目归属的记忆不能生成对象引用边',
    );
  });
  test('模块归类可按纯路径与项目内路径匹配', () {
    final AssistantMemoryGraphSnapshot graph =
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: const <AssistantMemoryModule>[
            AssistantMemoryModule(
              id: 'm1',
              name: '研发',
              updatedMs: 1,
              projectId: 'p1',
              objectRefs: <String>['code:lib/dev.go'],
            ),
            AssistantMemoryModule(
              id: 'm2',
              name: '运营',
              updatedMs: 2,
              projectId: 'p1',
              objectRefs: <String>['code:lib/ops.go'],
            ),
          ],
          records: <AssistantMemoryRecord>[_record('a', project: 'p1')],
        );
    expect(
      _edgeKeys(graph),
      containsAll(<(String, String, String)>[
        ('module:p1/研发', 'object:code:lib/dev.go', '模块归类'),
        ('module:p1/运营', 'object:code:lib/ops.go', '模块归类'),
      ]),
    );
  });
}
