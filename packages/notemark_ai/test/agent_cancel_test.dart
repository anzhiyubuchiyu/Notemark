import 'dart:async';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

import 'fixtures/pi_worker_fixture.dart';

/// 取消只 abort 当前运行；会话与后续运行不受影响。
void main() {
  late PiWorkerGateway gateway;
  setUp(() {
    gateway = PiWorkerGateway(
      config: fixtureConfig,
      workerScript: fixtureWorkerScript,
    );
  });
  tearDown(() => gateway.close());

  test('运行中取消返回取消事件且不执行工具', () async {
    final FixtureExecutor executor = FixtureExecutor();
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final Completer<void> entered = Completer<void>();
    final Completer<List<AssistantMessage>> blocked =
        Completer<List<AssistantMessage>>();
    final Future<List<AssistantRunEvent>> future = gateway
        .runAgent(
          fixtureRequest(),
          executor: executor,
          maxTurns: 3,
          maxRepeatedCalls: 2,
          session: fixtureSession('cancel'),
          input: fixtureUserInput('取消'),
          cancellation: cancellation,
          prepareInject: () {
            entered.complete();
            return blocked.future;
          },
        )
        .toList();
    await entered.future.timeout(const Duration(seconds: 8));
    cancellation.cancel();
    final List<AssistantRunEvent> events = await future.timeout(
      const Duration(seconds: 5),
    );
    expect(events.last.cancelled, isTrue);
    expect(executor.calls, isEmpty);
    blocked.complete(const <AssistantMessage>[]);
  });

  test('取消后同一会话可以继续运行', () async {
    final AssistantRunCancellation cancellation = AssistantRunCancellation()
      ..cancel();
    final List<AssistantRunEvent> cancelled = await gateway
        .runAgent(
          fixtureRequest(),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: fixtureSession('cancel-resume'),
          cancellation: cancellation,
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(cancelled.single.cancelled, isTrue);

    final List<AssistantRunEvent> resumed = await gateway
        .runAgent(
          fixtureRequest(content: '继续'),
          executor: FixtureExecutor(),
          maxTurns: 2,
          maxRepeatedCalls: 2,
          session: fixtureSession('cancel-resume'),
          input: fixtureUserInput('继续'),
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(resumed.last.done, isTrue);
    expect(resumed.any((event) => event.error != null), isFalse);
  });

  test('取消句柄互不影响', () {
    final AssistantRunCancellation first = AssistantRunCancellation();
    first.cancel();
    expect(first.isCancelled, isTrue);
    expect(first.whenCancelled, completes);
    expect(AssistantRunCancellation().isCancelled, isFalse);
  });
}
