import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';
import 'package:notemark_desktop/features/terminal/terminal_view.dart';

/// 记录会话推下来的轮询档位与间隔，不启动真实进程。
class _FakeBackend implements TerminalBackend {
  final StreamController<Uint8List> _controller = StreamController<Uint8List>();
  final List<TerminalPollingTier> tiers = <TerminalPollingTier>[];
  final List<Duration> intervals = <Duration>[];
  int wakes = 0;
  int stops = 0;
  int disposals = 0;
  int? _exitCode;
  bool _disposed = false;

  final input = <int>[];
  void emit(String text) => emitBytes(utf8.encode(text));
  void emitBytes(List<int> bytes) {
    if (!_controller.isClosed) _controller.add(Uint8List.fromList(bytes));
  }

  @override
  Stream<Uint8List> get output => _controller.stream;

  @override
  int? get exitCode => _exitCode;

  @override
  bool get isRunning => !_disposed && _exitCode == null;

  @override
  int writeBytes(List<int> data) {
    input.addAll(data);
    return data.length;
  }

  @override
  void resize(int columns, int lines) {}

  @override
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  }) {
    tiers.add(tier);
    intervals.add(interval);
  }

  @override
  void wake() => wakes += 1;

  @override
  Future<int?> stop() async {
    stops += 1;
    _disposed = true;
    _exitCode ??= 0;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
    return _exitCode;
  }

  @override
  void dispose() {
    disposals += 1;
    _disposed = true;
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}

/// 测试用短阈值：4/8/16/64ms 四档，安静 100ms、空闲 300ms，默认不回收。
const TerminalLifecyclePolicy _policy = TerminalLifecyclePolicy(
  activeInterval: Duration(milliseconds: 4),
  quietInterval: Duration(milliseconds: 8),
  backgroundInterval: Duration(milliseconds: 16),
  idleInterval: Duration(milliseconds: 64),
  quietAfter: Duration(milliseconds: 100),
  idleAfter: Duration(milliseconds: 300),
  idleCloseAfter: null,
);

TerminalSession _session({
  required int Function() clock,
  String id = 'pty-1',
  TerminalLifecyclePolicy lifecycle = _policy,
}) => TerminalSession(
  id: id,
  kind: TerminalKind.commandPrompt,
  title: '测试终端',
  columns: 80,
  lines: 24,
  origin: TerminalOrigin.agent,
  ownerSpaceId: 'space-1',
  ownerConversationId: 'conv-1',
  startedAtMs: 0,
  clockMs: clock,
  lifecycle: lifecycle,
);

void main() {
  testWidgets('接管前仅 AI 可写，接管后禁止 AI 输入、关闭和隐藏回收', (tester) async {
    int now = 0;
    int idle = 0;
    final backend = _FakeBackend();
    final session = _session(
      clock: () => now,
      lifecycle: const TerminalLifecyclePolicy(
        idleCloseAfter: Duration(milliseconds: 100),
      ),
    );
    session.onIdleClose = () => idle++;
    await session.start(backend: backend);
    session.setVisible(true);
    session.writeText('用户');
    session.writeBytes([13]);
    session.paste('粘贴');
    session.setInputOptions(clipboard: true);
    expect(session.allowClipboardWrite, isFalse);
    expect(backend.input, isEmpty);
    expect(session.sendAgentInput('命令'), TerminalInputResult.sent);
    backend.emit('输出\x1b[?2004h');
    await tester.pump();
    session.clearScreen();
    expect(session.screenTail(), '输出');
    session.setVisible(false);
    session.markUserControl();
    session.markUserControl();
    expect(session.sendAgentInput('禁止'), TerminalInputResult.rejected);
    await session.close(reason: TerminalEndReason.closedByAgent);
    await session.close(reason: TerminalEndReason.closedForIdle);
    now = 800;
    await tester.pump(const Duration(milliseconds: 800));
    expect(idle, 0);
    expect(backend.stops, 0);
    expect(session.isRunning, isTrue);
    session.setVisible(true);
    session.writeText('用户');
    session.paste('粘贴');
    expect(utf8.decode(backend.input), '命令用户\x1b[200~粘贴\x1b[201~');
    session.dispose();
  });

  testWidgets('合并高频小块，连续同步刷新按时发布完整帧和结束符后的正文', (tester) async {
    final session = _session(clock: () => 0);
    final backend = _FakeBackend();
    await session.start(backend: backend);
    final frames = <String>[];
    session.addListener(() => frames.add(session.screenTail()));
    for (final byte in utf8.encode('中文')) {
      backend.emitBytes([byte]);
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(frames, ['中文']);
    backend.emit('\x1b[?2026h\r\x1b[K首\x1b[?2026l');
    await tester.pump();
    expect(session.screenTail(), '中文');
    backend.emit('帧');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(frames.last, '首帧');
    for (int i = 0; i < 10; i++) {
      backend.emit('\x1b[?2026h\r\x1b[K完整$i\x1b[?2026l\x1b[?2026h\r\x1b[K未完成');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5));
    }
    expect(frames.length, greaterThanOrEqualTo(4));
    expect(frames.skip(2), everyElement(startsWith('完整')));
    backend.emit('\r\x1b[K末帧\x1b[?2026l');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 17));
    expect(frames.last, '末帧');
    session.dispose();
  });

  testWidgets('缺失同步结束符时超时解冻，调整尺寸、清屏和退出不会残留旧帧', (tester) async {
    final session = _session(clock: () => 0);
    final backend = _FakeBackend();
    await session.start(backend: backend);
    backend.emit('旧\x1b[?2026h\r新');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(session.screenTail(), '旧');
    backend.emit('\x1b[?2026h帧');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.screenTail(), '新帧');
    expect(session.screen.synchronized, isFalse);
    backend.emit('\x1b[?2026h\r尺寸');
    await tester.pump();
    session.resize(30, 6);
    expect(session.screenTail(), '尺寸');
    backend.emit('\x1b[?2026h\r待清空');
    await tester.pump();
    session.markUserControl();
    session.clearScreen();
    expect(session.screenTail(), '');
    session.setVisible(false);
    backend.emit('\x1b[?2026h尾部🙂');
    backend.emitBytes([0xe4, 0xb8]);
    await tester.pump();
    session.setVisible(true);
    expect(session.screenTail(), '');
    await backend.stop();
    await tester.pump();
    expect(session.hasEnded, isTrue);
    expect(session.screenTail(), '尾部🙂�');
    expect(session.screenTail(maxChars: 2), '�');
    expect(session.screenTail(offset: 1000000), '');
    await tester.pump(const Duration(milliseconds: 300));
    expect(session.screen.synchronized, isFalse);
    session.dispose();
  });

  test('Windows 伪终端下 CMD 两种代码页都以 UTF-8 交付中文尾部', () async {
    if (!Platform.isWindows) return;
    for (final page in [936, 65001]) {
      final backend = ConPtyTerminalBackend.start(
        TerminalLaunchSpec(
          executable: 'cmd.exe',
          arguments: ['/d', '/c', 'chcp $page>nul & echo 中文尾部$page'],
        ),
        columns: 80,
        lines: 24,
      );
      try {
        final bytes = await backend.output
            .expand((chunk) => chunk)
            .toList()
            .timeout(const Duration(seconds: 5));
        expect(utf8.decode(bytes), contains('中文尾部$page'));
        expect(backend.exitCode, 0);
      } finally {
        backend.dispose();
      }
    }
  });

  test('管道进程退出前的标准输出和错误输出均可读到', () async {
    final backend = await PipedTerminalBackend.start(
      TerminalLaunchSpec(
        executable: Platform.isWindows ? 'cmd.exe' : '/bin/sh',
        arguments: Platform.isWindows
            ? ['/d', '/c', 'echo last-output & echo last-error 1>&2']
            : ['-c', 'echo last-output && echo last-error >&2'],
      ),
      columns: 80,
      lines: 24,
    );
    addTearDown(backend.dispose);
    final bytes = await backend.output.expand((chunk) => chunk).toList();
    expect(utf8.decode(bytes), contains('last-output'));
    expect(utf8.decode(bytes), contains('last-error'));
    expect(backend.exitCode, 0);
  });

  testWidgets('隐藏启动为后台档，可见转活跃档，静默降安静档，隐藏久为空闲档', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend backend = _FakeBackend();
    final TerminalSession session = _session(clock: () => now);
    await session.start(backend: backend);
    expect(session.status, TerminalSessionStatus.running);
    expect(backend.tiers.last, TerminalPollingTier.background);
    expect(backend.intervals.last, _policy.backgroundInterval);

    session.setVisible(true);
    expect(backend.tiers.last, TerminalPollingTier.active);
    expect(backend.intervals.last, _policy.activeInterval);
    expect(backend.wakes, 1, reason: '恢复可见应立即排空一次');

    now = 150;
    await tester.pump(const Duration(milliseconds: 150));
    expect(backend.tiers.last, TerminalPollingTier.quiet);
    expect(backend.intervals.last, _policy.quietInterval);

    session.setVisible(false);
    expect(backend.tiers.last, TerminalPollingTier.background);

    now = 500;
    await tester.pump(const Duration(milliseconds: 350));
    expect(backend.tiers.last, TerminalPollingTier.idle);
    expect(backend.intervals.last, _policy.idleInterval);
    expect(session.isIdle, isTrue);
    expect(
      session.idleMs,
      greaterThanOrEqualTo(_policy.idleAfter.inMilliseconds),
    );

    session.setVisible(true);
    expect(backend.tiers.last, TerminalPollingTier.active);
    expect(backend.wakes, 2);
    expect(session.isIdle, isFalse);

    session.dispose();
  });

  testWidgets('空闲期收到输出立即离开空闲档', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend backend = _FakeBackend();
    final TerminalSession session = _session(clock: () => now);
    await session.start(backend: backend);

    now = 500;
    await tester.pump(const Duration(milliseconds: 500));
    expect(backend.tiers.last, TerminalPollingTier.idle);

    backend.emit('输出');
    await tester.pump();
    expect(backend.tiers.last, TerminalPollingTier.background);
    expect(session.isIdle, isFalse);

    session.dispose();
  });

  testWidgets('未选中的会话进入后台档，切回立即回活跃档并排空', (WidgetTester tester) async {
    int now = 0;
    final TerminalSession first = _session(clock: () => now, id: 'a');
    final TerminalSession second = _session(clock: () => now, id: 'b');
    final _FakeBackend firstBackend = _FakeBackend();
    final _FakeBackend secondBackend = _FakeBackend();
    await first.start(backend: firstBackend);
    await second.start(backend: secondBackend);

    Widget tree(String activeId, {bool pageVisible = true}) {
      return MaterialApp(
        theme: NotemarkTheme.dark(),
        home: Scaffold(
          body: TickerMode(
            enabled: pageVisible,
            child: IndexedStack(
              index: activeId == 'a' ? 0 : 1,
              children: <Widget>[
                TerminalView(session: first, selected: activeId == 'a'),
                TerminalView(session: second, selected: activeId == 'b'),
              ],
            ),
          ),
        ),
      );
    }

    await tester.pumpWidget(tree('a'));
    await tester.pump();
    expect(firstBackend.tiers.last, TerminalPollingTier.active);
    expect(secondBackend.tiers.last, TerminalPollingTier.background);

    await tester.pumpWidget(tree('b'));
    await tester.pump();
    expect(firstBackend.tiers.last, TerminalPollingTier.background);
    expect(secondBackend.tiers.last, TerminalPollingTier.active);
    expect(secondBackend.wakes, greaterThanOrEqualTo(1), reason: '切回应立即排空');

    // 页面整体切走：Offstage+TickerMode 隐藏，两条会话都不可见。
    await tester.pumpWidget(tree('b', pageVisible: false));
    await tester.pump();
    expect(first.isVisible, isFalse);
    expect(second.isVisible, isFalse);
    expect(secondBackend.tiers.last, TerminalPollingTier.background);

    await tester.pumpWidget(const SizedBox.shrink());
    first.dispose();
    second.dispose();
  });

  testWidgets('dispose 后不再推档位、不再唤醒', (WidgetTester tester) async {
    int now = 0;
    final _FakeBackend backend = _FakeBackend();
    final TerminalSession session = _session(clock: () => now);
    await session.start(backend: backend);
    session.setVisible(true);

    final int tiersBefore = backend.tiers.length;
    final int wakesBefore = backend.wakes;
    session.dispose();

    now += 2000;
    await tester.pump(const Duration(seconds: 2));
    expect(backend.tiers.length, tiersBefore);
    expect(backend.wakes, wakesBefore);
    expect(backend.disposals, 1);
  });

  testWidgets('隐藏空闲到阈值请求回收，恢复可见则取消', (WidgetTester tester) async {
    int now = 0;
    int requests = 0;
    final _FakeBackend backend = _FakeBackend();
    final TerminalSession session = _session(
      clock: () => now,
      lifecycle: const TerminalLifecyclePolicy(
        activeInterval: Duration(milliseconds: 4),
        quietInterval: Duration(milliseconds: 8),
        backgroundInterval: Duration(milliseconds: 16),
        idleInterval: Duration(milliseconds: 64),
        quietAfter: Duration(milliseconds: 100),
        idleAfter: Duration(milliseconds: 100),
        idleCloseAfter: Duration(milliseconds: 400),
      ),
    );
    session.onIdleClose = () => requests += 1;
    await session.start(backend: backend);

    now = 200;
    await tester.pump(const Duration(milliseconds: 200));
    expect(requests, 0, reason: '未到阈值不应回收');

    session.setVisible(true);
    now = 600;
    await tester.pump(const Duration(milliseconds: 400));
    expect(requests, 0, reason: '可见时不回收');

    session.setVisible(false);
    now = 1400;
    await tester.pump(const Duration(milliseconds: 800));
    expect(requests, 1);
    expect(session.idleCloseExpired, isTrue);

    session.dispose();
  });

  test('主动关闭时先接收排队输出，再结束分块解码和未完成的同步帧', () async {
    final backend = _FakeBackend();
    final session = _session(clock: () => 0);
    await session.start(backend: backend);
    backend.emit('\x1b[?2026h末行');
    for (final byte in utf8.encode('中文')) {
      backend.emitBytes([byte]);
    }
    await session.close(reason: TerminalEndReason.closedByAgent);
    expect(session.screenTail(), '末行中文');
    expect(session.screen.synchronized, isFalse);
    expect(session.endReason, TerminalEndReason.closedByAgent);
    expect(backend.stops, 1);
    session.dispose();
  });

  test('重复关闭复用同一个结束过程，后端只停一次', () async {
    int now = 0;
    final _FakeBackend backend = _FakeBackend();
    final TerminalSession session = _session(clock: () => now);
    await session.start(backend: backend);

    final Future<void> first = session.close(
      reason: TerminalEndReason.closedByUser,
    );
    final Future<void> second = session.close(
      reason: TerminalEndReason.closedByAgent,
    );
    expect(identical(first, second), isTrue);
    await first;

    expect(backend.stops, 1);
    expect(session.status, TerminalSessionStatus.exited);
    expect(session.endReason, TerminalEndReason.closedByUser);
    expect(session.isRunning, isFalse);

    session.dispose();
    session.dispose();
    expect(backend.stops, 1, reason: 'dispose 不应重复结束后端');
  });

  test('启动期间被关闭时，迟到的后端立即释放且会话保持已退出', () async {
    int now = 0;
    final TerminalSession session = _session(clock: () => now);
    await session.close(reason: TerminalEndReason.closedByUser);

    final _FakeBackend lateBackend = _FakeBackend();
    await session.start(backend: lateBackend);

    expect(session.status, TerminalSessionStatus.exited);
    expect(session.endReason, TerminalEndReason.closedByUser);
    expect(session.isRunning, isFalse);
    expect(lateBackend.stops, 1);
    expect(lateBackend.disposals, 0);

    session.dispose();
  });
}
