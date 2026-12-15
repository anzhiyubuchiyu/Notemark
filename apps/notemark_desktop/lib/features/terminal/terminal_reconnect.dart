/// 断线重连策略：网络抖动导致 ssh 断开时自动重连，并对失败做退避。
///
/// 只对 SSH 会话生效：本地终端退出通常意味着用户结束了程序，自动拉起
/// 反而会让人困惑。策略集中在 [TerminalReconnectPolicy]，界面与助手都能读取
/// 当前状态并向用户解释「正在第几次重连」。
class TerminalReconnectPolicy {
  const TerminalReconnectPolicy({
    this.enabled = true,
    this.maxAttempts = 5,
    this.initialDelay = const Duration(seconds: 2),
    this.maxDelay = const Duration(seconds: 30),
  });

  /// 关闭后 ssh 断开只保留退出状态，不自动重连。
  final bool enabled;

  /// 连续失败的最大尝试次数；超过后停在已退出状态，等用户手动重连。
  final int maxAttempts;

  /// 首次重连前的等待时间，之后按 2 倍指数增长。
  final Duration initialDelay;

  /// 退避上限。
  final Duration maxDelay;

  /// 第 [attempt] 次（从 1 开始）重连前的等待时间。
  Duration delayFor(int attempt) {
    final int exponent = (attempt - 1).clamp(0, 16);
    final Duration raw = initialDelay * (1 << exponent);
    return raw > maxDelay ? maxDelay : raw;
  }
}

/// 会话的重连状态；供工具栏与列表展示「重连中 / 重连失败」。
enum TerminalReconnectPhase {
  /// 不在重连流程里。
  idle(''),

  /// 已排定重连，正在等待退避时间。
  waiting('等待重连'),

  /// 重连已经把新进程拉起来，等待它重新登录。
  connecting('重连中'),

  /// 达到最大尝试次数。
  failed('重连失败');

  const TerminalReconnectPhase(this.label);

  final String label;
}

/// 一次重连尝试的可观测状态。
class TerminalReconnectState {
  const TerminalReconnectState({
    this.phase = TerminalReconnectPhase.idle,
    this.attempt = 0,
    this.nextAttemptAtMs,
    this.message,
  });

  final TerminalReconnectPhase phase;

  /// 已经尝试过的次数（从 1 开始，idle 时为 0）。
  final int attempt;

  /// 下一次重连的预计时刻；仅 [TerminalReconnectPhase.waiting] 时有值。
  final int? nextAttemptAtMs;

  /// 失败原因或给用户的说明。
  final String? message;

  bool get isActive =>
      phase != TerminalReconnectPhase.idle &&
      phase != TerminalReconnectPhase.failed;

  bool get isWaiting => phase == TerminalReconnectPhase.waiting;

  /// 距离下一次重连还有多少毫秒；不在等待时为 0。
  int remainingMs(int nowMs) {
    final int? target = nextAttemptAtMs;
    if (target == null) {
      return 0;
    }
    final int remaining = target - nowMs;
    return remaining < 0 ? 0 : remaining;
  }

  TerminalReconnectState copyWith({
    TerminalReconnectPhase? phase,
    int? attempt,
    int? nextAttemptAtMs,
    bool clearNextAttempt = false,
    String? message,
    bool clearMessage = false,
  }) {
    return TerminalReconnectState(
      phase: phase ?? this.phase,
      attempt: attempt ?? this.attempt,
      nextAttemptAtMs: clearNextAttempt
          ? null
          : (nextAttemptAtMs ?? this.nextAttemptAtMs),
      message: clearMessage ? null : (message ?? this.message),
    );
  }

  static const TerminalReconnectState idle = TerminalReconnectState();
}
