import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// 子代理白名单：父代理工具集的子集（剔除可再派发工具），不写父会话。
void main() {
  AssistantSubAgentRuntime runtimeFor(
    AssistantChatGateway gateway,
    AssistantToolExecutor executor, {
    Set<String> parentTools = const <String>{'lookup', 'write_note'},
    AssistantSubAgentRegistry? registry,
  }) => AssistantSubAgentRuntime(
    parentGateway: gateway,
    parentToolNames: parentTools,
    parentExecutor: executor,
    registry: registry,
  );

  test('白名单是父代理工具集的子集，且剔除可再派发/建团队工具', () {
    final AssistantSubAgentRuntime runtime = runtimeFor(
      _FakeGateway(),
      _RecordingExecutor(),
    );
    expect(
      runtime.whitelistFor(<String>{
        'lookup',
        'write_note',
        'read_documents',
        'sub_agent',
        'team.create_team',
        'team.snapshot',
        'mcp.call_tool',
      }),
      <String>{'lookup', 'write_note'},
    );
  });

  test('子代理只执行白名单内工具', () async {
    final _RecordingExecutor executor = _RecordingExecutor();
    final AssistantSubAgentResult result =
        await runtimeFor(_FakeGateway(), executor).run(
          const AssistantSubAgentSpec(
            id: 's1',
            task: '读取文档',
            model: 'fixture',
            allowedTools: <String>{'lookup', 'write_note'},
            tools: <AssistantTool>[
              AssistantTool(
                name: 'lookup',
                description: 'd',
                parameters: <String, dynamic>{},
              ),
              AssistantTool(
                name: 'write_note',
                description: 'd',
                parameters: <String, dynamic>{},
              ),
            ],
          ),
          session: const AssistantPiSessionRef(
            conversationId: 'parent--sub--s1',
            agentDir: 'agent',
          ),
        );
    expect(result.error, isNull);
    expect(result.text, contains('answer'));
    expect(executor.calls.map((AssistantToolCall call) => call.name), <String>[
      'lookup',
    ]);
  });

  test('父工具集外的工具不会进入子代理请求工具集', () {
    final AssistantSubAgentRuntime runtime = runtimeFor(
      _FakeGateway(),
      _RecordingExecutor(),
      parentTools: const <String>{'lookup'},
    );
    expect(runtime.whitelistFor(<String>{'write_note'}), isEmpty);
  });

  test('递归派发与团队工具即使父代理可用也不传给子代理', () {
    final AssistantSubAgentRuntime runtime = runtimeFor(
      _FakeGateway(),
      _RecordingExecutor(),
      parentTools: const <String>{
        'lookup',
        'sub_agent',
        'interrupt_agent',
        'team.snapshot',
        'team.create_team',
      },
    );
    expect(
      runtime.whitelistFor(<String>{
        'lookup',
        'sub_agent',
        'interrupt_agent',
        'team.snapshot',
        'team.create_team',
      }),
      <String>{'lookup'},
    );
  });

  test('后台任务与终端都不传给子代理：它们的归属是发起会话', () {
    final AssistantSubAgentRuntime runtime = runtimeFor(
      _FakeGateway(),
      _RecordingExecutor(),
      parentTools: const <String>{
        'lookup',
        'job_start',
        'job_output',
        'job_kill',
        'job_list',
        'terminal_open',
        'terminal_read',
        'remote_file',
      },
    );
    expect(
      runtime.whitelistFor(<String>{
        'lookup',
        'job_start',
        'job_output',
        'job_kill',
        'job_list',
        'terminal_open',
        'terminal_read',
        'remote_file',
      }),
      <String>{'lookup'},
      reason: '子代理会话不在界面里：它启动的任务通知只会落到父会话',
    );
  });

  test('子任务使用独立会话，不与父会话共享', () async {
    final _RecordingExecutor executor = _RecordingExecutor();
    final _FakeGateway gateway = _FakeGateway();
    await runtimeFor(gateway, executor).run(
      const AssistantSubAgentSpec(
        id: 's2',
        task: '独立子任务',
        model: 'fixture',
        allowedTools: <String>{'lookup'},
        tools: <AssistantTool>[
          AssistantTool(
            name: 'lookup',
            description: 'd',
            parameters: <String, dynamic>{},
          ),
        ],
      ),
      session: const AssistantPiSessionRef(
        conversationId: 'parent--sub--s2',
        agentDir: 'agent',
      ),
    );
    // 子任务使用传入的独立会话；夹具仅调用白名单内的 lookup。
    expect(gateway.conversationIds, <String>['parent--sub--s2']);
    expect(executor.calls.map((AssistantToolCall call) => call.name), <String>[
      'lookup',
    ]);
  });

  test('重复调用保护提前收尾不算失败，结论照常交付', () async {
    final AssistantSubAgentResult result =
        await runtimeFor(_StoppedGateway(), _RecordingExecutor()).run(
          const AssistantSubAgentSpec(
            id: 's3',
            task: '跑到保护触发',
            model: 'fixture',
            allowedTools: <String>{'lookup'},
            tools: <AssistantTool>[
              AssistantTool(
                name: 'lookup',
                description: 'd',
                parameters: <String, dynamic>{},
              ),
            ],
          ),
          session: const AssistantPiSessionRef(
            conversationId: 'parent--sub--s3',
            agentDir: 'agent',
          ),
        );
    expect(result.error, isNull, reason: '保护性截断不是运行失败');
    expect(result.cancelled, isFalse);
    expect(result.stopReason, contains('重复调用保护'));
    expect(result.text, contains('结论'));
  });

  test('常驻成员换轮后忽略旧网关的消息、工具、模型接收和注入回调', () async {
    final registry = AssistantSubAgentRegistry();
    addTearDown(registry.dispose);
    void start() => registry.registerStart(
      'm',
      conversationId: 'c',
      kind: AssistantSubAgentKind.team,
    );
    start();
    final first = registry.runIdOf('m')!;
    final gateway = _StoppedGateway();
    final executor = _RecordingExecutor();
    final saved = <AssistantMessage>[];
    int received = 0;
    final result = await runtimeFor(gateway, executor, registry: registry).run(
      const AssistantSubAgentSpec(
        id: 'm',
        task: '核对',
        model: 'fixture',
        teamMember: true,
        allowedTools: {'lookup'},
        tools: [
          AssistantTool(name: 'lookup', description: 'd', parameters: {}),
        ],
      ),
      session: const AssistantPiSessionRef(
        conversationId: 'member',
        agentDir: 'agent',
      ),
      onMessage: (message) async => saved.add(message),
      onModelReceived: () => received++,
    );
    registry.registerResult(result);
    start();
    final second = registry.runIdOf('m')!;
    final savedCount = saved.length;
    final receivedCount = received;
    registry.sendMessage('m', '本轮补充');
    await gateway.lateCallbacks();
    expect(registry.runHistory(second), isEmpty);
    expect(registry.runInfo(second)!['status'], 'queued');
    expect(registry.pendingMessageIds('m'), hasLength(1));
    expect(registry.runText(first), '结论');
    expect(saved, hasLength(savedCount));
    expect(received, receivedCount);
    expect(executor.calls, isEmpty);
  });

  test('提前收尾原因随结果进入注册表，活动快照也可读', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s4', conversationId: 'conv', agentName: 'stopper');
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 's4',
        text: '结论',
        toolCalls: 1,
        cancelled: false,
        stopReason: '重复调用保护已阻止执行。',
      ),
    );
    final Map<String, dynamic> activity = registry.activity('s4');
    expect(activity['finished'], isTrue);
    expect(activity['error'], isNull);
    expect(activity['stopReason'], contains('重复调用保护'));
  });
}

/// 提前收尾的假网关：写出结论后以重复调用保护结束，不产生 error。
class _StoppedGateway implements AssistantAgentGateway {
  late Future<void> Function() lateCallbacks;
  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      Stream<ChatChunk>.fromIterable(<ChatChunk>[
        const ChatChunk(text: '结论', done: true),
      ]);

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
    Future<void> Function(AssistantMessage)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    lateCallbacks = () async {
      await prepareInject?.call();
      onModelStarted?.call();
      onModelReceived?.call();
      await onMessage?.call(
        const AssistantMessage(role: AssistantRole.assistant, content: '迟到的消息'),
      );
      await expectLater(
        executor.execute(
          AssistantToolCall(id: 'late', name: 'lookup', argumentsJson: '{}'),
        ),
        throwsA(isA<AssistantChatException>()),
      );
    };
    onModelStarted?.call();
    yield const AssistantRunEvent(text: '结论');
    onModelReceived?.call();
    // 保护性截断：带结束原因，但不是运行错误。
    yield const AssistantRunEvent(
      done: true,
      stopKind: 'repeat-guard',
      stopReason: '重复调用保护已阻止执行。',
    );
  }

  @override
  Future<void> close() async {}
}

/// 两轮假网关：首轮请求 lookup 工具，次轮回复 answer。
class _FakeGateway implements AssistantAgentGateway {
  final List<String> conversationIds = <String>[];
  var _turn = 0;

  @override
  Stream<ChatChunk> stream(ChatRequest request) {
    _turn++;
    if (_turn == 1) {
      return Stream<ChatChunk>.fromIterable(<ChatChunk>[
        ChatChunk(
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(id: 'c1', name: 'lookup', argumentsJson: '{}'),
          ],
        ),
      ]);
    }
    return Stream<ChatChunk>.fromIterable(<ChatChunk>[
      const ChatChunk(text: 'answer', done: true),
    ]);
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
    Future<void> Function(AssistantMessage)? onMessage,
    void Function()? onModelStarted,
    void Function()? onModelReceived,
    AssistantPiSessionRef? session,
    AssistantMessage? input,
    AiProviderConfig? requestConfig,
  }) async* {
    if (session != null) conversationIds.add(session.conversationId);
    final List<AssistantMessage> messages = <AssistantMessage>[
      ...request.messages,
      ?input,
      ...?await prepareInject?.call(),
    ];
    for (var turn = 0; turn < maxTurns; turn++) {
      onModelStarted?.call();
      final List<AssistantToolCall> calls = <AssistantToolCall>[];
      await for (final ChatChunk chunk in stream(request)) {
        if (chunk.text.isNotEmpty) yield AssistantRunEvent(text: chunk.text);
        calls.addAll(chunk.toolCalls);
        if (chunk.done) break;
      }
      onModelReceived?.call();
      if (calls.isEmpty) {
        yield const AssistantRunEvent(done: true);
        return;
      }
      for (final AssistantToolCall call in calls) {
        final String result = await executor.execute(call);
        yield AssistantRunEvent(
          toolName: call.name,
          toolCallId: call.id,
          toolResult: result,
          toolStatus: '工具完成 ${call.name}',
        );
        messages.add(
          AssistantMessage(
            role: AssistantRole.tool,
            content: result,
            toolCallId: call.id,
            toolName: call.name,
          ),
        );
        await onMessage?.call(messages.last);
      }
    }
  }

  @override
  Future<void> close() async {}
}

class _RecordingExecutor implements AssistantToolExecutor {
  final List<AssistantToolCall> calls = <AssistantToolCall>[];

  @override
  Future<String> execute(AssistantToolCall call) async {
    calls.add(call);
    return 'tool-ok';
  }
}
