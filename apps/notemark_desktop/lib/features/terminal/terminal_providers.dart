import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';

import '../../infrastructure/flutter_secure_storage_port.dart';
import '../../infrastructure/uuid_id_generator.dart';
import 'ssh_hosts.dart';
import 'terminal_kind.dart';
import 'terminal_pty.dart';
import 'terminal_session.dart';

/// SSH 主机配置仓储：主机清单按数据根落盘，口令进系统安全存储。
final Provider<SshHostRepository> sshHostRepositoryProvider =
    Provider<SshHostRepository>((Ref ref) {
      final AppDependencies dependencies = ref.watch(appDependenciesProvider);
      return FileSshHostRepository(
        rootDirectory: dependencies.environment.dataRoot,
        secureStorage: const FlutterSecureStoragePort(),
      );
    });

/// 已保存的 SSH 主机清单。
///
/// 左侧导航面板列出这份清单、终端页的使用者点选即重连；对话框保存、
/// 导入或删除主机后调用 [SshHostsController.reload]，两侧同步刷新。
class SshHostsController extends AsyncNotifier<List<SshHost>> {
  @override
  Future<List<SshHost>> build() =>
      ref.watch(sshHostRepositoryProvider).loadHosts();

  Future<void> reload() async {
    state = await AsyncValue.guard(
      () => ref.read(sshHostRepositoryProvider).loadHosts(),
    );
  }
}

final AsyncNotifierProvider<SshHostsController, List<SshHost>>
sshHostsProvider = AsyncNotifierProvider<SshHostsController, List<SshHost>>(
  SshHostsController.new,
);

/// 终端会话集合与当前选中会话。
@immutable
class TerminalSessionsState {
  const TerminalSessionsState({
    this.sessions = const <TerminalSession>[],
    this.activeId,
  });

  final List<TerminalSession> sessions;
  final String? activeId;

  TerminalSession? get active {
    for (final TerminalSession session in sessions) {
      if (session.id == activeId) {
        return session;
      }
    }
    return sessions.isEmpty ? null : sessions.first;
  }
}

/// 控制权变动只传递终端标识与关联状态，不携带屏幕内容。
typedef TerminalControlChange = ({
  String id,
  String spaceId,
  String conversationId,
  bool detached,
});

/// 终端会话控制器：新建、切换、关闭会话，并广播结束事件。
///
/// 会话与页面解耦：切换工作台标签或离开终端页都不会结束正在运行的程序，
/// 只有关闭会话（或退出应用）才结束进程。AGENT 打开的会话是后台终端：
/// 带归属会话与来源，结束事件用于通知发起它的会话。
class TerminalSessionsController extends Notifier<TerminalSessionsState> {
  /// 终端轮询与空闲策略：档位间隔、空闲阈值与空闲回收阈值。
  ///
  /// 上层可在建连前替换它以调整阈值；把 [TerminalLifecyclePolicy.idleCloseAfter]
  /// 设为 null 即关闭自动回收。
  TerminalLifecyclePolicy terminalLifecycle = const TerminalLifecyclePolicy();

  final List<TerminalSession> _sessions = <TerminalSession>[];
  final Map<String, VoidCallback> _watchers = <String, VoidCallback>{};
  final Set<String> _endedIds = <String>{};
  final _controlChanges = StreamController<TerminalControlChange>.broadcast();
  Stream<TerminalControlChange> get controlChanges => _controlChanges.stream;
  final StreamController<TerminalSessionEnded> _ended =
      StreamController<TerminalSessionEnded>.broadcast();

  @override
  TerminalSessionsState build() {
    ref.onDispose(() {
      for (final String id in List<String>.of(_watchers.keys)) {
        _detachWatcher(id);
      }
      for (final TerminalSession session in _sessions) {
        session.dispose();
      }
      _sessions.clear();
      _controlChanges.close();
      if (!_ended.isClosed) {
        _ended.close();
      }
    });
    return const TerminalSessionsState();
  }

  /// 会话结束事件：自然退出、启动失败或被关闭时各发一次。
  ///
  /// 监听方据此刷新后台任务并给发起会话投递通知；事件携带屏幕尾部，
  /// 不把仍然存活的会话对象带出。
  Stream<TerminalSessionEnded> get ended => _ended.stream;

  void _publish({String? activeId, bool clearActive = false}) {
    state = TerminalSessionsState(
      sessions: List<TerminalSession>.unmodifiable(_sessions),
      activeId: clearActive ? null : (activeId ?? state.activeId),
    );
  }

  String _nextTitle(TerminalKind kind, {String? preferred}) {
    final String trimmed = preferred?.trim() ?? '';
    if (trimmed.isNotEmpty) {
      return trimmed.length > 60 ? trimmed.substring(0, 60) : trimmed;
    }
    final String base = kind.defaultTitle;
    final int count = _sessions.where((TerminalSession session) {
      return session.kind == kind && session.title.startsWith(base);
    }).length;
    return count == 0 ? base : '$base ${count + 1}';
  }

  void _attachWatcher(TerminalSession session) {
    // 只有影响工具条和列表的状态改变才发布，输出帧仅刷新终端本身。
    summary() => (
      status: session.status,
      reconnect: session.reconnectState,
      user: session.userControlled,
      linked: session.isAgentOwned,
    );
    var previous = summary();
    void listener() {
      final next = summary();
      if (previous == next) return;
      if (previous.linked &&
          next.user &&
          (!previous.user || !next.linked) &&
          session.ownerConversationId.isNotEmpty) {
        _controlChanges.add((
          id: session.id,
          spaceId: session.ownerSpaceId,
          conversationId: session.ownerConversationId,
          detached: !next.linked,
        ));
      }
      previous = next;
      final status = session.status;
      if (status == TerminalSessionStatus.running) {
        _endedIds.remove(session.id);
      }
      if (_watchers.containsKey(session.id)) {
        _publish();
      }
      if (status == TerminalSessionStatus.exited ||
          status == TerminalSessionStatus.failed) {
        _emitEnded(session);
      }
    }

    _watchers[session.id] = listener;
    session.addListener(listener);
  }

  void _detachWatcher(String id) {
    final VoidCallback? watcher = _watchers.remove(id);
    if (watcher == null) {
      return;
    }
    for (final TerminalSession session in _sessions) {
      if (session.id == id) {
        session.removeListener(watcher);
        return;
      }
    }
  }

  void _emitEnded(TerminalSession session) {
    if (!_endedIds.add(session.id)) {
      return;
    }
    final TerminalEndReason reason =
        session.endReason ??
        (session.status == TerminalSessionStatus.failed
            ? TerminalEndReason.failed
            : TerminalEndReason.exited);
    if (!_ended.isClosed) {
      _ended.add(
        TerminalSessionEnded(
          id: session.id,
          title: session.title,
          kindLabel: session.kindLabel,
          origin: session.origin,
          reason: reason,
          exitCode: session.exitCode,
          endedAtMs: session.endedAtMs ?? DateTime.now().millisecondsSinceEpoch,
          ownerSpaceId: session.agentControlled ? session.ownerSpaceId : '',
          ownerConversationId: session.agentControlled
              ? session.ownerConversationId
              : '',
          tail: session.agentControlled ? session.screenTail() : '',
        ),
      );
    }
  }

  TerminalSession _append(TerminalSession session, {bool select = true}) {
    session.onIdleClose = () {
      unawaited(close(session.id, reason: TerminalEndReason.closedForIdle));
    };
    _sessions.add(session);
    _attachWatcher(session);
    _publish(activeId: select ? session.id : null);
    return session;
  }

  /// 新建本地终端会话。
  TerminalSession createLocal(
    TerminalKind kind, {
    TerminalOrigin origin = TerminalOrigin.user,
    String ownerSpaceId = '',
    String ownerConversationId = '',
    String? title,
    String? workingDirectory,
  }) {
    final TerminalLaunchSpec? spec = TerminalLauncher.localSpec(
      kind,
      workingDirectory: workingDirectory,
      disableGitPager: origin == TerminalOrigin.agent,
    );
    final TerminalSession session = TerminalSession(
      id: const UuidIdGenerator().newId(),
      kind: kind,
      title: _nextTitle(kind, preferred: title),
      columns: 120,
      lines: 30,
      launchSpec: spec,
      origin: origin,
      ownerSpaceId: ownerSpaceId,
      ownerConversationId: ownerConversationId,
      lifecycle: terminalLifecycle,
    );
    if (spec == null) {
      session.fail('没有找到可用的 ${kind.defaultTitle} 程序，请先安装后重试。');
    }
    _append(
      session,
      select: origin == TerminalOrigin.user || state.activeId == null,
    );
    if (spec != null) {
      unawaited(_start(session, spec));
    }
    return session;
  }

  /// 新建 SSH 会话：口令已保存时由会话在提示符出现后自动填入。
  ///
  /// [origin] 为 [TerminalOrigin.agent] 的会话是后台终端：只允许发起它的
  /// 会话读写，并出现在助手活动栏的后台任务里。
  TerminalSession createSsh(
    SshHost host, {
    String? password,
    String? sshExecutable,
    TerminalOrigin origin = TerminalOrigin.user,
    String ownerSpaceId = '',
    String ownerConversationId = '',
    String? title,
  }) {
    final SshHostRepository repository = ref.read(sshHostRepositoryProvider);
    final String knownHosts = repository.knownHostsPath(host.id);
    final TerminalLaunchSpec spec = SshLauncher.buildSpec(
      host,
      knownHostsPath: knownHosts,
      executable: sshExecutable,
    );
    final TerminalSession session = TerminalSession(
      id: const UuidIdGenerator().newId(),
      kind: TerminalKind.ssh,
      title: _nextTitle(TerminalKind.ssh, preferred: title ?? host.displayName),
      columns: 120,
      lines: 30,
      sshHost: host,
      password: password,
      launchSpec: spec,
      origin: origin,
      ownerSpaceId: ownerSpaceId,
      ownerConversationId: ownerConversationId,
      lifecycle: terminalLifecycle,
    );
    _append(
      session,
      select: origin == TerminalOrigin.user || state.activeId == null,
    );
    // 先建好信任记录目录再启动 ssh：目录不存在时 ssh 无法写入指纹，
    // 每次连这台主机都会重新要求确认。
    unawaited(
      repository
          .ensureKnownHostsDirectory()
          .catchError((Object _) {})
          .then((_) => _start(session, spec)),
    );
    return session;
  }

  Future<void> _start(TerminalSession session, TerminalLaunchSpec? spec) async {
    if (spec == null) {
      return;
    }
    await session.start(spec: spec);
    if (_sessions.contains(session)) {
      _publish();
    }
  }

  void select(String id) {
    if (state.activeId == id) {
      return;
    }
    _publish(activeId: id);
  }

  /// 关闭一条会话：立即从列表移除，进程停稳后广播结束事件。
  ///
  /// 先发布再等待进程结束：界面不会在关闭失败时卡住一条幽灵会话；重复点击
  /// 只是空操作。结束事件在进程真正停稳后发出，通知据此带真实退出码。
  Future<void> close(
    String id, {
    TerminalEndReason reason = TerminalEndReason.closedByUser,
  }) async {
    final int index = _sessions.indexWhere(
      (TerminalSession session) => session.id == id,
    );
    if (index < 0) {
      return;
    }
    final session = _sessions[index];
    if (session.userControlled &&
        (reason == TerminalEndReason.closedByAgent ||
            reason == TerminalEndReason.closedForIdle)) {
      if (reason == TerminalEndReason.closedByAgent && session.isAgentOwned) {
        releaseToUser(id);
      }
      return;
    }
    _sessions.removeAt(index);
    final VoidCallback? watcher = _watchers.remove(id);
    if (watcher != null) {
      session.removeListener(watcher);
    }
    final String? nextActive = state.activeId == id
        ? (_sessions.isEmpty
              ? null
              : _sessions[index.clamp(0, _sessions.length - 1)].id)
        : state.activeId;
    _publish(activeId: nextActive, clearActive: nextActive == null);
    try {
      await session.close(reason: reason);
    } finally {
      _publish();
      _emitEnded(session);
      _endedIds.remove(id);
      session.dispose();
    }
  }

  Future<void> closeAll({
    TerminalEndReason reason = TerminalEndReason.closedByUser,
  }) async {
    for (final TerminalSession session in List<TerminalSession>.of(_sessions)) {
      await close(session.id, reason: reason);
    }
  }

  /// 手动回收长期空闲的后台终端：只处理 AGENT 拥有、隐藏且空闲超过阈值的会话，
  /// 用户自己打开的会话不在范围内。空闲到期时会话也会自行请求回收，这里供
  /// 上层在需要时主动扫一遍。
  Future<void> reapIdleSessions({Duration? after}) async {
    final Duration? threshold = after ?? terminalLifecycle.idleCloseAfter;
    if (threshold == null) {
      return;
    }
    for (final TerminalSession session in List<TerminalSession>.of(_sessions)) {
      if (session.agentControlled && session.isIdleBeyond(threshold)) {
        await close(session.id, reason: TerminalEndReason.closedForIdle);
      }
    }
  }

  /// 关闭某台主机上由 AGENT 打开的会话（撤销「允许 AI 访问」或删除主机时）。
  Future<void> closeAgentSessionsForHost(SshHost host) async {
    final List<TerminalSession> sessions = <TerminalSession>[
      for (final TerminalSession session in List<TerminalSession>.of(_sessions))
        if (session.isAgentOwned && session.sshHost?.id == host.id) session,
    ];
    for (final TerminalSession session in sessions) {
      if (session.userControlled) {
        releaseToUser(session.id);
      } else {
        await close(session.id, reason: TerminalEndReason.closedByUser);
      }
    }
  }

  /// 关闭某个会话打开的全部后台终端（删除会话时）。
  ///
  /// 归属会话已不存在，结束原因按 AGENT 自关处理，避免再向一条将被删除的
  /// 会话投递通知或唤醒一轮。
  Future<void> closeAgentTerminalsForConversation(
    String spaceId,
    String conversationId,
  ) async {
    final List<TerminalSession> sessions = <TerminalSession>[
      for (final TerminalSession session in List<TerminalSession>.of(_sessions))
        if (session.isAgentOwned &&
            session.ownerSpaceId == spaceId &&
            session.ownerConversationId == conversationId)
          session,
    ];
    for (final TerminalSession session in sessions) {
      if (!session.isAgentOwned) continue;
      await close(session.id, reason: TerminalEndReason.closedByAgent);
    }
  }

  /// 当前会话可见的 AGENT 后台终端（运行中与启动失败的；已退出的不再占用列表）。
  List<TerminalSession> agentTerminals(String conversationId) {
    return <TerminalSession>[
      for (final TerminalSession session in _sessions)
        if (session.isAgentOwned &&
            session.ownerConversationId == conversationId &&
            session.status != TerminalSessionStatus.exited)
          session,
    ];
  }

  /// 某会话当前仍占用配额的后台终端数（启动中与运行中）。
  int agentTerminalCount(String conversationId) => _sessions
      .where(
        (TerminalSession session) =>
            session.agentControlled &&
            session.ownerConversationId == conversationId &&
            (session.status == TerminalSessionStatus.starting ||
                session.status == TerminalSessionStatus.running),
      )
      .length;

  /// 把一条后台终端交给用户：保留进程与屏幕，但不再计入 AGENT 的后台任务。
  void releaseToUser(String id) {
    final TerminalSession? session = sessionById(id);
    if (session == null) {
      return;
    }
    session.releaseToUser();
  }

  /// 把一条已有终端（通常是用户前台打开的）提升为某会话的后台终端。
  ///
  /// 提升后它会出现在该会话的后台任务里，AI 可读取与发送输入。返回是否成功。
  bool promoteToBackground(
    String id, {
    required String spaceId,
    required String conversationId,
  }) {
    final TerminalSession? session = sessionById(id);
    if (session == null) {
      return false;
    }
    session.promoteToBackground(
      spaceId: spaceId,
      conversationId: conversationId,
    );
    _publish();
    return true;
  }

  /// 按 id 取当前仍保留在列表里的会话。
  TerminalSession? sessionById(String id) {
    for (final TerminalSession session in _sessions) {
      if (session.id == id) {
        return session;
      }
    }
    return null;
  }
}

final NotifierProvider<TerminalSessionsController, TerminalSessionsState>
terminalSessionsProvider =
    NotifierProvider<TerminalSessionsController, TerminalSessionsState>(
      TerminalSessionsController.new,
    );
