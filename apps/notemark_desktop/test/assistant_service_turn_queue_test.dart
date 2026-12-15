import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

class _Storage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 记录调用次数并支持挂住首轮的 fake：挂住期间模拟「会话正在生成」。
class _QueueGateway implements AssistantAgentGateway {
  _QueueGateway({this.holdFirst = false});

  final bool holdFirst;
  int callCount = 0;
  final Completer<void> firstStarted = Completer<void>();
  Completer<void>? _releaseFirst;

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
    final int index = callCount++;
    if (holdFirst && index == 0) {
      if (!firstStarted.isCompleted) firstStarted.complete();
      _releaseFirst = Completer<void>();
      await _releaseFirst!.future;
    }
    onModelReceived?.call();
    yield AssistantRunEvent(text: '第${index + 1}轮完成', done: true);
  }

  void releaseFirst() {
    if (_releaseFirst != null && !_releaseFirst!.isCompleted) {
      _releaseFirst!.complete();
    }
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
  late _Storage storage;
  late AssistantService service;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('notemark_turn_queue_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _Storage();
    service = AssistantService(paths: paths, secureStorage: storage);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile(spaceId),
    );
    await SqliteAssistantRepository(
      database,
    ).createConversation(id: conversationId, title: '会话1', nowMs: 1);
    database.close();
    // 排队轮次由服务自己发送，配置从存储读取；与页面发送共用同一份。
    await service.saveConfig(config);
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
      return await SqliteAssistantRepository(
        database,
      ).listMessages(conversationId);
    } finally {
      database.close();
    }
  }

  List<String> userTexts(List<AssistantMessage> messages) => <String>[
    for (final AssistantMessage message in messages)
      if (message.role == AssistantRole.user) message.content,
  ];

  test('排队项：本轮结束后自动作为新用户轮次发出', () async {
    final _QueueGateway gateway = _QueueGateway(holdFirst: true);
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    final Future<List<ChatChunk>> run = service
        .streamReply(
          spaceId: spaceId,
          conversationId: conversationId,
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '原始请求'),
          ],
        )
        .toList();
    await gateway.firstStarted.future;

    final String id = service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '排队第二条',
    );
    expect(id, isNotEmpty);
    expect(service.pendingItems(spaceId, conversationId), hasLength(1));

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    expect(gateway.callCount, 2, reason: '排队项应作为第二轮真正发出');
    expect(userTexts(await loadMessages()), contains('排队第二条'));
    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    expect(service.pendingQueueError(spaceId, conversationId), isEmpty);
  });

  test('排队项：停止本轮后保留在待发送区，显式发送才发出', () async {
    final _QueueGateway gateway = _QueueGateway(holdFirst: true);
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Future<List<ChatChunk>> run = service
        .streamReply(
          spaceId: spaceId,
          conversationId: conversationId,
          config: config,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '原始请求'),
          ],
          cancellation: cancellation,
        )
        .toList();
    await gateway.firstStarted.future;

    service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '停止后仍然要发的排队',
    );
    cancellation.cancel();
    gateway.releaseFirst();
    await run;
    await service.waitForQueueIdle(spaceId, conversationId);

    // 停止不自动重启：项留在队列里，历史里还没有这条用户消息。
    expect(service.pendingItems(spaceId, conversationId), hasLength(1));
    expect(userTexts(await loadMessages()), isNot(contains('停止后仍然要发的排队')));
    expect(gateway.callCount, 1);

    // 用户点「发送」：显式推进队列。
    service.resumeQueue(spaceId, conversationId);
    await service.waitForIdle(spaceId, conversationId);

    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    expect(userTexts(await loadMessages()), contains('停止后仍然要发的排队'));
    expect(gateway.callCount, 2);
  });

  test('排队项：启动失败时留在队列并记录原因，取消后清空错误', () async {
    final _QueueGateway gateway = _QueueGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    // 附件指向不存在的本地文件：发送在写历史之前就失败，项必须留在队列里。
    service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '带失效附件的排队',
      attachments: const <AssistantAttachmentReference>[
        AssistantAttachmentReference(
          id: 'missing-attachment',
          name: 'gone.png',
          mimeType: 'image/png',
          byteSize: 1,
        ),
      ],
    );
    await service.waitForQueueIdle(spaceId, conversationId);

    final List<AssistantPendingTurn> pending = service.pendingItems(
      spaceId,
      conversationId,
    );
    expect(pending, hasLength(1));
    expect(pending.single.text, '带失效附件的排队');
    expect(service.pendingQueueError(spaceId, conversationId), isNotEmpty);
    expect(gateway.callCount, 0);

    // 取消该项：队列清空后不再保留错误提示。
    expect(
      service.cancelPending(spaceId, conversationId, pending.single.id),
      isTrue,
    );
    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    expect(service.pendingQueueError(spaceId, conversationId), isEmpty);

    // 同一会话重新排队一条正常输入仍能发出。
    service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '重新排队的输入',
    );
    await service.waitForIdle(spaceId, conversationId);
    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    expect(userTexts(await loadMessages()), contains('重新排队的输入'));
    expect(gateway.callCount, 1);
  });
}
