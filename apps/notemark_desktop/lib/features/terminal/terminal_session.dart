import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'ssh_hosts.dart';
import 'terminal_kind.dart';
import 'terminal_pty.dart';
import 'terminal_reconnect.dart';
import 'terminal_engine.dart';

/// 终端会话状态。
enum TerminalSessionStatus {
  starting('启动中'),
  running('运行中'),
  exited('已退出'),
  failed('启动失败');

  const TerminalSessionStatus(this.label);

  final String label;
}

/// 仅描述后端接收本次输入的情况，命令结果由程序输出或退出码确认。
enum TerminalInputResult { rejected, partial, sent }

enum TerminalImeMode {
  automatic('自动定位'),
  inline('跟随输入位置'),
  fixed('固定在底部');

  const TerminalImeMode(this.label);
  final String label;
}

/// 会话来源：人手动打开，或 AGENT 打开并跨工具调用保留（后台终端）。
enum TerminalOrigin {
  user('用户'),
  agent('后台');

  const TerminalOrigin(this.label);

  final String label;
}

/// 会话结束原因；通知模型时据此区分「自然退出」「被用户关闭」「AGENT 自己关闭」
/// 与「空闲超时回收」。
enum TerminalEndReason {
  exited('已退出'),
  failed('启动失败'),
  closedByUser('已被用户关闭'),
  closedByAgent('已由 AGENT 关闭'),
  closedForIdle('空闲超时回收');

  const TerminalEndReason(this.label);

  final String label;
}

/// 一次终端结束的不可变快照。
///
/// 由 [TerminalSessionsController] 在会话自然退出、启动失败或被关闭时发出；
/// 界面用它刷新列表，助手服务用它向发起会话的模型投递通知。快照携带有界屏幕
/// 尾部，不持有仍然存活的 [TerminalSession]，避免把已释放的 PTY 带出作用域。
@immutable
class TerminalSessionEnded {
  const TerminalSessionEnded({
    required this.id,
    required this.title,
    required this.kindLabel,
    required this.origin,
    required this.reason,
    required this.exitCode,
    required this.endedAtMs,
    required this.ownerSpaceId,
    required this.ownerConversationId,
    required this.tail,
  });

  final String id;
  final String title;
  final String kindLabel;
  final TerminalOrigin origin;
  final TerminalEndReason reason;
  final int? exitCode;
  final int endedAtMs;
  final String ownerSpaceId;
  final String ownerConversationId;

  /// 结束前最后若干行屏幕内容，已按行数与字节截断。
  final String tail;

  /// 是否需要通知发起它的会话：仅 AGENT 打开、带归属、且不是它自己关闭或启动失败。
  ///
  /// 启动失败已经作为工具结果同步返回给模型，再唤醒一轮只会重复同一条信息。
  bool get notifiesOwner =>
      origin == TerminalOrigin.agent &&
      ownerConversationId.isNotEmpty &&
      reason != TerminalEndReason.closedByAgent &&
      reason != TerminalEndReason.failed;
}

/// 一个终端会话：持有后端进程、VT 屏幕与状态，供页面与视图订阅。
///
/// 会话对象独立于页面存在：切换标签、翻页都不会结束正在运行的程序。
/// [TerminalOrigin.agent] 的会话是「后台终端」：由 AGENT 打开、跨工具调用
/// 保留，出现在终端页与助手活动栏的后台任务里，结束时可通知发起的会话。
class TerminalSession extends ChangeNotifier {
  TerminalSession({
    required this.id,
    required this.kind,
    required this.title,
    required this.columns,
    required this.lines,
    this.sshHost,
    this.password,
    this.launchSpec,
    this.origin = TerminalOrigin.user,
    this.ownerSpaceId = '',
    this.ownerConversationId = '',
    this.lifecycle = const TerminalLifecyclePolicy(),
    this.reconnect = const TerminalReconnectPolicy(),
    this.backendStarter,
    int? startedAtMs,
    int Function()? clockMs,
  }) : startedAtMs = startedAtMs ?? DateTime.now().millisecondsSinceEpoch,
       _clockMs = clockMs ?? _defaultClockMs {
    _lastActivityAtMs = this.startedAtMs;
    screen = TerminalEngine(
      columns: columns,
      lines: lines,
      onResponse: _handleTerminalResponse,
      onSyncChanged: _onSyncChanged,
    );
  }

  final String id;
  final TerminalKind kind;
  final SshHost? sshHost;

  /// SSH 口令：只留在本进程内存里，用于在密码提示出现时自动输入一次。
  final String? password;

  /// 启动参数：SSH 会话由页面按主机配置构造后传入。
  TerminalLaunchSpec? launchSpec;

  /// 会话来源。AGENT 打开的会话是后台终端，跨工具调用保留。
  /// 可由 [promoteToBackground] 从用户前台终端提升而来，因而可变。
  TerminalOrigin origin;

  /// 发起「后台终端」的空间与会话；人手动打开的会话为空。
  String ownerSpaceId;
  String ownerConversationId;

  /// 会话创建时刻与结束时刻（毫秒）。
  final int startedAtMs;
  int? endedAtMs;

  /// 轮询与空闲策略：档位间隔、空闲阈值与空闲回收阈值都在这里。
  final TerminalLifecyclePolicy lifecycle;

  /// 断线重连策略：SSH 会话在网络抖动断开后自动重连并做退避。
  final TerminalReconnectPolicy reconnect;

  /// 创建后端的函数；测试用它替换真实进程，重连因此不必真的拉起 ssh。
  final Future<TerminalBackend> Function(
    TerminalLaunchSpec spec,
    int columns,
    int lines,
  )?
  backendStarter;

  /// 可注入的毫秒时钟，测试用它控制空闲推进，避免真实等待。
  final int Function() _clockMs;

  static int _defaultClockMs() => DateTime.now().millisecondsSinceEpoch;

  /// 结束原因；运行中为空。
  TerminalEndReason? endReason;

  String title;
  int columns;
  int lines;

  late final TerminalEngine screen;
  TerminalImeMode imeMode = TerminalImeMode.automatic;
  bool allowClipboardWrite = false;

  void setInputOptions({TerminalImeMode? mode, bool? clipboard}) {
    if (_disposed || !userControlled) return;
    imeMode = mode ?? imeMode;
    allowClipboardWrite = clipboard ?? allowClipboardWrite;
    notifyListeners();
  }

  TerminalSessionStatus status = TerminalSessionStatus.starting;
  int? exitCode;
  String? errorMessage;

  /// 控制权与原对话的读取权限独立。接管只由用户的显式操作触发。
  bool _takenOver = false;
  bool get userControlled => !isAgentOwned || _takenOver;
  bool get agentControlled => !userControlled;
  bool get acceptsAgentInput =>
      agentControlled &&
      !_disposed &&
      _closing == null &&
      isRunning &&
      !_reconnectState.isActive &&
      _backend?.isRunning == true;

  String get statusLabel => _reconnectState.phase == TerminalReconnectPhase.idle
      ? status.label
      : _reconnectState.phase.label;
  bool get acceptsUserInput =>
      userControlled &&
      !_disposed &&
      _closing == null &&
      isRunning &&
      !_reconnectState.isActive;

  TerminalBackend? _backend;
  StreamSubscription<Uint8List>? _subscription;
  Timer? _notifyTimer;
  Timer? _syncTimeout;
  Timer? _pollingReviewTimer;
  Timer? _idleCloseTimer;
  Future<void>? _closing;
  bool _passwordSent = false;
  bool _disposed = false;
  bool _releasedToUser = false;
  bool _visible = false;
  late int _lastActivityAtMs;
  String _tail = '';

  /// 当前重连状态；非 SSH 会话或未触发过时为 [TerminalReconnectState.idle]。
  TerminalReconnectState _reconnectState = TerminalReconnectState.idle;

  /// 已连续尝试的重连次数，连接成功且稳定后清零。
  int _reconnectAttempt = 0;

  /// 等待退避的计时器。
  Timer? _reconnectTimer;

  /// 连接稳定计时：重连成功后存活超过该时长即认为网络恢复，重置退避次数。
  Timer? _reconnectSettleTimer;

  /// 空闲超时回收的请求回调：由会话集合注册，通过既有 close 路径结束会话。
  ///
  /// 独立创建的会话（测试、只读失败终态）不注册，因而永远不会被静默回收。
  void Function()? onIdleClose;

  bool get isRunning => status == TerminalSessionStatus.running;

  /// 当前重连状态：SSH 会话断线后自动重连的进度，供工具栏与会话列表展示。
  TerminalReconnectState get reconnectState => _reconnectState;

  bool get isSsh => sshHost != null;

  /// 终端画面当前是否被用户看到（页面可见且本会话被选中）。
  bool get isVisible => _visible;

  /// 最近一次输出或输入距今的毫秒数。
  int get idleMs {
    final int since = _clockMs() - _lastActivityAtMs;
    return since < 0 ? 0 : since;
  }

  /// 隐藏且空闲超过 [TerminalLifecyclePolicy.idleAfter]：轮询已进入空闲档。
  bool get isIdle =>
      isRunning && !_visible && idleMs >= lifecycle.idleAfter.inMilliseconds;

  /// 隐藏空闲是否已超过 [after]；供回收逻辑判断，不影响用户自己开的会话。
  bool isIdleBeyond(Duration after) =>
      isRunning && !_visible && idleMs >= after.inMilliseconds;

  /// 是否已超过策略里的空闲回收阈值；未配置（null）时始终为 false。
  bool get idleCloseExpired {
    final Duration? after = lifecycle.idleCloseAfter;
    return agentControlled && after != null && isIdleBeyond(after);
  }

  /// 当前轮询档位：可见且刚有活动为活跃档，隐藏后逐级降频，长时间静默进空闲档。
  TerminalPollingTier get pollingTier {
    final int idle = idleMs;
    if (_visible) {
      return idle < lifecycle.quietAfter.inMilliseconds
          ? TerminalPollingTier.active
          : TerminalPollingTier.quiet;
    }
    return idle < lifecycle.idleAfter.inMilliseconds
        ? TerminalPollingTier.background
        : TerminalPollingTier.idle;
  }

  /// 由终端视图报告可见性：重新可见时立即回活跃档并排空积压输出，
  /// 隐藏时按活动时间降频。
  void setVisible(bool visible) {
    if (_visible == visible) {
      return;
    }
    _visible = visible;
    _pollingReviewTimer?.cancel();
    _pollingReviewTimer = null;
    if (visible) {
      _lastActivityAtMs = _clockMs();
    }
    _applyPolling(pumpNow: visible);
  }

  /// 是否是 AGENT 打开且仍归它所有的后台终端。人接管后调用
  /// [releaseToUser] 把会话交给用户，此后不再出现在 AGENT 的后台任务里。
  bool get isAgentOwned => origin == TerminalOrigin.agent && !_releasedToUser;

  /// 是否已结束（自然退出或启动失败）。
  bool get hasEnded =>
      status == TerminalSessionStatus.exited ||
      status == TerminalSessionStatus.failed;

  /// 运行时长；已结束时取结束时刻。
  int get elapsedMs =>
      (endedAtMs ?? DateTime.now().millisecondsSinceEpoch) - startedAtMs;

  /// 会话副标题：SSH 显示 user@host:port，本地终端显示可执行程序。
  String get subtitle {
    final SshHost? host = sshHost;
    if (host != null) {
      return '${host.target}:${host.port}';
    }
    final TerminalLaunchSpec? spec = launchSpec;
    if (spec == null) {
      return kind.defaultTitle;
    }
    return spec.executable.split('\\').last;
  }

  /// 终端类型文案：SSH 统一为 SSH，本机显示具体 shell 名称。
  String get kindLabel => isSsh ? 'SSH' : kind.defaultTitle;

  /// 结束前最后 [maxLines] 行屏幕内容，最多保留 [maxChars] 个字符。
  ///
  /// [offset] 从尾部往前跳过若干行（0 表示不跳过），用于翻看更早的输出；
  /// 与 [maxLines] 配合可分段读取整块屏幕。
  String screenTail({int maxLines = 40, int maxChars = 4000, int offset = 0}) =>
      _screenSnapshot(
        maxLines: maxLines,
        maxChars: maxChars,
        offset: offset,
      ).text;

  /// 末行对象用于识别滚动后的同一行，包括内容相同的相邻行。
  ({String text, TerminalLine? last}) _screenSnapshot({
    required int maxLines,
    required int maxChars,
    int offset = 0,
  }) {
    if (maxChars <= 0) return (text: '', last: null);
    final limit = maxLines.clamp(1, 200);
    final tail = <String>[];
    TerminalLine? last;
    int skip = offset < 0 ? 0 : offset;
    final startRow = offset == 0 ? screen.windowStart : 0;
    for (
      int row = screen.scrollbackLength + screen.lines - 1;
      row >= startRow && tail.length < limit;
      row--
    ) {
      final current = screen.lineAt(row);
      final line = current.text;
      if (last == null && line.trim().isEmpty) continue;
      last ??= current;
      if (skip > 0) {
        skip--;
      } else {
        tail.add(line);
      }
    }
    final joined = tail.reversed.join('\n');
    if (joined.length <= maxChars) return (text: joined, last: last);
    int start = joined.length - maxChars;
    if (joined.codeUnitAt(start) & 0xfc00 == 0xdc00) start++;
    return (text: joined.substring(start), last: last);
  }

  ({
    int cursor,
    int count,
    int columns,
    int rows,
    int generation,
    String text,
    TerminalLine? last,
  })?
  _lastRead;

  int? get lastScreenCursor => _lastRead?.cursor;

  /// 按上一次尾屏的末行定位新增行。重绘、换屏、分页或缺少锚点时返回完整窗口。
  ({String text, String mode, int? cursor, String? reset}) readScreen({
    required int count,
    int offset = 0,
    int? since,
  }) {
    final frame = _screenSnapshot(
      maxLines: count,
      maxChars: 8000,
      offset: offset,
    );
    if (offset != 0) {
      return (text: frame.text, mode: 'full', cursor: null, reset: null);
    }
    final previous = _lastRead;
    final cleared = (previous?.generation ?? 0) != screen.clearGeneration;
    final cursor = screen.revision;
    _lastRead = screen.isAlternateScreen
        ? null
        : (
            cursor: cursor,
            count: count,
            columns: columns,
            rows: lines,
            generation: screen.clearGeneration,
            text: frame.text,
            last: frame.last,
          );
    if (!cleared &&
        previous != null &&
        _lastRead != null &&
        previous.cursor == since &&
        previous.count == count &&
        previous.columns == columns &&
        previous.rows == lines) {
      if (previous.cursor == cursor) {
        return (text: '', mode: 'unchanged', cursor: cursor, reset: null);
      }
      final anchor = previous.last == null
          ? null
          : screen.locate(previous.last!);
      if (anchor != null && frame.last != null) {
        final added = frame.last!.index - anchor;
        final rows = frame.text.split('\n');
        if (added >= 0 && added < rows.length) {
          final overlap = rows.length - added;
          final prefix = rows.take(overlap).join('\n');
          if (previous.text == prefix || previous.text.endsWith('\n$prefix')) {
            return (
              text: rows.skip(overlap).join('\n'),
              mode: added == 0 ? 'unchanged' : 'append',
              cursor: cursor,
              reset: null,
            );
          }
        }
      }
    }
    return (
      text: frame.text,
      mode: 'full',
      cursor: cursor,
      reset: cleared
          ? 'clear'
          : since != null
          ? 'reset'
          : null,
    );
  }

  /// 启动终端进程。
  ///
  /// [backend] 仅供测试注入；正常路径按启动参数创建后端。启动期间会话被关闭时，
  /// 迟到的后端会立即释放，不会把已结束的会话重新置为运行中。
  Future<void> start({
    TerminalLaunchSpec? spec,
    TerminalBackend? backend,
  }) async {
    if (_disposed) {
      return;
    }
    if (_closing != null || hasEnded) {
      // 会话已结束或正在关闭：释放调用方交来的后端，保持 exited。
      if (backend != null) {
        unawaited(backend.stop());
      }
      return;
    }
    final TerminalLaunchSpec? launch = spec ?? launchSpec;
    if (launch == null && backend == null) {
      _fail('没有可用的启动参数。');
      return;
    }
    if (launch != null) {
      launchSpec = launch;
    }
    status = TerminalSessionStatus.starting;
    notifyListeners();
    try {
      final TerminalBackend started;
      if (backend != null) {
        started = backend;
      } else {
        started = await _spawn(launch!);
      }
      if (_disposed || _closing != null || hasEnded) {
        // 启动期间会话已被关闭：立即释放刚建好的进程，保持已结束状态。
        unawaited(started.stop());
        return;
      }
      _attachBackend(started);
      _applyPolling();
      notifyListeners();
    } catch (error) {
      _fail('$error');
    }
  }

  void _attachBackend(TerminalBackend started) {
    screen.conPtyPadding = started is ConPtyTerminalBackend;
    _backend = started;
    exitCode = null;
    status = TerminalSessionStatus.running;
    _lastActivityAtMs = _clockMs();
    _subscription = started.output.listen(
      _handleOutput,
      onError: (Object error) => _fail('$error'),
      onDone: _handleDone,
    );
  }

  /// 创建一个后端进程：注入的创建函数优先，便于测试与替换实现。
  Future<TerminalBackend> _spawn(TerminalLaunchSpec spec) {
    final Future<TerminalBackend> Function(TerminalLaunchSpec, int, int)?
    starter = backendStarter;
    if (starter != null) {
      return starter(spec, columns, lines);
    }
    return TerminalBackendFactory.start(spec, columns: columns, lines: lines);
  }

  void _handleTerminalResponse(String response) {
    if (!_disposed && _closing == null) {
      _backend?.writeBytes(utf8.encode(response));
    }
  }

  void _handleOutput(Uint8List data) {
    _lastActivityAtMs = _clockMs();
    final generation = screen.clearGeneration;
    final text = screen.write(data);
    if (_closing != null || _disposed) return;
    if (text.isNotEmpty) {
      if (agentControlled) _inputOutput?.write(text);
      _maybeAutoFillPassword(text);
    }
    // 清屏与重绘可能分两个 PTY 包到达。只延后空白帧，不阻塞解析、回执和日志。
    if (agentControlled &&
        !screen.synchronized &&
        (generation != screen.clearGeneration || _holdingClear)) {
      final empty = screenTail(maxLines: 1).isEmpty;
      if (_holdingClear != empty) {
        _notifyTimer?.cancel();
        _notifyTimer = null;
        _holdingClear = empty;
      }
    }
    _markDirty();
    _applyPolling();
  }

  void _handleDone() {
    screen.finishOutput();
    _tail = '';
    _cancelLifecycleTimers();
    _subscription?.cancel();
    _subscription = null;
    // 旧后端已自行结束（输出流结束即进程退出），这里只断开引用；再调用
    // stop/dispose 会在流回调里重入关闭流程。
    final int? code = _backend?.exitCode;
    _backend = null;
    exitCode = code;
    // 网络抖动断开时 ssh 以非零码退出（255）；shell 里的 exit 或会话被关闭
    // 属于用户主动结束，不该被自动拉起。
    if (_maybeStartReconnect(code)) {
      _markDirty();
      return;
    }
    if (status != TerminalSessionStatus.failed) {
      status = TerminalSessionStatus.exited;
    }
    endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
    endReason ??= status == TerminalSessionStatus.failed
        ? TerminalEndReason.failed
        : TerminalEndReason.exited;
    _markDirty();
  }

  /// 是否已安排自动重连。
  ///
  /// 只有 SSH 会话、策略开启、非主动关闭、且退出码不是正常的 0 才重连：
  /// 断网、连接被重置与主机重启都能修复，而 `exit` 之后重连会让用户困惑。
  bool _maybeStartReconnect(int? code) {
    if (!isSsh ||
        !reconnect.enabled ||
        _disposed ||
        _closing != null ||
        endedAtMs != null) {
      return false;
    }
    if (code == 0) {
      return false;
    }
    if (_reconnectAttempt >= reconnect.maxAttempts) {
      _reconnectState = _reconnectState.copyWith(
        phase: TerminalReconnectPhase.failed,
        message: '已连续重连 ${reconnect.maxAttempts} 次仍未成功，请检查网络后手动重连。',
        clearNextAttempt: true,
      );
      return false;
    }
    _scheduleReconnect();
    return true;
  }

  /// 排定下一次重连：退避等待后重新拉起同一个 ssh 进程。
  void _scheduleReconnect() {
    _reconnectAttempt += 1;
    final Duration delay = reconnect.delayFor(_reconnectAttempt);
    _reconnectTimer?.cancel();
    _reconnectState = TerminalReconnectState(
      phase: TerminalReconnectPhase.waiting,
      attempt: _reconnectAttempt,
      nextAttemptAtMs: _clockMs() + delay.inMilliseconds,
      message: errorMessage,
    );
    // 重连成功后仍要允许再次自动填入口令：新的 ssh 进程会重新提示。
    _passwordSent = false;
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_disposed || _closing != null) {
        return;
      }
      unawaited(_performReconnect());
    });
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 真正执行一次重连；失败时继续按退避排下一次。
  Future<void> _performReconnect() async {
    final TerminalLaunchSpec? launch = launchSpec;
    if (launch == null) {
      _reconnectState = _reconnectState.copyWith(
        phase: TerminalReconnectPhase.failed,
        message: '缺少启动参数，无法重连。',
        clearNextAttempt: true,
      );
      status = TerminalSessionStatus.exited;
      endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
      endReason ??= TerminalEndReason.exited;
      _markDirty();
      return;
    }
    _reconnectState = _reconnectState.copyWith(
      phase: TerminalReconnectPhase.connecting,
      clearNextAttempt: true,
      clearMessage: true,
    );
    errorMessage = null;
    if (!_disposed) {
      notifyListeners();
    }
    try {
      final TerminalBackend started = await _spawn(launch);
      if (_disposed || _closing != null) {
        unawaited(started.stop());
        return;
      }
      _lastRead = null;
      screen.resetConnection();
      allowClipboardWrite = false;
      _attachBackend(started);
      _reconnectState = TerminalReconnectState(
        phase: TerminalReconnectPhase.idle,
        attempt: _reconnectAttempt,
      );
      _scheduleSettle();
      _applyPolling(pumpNow: true);
      notifyListeners();
    } catch (error) {
      _reconnectState = _reconnectState.copyWith(message: '$error');
      if (_reconnectAttempt >= reconnect.maxAttempts) {
        status = TerminalSessionStatus.failed;
        errorMessage = '重连失败：$error';
        endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
        endReason ??= TerminalEndReason.failed;
        _reconnectState = _reconnectState.copyWith(
          phase: TerminalReconnectPhase.failed,
          clearNextAttempt: true,
        );
      } else {
        _scheduleReconnect();
      }
      _markDirty();
    }
  }

  /// 重连成功后观察一段时间：连接稳定就清零退避次数，避免长期会话被
  /// 历史失败次数限制。
  void _scheduleSettle() {
    _reconnectSettleTimer?.cancel();
    _reconnectSettleTimer = Timer(const Duration(seconds: 20), () {
      _reconnectSettleTimer = null;
      if (_disposed || !isRunning) {
        return;
      }
      _reconnectAttempt = 0;
    });
  }

  /// 用户手动重连：忽略退避与次数上限，立即再试一次。
  Future<void> reconnectNow() async {
    if (!isSsh ||
        !userControlled ||
        _disposed ||
        _closing != null ||
        _backend != null ||
        _reconnectState.phase == TerminalReconnectPhase.connecting) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    endedAtMs = null;
    endReason = null;
    exitCode = null;
    _reconnectState = TerminalReconnectState(
      phase: TerminalReconnectPhase.connecting,
    );
    notifyListeners();
    await _performReconnect();
  }

  void _fail(String message) {
    _cancelLifecycleTimers();
    errorMessage = message;
    status = TerminalSessionStatus.failed;
    endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
    endReason ??= TerminalEndReason.failed;
    if (!_disposed) {
      notifyListeners();
    }
  }

  void fail(String message) {
    _cancelLifecycleTimers();
    _cancelReconnect();
    errorMessage = message;
    status = TerminalSessionStatus.failed;
    endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
    endReason ??= TerminalEndReason.failed;
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _cancelLifecycleTimers() {
    _syncTimeout?.cancel();
    _syncTimeout = null;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    _holdingClear = false;
    screen.publishFrame();
    _pollingReviewTimer?.cancel();
    _pollingReviewTimer = null;
    _idleCloseTimer?.cancel();
    _idleCloseTimer = null;
  }

  /// 停止重连流程：主动关闭、启动失败终态与销毁时都走这里。
  void _cancelReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectSettleTimer?.cancel();
    _reconnectSettleTimer = null;
    if (_reconnectState != TerminalReconnectState.idle) {
      _reconnectState = TerminalReconnectState.idle;
    }
  }

  /// 按当前可见性与活动时间把档位推给后端，并安排下一次档位重算与空闲回收。
  void _applyPolling({bool pumpNow = false}) {
    if (_disposed) {
      return;
    }
    final TerminalBackend? backend = _backend;
    if (backend != null) {
      final TerminalPollingTier tier = pollingTier;
      backend.setPolling(tier: tier, interval: lifecycle.intervalFor(tier));
      if (pumpNow) {
        backend.wake();
      }
    }
    _schedulePollingReview();
    _scheduleIdleClose();
  }

  /// 在"可见→安静"或"隐藏→空闲"的临界时刻重算一次档位。
  void _schedulePollingReview() {
    if (_disposed || !isRunning) {
      _pollingReviewTimer?.cancel();
      _pollingReviewTimer = null;
      return;
    }
    if (_pollingReviewTimer != null) {
      return;
    }
    final int threshold =
        (_visible ? lifecycle.quietAfter : lifecycle.idleAfter).inMilliseconds;
    final int remaining = threshold - idleMs;
    if (remaining <= 0) {
      return;
    }
    _pollingReviewTimer = Timer(Duration(milliseconds: remaining), () {
      _pollingReviewTimer = null;
      _applyPolling();
    });
  }

  /// AGENT 拥有的隐藏空闲会话到点后请求回收；用户会话与未注册回调的会话不会自动结束。
  void _scheduleIdleClose() {
    final Duration? after = lifecycle.idleCloseAfter;
    if (after == null || !isRunning || _visible || !agentControlled) {
      _idleCloseTimer?.cancel();
      _idleCloseTimer = null;
      return;
    }
    // 只保留一个计时器：每次输出都按新的活动时间重排会变成按块创建/取消计时器，
    // 高吞吐终端里这就是新的 CPU 抖动源。到点后按当期活动时间重排即可。
    if (_idleCloseTimer != null) {
      return;
    }
    final int deadline = _lastActivityAtMs + after.inMilliseconds;
    final int remaining = deadline - _clockMs();
    if (remaining <= 0) {
      _idleCloseTimer = Timer(Duration.zero, _requestIdleClose);
      return;
    }
    _idleCloseTimer = Timer(
      Duration(milliseconds: remaining),
      _requestIdleClose,
    );
  }

  void _requestIdleClose() {
    _idleCloseTimer = null;
    if (_disposed || !isRunning || _visible || !agentControlled) {
      return;
    }
    if (!idleCloseExpired) {
      // 计时期间又有输出或输入：按新的空闲截止时间再排一次，不能就此放弃回收。
      _scheduleIdleClose();
      return;
    }
    onIdleClose?.call();
  }

  // 连续同步帧不能反复推迟发布。结束帧共用 16ms 定时器，未结束的帧另有超时。
  void _onSyncChanged(bool enabled) {
    if (_disposed || _closing != null) return;
    if (enabled) {
      _syncTimeout ??= Timer(const Duration(milliseconds: 150), () {
        _syncTimeout = null;
        screen.publishFrame();
        _markDirty();
      });
    } else {
      _syncTimeout?.cancel();
      _syncTimeout = null;
      _markDirty();
    }
  }

  bool _holdingClear = false;

  void _markDirty() {
    if (_disposed || screen.synchronized) return;
    _notifyTimer ??= Timer(
      Duration(milliseconds: _holdingClear ? 100 : 16),
      () {
        _notifyTimer = null;
        _holdingClear = false;
        if (!screen.synchronized) screen.publishFrame();
        if (!_disposed) notifyListeners();
      },
    );
  }

  /// SSH 口令自动填充：只在终端提示符落在输入行末尾时发送一次。
  void _maybeAutoFillPassword(String text) {
    final String? password = this.password;
    if (password == null || password.isEmpty || _passwordSent || !isSsh) {
      return;
    }
    _tail += text;
    if (_tail.length > 2048) {
      _tail = _tail.substring(_tail.length - 2048);
    }
    // 去掉控制序列再匹配：ConPTY 会在提示符后夹带光标/可见性序列。
    final String plain = _tail
        .replaceAll(RegExp(r'\x1b\][^\x07\x1b]*(\x07|\x1b\\)'), '')
        .replaceAll(RegExp(r'\x1b\[[0-9;?<>=]*[ -/]*[@-~]'), '')
        .replaceAll(RegExp(r'\x1b[()][A-Za-z0-9]'), '');
    final RegExp prompt = RegExp(
      r'(password|passphrase|密码)[^\r\n:：]{0,40}[:：]\s*$',
      caseSensitive: false,
    );
    if (!prompt.hasMatch(plain)) {
      return;
    }
    _passwordSent = true;
    // 让 ssh 先把提示写完，再送入口令；口令本身不会回显。
    final current = _backend;
    Timer(const Duration(milliseconds: 120), () {
      if (!_disposed && isRunning && identical(current, _backend)) {
        _write(utf8.encode('$password\r'));
        _tail = '';
      }
    });
  }

  void writeBytes(List<int> data) {
    if (acceptsUserInput) _write(data);
  }

  Future<void>? _sendTail;
  int _commandSequence = 0;
  StringBuffer? _inputOutput;

  /// 队列归属于终端而非单次工具执行器。首条同步写入，后续等待前条回读完毕。
  Future<T> queueAgentSend<T>(
    Future<T> Function(int sequence, StringBuffer output) send,
  ) async {
    final previous = _sendTail;
    final release = Completer<void>();
    _sendTail = release.future;
    if (previous != null) await previous;
    final output = StringBuffer();
    _inputOutput = output;
    try {
      return await send(++_commandSequence, output);
    } finally {
      _inputOutput = null;
      if (identical(_sendTail, release.future)) _sendTail = null;
      release.complete();
    }
  }

  TerminalInputResult sendAgentInput(String text) {
    if (!acceptsAgentInput || text.isEmpty) return TerminalInputResult.rejected;
    final bytes = utf8.encode(text);
    final written = _write(bytes);
    if (written == 0) return TerminalInputResult.rejected;
    return written == bytes.length
        ? TerminalInputResult.sent
        : TerminalInputResult.partial;
  }

  int _write(List<int> data) {
    if (data.isEmpty || _disposed || _closing != null) return 0;
    final written = _backend?.writeBytes(data) ?? 0;
    if (written > 0) {
      _lastActivityAtMs = _clockMs();
      _applyPolling();
    }
    return written;
  }

  /// 外部观察（AGENT 读取屏幕）视为「仍在使用」：把空闲截止时间往后推。
  ///
  /// 只影响空闲回收与档位评审，不改变可见性、不参与输出解析；否则一段安静但
  /// 有人持续查看的终端会在 30 分钟处被误回收。
  void touchActivity() {
    if (_disposed || !isRunning) {
      return;
    }
    _lastActivityAtMs = _clockMs();
    _applyPolling();
  }

  /// 单向接管保留原进程、输出和原对话的只读关联。
  void markUserControl() {
    if (_disposed || _closing != null || userControlled) return;
    _takenOver = true;
    _lastRead = null;
    _scheduleIdleClose();
    notifyListeners();
  }

  /// 把 AGENT 的后台终端交给用户：保留进程与屏幕，但不再属于 AGENT。
  ///
  /// 人接管后 AGENT 的 `terminal.close` 不再结束进程；之后由用户在终端页或
  /// 会话列表里关闭。
  void releaseToUser() {
    if (_releasedToUser) {
      return;
    }
    _releasedToUser = true;
    _lastRead = null;
    _scheduleIdleClose();
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 把用户前台终端提升为 AGENT 的后台终端：改归属、恢复为归 AGENT 所有，
  /// 于是出现在发起会话的后台任务里，并允许该会话读取/发送输入。
  ///
  /// 这是「前台 → 后台」转化的核心动作；幂等，重复提升到同一会话无副作用。
  void promoteToBackground({
    required String spaceId,
    required String conversationId,
  }) {
    origin = TerminalOrigin.agent;
    ownerSpaceId = spaceId;
    ownerConversationId = conversationId;
    _releasedToUser = false;
    _scheduleIdleClose();
    if (!_disposed) {
      notifyListeners();
    }
  }

  void writeText(String text) {
    if (acceptsUserInput && text.isNotEmpty) _write(utf8.encode(text));
  }

  /// 括号粘贴模式下以一次写入交付完整文本。
  void paste(String text) {
    if (!acceptsUserInput || text.isEmpty) return;
    final String wrapped = screen.bracketedPaste
        ? '\x1b[200~$text\x1b[201~'
        : text;
    _write(utf8.encode(wrapped));
  }

  void resize(int columns, int lines) {
    if (_disposed || _closing != null) return;
    final int nextColumns = columns.clamp(20, 500);
    final int nextLines = lines.clamp(5, 300);
    if (nextColumns == this.columns && nextLines == this.lines) {
      return;
    }
    this.columns = nextColumns;
    this.lines = nextLines;
    screen.resize(nextColumns, nextLines);
    _syncTimeout?.cancel();
    _syncTimeout = null;
    _backend?.resize(nextColumns, nextLines);
    _markDirty();
  }

  /// 清屏：只清本地画面与回滚，不打扰正在运行的程序。
  void clearScreen() {
    if (!userControlled || _disposed) return;
    _syncTimeout?.cancel();
    _syncTimeout = null;
    _notifyTimer?.cancel();
    _notifyTimer = null;
    screen.clear(includeScrollback: true);
    notifyListeners();
  }

  String get copyText => screen.plainText;

  /// 结束会话并记录原因；重复调用返回同一个结束过程。
  ///
  /// 先结束进程再发布结束状态：界面可以据此区分「已退出」与「正在关闭」，
  /// 通知也只会在进程真正停稳后才发出。
  Future<void> close({
    TerminalEndReason reason = TerminalEndReason.closedByUser,
  }) {
    final Future<void>? closing = _closing;
    if (closing != null) {
      return closing;
    }
    if (userControlled &&
        (reason == TerminalEndReason.closedByAgent ||
            reason == TerminalEndReason.closedForIdle)) {
      return Future<void>.value();
    }
    _closing = _close(reason);
    return _closing!;
  }

  Future<void> _close(TerminalEndReason reason) async {
    _cancelLifecycleTimers();
    _cancelReconnect();
    // 保留输出监听直到已排队的分块送达。接手 onDone，主动停止不触发自然退出或重连。
    final drained = _subscription?.asFuture<void>().catchError((Object _) {});
    try {
      exitCode = await _backend?.stop() ?? exitCode;
      if (drained != null) {
        await drained.timeout(
          const Duration(milliseconds: 200),
          onTimeout: () {},
        );
      }
    } finally {
      await _subscription?.cancel();
      _subscription = null;
      screen.finishOutput();
      if (status != TerminalSessionStatus.failed) {
        status = TerminalSessionStatus.exited;
      }
      endedAtMs ??= DateTime.now().millisecondsSinceEpoch;
      endReason ??= reason;
      onIdleClose = null;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _cancelLifecycleTimers();
    _cancelReconnect();
    _subscription?.cancel();
    _subscription = null;
    _backend?.dispose();
    _backend = null;
    onIdleClose = null;
    super.dispose();
  }
}
