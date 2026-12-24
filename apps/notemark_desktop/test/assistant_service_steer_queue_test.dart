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

/// 运行中可插入输入的 fake。
///
/// 它模拟 Pi 的 steering 语义：`deliver` 收进本轮的待注入表，下一次模型请求前
/// 作为一条真实 user 消息回显（`isSteer`），此后每次请求都看得到。用 Completer
/// 挂住首轮，才能在「生成中」投递引导。
class _SteeringGateway
    implements AssistantAgentGateway, AssistantSteeringGateway {
  _SteeringGateway({this.holdFirst = false, this.echoSteers = true});

  final bool holdFirst;

  /// 是否在下一步骤边界回显引导。设为 false 可模拟本轮结束时仍未生效。
  final bool echoSteers;

  int callCount = 0;
  final List<List<AssistantMessage>> injections = <List<AssistantMessage>>[];
  final List<AssistantMessage> seenInputs = <AssistantMessage>[];
  final List<AssistantMessage> deliveredSteers = <AssistantMessage>[];
  final List<AssistantMessage> echoes = <AssistantMessage>[];
  final Completer<void> firstStarted = Completer<void>();
  final Completer<void> firstPrepareDone = Completer<void>();

  /// 第一次投递真正进入会话（用于精确等待「引导已交出去」的时点）。
  final Completer<void> firstDelivered = Completer<void>();
  Completer<void>? _releaseFirst;

  /// 已投递、尚未回显的引导。
  final List<AssistantMessage> pendingSteer = <AssistantMessage>[];
  bool _running = false;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
  }

  @override
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  }) async {
    if (!_running) return 'parked';
    final AssistantMessage message = AssistantMessage(
      role: AssistantRole.user,
      content: text,
      images: images,
      createdMs: DateTime.now().millisecondsSinceEpoch,
    );
    deliveredSteers.add(message);
    pendingSteer.add(message);
    if (!firstDelivered.isCompleted) firstDelivered.complete();
    return 'queued';
  }

  @override
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  }) async {
    final int index = pendingSteer.indexWhere(
      (AssistantMessage message) => message.content == text,
    );
    if (index < 0) return false;
    pendingSteer.removeAt(index);
    return true;
  }

  @override
  Future<List<String>> takePendingSteering(
    AssistantPiSessionRef session,
  ) async {
    final List<String> texts = <String>[
      for (final AssistantMessage message in pendingSteer) message.content,
    ];
    pendingSteer.clear();
    return texts;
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
    // 团队后台轮次有自己的会话与提示词，本 fake 只观察主会话。
    if (request.systemPrompt.contains('你是团队成员') ||
        request.systemPrompt.contains('你是团队负责人')) {
      yield const AssistantRunEvent(text: '团队后台轮次', done: true);
      return;
    }
    final int index = callCount++;
    if (input != null) seenInputs.add(input);
    _running = true;
    if (holdFirst && index == 0) {
      if (!firstStarted.isCompleted) firstStarted.complete();
      _releaseFirst = Completer<void>();
      await _releaseFirst!.future;
    }
    final List<AssistantMessage> extra =
        await prepareInject?.call() ?? const <AssistantMessage>[];
    injections.add(extra);
    if (index == 0 && !firstPrepareDone.isCompleted) {
      firstPrepareDone.complete();
    }
    // 步骤边界：Pi 把引导作为真实 user 消息写入会话，宿主据此落库。
    if (echoSteers && pendingSteer.isNotEmpty) {
      final List<AssistantMessage> batch = List<AssistantMessage>.of(
        pendingSteer,
      );
      pendingSteer.clear();
      for (final AssistantMessage message in batch) {
        final AssistantMessage echo = message.copyWith(isSteer: true);
        echoes.add(echo);
        await onMessage?.call(echo);
      }
    }
    onModelReceived?.call();
    _running = false;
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

/// 回显正文被改写的 fake：模拟 Pi 展开 `/skill:` 与提示词模板。
///
/// 投递时收到的是用户原文，回显给宿主的正文却是展开后的提示词；真实 worker
/// 会把投递原文带在 `providerMetadata.steerText` 里，这里照同样方式回传。
class _EchoRewriteGateway
    implements AssistantAgentGateway, AssistantSteeringGateway {
  final Completer<void> firstStarted = Completer<void>();
  final Completer<void> firstDelivered = Completer<void>();
  final List<AssistantMessage> pendingSteer = <AssistantMessage>[];
  Completer<void>? _releaseFirst;

  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: 'ok', done: true);
  }

  @override
  Future<String> deliver(
    AssistantPiSessionRef session, {
    required String text,
    List<AssistantImage> images = const <AssistantImage>[],
  }) async {
    pendingSteer.add(
      AssistantMessage(role: AssistantRole.user, content: text, images: images),
    );
    if (!firstDelivered.isCompleted) firstDelivered.complete();
    return 'queued';
  }

  @override
  Future<bool> dropPendingSteering(
    AssistantPiSessionRef session, {
    required String text,
  }) async => false;

  @override
  Future<List<String>> takePendingSteering(
    AssistantPiSessionRef session,
  ) async => const <String>[];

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
    if (!firstStarted.isCompleted) firstStarted.complete();
    _releaseFirst = Completer<void>();
    await _releaseFirst!.future;
    if (pendingSteer.isNotEmpty) {
      final List<AssistantMessage> batch = List<AssistantMessage>.of(
        pendingSteer,
      );
      pendingSteer.clear();
      for (final AssistantMessage message in batch) {
        // 回显正文是展开后的提示词，投递原文放在 providerMetadata.steerText。
        await onMessage?.call(
          message.copyWith(
            isSteer: true,
            // 展开后正文包含换行，与 Pi 的模板展开一致。
            content: '<skill name="demo">展开后的技能正文</skill>\n\n查一下这个技能',
            providerMetadata: <String, dynamic>{'steerText': message.content},
          ),
        );
      }
    }
    onModelReceived?.call();
    yield const AssistantRunEvent(text: '本轮完成', done: true);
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
    root = Directory.systemTemp.createTempSync('notemark_steer_queue_');
    paths = NotemarkV2PathsImpl(root.path);
    storage = _Storage();
    service = AssistantService(paths: paths, secureStorage: storage);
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

  /// 启动一轮可被外部挂住的 run；fake 进入 runAgent 后暂停等待 release。
  Future<List<ChatChunk>> startHeldTurn(
    AssistantChatGateway gateway, {
    AiProviderConfig? configOverride,
  }) {
    final AiProviderConfig active = configOverride ?? config;
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    return service
        .streamReply(
          spaceId: spaceId,
          conversationId: conversationId,
          config: active,
          history: <AssistantMessage>[
            const AssistantMessage(role: AssistantRole.user, content: '原始请求'),
          ],
        )
        .toList();
  }

  test('引导：进入当前轮的下一步骤边界，并在回显时作为「引导」落库', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final String steerId = service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '引导补充：用中文回答',
    );
    expect(steerId, isNotEmpty);
    // 还没生效：只占待发送区，不进历史。
    expect(service.pendingCount(spaceId, conversationId), 1);
    expect(
      (await loadMessages()).where((AssistantMessage m) => m.isSteer),
      isEmpty,
      reason: '未生效的引导不得提前进入会话历史',
    );
    // 投递要读会话配置与附件，属于异步；等它真正进入会话再放行本轮。
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 投递正文就是用户输入本身：不加前缀，也不走一次性注入通道。
    expect(gateway.deliveredSteers.single.content, '引导补充：用中文回答');
    expect(
      gateway.injections
          .expand((List<AssistantMessage> batch) => batch)
          .where(
            (AssistantMessage message) =>
                !message.content.startsWith('[Time Context]'),
          ),
      isEmpty,
      reason: '引导不再走一次性注入，渠道只剩 steering；时间上下文不属于引导',
    );
    // 回显即历史：只有一条，带 isSteer 标记，待发送区随之清空。
    final List<AssistantMessage> trails = (await loadMessages())
        .where((AssistantMessage m) => m.isSteer)
        .toList();
    expect(trails, hasLength(1));
    expect(trails.single.content, '引导补充：用中文回答');
    expect(service.pendingCount(spaceId, conversationId), 0);
  });

  test('引导：回显时才结清待发送项，并通知界面移进消息流', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final List<AssistantSteerDelivery> deliveries = <AssistantSteerDelivery>[];
    final StreamSubscription<AssistantSteerDelivery> sub = service
        .steerDeliveries
        .listen(deliveries.add);
    service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '送达前的引导',
    );
    expect(deliveries, isEmpty);
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);
    await sub.cancel();

    expect(deliveries, hasLength(1));
    expect(deliveries.single.items.single.text, '送达前的引导');
  });

  test('引导：没有正在跑的轮次时按排队处理，不丢这次输入', () async {
    final _SteeringGateway gateway = _SteeringGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;

    final String id = service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '空闲时投递的输入',
    );
    expect(id, isNotEmpty);
    // 没有步骤边界可插入：直接成为排队轮次并发出。
    await service.waitForIdle(spaceId, conversationId);
    expect(
      gateway.seenInputs.map((AssistantMessage m) => m.content),
      contains('空闲时投递的输入'),
    );
    expect(gateway.deliveredSteers, isEmpty, reason: '空闲时不走 steering 通道');
  });

  test('引导：本轮结束仍未生效时转为下一轮排队，不留在待发送区', () async {
    final _SteeringGateway gateway = _SteeringGateway(
      holdFirst: true,
      echoSteers: false,
    );
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '晚到的引导',
    );
    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 第一轮没有回显点；收尾取回后作为下一轮用户输入发出。
    expect(gateway.callCount, 2);
    expect(
      gateway.seenInputs.map((AssistantMessage m) => m.content),
      contains('晚到的引导'),
    );
    expect(service.pendingCount(spaceId, conversationId), 0);
  });

  test('取消引导：从会话待注入队列撤掉，模型不会再收到', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final String steerId = service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '这条引导要被撤回',
    );
    await gateway.firstDelivered.future;
    expect(gateway.pendingSteer, hasLength(1));

    expect(service.cancelPending(spaceId, conversationId, steerId), isTrue);
    expect(service.pendingCount(spaceId, conversationId), 0);
    // 撤掉后会话侧队列里也没有它了：放行本轮时模型不会再看到这条输入。
    await pumpEventQueue();
    expect(gateway.pendingSteer, isEmpty);

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);
    expect(
      (await loadMessages()).where((AssistantMessage m) => m.isSteer),
      isEmpty,
      reason: '被取消的引导不得进入历史',
    );
  });

  test('排队：当前 run 结束后作为新的用户轮次自动发送', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final String queuedId = service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '排队轮次的用户输入',
    );
    expect(queuedId, isNotEmpty);
    expect(service.pendingCount(spaceId, conversationId), 1);
    expect(
      gateway.seenInputs.map((AssistantMessage m) => m.content),
      isNot(contains('排队轮次的用户输入')),
      reason: '当前 run 未结束，排队项不应提前成为输入',
    );

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    expect(gateway.callCount, 2);
    expect(
      gateway.seenInputs.map((AssistantMessage m) => m.content),
      contains('排队轮次的用户输入'),
    );
    final List<AssistantMessage> stored = await loadMessages();
    expect(
      stored.where((AssistantMessage m) => m.content.contains('排队轮次的用户输入')),
      isNotEmpty,
      reason: '排队项应作为新的用户轮次写入 canonical history',
    );
    expect(service.pendingCount(spaceId, conversationId), 0);
  });

  test('取消待发送项：排队项不再自动发送', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final String queuedId = service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '这条应被取消',
    );
    expect(service.cancelPending(spaceId, conversationId, queuedId), isTrue);
    expect(service.pendingCount(spaceId, conversationId), 0);

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    expect(gateway.callCount, 1);
    final List<AssistantMessage> stored = await loadMessages();
    expect(
      stored.where((AssistantMessage m) => m.content.contains('这条应被取消')),
      isEmpty,
    );
  });

  test('引导回显正文被展开改写时，仍按投递原文结清待发送项', () async {
    // Pi 会展开 /skill: 与提示词模板、并缩放或丢弃图片：回显正文不等于用户原文。
    // 待发送项必须按投递原文结清，否则它永远挂在待发送区、界面看起来卡住。
    final _EchoRewriteGateway gateway = _EchoRewriteGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '查一下这个技能',
    );
    await gateway.firstDelivered.future;
    expect(service.pendingCount(spaceId, conversationId), 1);

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    expect(
      service.pendingCount(spaceId, conversationId),
      0,
      reason: '回显正文被展开改写也必须结清待发送项',
    );
    final AssistantMessage trail = (await loadMessages()).singleWhere(
      (AssistantMessage m) => m.isSteer,
    );
    // 历史记下的是用户真正发的那句话，不是展开后的提示词。
    expect(trail.content, '查一下这个技能');
  });

  test('引导与排队都带上输入区的附件', () async {
    // 非图片附件不参与入模图片展开，只随消息记录：验证附件引用本身不丢。
    const AssistantAttachmentReference note = AssistantAttachmentReference(
      id: 'file-note',
      name: 'note.txt',
      mimeType: 'text/plain',
      byteSize: 12,
      sha256: 'sha-note',
    );
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    expect(
      service.steer(
        spaceId: spaceId,
        conversationId: conversationId,
        text: '引导带附件',
        attachments: <AssistantAttachmentReference>[note],
      ),
      isNotEmpty,
    );
    expect(
      service.enqueue(
        spaceId: spaceId,
        conversationId: conversationId,
        text: '排队带附件',
        attachments: <AssistantAttachmentReference>[note],
      ),
      isNotEmpty,
    );
    final List<AssistantPendingTurn> pending = service.pendingItems(
      spaceId,
      conversationId,
    );
    expect(pending, hasLength(2));
    for (final AssistantPendingTurn item in pending) {
      expect(item.attachments.single.id, 'file-note');
    }
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 回显落库的引导条目保留宿主侧附件引用，界面与重开会话都据此显示附件。
    final List<AssistantMessage> stored = await loadMessages();
    final AssistantMessage trail = stored.singleWhere(
      (AssistantMessage m) => m.isSteer,
    );
    expect(trail.content, '引导带附件');
    expect(trail.attachments.single.id, 'file-note');
    // 排队轮次的输入同样带附件。
    final AssistantMessage queued = gateway.seenInputs.firstWhere(
      (AssistantMessage m) => m.content.contains('排队带附件'),
    );
    expect(queued.attachments.single.id, 'file-note');
    expect(
      stored
          .firstWhere((AssistantMessage m) => m.content.contains('排队带附件'))
          .attachments
          .single
          .id,
      'file-note',
    );
  });

  test('引导带图片附件：投递时展开成入模图片', () async {
    final File source = File('${root.path}/steer-shot.png')
      ..writeAsBytesSync(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
    final AssistantAttachmentReference image = await service.importAttachment(
      spaceId,
      source.path,
    );
    expect(image.mimeType, 'image/png');

    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    expect(
      service.steer(
        spaceId: spaceId,
        conversationId: conversationId,
        text: '看图说明',
        attachments: <AssistantAttachmentReference>[image],
      ),
      isNotEmpty,
    );
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 投递必须带 images：只有附件引用时模型只能读到一段 id JSON，看不见图。
    final AssistantMessage delivered = gateway.deliveredSteers.singleWhere(
      (AssistantMessage m) => m.content == '看图说明',
    );
    expect(delivered.images, hasLength(1));
    expect(delivered.images.single.mimeType, 'image/png');
    expect(delivered.images.single.dataBase64, isNotEmpty);

    // 历史里存引用而不是字节：重开会话时按引用重建缩略图。
    final AssistantMessage trail = (await loadMessages()).singleWhere(
      (AssistantMessage m) => m.isSteer && m.content == '看图说明',
    );
    expect(trail.attachments.single.id, image.id);
  });

  test('模型不支持图片输入：投递时去掉图片，文本照常送达', () async {
    final File source = File('${root.path}/steer-shot.png')
      ..writeAsBytesSync(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
    final AssistantAttachmentReference image = await service.importAttachment(
      spaceId,
      source.path,
    );
    // 声明只支持文本：带上图片会让 provider 直接报错。
    const AiProviderConfig textOnly = AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test/v1',
      model: 'test-text-only',
      runtimeMemoryEnabled: false,
      inputTypes: <String>{aiInputTypeText},
    );

    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(
      gateway,
      configOverride: textOnly,
    );
    await gateway.firstStarted.future;

    service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '纯文本模型的引导',
      attachments: <AssistantAttachmentReference>[image],
    );
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    final AssistantMessage delivered = gateway.deliveredSteers.singleWhere(
      (AssistantMessage m) => m.content == '纯文本模型的引导',
    );
    expect(delivered.images, isEmpty, reason: '模型不支持图片时不得下发图片');
    expect(delivered.content, '纯文本模型的引导');
  });

  test('父给子代理发消息：进入成员收件箱并标明发送者', () async {
    final AssistantSubAgentRegistry registry = service.subAgentRegistryFor(
      spaceId,
    );
    final String root = AssistantSubAgentRegistry.rootIdFor(conversationId);
    registry.registerStart(
      'sub-a',
      conversationId: conversationId,
      parentId: root,
      agentName: registry.claimAgentName(parentId: root),
      task: '复核改动',
    );

    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: '',
      targetId: 'sub-a',
      text: '请复核这份改动',
    );

    final Map<String, dynamic> activity = registry.activity('sub-a');
    expect(
      (activity['message_delivery'] as Map<String, dynamic>)['pending'],
      1,
    );
  });

  test('子代理给根发消息：根正在生成时作为代理消息注入本轮', () async {
    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    await service.deliverAgentMessage(
      spaceId: spaceId,
      conversationId: conversationId,
      senderId: 'sub-y',
      targetId: AssistantSubAgentRegistry.rootIdFor(conversationId),
      text: '补充一条约束',
    );

    gateway.releaseFirst();
    await gateway.firstPrepareDone.future;
    await run;
    await service.waitForIdle(spaceId, conversationId);

    final String combined = gateway.injections.first
        .map((AssistantMessage m) => m.content)
        .join('\n');
    // 子代理消息走代理消息通道，与用户引导互不混淆。
    expect(combined, contains('[Agent Message | From sub-y]'));
    expect(combined, contains('补充一条约束'));
    expect(service.pendingItems(spaceId, conversationId), isEmpty);
    final List<AssistantMessage> stored = await loadMessages();
    expect(stored.any((AssistantMessage m) => m.isSteer), isFalse);
    expect(stored.any((AssistantMessage m) => m.isAgentNotice), isTrue);
  });

  test('只带图片不带文字：引导与排队都必须真正进入投递', () async {
    final File source = File('${root.path}/only-image.png')
      ..writeAsBytesSync(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
    final AssistantAttachmentReference image = await service.importAttachment(
      spaceId,
      source.path,
    );

    final _SteeringGateway gateway = _SteeringGateway(holdFirst: true);
    final Future<List<ChatChunk>> run = startHeldTurn(gateway);
    await gateway.firstStarted.future;

    final String steerId = service.steer(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '',
      attachments: <AssistantAttachmentReference>[image],
    );
    expect(steerId, isNotEmpty, reason: '只有图片的引导不得被判为空输入');
    expect(
      service
          .pendingItems(spaceId, conversationId)
          .single
          .attachments
          .single
          .id,
      image.id,
    );
    await gateway.firstDelivered.future;

    gateway.releaseFirst();
    await run;
    await service.waitForIdle(spaceId, conversationId);

    // 投递只带图片：正文为空，图片作为入模图片下发。
    final AssistantMessage delivered = gateway.deliveredSteers.single;
    expect(delivered.content, isEmpty);
    expect(delivered.images, hasLength(1));
    expect(delivered.images.single.mimeType, 'image/png');

    // 回显落库同样保留引用，供界面重建缩略图。
    final AssistantMessage trail = (await loadMessages()).singleWhere(
      (AssistantMessage m) => m.isSteer,
    );
    expect(trail.attachments.single.id, image.id);
    expect(trail.content, isEmpty);

    // 排队路径：空正文 + 附件也必须入队并作为新一轮发出。
    final _SteeringGateway queued = _SteeringGateway();
    service.gatewayFactory = (AiProviderConfig _) => queued;
    final String queueId = service.enqueue(
      spaceId: spaceId,
      conversationId: conversationId,
      text: '',
      attachments: <AssistantAttachmentReference>[image],
    );
    expect(queueId, isNotEmpty, reason: '只有图片的排队项不得被判为空输入');
    await service.waitForIdle(spaceId, conversationId);
    expect(
      queued.seenInputs.single.images.single.mimeType,
      'image/png',
      reason: '排队轮次同样要把附件展开成入模图片',
    );
  });
}
