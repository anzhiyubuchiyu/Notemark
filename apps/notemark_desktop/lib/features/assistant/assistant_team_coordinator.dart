import 'dart:async';

import 'package:notemark_ai/notemark_ai.dart';

/// 会话独占租约：用户 turn 与团队自动 run 共用同一把锁。
class ConversationLease {
  const ConversationLease({required this.acquired, required this.release});

  final Future<void> acquired;
  final void Function() release;
}

/// 一次团队自动运行的请求：身份由宿主给定，initialMessages 是新消息事件，
/// 绝不是历史最后一条用户请求的重放。
class AssistantTeamRunRequest {
  const AssistantTeamRunRequest({
    required this.spaceId,
    required this.teamId,
    required this.memberId,
    required this.conversationId,
    required this.isLead,
    required this.triggerMessages,
  });

  final String spaceId;
  final String teamId;
  final String memberId;
  final String conversationId;
  final bool isLead;
  final List<AssistantTeamMessage> triggerMessages;
}

/// 团队自动调度协调器：只负责何时触发哪些稳定会话的自动 run、串行化与可观测性；
/// 真正的模型运行由 AssistantService 注入的 [run] 回调完成。
class AssistantTeamCoordinator {
  AssistantTeamCoordinator({required this.run});

  /// 执行一次自动 run；由 AssistantService 注入（内部复用 AssistantAgentRuntime）。
  final Future<void> Function(AssistantTeamRunRequest request) run;

  final Map<String, int> _activeByConversation = <String, int>{};
  final Map<String, Future<void>> _tailByConversation =
      <String, Future<void>>{};
  final Set<String> _pendingMembers = <String>{};

  /// 每个空间内独立控制团队调度，暂停或关闭后停止自动唤醒。
  final Set<(String, String)> _disabledTeams = {};

  bool _disposed = false;
  Future<void>? _shutdown;

  void enable(String spaceId, String teamId) =>
      _disabledTeams.remove((spaceId, teamId));
  void disable(String spaceId, String teamId) =>
      _disabledTeams.add((spaceId, teamId));

  bool isSchedulingEnabled(String spaceId, String teamId) =>
      !_disabledTeams.contains((spaceId, teamId));

  bool get disposed => _disposed;

  /// 同一 key 上串行排队：用户 turn 与自动 run 不会并发使用同一 Pi 会话。
  /// key 用 spaceId+conversationId，避免不同空间同名会话串扰。
  Future<void> schedule({
    required String spaceId,
    required AssistantTeamRunRequest request,
  }) async {
    if (_disposed || !isSchedulingEnabled(spaceId, request.teamId)) return;
    final String memberKey = '$spaceId:${request.teamId}:${request.memberId}';
    if (!_pendingMembers.add(memberKey)) return;
    final String key = '$spaceId:${request.conversationId}';
    // 上一段无论成功或失败都不污染后续链。
    final Future<void> previous =
        _tailByConversation[key]?.catchError((Object _) {}) ??
        Future<void>.value();
    final Future<void> next = previous.then((_) async {
      // pending 只表示"排队去重"：一旦轮到执行（或已暂停/关闭而放弃），立即清除，
      // 让活动态由会话锁与成员 busy 保障，而不是被 pending 标记贯穿整个 run。
      if (_disposed || !isSchedulingEnabled(spaceId, request.teamId)) {
        _pendingMembers.remove(memberKey);
        return;
      }
      _pendingMembers.remove(memberKey);
      final int count = _activeByConversation[key] ?? 0;
      _activeByConversation[key] = count + 1;
      try {
        await run(request);
      } catch (_) {
        // 后台调度入口：错误已在 _runTeamAuto 持久为 failed，此处吞掉避免未捕获异常。
      } finally {
        final int after = (_activeByConversation[key] ?? 1) - 1;
        if (after <= 0) {
          _activeByConversation.remove(key);
        } else {
          _activeByConversation[key] = after;
        }
      }
    });
    _tailByConversation[key] = next;
    await next;
    // 链尾执行完且无活跃运行：清理该会话的空 future，避免会话键永久累积。
    if ((_activeByConversation[key] ?? 0) == 0 &&
        identical(_tailByConversation[key], next)) {
      _tailByConversation.remove(key);
    }
  }

  /// 用户 turn 用：获取保持型租约，await acquired 后独占会话，结束时调用 release。
  ConversationLease acquireLease(String spaceId, String conversationId) {
    final String key = '$spaceId:$conversationId';
    final Future<void> previous =
        _tailByConversation[key]?.catchError((Object _) {}) ??
        Future<void>.value();
    final Completer<void> held = Completer<void>();
    _tailByConversation[key] = previous.then((_) => held.future);
    return ConversationLease(
      acquired: previous,
      release: () {
        if (!held.isCompleted) held.complete();
      },
    );
  }

  /// 关闭调度并等待当前所有会话链收尾。
  ///
  /// 只把 [_disposed] 置真会让已经获得租约的 run 继续写库；服务关闭数据库前
  /// 必须等待这些链完成。关闭后不再接受新的 schedule。
  Future<void> shutdown() => _shutdown ??= _shutdownNow();

  Future<void> _shutdownNow() async {
    _disposed = true;
    final List<Future<void>> tails = _tailByConversation.values.toList();
    await Future.wait<void>(
      tails.map((Future<void> tail) => tail.catchError((Object _) {})),
    );
    _pendingMembers.clear();
    _tailByConversation.clear();
    _activeByConversation.clear();
  }

  void dispose() {
    unawaited(shutdown());
  }
}
