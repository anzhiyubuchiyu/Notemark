import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:path/path.dart' as p;

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late AssistantService service;

  setUp(() {
    final scratch = Directory(p.absolute('../../dshtmp'))
      ..createSync(recursive: true);
    root = scratch.createTempSync('notemark_project_modules_');
    paths = NotemarkV2PathsImpl(root.path);
    service = AssistantService(paths: paths, secureStorage: _Storage());
  });

  tearDown(() {
    service.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<void> bindProject({
    String spaceId = 's1',
    String projectId = 'p1',
  }) async {
    final Directory repo = Directory(p.join(root.path, 'repo'))
      ..createSync(recursive: true);
    File(p.join(repo.path, 'lib', 'a.go'))
      ..createSync(recursive: true)
      ..writeAsStringSync('package editor');
    await service.saveProject(
      spaceId,
      ProjectDescriptor(id: projectId, name: '编辑器', rootPath: repo.path),
    );
  }

  Future<void> seedMemory({
    required String id,
    required String text,
    String module = '',
    String projectId = 'p1',
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      await SqliteAssistantMemoryStore(database).write(
        AssistantMemoryRecord(
          id: id,
          conversationId: 'c1',
          kind: AssistantMemoryKind.fact,
          module: module,
          text: text,
          createdMs: 1,
          projectId: projectId,
        ),
      );
    } finally {
      database.close();
    }
  }

  Future<List<String>> projectModuleNames(String projectId) async => <String>[
    for (final AssistantMemoryModule module in await service.loadProjectModules(
      's1',
      projectId,
    ))
      module.name,
  ];

  /// 会话继承项目归属的工具执行器：模块节点写入走真实分发链路。
  DesktopToolExecutor executorFor(
    String? projectId, {
    String workspaceDirectory = '',
    bool allowRuntimeMemory = false,
    String conversationId = 'c1',
    String turnId = 't1',
  }) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    conversationId: conversationId,
    turnId: turnId,
    projectId: projectId,
    workspaceDirectory: workspaceDirectory.isEmpty ? null : workspaceDirectory,
    allowWrites: true,
    allowRuntimeMemory: allowRuntimeMemory,
  );

  Future<Map<String, dynamic>> callInitialize(
    DesktopToolExecutor executor,
    Object? modules,
  ) async => jsonDecode(
    await executor.execute(
      AssistantToolCall(
        id: 'call-modules',
        name: 'initialize_memory_modules',
        argumentsJson: jsonEncode(<String, dynamic>{'modules': modules}),
      ),
    ),
  ) as Map<String, dynamic>;

  /// 调用任意工具并解析成 JSON 对象或数组。
  Future<Object?> callTool(
    DesktopToolExecutor executor,
    String name,
    Map<String, dynamic> arguments, [
    String callId = '',
  ]) async => jsonDecode(
    await executor.execute(
      AssistantToolCall(
        id: callId.isEmpty ? 'call-$name' : callId,
        name: name,
        argumentsJson: jsonEncode(arguments),
      ),
    ),
  );

  test('自由实体按文本保存，同名文件标识不自动建立引用', () async {
    await bindProject();
    const entities = ['session', 'code:lib/a.go'];
    final result = await callTool(
      executorFor('p1', allowRuntimeMemory: true),
      'remember_memory',
      {'kind': 'decision', 'text': '保留名为 session 的表', 'entities': entities},
    ) as Map;
    expect(result['entities'], entities);
    expect(result['objectRefs'] ?? [], isEmpty);
  });

  test('模块引用先验证项目文件，再保留最多 40 个不同引用', () async {
    await bindProject();
    final files = [for (var i = 0; i < 41; i++) 'lib/file$i.go'];
    for (final path in files) {
      File(p.join(root.path, 'repo', path)).writeAsStringSync('package lib');
    }
    await callInitialize(executorFor('p1', allowRuntimeMemory: true), [
      {
        'path': '模块',
        'objectRefs': [
          for (var i = 0; i < 40; i++) 'code:missing$i.go',
          for (final path in files) 'code:$path',
        ],
      },
    ]);
    final modules = await service.loadProjectModules('s1', 'p1');
    expect(modules.single.objectRefs, [
      for (final path in files.take(40)) 'code:$path',
    ]);
  });

  test('remember_memory 校验项目文件引用，普通事实无需等待索引', () async {
    await bindProject();
    final String workspace = p.join(root.path, 'repo');
    final DesktopToolExecutor tools = executorFor(
      'p1',
      workspaceDirectory: workspace,
      allowRuntimeMemory: true,
    );

    final Object? accepted = await callTool(
      tools,
      'remember_memory',
      <String, dynamic>{
        'kind': 'decision',
        'text': '用户决定保留本地编辑器缓存',
        'objectRefs': <String>['code:lib/a.go'],
      },
      'call-accepted',
    );
    expect(accepted, isA<Map<String, dynamic>>());
    expect((accepted! as Map<String, dynamic>)['objectRefs'], <String>[
      'code:lib/a.go',
    ]);
    final Object? retry = await callTool(
      tools,
      'remember_memory',
      <String, dynamic>{
        'kind': 'decision',
        'text': '重试不应覆盖首次内容',
        'objectRefs': <String>['code:lib/missing.go'],
      },
      'call-accepted',
    );
    expect((retry! as Map<String, dynamic>)['text'], '用户决定保留本地编辑器缓存');
    expect((retry as Map<String, dynamic>)['objectRefs'], <String>[
      'code:lib/a.go',
    ]);
    final NotemarkDatabase searchDatabase = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final List<AssistantMemorySearchMatch> objectMatches =
        await SqliteAssistantMemoryStore(searchDatabase)
            .searchMatches(query: 'code:lib/a.go', projectId: 'p1');
    searchDatabase.close();
    expect(
      objectMatches.map((AssistantMemorySearchMatch match) => match.record.id),
      contains((accepted as Map<String, dynamic>)['id']),
    );

    final Object? missing = await callTool(
      tools,
      'remember_memory',
      <String, dynamic>{
        'kind': 'decision',
        'text': '引用不存在的对象',
        'objectRefs': <String>['code:lib/missing.go'],
      },
      'call-missing',
    );
    expect((missing! as Map<String, dynamic>)['ok'], isFalse);
    for (final ref in [
      'code:../repo/lib/a.go',
      'code:/lib/a.go',
      'symbol:repo.Store',
    ]) {
      final invalid = await callTool(
        tools,
        'remember_memory',
        <String, dynamic>{
          'kind': 'decision',
          'text': ref,
          'objectRefs': [ref],
        },
        'invalid-$ref',
      );
      expect((invalid as Map)['ok'], isFalse);
    }

    final Object? plainFact = await callTool(
      tools,
      'remember_memory',
      <String, dynamic>{'kind': 'fact', 'text': '编辑器入口'},
      'call-fact',
    );
    expect((plainFact! as Map<String, dynamic>)['text'], '编辑器入口');
  });

  test('记忆和模块文件引用都拒绝通过目录链接越出项目', () async {
    await bindProject();
    final outside = Directory(p.join(root.path, 'outside'))..createSync();
    File(p.join(outside.path, 'other.go')).writeAsStringSync('package other');
    final link = Link(p.join(root.path, 'repo', 'linked'))
      ..createSync(outside.path);
    addTearDown(() => link.deleteSync());
    final tools = executorFor('p1', allowRuntimeMemory: true);
    const ref = 'code:linked/other.go';
    final result = await callTool(tools, 'remember_memory', {
      'kind': 'decision',
      'text': '目录链接测试',
      'objectRefs': [ref],
    });
    expect((result as Map)['ok'], isFalse);
    await callInitialize(tools, [
      {
        'path': '模块',
        'summary': '本地代码',
        'objectRefs': [ref, 'code:lib/a.go'],
      },
    ]);
    final modules = await service.loadProjectModules('s1', 'p1');
    expect(modules.single.objectRefs, ['code:lib/a.go']);
  });

  test('重新归类时保留项目文件引用', () async {
    await bindProject();
    const refs = ['code:lib/a.go'];
    final db = NotemarkDatabase.openSpace(paths.databaseFile('s1'));
    try {
      final store = SqliteAssistantMemoryStore(db);
      await store.write(
        const AssistantMemoryRecord(
          id: 'history',
          conversationId: 'c1',
          kind: AssistantMemoryKind.decision,
          text: '保留原有约定',
          module: '',
          createdMs: 1,
          projectId: 'p1',
          objectRefs: refs,
        ),
      );
      final previouslySaved = (await store.searchMatches(
        query: '保留原有约定',
        projectId: 'p1',
      )).single.record;
      await store.write(previouslySaved.copyWith(module: '研发'));
      final updated = (await store.searchMatches(
        query: 'lib/a.go',
        projectId: 'p1',
      )).single.record;
      expect(updated.module, '研发');
      expect(updated.objectRefs, refs);
    } finally {
      db.close();
    }
  });

  test('loadProjectModules 只读取该项目模块并按完整路径排序', () async {
    await service.createMemoryModule(
      's1',
      '研发/编辑器',
      projectId: 'p1',
      summary: '编辑器与文档渲染',
    );
    await service.createMemoryModule('s1', '研发/索引', projectId: 'p1');
    await service.createMemoryModule('s1', '运营', projectId: 'p2');
    await service.createMemoryModule('s1', '旧模块');

    final List<AssistantMemoryModule> modules = await service
        .loadProjectModules('s1', 'p1');
    expect(
      modules.map((AssistantMemoryModule module) => module.name).toList(),
      <String>['研发/索引', '研发/编辑器'],
    );
    expect(
      modules
          .firstWhere((AssistantMemoryModule module) => module.name == '研发/编辑器')
          .summary,
      '编辑器与文档渲染',
    );
    expect(await projectModuleNames('p2'), <String>['运营']);
    expect(
      await service.loadProjectModules('s1', ''),
      isEmpty,
      reason: '没有项目就没有项目内模块',
    );
  });

  test('initialize_memory_modules 登记为变更工具，只读模式不可用', () {
    final AssistantToolSpec? spec =
        desktopToolSpecsByName['initialize_memory_modules'];
    expect(spec, isNotNull);
    expect(spec!.mutating, isTrue, reason: '只读子代理不应拿到写模块的工具');
  });

  test('list_memory_modules 只列出本项目模块，未归属项目时报错', () async {
    await service.createMemoryModule(
      's1',
      '研发/编辑器',
      projectId: 'p1',
      summary: '编辑器与文档渲染',
    );
    await service.createMemoryModule('s1', '运营', projectId: 'p2');

    final Map<String, dynamic> listed = await callTool(
      executorFor('p1'),
      'list_memory_modules',
      <String, dynamic>{},
    ) as Map<String, dynamic>;
    expect(listed['ok'], isTrue);
    expect(listed['count'], 1);
    final List<dynamic> modules = listed['modules'] as List<dynamic>;
    expect((modules.single as Map<String, dynamic>)['path'], '研发/编辑器');
    expect((modules.single as Map<String, dynamic>)['summary'], '编辑器与文档渲染');

    final Map<String, dynamic> missing = await callTool(
      executorFor(null),
      'list_memory_modules',
      <String, dynamic>{},
    ) as Map<String, dynamic>;
    expect(missing['ok'], isFalse);
    expect(missing['code'], 'missing_project');
  });

  test('记忆查询把「未分类」当成没有模块归属的记录', () async {
    await seedMemory(id: 'm1', text: '编辑器偏好源码模式', module: '研发/编辑器');
    await seedMemory(id: 'm2', text: '还没归类的偏好约定');
    await seedMemory(id: 'm3', text: '别的项目的记忆', projectId: 'p2');

    Future<List<String>> ids(String tool, Map<String, dynamic> args) async {
      final Object? result = await callTool(executorFor('p1'), tool, args);
      final List<dynamic> rows = result as List<dynamic>;
      return <String>[
        for (final dynamic row in rows)
          (row as Map<String, dynamic>)['id'] as String,
      ];
    }

    expect(
      await ids('read_memory_graph', <String, dynamic>{
        'module': '未分类',
        'limit': 10,
      }),
      <String>['m2'],
      reason: '未分类等价于 module 为空',
    );
    expect(
      await ids('read_memory_graph', <String, dynamic>{
        'module': '研发/编辑器',
        'limit': 10,
      }),
      <String>['m1'],
    );
    expect(
      await ids('search_memory_graph', <String, dynamic>{
        'query': '偏好',
        'module': '未分类',
      }),
      <String>['m2'],
      reason: '检索同样按未归类语义过滤',
    );
    expect(
      await ids('search_memory_graph', <String, dynamic>{
        'query': '偏好',
        'module': '研发/编辑器',
      }),
      <String>['m1'],
    );
  });

  test('initialize_memory_modules 报告覆盖前的模块数量', () async {
    await service.createMemoryModule('s1', '旧模块', projectId: 'p1');
    final Map<String, dynamic> result = await callInitialize(
      executorFor('p1'),
      <Object?>[
        <String, Object?>{'path': '新模块'},
      ],
    );
    expect(result['ok'], isTrue);
    expect(result['previous'], 1, reason: '覆盖前有 1 个模块');
    expect(result['saved'], 1);
  });

  test('initialize_memory_modules 写入模块树：补父级、覆盖本项目、保留其它项目', () async {
    await bindProject();
    await service.createMemoryModule('s1', '旧模块', projectId: 'p1');
    await service.createMemoryModule('s1', '运营', projectId: 'p2');

    final Map<String, dynamic> result = await callInitialize(
      executorFor('p1', workspaceDirectory: p.join(root.path, 'repo')),
      <Object?>[
        <String, Object?>{
          'path': '研发/编辑器',
          'summary': '编辑器与文档渲染',
          'objectRefs': <Object?>['code:lib/a.go', 'code:missing.go'],
        },
        <String, Object?>{'path': '运营/内容', 'summary': '内容运营'},
      ],
    );
    expect(result['ok'], isTrue);
    expect(result['saved'], 4, reason: '含由路径补出的父级模块');
    expect(await projectModuleNames('p1'), <String>[
      '研发',
      '研发/编辑器',
      '运营',
      '运营/内容',
    ]);
    expect(
      await projectModuleNames('p1'),
      isNot(contains('旧模块')),
      reason: '覆盖本项目既有模块行',
    );
    expect(await projectModuleNames('p2'), <String>['运营']);

    final List<AssistantMemoryModule> modules = await service
        .loadProjectModules('s1', 'p1');
    expect(
      <String, List<String>>{
        for (final AssistantMemoryModule module in modules)
          module.name: module.objectRefs,
      },
      <String, List<String>>{
        '研发': <String>[],
        '研发/编辑器': <String>['code:lib/a.go'],
        '运营': <String>[],
        '运营/内容': <String>[],
      },
      reason: '对象 id 随模块行落库；索引里不存在的 id 被丢弃，父级不挂对象',
    );
    expect(
      modules.every((AssistantMemoryModule module) => module.projectId == 'p1'),
      isTrue,
    );
  });

  test('initialize_memory_modules 非法提交整份拒绝，模块行保持不变', () async {
    await service.createMemoryModule('s1', '旧模块', projectId: 'p1');
    final Map<String, dynamic> result = await callInitialize(
      executorFor('p1'),
      <Object?>[
        <String, Object?>{'path': '未分类', 'summary': '不合规'},
      ],
    );
    expect(result['ok'], isFalse);
    expect(result['retriable'], isTrue);
    expect(result['error'], contains('模块路径不合法'));
    expect(await projectModuleNames('p1'), <String>['旧模块']);
  });

  test('initialize_memory_modules 缺少项目归属或未授权时拒绝', () async {
    final Map<String, dynamic> missing = await callInitialize(
      executorFor(null),
      <Object?>[
        <String, Object?>{'path': '研发'},
      ],
    );
    expect(missing['ok'], isFalse);
    expect(missing['code'], 'missing_project');
    expect(await projectModuleNames('p1'), isEmpty);

    final DesktopToolExecutor readonly = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      projectId: 'p1',
    );
    final String denied = await readonly.execute(
      AssistantToolCall(
        id: 'call-modules',
        name: 'initialize_memory_modules',
        argumentsJson: jsonEncode(<String, dynamic>{
          'modules': <Object?>[
            <String, Object?>{'path': '研发'},
          ],
        }),
      ),
    );
    expect(denied, contains('未授权'));
    expect(await projectModuleNames('p1'), isEmpty);
  });

  test('initialize_memory_modules 不写记忆记录', () async {
    await seedMemory(id: 'm1', text: '用户偏好源码模式');
    await callInitialize(executorFor('p1'), <Object?>[
      <String, Object?>{'path': '偏好', 'summary': '长期偏好'},
    ]);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      final List<AssistantMemoryRecord> records =
          await SqliteAssistantMemoryStore(database).search(
            query: '',
            kinds: <AssistantMemoryKind>{AssistantMemoryKind.fact},
            limit: -1,
          );
      expect(records.map((AssistantMemoryRecord record) => record.id), <String>[
        'm1',
      ]);
      expect(records.single.module, isEmpty, reason: '记忆归属不被改动');
    } finally {
      database.close();
    }
  });

  test('memoryGraphSnapshot 用模块行对象产出模块归类边', () async {
    await bindProject();
    await seedMemory(id: 'm1', text: '编辑器偏好源码模式');
    await callInitialize(executorFor('p1'), <Object?>[
      <String, Object?>{
        'path': '研发/编辑器',
        'summary': '编辑器与文档渲染',
        'objectRefs': <Object?>['code:lib/a.go'],
      },
    ]);

    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1');
    final Map<String, AssistantMemoryGraphNode> byId =
        <String, AssistantMemoryGraphNode>{
          for (final AssistantMemoryGraphNode node in graph.nodes)
            node.id: node,
        };
    // 未接入索引时对象节点是占位节点，标题即对象 id。
    expect(byId['object:code:lib/a.go']?.kind, 'object');
    expect(byId['object:code:lib/a.go']?.title, 'code:lib/a.go');
    expect(
      graph.edges.map(
        (AssistantMemoryGraphEdge edge) => (edge.from, edge.to, edge.relation),
      ),
      contains(('module:p1/研发/编辑器', 'object:code:lib/a.go', '模块归类')),
    );

    // 模块行清空后不再有该边。
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      await SqliteAssistantMemoryModuleStore(database)
          .deleteForProject('p1', nowMs: 2);
    } finally {
      database.close();
    }
    final AssistantMemoryGraphSnapshot cleared = await service
        .memoryGraphSnapshot('s1');
    expect(
      cleared.edges.map(
        (AssistantMemoryGraphEdge edge) => (edge.from, edge.to, edge.relation),
      ),
      isNot(contains(('module:p1/研发/编辑器', 'object:code:lib/a.go', '模块归类'))),
    );
  });
}
