import 'package:notemark_ai/notemark_ai.dart';

/// 记录发往引擎的原始参数，便于校验会话间的项目隔离。
class CodebaseFixture implements AssistantMcpTransport {
  CodebaseFixture(this.root);
  final String root;
  final calls = <Map<String, dynamic>>[];
  bool closed = false;
  String? reportedRoot;
  String state = 'succeeded';
  Map<String, dynamic> Function(Map<String, dynamic> args)? queryGraph;

  @override
  Future<void> connect() async {}

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {}

  @override
  Future<void> close() async => closed = true;

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return {
          'protocolVersion': '2025-06-18',
          'serverInfo': {'name': 'codebase-memory-mcp', 'version': '0.12.1'},
          'capabilities': {'tools': <String, dynamic>{}},
        };
      case 'tools/list':
        return {
          'tools': [
            for (final name in [
              'index_repository',
              'search_graph',
              'query_graph',
              'index_status',
              'list_projects',
              'delete_project',
              'manage_adr',
              'trace_path',
            ])
              {
                'name': name,
                'description': name,
                'inputSchema': {
                  'type': 'object',
                  'properties': {
                    'project': {'type': 'string'},
                    'format': {'type': 'string'},
                    if (name == 'trace_path')
                      'mode': {
                        'type': 'string',
                        'enum': ['calls', 'cross_service'],
                      },
                  },
                  'required': ['project'],
                },
              },
          ],
        };
      case 'tools/call':
        calls.add(params);
        return {
          'structuredContent': switch (params['name']) {
            'index_repository' => {'state': state},
            'index_status' => {
              'status': 'ready',
              'root_path': reportedRoot ?? root,
            },
            'list_projects' => listProjects?.call(
                  params['arguments'] as Map<String, dynamic>,
                ) ??
                {'projects': <Object>[], 'has_more': false},
            'delete_project' => deleteProject?.call(
                  params['arguments'] as Map<String, dynamic>,
                ) ??
                {'status': 'deleted'},
            'query_graph' when queryGraph != null => queryGraph!(
              params['arguments'] as Map<String, dynamic>,
            ),
            _ => {'rows': <List<Object>>[]},
          },
        };
      default:
        throw StateError(method);
    }
  }

  /// 管理连接 `list_projects` 的返回；默认没有索引项目。
  Map<String, dynamic> Function(Map<String, dynamic> args)? listProjects;

  /// 管理连接 `delete_project` 的返回；默认报告已删除。
  Map<String, dynamic> Function(Map<String, dynamic> args)? deleteProject;
}
