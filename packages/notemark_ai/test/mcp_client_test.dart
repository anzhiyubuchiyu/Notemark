import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

import 'fixtures/dart_vm.dart';

http.Response _json(Map<String, dynamic> payload) => http.Response(
  jsonEncode(payload),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

/// 直接用 Dart VM 运行只依赖 SDK 的夹具，避免子进程解析工作区依赖。
String _dartExecutable() => resolveDartVm();

String _stdioFixture() {
  final File local = File('test/fixtures/mcp_fake_server.dart');
  return (local.existsSync()
          ? local
          : File('packages/notemark_ai/test/fixtures/mcp_fake_server.dart'))
      .absolute
      .path;
}

MockClient _server({String protocolVersion = '2025-06-18'}) => MockClient((
  http.Request request,
) async {
  final Map<String, dynamic> body =
      jsonDecode(request.body) as Map<String, dynamic>;
  final String method = (body['method'] as String?) ?? '';
  final Map<String, dynamic> result = switch (method) {
    'initialize' => <String, dynamic>{
      'protocolVersion': protocolVersion,
      'serverInfo': <String, dynamic>{'name': 'http-fake', 'version': '1.0'},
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
    _ => <String, dynamic>{},
  };
  return _json(<String, dynamic>{
    'jsonrpc': '2.0',
    'id': body['id'],
    'result': result,
  });
});

void main() {
  test('HTTP 传输：初始化、工具清单与授权调用', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'http://mcp.test/rpc',
        client: _server(),
      ),
    );
    final AssistantMcpServerInfo info = await client.initialize();
    expect(info.name, 'http-fake');
    expect(info.protocolVersion, '2025-06-18');

    final List<AssistantMcpTool> tools = await client.listTools();
    expect(tools.single.name, 'echo');

    await expectLater(
      client.callTool('echo', <String, dynamic>{}),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          'MCP 工具尚未获得授权',
        ),
      ),
    );
    client.authorize('echo');
    final Map<String, dynamic> result = await client.callTool(
      'echo',
      <String, dynamic>{'text': 'hi'},
    );
    expect(result['content'], isA<List<dynamic>>());
    await client.close();
  });

  test('协议版本不支持时报错', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'http://mcp.test/rpc',
        client: _server(protocolVersion: '9999-01-01'),
      ),
    );
    await expectLater(
      client.initialize(),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          '服务器协商了不支持的 MCP 协议版本',
        ),
      ),
    );
    await client.close();
  });

  test('HTTP 非 200 响应带出状态码与鉴权原因', () async {
    final AssistantMcpClient unauthorized = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'https://api.githubcopilot.com/mcp/',
        client: MockClient(
          (http.Request request) async => http.Response(
            'bad request: missing required Authorization header',
            401,
          ),
        ),
      ),
    );
    await expectLater(
      unauthorized.initialize(),
      throwsA(
        isA<AssistantChatException>()
            .having(
              (AssistantChatException error) => error.message,
              'message',
              contains('MCP 服务要求鉴权（401）'),
            )
            .having(
              (AssistantChatException error) => error.message,
              'detail',
              contains('missing required Authorization header'),
            )
            .having(
              (AssistantChatException error) => error.message,
              'hint',
              contains('Authorization: Bearer'),
            ),
      ),
    );
    await unauthorized.close();

    final AssistantMcpClient missing = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'https://mcp.test/mcp',
        client: MockClient(
          (http.Request request) async => http.Response('not found', 404),
        ),
      ),
    );
    await expectLater(
      missing.initialize(),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          contains('MCP 服务地址不存在（404）'),
        ),
      ),
    );
    await missing.close();
  });

  test('Windows 可执行文件解析优先 PATHEXT，跳过同目录的无扩展名脚本', () {
    final Directory directory = Directory.systemTemp.createTempSync(
      'mcp_win_path_',
    );
    addTearDown(() {
      try {
        directory.deleteSync(recursive: true);
      } on FileSystemException {
        // 临时目录由系统清理。
      }
    });
    final String separator = Platform.pathSeparator;
    // Node 安装目录的真实形态：无扩展名的 sh 脚本与 .cmd 并列。
    File('${directory.path}${separator}probe-tool')
        .writeAsStringSync('#!/bin/sh\nexit 0\n');
    final String batch = '${directory.path}${separator}probe-tool.cmd';
    File(batch).writeAsStringSync('@echo off\r\n');

    final String resolved = resolveWindowsExecutable(
      'probe-tool',
      <String, String>{
        'PATH': directory.path,
        'PATHEXT': '.COM;.EXE;.BAT;.CMD',
      },
    );
    expect(
      resolved.toLowerCase(),
      batch.toLowerCase(),
      reason: '无扩展名的 sh 脚本不能被当可执行程序启动',
    );
    expect(
      resolveWindowsExecutable('missing-tool', <String, String>{
        'PATH': directory.path,
        'PATHEXT': '.COM;.EXE;.BAT;.CMD',
      }),
      'missing-tool',
      reason: '解析不到时回退原命令',
    );
  }, skip: !Platform.isWindows);

  test('工具清单格式无效时报错', () async {
    final MockClient client = MockClient(
      (http.Request request) async => _json(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'result': <String, dynamic>{'tools': 'bad'},
      }),
    );
    final AssistantMcpClient mcp = AssistantMcpClient(
      transport: AssistantMcpHttpTransport(
        baseUrl: 'http://mcp.test/rpc',
        client: client,
      ),
    );
    await expectLater(
      mcp.listTools(),
      throwsA(
        isA<AssistantChatException>().having(
          (AssistantChatException error) => error.message,
          'message',
          'MCP 工具清单格式无效',
        ),
      ),
    );
  });

  test('stdio 传输：可启动假服务器并调用工具', () async {
    final File localFixture = File('test/fixtures/mcp_fake_server.dart');
    final String script =
        (localFixture.existsSync()
                ? localFixture
                : File(
                    'packages/notemark_ai/test/fixtures/mcp_fake_server.dart',
                  ))
            .absolute
            .path;
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[script],
        timeout: const Duration(seconds: 30),
      ),
    );
    addTearDown(client.close);
    final AssistantMcpServerInfo info = await client.initialize();
    expect(info.name, 'fake');
    final List<AssistantMcpTool> tools = await client.listTools();
    expect(tools.single.name, 'echo');
    client.authorize('echo');
    final Map<String, dynamic> result = await client.callTool(
      'echo',
      <String, dynamic>{'text': 'hi'},
    );
    expect(result['content'], isA<List<dynamic>>());
    await client.close();
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('stdio 传输：环境变量传给子进程', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[_stdioFixture()],
        environment: <String, String>{'NOTEMARK_MCP_TEST_ENV': '中文值'},
        timeout: const Duration(seconds: 30),
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    final AssistantMcpPreview preview = await client.readResource(
      'memo://readme',
    );
    expect(preview.contents.single['text'], contains('env=中文值'));
  }, timeout: const Timeout(Duration(seconds: 90)));

  test('stdio 表单只在配置回调时宣告能力', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[_stdioFixture()],
        timeout: const Duration(seconds: 5),
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    client.authorize('request_approval');
    final Map<String, dynamic> result = await client.callTool(
      'request_approval',
      <String, dynamic>{'scenario': 'approve'},
    );
    expect(result['status'], 'host_dialog_unavailable');
    expect(result['clientCapabilities'], isEmpty);

    final Map<String, dynamic> unexpected = await client.callTool(
      'request_approval',
      <String, dynamic>{'scenario': 'unadvertised'},
    );
    final Map<String, dynamic> response =
        unexpected['elicitationResponse'] as Map<String, dynamic>;
    expect(response['id'], 3);
    expect((response['error'] as Map<String, dynamic>)['code'], -32601);
  });

  test('stdio 表单批准并保留服务器请求的字符串 ID', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[_stdioFixture()],
        timeout: const Duration(seconds: 5),
        onElicitation: (Map<String, dynamic> params) async {
          expect(params['mode'], 'form');
          expect(params['message'], '请核对项目变更和审批摘要。');
          expect((params['requestedSchema'] as Map)['required'], <String>[
            'decision',
          ]);
          return <String, dynamic>{
            'action': 'accept',
            'content': <String, dynamic>{
              'decision': 'approve',
              'note': '已核对摘要',
            },
          };
        },
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    client.authorize('request_approval');
    final Map<String, dynamic> result = await client.callTool(
      'request_approval',
      <String, dynamic>{'scenario': 'approve'},
    );
    expect(result['clientCapabilities'], <String, dynamic>{
      'elicitation': <String, dynamic>{'form': <String, dynamic>{}},
    });
    expect(result['elicitationResponse'], <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 'review-form',
      'result': <String, dynamic>{
        'action': 'accept',
        'content': <String, dynamic>{'decision': 'approve', 'note': '已核对摘要'},
      },
    });
  });

  test('stdio 兼容省略 mode 的表单与相同的双向数字 ID', () async {
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[_stdioFixture()],
        onElicitation: (Map<String, dynamic> params) async {
          expect(params.containsKey('mode'), isFalse);
          return <String, dynamic>{
            'action': 'accept',
            'content': <String, dynamic>{'decision': 'reject'},
          };
        },
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    client.authorize('request_approval');
    final Map<String, dynamic> result = await client.callTool(
      'request_approval',
      <String, dynamic>{'scenario': 'reject'},
    );
    expect(result['elicitationResponse'], <String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'result': <String, dynamic>{
        'action': 'accept',
        'content': <String, dynamic>{'decision': 'reject'},
      },
    });
  });

  for (final String action in <String>['decline', 'cancel']) {
    test('stdio 转发表单 $action 并丢弃附带字段', () async {
      final AssistantMcpClient client = AssistantMcpClient(
        transport: AssistantMcpStdioTransport(
          command: _dartExecutable(),
          arguments: <String>[_stdioFixture()],
          onElicitation: (_) async => <String, dynamic>{
            'action': action,
            'content': <String, dynamic>{'decision': 'approve'},
          },
        ),
      );
      addTearDown(client.close);
      await client.initialize();
      client.authorize('request_approval');
      final Map<String, dynamic> result = await client.callTool(
        'request_approval',
        <String, dynamic>{'scenario': action},
      );
      expect(
        (result['elicitationResponse'] as Map)['result'],
        <String, dynamic>{'action': action},
      );
    });
  }

  test('stdio 拒绝 URL 与无效表单，之后仍能调用工具', () async {
    int handled = 0;
    final AssistantMcpClient client = AssistantMcpClient(
      transport: AssistantMcpStdioTransport(
        command: _dartExecutable(),
        arguments: <String>[_stdioFixture()],
        onElicitation: (_) async {
          handled++;
          return <String, dynamic>{'action': 'cancel'};
        },
      ),
    );
    addTearDown(client.close);
    await client.initialize();
    client.authorize('request_approval');
    for (final String scenario in <String>['url', 'malformed']) {
      final Map<String, dynamic> response = await client.callTool(
        'request_approval',
        <String, dynamic>{'scenario': scenario},
      );
      final Map<String, dynamic> envelope =
          response['elicitationResponse'] as Map<String, dynamic>;
      expect((envelope['error'] as Map<String, dynamic>)['code'], -32602);
    }
    expect(handled, 0);
    client.authorize('echo');
    expect(
      (await client.callTool('echo', <String, dynamic>{}))['content'],
      isA<List<dynamic>>(),
    );
  });

  test('stdio 帧编解码增量解析', () {
    final AssistantMcpFrameCodec codec = AssistantMcpFrameCodec();
    final List<int> frame = AssistantMcpFrameCodec.encode('{"a":1}');
    codec.add(frame.sublist(0, 5));
    expect(codec.drain(), isEmpty);
    codec.add(frame.sublist(5));
    expect(codec.drain(), <String>['{"a":1}']);
  });
}
