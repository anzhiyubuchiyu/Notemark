import 'dart:async';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

import 'fixtures/pi_worker_fixture.dart';

/// 卡死链路回归：工具/宿主回调超时、取消中止、worker 异常退出与停滞看门狗
/// 都必须让本轮以工具结果或轮次错误收尾，而不是永久停在「调用中」。
void main() {
  PiWorkerGateway gatewayWith({
    Duration toolTimeout = const Duration(minutes: 1),
    Duration requestTimeout = const Duration(seconds: 30),
    Duration stallTimeout = const Duration(minutes: 2),
    Duration cancelGrace = const Duration(seconds: 10),
    List<AssistantWireRecord>? wires,
  }) => PiWorkerGateway(
    config: fixtureConfig,
    workerScript: fixtureWorkerScript,
    onWireRecord: (_, record) async => wires?.add(record),
    toolTimeout: toolTimeout,
    requestTimeout: requestTimeout,
    stallTimeout: stallTimeout,
    cancelGrace: cancelGrace,
    writeTimeout: const Duration(seconds: 10),
  );

  /// 带 lookup 工具声明的请求；模型名决定夹具走哪条卡死分支。
  ChatRequest modelRequest(String model, {bool withTools = true}) =>
      ChatRequest(
        model: model,
        messages: <AssistantMessage>[
          const AssistantMessage(role: AssistantRole.user, content: '执行命令'),
        ],
        tools: withTools
            ? const <AssistantTool>[
                AssistantTool(
                  name: 'lookup',
                  description: 'Fixture lookup',
                  parameters: <String, dynamic>{
                    'type': 'object',
                    'properties': <String, dynamic>{},
                  },
                ),
              ]
            : const <AssistantTool>[],
      );

  AssistantPiSessionRef sessionFor(String conversationId) =>
      AssistantPiSessionRef(conversationId: conversationId, agentDir: 'agent');

  Future<void> waitFor(
    bool Function() predicate, {
    Duration timeout = const Duration(seconds: 8),
    String reason = '等待条件超时',
  }) async {
    final Stopwatch watch = Stopwatch()..start();
    while (!predicate()) {
      if (watch.elapsed > timeout) {
        throw StateError(reason);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('工具执行超时以工具错误结果回报，不会永久停在调用中', () async {
    final PiWorkerGateway gateway = gatewayWith(
      toolTimeout: const Duration(milliseconds: 500),
      // 停滞看门狗不参与本场景，避免掩盖工具期限。
      stallTimeout: const Duration(minutes: 2),
    );
    addTearDown(gateway.close);
    final HangingExecutor executor = HangingExecutor();
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          modelRequest('tool-hang'),
          executor: executor,
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-hang'),
          input: fixtureUserInput('执行命令'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(executor.calls.single.name, 'lookup');
    // 工具结果必须回到事件流（界面卡片据此结束「调用中」）。
    final AssistantRunEvent toolEvent = events.firstWhere(
      (AssistantRunEvent event) =>
          event.toolCallId == 'call-hang' && event.toolResult.isNotEmpty,
    );
    expect(toolEvent.toolResult, contains('超时'));
    expect(toolEvent.toolStatus, contains('失败'));
    expect(events.last.done, isTrue);
    // 工具失败不是轮次错误：模型会看到失败结果并继续对话。
    expect(
      events.any((AssistantRunEvent event) => event.error != null),
      isFalse,
    );
    expect(gateway.activeRunCount, 0);
  });

  test('取消立即中止挂起的工具并回报取消，随后同一会话可继续', () async {
    final PiWorkerGateway gateway = gatewayWith(
      toolTimeout: const Duration(seconds: 30),
      cancelGrace: const Duration(seconds: 5),
    );
    addTearDown(gateway.close);
    final HangingExecutor executor = HangingExecutor();
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Future<List<AssistantRunEvent>> collected = gateway
        .runAgent(
          modelRequest('tool-hang'),
          executor: executor,
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-cancel'),
          input: fixtureUserInput('执行命令'),
          cancellation: cancellation,
        )
        .toList();
    await executor.entered.future.timeout(const Duration(seconds: 8));
    final Stopwatch watch = Stopwatch()..start();
    cancellation.cancel();
    final List<AssistantRunEvent> events = await collected.timeout(
      const Duration(seconds: 5),
    );
    watch.stop();
    // 取消不等底层工具/进程自然结束。
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(events.last.cancelled, isTrue);
    expect(gateway.activeRunCount, 0);

    // 取消后 worker 仍能服务同一会话。
    final List<AssistantRunEvent> resumed = await gateway
        .runAgent(
          fixtureRequest(content: '继续'),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-cancel'),
          input: fixtureUserInput('继续'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(resumed.last.done, isTrue);
    expect(
      resumed.any((AssistantRunEvent event) => event.error != null),
      isFalse,
    );
  });

  test('取消后 worker 无应答时按宽限期强制重置，后续运行可恢复', () async {
    final wires = <AssistantWireRecord>[];
    final PiWorkerGateway gateway = gatewayWith(
      wires: wires,
      toolTimeout: const Duration(seconds: 30),
      cancelGrace: const Duration(milliseconds: 300),
    );
    addTearDown(gateway.close);
    final HangingExecutor executor = HangingExecutor();
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Future<List<AssistantRunEvent>> collected = gateway
        .runAgent(
          modelRequest('deaf-cancel'),
          executor: executor,
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-deaf-cancel'),
          input: fixtureUserInput('执行命令'),
          cancellation: cancellation,
        )
        .toList();
    await executor.entered.future.timeout(const Duration(seconds: 8));
    cancellation.cancel();
    final List<AssistantRunEvent> events = await collected.timeout(
      const Duration(seconds: 5),
    );
    expect(events.last.cancelled, isTrue);
    expect(wires.single.diagnostics?['requestId'], 'cancel-id');
    expect(wires.single.diagnostics?['stopReason'], 'aborted');
    expect(wires.single.requestBody, isEmpty);
    // 宽限期过后仍未收到 end：强制重置 worker，避免该会话永久处于 processing。
    await waitFor(() => !gateway.workerRunning, reason: '取消宽限期后 worker 未被重置');

    final List<AssistantRunEvent> resumed = await gateway
        .runAgent(
          fixtureRequest(content: '恢复'),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-deaf-cancel'),
          input: fixtureUserInput('恢复'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(resumed.last.done, isTrue);
    expect(
      resumed.any((AssistantRunEvent event) => event.error != null),
      isFalse,
    );
  });

  test('工具执行中 worker 异常退出时挂起请求立即 settle 并以轮次错误回报', () async {
    final PiWorkerGateway gateway = gatewayWith(
      toolTimeout: const Duration(seconds: 30),
    );
    addTearDown(gateway.close);
    final HangingExecutor executor = HangingExecutor();
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          modelRequest('exit-mid-tool'),
          executor: executor,
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-exit'),
          input: fixtureUserInput('执行命令'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(executor.calls.single.name, 'lookup');
    expect(events.last.error, contains('退出'));
    expect(events.last.done, isTrue);
    expect(gateway.activeRunCount, 0);
    expect(gateway.workerRunning, isFalse);

    // 挂起请求已 settle，worker 已重置：同一网关可以重新拉起并继续运行。
    final List<AssistantRunEvent> resumed = await gateway
        .runAgent(
          fixtureRequest(content: '恢复'),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-exit'),
          input: fixtureUserInput('恢复'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(resumed.last.done, isTrue);
  });

  test('worker 静默退出（code 0）也以轮次错误收尾而不是挂住', () async {
    final PiWorkerGateway gateway = gatewayWith();
    addTearDown(gateway.close);
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          modelRequest('silent-exit', withTools: false),
          executor: FixtureExecutor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: sessionFor('tool-silent-exit'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(events.last.error, contains('退出'));
    expect(events.last.done, isTrue);
  });

  test('worker 长时间无输出时由停滞看门狗结束本轮并重置', () async {
    final PiWorkerGateway gateway = gatewayWith(
      stallTimeout: const Duration(milliseconds: 400),
    );
    addTearDown(gateway.close);
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          modelRequest('stall', withTools: false),
          executor: FixtureExecutor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: sessionFor('tool-stall'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(events.last.error, contains('长时间没有进展'));
    expect(events.last.done, isTrue);
    expect(gateway.workerRunning, isFalse);

    // 重置后重新拉起 worker 即可恢复对话。
    final List<AssistantRunEvent> resumed = await gateway
        .runAgent(
          fixtureRequest(content: '恢复'),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: sessionFor('tool-stall'),
          input: fixtureUserInput('恢复'),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(resumed.last.done, isTrue);
  });

  test('非工具宿主回调超时作为轮次错误回报', () async {
    final PiWorkerGateway gateway = gatewayWith(
      requestTimeout: const Duration(milliseconds: 400),
    );
    addTearDown(gateway.close);
    final Completer<List<AssistantMessage>> blocked =
        Completer<List<AssistantMessage>>();
    final List<AssistantRunEvent> events = await gateway
        .runAgent(
          modelRequest('fixture', withTools: false),
          executor: FixtureExecutor(),
          maxTurns: 1,
          maxRepeatedCalls: 1,
          session: sessionFor('tool-request-timeout'),
          input: fixtureUserInput('慢注入'),
          prepareInject: () => blocked.future,
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(events.last.error, contains('prepare'));
    expect(events.last.error, contains('超时'));
    expect(events.last.done, isTrue);
    blocked.complete(const <AssistantMessage>[]);
  });
}

/// 永不返回的工具执行器：模拟 bash/领域工具卡住。
class HangingExecutor implements AssistantToolExecutor {
  final List<AssistantToolCall> calls = <AssistantToolCall>[];
  final Completer<void> entered = Completer<void>();

  @override
  Future<String> execute(AssistantToolCall call) {
    calls.add(call);
    if (!entered.isCompleted) {
      entered.complete();
    }
    return Completer<String>().future;
  }
}
