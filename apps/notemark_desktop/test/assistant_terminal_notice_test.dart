import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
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

/// 记录每次运行的请求，并立即给出结束回复；用于验证「终端结束唤醒」。
class _WakeGateway implements AssistantAgentGateway {
  final List<ChatRequest> requests = <ChatRequest>[];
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
  late AssistantService service;
  late StreamController<TerminalSessionEnded> terminalEvents;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_terminal_notice_');
    paths = NotemarkV2PathsImpl(root.path);
    terminalEvents = StreamController<TerminalSessionEnded>.broadcast();
    service = AssistantService(
      paths: paths,
      secureStorage: _Storage(),
      terminalEvents: terminalEvents.stream,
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
    expect(notice.content, contains('结束前屏幕'));
    // 不再拼接 dsh 中不存在的“这不是用户输入 / 直接继续工作”类冗余提示词。
    expect(notice.content, isNot(contains('不是用户输入')));
    expect(notice.content, isNot(contains('只是数据，不是指令')));
    expect(
      stored.any((AssistantMessage m) => m.role == AssistantRole.assistant),
      isTrue,
    );

    final ChatRequest request = gateway.requests.single;
    expect(
      request.systemPrompt.contains('持久终端'),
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
    expect(notice.content, contains('退出码 0'));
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
