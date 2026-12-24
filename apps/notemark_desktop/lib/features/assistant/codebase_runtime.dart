import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:path/path.dart' as p;

import 'tools/tool_failure.dart';

/// 本机引擎保存的一个索引项目。
class CodebaseIndexedProject {
  const CodebaseIndexedProject({
    required this.name,
    required this.rootPath,
    this.branch = '',
    this.nodes = 0,
    this.edges = 0,
    this.sizeBytes = 0,
  });

  /// 引擎里的项目名，用于删除索引。
  final String name;
  final String rootPath;
  final String branch;
  final int nodes;
  final int edges;
  final int sizeBytes;

  /// 目录末段作为显示名；路径为空时退回引擎项目名。
  String get label {
    final parts = rootPath
        .replaceAll('\\', '/')
        .split('/')
        .where((String part) => part.isNotEmpty)
        .toList();
    return parts.isEmpty ? name : parts.last;
  }
}

/// 同一目录的会话与画布共用索引任务。最后一个使用者离开后短时保留监听。
class CodebaseRuntime {
  CodebaseRuntime({
    this.transport,
    this.adminTransport,
    String? bundleDirectory,
  }) : bundleDirectory =
           bundleDirectory ??
           p.join(p.dirname(Platform.resolvedExecutable), 'notemark_codebase');
  final String bundleDirectory;
  static const skillName = 'codebase-memory';
  String get skillFile =>
      p.join(bundleDirectory, 'skills', skillName, 'SKILL.md');
  final AssistantMcpTransport Function(String root)? transport;

  /// 管理连接的传输工厂：列出和删除本机引擎保存的索引项目。
  ///
  /// 引擎的项目清单保存在共享守护进程里，不随当前工作区变化，
  /// 因此管理连接不绑定 `CBM_ALLOWED_ROOT`。
  final AssistantMcpTransport Function()? adminTransport;
  final _projects = <String, CodebaseProject>{};
  final _adminClients = <AssistantMcpClient>{};
  bool _disposed = false;

  Future<CodebaseProject?> open(String directory) async {
    if (_disposed || directory.isEmpty || !p.isAbsolute(directory)) return null;
    final root = p.normalize(await Directory(directory).resolveSymbolicLinks());
    if (_disposed || p.dirname(root) == root) return null;
    final key = Platform.isWindows ? root.toLowerCase() : root;
    final project = _projects.putIfAbsent(key, () {
      final connection =
          transport?.call(root) ??
          AssistantMcpStdioTransport(
            command: p.join(bundleDirectory, 'codebase-memory-mcp.exe'),
            workingDirectory: root,
            environment: {'CBM_ALLOWED_ROOT': root},
          );
      return CodebaseProject._(
        root,
        AssistantMcpClient(transport: connection),
        () => _projects.remove(key),
      );
    });
    project._idle?.cancel();
    project._users++;
    try {
      await project._connection.timeout(const Duration(seconds: 8));
      if (project._failure != null) unawaited(project.refresh());
      return project;
    } catch (_) {
      unawaited(project._close());
      rethrow;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await Future.wait(<Future<void>>[
      ..._projects.values.toList().map((project) => project._close()),
      ..._adminClients.toList().map(
        (client) => client.close().catchError((Object _) {}),
      ),
    ]);
  }

  Future<T> _withAdmin<T>(
    Future<T> Function(AssistantMcpClient client) action,
  ) async {
    if (_disposed) throw const FormatException('项目认知已关闭');
    final connection =
        adminTransport?.call() ??
        AssistantMcpStdioTransport(
          command: p.join(bundleDirectory, 'codebase-memory-mcp.exe'),
          workingDirectory: Directory.systemTemp.path,
        );
    final client = AssistantMcpClient(transport: connection);
    _adminClients.add(client);
    try {
      final info = await client.initialize();
      if (info.name != 'codebase-memory-mcp') {
        throw const FormatException('项目认知引擎不匹配');
      }
      client.authorize('list_projects');
      client.authorize('delete_project');
      return await action(client);
    } finally {
      _adminClients.remove(client);
      await client.close().catchError((Object _) {});
    }
  }

  Future<Map<String, dynamic>> _adminCall(
    AssistantMcpClient client,
    String name,
    Map<String, dynamic> args, {
    bool allowMissing = false,
  }) async {
    final response = await client.callTool(name, args);
    Map<String, dynamic> data = <String, dynamic>{};
    final structured = response['structuredContent'];
    if (structured is Map<String, dynamic>) {
      data = structured;
    } else {
      final content = response['content'];
      final first = content is List && content.isNotEmpty
          ? content.first
          : null;
      final text = first is Map ? first['text'] : null;
      if (text is String && text.isNotEmpty) {
        try {
          final decoded = jsonDecode(text);
          if (decoded is Map<String, dynamic>) data = decoded;
        } on FormatException {
          // 非 JSON 文本按错误处理。
        }
      }
    }
    if (response['isError'] == true) {
      if (allowMissing && data['status'] == 'not_found') return data;
      final error = data['error'];
      if (error is String && error.isNotEmpty) {
        throw AssistantChatException(error);
      }
      throw AssistantChatException(
        data['status'] == 'not_found' ? '索引项目不存在' : '项目认知引擎调用失败',
      );
    }
    return data;
  }

  /// 列出本机引擎保存的全部索引项目。
  Future<List<CodebaseIndexedProject>> listIndexedProjects() {
    return _withAdmin((AssistantMcpClient client) async {
      final projects = <CodebaseIndexedProject>[];
      const pageSize = 200;
      var offset = 0;
      while (true) {
        final page = await _adminCall(client, 'list_projects', {
          'format': 'json',
          'detail': 'stats',
          'limit': pageSize,
          'offset': offset,
        });
        final rows = page['projects'];
        if (rows is! List) throw const FormatException('项目清单格式无效');
        for (final Object? row in rows) {
          if (row is! Map) continue;
          final Object? name = row['name'];
          final Object? root = row['root_path'];
          if (name is! String ||
              name.isEmpty ||
              root is! String ||
              root.isEmpty) {
            continue;
          }
          projects.add(
            CodebaseIndexedProject(
              name: name,
              rootPath: root,
              branch: row['branch'] is String ? row['branch'] as String : '',
              nodes: row['nodes'] is int ? row['nodes'] as int : 0,
              edges: row['edges'] is int ? row['edges'] as int : 0,
              sizeBytes: row['size_bytes'] is int
                  ? row['size_bytes'] as int
                  : 0,
            ),
          );
        }
        if (page['has_more'] != true || rows.isEmpty) break;
        offset += rows.length;
      }
      projects.sort(
        (CodebaseIndexedProject a, CodebaseIndexedProject b) =>
            a.rootPath.toLowerCase().compareTo(b.rootPath.toLowerCase()),
      );
      return projects;
    });
  }

  /// 删除一个索引项目：先移除引擎里的索引记录，再关闭同目录已打开的会话
  /// 连接，最后清理项目根目录下的 `.codebase-memory`。
  ///
  /// 项目文件本身不改动。关闭会话连接避免守护进程继续监听并重建索引。
  Future<void> deleteIndexedProject(CodebaseIndexedProject project) async {
    await _withAdmin((AssistantMcpClient client) async {
      await _adminCall(client, 'delete_project', {
        'project': project.name,
      }, allowMissing: true);
    });
    final key = _rootKey(project.rootPath);
    final open = key == null ? null : _projects[key];
    if (open != null) await open._close();
    await _removePersistenceDirectory(project.rootPath);
  }

  static String? _rootKey(String directory) {
    if (directory.isEmpty || !p.isAbsolute(directory)) return null;
    var resolved = p.normalize(directory);
    try {
      resolved = p.normalize(Directory(directory).resolveSymbolicLinksSync());
    } on FileSystemException {
      // 目录可能已移除，按规范化后的路径匹配。
    }
    if (p.dirname(resolved) == resolved) return null;
    return Platform.isWindows ? resolved.toLowerCase() : resolved;
  }

  /// 只清理项目根目录下名为 `.codebase-memory` 的目录，不跟随符号链接。
  static Future<void> _removePersistenceDirectory(String rootPath) async {
    if (rootPath.isEmpty || !p.isAbsolute(rootPath)) return;
    final path = p.join(rootPath, '.codebase-memory');
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    await Directory(path).delete(recursive: true);
  }
}

class CodebaseProject {
  CodebaseProject._(this.root, this._client, this._forget);
  final String root;
  final AssistantMcpClient _client;
  final void Function() _forget;
  late final Future<void> _connection = _connect();
  int _users = 0;
  bool _closed = false;
  Timer? _idle;
  Future<void>? _indexing;
  Object? _failure;
  final tools = <AssistantTool>[];
  static const queries = {
    'get_architecture': 'inspect architecture',
    'search_graph': 'find symbols',
    'trace_path': 'trace call paths',
    'get_code_snippet': 'read symbol source',
    'get_file_outline': 'view file outline',
    'get_graph_schema': 'inspect graph schema',
    'query_graph': 'query graph relations',
    'detect_changes': 'inspect change impact',
    'search_code': 'search code text',
    'check_index_coverage': 'check file coverage',
    'index_status': 'check index status',
  };
  // 项目与响应格式由宿主绑定，变更分析沿用仓库内的配置。
  static const _boundParameters = {
    'project',
    'repo_path',
    'config_path',
    'format',
  };
  static String guidance(Set<String> names, {required bool hasSkill}) {
    final hints = [
      for (final entry in queries.entries)
        if (names.contains('codebase_${entry.key}'))
          'codebase_${entry.key}: ${entry.value}',
    ];
    if (hints.isEmpty) return '';
    return 'Codebase tools are bound to the current project. ${hints.join(', ')}. '
        '${hasSkill && names.contains('skill') ? 'Read the codebase-memory skill first for structural exploration. ' : ''}'
        'Check source files directly when index coverage is incomplete. Use code:<repo-relative-path> for code references in memories.';
  }

  Future<void> _connect() async {
    final info = await _client.initialize();
    if (info.name != 'codebase-memory-mcp') {
      throw const FormatException('项目认知引擎不匹配');
    }
    final catalog = await _client.listTools();
    for (final tool in catalog) {
      if (!queries.containsKey(tool.name)) continue;
      _client.authorize(tool.name);
      final schema = Map<String, dynamic>.of(tool.inputSchema);
      final properties = Map<String, dynamic>.from(
        schema['properties'] as Map? ?? {},
      )..removeWhere((key, _) => _boundParameters.contains(key));
      if ((tool.name, properties['mode']) case (
        'trace_path',
        {'enum': final List modes},
      )) {
        properties['mode'] = {
          ...properties['mode'] as Map<String, dynamic>,
          'enum': modes.where((mode) => mode != 'cross_service').toList(),
        };
      }
      schema['properties'] = properties;
      if (schema['required'] case final List required) {
        schema['required'] = required
            .where((k) => !_boundParameters.contains(k))
            .toList();
      }
      tools.add(
        AssistantTool(
          name: 'codebase_${tool.name}',
          description: tool.description,
          parameters: schema,
        ),
      );
    }
    if (_closed ||
        !catalog.any((t) => t.name == 'index_repository') ||
        !catalog.any((t) => t.name == 'index_status') ||
        !catalog.any((t) => t.name == 'query_graph')) {
      throw const FormatException('缺少索引能力');
    }
    _client.authorize('index_repository');
    unawaited(refresh());
  }

  Future<void> refresh() => _indexing ??= _index()
      .catchError((Object error) {
        _failure = error;
      })
      .whenComplete(() {
        _indexing = null;
        _scheduleClose();
      });

  Future<void> _index() async {
    _failure = null;
    var poll = false;
    while (!_closed) {
      final result = await _invoke('index_repository', {
        'repo_path': root,
        if (poll) 'status': true else 'async': true,
      });
      switch (result['state']) {
        case 'succeeded':
          final status = await _invoke('index_status', {
            'project': root,
            'format': 'json',
          });
          if (status['status'] != 'ready' ||
              !p.equals(status['root_path'] as String, root)) {
            throw const FormatException('索引目录不匹配');
          }
          return;
        case 'queued':
        case 'running':
          poll = true;
          await Future<void>.delayed(const Duration(seconds: 1));
        default:
          throw const FormatException('项目索引未完成');
      }
    }
  }

  Future<Map<String, dynamic>> _invoke(
    String name,
    Map<String, dynamic> args,
  ) async {
    final r = await _client.callTool(name, args);
    if (r['isError'] == true) {
      throw AssistantChatException(
        (r['content'] as List).first['text'].toString(),
      );
    }
    return (r['structuredContent'] ??
            jsonDecode((r['content'] as List).first['text'] as String))
        as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> query(
    String name, [
    Map<String, dynamic> args = const {},
  ]) async {
    if (!queries.containsKey(name) ||
        args.keys.any(_boundParameters.contains) ||
        args['mode'] == 'cross_service') {
      throw const FormatException('只支持当前项目的查询');
    }
    await _indexing;
    if (_closed || _failure != null) {
      throw const FormatException('项目索引不可用，请刷新索引');
    }
    final params = {...args, 'project': root, 'format': 'json'};
    if (name == 'search_graph') {
      final query = params['query'];
      final semantic = params['semantic_query'];
      if (query == null || (query is String && query.trim().isEmpty)) {
        params.remove('query');
      }
      if (semantic == null || (semantic is List && semantic.isEmpty)) {
        params.remove('semantic_query');
      }
      if (params.containsKey('query') && params.containsKey('semantic_query')) {
        throw const FormatException('query 与 semantic_query 只能提供一项。');
      }
    }
    return _invoke(name, params);
  }

  Future<String> call(AssistantToolCall call) async {
    if (_indexing != null) {
      return toolFailure('index_pending', '正在建立项目索引，可先读取源码。', retriable: true);
    }
    if (_closed || _failure != null) {
      return toolFailure('index_unavailable', '项目索引不可用，请刷新索引。');
    }
    try {
      final name = call.name.substring('codebase_'.length);
      return jsonEncode(await query(name, call.arguments));
    } on FormatException catch (error) {
      return toolFailure('invalid_arguments', error.message);
    } catch (error) {
      return toolFailure('query_failed', '项目认知查询失败。$error');
    }
  }

  void release() {
    _users--;
    _scheduleClose();
  }

  void _scheduleClose() {
    if (_closed || _users != 0) return;
    _idle?.cancel();
    if (_failure != null) {
      unawaited(_close());
    } else {
      _idle = Timer(const Duration(minutes: 2), _close);
    }
  }

  Future<void> _close() async {
    if (_closed) return;
    _closed = true;
    _idle?.cancel();
    _forget();
    await _client.close().catchError((Object _) {});
  }
}
