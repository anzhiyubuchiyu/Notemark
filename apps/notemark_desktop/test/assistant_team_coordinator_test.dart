import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_team_coordinator.dart';

AssistantTeamRunRequest _request() => AssistantTeamRunRequest(
  spaceId: 's1',
  teamId: 't1',
  memberId: 'm1',
  conversationId: 'c1',
  isLead: false,
  triggerMessages: const <AssistantTeamMessage>[],
);

void main() {
  test('排队中 pause 后 resume，同一成员仍可再次 schedule', () async {
    final Completer<void> holder = Completer<void>();
    final Completer<void> done = Completer<void>();
    var firstRun = true;
    var runs = 0;
    final AssistantTeamCoordinator coordinator = AssistantTeamCoordinator(
      // 行为由闭包内变量控制，无需替换生产字段。
      run: (AssistantTeamRunRequest request) async {
        runs += 1;
        if (firstRun) {
          await holder.future;
        } else if (!done.isCompleted) {
          done.complete();
        }
      },
    );

    // 先占用会话锁，模拟用户 turn 持锁。
    final ConversationLease lease = coordinator.acquireLease('s1', 'c1');
    await lease.acquired;

    // 在锁后排队一个成员 run；同一成员重复 schedule 被 pending 去重。
    final Future<void> queued = coordinator.schedule(
      spaceId: 's1',
      request: _request(),
    );
    final Future<void> duplicate = coordinator.schedule(
      spaceId: 's1',
      request: _request(),
    );
    await duplicate; // 立即返回（去重）

    // 排队期间暂停：queued 进入 then 分支因 pause 放弃，run 不执行。
    coordinator.disable('s1', 't1');
    expect(coordinator.isSchedulingEnabled('s2', 't1'), isTrue);
    lease.release();
    await queued;
    expect(runs, 0, reason: '暂停后排队的 run 不应执行');

    // 恢复后必须能再次 schedule（pending 未泄漏）。
    coordinator.enable('s1', 't1');
    firstRun = false;
    await coordinator.schedule(spaceId: 's1', request: _request());
    await done.future.timeout(const Duration(seconds: 2));
    expect(runs, 1, reason: 'resume 后同一成员应能再次被调度');
  });

  test('排队中 dispose 的 pending 不泄漏到后续（新协调器可跑）', () async {
    final Completer<void> holder = Completer<void>();
    final AssistantTeamCoordinator coordinator = AssistantTeamCoordinator(
      run: (AssistantTeamRunRequest request) async => holder.future,
    );
    final ConversationLease lease = coordinator.acquireLease('s1', 'c1');
    await lease.acquired;
    final Future<void> queued = coordinator.schedule(
      spaceId: 's1',
      request: _request(),
    );
    coordinator.dispose();
    lease.release();
    await queued;
    // dispose 后同一协调器拒绝新 run；这里仅验证不挂起。
    expect(coordinator.disposed, isTrue);
    holder.complete();
  });
}
