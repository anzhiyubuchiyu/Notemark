import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_ui_tools.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

/// 后台终端桌面桥的权限、控制权切换和屏幕回读。
void main() {
  final Provider<DesktopAssistantUiToolBridge> bridgeProvider =
      Provider<DesktopAssistantUiToolBridge>(
        (Ref ref) => DesktopAssistantUiToolBridge(ref),
      );

  SshHost host({required bool allowAiAccess}) => SshHost(
    id: 'host-1',
    name: 'autotrate',
    host: '47.116.75.103',
    userName: 'Administrator',
    allowAiAccess: allowAiAccess,
  );

  ProviderContainer containerWith(_FakeSshHostRepository repository) {
    final ProviderContainer container = ProviderContainer(
      overrides: [sshHostRepositoryProvider.overrideWithValue(repository)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('未开启「允许 AI 访问」的主机拒绝打开 SSH 终端', () async {
    final ProviderContainer container = containerWith(
      _FakeSshHostRepository(<SshHost>[host(allowAiAccess: false)]),
    );
    final DesktopAssistantUiToolBridge bridge = container.read(bridgeProvider);
    final Map<String, dynamic> result = await bridge.openTerminal(
      <String, dynamic>{'kind': 'ssh', 'host': 'autotrate'},
      spaceId: 's',
      conversationId: 'conv-1',
    );
    expect(result['ok'], isFalse);
    expect(result['error'], contains('未开启「允许 AI 访问」'));
    expect(
      container.read(terminalSessionsProvider).sessions,
      isEmpty,
      reason: '被拒绝时不能留下空会话',
    );
  });

  test('不存在的主机、缺 host 与非法类型都给出可读错误', () async {
    final ProviderContainer container = containerWith(
      _FakeSshHostRepository(<SshHost>[host(allowAiAccess: true)]),
    );
    final DesktopAssistantUiToolBridge bridge = container.read(bridgeProvider);
    final Map<String, dynamic> missing = await bridge.openTerminal(
      <String, dynamic>{'kind': 'ssh', 'host': 'no-such-host'},
      spaceId: 's',
      conversationId: 'conv-1',
    );
    expect(missing['ok'], isFalse);
    expect(missing['error'], contains('没有找到主机'));

    final Map<String, dynamic> empty = await bridge.openTerminal(
      <String, dynamic>{'kind': 'ssh'},
      spaceId: 's',
      conversationId: 'conv-1',
    );
    expect(empty['ok'], isFalse);
    expect(empty['error'], contains('host 不能为空'));

    final Map<String, dynamic> badKind = await bridge.openTerminal(
      <String, dynamic>{'kind': 'telnet'},
      spaceId: 's',
      conversationId: 'conv-1',
    );
    expect(badKind['ok'], isFalse);
    expect(badKind['error'], contains('kind 必须是'));
  });

  test('本机后台终端按归属读写，接管后原对话只读，释放后用户可继续操作', () async {
    if (!Platform.isWindows) {
      return;
    }
    final ProviderContainer container = containerWith(
      _FakeSshHostRepository(const <SshHost>[]),
    );
    final DesktopAssistantUiToolBridge bridge = container.read(bridgeProvider);
    final Map<String, dynamic> opened = await bridge.openTerminal(
      <String, dynamic>{'kind': 'cmd', 'name': 'probe'},
      spaceId: 's',
      conversationId: 'conv-1',
      workspaceDirectory: Directory.current.path,
    );
    expect(opened['ok'], isTrue, reason: '${opened['error']}');
    final String sessionId = opened['session_id'] as String;
    expect(
      container.read(terminalSessionsProvider).sessions.single.origin,
      TerminalOrigin.agent,
    );

    final Map<String, dynamic> read = await bridge.readTerminal(
      <String, dynamic>{'session_id': sessionId},
      conversationId: 'conv-1',
    );
    expect(read['ok'], isTrue);
    expect(read['can_send'], isTrue);
    expect(read['alternate_screen'], isFalse);
    expect(read['columns'], 120);
    expect(read['rows'], 30);
    expect(read['screen'], isNotEmpty);
    final receipt = await bridge.sendTerminalInput({
      'sessionId': sessionId,
      'text': 'echo CHECK-PAGER-%GIT_PAGER%',
    }, conversationId: 'conv-1');
    expect(receipt['input_sent'], isTrue);
    expect(receipt['command_status'], 'unknown');
    expect(receipt, isNot(contains('exit_code')));
    expect(receipt['screen'], contains('CHECK-PAGER-cat'));
    final Map<String, dynamic> foreign = await bridge.readTerminal(
      <String, dynamic>{'session_id': sessionId},
      conversationId: 'conv-2',
    );
    expect(foreign['ok'], isFalse);

    // 人接管输入后 AGENT 不能再写入；关闭只把会话交给用户，进程继续。
    final controller = container.read(terminalSessionsProvider.notifier);
    expect(controller.agentTerminalCount('conv-1'), 1);
    final session = controller.sessionById(sessionId)!;
    final changes = controller.controlChanges.take(2).toList();
    session.markUserControl();
    session.markUserControl();
    expect(controller.agentTerminalCount('conv-1'), 0);
    final retained = await bridge.readTerminal({
      'session_id': sessionId,
    }, conversationId: 'conv-1');
    expect(retained['ok'], isTrue);
    expect(retained['user_controlled'], isTrue);
    expect(retained['can_send'], isFalse);
    await controller.reapIdleSessions(after: Duration.zero);
    expect(session.isRunning, isTrue);
    final Map<String, dynamic> blocked = await bridge.sendTerminalInput(
      <String, dynamic>{'session_id': sessionId, 'input': 'echo x'},
      conversationId: 'conv-1',
    );
    expect(blocked['ok'], isFalse);
    expect(blocked['error'], contains('用户接管'));
    final Map<String, dynamic> released = await bridge.closeTerminal(
      <String, dynamic>{'session_id': sessionId},
      conversationId: 'conv-1',
    );
    expect(released['released_to_user'], isTrue);
    expect((await changes).map((event) => event.detached), [false, true]);
    expect(container.read(terminalSessionsProvider).sessions, hasLength(1));

    final detached = await bridge.readTerminal({
      'session_id': sessionId,
    }, conversationId: 'conv-1');
    expect(detached['ok'], isFalse);
    expect(session.acceptsUserInput, isTrue);

    // 交给用户后由用户关闭。
    await container.read(terminalSessionsProvider.notifier).close(sessionId);
    expect(container.read(terminalSessionsProvider).sessions, isEmpty);
  });

  test('接管后关闭终端不携带屏幕，也不唤醒原对话', () async {
    if (!Platform.isWindows) return;
    final container = containerWith(_FakeSshHostRepository([]));
    final controller = container.read(terminalSessionsProvider.notifier);
    final session = controller.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: 's',
      ownerConversationId: 'c',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final ended = controller.ended.first;
    session.markUserControl();
    session.screen.write('private screen'.codeUnits);
    await controller.close(session.id);
    final event = await ended;
    expect(event.notifiesOwner, isFalse);
    expect(event.tail, isEmpty);
  });

  test('后端拒绝或仅写入部分字节时，回执不确认完整发送，也不自动补发', () async {
    final backend = _ShortWriteBackend();
    final session = TerminalSession(
      id: 'limited',
      title: 'sample',
      kind: TerminalKind.commandPrompt,
      columns: 80,
      lines: 12,
      origin: TerminalOrigin.agent,
      ownerConversationId: 'c',
    );
    addTearDown(session.dispose);
    await session.start(backend: backend);
    final container = ProviderContainer(
      overrides: [
        terminalSessionsProvider.overrideWith(() => _ScreenSessions(session)),
      ],
    );
    addTearDown(container.dispose);
    final bridge = container.read(bridgeProvider);
    Future<Map<String, dynamic>> send() => bridge.sendTerminalInput({
      'sessionId': session.id,
      'text': '你',
    }, conversationId: 'c');
    final rejected = await send();
    expect(rejected['ok'], isFalse);
    expect(rejected['input_sent'], isFalse);
    expect(rejected, isNot(contains('input_partial')));
    backend.accepted = 3;
    final partial = await send();
    expect(partial['ok'], isFalse);
    expect(partial['input_sent'], isFalse);
    expect(partial['input_partial'], isTrue);
    expect(partial['command_status'], 'unknown');
    expect(backend.lengths, [4, 4]);
  });

  test('发送后等待回读时断开关联，回执不能包含用户屏幕', () async {
    if (!Platform.isWindows) return;
    final container = containerWith(_FakeSshHostRepository([]));
    final controller = container.read(terminalSessionsProvider.notifier);
    final bridge = container.read(bridgeProvider);
    final opened = await bridge.openTerminal(
      {'kind': 'cmd'},
      spaceId: 's',
      conversationId: 'c',
    );
    final session = controller.sessionById(opened['session_id'] as String)!;
    final sent = bridge.sendTerminalInput({
      'sessionId': session.id,
      'text': 'echo SENT',
    }, conversationId: 'c');
    session.markUserControl();
    controller.releaseToUser(session.id);
    session.screen.write('private screen'.codeUnits);
    final receipt = await sent;
    expect(receipt, isNot(contains('screen')));
    expect(receipt['input_sent'], isTrue);
    expect(receipt['released_to_user'], isTrue);
    expect(session.acceptsUserInput, isTrue);
    await controller.closeAll();
  });

  test('仅 AI 创建的本地终端禁用 Git 分页', () async {
    if (!Platform.isWindows) return;
    final container = containerWith(_FakeSshHostRepository([]));
    final controller = container.read(terminalSessionsProvider.notifier);
    final user = controller.createLocal(TerminalKind.commandPrompt);
    final agent = controller.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
    );
    expect(user.launchSpec!.environment, isNot(contains('GIT_PAGER')));
    expect(agent.launchSpec!.environment['GIT_PAGER'], 'cat');
    await controller.closeAll();
  });

  test('按游标读取追加行，翻页不覆盖游标，重绘和尺寸变化回退完整屏幕', () async {
    final session = TerminalSession(
      id: 's1',
      title: 'sample',
      kind: TerminalKind.commandPrompt,
      columns: 80,
      lines: 12,
      origin: TerminalOrigin.agent,
      ownerConversationId: 'c',
    );
    addTearDown(session.dispose);
    final container = ProviderContainer(
      overrides: [
        terminalSessionsProvider.overrideWith(() => _ScreenSessions(session)),
      ],
    );
    addTearDown(container.dispose);
    final bridge = container.read(bridgeProvider);
    Future<Map<String, dynamic>> read({int? since, int offset = 0}) =>
        bridge.readTerminal({
          'sessionId': session.id,
          'count': 3,
          'offset': offset,
          'since': since,
        }, conversationId: 'c');
    session.screen.write('one\r\ntwo\r\nthree'.codeUnits);
    final first = await read();
    expect(first['screen'], 'one\ntwo\nthree');
    final cursor = first['screen_cursor'] as int;
    expect((await read(since: cursor))['screen'], isEmpty);
    session.screen.write('\r\nthree'.codeUnits);
    expect((await read(offset: 2))['screen'], 'one\ntwo');
    final appended = await read(since: cursor);
    expect(appended['screen_mode'], 'append');
    expect(appended['screen'], 'three');
    session.screen.write('\rTHREE'.codeUnits);
    final redraw = await read(since: appended['screen_cursor']);
    expect(redraw['screen_mode'], 'full');
    expect(redraw['screen'], 'two\nthree\nTHREE');
    session.resize(42, 10);
    final resized = await read(since: redraw['screen_cursor']);
    expect(resized['screen_mode'], 'full');
    expect(resized['columns'], 42);
    session.screen.write('\x1b[?1049hHELP'.codeUnits);
    final tui = await read(since: resized['screen_cursor']);
    expect(tui['screen_mode'], 'full');
    expect(tui['alternate_screen'], isTrue);
    expect(tui['screen'], contains('HELP'));
    expect((await read(since: cursor))['screen_mode'], 'full');
  });

  test('删除对话只回收仍由 AI 控制的终端，已接管的会话保留原进程', () async {
    if (!Platform.isWindows) return;
    final container = containerWith(_FakeSshHostRepository([]));
    final controller = container.read(terminalSessionsProvider.notifier);
    TerminalSession create() => controller.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: 's',
      ownerConversationId: 'c',
    );
    final owned = create();
    final retained = create()..markUserControl();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await controller.closeAgentTerminalsForConversation('s', 'c');
    expect(owned.hasEnded, isTrue);
    expect(controller.sessionById(owned.id), isNull);
    expect(controller.sessionById(retained.id), same(retained));
    expect(retained.isAgentOwned, isFalse);
    expect(retained.acceptsUserInput, isTrue);
    expect(controller.agentTerminals('c'), isEmpty);
    await controller.closeAll();
  });

  test('只能在发起它的会话里读写后台终端', () async {
    final ProviderContainer container = containerWith(
      _FakeSshHostRepository(const <SshHost>[]),
    );
    final DesktopAssistantUiToolBridge bridge = container.read(bridgeProvider);
    for (final Future<Map<String, dynamic>> Function() call
        in <Future<Map<String, dynamic>> Function()>[
          () => bridge.readTerminal(<String, dynamic>{
            'session_id': 'missing',
          }, conversationId: 'conv-1'),
          () => bridge.sendTerminalInput(<String, dynamic>{
            'session_id': 'missing',
            'input': 'ls',
          }, conversationId: 'conv-1'),
          () => bridge.closeTerminal(<String, dynamic>{
            'session_id': 'missing',
          }, conversationId: 'conv-1'),
        ]) {
      final Map<String, dynamic> result = await call();
      expect(result['ok'], isFalse);
      expect(result['error'], contains('没有找到本次对话打开的后台终端'));
    }
    expect(
      bridge.terminalRequiresRemote('missing', conversationId: 'conv-1'),
      isFalse,
    );
  });
}

class _ShortWriteBackend extends Fake implements TerminalBackend {
  final _output = StreamController<Uint8List>();
  final lengths = <int>[];
  int accepted = 0;

  @override
  Stream<Uint8List> get output => _output.stream;

  @override
  bool get isRunning => true;

  @override
  int writeBytes(List<int> data) {
    lengths.add(data.length);
    return accepted;
  }

  @override
  void setPolling({
    required TerminalPollingTier tier,
    required Duration interval,
  }) {}

  @override
  void dispose() => unawaited(_output.close());
}

class _ScreenSessions extends TerminalSessionsController {
  _ScreenSessions(this.session);
  final TerminalSession session;

  @override
  TerminalSessionsState build() => TerminalSessionsState(sessions: [session]);
}

class _FakeSshHostRepository implements SshHostRepository {
  _FakeSshHostRepository(this.hosts);

  final List<SshHost> hosts;

  @override
  Future<List<SshHost>> loadHosts() async => hosts;

  @override
  Future<void> saveHost(
    SshHost host, {
    String? password,
    bool clearPassword = false,
  }) async {}

  @override
  Future<void> deleteHost(String id) async {}

  @override
  Future<String?> readPassword(String id) async => null;

  @override
  Future<void> clearPassword(String id) async {}

  @override
  String knownHostsPath(String id) => 'known-hosts/$id';

  @override
  Future<void> ensureKnownHostsDirectory() async {}

  @override
  Future<void> clearKnownHost(String id) async {}

  @override
  Future<String> exportHosts() async => '{"version":1,"hosts":[]}';

  @override
  Future<int> importHosts(String raw) async => 0;
}
