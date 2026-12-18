import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

void main() {
  TerminalSession session({
    TerminalOrigin origin = TerminalOrigin.agent,
    String ownerConversationId = 'c1',
  }) => TerminalSession(
    id: 'pty-1',
    kind: TerminalKind.commandPrompt,
    title: '测试终端',
    columns: 80,
    lines: 24,
    origin: origin,
    ownerSpaceId: ownerConversationId.isEmpty ? '' : 's1',
    ownerConversationId: ownerConversationId,
    startedAtMs: 1000,
  );

  test('关闭会话记录原因、结束时刻并通知一次', () async {
    final TerminalSession terminal = session();
    var notifications = 0;
    terminal.addListener(() => notifications++);

    await terminal.close(reason: TerminalEndReason.closedByAgent);

    expect(terminal.status, TerminalSessionStatus.exited);
    expect(terminal.endReason, TerminalEndReason.closedByAgent);
    expect(terminal.endedAtMs, isNotNull);
    expect(notifications, greaterThanOrEqualTo(1));
    expect(terminal.hasEnded, isTrue);
    terminal.dispose();
  });

  test('重复关闭复用同一个结束过程', () async {
    final TerminalSession terminal = session();
    final Future<void> first = terminal.close(
      reason: TerminalEndReason.closedByUser,
    );
    final Future<void> second = terminal.close(
      reason: TerminalEndReason.closedByAgent,
    );
    expect(identical(first, second), isTrue, reason: '重复关闭应幂等');
    await first;
    expect(terminal.endReason, TerminalEndReason.closedByUser);
    terminal.dispose();
  });

  test('Windows 伪终端启动即关闭和持续输出时关闭均能释放句柄', () async {
    for (final flood in [false, true]) {
      final backend = ConPtyTerminalBackend.start(
        TerminalLaunchSpec(
          executable: 'cmd.exe',
          arguments: [
            '/d',
            if (flood) ...[
              '/c',
              'for /l %i in (1,1,100000) do @echo output-%i',
            ],
          ],
        ),
        columns: 120,
        lines: 30,
      );
      addTearDown(backend.dispose);
      if (flood) await backend.output.first.timeout(const Duration(seconds: 5));
      final codes = await Future.wait([backend.stop(), backend.stop()])
          .timeout(const Duration(seconds: 5));
      expect(codes.first, codes.last);
      expect(backend.isRunning, isFalse);
      expect(backend.writeBytes([13]), 0);
    }
  }, skip: !Platform.isWindows);

  test('启动失败按失败原因结束', () {
    final TerminalSession terminal = session();
    terminal.fail('程序不存在');

    expect(terminal.status, TerminalSessionStatus.failed);
    expect(terminal.endReason, TerminalEndReason.failed);
    expect(terminal.endedAtMs, isNotNull);
    terminal.dispose();
  });

  test('屏幕尾部按行数与字符数受限', () {
    final TerminalSession terminal = session();
    for (int index = 1; index <= 60; index++) {
      terminal.screen.write(utf8.encode('line$index\r\n'));
    }
    final String byLines = terminal.screenTail(maxLines: 5);
    expect(byLines.split('\n'), hasLength(5));
    expect(byLines, endsWith('line60'));
    final String bounded = terminal.screenTail(maxLines: 60, maxChars: 15);
    expect(bounded.length, lessThanOrEqualTo(15));
    expect(bounded, endsWith('line60'));
    terminal.dispose();
  });

  test('人接管后后台终端改归用户，AGENT 不再拥有', () {
    final TerminalSession terminal = session();
    expect(terminal.isAgentOwned, isTrue);
    expect(terminal.userControlled, isFalse);

    terminal.markUserControl();
    expect(terminal.userControlled, isTrue);
    expect(terminal.isAgentOwned, isTrue, reason: '接管输入不立即转移所有权');

    terminal.releaseToUser();
    expect(terminal.isAgentOwned, isFalse);
    expect(terminal.userControlled, isTrue);
    terminal.dispose();
  });

  test('结束事件只通知带归属的 AGENT 会话，且排除 AGENT 自关', () {
    final TerminalSessionEnded byUser = TerminalSessionEnded(
      id: 'pty-1',
      title: 't',
      kindLabel: 'PowerShell',
      origin: TerminalOrigin.agent,
      reason: TerminalEndReason.closedByUser,
      exitCode: null,
      endedAtMs: 1,
      ownerSpaceId: 's1',
      ownerConversationId: 'c1',
      tail: '',
    );
    expect(byUser.notifiesOwner, isTrue);

    final TerminalSessionEnded byAgent = TerminalSessionEnded(
      id: 'pty-1',
      title: 't',
      kindLabel: 'PowerShell',
      origin: TerminalOrigin.agent,
      reason: TerminalEndReason.closedByAgent,
      exitCode: null,
      endedAtMs: 1,
      ownerSpaceId: 's1',
      ownerConversationId: 'c1',
      tail: '',
    );
    expect(byAgent.notifiesOwner, isFalse);

    final TerminalSessionEnded userSession = TerminalSessionEnded(
      id: 'pty-2',
      title: 't',
      kindLabel: 'PowerShell',
      origin: TerminalOrigin.user,
      reason: TerminalEndReason.exited,
      exitCode: 0,
      endedAtMs: 1,
      ownerSpaceId: '',
      ownerConversationId: '',
      tail: '',
    );
    expect(userSession.notifiesOwner, isFalse);
  });
}
