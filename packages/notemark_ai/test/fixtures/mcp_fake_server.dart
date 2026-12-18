import 'dart:convert';
import 'dart:io';

/// 按行读取与输出 JSON-RPC 的受控 MCP 服务。
void main() {
  Map<String, dynamic> capabilities = <String, dynamic>{};
  final Map<Object, int> approvals = <Object, int>{};
  void send(Map<String, dynamic> body) => stdout.add(
    utf8.encode(
      '${jsonEncode(<String, dynamic>{'jsonrpc': '2.0', ...body})}\n',
    ),
  );
  stdin.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
    if (line.trim().isEmpty) return;
    final Map<String, dynamic> request =
        jsonDecode(line) as Map<String, dynamic>;
    final Object? id = request['id'];
    if (id == null) return;
    if (!request.containsKey('method')) {
      final int? callId = approvals.remove(id);
      if (callId != null) {
        send(<String, dynamic>{
          'id': callId,
          'result': <String, dynamic>{
            'elicitationResponse': request,
            'clientCapabilities': capabilities,
          },
        });
      }
      return;
    }
    final Map<String, dynamic> params =
        request['params'] as Map<String, dynamic>;
    if (request['method'] == 'initialize') {
      capabilities = params['capabilities'] as Map<String, dynamic>;
    }
    if (request['method'] == 'tools/call' &&
        params['name'] == 'request_approval') {
      final Map<String, dynamic> arguments =
          params['arguments'] as Map<String, dynamic>;
      final String scenario = arguments['scenario'] as String;
      if (!capabilities.containsKey('elicitation') &&
          scenario != 'unadvertised') {
        send(<String, dynamic>{
          'id': id,
          'result': <String, dynamic>{
            'status': 'host_dialog_unavailable',
            'clientCapabilities': capabilities,
          },
        });
        return;
      }
      // 服务端和客户端可以同时使用相同的数字 ID。
      final Object serverId = scenario == 'approve' ? 'review-form' : id;
      approvals[serverId] = id as int;
      send(<String, dynamic>{
        'id': serverId,
        'method': 'elicitation/create',
        'params': <String, dynamic>{
          if (scenario == 'url') 'mode': 'url',
          if (scenario != 'reject' && scenario != 'url') 'mode': 'form',
          'message': '请核对项目变更和审批摘要。',
          if (scenario == 'url') 'url': 'https://example.test/approval',
          if (scenario != 'url')
            'requestedSchema': <String, dynamic>{
              'type': scenario == 'malformed' ? 'array' : 'object',
              'properties': <String, dynamic>{
                'decision': <String, dynamic>{
                  'type': 'string',
                  'enum': <String>['approve', 'reject'],
                  'enumNames': <String>['批准', '拒绝'],
                },
                'note': <String, dynamic>{'type': 'string'},
              },
              'required': <String>['decision'],
            },
        },
      });
      return;
    }
    final Map<String, dynamic> result = switch (request['method']) {
      'initialize' => <String, dynamic>{
        'protocolVersion': '2025-06-18',
        'serverInfo': <String, dynamic>{'name': 'fake', 'version': '1.0'},
        'capabilities': <String, dynamic>{
          'tools': <String, dynamic>{},
          'resources': <String, dynamic>{},
          'prompts': <String, dynamic>{},
        },
      },
      'tools/list' => <String, dynamic>{
        'tools': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'echo',
            'description': '回显',
            'inputSchema': <String, dynamic>{'type': 'object'},
          },
        ],
      },
      'tools/call' => <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': 'ok'},
        ],
      },
      'resources/list' =>
        params['cursor'] == 'next'
            ? <String, dynamic>{
                'resources': <Map<String, dynamic>>[
                  <String, dynamic>{'name': 'second', 'uri': 'memo://second'},
                ],
              }
            : <String, dynamic>{
                'resources': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'name': 'readme',
                    'uri': 'memo://readme',
                    'mimeType': 'text/markdown',
                  },
                ],
                'nextCursor': 'next',
              },
      'resources/templates/list' => <String, dynamic>{
        'resourceTemplates': <Map<String, dynamic>>[
          <String, dynamic>{'name': 'document', 'uriTemplate': 'memo://{path}'},
        ],
      },
      'resources/read' => <String, dynamic>{
        'contents': <Map<String, dynamic>>[
          <String, dynamic>{
            'uri': params['uri'],
            'mimeType': 'text/markdown',
            // 附带宿主传入的环境变量，供传输层测试验证 env 已传入子进程。
            'text':
                '# 说明 🔎\n中文资源正文'
                '\nenv=${Platform.environment['NOTEMARK_MCP_TEST_ENV'] ?? ''}',
          },
        ],
      },
      'prompts/list' => <String, dynamic>{
        'prompts': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'summarize',
            'description': '整理主题',
            'arguments': <Map<String, dynamic>>[
              <String, dynamic>{'name': 'topic', 'required': true},
            ],
          },
        ],
      },
      'prompts/get' => <String, dynamic>{
        'description': '主题摘要',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <String, dynamic>{
              'type': 'text',
              'text': '请整理：${(params['arguments'] as Map)['topic']}',
            },
          },
        ],
      },
      _ => <String, dynamic>{},
    };
    stdout.writeln(
      jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': request['id'],
        'result': result,
      }),
    );
  });
}
