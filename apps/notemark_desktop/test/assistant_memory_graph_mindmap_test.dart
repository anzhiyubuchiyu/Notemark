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
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_mindmap.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_projection.dart';
import 'package:path/path.dart' as p;

const Key _previewKey = ValueKey<String>('memory-graph-mindmap-preview');

/// 前置环境变量 MEMORY_GRAPH_MINDMAP_PREVIEW 时输出预览图。
const bool _capturePreview = bool.fromEnvironment(
  'MEMORY_GRAPH_MINDMAP_PREVIEW',
);

/// 缩放控件的百分比文案定位键。
const Key _zoomLabelKey = ValueKey<String>('mindmap-zoom-label');

AssistantMemoryGraphNode _node(
  String id,
  String kind, {
  required String title,
  String module = '',
  String projectId = '',
}) => AssistantMemoryGraphNode(
  id: id,
  title: title,
  kind: kind,
  module: module,
  projectId: projectId,
);

/// 一个项目、两层模块、记忆、实体与认知对象各一条的最小图谱。
AssistantMemoryGraphSnapshot _sample() {
  const String projectId = 'project';
  return AssistantMemoryGraphSnapshot(
    nodes: <AssistantMemoryGraphNode>[
      _node('project:project', 'project', title: '工作台', projectId: projectId),
      _node('module:project/未分类', 'module', title: '未分类', projectId: projectId),
      _node(
        'module:project/会话恢复',
        'module',
        title: '会话恢复',
        module: '会话恢复',
        projectId: projectId,
      ),
      _node(
        'module:project/会话恢复/提交',
        'module',
        title: '提交',
        module: '会话恢复/提交',
        projectId: projectId,
      ),
      _node(
        'memory:one',
        'decision',
        title: '会话提交完成后再刷新标签页',
        module: '会话恢复/提交',
        projectId: projectId,
      ),
      _node('memory:orphan', 'fact', title: '没有归属的记忆', projectId: projectId),
      _node('entity:code:lib/a.dart', 'entity', title: 'lib/a.dart'),
      _node(
        'object:code:lib/b.dart',
        'code-file',
        title: 'lib/b.dart',
        projectId: projectId,
      ),
    ],
    edges: const <AssistantMemoryGraphEdge>[
      AssistantMemoryGraphEdge('project:project', 'module:project/未分类', '项目归属'),
      AssistantMemoryGraphEdge(
        'project:project',
        'module:project/会话恢复',
        '项目归属',
      ),
      AssistantMemoryGraphEdge(
        'module:project/会话恢复',
        'module:project/会话恢复/提交',
        '模块层级',
      ),
      AssistantMemoryGraphEdge('module:project/会话恢复/提交', 'memory:one', '记忆归属'),
      AssistantMemoryGraphEdge('entity:code:lib/a.dart', 'memory:one', '提及'),
      AssistantMemoryGraphEdge(
        'module:project/会话恢复',
        'object:code:lib/b.dart',
        '模块归类',
      ),
    ],
    projects: const <String>{projectId},
    projectNames: const <String, String>{projectId: '工作台'},
  );
}

/// 目视检查用的中等规模图谱：一个项目、六个模块（含一层父子）、
/// 八条记忆、六个认知对象；记忆自带的实体作为更外层的叶子。
AssistantMemoryGraphSnapshot _previewGraph() {
  const String projectId = 'workbench';
  const List<(String, String)> modules = <(String, String)>[
    ('应用编排与舰队', '应用编排与舰队'),
    ('应用编排与舰队/应用服务编排', '应用服务编排'),
    ('记忆与知识图谱', '记忆与知识图谱'),
    ('编辑器与排版', '编辑器与排版'),
    ('交付与构建', '交付与构建'),
    ('协作与团队', '协作与团队'),
  ];
  const List<(String, String, String)> memories = <(String, String, String)>[
    ('decision', '应用编排与舰队/应用服务编排', '编排入口统一走应用服务，舰队只负责下发与回收。'),
    ('fact', '应用编排与舰队/应用服务编排', '应用服务按租户分片部署，滚动升级不中断现有会话。'),
    ('decision', '记忆与知识图谱', '记忆图谱按项目隔离模块树，跨项目同名路径不合并。'),
    ('fact', '记忆与知识图谱', '实体从记忆正文抽取，提及关系由实体指向记忆。'),
    ('preference', '编辑器与排版', '正文 14 号、辅助 13 号，标题只靠字号与字重建立层级。'),
    ('fact', '编辑器与排版', '表格列宽按内容测量，超宽时整体横向滚动。'),
    ('decision', '交付与构建', '构建产物按平台分包，桌面端只带当前平台的动态库。'),
    ('preference', '协作与团队', '团队会话保留最近一轮执行摘要，历史轮次折叠显示。'),
  ];
  const List<String> entities = <String>[
    'code:lib/orchestration/fleet.dart',
    'code:lib/orchestration/service.dart',
    'code:lib/graph/projection.dart',
    'code:lib/graph/mention.dart',
    'code:lib/editor/typography.dart',
    'code:lib/editor/table_layout.dart',
    'code:lib/build/artifact.dart',
    'code:lib/team/summary.dart',
  ];
  final Map<String, List<String>> moduleObjectRefs = <String, List<String>>{
    '应用编排与舰队': <String>['code:lib/orchestration/scheduler.dart'],
    '应用编排与舰队/应用服务编排': <String>['code:lib/orchestration/service_router.dart'],
    '记忆与知识图谱': <String>['code:lib/graph/mindmap.dart'],
    '编辑器与排版': <String>['code:lib/editor/grid.dart'],
    '交付与构建': <String>['code:lib/build/sign.dart'],
    '协作与团队': <String>['db:team_members'],
  };
  final List<AssistantMemoryModule> moduleRows = <AssistantMemoryModule>[
    for (int index = 0; index < modules.length; index++)
      AssistantMemoryModule(
        id: 'module-$index',
        name: modules[index].$1,
        updatedMs: index,
        projectId: projectId,
        objectRefs: moduleObjectRefs[modules[index].$1] ?? const <String>[],
      ),
  ];
  final List<AssistantMemoryRecord> records = <AssistantMemoryRecord>[
    for (int index = 0; index < memories.length; index++)
      AssistantMemoryRecord(
        id: 'm$index',
        conversationId: 'c$index',
        kind: AssistantMemoryKind.fromWire(memories[index].$1),
        module: memories[index].$2,
        text: memories[index].$3,
        createdMs: index,
        entities: <String>[entities[index]],
        projectId: projectId,
      ),
  ];
  return AssistantMemoryGraphSnapshot.fromRecords(
    modules: moduleRows,
    records: records,
    projectNames: const <String, String>{projectId: 'Notemark 桌面应用'},
  );
}

Widget _host(Widget child, {ThemeData? theme}) => MaterialApp(
  theme: theme ?? NotemarkTheme.light(),
  home: Scaffold(body: child),
);

/// 在固定画布尺寸里挂载思维导图。
Future<void> _pumpMindMap(
  WidgetTester tester, {
  AssistantMemoryGraphSnapshot? graph,
  String? selectedId,
  ValueChanged<AssistantMemoryGraphNode>? onSelect,
  VoidCallback? onRefresh,
  bool showRelations = true,
  ThemeData? theme,
}) async {
  tester.view.physicalSize = const ui.Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    _host(
      SizedBox(
        width: 1200,
        height: 800,
        child: AssistantMemoryGraphMindMap(
          graph: graph ?? _sample(),
          selectedId: selectedId,
          onSelect: onSelect,
          onRefresh: onRefresh,
          showRelations: showRelations,
        ),
      ),
      theme: theme,
    ),
  );
  await tester.pumpAndSettle();
}

/// 缩放控件当前显示的百分比数字。
int _zoomPercent(WidgetTester tester) {
  final Text label = tester.widget<Text>(find.byKey(_zoomLabelKey));
  final String text = label.data ?? '';
  return int.parse(text.replaceAll('%', ''));
}

/// 树线之外再带一条「对象引用」的图谱：对象的第一条对象关系边决定树结构。
AssistantMemoryGraphSnapshot _withExtraRelation() {
  final AssistantMemoryGraphSnapshot base = _sample();
  return AssistantMemoryGraphSnapshot(
    nodes: base.nodes,
    edges: <AssistantMemoryGraphEdge>[
      ...base.edges,
      const AssistantMemoryGraphEdge(
        'memory:one',
        'object:code:lib/b.dart',
        '对象引用',
      ),
    ],
    projects: base.projects,
    projectNames: base.projectNames,
  );
}

/// 工作目录派生项目的标识：`ws-` 前缀加目录哈希，本身不是给人读的名字。
const String _workspaceProjectId = 'ws-5ced6b1054c65fch';

/// 聚焦后的画布快照：项目根被一跳裁剪掉，只剩记忆与它所属的模块。
///
/// 与真实页面的取数路径一致：先给快照登记项目显示名，再按项目取作用域，
/// 交给投影重建，最后从投影取聚焦画布。
AssistantMemoryGraphSnapshot _focusedWorkspaceCanvas() {
  final AssistantMemoryGraphSnapshot memory =
      AssistantMemoryGraphSnapshot.fromRecords(
        modules: const <AssistantMemoryModule>[
          AssistantMemoryModule(
            id: 'module-1',
            name: '会话恢复',
            updatedMs: 1,
            projectId: _workspaceProjectId,
          ),
        ],
        records: <AssistantMemoryRecord>[
          AssistantMemoryRecord(
            id: 'one',
            conversationId: 'conversation-a',
            kind: AssistantMemoryKind.decision,
            module: '会话恢复',
            text: '提交后再刷新标签页',
            createdMs: 1,
            projectId: _workspaceProjectId,
          ),
        ],
      ).withProjectNames(const <String, String>{_workspaceProjectId: '工作台'});
  final AssistantMemoryGraphProjection projection =
      AssistantMemoryGraphProjection(
        memory: memory.scope(projectId: _workspaceProjectId),
      );
  return projection.canvas(
    candidates: projection.browse(lens: AssistantGraphLens.memory),
    focusId: 'memory:one',
  );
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

  test('项目根在最左列，模块在右一列，记忆与实体继续向右', () {
    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    final MemoryGraphMindMapNode root = layout.nodeOf('project:project')!;
    final MemoryGraphMindMapNode unclassified = layout.nodeOf(
      'module:project/未分类',
    )!;
    final MemoryGraphMindMapNode subModule = layout.nodeOf(
      'module:project/会话恢复/提交',
    )!;
    final MemoryGraphMindMapNode memory = layout.nodeOf('memory:one')!;
    final MemoryGraphMindMapNode entity = layout.nodeOf(
      'entity:code:lib/a.dart',
    )!;
    final MemoryGraphMindMapNode object = layout.nodeOf(
      'object:code:lib/b.dart',
    )!;

    expect(root.depth, 0);
    expect(root.parentId, isNull);
    expect(root.colorIndex, -1, reason: '项目根没有分支颜色');
    expect(root.rect.left, lessThan(unclassified.rect.left));
    expect(unclassified.depth, 1);
    expect(unclassified.parentId, 'project:project', reason: '未分类是一级分支');
    expect(unclassified.colorIndex, inInclusiveRange(0, 7));
    expect(subModule.depth, 2);
    expect(subModule.parentId, 'module:project/会话恢复');
    expect(
      subModule.colorIndex,
      layout.nodeOf('module:project/会话恢复')!.colorIndex,
      reason: '二级模块沿用所属一级分支的颜色',
    );
    expect(memory.depth, 3);
    expect(memory.rect.left, greaterThan(subModule.rect.left));
    expect(entity.depth, 4);
    expect(entity.rect.left, greaterThan(memory.rect.left));
    expect(object.depth, 2, reason: '模块挂的认知对象与二级模块同列');
    expect(object.parentId, 'module:project/会话恢复', reason: '模块归类的对象挂在模块下');
  });

  test('没有父边的记忆挂到本簇项目根', () {
    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    final MemoryGraphMindMapNode orphan = layout.nodeOf('memory:orphan')!;
    expect(orphan.parentId, 'project:project');
    expect(orphan.depth, 1);
  });

  test('折叠后子孙不在布局里，展开后恢复', () {
    const String parent = 'module:project/会话恢复';
    final MemoryGraphMindMapLayout folded = layoutMemoryGraphMindMap(
      graph: _sample(),
      collapsed: <String>{parent},
    );
    final MemoryGraphMindMapNode node = folded.nodeOf(parent)!;
    expect(node.collapsed, isTrue);
    expect(node.hasChildren, isTrue, reason: '折叠后仍标记有子节点');
    expect(folded.nodeOf('module:project/会话恢复/提交'), isNull);
    expect(folded.nodeOf('memory:one'), isNull);
    expect(folded.nodeOf('entity:code:lib/a.dart'), isNull);
    expect(folded.nodeOf('object:code:lib/b.dart'), isNull);
    expect(
      folded.edges
          .where(
            (MemoryGraphMindMapEdge edge) =>
                edge.fromId == parent || edge.toId == parent,
          )
          .length,
      1,
      reason: '折叠后只保留到项目根的树线',
    );

    final MemoryGraphMindMapLayout expanded = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    expect(expanded.nodeOf('memory:one'), isNotNull);
    expect(expanded.nodeOf('entity:code:lib/a.dart'), isNotNull);
    expect(expanded.nodeOf(parent)!.collapsed, isFalse);
    expect(expanded.nodes.length, greaterThan(folded.nodes.length));

    // 折叠项目根时整棵树只剩根节点。
    final MemoryGraphMindMapLayout rootFolded = layoutMemoryGraphMindMap(
      graph: _sample(),
      collapsed: <String>{'project:project'},
    );
    expect(rootFolded.nodes.single.id, 'project:project');
    expect(rootFolded.nodes.single.hasChildren, isTrue);
    expect(rootFolded.edges, isEmpty);
  });

  test('同一列兄弟矩形不重叠，父节点纵向居中于子节点', () {
    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    final Map<int, List<MemoryGraphMindMapNode>> columns =
        <int, List<MemoryGraphMindMapNode>>{};
    for (final MemoryGraphMindMapNode node in layout.nodes) {
      (columns[node.depth] ??= <MemoryGraphMindMapNode>[]).add(node);
    }
    for (final MapEntry<int, List<MemoryGraphMindMapNode>> column
        in columns.entries) {
      final List<MemoryGraphMindMapNode> siblings = column.value
        ..sort(
          (MemoryGraphMindMapNode left, MemoryGraphMindMapNode right) =>
              left.rect.top.compareTo(right.rect.top),
        );
      for (int index = 1; index < siblings.length; index++) {
        expect(
          siblings[index - 1].rect.bottom,
          lessThanOrEqualTo(siblings[index].rect.top),
          reason: '第 ${column.key} 列的兄弟节点不重叠',
        );
        expect(
          siblings[index - 1].rect.left,
          siblings[index].rect.left,
          reason: '同一列左缘对齐',
        );
      }
    }
    final MemoryGraphMindMapNode root = layout.nodeOf('project:project')!;
    expect(
      root.rect.center.dy,
      closeTo(
        (columns[1]!.first.rect.center.dy + columns[1]!.last.rect.center.dy) /
            2,
        0.01,
      ),
      reason: '父节点纵向居中于子节点',
    );
  });

  test('同一份输入得到同一份布局', () {
    expect(
      layoutMemoryGraphMindMap(graph: _sample()),
      layoutMemoryGraphMindMap(graph: _sample()),
    );
    expect(
      layoutMemoryGraphMindMap(
        graph: _sample(),
        collapsed: const <String>{'module:project/会话恢复'},
      ),
      layoutMemoryGraphMindMap(
        graph: _sample(),
        collapsed: const <String>{'module:project/会话恢复'},
      ),
    );
  });

  test('拖动中生效的选中为空，松手后原样返回', () {
    expect(
      memoryGraphMindMapEffectiveSelectedId(
        selectedId: 'memory:one',
        dragging: false,
      ),
      'memory:one',
    );
    expect(
      memoryGraphMindMapEffectiveSelectedId(
        selectedId: 'memory:one',
        dragging: true,
      ),
      isNull,
      reason: '拖动中 pill 与根节点大字都按未选中绘制',
    );
    expect(
      memoryGraphMindMapEffectiveSelectedId(selectedId: null, dragging: false),
      isNull,
    );
  });

  test('项目根标题取可读名，不把 ws- 哈希标识当标题', () {
    const String workspaceId = 'ws-5ced6b1054c65fch';
    expect(
      memoryGraphMindMapProjectTitle(
        projectId: workspaceId,
        projectNames: const <String, String>{workspaceId: '工作台'},
      ),
      '工作台',
      reason: '登记的项目显示名优先',
    );
    expect(
      memoryGraphMindMapProjectTitle(projectId: workspaceId),
      '项目 5fch',
      reason: '没有显示名时只留可读的末尾 4 位，不展示完整哈希',
    );
    expect(
      memoryGraphMindMapProjectTitle(
        projectId: workspaceId,
        projectNames: const <String, String>{workspaceId: workspaceId},
      ),
      '项目 5fch',
      reason: '登记名就是裸标识时同样换成可读短名',
    );
    expect(memoryGraphMindMapProjectTitle(projectId: 'default'), '未关联项目');
    expect(memoryGraphMindMapProjectTitle(projectId: ''), '未关联项目');
    expect(
      memoryGraphMindMapProjectTitle(projectId: 'senbonix'),
      'senbonix',
      reason: '本身就是可读标识的项目原样显示',
    );
    expect(
      memoryGraphMindMapProjectTitle(projectId: 'project', currentTitle: '工作台'),
      '工作台',
      reason: '没有登记名时用节点现用标题',
    );
    expect(
      memoryGraphMindMapProjectTitle(
        projectId: 'project',
        currentTitle: 'project',
      ),
      'project',
      reason: '可读标识即使等于项目 id 也照常显示',
    );
  });

  test('项目根不在画布内时按项目显示名合成根，标题里没有裸标识', () {
    final AssistantMemoryGraphSnapshot canvas = _focusedWorkspaceCanvas();
    expect(
      canvas.nodes.any(
        (AssistantMemoryGraphNode node) => node.kind == 'project',
      ),
      isFalse,
      reason: '聚焦画布确实不带项目根',
    );
    expect(
      canvas.projectNames[_workspaceProjectId],
      '工作台',
      reason: '聚焦画布保留项目显示名，思维导图据此合成项目根',
    );

    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: canvas,
    );
    final MemoryGraphMindMapNode root = layout.nodeOf(
      'project:$_workspaceProjectId',
    )!;
    expect(root.depth, 0);
    expect(root.title, '工作台', reason: '合成根部显示项目名而不是项目 id');
    expect(
      layout.nodes
          .map((MemoryGraphMindMapNode node) => node.title)
          .where((String title) => title.contains('ws-')),
      isEmpty,
      reason: '画布里任何节点都不出现 ws- 裸标识',
    );
  });

  testWidgets('拖动中选中 pill 回到未选中配色，松手后恢复', (WidgetTester tester) async {
    final ThemeData theme = NotemarkTheme.light();
    final ColorScheme colors = theme.colorScheme;
    final List<String> selected = <String>[];
    await _pumpMindMap(
      tester,
      selectedId: 'memory:one',
      onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
      theme: theme,
    );

    final Finder pill = find.byKey(
      const ValueKey<String>('mindmap-title-memory:one'),
    );
    Color? pillColor() => tester.widget<Text>(pill).style?.color;
    expect(pillColor(), colors.onPrimaryContainer, reason: '选中的 pill 用主容器前景色');

    final TestGesture drag = await tester.startGesture(
      tester.getCenter(pill),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await tester.pump();
    expect(pillColor(), colors.onSurface, reason: '从卡片上起拖时也释放选中配色');
    expect(selected, isEmpty, reason: '拖动不回调 onSelect');

    await drag.up();
    await tester.pumpAndSettle();
    expect(pillColor(), colors.onPrimaryContainer, reason: '松手后恢复选中配色');
    expect(selected, isEmpty, reason: '拖动结束也不把拖动当点选');
    expect(tester.takeException(), isNull);
  });

  testWidgets('触摸拖动选中 pill 时释放选中配色，松手恢复', (WidgetTester tester) async {
    final ThemeData theme = NotemarkTheme.light();
    final ColorScheme colors = theme.colorScheme;
    await _pumpMindMap(tester, selectedId: 'memory:one', theme: theme);

    final Finder pill = find.byKey(
      const ValueKey<String>('mindmap-title-memory:one'),
    );
    Color? pillColor() => tester.widget<Text>(pill).style?.color;
    expect(pillColor(), colors.onPrimaryContainer, reason: '选中的 pill 用主容器前景色');

    final TestGesture drag = await tester.startGesture(
      tester.getCenter(pill),
      kind: PointerDeviceKind.touch,
    );
    await drag.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(pillColor(), colors.onSurface, reason: '触摸从卡片上起拖同样释放选中配色');

    await drag.up();
    await tester.pumpAndSettle();
    expect(pillColor(), colors.onPrimaryContainer, reason: '松手后恢复选中配色');
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控板双指拖动选中 pill 时释放选中配色，松手恢复', (WidgetTester tester) async {
    final ThemeData theme = NotemarkTheme.light();
    final ColorScheme colors = theme.colorScheme;
    await _pumpMindMap(tester, selectedId: 'memory:one', theme: theme);

    final Finder pill = find.byKey(
      const ValueKey<String>('mindmap-title-memory:one'),
    );
    Color? pillColor() => tester.widget<Text>(pill).style?.color;
    expect(pillColor(), colors.onPrimaryContainer, reason: '选中的 pill 用主容器前景色');

    final Offset center = tester.getCenter(pill);
    final TestPointer trackpad = TestPointer(1, ui.PointerDeviceKind.trackpad);
    await tester.sendEventToBinding(trackpad.panZoomStart(center));
    await tester.sendEventToBinding(
      trackpad.panZoomUpdate(center, pan: const Offset(24, 12), scale: 1),
    );
    await tester.pumpAndSettle();
    expect(pillColor(), colors.onSurface, reason: '触控板拖动中同样释放选中配色');

    await tester.sendEventToBinding(trackpad.panZoomEnd());
    await tester.pumpAndSettle();
    expect(pillColor(), colors.onPrimaryContainer, reason: '松手后恢复选中配色');
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖动选中的项目根大字时同样释放选中配色，松手恢复', (WidgetTester tester) async {
    final ThemeData theme = NotemarkTheme.light();
    final ColorScheme colors = theme.colorScheme;
    await _pumpMindMap(tester, selectedId: 'project:project', theme: theme);

    final Finder root = find.byKey(
      const ValueKey<String>('mindmap-title-project:project'),
    );
    Color? rootColor() => tester.widget<Text>(root).style?.color;
    expect(rootColor(), colors.primary, reason: '选中的项目根用主色');

    final TestGesture drag = await tester.startGesture(
      tester.getCenter(root),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(6, 0));
    await tester.pump();
    expect(rootColor(), colors.onSurface, reason: '拖动项目根时不再画选中配色');

    await drag.up();
    await tester.pumpAndSettle();
    expect(rootColor(), colors.primary, reason: '松手后恢复选中配色');
    expect(tester.takeException(), isNull);
  });

  testWidgets('项目根不在画布内时根节点显示项目显示名，不出现 ws- 裸标识', (WidgetTester tester) async {
    await _pumpMindMap(tester, graph: _focusedWorkspaceCanvas());
    expect(find.text('工作台'), findsOneWidget, reason: '项目根被裁剪掉时用项目显示名合成根');
    expect(
      find.textContaining('ws-'),
      findsNothing,
      reason: '画布与根标题都不出现 ws- 裸标识',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('根节点是最大字号的纯文本，实体会渲染成文本', (WidgetTester tester) async {
    await _pumpMindMap(tester);
    final Text rootTitle = tester.widget<Text>(
      find.byKey(const ValueKey<String>('mindmap-title-project:project')),
    );
    final Text memoryTitle = tester.widget<Text>(
      find.byKey(const ValueKey<String>('mindmap-title-memory:one')),
    );
    expect(rootTitle.style?.fontSize, AppTextSize.pageTitle);
    expect(memoryTitle.style?.fontSize, AppTextSize.footnote);
    expect(
      rootTitle.style!.fontSize!,
      greaterThan(memoryTitle.style!.fontSize!),
      reason: '项目根字号大于 pill',
    );
    expect(find.text('未分类'), findsOneWidget);
    expect(find.text('没有归属的记忆'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点选节点回调选中 id，选中项高亮 pill', (WidgetTester tester) async {
    final List<String> selected = <String>[];
    await _pumpMindMap(
      tester,
      onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('mindmap-node-memory:one')),
    );
    await tester.pumpAndSettle();
    expect(selected, <String>['memory:one']);

    await _pumpMindMap(tester, selectedId: 'memory:one');
    final AssistantMemoryGraphMindMap view = tester.widget(
      find.byType(AssistantMemoryGraphMindMap),
    );
    expect(view.selectedId, 'memory:one');
    expect(tester.takeException(), isNull);
  });

  testWidgets('折叠按钮收起子分支，展开按钮恢复', (WidgetTester tester) async {
    await _pumpMindMap(tester);
    final Finder memory = _nodeFinder('memory:one');
    expect(memory, findsOneWidget);

    await tester.tap(
      find.byKey(
        const ValueKey<String>('mindmap-collapse-module:project/会话恢复'),
      ),
    );
    await tester.pumpAndSettle();
    expect(memory, findsNothing, reason: '折叠后子孙整体隐藏');
    expect(find.byTooltip('展开分支'), findsWidgets);

    await tester.tap(find.byTooltip('展开分支').first);
    await tester.pumpAndSettle();
    expect(memory, findsOneWidget, reason: '展开后子分支恢复');
    expect(tester.takeException(), isNull);
  });

  testWidgets('缩放百分比与适应窗口按钮存在，放大后百分比变大', (WidgetTester tester) async {
    await _pumpMindMap(tester);
    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    final double fit = math
        .min(math.min(1200 / layout.size.width, 800 / layout.size.height), 1.6)
        .clamp(memoryGraphMindMapMinScale, memoryGraphMindMapMaxScale);
    expect(_zoomPercent(tester), (fit * 100).round(), reason: '首次出现时适应窗口');
    expect(find.byTooltip('适合窗口'), findsNothing);
    expect(find.byTooltip('适应窗口'), findsOneWidget);
    expect(find.byTooltip('缩小'), findsOneWidget);
    expect(find.byTooltip('放大'), findsOneWidget);
    expect(find.byTooltip('刷新图谱'), findsNothing);

    final int before = _zoomPercent(tester);
    await tester.tap(find.byTooltip('放大'));
    await tester.pumpAndSettle();
    expect(_zoomPercent(tester), greaterThan(before));
    await tester.tap(find.byTooltip('缩小'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('适应窗口'));
    await tester.pumpAndSettle();
    expect(_zoomPercent(tester), before);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚轮缩放与拖拽平移改变视图，双击空白回到适应窗口', (WidgetTester tester) async {
    await _pumpMindMap(tester);
    final int fit = _zoomPercent(tester);
    final Finder graph = find.byType(AssistantMemoryGraphMindMap);
    final Offset center = tester.getCenter(graph);
    final TestPointer wheel = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(wheel.hover(center));
    await tester.sendEventToBinding(wheel.scroll(const Offset(0, -120)));
    await tester.pumpAndSettle();
    expect(_zoomPercent(tester), greaterThan(fit));

    final Finder pill = _nodeFinder('memory:one');
    final Offset start = tester.getCenter(pill);
    const Offset delta = Offset(60, 40);
    final TestGesture drag = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await drag.moveBy(delta);
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      (tester.getCenter(pill) - start - delta).distance,
      lessThan(1),
      reason: '拖拽只搬动画布，节点跟着一起移动',
    );

    await tester.tapAt(const Offset(6, 6));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(const Offset(6, 6));
    await tester.pumpAndSettle();
    expect(_zoomPercent(tester), fit, reason: '双击空白回到适应窗口');
    expect(tester.takeException(), isNull);
  });

  testWidgets('在画布内空白处按住拖动可以平移画布', (WidgetTester tester) async {
    final List<String> selected = <String>[];
    await _pumpMindMap(
      tester,
      onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
    );
    final MemoryGraphMindMapLayout layout = layoutMemoryGraphMindMap(
      graph: _sample(),
    );
    final Finder map = find.byType(AssistantMemoryGraphMindMap);
    final Finder root = _nodeFinder('project:project');
    final MemoryGraphMindMapNode rootNode = layout.nodeOf('project:project')!;
    // 由项目根卡片反推布局坐标到屏幕坐标的比例与原点。
    final Rect rootScreen = tester.getRect(root);
    final double scale = rootScreen.height / rootNode.rect.height;
    final Offset origin = rootScreen.topLeft - rootNode.rect.topLeft * scale;
    // 节点卡片（含折叠按钮区）在布局坐标里的占用范围：按实际渲染矩形反推。
    final List<Rect> occupied = <Rect>[
      for (final MemoryGraphMindMapNode node in layout.nodes)
        Rect.fromPoints(
          (tester.getRect(_nodeFinder(node.id)).topLeft - origin) / scale,
          (tester.getRect(_nodeFinder(node.id)).bottomRight - origin) / scale,
        ).inflate(2),
    ];
    final Rect mapScreen = tester.getRect(map);
    final Rect zoomBar = Rect.fromLTWH(
      mapScreen.right - 220,
      mapScreen.bottom - 60,
      220,
      60,
    );
    Offset? blank;
    for (
      double top = 6;
      top < layout.size.height - 6 && blank == null;
      top += 10
    ) {
      for (double left = 6; left < layout.size.width - 6; left += 10) {
        final Offset point = Offset(left, top);
        if (occupied.any((Rect rect) => rect.contains(point))) {
          continue;
        }
        final Offset screen = origin + point * scale;
        if (!mapScreen.contains(screen) || zoomBar.contains(screen)) {
          continue;
        }
        blank = point;
        break;
      }
    }
    expect(blank, isNotNull, reason: '画布内应有一块可拖动的空白区域');

    // 空白处按住拖动：整张画布（节点跟着）平移，且不触发点选。
    const Offset delta = Offset(48, 36);
    final Rect before = tester.getRect(root);
    final TestGesture drag = await tester.startGesture(
      origin + blank! * scale,
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(4, 0));
    await drag.moveBy(delta);
    await drag.up();
    await tester.pumpAndSettle();
    expect(
      (tester.getRect(root).topLeft - before.topLeft - delta).distance,
      lessThan(1),
      reason: '画布内空白处拖动同样平移画布',
    );
    expect(selected, isEmpty, reason: '空白拖动手势不触发点选');
    expect(tester.takeException(), isNull);
  });

  testWidgets('关系连线开关只影响非树边，树结构不变', (WidgetTester tester) async {
    for (final bool showRelations in <bool>[true, false]) {
      await _pumpMindMap(
        tester,
        graph: _withExtraRelation(),
        showRelations: showRelations,
      );
      expect(
        tester
            .widget<AssistantMemoryGraphMindMap>(
              find.byType(AssistantMemoryGraphMindMap),
            )
            .showRelations,
        showRelations,
      );
      // 树线不随开关变化：记忆与认知对象始终挂在原来的父节点下。
      expect(_nodeFinder('memory:one'), findsOneWidget);
      expect(_nodeFinder('object:code:lib/b.dart'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('没有对象时给出空状态', (WidgetTester tester) async {
    await _pumpMindMap(tester, graph: const AssistantMemoryGraphSnapshot());
    expect(find.text('当前范围没有对象。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色主题下渲染思维导图并输出预览', (WidgetTester tester) async {
    tester.view.physicalSize = const ui.Size(1220, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: RepaintBoundary(
            key: _previewKey,
            child: AssistantMemoryGraphMindMap(
              graph: _previewGraph(),
              selectedId: 'memory:0',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('%'), findsOneWidget);
    if (!_capturePreview) return;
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
        await File(
          p.join(output.path, 'memory-graph-mindmap-preview.png'),
        ).writeAsBytes(
          data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
      } finally {
        image.dispose();
      }
    });
  });
  testWidgets('触控板双指捏合缩放、双指平移与滚轮一致', (WidgetTester tester) async {
    await _pumpMindMap(tester);
    final int fit = _zoomPercent(tester);
    final Finder graph = find.byType(AssistantMemoryGraphMindMap);
    final Offset center = tester.getCenter(graph);
    final TestPointer trackpad = TestPointer(1, ui.PointerDeviceKind.trackpad);

    await tester.sendEventToBinding(trackpad.panZoomStart(center));
    await tester.sendEventToBinding(
      trackpad.panZoomUpdate(center, pan: Offset.zero, scale: 1.5),
    );
    await tester.pumpAndSettle();
    expect(_zoomPercent(tester), greaterThan(fit), reason: '双指捏合应放大');

    final Finder pill = _nodeFinder('memory:one');
    final Rect before = tester.getRect(pill);
    await tester.sendEventToBinding(
      trackpad.panZoomUpdate(center, pan: const Offset(40, 30), scale: 1.5),
    );
    await tester.pumpAndSettle();
    final Rect after = tester.getRect(pill);
    expect(
      (after.topLeft - before.topLeft - const Offset(40, 30)).distance,
      lessThan(1),
      reason: '双指平移只搬动画布，卡片跟着一起移动',
    );
    await tester.sendEventToBinding(trackpad.panZoomEnd());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('触控板双指在节点卡片上拖动只平移一次', (WidgetTester tester) async {
    final List<String> selected = <String>[];
    await _pumpMindMap(
      tester,
      onSelect: (AssistantMemoryGraphNode node) => selected.add(node.id),
    );
    final Finder pill = _nodeFinder('memory:one');
    final Offset start = tester.getCenter(pill);
    final Rect before = tester.getRect(pill);
    final TestPointer trackpad = TestPointer(1, ui.PointerDeviceKind.trackpad);
    const Offset delta = Offset(40, 30);

    await tester.sendEventToBinding(trackpad.panZoomStart(start));
    await tester.sendEventToBinding(
      trackpad.panZoomUpdate(start, pan: delta, scale: 1),
    );
    await tester.pumpAndSettle();
    expect(
      (tester.getRect(pill).topLeft - before.topLeft - delta).distance,
      lessThan(1),
      reason: '卡片上的触控板拖动只由画布平移一次，不是两倍',
    );
    expect(selected, isEmpty, reason: '触控板拖动手势不触发点选');

    await tester.sendEventToBinding(trackpad.panZoomEnd());
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(tester.takeException(), isNull);
  });
}

/// 节点外层 Stack 的定位键。
Finder _nodeFinder(String id) =>
    find.byKey(ValueKey<String>('mindmap-node-$id'));
