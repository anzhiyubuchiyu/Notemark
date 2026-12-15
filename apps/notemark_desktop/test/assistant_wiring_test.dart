import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _ScriptedGateway implements AssistantAgentGateway {
  _ScriptedGateway(this.onStream);

  final Stream<ChatChunk> Function(int turn, ChatRequest request) onStream;
  final List<ChatRequest> requests = <ChatRequest>[];
  int turns = 0;
  String? lastCwd;

  @override
  Stream<ChatChunk> stream(ChatRequest request) {
    turns++;
    requests.add(request);
    return onStream(turns, request);
  }

  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxTurns,
    required int maxRepeatedCalls,
    AssistantRunCancellation? cancellation,
    AssistantGoalContinuation? goalContinuation,
    Future<String?> Function(String reply)? finishCheck,
    Future<List<AssistantMessage>> Function()? prepareInject,
    Future<void> Function(AssistantMessage message)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    lastCwd = session?.cwd;
    final List<AssistantMessage> messages = <AssistantMessage>[
      ...request.messages,
      ?input,
      ...?await prepareInject?.call(),
    ];
    for (int turn = 0; turn < maxTurns; turn += 1) {
      if (cancellation?.isCancelled == true) {
        yield const AssistantRunEvent(done: true, cancelled: true);
        return;
      }
      final ChatRequest next = ChatRequest(
        model: request.model,
        messages: messages,
        systemPrompt: request.systemPrompt,
        maxTokens: request.maxTokens,
        tools: request.tools,
      );
      final List<AssistantToolCall> toolCalls = <AssistantToolCall>[];
      onModelStarted?.call();
      await for (final ChatChunk chunk in stream(next)) {
        if (chunk.error != null) {
          yield AssistantRunEvent(error: chunk.error, done: true);
          return;
        }
        if (chunk.text.isNotEmpty) {
          yield AssistantRunEvent(text: chunk.text, reasoning: chunk.reasoning);
        }
        toolCalls.addAll(chunk.toolCalls);
      }
      onModelReceived?.call();
      if (toolCalls.isEmpty) {
        yield const AssistantRunEvent(done: true);
        return;
      }
      for (final AssistantToolCall call in toolCalls) {
        String result;
        try {
          result = await executor.execute(call);
        } on Object catch (error) {
          result = '工具执行失败：$error';
        }
        yield AssistantRunEvent(
          toolName: call.name,
          toolCallId: call.id,
          toolArguments: call.argumentsJson,
          toolResult: result,
          toolStatus: '工具完成 ${call.name}',
        );
        final AssistantMessage toolMessage = AssistantMessage(
          role: AssistantRole.tool,
          content: result,
          toolCallId: call.id,
          toolName: call.name,
        );
        messages.add(toolMessage);
        await onMessage?.call(toolMessage);
      }
    }
    throw const AssistantChatException('轮次上限');
  }

  @override
  Future<void> close() async {}
}

class _FakeMcpTransport implements AssistantMcpTransport {
  final List<String> calls = <String>[];
  final Map<String, dynamic> lastArguments = <String, dynamic>{};

  @override
  Future<void> connect() async {}

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    switch (method) {
      case 'initialize':
        return <String, dynamic>{
          'protocolVersion': '2025-06-18',
          'serverInfo': <String, dynamic>{'name': 'fake', 'version': '1.0.0'},
        };
      case 'tools/list':
        return <String, dynamic>{
          'tools': <dynamic>[
            <String, dynamic>{
              'name': 'echo',
              'description': '回显参数',
              'inputSchema': <String, dynamic>{'type': 'object'},
            },
            <String, dynamic>{
              'name': 'not_authorized',
              'description': '未授权工具',
              'inputSchema': <String, dynamic>{'type': 'object'},
            },
          ],
        };
      case 'tools/call':
        calls.add((params['name'] as String?) ?? '');
        final Map<String, dynamic> arguments =
            (params['arguments'] as Map<String, dynamic>?) ??
            <String, dynamic>{};
        lastArguments
          ..clear()
          ..addAll(arguments);
        return <String, dynamic>{
          'content': <dynamic>[
            <String, dynamic>{
              'type': 'text',
              'text': 'echo:${jsonEncode(arguments)}',
            },
          ],
        };
    }
    return <String, dynamic>{};
  }

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {}

  @override
  Future<void> close() async {}
}

Stream<ChatChunk> _toolChunk(
  String id,
  String name,
  Map<String, dynamic> arguments,
) => Stream<ChatChunk>.fromIterable(<ChatChunk>[
  ChatChunk(
    toolCalls: <AssistantToolCall>[
      AssistantToolCall(
        id: id,
        name: name,
        argumentsJson: jsonEncode(arguments),
      ),
    ],
  ),
]);

Stream<ChatChunk> _textChunk(String text) => Stream<ChatChunk>.fromIterable(
  <ChatChunk>[ChatChunk(text: text), const ChatChunk(done: true)],
);

void main() {
  ({Directory root, NotemarkV2PathsImpl paths, _MemorySecureStorage storage})
  createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_wiring_',
    );
    addTearDown(() {
      try {
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      } on FileSystemException {
        // Windows 上句柄释放偶有滞后。
      }
    });
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    SqliteAssistantRepository(
      database,
    ).createConversation(id: 'c1', title: '会话', nowMs: 1);
    database.close();
    return (root: root, paths: paths, storage: _MemorySecureStorage());
  }

  test('用户配置的 MCP 服务交给 Pi 原生扩展，不进宿主工具表', () async {
    final ({
      Directory root,
      NotemarkV2PathsImpl paths,
      _MemorySecureStorage storage,
    })
    space = createSpace();
    await space.storage.write(
      'ai.mcp.servers',
      jsonEncode(<Map<String, dynamic>>[
        // 服务级开关：启用即下发该服务全部工具，无需逐项授权。
        const AssistantMcpServer(
          id: 'fake',
          name: 'Fake',
          transport: AssistantMcpTransportKind.stdio,
          command: 'fake-mcp',
          fullAccess: true,
        ).toJson(),
      ]),
    );
    final _ScriptedGateway gateway = _ScriptedGateway((
      int turn,
      ChatRequest request,
    ) {
      return _textChunk('完成');
    });
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: space.storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    service.mcpTransportFactory = (AssistantMcpServer server) =>
        _FakeMcpTransport();

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: const AiProviderConfig(
            providerId: 'custom',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'https://example.test/v1',
            model: 'test-model',
            allowWrites: true,
            mode: AssistantPermissionMode.acceptEdits,
            runtimeMemoryEnabled: false,
          ),
          history: const <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: '调用 MCP'),
          ],
        )
        .toList();

    final List<String> exposed = <String>[
      for (final AssistantTool tool in gateway.requests.first.tools) tool.name,
    ];
    // 用户配置的服务由 Pi 的 MCP 扩展注册为 `mcp__<服务>__<工具>`，
    // 不再由宿主枚举进工具表。
    expect(
      exposed.where((String name) => name.startsWith('mcp.')),
      isEmpty,
      reason: '宿主不应再为自定义服务枚举工具',
    );
  });

  test('未启用的 MCP 服务不注入工具，并在提示词里说明原因', () async {
    final ({
      Directory root,
      NotemarkV2PathsImpl paths,
      _MemorySecureStorage storage,
    })
    space = createSpace();
    await space.storage.write(
      'ai.mcp.servers',
      jsonEncode(<Map<String, dynamic>>[
        const AssistantMcpServer(
          id: 'off',
          name: '停用的服务',
          transport: AssistantMcpTransportKind.stdio,
          command: 'fake-mcp',
          fullAccess: false,
        ).toJson(),
      ]),
    );
    final _ScriptedGateway gateway = _ScriptedGateway(
      (int turn, ChatRequest request) => _textChunk('完成'),
    );
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: space.storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;
    service.mcpTransportFactory = (AssistantMcpServer server) =>
        _FakeMcpTransport();

    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: const AiProviderConfig(
            providerId: 'custom',
            protocol: AiProtocol.chatCompletions,
            baseUrl: 'https://example.test/v1',
            model: 'test-model',
            runtimeMemoryEnabled: false,
          ),
          history: const <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: '看有什么 MCP'),
          ],
        )
        .toList();

    final ChatRequest request = gateway.requests.first;
    expect(
      request.tools.map((AssistantTool tool) => tool.name),
      isNot(contains('mcp.off__echo')),
      reason: '停用的服务不下发任何工具',
    );
    expect(
      request.systemPrompt,
      contains('停用的服务：未启用'),
      reason: '模型要能知道这个服务存在但被停用，而不是凭空消失',
    );
  });

  test('主链路按配置限制回合数', () async {
    final ({
      Directory root,
      NotemarkV2PathsImpl paths,
      _MemorySecureStorage storage,
    })
    space = createSpace();
    final _ScriptedGateway gateway = _ScriptedGateway(
      (int turn, ChatRequest request) => _toolChunk(
        't$turn',
        'read_library_items',
        <String, dynamic>{'limit': turn},
      ),
    );
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: space.storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;

    Object? failure;
    try {
      await service
          .streamReply(
            spaceId: 's1',
            conversationId: 'c1',
            config: const AiProviderConfig(
              providerId: 'custom',
              protocol: AiProtocol.chatCompletions,
              baseUrl: 'https://example.test/v1',
              model: 'test-model',
              maxTurns: 2,
            ),
            history: const <AssistantMessage>[
              AssistantMessage(role: AssistantRole.user, content: '一直调用工具'),
            ],
          )
          .toList();
    } catch (error) {
      failure = error;
    }
    expect(failure, isA<AssistantChatException>());
    expect('$failure', contains('轮次上限'));
    expect(gateway.turns, 2);
  });

  test('子代理按配置限制回合数', () async {
    final ({
      Directory root,
      NotemarkV2PathsImpl paths,
      _MemorySecureStorage storage,
    })
    space = createSpace();
    final _ScriptedGateway gateway = _ScriptedGateway(
      (int turn, ChatRequest request) => _toolChunk(
        't$turn',
        'read_library_items',
        <String, dynamic>{'limit': turn},
      ),
    );
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: space.storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => gateway;

    final AssistantSubAgentResult result = await service.runSubAgent(
      spaceId: 's1',
      conversationId: 'c1',
      config: const AiProviderConfig(
        providerId: 'custom',
        protocol: AiProtocol.chatCompletions,
        baseUrl: 'https://example.test/v1',
        model: 'test-model',
        maxTurns: 2,
      ),
      task: '一直调用工具',
      allowedTools: <String>{'read_library_items'},
    );

    expect(result.error, contains('轮次上限'));
    expect(result.toolCalls, 2);
  });

  test('自定义工作目录传入 Pi 会话，未配置时回退空间附件', () async {
    final ({
      Directory root,
      NotemarkV2PathsImpl paths,
      _MemorySecureStorage storage,
    })
    space = createSpace();
    final Directory custom = Directory(p.join(space.root.path, 'agent-work'))
      ..createSync(recursive: true);
    const AiProviderConfig base = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test-model',
    );
    final _ScriptedGateway customGateway = _ScriptedGateway(
      (int turn, ChatRequest request) => _textChunk('完成'),
    );
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: space.storage,
    );
    service.gatewayFactory = (AiProviderConfig config) => customGateway;
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: base.copyWith(workspaceDirectory: custom.path),
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: 'hi'),
          ],
        )
        .toList();
    expect(customGateway.lastCwd, custom.path);

    final _ScriptedGateway defaultGateway = _ScriptedGateway(
      (int turn, ChatRequest request) => _textChunk('完成'),
    );
    service.gatewayFactory = (AiProviderConfig config) => defaultGateway;
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: base,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: 'hi'),
          ],
        )
        .toList();
    expect(
      defaultGateway.lastCwd,
      p.join(p.dirname(space.paths.databaseFile('s1')), 'attachments'),
    );
  });
}
