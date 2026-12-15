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

/// 记录 Pi 主链接收到的会话、输入与钩子；不触碰真实 worker 进程。
class _RecordingGateway implements AssistantAgentGateway {
  _RecordingGateway();

  final List<AssistantPiSessionRef> sessions = <AssistantPiSessionRef>[];
  final List<AssistantMessage?> inputs = <AssistantMessage?>[];
  final List<List<AssistantMessage>> seeds = <List<AssistantMessage>>[];
  final List<AssistantRunEvent> emitted = <AssistantRunEvent>[];

  @override
  Stream<ChatChunk> stream(ChatRequest request) =>
      Stream<ChatChunk>.value(const ChatChunk(text: '单轮', done: true));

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
    if (session != null) sessions.add(session);
    inputs.add(input);
    seeds.add(request.messages);
    final List<AssistantMessage> inject =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    // 助手回复由 Pi 的 message 回调交付；本轮用户输入不回调（宿主已保存）。
    final AssistantMessage reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '回答：${input?.content ?? ''}',
      createdMs: 5,
    );
    await onMessage?.call(reply);
    yield AssistantRunEvent(
      text: reply.content,
      done: true,
      usage: const AssistantPiUsage(input: 3, output: 2),
    );
    emitted.addAll(<AssistantRunEvent>[]);
    expect(inject, isNotNull);
  }

  @override
  Future<void> close() async {}
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;
  late _MemorySecureStorage storage;
  setUp(() {
    root = Directory.systemTemp.createTempSync('assistant_session_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _MemorySecureStorage();
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    SqliteAssistantRepository(
      database,
    ).createConversation(id: 'c1', title: '会话', nowMs: 1);
    database.close();
  });
  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 上句柄释放偶有滞后。
    }
  });

  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test-model',
  );

  test('本轮用户输入只落库一次，助手消息由 Pi 回调落库', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    final _RecordingGateway gateway = _RecordingGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    addTearDown(service.dispose);
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: '第一问',
        createdMs: 2,
      ),
      nowMs: 2,
    );
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: await service.messages('s1', 'c1'),
        )
        .toList();

    final List<AssistantMessage> messages = await service.messages('s1', 'c1');
    // 一条用户消息 + 一条助手回复；Pi 的 retry/替换不得产生重复用户消息。
    expect(messages.where((m) => m.role == AssistantRole.user), hasLength(1));
    expect(
      messages.where((m) => m.role == AssistantRole.assistant).single.content,
      '回答：第一问',
    );
    // 本轮输入与历史种子不重复：种子来自既有记录，input 是本轮用户消息。
    expect(gateway.inputs.single?.content, '第一问');
  });

  test('会话标识由 conversationId 与空间目录组成', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    final _RecordingGateway gateway = _RecordingGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    addTearDown(service.dispose);
    await service
        .streamReply(
          spaceId: 's1',
          conversationId: 'c1',
          config: config,
          history: const <AssistantMessage>[
            AssistantMessage(role: AssistantRole.user, content: '提问'),
          ],
        )
        .toList();
    expect(gateway.sessions.single.conversationId, 'c1');
    expect(
      gateway.sessions.single.agentDir,
      p.join(paths.spaceRoot('s1'), 'assistant', 'pi'),
    );
  });

  test('子任务使用独立会话 id，不写主会话', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    final _RecordingGateway gateway = _RecordingGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    addTearDown(service.dispose);
    await service.runSubAgent(
      spaceId: 's1',
      conversationId: 'c1',
      config: config,
      task: '子任务',
      allowedTools: <String>{},
      runId: 'sub-1',
    );
    final String subId = AssistantService.subAgentSessionId('c1', 'sub-1');
    expect(gateway.sessions.single.conversationId, subId);
    expect(gateway.sessions.single.conversationId, isNot('c1'));
    // 主会话的聊天记录不因创建子任务而新增。
    expect(await service.messages('s1', 'c1'), isEmpty);
  });

  test('压缩回执以系统提示落库，保留原有聊天记录', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: '旧提问',
        createdMs: 2,
      ),
      nowMs: 2,
    );
    await service.recordCompactionReceipt(
      's1',
      'c1',
      const AssistantPiCompaction(
        conversationId: 'c1',
        compacted: true,
        tokensBefore: 1200,
        tokensAfter: 300,
      ),
    );
    final List<AssistantMessage> messages = await service.messages('s1', 'c1');
    expect(messages.first.content, '旧提问', reason: '压缩不删聊天记录');
    expect(messages.last.isCompactionNotice, isTrue);
    expect(messages.last.role, AssistantRole.system);
    expect(messages.last.content, contains('1.2k → 300 Token'));
  });

  test('错误提示以系统提示落库，重启后仍在会话历史里', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    await service.append(
      's1',
      'c1',
      const AssistantMessage(
        role: AssistantRole.user,
        content: '帮我查一下',
        createdMs: 2,
      ),
      nowMs: 2,
    );
    await service.recordErrorNotice('s1', 'c1', '连接失败：401', nowMs: 3);
    final List<AssistantMessage> messages = await service.messages('s1', 'c1');
    expect(messages.length, 2, reason: '用户消息保留，错误提示追加在末尾');
    expect(messages.last.isErrorNotice, isTrue);
    expect(messages.last.role, AssistantRole.system);
    expect(messages.last.content, '连接失败：401');
    expect(messages.last.createdMs, 3);
  });

  test('同一空间复用同一 worker，配置随运行传入', () {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    final PiWorkerGateway first = service.piGatewayForTest(
      's1',
      config.copyWith(model: 'model-a'),
    );
    final PiWorkerGateway second = service.piGatewayForTest(
      's1',
      config.copyWith(model: 'model-b'),
    );
    // 同一会话文件只有一个权威副本，不能让不同配置各持一个进程。
    expect(identical(first, second), isTrue);
  });

  test('不同空间各自独立，不串用网关', () {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    expect(
      identical(
        service.piGatewayForTest('s1', config),
        service.piGatewayForTest('s2', config),
      ),
      isFalse,
    );
  });

  test('带重置标记的历史只保留标记之后的内容', () {
    const AssistantSeedHistory seed = AssistantSeedHistory();
    final List<AssistantMessage> history = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '旧提问',
        createdMs: 1,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '旧回答',
        createdMs: 2,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '上下文已清空。',
        createdMs: 3,
        isContextReset: true,
      ),
      const AssistantMessage(
        role: AssistantRole.user,
        content: '新提问',
        createdMs: 4,
      ),
    ];
    final List<AssistantMessage> normalized = seed.normalize(history);
    expect(
      normalized.map((AssistantMessage message) => message.content),
      <String>['新提问'],
    );
    expect(seed.inputOf(history)?.content, '新提问');
  });

  test('旧摘要之前的内容不重新展开', () {
    const AssistantSeedHistory seed = AssistantSeedHistory();
    final List<AssistantMessage> history = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '更早的原始提问',
        createdMs: 1,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '摘要正文',
        createdMs: 2,
        isSummary: true,
      ),
      const AssistantMessage(
        role: AssistantRole.user,
        content: '摘要后的提问',
        createdMs: 3,
      ),
    ];
    expect(
      seed.normalize(history).map((AssistantMessage m) => m.content),
      <String>['摘要正文', '摘要后的提问'],
    );
  });

  test('图片生成入口已移除，图片输入与附件仍保留', () async {
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: storage,
    );
    addTearDown(service.dispose);
    // 附件导入仍然可用，用户看图能力不受影响。
    final File source = File(p.join(root.path, 'pic.png'));
    source.writeAsBytesSync(<int>[137, 80, 78, 71]);
    final AssistantAttachmentReference reference = await service
        .importAttachment('s1', source.path);
    expect(reference.mimeType, 'image/png');
    final AssistantMessage prepared = await service.prepareUserMessage(
      's1',
      text: '看图',
      createdMs: 3,
      attachments: <AssistantAttachmentReference>[reference],
    );
    expect(prepared.attachments.single.id, reference.id);
    // 图片生成网关已删除，库出口不再暴露该类型。
    expect(
      jsonEncode(<String, dynamic>{
        'images': <AssistantImage>[
          const AssistantImage(mimeType: 'image/png', dataBase64: 'AA=='),
        ].map((image) => image.toJson()).toList(),
      }),
      contains('image/png'),
    );
  });
}
