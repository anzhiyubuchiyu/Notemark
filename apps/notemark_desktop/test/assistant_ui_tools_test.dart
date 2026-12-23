import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';
import 'package:notemark_desktop/features/assistant/assistant_ui_tools.dart';

class _UiBridge implements AssistantUiToolBridge {
  String revision = 'r1';
  var writes = 0;
  int remoteOpens = 0;
  int remoteInputs = 0;
  String? lastRemoteConversation;
  String? lastJobWorkspace;
  @override
  void contentChanged() {}
  @override
  void todosChanged() {}
  @override
  Map<String, dynamic> readTheme() => <String, dynamic>{
    'expected_revision': revision,
  };
  @override
  Future<Map<String, dynamic>> writeTheme(
    Map<String, dynamic> args, {
    required bool create,
  }) async {
    if (args['expected_revision'] != revision) {
      throw const FormatException('主题已变化');
    }
    writes++;
    revision = 'r$writes-next';
    return <String, dynamic>{'saved': true};
  }

  @override
  Future<Map<String, dynamic>> openTerminal(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  }) async {
    remoteOpens++;
    lastRemoteConversation = conversationId;
    return <String, dynamic>{
      'ok': true,
      'sessionId': 'remote-1',
      'screen': 'prompt',
    };
  }

  @override
  Future<Map<String, dynamic>> remoteFile(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    required String workspaceDirectory,
    required bool Function() allowed,
  }) async => {'ok': allowed(), 'local_path': args['localPath']};

  @override
  Future<Map<String, dynamic>> readTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  }) async => <String, dynamic>{
    'ok': true,
    'sessionId': args['sessionId'],
    'screen': 'prompt',
  };

  @override
  Future<Map<String, dynamic>> sendTerminalInput(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool Function()? allowed,
  }) async {
    remoteInputs++;
    return <String, dynamic>{'ok': true, 'screen': 'output'};
  }

  @override
  Future<Map<String, dynamic>> closeTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  }) async => <String, dynamic>{'ok': true, 'closed': true};

  @override
  Future<Map<String, dynamic>> listTerminals(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool includeSavedHosts = false,
  }) async => <String, dynamic>{
    'ok': true,
    if (includeSavedHosts)
      'saved_hosts': [
        {'id': 'demo-1'},
      ],
    'terminals': <Map<String, dynamic>>[
      <String, dynamic>{
        'sessionId': 'remote-1',
        'status': '运行中',
        'kind': 'ssh',
      },
    ],
  };

  @override
  bool terminalRequiresRemote(
    String sessionId, {
    required String conversationId,
    String? spaceId,
  }) => sessionId == 'remote-1';

  @override
  Future<Map<String, dynamic>> startJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  }) async {
    lastJobWorkspace = workspaceDirectory;
    return <String, dynamic>{
      'ok': true,
      'id': 'job-1',
      'status': 'running',
      'running': true,
    };
  }

  @override
  Future<Map<String, dynamic>> readJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async => <String, dynamic>{
    'ok': true,
    'status': 'completed',
    'running': false,
    'exit_code': 0,
    'output': 'job output',
    'next_offset': 10,
  };

  @override
  Future<Map<String, dynamic>> killJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async => <String, dynamic>{'ok': true, 'status': 'killed'};

  @override
  Future<Map<String, dynamic>> listJobs(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async => <String, dynamic>{
    'ok': true,
    'jobs': <Map<String, dynamic>>[
      <String, dynamic>{'id': 'job-1', 'status': 'completed'},
    ],
  };
}

AssistantToolCall _call(
  String name, [
  Map<String, dynamic> args = const <String, dynamic>{},
]) => AssistantToolCall(id: name, name: name, argumentsJson: jsonEncode(args));

void main() {
  late _UiBridge bridge;
  setUp(() => bridge = _UiBridge());
  DesktopToolExecutor executor({
    AssistantPermissionMode mode = AssistantPermissionMode.fullAccess,
    Future<bool> Function(AssistantToolCall)? confirm,
    AssistantDataPermissions dataPermissions = AssistantDataPermissions.all,
    String workspaceDirectory = '',
  }) => DesktopToolExecutor(
    paths: NotemarkV2PathsImpl('unused-ui-test-root'),
    spaceId: 's',
    conversationId: 'conv-1',
    allowWrites: true,
    mode: mode,
    uiToolBridge: bridge,
    dataPermissions: dataPermissions,
    confirmationPrompter: confirm,
    workspaceDirectory: workspaceDirectory,
  );

  test('只读模式允许读取但禁止主题修改', () async {
    for (final AssistantPermissionMode mode in <AssistantPermissionMode>[
      AssistantPermissionMode.readonly,
    ]) {
      var confirmations = 0;
      final DesktopToolExecutor tools = executor(
        mode: mode,
        confirm: (_) async {
          confirmations++;
          return true;
        },
      );
      expect(await tools.execute(_call('read_theme')), contains('r1'));
      expect(
        await tools.execute(
          _call('write_theme', <String, dynamic>{
            'expected_revision': 'r1',
            'patch': <String, dynamic>{},
          }),
        ),
        contains('未授权'),
      );
      expect(confirmations, 0);
    }
    expect(bridge.writes, 0);
  });

  test('全部工作区权限仍须每次确认，拒绝后没有修改', () async {
    var confirmations = 0;
    final DesktopToolExecutor tools = executor(
      confirm: (_) async {
        confirmations++;
        return false;
      },
    );
    await tools.execute(_call('read_theme'));
    expect(
      await tools.execute(
        _call('write_theme', <String, dynamic>{
          'expected_revision': 'r1',
          'patch': <String, dynamic>{},
        }),
      ),
      contains('授权'),
    );
    expect(confirmations, 1);
    expect(bridge.writes, 0);
  });

  test('必须本轮先读，写入后令牌不能重用', () async {
    final DesktopToolExecutor tools = executor(confirm: (_) async => true);
    final AssistantToolCall write = _call('write_theme', <String, dynamic>{
      'expected_revision': 'r1',
      'patch': <String, dynamic>{},
    });
    expect(await tools.execute(write), contains('请先 read_theme'));
    await tools.execute(_call('read_theme'));
    expect(await tools.execute(write), contains('saved'));
    expect(await tools.execute(write), contains('请先 read_theme'));
    expect(bridge.writes, 1);
  });

  test('工具设置禁用时不读取或确认', () async {
    final DesktopToolExecutor tools = DesktopToolExecutor(
      paths: NotemarkV2PathsImpl('unused-ui-test-root'),
      spaceId: 's',
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
      uiToolBridge: bridge,
      disabledToolNames: <String>{'write_theme'},
      confirmationPrompter: (_) async => throw StateError('不应确认'),
    );
    expect(await tools.execute(_call('write_theme')), contains('禁用'));
    expect(bridge.writes, 0);
  });

  test('SSH 后台终端受「远程」权限约束，本机终端不受限', () async {
    final DesktopToolExecutor denied = executor(
      dataPermissions: const AssistantDataPermissions(remote: false),
      confirm: (_) async => true,
    );
    final String blocked = await denied.execute(
      _call('terminal_open', <String, dynamic>{'kind': 'ssh', 'host': 'demo'}),
    );
    expect(blocked, contains('「远程」权限'));
    expect(blocked, contains('permission_denied'));
    final String readBlocked = await denied.execute(
      _call('terminal_read', <String, dynamic>{'sessionId': 'remote-1'}),
    );
    expect(readBlocked, contains('「远程」权限'));
    expect(bridge.remoteOpens, 0);

    final String local = await denied.execute(
      _call('terminal_open', <String, dynamic>{'kind': 'powershell'}),
    );
    expect(local, contains('remote-1'), reason: '本机终端不需要「远程」许可');
    expect(bridge.remoteOpens, 1);

    final DesktopToolExecutor allowed = executor(confirm: (_) async => true);
    final String opened = await allowed.execute(
      _call('terminal_open', <String, dynamic>{'kind': 'ssh', 'host': 'demo'}),
    );
    expect(opened, contains('remote-1'));
    expect(bridge.lastRemoteConversation, 'conv-1');

    final String read = await allowed.execute(
      _call('terminal_read', <String, dynamic>{'sessionId': 'remote-1'}),
    );
    expect(read, contains('prompt'));

    final list = _call('terminal_read', {'action': 'list'});
    final String listed = await allowed.execute(list);
    expect(listed, contains('remote-1'));
    expect(listed, contains('demo-1'));
    final localOnly = jsonDecode(await denied.execute(list));
    expect(localOnly['terminals'], isEmpty);
    expect(localOnly, isNot(contains('saved_hosts')));
  });

  test('后台终端写入在只读模式被拒绝，编辑档确认后放行', () async {
    var confirmations = 0;
    final DesktopToolExecutor readonly = executor(
      mode: AssistantPermissionMode.readonly,
      confirm: (_) async {
        confirmations++;
        return true;
      },
    );
    final String denied = await readonly.execute(
      _call('terminal_send', <String, dynamic>{
        'sessionId': 'remote-1',
        'text': 'ls',
      }),
    );
    expect(denied, contains('未授权'));
    expect(confirmations, 0);
    expect(bridge.remoteInputs, 0);

    final DesktopToolExecutor editing = executor(
      mode: AssistantPermissionMode.acceptEdits,
      confirm: (_) async {
        confirmations++;
        return true;
      },
    );
    final String sent = await editing.execute(
      _call('terminal_send', <String, dynamic>{
        'sessionId': 'remote-1',
        'text': 'ls',
      }),
    );
    expect(sent, contains('output'));
    expect(confirmations, 1);
    expect(bridge.remoteInputs, 1);
  });

  test('远程目录只读可查，传输要求远程许可和写入权限，编辑档逐次确认', () async {
    final denied = executor(
      dataPermissions: const AssistantDataPermissions(remote: false),
    );
    final readOnly = executor(mode: AssistantPermissionMode.readonly);
    var confirmations = 0;
    final tools = executor(
      mode: AssistantPermissionMode.acceptEdits,
      confirm: (_) async {
        confirmations++;
        return true;
      },
    );
    for (final action in ['list', 'upload', 'download']) {
      final call = _call('remote_file', {
        'action': action,
        'hostId': 'demo',
        if (action != 'list') ...{
          'remotePath': '/sample.bin',
          'localPath': 'sample.bin',
        },
      });
      expect(await denied.execute(call), contains('permission_denied'));
      if (action == 'list') {
        expect(jsonDecode(await readOnly.execute(call))['ok'], isTrue);
        expect(jsonDecode(await tools.execute(call))['ok'], isTrue);
      } else {
        expect(await readOnly.execute(call), contains('permission_denied'));
        expect(await tools.execute(call), contains('sample.bin'));
      }
    }
    expect(confirmations, 2);
    expect(bridge.remoteInputs, 0);
    expect(
      await tools.execute(
        _call('remote_file', {'action': 'upload', 'hostId': 'demo'}),
      ),
      contains('invalid_arguments'),
    );
    expect(
      await tools.execute(
        _call('remote_file', {'action': 'remove', 'hostId': 'demo'}),
      ),
      contains('invalid_arguments'),
    );
  });

  test('确认上传期间关闭远程权限或降为只读，原工具不能继续上传', () async {
    const initial = AiProviderConfig(
      providerId: 'test',
      protocol: AiProtocol.chatCompletions,
      baseUrl: '',
      model: 'test',
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
    );
    for (final next in [
      initial.copyWith(allowWrites: false),
      initial.copyWith(mode: AssistantPermissionMode.readonly),
      initial.copyWith(
        dataPermissions: const AssistantDataPermissions(remote: false),
      ),
      initial.copyWith(disabledToolNames: {'remote_file'}),
    ]) {
      var live = initial;
      final tools = DesktopToolExecutor(
        paths: NotemarkV2PathsImpl('unused-ui-test-root'),
        spaceId: 's',
        conversationId: 'c',
        mode: initial.mode,
        allowWrites: true,
        currentConfig: () => live,
        uiToolBridge: bridge,
        confirmationPrompter: (_) async {
          live = next;
          return true;
        },
      );
      final result = await tools.execute(
        _call('remote_file', {
          'action': 'upload',
          'hostId': 'demo',
          'remotePath': 'report.bin',
          'localPath': 'report.bin',
        }),
      );
      expect(result, contains('permission_denied'));
    }
  });

  test('job_start 把会话工作目录传给后台任务桥', () async {
    final DesktopToolExecutor tools = executor(
      workspaceDirectory: r'C:\workspace',
    );
    final String started = await tools.execute(
      _call('job_start', <String, dynamic>{'command': 'echo hi'}),
    );
    expect(started, contains('job-1'));
    expect(bridge.lastJobWorkspace, r'C:\workspace');
  });
}
