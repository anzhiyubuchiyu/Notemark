import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

import 'fixtures/dart_vm.dart';

class _Transport implements AssistantMcpTransport {
  _Transport(this.handle);
  final FutureOr<Map<String, dynamic>> Function(String, Map<String, dynamic>)
  handle;
  final List<String> calls = <String>[];
  @override
  Future<void> connect() async {}
  @override
  Future<void> close() async {}
  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {
    calls.add(method);
  }

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    calls.add(method);
    return handle(method, params);
  }
}

class _HttpClient extends http.BaseClient {
  _HttpClient(this.handle);
  final Future<http.StreamedResponse> Function(http.Request) handle;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      handle(request as http.Request);
}

Map<String, dynamic> _initialized({
  Object? capabilities = const <String, dynamic>{},
}) => <String, dynamic>{
  'protocolVersion': '2025-06-18',
  'serverInfo': <String, dynamic>{'name': 'catalog', 'version': '1'},
  'capabilities': capabilities,
};

void main() {
  test('完整访问持久化兼容缺省配置', () {
    const AssistantMcpServer server = AssistantMcpServer(
      id: 'a',
      name: '本地',
      transport: AssistantMcpTransportKind.stdio,
    );
    expect(server.fullAccess, isFalse);
    final AssistantMcpServer restored = AssistantMcpServer.fromJson(
      server.copyWith(fullAccess: true).toJson(),
    );
    expect(restored.fullAccess, isTrue);
    expect(restored.copyWith(name: '重命名').fullAccess, isTrue);
    expect(
      AssistantMcpServer.fromJson(<String, dynamic>{'id': 'legacy'}).fullAccess,
      isFalse,
    );
  });

  test('stdio 环境变量随配置持久化，并在下发时只属于 stdio', () {
    const AssistantMcpServer server = AssistantMcpServer(
      id: 'env',
      name: '带环境变量',
      transport: AssistantMcpTransportKind.stdio,
      command: 'npx',
      environment: <String, String>{'API_KEY': 'abc', 'MODE': '中文值'},
    );
    final Map<String, dynamic> json = server.toJson();
    expect(json['env'], <String, String>{'API_KEY': 'abc', 'MODE': '中文值'});
    expect(
      AssistantMcpServer.fromJson(json).environment,
      <String, String>{'API_KEY': 'abc', 'MODE': '中文值'},
    );

    final Map<String, dynamic>? payload = const AssistantMcpServerConfig(
      name: 'env',
      command: 'npx',
      env: <String, String>{'API_KEY': 'abc'},
    ).toPayload();
    expect((payload!['config'] as Map<String, dynamic>)['env'], <String, String>{
      'API_KEY': 'abc',
    });
    expect(
      const AssistantMcpServerConfig(
        name: 'remote',
        url: 'https://example.test/mcp',
        env: <String, String>{'API_KEY': 'abc'},
      ).toPayload()!['config'],
      isNot(contains('env')),
      reason: 'HTTP 服务不启动进程，不下发环境变量',
    );
  });

  test('完整访问必须精确确认，撤销后回到单项授权', () async {
    final _Transport transport = _Transport(
      (method, params) => <String, dynamic>{'content': <Object?>[]},
    );
    final AssistantMcpClient client = AssistantMcpClient(transport: transport);
    for (final String text in <String>[
      '',
      'ack MCP 完整访问',
      ' ACK MCP 完整访问',
      'ACK MCP 完整访问 ',
    ]) {
      expect(
        () => client.authorizeFullAccess(text),
        throwsA(isA<AssistantChatException>()),
      );
    }
    await expectLater(
      client.callTool('new_tool', <String, dynamic>{}),
      throwsA(isA<AssistantChatException>()),
    );
    expect(transport.calls, isEmpty);
    client.authorize('echo');
    client.authorizeFullAccess('ACK MCP 完整访问');
    await client.callTool('new_tool', <String, dynamic>{});
    client.revokeFullAccess();
    await expectLater(
      client.callTool('new_tool', <String, dynamic>{}),
      throwsA(isA<AssistantChatException>()),
    );
    await client.callTool('echo', <String, dynamic>{});
    expect(transport.calls, <String>['tools/call', 'tools/call']);
  });

  test('只请求服务器声明的目录能力并保留分页内容', () async {
    final _Transport transport = _Transport(
      (method, params) => switch (method) {
        'initialize' => _initialized(
          capabilities: <String, dynamic>{'resources': <String, dynamic>{}},
        ),
        'resources/list' =>
          params['cursor'] == 'second'
              ? <String, dynamic>{
                  'resources': <Object?>[
                    <String, dynamic>{'name': '二', 'uri': 'memo://two'},
                  ],
                }
              : <String, dynamic>{
                  'resources': <Object?>[
                    <String, dynamic>{'name': '一', 'uri': 'memo://one'},
                  ],
                  'nextCursor': 'second',
                },
        'resources/templates/list' => <String, dynamic>{
          'resourceTemplates': <Object?>[
            <String, dynamic>{'name': '模板', 'uriTemplate': 'memo://{path}'},
          ],
        },
        _ => throw StateError('不得调用 $method'),
      },
    );
    final AssistantMcpClient client = AssistantMcpClient(transport: transport);
    await client.initialize();
    final AssistantMcpCatalog catalog = await client.loadCatalog();
    expect(
      catalog.ofKind(AssistantMcpEntryKind.resource).map((e) => e.uri),
      <String>['memo://one', 'memo://two'],
    );
    expect(
      catalog.ofKind(AssistantMcpEntryKind.resourceTemplate).single.uri,
      'memo://{path}',
    );
    expect(
      transport.calls.where((method) => method == 'resources/list').length,
      2,
    );
    expect(transport.calls, isNot(contains('tools/list')));
    expect(transport.calls, isNot(contains('prompts/list')));
  });

  test('工具清单也读取后续分页', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: _Transport(
        (method, params) => <String, dynamic>{
          'tools': <Object?>[
            <String, dynamic>{
              'name': params.containsKey('cursor') ? 'second' : 'first',
              'inputSchema': <String, dynamic>{'type': 'object'},
            },
          ],
          if (!params.containsKey('cursor')) 'nextCursor': 'next',
        },
      ),
    );
    expect((await client.listTools()).map((tool) => tool.name), <String>[
      'first',
      'second',
    ]);
  });

  test('分页游标重复时报告清单错误', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: _Transport(
        (method, params) => <String, dynamic>{
          'resources': <Object?>[],
          'nextCursor': 'same',
        },
      ),
    );
    await expectLater(
      client.listResources(),
      throwsA(
        isA<AssistantChatException>().having(
          (error) => error.message,
          'message',
          'MCP 清单条目格式无效',
        ),
      ),
    );
  });

  for (final Object capabilities in <Object>[
    true,
    <Object?>[],
    <String, dynamic>{'resources': 'bad'},
  ]) {
    test('无效能力声明被识别：$capabilities', () async {
      final AssistantMcpClient client = AssistantMcpClient(
        transport: _Transport(
          (method, params) => _initialized(capabilities: capabilities),
        ),
      );
      await expectLater(
        client.initialize(),
        throwsA(
          isA<AssistantChatException>().having(
            (error) => error.message,
            'message',
            'MCP 能力声明格式无效',
          ),
        ),
      );
    });
  }

  test('资源文本与二进制图像保留URI和媒体类型', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: _Transport(
        (method, params) => <String, dynamic>{
          'contents': <Object?>[
            <String, dynamic>{
              'uri': params['uri'],
              'mimeType': 'text/markdown',
              'text': '# 中文 🔎',
            },
            <String, dynamic>{
              'uri': 'memo://image',
              'mimeType': 'image/png',
              'blob': 'aGVsbG8=',
            },
          ],
        },
      ),
    );
    final AssistantMcpPreview preview = await client.readResource(
      'memo://readme',
    );
    expect(preview.contents.first['text'], '# 中文 🔎');
    expect(preview.contents.first['uri'], 'memo://readme');
    expect(preview.contents.last['type'], 'image');
    expect(preview.contents.last['data'], 'aGVsbG8=');
  });

  test('提示词参数按字符串发送，消息保留角色与嵌入资源', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: _Transport((method, params) {
        expect(method, 'prompts/get');
        expect(params, <String, dynamic>{
          'name': 'summarize',
          'arguments': <String, String>{'topic': '中文主题'},
        });
        return <String, dynamic>{
          'description': '预览',
          'messages': <Object?>[
            <String, dynamic>{
              'role': 'user',
              'content': <String, dynamic>{'type': 'text', 'text': '请整理'},
            },
            <String, dynamic>{
              'role': 'assistant',
              'content': <String, dynamic>{
                'type': 'resource',
                'resource': <String, dynamic>{
                  'uri': 'memo://reply',
                  'text': '正文',
                },
              },
            },
          ],
        };
      }),
    );
    final AssistantMcpPreview preview = await client.getPrompt(
      'summarize',
      arguments: <String, String>{'topic': '中文主题'},
    );
    expect(preview.description, '预览');
    expect(preview.contents.map((c) => c['role']), <String>[
      'user',
      'assistant',
    ]);
    expect(preview.contents.last['text'], '正文');
  });

  test('资源和提示词的无效预览返回明确格式错误', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: _Transport(
        (method, params) => <String, dynamic>{
          'contents': <Object?>[
            <String, dynamic>{'uri': 'memo://bad'},
          ],
          'messages': 'bad',
        },
      ),
    );
    await expectLater(
      client.readResource('memo://bad'),
      throwsA(
        isA<AssistantChatException>().having(
          (error) => error.message,
          'message',
          'MCP 预览内容格式无效',
        ),
      ),
    );
    await expectLater(
      client.getPrompt('bad'),
      throwsA(
        isA<AssistantChatException>().having(
          (error) => error.message,
          'message',
          'MCP 预览结果格式无效',
        ),
      ),
    );
  });

  test('按行与长度帧都支持逐字节UTF8输入', () {
    final AssistantMcpFrameCodec codec = AssistantMcpFrameCodec();
    const String first = '{"text":"中文 🔎"}';
    const String second = '{"text":"第二行"}';
    final List<String> values = <String>[];
    for (final int byte in <int>[
      ...AssistantMcpFrameCodec.encode(first),
      ...AssistantMcpFrameCodec.encode(second, contentLength: true),
    ]) {
      codec.add(<int>[byte]);
      values.addAll(codec.drain());
    }
    expect(values, <String>[first, second]);
  });

  test('HTTP保留会话与协议版本，接受202，SSE不等待连接结束', () async {
    late StreamController<List<int>> events;
    bool canceled = false;
    final List<http.Request> requests = <http.Request>[];
    final _HttpClient httpClient = _HttpClient((request) async {
      requests.add(request);
      final Map<String, dynamic> message =
          jsonDecode(request.body) as Map<String, dynamic>;
      if (message['method'] == 'initialize') {
        return http.StreamedResponse(
          Stream<List<int>>.value(
            utf8.encode(
              jsonEncode(<String, dynamic>{
                'jsonrpc': '2.0',
                'id': message['id'],
                'result': _initialized(
                  capabilities: <String, dynamic>{'tools': <String, dynamic>{}},
                ),
              }),
            ),
          ),
          200,
          headers: <String, String>{
            'content-type': 'application/json',
            'mcp-session-id': 'session-one',
          },
        );
      }
      expect(request.headers['Mcp-Session-Id'], 'session-one');
      expect(request.headers['MCP-Protocol-Version'], '2025-06-18');
      if (!message.containsKey('id')) {
        return http.StreamedResponse(const Stream<List<int>>.empty(), 202);
      }
      final String stream =
          'event: message\ndata: ${jsonEncode(<String, dynamic>{'jsonrpc': '2.0', 'method': 'notifications/progress'})}\n\n'
          'data: ${jsonEncode(<String, dynamic>{'jsonrpc': '2.0', 'id': 9999, 'result': <String, dynamic>{}})}\n\n'
          'data: ${jsonEncode(<String, dynamic>{
            'jsonrpc': '2.0',
            'id': message['id'],
            'result': <String, dynamic>{
              'tools': <Object?>[
                <String, dynamic>{
                  'name': 'echo',
                  'description': '中文 🔎',
                  'inputSchema': <String, dynamic>{'type': 'object'},
                },
              ],
            },
          })}\n\n';
      events = StreamController<List<int>>(
        onListen: () {
          for (final int byte in utf8.encode(stream)) {
            events.add(<int>[byte]);
          }
        },
        onCancel: () {
          canceled = true;
        },
      );
      return http.StreamedResponse(
        events.stream,
        200,
        headers: <String, String>{'content-type': 'text/event-stream'},
      );
    });
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'http://mcp.test/rpc',
        client: httpClient,
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    final List<AssistantMcpTool> tools = await client.listTools().timeout(
      const Duration(seconds: 2),
    );
    expect(tools.single.description, '中文 🔎');
    expect(canceled, isTrue);
    expect(requests.length, 3);
    await events.close();
  });

  test('标准stdio真实子进程可读取全部目录和带参预览', () async {
    final File fixture = File('test/fixtures/mcp_fake_server.dart');
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: resolveDartVm(),
        arguments: <String>[fixture.absolute.path],
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    final AssistantMcpCatalog catalog = await client.loadCatalog();
    expect(catalog.entries.length, 5);
    expect(
      catalog
          .ofKind(AssistantMcpEntryKind.prompt)
          .single
          .arguments
          .single
          .required,
      isTrue,
    );
    expect(
      (await client.readResource('memo://readme')).contents.single['text'],
      contains('中文资源正文'),
    );
    expect(
      (await client.getPrompt(
        'summarize',
        arguments: <String, String>{'topic': '待办事项'},
      )).contents.single['text'],
      '请整理：待办事项',
    );
  });
}
