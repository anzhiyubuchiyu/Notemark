import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_reconnect.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

/// 可控后端：可主动让输出流结束，模拟 ssh 因网络抖动退出。
class _FakeBackend implements TerminalBackend {
  _FakeBackend({this.exitOnClose = 255});

  final StreamController<Uint8List> _controller = StreamController<Uint8List>();
  final int exitOnClose;
  bool stopped = false;
  bool disposed = false;
  int? _exitCode;

  /// 模拟远端断开：输出流结束并把退出码置为 [exitOnClose]。
  void drop() {
    _exitCode = exitOnClose;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }

  @override
  Stream<Uint8List> get output => _controller.stream;

  @override
  int? get exitCode => _exitCode;

  @override
  bool get isRunning => _exitCode == null && !disposed && !stopped;

  @override
  int writeBytes(List<int> data) => data.length;

  @override
  void resize(int columns, int lines) {}

  @override
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  }) {}

  @override
  void wake() {}

  @override
  Future<int?> stop() async {
    stopped = true;
    _exitCode ??= 0;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
    return _exitCode;
  }

  @override
  void dispose() {
    disposed = true;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}

const SshHost _host = SshHost(
  id: 'h1',
  name: '生产机',
  host: '10.0.0.1',
  userName: 'root',
);

TerminalSession _sshSession({
  required int Function() clock,
  TerminalOrigin origin = TerminalOrigin.user,
  Future<TerminalBackend> Function(TerminalLaunchSpec, int, int)? starter,
  TerminalReconnectPolicy policy = const TerminalReconnectPolicy(
    initialDelay: Duration(milliseconds: 40),
    maxDelay: Duration(milliseconds: 80),
    maxAttempts: 2,
  ),
}) => TerminalSession(
  id: 'ssh-1',
  origin: origin,
  kind: TerminalKind.ssh,
  title: 'SSH',
  columns: 80,
  lines: 24,
  sshHost: _host,
  password: 'pwd',
  launchSpec: const TerminalLaunchSpec(executable: 'ssh.exe'),
  startedAtMs: 0,
  clockMs: clock,
  reconnect: policy,
  backendStarter: starter,
);

void main() {
  test('退避按指数增长并封顶', () {
    const TerminalReconnectPolicy policy = TerminalReconnectPolicy(
      initialDelay: Duration(seconds: 2),
      maxDelay: Duration(seconds: 30),
    );
    expect(policy.delayFor(1), const Duration(seconds: 2));
    expect(policy.delayFor(2), const Duration(seconds: 4));
    expect(policy.delayFor(3), const Duration(seconds: 8));
    expect(policy.delayFor(4), const Duration(seconds: 16));
    expect(policy.delayFor(5), const Duration(seconds: 30));
    expect(policy.delayFor(50), const Duration(seconds: 30));
  });

  testWidgets('SSH 断线自动重连，退避到点后重新拉起进程', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend first = _FakeBackend();
    final List<TerminalLaunchSpec> spawned = <TerminalLaunchSpec>[];
    final _FakeBackend second = _FakeBackend();
    final TerminalSession session = _sshSession(
      clock: () => now,
      starter: (TerminalLaunchSpec spec, int columns, int lines) async {
        spawned.add(spec);
        return second;
      },
    );
    await session.start(backend: first);
    expect(session.status, TerminalSessionStatus.running);

    first.drop();
    await tester.pump();
    expect(session.reconnectState.phase, TerminalReconnectPhase.waiting);
    expect(session.reconnectState.attempt, 1);
    expect(
      session.reconnectState.remainingMs(now),
      greaterThan(0),
      reason: '退避期间应能算出剩余等待时间',
    );
    expect(spawned, isEmpty, reason: '退避期间不应立刻重连');

    await tester.pump(const Duration(milliseconds: 60));
    expect(spawned, hasLength(1), reason: '退避到点后应重新拉起 ssh');
    expect(spawned.single.executable, 'ssh.exe');
    expect(session.exitCode, isNull, reason: '新连接不能带有旧进程退出码');
    expect(session.status, TerminalSessionStatus.running);
    expect(session.reconnectState.phase, TerminalReconnectPhase.idle);
    session.dispose();
  });

  testWidgets('接管后断线重连保留控制权，清除剪贴板授权、转义片段和旧输入模式', (tester) async {
    final first = _FakeBackend();
    final second = _FakeBackend();
    final session = _sshSession(
      clock: () => 0,
      origin: TerminalOrigin.agent,
      starter: (_, _, _) async => second,
    );
    await session.start(backend: first);
    session.markUserControl();
    session.setInputOptions(clipboard: true);
    session.screen.write('old\x1b[?1004;1003;2004h\x1b[?25l\x1b[3'.codeUnits);
    first.drop();
    await tester.pump();
    expect(session.acceptsUserInput, isFalse);
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.allowClipboardWrite, isFalse);
    expect(session.userControlled, isTrue);
    expect(session.acceptsUserInput, isTrue);
    expect(session.sendAgentInput('test'), TerminalInputResult.rejected);
    expect(session.screen.mouseTracking, isFalse);
    expect(session.screen.reportFocus, isFalse);
    expect(session.screen.bracketedPaste, isFalse);
    expect(session.screen.cursorVisible, isTrue);
    session.screen.write('new'.codeUnits);
    expect(session.screenTail(), 'oldnew');
    session.dispose();
  });

  testWidgets('用户接管后手动重连并再次退出，清除旧终态且不恢复 AI 输入', (tester) async {
    final first = _FakeBackend(exitOnClose: 0);
    final second = _FakeBackend(exitOnClose: 0);
    final session = _sshSession(
      clock: () => 0,
      origin: TerminalOrigin.agent,
      starter: (_, _, _) async => second,
    );
    addTearDown(session.dispose);
    await session.start(backend: first);
    expect(session.acceptsAgentInput, isTrue);
    session.markUserControl();
    first.drop();
    await tester.pump();
    expect(session.hasEnded, isTrue);
    await session.reconnectNow();
    expect(session.acceptsUserInput, isTrue);
    expect(session.acceptsAgentInput, isFalse);
    expect(session.exitCode, isNull);
    expect(session.endedAtMs, isNull);
    expect(session.endReason, isNull);
    second.drop();
    await tester.pump();
    expect(session.endReason, TerminalEndReason.exited);
    expect(session.exitCode, 0);
    expect(session.userControlled, isTrue);
  });

  testWidgets('连续失败到上限后停在重连失败态，可手动重连', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend first = _FakeBackend();
    int spawns = 0;
    final TerminalSession session = _sshSession(
      clock: () => now,
      starter: (TerminalLaunchSpec spec, int columns, int lines) async {
        spawns += 1;
        throw const TerminalStartException('网络不可达');
      },
    );
    await session.start(backend: first);
    first.drop();
    await tester.pump();
    expect(session.reconnectState.phase, TerminalReconnectPhase.waiting);

    // 第一次重连失败后继续退避排第二次。
    await tester.pump(const Duration(milliseconds: 60));
    expect(spawns, 1);
    expect(session.reconnectState.phase, TerminalReconnectPhase.waiting);
    expect(session.reconnectState.attempt, 2);

    // 第二次也失败：达到 maxAttempts，停在失败态。
    await tester.pump(const Duration(milliseconds: 120));
    expect(spawns, 2);
    expect(session.reconnectState.phase, TerminalReconnectPhase.failed);
    expect(session.reconnectState.message, isNotNull);

    // 手动重连忽略次数上限，立即再试一次。
    await session.reconnectNow();
    await tester.pump();
    expect(spawns, 3);
    session.dispose();
  });

  testWidgets('本地终端退出不自动重连', (WidgetTester tester) async {
    final _FakeBackend backend = _FakeBackend(exitOnClose: 0);
    final TerminalSession session = TerminalSession(
      id: 'local-1',
      kind: TerminalKind.commandPrompt,
      title: 'CMD',
      columns: 80,
      lines: 24,
      launchSpec: const TerminalLaunchSpec(executable: 'cmd.exe'),
      startedAtMs: 0,
      clockMs: () => 0,
    );
    await session.start(backend: backend);
    backend.drop();
    await tester.pump();

    expect(session.status, TerminalSessionStatus.exited);
    expect(session.reconnectState.phase, TerminalReconnectPhase.idle);
    session.dispose();
  });

  testWidgets('关闭会话取消重连，不再拉起新进程', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend first = _FakeBackend();
    final TerminalSession session = _sshSession(clock: () => now);
    await session.start(backend: first);
    first.drop();
    await tester.pump();
    expect(session.reconnectState.phase, TerminalReconnectPhase.waiting);

    await session.close(reason: TerminalEndReason.closedByUser);
    expect(session.reconnectState.phase, TerminalReconnectPhase.idle);
    expect(session.endReason, TerminalEndReason.closedByUser);
    session.dispose();
  });
}
