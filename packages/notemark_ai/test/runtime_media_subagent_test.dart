import 'dart:async';
import 'dart:convert';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

class _HeldGateway implements AssistantChatGateway {
  final Completer<ChatRequest> started = Completer<ChatRequest>();
  final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
  @override
  Stream<ChatChunk> stream(ChatRequest request) {
    started.complete(request);
    return chunks.stream;
  }

  @override
  Future<void> close() async {
    await chunks.close();
  }
}

class _Executor implements AssistantToolExecutor {
  @override
  Future<String> execute(AssistantToolCall call) async => '只读结果';
}

/// 工具轮驱动两轮模型请求，并记录每次请求实际携带的用户消息内容。
class _RecordingParentGateway implements AssistantChatGateway {
  _RecordingParentGateway(this.requests);

  final List<List<String>> requests;
  var turn = 0;

  @override
  Stream<ChatChunk> stream(ChatRequest request) {
    requests.add(<String>[
      for (final AssistantMessage message in request.messages)
        if (message.role == AssistantRole.user) message.content,
    ]);
    turn++;
    if (turn == 1) {
      return Stream<ChatChunk>.fromIterable(<ChatChunk>[
        const ChatChunk(
          done: true,
          toolCalls: <AssistantToolCall>[
            AssistantToolCall(id: 'c1', name: 'lookup', argumentsJson: '{}'),
          ],
        ),
      ]);
    }
    return Stream<ChatChunk>.fromIterable(<ChatChunk>[
      const ChatChunk(text: '完成', done: true),
    ]);
  }

  @override
  Future<void> close() async {}
}

/// 首次请求直接失败、之后转发的父网关。
class _FlakyGateway implements AssistantChatGateway {
  _FlakyGateway(this.delegate);

  final AssistantChatGateway delegate;
  var attempts = 0;

  @override
  Stream<ChatChunk> stream(ChatRequest request) {
    attempts++;
    if (attempts == 1) {
      return Stream<ChatChunk>.error(const AssistantChatException('供应商不可用'));
    }
    return delegate.stream(request);
  }

  @override
  Future<void> close() => delegate.close();
}

void main() {
  const AssistantImage image = AssistantImage(
    mimeType: 'image/png',
    dataBase64: 'aW1hZ2U=',
    name: '图片.png',
  );
  const AssistantAttachmentReference attachment = AssistantAttachmentReference(
    id: 'f1',
    name: '图片.png',
    mimeType: 'image/png',
    byteSize: 5,
  );
  test('消息持久化与复制保留图像和附件引用', () {
    const AssistantMessage message = AssistantMessage(
      role: AssistantRole.user,
      content: '',
      images: <AssistantImage>[image],
      attachments: <AssistantAttachmentReference>[attachment],
    );
    final AssistantMessage restored = AssistantMessage.fromJson(
      jsonDecode(message.encode()) as Map<String, dynamic>,
    ).copyWith(content: '识图');
    expect(restored.images.single.dataUrl, 'data:image/png;base64,aW1hZ2U=');
    expect(restored.attachments.single.id, 'f1');
    expect(restored.images.single.mimeType, 'image/png');
    expect(restored.textForModel, contains('f1'));
  });
  test('子代理消息等到模型响应才送达，进度与原始任务保留', () async {
    final _HeldGateway gateway = _HeldGateway();
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s1', conversationId: 'c1', turnId: 't1')
      ..sendMessage('s1', '补充约束');
    final AssistantSubAgentRuntime runtime = AssistantSubAgentRuntime(
      parentGateway: gateway,
      parentToolNames: <String>{},
      parentExecutor: _Executor(),
      registry: registry,
    );
    final Future<AssistantSubAgentResult> pending = runtime.run(
      const AssistantSubAgentSpec(id: 's1', task: '主任务', model: 'fixture'),
    );
    final ChatRequest sent = await gateway.started.future;
    expect(
      sent.messages.map((AssistantMessage message) => message.content),
      <String>['主任务', '补充约束'],
    );
    expect(registry.activity('s1')['message_delivery'], <String, int>{
      'pending': 1,
      'delivered': 0,
      'undelivered': 0,
    });
    expect(registry.activity('s1')['conversations'], 1);
    gateway.chunks.add(const ChatChunk(text: '已处理', done: true));
    await gateway.chunks.close();
    final AssistantSubAgentResult result = await pending;
    registry.registerResult(result);
    expect(registry.activity('s1')['message_delivery'], <String, int>{
      'pending': 0,
      'delivered': 1,
      'undelivered': 0,
    });
    expect(result.history.first.content, '主任务');
    expect(
      result.history.any(
        (AssistantMessage message) => message.content == '补充约束',
      ),
      isTrue,
    );
    registry.sendMessage('s1', '完成后追加');
    expect(
      (registry.activity('s1')['message_delivery'] as Map)['undelivered'],
      1,
    );
    expect(registry.idsFor(conversationId: 'other'), isEmpty);
  });
  test('子任务待投递消息按一次性注入送达并标记已送达', () async {
    final _HeldGateway gateway = _HeldGateway();
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s2')
      ..sendMessage('s2', '未发送');
    final Future<AssistantSubAgentResult> pending =
        AssistantSubAgentRuntime(
          parentGateway: gateway,
          parentToolNames: <String>{},
          parentExecutor: _Executor(),
          registry: registry,
        ).run(
          const AssistantSubAgentSpec(
            id: 's2',
            task: '不能丢失的原始任务',
            model: 'fixture',
          ),
        );
    final ChatRequest sent = await gateway.started.future;
    expect(
      sent.messages.map((AssistantMessage message) => message.content),
      <String>['不能丢失的原始任务', '未发送'],
    );
    gateway.chunks.add(const ChatChunk(text: '完成', done: true));
    await gateway.chunks.close();
    final AssistantSubAgentResult result = await pending;
    registry.registerResult(result);
    expect(result.history.first.content, '不能丢失的原始任务');
    expect(
      (registry.activity('s2')['message_delivery'] as Map)['delivered'],
      1,
    );
  });
  test('父网关首次失败时补充指令不被标记送达，重试后仍投递', () async {
    final _HeldGateway delegate = _HeldGateway();
    final _FlakyGateway flaky = _FlakyGateway(delegate);
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s3')
      ..sendMessage('s3', '补充约束');
    final AssistantSubAgentRuntime runtime = AssistantSubAgentRuntime(
      parentGateway: flaky,
      parentToolNames: <String>{},
      parentExecutor: _Executor(),
      registry: registry,
    );

    final AssistantSubAgentResult failed = await runtime.run(
      const AssistantSubAgentSpec(id: 's3', task: '主任务', model: 'fixture'),
    );
    expect(failed.error, isNotNull);
    // 请求未收到任何流：消息仍在等待投递，不能算已送达。
    expect(registry.activity('s3')['message_delivery'], <String, int>{
      'pending': 1,
      'delivered': 0,
      'undelivered': 0,
    });
    // 第二次运行必须重新注入同一条补充约束。
    final Future<AssistantSubAgentResult> retried = runtime.run(
      const AssistantSubAgentSpec(id: 's3', task: '主任务', model: 'fixture'),
    );
    final ChatRequest sent = await delegate.started.future;
    expect(
      sent.messages.map((AssistantMessage message) => message.content),
      contains('补充约束'),
    );
    delegate.chunks.add(const ChatChunk(text: '完成', done: true));
    await delegate.chunks.close();
    final AssistantSubAgentResult done = await retried;
    registry.registerResult(done);
    expect(registry.activity('s3')['message_delivery'], <String, int>{
      'pending': 0,
      'delivered': 1,
      'undelivered': 0,
    });
  });
  test('已接收的补充指令在后续每轮都参与上下文投影', () async {
    // 工具轮之后仍需记住已接收的补充指令：逐轮检查父网关收到的请求内容。
    final List<List<String>> requests = <List<String>>[];
    final _RecordingParentGateway parent = _RecordingParentGateway(requests);
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s4')
      ..sendMessage('s4', '补充约束');
    final AssistantSubAgentResult result = await AssistantSubAgentRuntime(
      parentGateway: parent,
      parentToolNames: const <String>{'lookup'},
      parentExecutor: _Executor(),
      registry: registry,
    ).run(const AssistantSubAgentSpec(id: 's4', task: '主任务', model: 'fixture'));
    expect(result.error, isNull);
    expect(requests, isNotEmpty);
    for (final List<String> contents in requests) {
      expect(contents, contains('补充约束'));
    }
    expect(registry.activity('s4')['message_delivery'], <String, int>{
      'pending': 0,
      'delivered': 1,
      'undelivered': 0,
    });
  });
  test('完成报告默认只给 600 字符摘要，需要时再取全文', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('emoji');
    registry.registerResult(
      AssistantSubAgentResult(
        id: 'emoji',
        text: List<String>.filled(3001, '😀').join(),
        toolCalls: 0,
        cancelled: false,
      ),
    );
    final Map<String, dynamic> summary = registry.activity('emoji');
    expect(
      (summary['text'] as String).runes.length,
      AssistantSubAgentRegistry.activityTextLimit,
    );
    expect(summary['textTruncated'], isTrue);
    expect(summary['totalCharacters'], 3001);
    // textLimit: 0 表示取全文。
    expect(
      (registry.activity('emoji', textLimit: 0)['text'] as String).runes.length,
      3001,
    );
    expect(registry.unread(), <String>['emoji']);
    registry.markRead('emoji');
    expect(registry.unread(), isEmpty);
  });
}
