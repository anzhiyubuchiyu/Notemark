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

/// 在读出版本与 CAS 提交之间插入一次真实数据库更新。
class _GoalService extends AssistantService {
  _GoalService({
    required super.paths,
    required super.secureStorage,
    required super.preferences,
  });

  Future<void> Function()? afterRead;

  @override
  Future<AssistantGoal?> activeGoal(
    String spaceId,
    String conversationId,
  ) async {
    final current = await super.activeGoal(spaceId, conversationId);
    final callback = afterRead;
    afterRead = null;
    await callback?.call();
    return current;
  }
}

/// 每轮立即收尾并记录调用次数的网关。
class _CountingGateway implements AssistantAgentGateway {
  int runs = 0;
  bool stopAtMaxTokens = false;
  bool stopAtTurnLimit = false;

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
    runs++;
    final String reply = '第 $runs 轮回复';
    await onMessage?.call(
      AssistantMessage(
        role: AssistantRole.assistant,
        content: reply,
        createdMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (stopAtMaxTokens) {
      yield const AssistantRunEvent(
        stopKind: 'max-tokens',
        stopReason: '达到输出上限',
        done: true,
      );
      return;
    }
    if (stopAtTurnLimit) {
      yield const AssistantRunEvent(
        error: assistantTurnLimitStopMessage,
        stopKind: 'turn-limit',
        done: true,
      );
      return;
    }
    yield AssistantRunEvent(text: reply, done: true);
  }

  @override
  Future<void> close() async {}
}

void main() {
  ({_GoalService service, _CountingGateway gateway, NotemarkV2PathsImpl paths})
  createService() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_goal_round_',
    );
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final service = _GoalService(
      paths: paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    final _CountingGateway gateway = _CountingGateway();
    service.gatewayFactory = (AiProviderConfig _) => gateway;
    addTearDown(() {
      service.dispose();
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上数据库句柄可能仍被占用，临时目录交由系统清理。
      }
    });
    return (service: service, gateway: gateway, paths: paths);
  }

  Future<void> saveGoal(
    NotemarkV2PathsImpl paths,
    AssistantGoal goal, {
    String conversationId = 'c1',
  }) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      await SqliteAssistantGoalStore(database).saveGoal(conversationId, goal);
    } finally {
      database.close();
    }
  }

  AssistantGoal goal({
    int roundsStarted = 0,
    int maxGoalRounds = 8,
    AssistantGoalActivation activation = AssistantGoalActivation.armed,
  }) => AssistantGoal(
    id: 'goal-1',
    title: '整理项目文档',
    description: '完成目录与索引',
    createdMs: 1,
    updatedMs: 1,
    roundsStarted: roundsStarted,
    maxGoalRounds: maxGoalRounds,
    activation: activation,
  );

  Future<void> waitFor(bool Function() condition) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!condition() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> pause() =>
      Future<void>.delayed(const Duration(milliseconds: 250));

  test('子树仍有运行时目标续轮保持静默，全部结束后恰好续一轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal(maxGoalRounds: 1));
    env.service
        .subAgentRegistryFor('s1')
        .registerStart('sub-1', conversationId: 'c1', task: '任务 A');
    env.service
        .subAgentRegistryFor('s1')
        .registerStart('sub-2', conversationId: 'c1', task: '任务 B');

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '开始目标',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();
    expect(env.gateway.runs, 1, reason: '两个子代理都未结束时不得开目标续轮');
    expect(
      (await env.service.activeGoal('s1', 'c1'))!.roundsStarted,
      0,
      reason: '没有真正开轮时轮次不能提前消耗',
    );

    env.service
        .subAgentRegistryFor('s1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'sub-1',
            text: '完成 A',
            toolCalls: 0,
            cancelled: false,
          ),
        );
    await pause();
    expect(env.gateway.runs, 1, reason: '还有一个子代理在运行，继续静默');

    env.service
        .subAgentRegistryFor('s1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'sub-2',
            text: '完成 B',
            toolCalls: 0,
            cancelled: false,
          ),
        );
    await waitFor(() => env.gateway.runs >= 2);
    await pause();
    expect(env.gateway.runs, 2, reason: '子树静默后恰好续一轮');

    final List<AssistantGoal> goals = await env.service.listGoals('s1', 'c1');
    expect(goals.single.status, AssistantGoalStatus.blocked);
    expect(goals.single.roundsStarted, 1);
    expect(goals.single.blockedReason, contains('轮次上限'));
  });

  for (final duringCas in [false, true]) {
    test('目标版本在${duringCas ? '提交前' : '等待时'}变化，按最新版本只续一次', () async {
      final env = createService();
      final service = env.service;
      await service.createConversation('s1', id: 'c1', nowMs: 1);
      final initial = goal(maxGoalRounds: 1);
      await saveGoal(env.paths, initial);
      service
          .subAgentRegistryFor('s1')
          .registerStart('sub', conversationId: 'c1', task: '核对');
      await service
          .startTurn(
            spaceId: 's1',
            conversationId: 'c1',
            config: _config(),
            history: const [
              AssistantMessage(
                role: AssistantRole.user,
                content: '开始目标',
                createdMs: 1,
              ),
            ],
            continueGoal: true,
          )
          .done;
      await pause();
      expect(env.gateway.runs, 1);
      Future<void> edit() => saveGoal(
        env.paths,
        initial.copyWith(title: '核对新目标', revision: initial.revision + 1),
      );
      if (duringCas) {
        service.afterRead = edit;
      } else {
        await edit();
      }
      service
          .subAgentRegistryFor('s1')
          .registerResult(
            const AssistantSubAgentResult(
              id: 'sub',
              text: '已核对',
              toolCalls: 0,
              cancelled: false,
            ),
          );
      await waitFor(() => env.gateway.runs >= 2);
      await pause();
      expect(env.gateway.runs, 2);
      final saved = (await service.listGoals('s1', 'c1')).single;
      expect(saved.roundsStarted, 1);
      expect(saved.title, '核对新目标');
      expect(saved.status, AssistantGoalStatus.blocked);
      final messages = await service.messages('s1', 'c1');
      expect(
        messages.where((m) => m.content.contains('目标：核对新目标')),
        hasLength(1),
      );
    });
  }

  test('空闲会话在目标仍 active 时立即续一轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal(maxGoalRounds: 1));

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '开始目标',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await waitFor(() => env.gateway.runs >= 2);
    expect(env.gateway.runs, 2, reason: '运行结束且无其它工作在跑时应开下一轮');
  });

  test('输出上限结束本轮时暂停自动续轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal());
    env.gateway.stopAtMaxTokens = true;

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '开始目标',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();

    expect(env.gateway.runs, 1);
    final AssistantGoal? active = await env.service.activeGoal('s1', 'c1');
    expect(active, isNotNull);
    expect(active!.activation, AssistantGoalActivation.disarmed);
    expect(active.roundsStarted, 0);
  });

  test('activation=disarmed 时不自动开轮，目标状态保持不变', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(
      env.paths,
      goal(activation: AssistantGoalActivation.disarmed),
    );

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '先看看现状',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();

    expect(env.gateway.runs, 1);
    final AssistantGoal? active = await env.service.activeGoal('s1', 'c1');
    expect(active, isNotNull);
    expect(active!.status, AssistantGoalStatus.active);
    expect(active.activation, AssistantGoalActivation.disarmed);
    expect(active.roundsStarted, 0);
  });

  test('activation=disarmed 时轮次上限截断也不会自动续行', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(
      env.paths,
      goal(activation: AssistantGoalActivation.disarmed, maxGoalRounds: 3),
    );
    env.gateway.stopAtTurnLimit = true;

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '开始目标',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();

    expect(env.gateway.runs, 1);
    expect(env.service.pendingCount('s1', 'c1'), 0);
    final AssistantGoal? active = await env.service.activeGoal('s1', 'c1');
    expect(active, isNotNull);
    expect(active!.activation, AssistantGoalActivation.disarmed);
    expect(active.roundsStarted, 0);
  });

  test('轮次已用尽时目标记为 blocked，不抛异常也不开轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal(roundsStarted: 1, maxGoalRounds: 1));

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(role: AssistantRole.user, content: '继续', createdMs: 1),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();

    expect(env.gateway.runs, 1, reason: '达到上限不得再开目标轮');
    final List<AssistantGoal> goals = await env.service.listGoals('s1', 'c1');
    expect(goals.single.status, AssistantGoalStatus.blocked);
    expect(goals.single.blockedReason, contains('已达到自动续跑轮次上限'));
  });

  test('等待期间目标被暂停时丢弃待开续轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal(maxGoalRounds: 3));
    env.service
        .subAgentRegistryFor('s1')
        .registerStart('sub-1', conversationId: 'c1', task: '任务 A');

    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: const <AssistantMessage>[
        AssistantMessage(
          role: AssistantRole.user,
          content: '开始目标',
          createdMs: 1,
        ),
      ],
      continueGoal: true,
    );
    await runner.done;
    await pause();
    expect(env.gateway.runs, 1);

    await env.service.setGoalStatus(
      's1',
      'c1',
      'goal-1',
      AssistantGoalStatus.paused,
    );
    env.service
        .subAgentRegistryFor('s1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'sub-1',
            text: '完成 A',
            toolCalls: 0,
            cancelled: false,
          ),
        );
    await pause();

    expect(env.gateway.runs, 1, reason: '目标已暂停，待开续轮必须作废');
    final List<AssistantGoal> goals = await env.service.listGoals('s1', 'c1');
    expect(goals.single.status, AssistantGoalStatus.paused);
    expect(goals.single.roundsStarted, 0);
  });

  test('用户输入先执行，续轮输入排在其后', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal(maxGoalRounds: 2));
    env.service
        .subAgentRegistryFor('s1')
        .registerStart('sub-1', conversationId: 'c1', task: '任务 A');

    final AssistantMessage start = AssistantMessage(
      role: AssistantRole.user,
      content: '开始目标',
      createdMs: 1,
    );
    await env.service.append('s1', 'c1', start, nowMs: 1);
    final runner = env.service.startTurn(
      spaceId: 's1',
      conversationId: 'c1',
      config: _config(),
      history: <AssistantMessage>[start],
      continueGoal: true,
    );
    await runner.done;
    await pause();
    expect(env.gateway.runs, 1);

    env.service.enqueue(
      spaceId: 's1',
      conversationId: 'c1',
      text: '用户补充：先看 A 部分',
    );
    await waitFor(() => env.gateway.runs >= 2);
    expect(env.gateway.runs, 2, reason: '用户输入先执行');

    env.service
        .subAgentRegistryFor('s1')
        .registerResult(
          const AssistantSubAgentResult(
            id: 'sub-1',
            text: '完成 A',
            toolCalls: 0,
            cancelled: false,
          ),
        );
    await waitFor(() => env.gateway.runs >= 3);
    await pause();

    final List<AssistantMessage> history = await env.service.messages(
      's1',
      'c1',
    );
    final List<String> userTexts = <String>[
      for (final AssistantMessage message in history)
        if (message.role == AssistantRole.user) message.content,
    ];
    final int startIndex = userTexts.indexOf('开始目标');
    final int supplementIndex = userTexts.indexOf('用户补充：先看 A 部分');
    final int roundIndex = userTexts.indexWhere(
      (String text) => text.startsWith('<goal_round>'),
    );
    expect(startIndex, 0);
    expect(supplementIndex, greaterThan(startIndex));
    expect(roundIndex, greaterThan(supplementIndex), reason: '续轮输入排在用户输入之后');
    expect(userTexts[roundIndex], contains('轮次：1/2'));
  });

  test('服务销毁时同步暂停所有目标的自动续轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal());

    env.service.dispose();

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      env.paths.databaseFile('s1'),
    );
    try {
      final List<AssistantGoal> goals = await SqliteAssistantGoalStore(database)
          .listGoals('c1');
      expect(goals.single.status, AssistantGoalStatus.active);
      expect(goals.single.activation, AssistantGoalActivation.disarmed);
      expect(goals.single.roundsStarted, 0);
    } finally {
      database.close();
    }
  });

  test('setGoalActivation 可以暂停与恢复自动续轮', () async {
    final ({
      AssistantService service,
      _CountingGateway gateway,
      NotemarkV2PathsImpl paths,
    })
    env = createService();
    await env.service.createConversation('s1', id: 'c1', nowMs: 1);
    await saveGoal(env.paths, goal());

    await env.service.setGoalActivation(
      's1',
      'c1',
      AssistantGoalActivation.disarmed,
    );
    AssistantGoal? active = await env.service.activeGoal('s1', 'c1');
    expect(active!.activation, AssistantGoalActivation.disarmed);

    await env.service.setGoalActivation(
      's1',
      'c1',
      AssistantGoalActivation.armed,
    );
    active = await env.service.activeGoal('s1', 'c1');
    expect(active!.activation, AssistantGoalActivation.armed);
  });
}
