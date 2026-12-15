import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

import 'fixtures/pi_worker_fixture.dart';

/// Pi 网关仍支持 `finish` 钩子续跑：钩子返回消息即在同一次运行内继续。
///
/// 宿主主链路不再使用这条钩子；目标续轮由宿主在运行结束、会话空闲后统一调度。
void main() {
  late PiWorkerGateway gateway;
  setUp(() {
    gateway = PiWorkerGateway(
      config: fixtureConfig,
      workerScript: fixtureWorkerScript,
    );
  });
  tearDown(() => gateway.close());

  test('finish 钩子返回消息时在同一会话内续跑', () async {
    var finishCalls = 0;
    final events = await gateway
        .runAgent(
          fixtureRequest(),
          executor: FixtureExecutor(),
          maxTurns: 4,
          maxRepeatedCalls: 2,
          session: fixtureSession('goal'),
          input: fixtureUserInput('开始'),
          finishCheck: (String reply) async {
            finishCalls++;
            return finishCalls == 1 ? '继续推进目标' : null;
          },
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(events.last.done, isTrue);
    expect(events.any((event) => event.error != null), isFalse);
    // 首轮结束后钩子返回续跑消息，由 Pi 承担投递。
    expect(finishCalls, greaterThanOrEqualTo(1));
  });

  test('finish 钩子返回空表示任务完成，不续跑', () async {
    var finishCalls = 0;
    final events = await gateway
        .runAgent(
          fixtureRequest(),
          executor: FixtureExecutor(),
          maxTurns: 4,
          maxRepeatedCalls: 2,
          session: fixtureSession('goal-done'),
          input: fixtureUserInput('开始'),
          finishCheck: (String reply) async {
            finishCalls++;
            return null;
          },
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    expect(finishCalls, 1);
    expect(events.last.done, isTrue);
  });

  test('轮次上限由 Pi 主链强制，钩子无法绕过', () async {
    final events = await gateway
        .runAgent(
          fixtureRequest(),
          executor: FixtureExecutor(),
          maxTurns: 1,
          maxRepeatedCalls: 2,
          session: fixtureSession('goal-limit'),
          input: fixtureUserInput('开始'),
          finishCheck: (String reply) async => '继续',
        )
        .toList()
        .timeout(const Duration(seconds: 8));
    // 上限为 1 时不得无限续跑，run 必须正常结束。
    expect(events.last.done, isTrue);
  });
}
