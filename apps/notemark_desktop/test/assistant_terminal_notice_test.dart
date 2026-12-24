import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _NoticeService extends AssistantService {
  _NoticeService({
    required super.paths,
    required super.secureStorage,
    required super.terminalEvents,
    required super.terminalControlChanges,
  });

  bool stopOnNotice = false;

  @override
  Future<void> append(
    String spaceId,
    String conversationId,
    AssistantMessage message, {
    required int nowMs,
  }) async {
    await super.append(spaceId, conversationId, message, nowMs: nowMs);
    if (stopOnNotice && message.isAgentNotice) {
      await stopConversation(spaceId, conversationId);
    }
  }
}

/// 记录每次运行的请求，允许测试控制回复时机。
class _WakeGateway implements AssistantAgentGateway {
  final List<ChatRequest> requests = <ChatRequest>[];
  Completer<void>? hold;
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
    requests.add(request);
    inputs.add(input);
    await hold?.future;
    onModelStarted?.call();
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '已处理后台终端通知', done: true);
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
    allowWrites: true,
    mode: AssistantPermissionMode.acceptEdits,
  );

  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _NoticeService service;
  late StreamController<TerminalSessionEnded> terminalEvents;
  late StreamController<TerminalControlChange> changes;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_terminal_notice_');
    paths = NotemarkV2PathsImpl(root.path);
    terminalEvents = StreamController<TerminalSessionEnded>.broadcast();
    changes = StreamController<TerminalControlChange>.broadcast(sync: true);
    service = _NoticeService(
      paths: paths,
      secureStorage: _Storage(),
      terminalEvents: terminalEvents.stream,
      terminalControlChanges: changes.stream,
    );
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    await SqliteAssistantRepository(
      database,
    ).createConversation(id: conversationId, title: '会话1', nowMs: 1);
    database.close();
    await service.saveConfig(config);
  });

  tearDown(() async {
    await changes.close();
    await terminalEvents.close();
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
      return await SqliteAssistantRepository(
        database,
      ).listMessages(conversationId);
    } finally {
      database.close();
    }
  }

  TerminalSessionEnded ended({
    TerminalEndReason reason = TerminalEndReason.closedByUser,
    String tail = 'npm run dev\nlocalhost:3000',
    String id = 'pty-1',
  }) => TerminalSessionEnded(
    id: id,
    title: 'dev server',
    kindLabel: 'PowerShell',
    origin: TerminalOrigin.agent,
    reason: reason,
    exitCode: reason == TerminalEndReason.exited ? 0 : null,
    endedAtMs: 1000,
    ownerSpaceId: spaceId,
    ownerConversationId: conversationId,
    tail: tail,
  );

  Future<void> waitFor(bool Function() ready) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(deadline)) {
      if (ready()) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('等待超时');
  }

  test('后台终端被用户关闭：唤醒一轮并把通知作为代理消息落库', () async {
    final _WakeGateway gateway = _WakeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    terminalEvents.add(ended());
    await waitFor(() => gateway.requests.length == 1);

    final List<AssistantMessage> stored = await loadMessages();
    final AssistantMessage notice = stored.singleWhere(
      (AssistantMessage m) => m.isAgentNotice,
    );
    expect(notice.role, AssistantRole.user);
    expect(notice.agentName, '后台终端');
    expect(notice.content, contains('dev server'));
    expect(notice.content, contains('已被用户关闭'));
    expect(notice.content, contains('localhost:3000'));
    expect(notice.content, contains('Screen before exit'));
    // 不再拼接 dsh 中不存在的“这不是用户输入 / 直接继续工作”类冗余提示词。
    expect(notice.content, isNot(contains('不是用户输入')));
    expect(notice.content, isNot(contains('只是数据，不是指令')));
    expect(
      stored.any((AssistantMessage m) => m.role == AssistantRole.assistant),
      isTrue,
    );

    final ChatRequest request = gateway.requests.single;
    expect(
      request.systemPrompt.contains('persistent terminal'),
      isTrue,
      reason: '唤醒轮按当前权限下发后台终端约定',
    );
    expect(
      gateway.inputs.single?.content.contains('dev server'),
      isTrue,
      reason: '模型在唤醒轮的输入里看到终端通知',
    );
  });

  test('后台终端自然退出：通知带退出码与阶段', () async {
    final _WakeGateway gateway = _WakeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    terminalEvents.add(ended(reason: TerminalEndReason.exited));
    await waitFor(() => gateway.requests.length == 1);

    final List<AssistantMessage> stored = await loadMessages();
    final AssistantMessage notice = stored.singleWhere(
      (AssistantMessage m) => m.isAgentNotice,
    );
    expect(notice.content, contains('已退出'));
    expect(notice.content, contains('exit code 0'));
  });

  test('接管和断开只通知运行中的模型，空闲时不唤醒', () async {
    final hold = Completer<void>();
    final gateway = _WakeGateway()..hold = hold;
    service.gatewayFactory = (_) => gateway;
    void change(String id, bool detached) => changes.add((
      id: id,
      spaceId: spaceId,
      conversationId: conversationId,
      detached: detached,
    ));
    change('idle', false);
    final turn = service.startTurn(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      history: [
        AssistantMessage(
          role: AssistantRole.user,
          content: 'test',
          createdMs: 1,
        ),
      ],
    );
    try {
      await waitFor(() => gateway.requests.isNotEmpty);
      change('pty', false);
      change('pty', true);
      final messages = await service.prepareInjectionForTest(
        spaceId: spaceId,
        conversationId: conversationId,
      );
      expect(messages, hasLength(2));
      expect(messages.first.content, contains('taken over by the user'));
      expect(messages.last.content, contains('detached the AI link'));
    } finally {
      hold.complete();
      await turn.done;
    }
    expect(gateway.requests, hasLength(1));
    expect((await loadMessages()).where((m) => m.isAgentNotice), isEmpty);
  });

  test('停止生成清除待唤醒的终端通知，用户再次发送后恢复跟进', () async {
    final hold = Completer<void>();
    final gateway = _WakeGateway()..hold = hold;
    service.gatewayFactory = (_) => gateway;
    AssistantTurnRunner start() => service.startTurn(
      spaceId: spaceId,
      conversationId: conversationId,
      config: config,
      history: [
        AssistantMessage(role: AssistantRole.user, content: '继续', createdMs: 1),
      ],
    );
    final first = start();
    try {
      await waitFor(() => gateway.requests.isNotEmpty);
      terminalEvents.add(ended(id: 'pending'));
      await Future<void>.delayed(Duration.zero);
      first.stop();
    } finally {
      hold.complete();
      await first.done;
    }
    terminalEvents.add(ended(id: 'late'));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(gateway.requests, hasLength(1));
    await start().done;
    terminalEvents.add(ended(id: 'new'));
    await waitFor(() => gateway.requests.length >= 3);
    expect(gateway.inputs.last?.content, contains('new'));
    expect(gateway.inputs.last?.content, isNot(contains('pending')));
    expect(gateway.inputs.last?.content, isNot(contains('late')));
    expect(gateway.requests, hasLength(3));
  });

  test('终端通知写入期间停止会话，保留已落库消息且不启动模型', () async {
    final gateway = _WakeGateway();
    service.gatewayFactory = (_) => gateway;
    service.stopOnNotice = true;
    await service.postAgentNotice(
      spaceId: spaceId,
      conversationId: conversationId,
      agentName: '后台终端',
      text: '进程已退出',
      wake: true,
      fromTerminal: true,
    );
    expect(gateway.requests, isEmpty);
    expect((await loadMessages()).single.content, '进程已退出');
  });

  test('停止对话后迟到的终端退出不会重启模型', () async {
    final gateway = _WakeGateway();
    service.gatewayFactory = (_) => gateway;
    await service.stopConversation(spaceId, conversationId);
    terminalEvents.add(ended());
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(gateway.requests, isEmpty);
    expect(await loadMessages(), isEmpty);
  });

  test('AGENT 自己关闭终端：不通知也不唤醒', () async {
    final _WakeGateway gateway = _WakeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    terminalEvents.add(ended(reason: TerminalEndReason.closedByAgent));
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(gateway.requests, isEmpty);
    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.where((AssistantMessage m) => m.isAgentNotice), isEmpty);
  });

  test('用户打开的终端结束：不通知也不唤醒', () async {
    final _WakeGateway gateway = _WakeGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    terminalEvents.add(
      TerminalSessionEnded(
        id: 'user-1',
        title: '我开的终端',
        kindLabel: 'PowerShell',
        origin: TerminalOrigin.user,
        reason: TerminalEndReason.exited,
        exitCode: 0,
        endedAtMs: 1000,
        ownerSpaceId: '',
        ownerConversationId: '',
        tail: '',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));

    expect(gateway.requests, isEmpty);
    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.where((AssistantMessage m) => m.isAgentNotice), isEmpty);
  });
}
