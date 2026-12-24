import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 父轮次可挂起的 fake；子代理轮次（系统提示词为子代理专用文案）直接给结论。
class _NoticeGateway implements AssistantAgentGateway {
  final Completer<void> parentStarted = Completer<void>();
  final Completer<void> parentPrepareDone = Completer<void>();
  final List<List<AssistantMessage>> injections = <List<AssistantMessage>>[];
  int prepareCallsBeforeAck = 1;
  final List<AssistantMessage> childSteps = [];
  Future<void> Function()? report;
  Completer<void>? _releaseParent;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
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
    if (request.systemPrompt.contains('collaboration tree root is "lead"')) {
      await report?.call();
      for (final step in childSteps) {
        await onMessage?.call(step);
      }
      yield const AssistantRunEvent(text: '子代理结论：改动已完成', done: true);
      return;
    }
    if (!parentStarted.isCompleted) parentStarted.complete();
    _releaseParent ??= Completer<void>();
    await _releaseParent!.future;
    for (int index = 0; index < prepareCallsBeforeAck; index++) {
      injections.add(await prepareInject?.call() ?? const <AssistantMessage>[]);
    }
    if (!parentPrepareDone.isCompleted) parentPrepareDone.complete();
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '第1轮完成', done: true);
  }

  void releaseParent() {
    if (_releaseParent != null && !_releaseParent!.isCompleted) {
      _releaseParent!.complete();
    }
  }

  @override
  Future<void> close() async {}
}

/// 立即响应的 fake：子代理轮次直接给结论，父轮直接结束并记录，用于验证空闲唤醒。
class _AutoWakeGateway implements AssistantAgentGateway {
  final List<ChatRequest> parentRequests = <ChatRequest>[];
  Future<void> Function()? report;
  final List<AssistantMessage?> inputs = <AssistantMessage?>[];

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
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
    if (request.systemPrompt.contains('collaboration tree root is "lead"')) {
      await report?.call();
      yield const AssistantRunEvent(text: '子代理结论：改动已完成', done: true);
      return;
    }
    parentRequests.add(request);
    inputs.add(input);
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '父轮完成', done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  const String spaceId = 's1';
  const String conversationId = 'c1';
  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test',
    runtimeMemoryEnabled: false,
  );

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late AssistantService service;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_agent_notice_');
    paths = NotemarkV2PathsImpl(root.path);
    service = AssistantService(paths: paths, secureStorage: _Storage());
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    await SqliteAssistantRepository(database)
        .createConversation(id: conversationId, title: '会话1', nowMs: 1);
    database.close();
  });

  tearDown(() {
    service.dispose();
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<List<AssistantMessage>> loadMessages() async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    try {
      return await SqliteAssistantRepository(database)
          .listMessages(conversationId);
    } finally {
      database.close();
    }
  }

  /// 启动一轮挂住的父会话 run；调用方先等 [gateway.parentStarted]，再 release。
  Future<List<ChatChunk>> startHeldTurn(_NoticeGateway gateway) {
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    return service
        .streamReply(
          spaceId: spaceId,
          conversationId: conversationId,
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '原始请求'),
          ],
        )
        .toList();
  }

  String joinContents(List<AssistantMessage> messages) =>
      messages.map((AssistantMessage m) => m.content).join('\n');

  test('子代理给根发消息：运行中排队注入，不占待发送区也不写引导留痕', () async {
    final _NoticeGateway gateway = _NoticeGateway();
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.parentStarted.future;

    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-msg',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '补充一条约束',
    );

    // 不是用户输入：待发送区保持为空，用户也无从取消它。
    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    expect(service.pendingCount(spaceId, conversationId), 0);

    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.where((AssistantMessage m) => m.isSteer), isEmpty);
    final AssistantMessage notice = stored.singleWhere(
      (AssistantMessage m) => m.isAgentNotice,
    );
    expect(notice.role, AssistantRole.system);
    expect(notice.agentName, 'sub-msg');
    // 来源由卡片抬头标注，正文只保留内容本身。
    expect(notice.content, '补充一条约束');

    // 一次性注入，第二次取为空。
    final List<AssistantMessage> first = await service.prepareInjectionForTest(
      spaceId: spaceId,
      conversationId: conversationId,
    );
    expect(first, hasLength(1));
    expect(first.single.content, contains('[Agent Message | From sub-msg]'));
    expect(first.single.content, contains('补充一条约束'));
    expect(first.single.content, isNot(contains('发来消息')));
    final List<AssistantMessage> second = await service.prepareInjectionForTest(
      spaceId: spaceId,
      conversationId: conversationId,
    );
    expect(second, isEmpty);

    gateway.releaseParent();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 注入过程本身不产生引导留痕。
    final List<AssistantMessage> after = await loadMessages();
    expect(after.where((AssistantMessage m) => m.isSteer), isEmpty);
    expect(after.where((AssistantMessage m) => m.isAgentNotice), hasLength(1));
  });

  test('代理消息在模型确认收到前保留，供应商重试仍会再次注入', () async {
    final _NoticeGateway gateway = _NoticeGateway()..prepareCallsBeforeAck = 2;
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.parentStarted.future;

    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-retry',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '重试后仍需看到的约束',
    );

    gateway.releaseParent();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    expect(gateway.injections, hasLength(2));
    for (final List<AssistantMessage> injection in gateway.injections) {
      expect(joinContents(injection), contains('重试后仍需看到的约束'));
    }
    expect(
      await service.prepareInjectionForTest(
        spaceId: spaceId,
        conversationId: conversationId,
      ),
      isEmpty,
      reason: '模型确认收到后同一批代理消息不再注入',
    );
  });

  test('子代理给根发消息：父会话空闲时只留痕，不排队也不主动开新一轮', () async {
    final _NoticeGateway gateway = _NoticeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-idle',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '空闲时送达',
    );

    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.where((AssistantMessage m) => m.isSteer), isEmpty);
    expect(
      stored.singleWhere((AssistantMessage m) => m.isAgentNotice).content,
      '空闲时送达',
    );
    // 空闲：不排队等注入，也没有被唤醒的新轮次（唤醒只属于结算通知）。
    expect(gateway.injections, isEmpty);
    final List<AssistantMessage> inject = await service.prepareInjectionForTest(
      spaceId: spaceId,
      conversationId: conversationId,
    );
    expect(inject, isEmpty);
  });

  test('子代理结束通知：走代理消息通道，文案中文且不产生待发送项', () async {
    final _NoticeGateway gateway = _NoticeGateway();
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.parentStarted.future;

    final AssistantSubAgentResult result = await service.runSubAgent(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      task: '复核改动',
      allowedTools: const <String>{},
      agentName: 'noticer',
    );
    expect(result.text, contains('子代理结论'));
    // 完成通知是 unawaited 发出的：让出一次事件循环等它落进队列。
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    final List<AssistantMessage> injected = await service
        .prepareInjectionForTest(
          spaceId: spaceId,
          conversationId: conversationId,
        );
    final String text = joinContents(injected);
    expect(text, contains('[Agent Message | From noticer]'));
    expect(text, contains('[Sub-agent Finished] noticer: completed'));
    expect(text, contains('子代理结论：改动已完成'));
    // 完成通知同时落一条代理消息留痕，界面上能直接看到子代理已回来；
    // 它以 system 角色入库，模型仍只经注入收到一次。
    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.where((AssistantMessage m) => m.isSteer), isEmpty);
    final AssistantMessage notice = stored.singleWhere(
      (AssistantMessage m) => m.isAgentNotice,
    );
    expect(notice.role, AssistantRole.system);
    expect(notice.agentName, 'noticer');
    expect(notice.content, contains('[Sub-agent Finished] noticer: completed'));
    expect(notice.content, contains('子代理结论：改动已完成'));

    gateway.releaseParent();
    await run;
    await service.waitForIdle(spaceId, conversationId);
  });

  test('子代理主动汇报后结尾重复同一结论，忙碌父轮只收到一份', () async {
    final gateway = _NoticeGateway()
      ..report = () async {
        await service.deliverAgentMessage(
          spaceId: spaceId,
          conversationId: conversationId,
          senderId: 'focus',
          targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
          text: '子代理结论：改动已完成',
        );
      };
    final run = startHeldTurn(gateway);
    await gateway.parentStarted.future;
    await service.runSubAgent(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      task: '复核',
      runId: 'focus',
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      allowedTools: const {},
      agentName: 'focus-chain',
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gateway.releaseParent();
    await run;
    final notices = (await loadMessages()).where((m) => m.isAgentNotice);
    expect(notices, hasLength(1));
    final reports = gateway.injections.single.where(
      (m) => m.content.contains('改动已完成'),
    );
    expect(reports, hasLength(1));
    expect(reports.single.content, contains('focus-chain'));
  });

  test('结论只转发最后的答复，保留主动汇报之外的新增信息', () async {
    final gateway = _NoticeGateway();
    gateway.childSteps.addAll(const [
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '检查过程',
        toolCalls: [
          AssistantToolCall(id: 'x', name: 'read', argumentsJson: '{}'),
        ],
      ),
      AssistantMessage(
        role: AssistantRole.tool,
        content: '工具结果',
        toolCallId: 'x',
      ),
      AssistantMessage(
        role: AssistantRole.assistant,
        content: '焦点检查通过，附加验证也通过',
      ),
    ]);
    gateway.report = () async {
      await service.deliverAgentMessage(
        spaceId: spaceId,
        conversationId: conversationId,
        senderId: 'verify',
        targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
        text: '焦点检查通过',
      );
    };
    final run = startHeldTurn(gateway);
    await gateway.parentStarted.future;
    final result = await service.runSubAgent(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      task: '复核',
      runId: 'verify',
      allowedTools: const {},
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      agentName: 'verify',
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    gateway.releaseParent();
    await run;
    final notices = (await loadMessages()).where((m) => m.isAgentNotice);
    expect(notices, hasLength(2));
    expect(result.text, contains('检查过程'));
    expect(notices.last.content, contains('附加验证也通过'));
    expect(joinContents(gateway.injections.single), isNot(contains('检查过程')));
  });

  test('空闲时主动报告和结论相同，只显示一次且父轮仍收到结论', () async {
    final gateway = _AutoWakeGateway()
      ..report = () async {
        await service.deliverAgentMessage(
          spaceId: spaceId,
          conversationId: conversationId,
          senderId: 'idle',
          targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
          text: '子代理结论：改动已完成',
        );
      };
    service.gatewayFactory = (_) => gateway;
    await service.saveConfig(config);
    await service.runSubAgent(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      task: '复核',
      runId: 'idle',
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      allowedTools: const {},
      agentName: 'focus-chain',
    );
    for (int i = 0; i < 100 && gateway.inputs.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(gateway.inputs.single?.content, contains('改动已完成'));
    expect((await loadMessages()).where((m) => m.isAgentNotice), hasLength(1));
  });

  test('子代理完成时父会话空闲：完成通知作为下一步输入自动唤醒一轮', () async {
    final _AutoWakeGateway gateway = _AutoWakeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    await service.saveConfig(config);

    final AssistantSubAgentResult result = await service.runSubAgent(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      task: '复核改动',
      allowedTools: const <String>{},
      agentName: 'settler',
    );
    expect(result.text, contains('子代理结论'));

    // 结算通知是 unawaited 发出的：等空闲父会话被唤醒的那一轮请求出现。
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (gateway.parentRequests.isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(gateway.parentRequests, isNotEmpty, reason: '父会话空闲时，子代理完成应唤醒新一轮');

    // 唤醒轮把子代理完成通知作为该轮输入送达模型。
    expect(gateway.inputs.first?.content, contains('[Sub-agent Finished] settler: completed'));

    // 完成通知作为新一轮输入落库为系统通知留痕。
    final List<AssistantMessage> stored = await loadMessages();
    expect(
      stored.where(
        (AssistantMessage m) =>
            m.isAgentNotice && m.content.contains('[Sub-agent Finished] settler: completed'),
      ),
      isNotEmpty,
    );

    await service.waitForIdle(spaceId, conversationId);
  });

  test('wait_agent：默认等到汇报或结束，返回体不带任务全文与正文', () async {
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      spaceId,
    );
    registry.registerStart(
      'wait-target',
      conversationId: conversationId,
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      agentName: 'target',
      task: '带一段长任务描述${'x' * 400}',
    );

    // 未结束：report 等到超时，返回当前快照。
    final Map<String, dynamic> running = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['wait-target'],
          'timeout_ms': 60,
        },
      ),
    ) as Map<String, dynamic>;
    expect(running['timed_out'], isTrue);
    expect(running['until'], 'report');
    final Map<String, dynamic> runningAgent =
        (running['runs'] as List<dynamic>).single as Map<String, dynamic>;
    expect(runningAgent['finished'], isFalse);
    expect(runningAgent.containsKey('task'), isFalse);
    expect(runningAgent.containsKey('text'), isFalse);
    expect(runningAgent['name'], 'target');

    // 结束：立即返回，仍然不带任务全文。
    registry.registerResult(
      AssistantSubAgentResult(
        id: 'wait-target',
        text: '结论正文',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    final Map<String, dynamic> settled = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['wait-target'],
          'timeout_ms': 5000,
        },
      ),
    ) as Map<String, dynamic>;
    expect(settled['timed_out'], isFalse);
    final Map<String, dynamic> settledAgent =
        (settled['runs'] as List<dynamic>).single as Map<String, dynamic>;
    expect(settledAgent['finished'], isTrue);
    expect(settledAgent['tool_calls'], 0);
    expect(settledAgent.containsKey('text'), isFalse);
    expect(jsonEncode(settledAgent), isNot(contains('带一段长任务描述')));
  });

  test('wait_agent：progress 有进展即返回', () async {
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      spaceId,
    );
    registry.registerStart(
      'progress-target',
      conversationId: conversationId,
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      agentName: 'progresser',
      task: '长任务',
    );

    // 目标仍在运行，但期间发生了一次状态变化：progress 立即返回。
    unawaited(
      Future<void>.delayed(const Duration(milliseconds: 30), () {
        registry.recordEvent(
          'progress-target',
          const AssistantRunEvent(toolStatus: '工具开始 bash'),
        );
      }),
    );
    final Map<String, dynamic> progressed = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['progress-target'],
          'timeout_ms': 5000,
          'until': 'progress',
        },
      ),
    ) as Map<String, dynamic>;
    expect(progressed['timed_out'], isFalse);
    expect(progressed['until'], 'progress');
    final Map<String, dynamic> progressedAgent =
        (progressed['runs'] as List<dynamic>).single as Map<String, dynamic>;
    expect(progressedAgent['finished'], isFalse);
  });

  test('wait_agent：按运行标识返回名称与状态', () async {
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      spaceId,
    );
    final String rootId = AssistantSubAgentRegistry.rootIdFor(conversationId);
    registry.registerStart(
      'by-name',
      conversationId: conversationId,
      parentId: rootId,
      agentName: 'reviewer',
      task: '按名称等待',
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'by-name',
        text: '已完成',
        toolCalls: 1,
        cancelled: false,
      ),
    );

    final Map<String, dynamic> byName = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['by-name'],
          'timeout_ms': 200,
        },
      ),
    ) as Map<String, dynamic>;
    expect(byName['ok'], isTrue);
    expect(byName['timed_out'], isFalse);
    final Map<String, dynamic> agent =
        (byName['runs'] as List<dynamic>).single as Map<String, dynamic>;
    expect(agent['run_id'], 'by-name');
    expect(agent['name'], 'reviewer');
    expect(agent['finished'], isTrue);
  });

  test('wait_agent 按运行等待时，目标交棒立即返回且忽略其他会话', () async {
    final registry = service.subAgentRegistryFor(spaceId);
    registry.registerStart(
      'run-1',
      conversationId: conversationId,
      parentId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      agentName: 'focus-chain',
    );
    final pending = waitForAgentRuns(
      service.subAgentRegistryFor(spaceId),
      conversationId,
      {
        'run_ids': ['run-1'],
        'timeout_ms': 500,
      },
    );
    registry.registerStart('run-2', conversationId: 'other');
    registry.markAwaitingParent('run-1');
    final result = jsonDecode(await pending) as Map<String, dynamic>;
    expect(result['timed_out'], isFalse);
  });

  test('wait_agent 等任意代理时不被已结束的历史记录反复唤醒', () async {
    final registry = service.subAgentRegistryFor(spaceId);
    registry.registerStart('old', conversationId: conversationId);
    registry.registerResult(
      AssistantSubAgentResult(
        id: 'old',
        text: '结束',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    registry.registerStart('running', conversationId: conversationId);
    Future<Map<String, dynamic>> poll() async => jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {'timeout_ms': 0},
      ),
    ) as Map<String, dynamic>;
    expect((await poll())['timed_out'], isTrue);
    registry.markAwaitingParent('running');
    expect((await poll())['timed_out'], isFalse);
    expect((await poll())['timed_out'], isTrue);
    registry.registerResult(
      AssistantSubAgentResult(
        id: 'running',
        text: '结束',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    expect((await poll())['timed_out'], isFalse);
  });

  test('wait_agent：未知运行直接报错，不空等到超时', () async {
    final Map<String, dynamic> unknown = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['no-such-agent'],
          'timeout_ms': 5000,
        },
      ),
    ) as Map<String, dynamic>;
    expect(unknown['ok'], isFalse);
    expect(unknown['code'], 'unknown_run');
    expect(unknown['retriable'], isFalse);
  });

  test('wait_agent：子代理给根发消息即视为已交棒，report 提前返回', () async {
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      spaceId,
    );
    final String rootId = AssistantSubAgentRegistry.rootIdFor(conversationId);
    registry.registerStart(
      'handoff',
      conversationId: conversationId,
      parentId: rootId,
      agentName: 'handoff',
      task: '交棒任务',
    );

    unawaited(
      Future<void>.delayed(
        const Duration(milliseconds: 30),
        () => service.deliverAgentMessage(
          spaceId: spaceId,
          conversationId: conversationId,
          senderId: 'handoff',
          targetId: rootId,
          text: '结果已就绪',
        ),
      ),
    );
    final Map<String, dynamic> settled = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['handoff'],
          'timeout_ms': 5000,
        },
      ),
    ) as Map<String, dynamic>;
    expect(settled['timed_out'], isFalse);
    final Map<String, dynamic> agent =
        (settled['runs'] as List<dynamic>).single as Map<String, dynamic>;
    // 运行本身没结束，但已经把消息送到根，等待即可返回。
    expect(agent['finished'], isFalse);
    final next = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['handoff'],
          'timeout_ms': 0,
        },
      ),
    ) as Map<String, dynamic>;
    expect(next['timed_out'], isTrue, reason: '同一条汇报只能唤醒一次等待');
    expect(agent['awaiting_parent'], isTrue);
    Future<void> report(String text) async {
      await service.deliverAgentMessage(
        spaceId: spaceId,
        conversationId: conversationId,
        senderId: 'handoff',
        targetId: rootId,
        text: text,
      );
    }

    await report('结果已就绪');
    expect(
      registry.status('handoff')['awaitingParent'],
      isFalse,
      reason: '已被去重的重报不能产生新的等待信号',
    );
    await report('需要确认下一步');
    final again = jsonDecode(
      await waitForAgentRuns(
        service.subAgentRegistryFor(spaceId),
        conversationId,
        {
          'run_ids': ['handoff'],
          'timeout_ms': 0,
        },
      ),
    ) as Map<String, dynamic>;
    expect(again['timed_out'], isFalse, reason: '新汇报仍须唤醒');
  });

  test('运行快照不回传任务全文，正文默认截断', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart(
        'preview-target',
        conversationId: conversationId,
        agentName: 'previewer',
        task: '任务描述${'x' * 300}',
      );
    final Map<String, dynamic> activity = registry.activity('preview-target');
    expect(activity.containsKey('task'), isFalse);
    final String preview = activity['taskPreview'] as String;
    expect(preview.runes.length, lessThanOrEqualTo(121));
    expect(preview, contains('任务描述'));
    // 子代理只有名字段时，name 取到有值可用的名字。
    expect(activity['name'], 'previewer');
  });

  test('同一来源重复送来同一段内容只投递一次', () async {
    final _NoticeGateway gateway = _NoticeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    // 子代理被追加消息唤醒后常把上一轮结论原样再报一遍。
    for (int i = 0; i < 3; i++) {
      await service.deliverAgentMessage(
        spaceId: spaceId,
        conversationId: conversationId,
        senderId: 'sub-dup',
        targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
        text: '改动已完成，测试全通过',
      );
    }
    final List<AssistantMessage> stored = await loadMessages();
    expect(
      stored.where((AssistantMessage m) => m.isAgentNotice),
      hasLength(1),
      reason: '去重窗口内同一段内容只留一条代理消息',
    );

    // 不同来源或不同内容是新的投递，不能被去重吞掉。
    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-dup',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '另有一条新约束',
    );
    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-other',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '改动已完成，测试全通过',
    );
    final List<AssistantMessage> after = await loadMessages();
    expect(after.where((AssistantMessage m) => m.isAgentNotice), hasLength(3));
  });

  test('代理消息落库只产生一次消息变化通知', () async {
    final List<String> changes = <String>[];
    final StreamSubscription<String> subscription = service.messageChanges
        .listen(changes.add);
    addTearDown(subscription.cancel);

    await service.postAgentNotice(
      spaceId: spaceId,
      conversationId: conversationId,
      agentName: 'sub-notify',
      text: '只通知一次',
    );
    await Future<void>.delayed(Duration.zero);

    expect(changes, <String>[spaceId]);
  });

  test('代理消息不能投递到其他会话的子代理', () async {
    const String otherConversation = 'other-conversation';
    final String otherRoot = AssistantSubAgentRegistry.rootIdFor(
      otherConversation,
    );
    service
        .subAgentRegistryFor(spaceId)
        .registerStart(
          'foreign-agent',
          conversationId: otherConversation,
          parentId: otherRoot,
          agentName: 'foreign-agent',
          task: '其他会话的任务',
        );

    await expectLater(
      service.deliverAgentMessage(
        spaceId: spaceId,
        conversationId: conversationId,
        senderId: AssistantSubAgentRegistry.rootIdFor(conversationId),
        targetId: 'foreign-agent',
        text: '跨会话消息',
      ),
      throwsA(
        isA<StateError>().having(
          (StateError error) => error.message,
          'message',
          contains('不存在'),
        ),
      ),
    );
    expect(
      service.subAgentRegistryFor(spaceId).pendingMessageIds('foreign-agent'),
      isEmpty,
    );
  });
}
