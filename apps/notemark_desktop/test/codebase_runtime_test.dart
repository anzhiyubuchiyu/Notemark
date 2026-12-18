import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/codebase_graph.dart';
import 'package:notemark_desktop/features/assistant/codebase_runtime.dart';
import 'package:path/path.dart' as p;

import 'codebase_fixture.dart';

void main() {
  late List<CodebaseFixture> connections;
  late CodebaseRuntime runtime;
  final directory = Directory.current.absolute.path;
  setUp(() {
    connections = [];
    runtime = CodebaseRuntime(
      transport: (root) {
        final client = CodebaseFixture(root);
        connections.add(client);
        return client;
      },
    );
  });
  tearDown(() => runtime.dispose());

  test('未选择目录、相对路径和盘符根不触发索引', () async {
    for (final path in ['', '.', p.rootPrefix(directory)]) {
      expect(await runtime.open(path), isNull);
    }
    expect(connections, isEmpty);
  });

  test('同目录并发使用同一连接，跨项目分别绑定且禁止覆盖范围', () async {
    final projects = await Future.wait([
      runtime.open(directory),
      runtime.open(p.join(directory, '.')),
    ]);
    final first = projects.first!;
    expect(first, same(projects.last));
    final second = (await runtime.open(p.join(directory, 'lib')))!;
    expect(connections, hasLength(2));
    expect(
      first.tools.map((tool) => tool.name),
      unorderedEquals([
        'codebase_index_status',
        'codebase_query_graph',
        'codebase_search_graph',
        'codebase_trace_path',
      ]),
    );
    for (final tool in first.tools) {
      expect(tool.parameters['properties'], isNot(contains('project')));
      expect(tool.parameters['required'], isNot(contains('project')));
      expect(tool.parameters['properties'], isNot(contains('format')));
      if (tool.name == 'codebase_trace_path') {
        expect(tool.parameters['properties']['mode']['enum'], ['calls']);
      }
    }
    for (final project in [first, second]) {
      await project.query('search_graph', {'query': 'test'});
      final client = connections.firstWhere((c) => c.root == project.root);
      expect(
        client.calls.where((c) => c['name'] == 'index_repository'),
        hasLength(1),
      );
      expect(client.calls.last['arguments']['project'], project.root);
      expect(client.calls.last['arguments']['format'], 'json');
    }
    for (final (name, args) in <(String, Map<String, dynamic>)>[
      ('delete_project', {}),
      ('list_projects', {}),
      ('index_repository', {}),
      ('manage_adr', {}),
      ('search_graph', {'project': second.root}),
      ('query_graph', {'repo_path': second.root}),
      ('trace_path', {'mode': 'cross_service'}),
      ('detect_changes', {'config_path': second.root}),
      ('query_graph', {'format': 'tree'}),
    ]) {
      await expectLater(first.query(name, args), throwsFormatException);
    }
    first.release();
    projects.last!.release();
    second.release();
    await runtime.dispose();
    expect(connections.every((c) => c.closed), isTrue);
    expect(await runtime.open(directory), isNull);
  });

  test('检索忽略空查询，保留零值与布尔值，拒绝两种非空查询', () async {
    final project = (await runtime.open(directory))!;
    addTearDown(project.release);
    final client = connections.single;
    await project.query('search_graph', const {
      'query': '  ',
      'semantic_query': [],
      'limit': 2,
      'name_pattern': 'Terminal',
      'offset': 0,
      'include_connected': false,
    });
    expect(client.calls.last['arguments'], {
      'name_pattern': 'Terminal',
      'limit': 2,
      'project': project.root,
      'offset': 0,
      'include_connected': false,
      'format': 'json',
    });
    await project.query('search_graph', const {
      'query': '',
      'semantic_query': ['symbol'],
    });
    expect(client.calls.last['arguments'], isNot(contains('query')));
    expect(client.calls.last['arguments']['semantic_query'], ['symbol']);
    final count = client.calls.length;
    final result = jsonDecode(
      await project.call(
        const AssistantToolCall(
          id: 'invalid',
          name: 'codebase_search_graph',
          argumentsJson: '{"query":"a","semantic_query":["b"]}',
        ),
      ),
    );
    expect(result['ok'], isFalse);
    expect(result['code'], 'invalid_arguments');
    expect(result['retriable'], isFalse);
    expect(client.calls, hasLength(count));
  });

  test('索引失败或返回其他项目时停止查询，刷新可恢复', () async {
    final project = (await runtime.open(directory))!;
    final client = connections.single;
    await project.query('index_status');
    client.state = 'failed';
    await project.refresh();
    await expectLater(project.query('search_graph'), throwsFormatException);
    final failure = jsonDecode(
      await project.call(
        const AssistantToolCall(
          id: 'err',
          name: 'codebase_search_graph',
          argumentsJson: '{}',
        ),
      ),
    );
    expect(failure['ok'], isFalse);
    expect(failure['code'], 'index_unavailable');
    client.state = 'succeeded';
    client.reportedRoot = p.join(directory, 'lib');
    await project.refresh();
    await expectLater(project.query('search_graph'), throwsFormatException);
    expect(client.calls.where((c) => c['name'] == 'search_graph'), isEmpty);
    client.reportedRoot = null;
    await project.refresh();
    expect((await project.query('search_graph'))['rows'], isEmpty);
    project.release();
  });

  test('没有使用者时释放失败的连接，再次打开时可以重新建立索引', () async {
    final project = (await runtime.open(directory))!;
    final failed = connections.single;
    await project.query('index_status');
    failed.state = 'failed';
    await project.refresh();
    project.release();
    final recovered = (await runtime.open(directory))!;
    expect(failed.closed, isTrue);
    expect(connections, hasLength(2));
    expect((await recovered.query('index_status'))['status'], 'ready');
    recovered.release();
  });

  test('文件、定义和调用图都继续取下一页，遇到重复游标则退出', () async {
    final project = (await runtime.open(directory))!;
    final client = connections.single;
    final graph = CodeGraph(project);
    client.queryGraph = (args) {
      final query = args['query'] as String;
      final next = args['cursor'] == 'page2';
      final name = next ? 'b' : 'a';
      final file = query.contains('n:File');
      final calls = query.contains('CALLS');
      if (!file) expect(query, endsWith(calls ? 'LIMIT 40' : 'LIMIT 160'));
      return {
        'rows': [
          if (file)
            ['$name.py']
          else
            [name, name, '$name.py', 1, '["Function"]'],
        ],
        'has_more': !next,
        if (!next) 'next_cursor': 'page2',
      };
    };
    final files = await graph.load();
    expect(graph.contains('b.py'), isTrue);
    final symbols = await graph.explore(
      focus: files.entries.firstWhere((e) => e.id == 'code:a.py'),
    );
    expect(symbols.entries.where((e) => e.symbol), hasLength(2));
    final calls = await graph.explore(
      focus: symbols.entries.firstWhere((e) => e.id == 'symbol:a'),
    );
    expect(
      calls.links,
      contains((from: 'symbol:a', to: 'symbol:b', label: '调用')),
    );
    expect(
      calls.links,
      contains((from: 'symbol:b', to: 'symbol:a', label: '调用')),
    );
    client.queryGraph = (_) => {
      'rows': [],
      'has_more': true,
      'next_cursor': 'same',
    };
    await expectLater(graph.load(), throwsFormatException);
    project.release();
  });

  test('管理连接分页列出索引项目，删除时清理 .codebase-memory 并关闭同目录连接', () async {
    final scratch = Directory(p.normalize(p.absolute('../../dshtmp')))
      ..createSync(recursive: true);
    final repo = scratch.createTempSync('codebase_index_');
    addTearDown(() => repo.deleteSync(recursive: true));
    final persistence = Directory(p.join(repo.path, '.codebase-memory'))
      ..createSync(recursive: true);
    File(p.join(persistence.path, 'graph.db.zst'))
        .writeAsStringSync('artifact');
    File(p.join(repo.path, 'main.dart')).writeAsStringSync('void main() {}');

    final second = p.join(repo.path, 'other');
    final deleted = <String>[];
    late CodebaseFixture admin;
    final managed = CodebaseRuntime(
      transport: (root) {
        final client = CodebaseFixture(root);
        connections.add(client);
        return client;
      },
      adminTransport: () {
        admin = CodebaseFixture(repo.path);
        admin.listProjects = (args) {
          final offset = args['offset'] as int;
          if (offset == 0) {
            return {
              'projects': [
                {
                  'name': 'repo-a',
                  'root_path': repo.path.replaceAll('\\', '/'),
                  'branch': 'main',
                  'nodes': 12,
                  'edges': 30,
                  'size_bytes': 2048,
                },
              ],
              'has_more': true,
            };
          }
          return {
            'projects': [
              {'name': 'repo-b', 'root_path': second},
            ],
            'has_more': false,
          };
        };
        admin.deleteProject = (args) {
          deleted.add(args['project'] as String);
          return {'project': args['project'], 'status': 'deleted'};
        };
        return admin;
      },
    );
    addTearDown(managed.dispose);

    final projects = await managed.listIndexedProjects();
    expect(projects.map((p) => p.name), ['repo-a', 'repo-b']);
    final first = projects.first;
    expect(first.label, p.basename(repo.path));
    expect(first.branch, 'main');
    expect(first.nodes, 12);
    expect(first.edges, 30);
    expect(first.sizeBytes, 2048);
    expect(projects.last.branch, isEmpty);
    expect(
      admin.calls.where((c) => c['name'] == 'list_projects'),
      hasLength(2),
    );
    expect(admin.closed, isTrue, reason: '管理连接用完即关');

    // 同目录的会话连接在删除索引时关闭，避免守护进程继续监听并重建索引。
    final open = (await managed.open(repo.path))!;
    await open.query('index_status');
    final session = connections.single;
    await managed.deleteIndexedProject(first);
    expect(deleted, ['repo-a']);
    expect(session.closed, isTrue);
    expect(persistence.existsSync(), isFalse);
    expect(File(p.join(repo.path, 'main.dart')).existsSync(), isTrue);
  });

  test('删除已不存在的索引项目仍清理持久化目录，项目列表失败时抛出错误', () async {
    final scratch = Directory(p.normalize(p.absolute('../../dshtmp')))
      ..createSync(recursive: true);
    final repo = scratch.createTempSync('codebase_gone_');
    addTearDown(() => repo.deleteSync(recursive: true));
    final persistence = Directory(p.join(repo.path, '.codebase-memory'))
      ..createSync(recursive: true);

    final managed = CodebaseRuntime(
      adminTransport: () {
        final client = CodebaseFixture(repo.path);
        client.deleteProject = (args) => {
          'project': args['project'],
          'status': 'not_found',
        };
        return client;
      },
    );
    addTearDown(managed.dispose);
    await managed.deleteIndexedProject(
      CodebaseIndexedProject(name: 'stale', rootPath: repo.path),
    );
    expect(persistence.existsSync(), isFalse);

    final failing = CodebaseRuntime(
      adminTransport: () {
        final client = CodebaseFixture(repo.path);
        client.listProjects = (_) =>
            throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
        return client;
      },
    );
    addTearDown(failing.dispose);
    await expectLater(
      failing.listIndexedProjects(),
      throwsA(isA<AssistantChatException>()),
    );
  });

  final engine = Platform.environment['NOTEMARK_TEST_CBM'];
  test('随包引擎经 Dart stdio 建立项目索引，读取文件、定义和调用关系', () async {
    final root = Directory(p.absolute('../../dshtmp'))
      ..createSync(recursive: true);
    final repo = root.createTempSync('codebase_fixture_');
    addTearDown(() => repo.deleteSync(recursive: true));
    final extra = List.generate(
      85,
      (i) => '\ndef extra_$i():\n    return $i\n',
    ).join();
    File(p.join(repo.path, 'sample.py')).writeAsStringSync(
      'def greet():\n    return 42\n\ndef run():\n    return greet()\n$extra',
    );
    final native = CodebaseRuntime(
      transport: (path) => AssistantMcpStdioTransport(
        command: engine!,
        workingDirectory: path,
        environment: {'CBM_ALLOWED_ROOT': path},
      ),
      adminTransport: () => AssistantMcpStdioTransport(
        command: engine!,
        workingDirectory: Directory.systemTemp.path,
      ),
    );
    addTearDown(native.dispose);
    final project = (await native.open(repo.path))!;
    final graph = CodeGraph(project);
    final initial = await graph.load();
    final file = initial.entries.singleWhere((e) => e.id == 'code:sample.py');
    expect(
      initial.links.any((edge) => edge.to == file.id && edge.label == '包含'),
      isTrue,
    );
    final symbols = await graph.explore(focus: file);
    expect(symbols.entries.where((e) => e.symbol), hasLength(87));
    final run = symbols.entries.singleWhere(
      (e) => e.symbol && e.title == 'run',
    );
    expect(run.line, 4);
    final found = await graph.explore(search: 'Greet');
    final greet = found.entries.singleWhere(
      (e) => e.symbol && e.title == 'greet',
    );
    final calls = await graph.explore(focus: run);
    expect(calls.links, contains((from: run.id, to: greet.id, label: '调用')));
    final callers = await graph.explore(focus: greet);
    expect(callers.links, contains((from: run.id, to: greet.id, label: '调用')));

    // 引擎清单能看到当前索引；删除后索引记录移除。
    final dirName = p.basename(repo.path);
    final listed = (await native.listIndexedProjects()).singleWhere(
      (item) => item.label == dirName,
    );
    expect(listed.nodes, greaterThan(0));
    await native.deleteIndexedProject(listed);
    project.release();
    final after = await native.listIndexedProjects();
    expect(after.where((item) => item.label == dirName), isEmpty);
  }, skip: engine == null ? '设置 NOTEMARK_TEST_CBM 指定随包引擎' : null);
}
