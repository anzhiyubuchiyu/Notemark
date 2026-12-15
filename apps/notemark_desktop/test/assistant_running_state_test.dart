import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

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

class _MemoryPreferences implements AssistantPreferencesPort {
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

AiProviderConfig _config() => const AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: 'model-x',
);

/// 立即完成一轮回复的网关。
class _CompletingGateway implements AssistantAgentGateway {
  @override
  Stream<ChatChunk> stream(ChatRequest request) async* {
    yield const ChatChunk(text: '', done: true);
  }

  @override
  Stream<AssistantRunEvent> runAgent(
    ChatRequest request, {
    required AssistantToolExecutor executor,
    required int maxRepeatedCalls,
    required int maxTurns,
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
    const String reply = '收到';
    await onMessage?.call(
      AssistantMessage(
        role: AssistantRole.assistant,
        content: reply,
        createdMs: 5,
      ),
    );
    yield const AssistantRunEvent(text: reply, done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_running_state_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  test('一轮运行会向运行态回调依次上报 true → false', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final List<(String, bool)> events = <(String, bool)>[];
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      onRunningChanged: (String id, bool running) => events.add((id, running)),
    );
    addTearDown(service.dispose);
    service.gatewayFactory = (AiProviderConfig _) => _CompletingGateway();

    await service.createConversation('s1', id: 'c1', nowMs: 1);
    final runner = service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '你好',
          createdMs: 10,
        ),
      ],
    );
    await runner.done;
    await service.waitForIdle('s1', 'c1');

    expect(
      events,
      containsAllInOrder(<(String, bool)>[('c1', true), ('c1', false)]),
      reason: '运行开始与结束都要上报，界面才有正确的运行/空闲状态',
    );
    expect(events.last, ('c1', false));
  });

  test('后台消息唤醒（空闲）同样上报运行态，而不是停留在空闲', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final List<(String, bool)> events = <(String, bool)>[];
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      onRunningChanged: (String id, bool running) => events.add((id, running)),
    );
    addTearDown(service.dispose);
    service.gatewayFactory = (AiProviderConfig _) => _CompletingGateway();
    await service.saveConfig(_config());
    await service.createConversation('s1', id: 'c1', nowMs: 1);

    // 空闲时投递唤醒：服务直接开一轮处理后台事件。
    await service.postAgentNotice(
      spaceId: 's1',
      conversationId: 'c1',
      agentName: '后台任务',
      text: '后台任务「测试」已完成。',
      wake: true,
    );
    await service.waitForIdle('s1', 'c1');

    expect(
      events,
      containsAllInOrder(<(String, bool)>[('c1', true), ('c1', false)]),
      reason: '后台唤醒也要上报运行态，页面才不会一直显示空闲',
    );
    expect(events.where((e) => e.$1 == 'c1' && e.$2).isNotEmpty, isTrue);
  });
}
