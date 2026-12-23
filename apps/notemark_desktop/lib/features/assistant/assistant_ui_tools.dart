import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../library/theme_library.dart';
import 'assistant_remote_files.dart';
import '../terminal/ssh_hosts.dart';
import '../terminal/terminal_kind.dart';
import '../terminal/terminal_providers.dart';
import '../terminal/terminal_session.dart';

/// 后台任务注册表：本会话命令以独立子进程运行，进程退出即结算。
final Provider<JobRegistry> jobRegistryProvider = Provider<JobRegistry>((
  Ref ref,
) {
  final JobRegistry registry = JobRegistry();
  ref.onDispose(registry.dispose);
  return registry;
});

/// 桌面 UI 状态通过回调注入，不进入独立 AI 协议包。
abstract interface class AssistantUiToolBridge {
  Map<String, dynamic> readTheme();
  Future<Map<String, dynamic>> writeTheme(
    Map<String, dynamic> args, {
    required bool create,
  });

  /// 打开一个后台终端（本机 shell 或已保存的 SSH 主机），返回会话与当前屏幕。
  ///
  /// 本机终端默认在 [workspaceDirectory] 启动；SSH 终端要求主机开启
  /// 「允许 AI 访问」，并在打开前由调用方检查「远程」许可。
  Future<Map<String, dynamic>> openTerminal(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  });

  /// 按授权主机执行 SFTP 操作，连接与界面和终端会话相互独立。
  Future<Map<String, dynamic>> remoteFile(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    required String workspaceDirectory,
    required bool Function() allowed,
  });

  /// 读取本次会话自己打开的后台终端屏幕。
  Future<Map<String, dynamic>> readTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  });

  /// 向本次会话自己打开的后台终端写入输入。
  Future<Map<String, dynamic>> sendTerminalInput(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool Function()? allowed,
  });

  /// 关闭本次会话自己打开的后台终端。
  Future<Map<String, dynamic>> closeTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  });

  /// 仅在有远程授权时附带已保存的 SSH 主机摘要。
  Future<Map<String, dynamic>> listTerminals(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool includeSavedHosts = false,
  });

  /// 目标会话是否需要「远程」许可（SSH 终端）。
  bool terminalRequiresRemote(
    String sessionId, {
    required String conversationId,
    String? spaceId,
  });

  /// 启动一个后台任务：把一条命令作为独立子进程运行，立即返回，不阻塞模型。
  ///
  /// [workspaceDirectory] 是会话工作目录：相对 `cwd` 按它解析，省略 `cwd` 时也用它。
  Future<Map<String, dynamic>> startJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  });

  /// 读取后台任务输出；给 wait/timeout 时阻塞到任务结算（超时返回快照）。
  Future<Map<String, dynamic>> readJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  });

  /// 结束一个后台任务。
  Future<Map<String, dynamic>> killJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  });

  /// 列出本会话的后台任务。
  Future<Map<String, dynamic>> listJobs(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  });

  /// Agent 成功写入内容后通知界面刷新内容索引（新建/修改的笔记、知识库条目）。
  void contentChanged();

  /// Agent 成功写入待办后通知界面刷新待办列表与详情。
  void todosChanged();
}

class DesktopAssistantUiToolBridge implements AssistantUiToolBridge {
  DesktopAssistantUiToolBridge(this.ref);
  final Ref ref;

  @override
  void contentChanged() {
    // Agent 的 content 写走独立数据库连接，不会自动让页面缓存失效；主动刷新
    // 内容索引，列表才能立刻看到新建/修改的笔记与知识库条目。
    ref.invalidate(documentIndexProvider);
  }

  @override
  void todosChanged() {
    // 同理：待办写入也走独立连接，不刷新的话列表要等用户切页才更新。
    ref.invalidate(todosProvider);
  }

  String _revision(Object data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  @override
  Map<String, dynamic> readTheme() {
    final AppSettings settings = ref.read(appSettingsProvider).requireValue;
    final NotemarkThemeProfile? profile = ref.read(activeThemeProfileProvider);
    final Map<String, dynamic> data =
        profile?.data ??
        <String, dynamic>{
          'schemaVersion': 1,
          'id': defaultThemeId,
          'name': defaultThemeName,
          'colors': <String, dynamic>{
            'light': <String, dynamic>{},
            'dark': <String, dynamic>{},
          },
        };
    final Map<String, dynamic> snapshot = <String, dynamic>{
      'theme': data,
      'mode': settings.themePreference.name,
    };
    return <String, dynamic>{
      ...snapshot,
      'expected_revision': _revision(snapshot),
    };
  }

  Map<String, dynamic> _merge(
    Map<String, dynamic> current,
    Map<String, dynamic> patch,
  ) {
    final Map<String, dynamic> result = Map<String, dynamic>.from(current);
    for (final MapEntry<String, dynamic> entry in patch.entries) {
      if (entry.value == null) {
        result.remove(entry.key);
      } else if (entry.value is Map) {
        result[entry.key] = _merge(
          current[entry.key] is Map
              ? Map<String, dynamic>.from(current[entry.key] as Map)
              : <String, dynamic>{},
          Map<String, dynamic>.from(entry.value as Map),
        );
      } else {
        result[entry.key] = entry.value;
      }
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>> writeTheme(
    Map<String, dynamic> args, {
    required bool create,
  }) async {
    final Map<String, dynamic> snapshot = readTheme();
    if (args['expected_revision'] != snapshot['expected_revision']) {
      throw const FormatException('主题已变化，请重新 read_theme 并确认。');
    }
    final Map<String, dynamic> patch = Map<String, dynamic>.from(
      args['patch'] as Map? ?? <String, dynamic>{},
    );
    if (patch.containsKey('id') || patch.containsKey('schemaVersion')) {
      throw const FormatException('patch 不可修改主题 ID 或版本。');
    }
    final Map<String, dynamic> colorPatch = Map<String, dynamic>.from(
      patch['colors'] as Map? ?? <String, dynamic>{},
    );
    for (final String mode in <String>['light', 'dark']) {
      final Object? palette = patch.remove(mode);
      if (palette != null) colorPatch[mode] = palette;
      final Object? colors = colorPatch[mode];
      if (colors != null && colors is! Map) {
        throw FormatException('$mode 必须是颜色映射。');
      }
      if (colors is Map) {
        for (final MapEntry<dynamic, dynamic> entry in colors.entries) {
          if (entry.value != null &&
              (entry.value is! String ||
                  !RegExp(r'^#(?:[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$')
                      .hasMatch(entry.value as String))) {
            throw FormatException('颜色无效：$mode.${entry.key}');
          }
        }
      }
    }
    patch['colors'] = colorPatch;
    final Map<String, dynamic> current = Map<String, dynamic>.from(
      snapshot['theme'] as Map,
    );
    final bool needsCopy = create || isBuiltInTheme(current['id']);
    final Map<String, dynamic> data = _merge(current, patch);
    if (needsCopy) {
      data['id'] = 'custom-${DateTime.now().microsecondsSinceEpoch}';
    }
    if (create) {
      final String name = (args['name'] as String? ?? '').trim();
      if (name.isEmpty) throw const FormatException('主题名称不能为空。');
      data['name'] = name;
    } else if (needsCopy && data['name'] == current['name']) {
      data['name'] = '自定义主题';
    }
    final NotemarkThemeProfile profile = NotemarkThemeProfile.fromJson(data);
    final ThemeLibraryController controller = ref.read(
      themeLibraryProvider.notifier,
    );
    await controller.save(profile);
    await controller.apply(profile.id);
    return <String, dynamic>{'saved': true, ...readTheme()};
  }

  // ── 后台终端 ────────────────────────────────────────────────────────

  /// 模型可打开的终端类型；`powershell` 是系统默认 shell。
  static const Map<String, TerminalKind> _terminalKinds =
      <String, TerminalKind>{
        'powershell': TerminalKind.systemDefault,
        'cmd': TerminalKind.commandPrompt,
        'wsl': TerminalKind.wsl,
        'ssh': TerminalKind.ssh,
      };

  Map<String, dynamic> _terminalError(String message) => <String, dynamic>{
    'ok': false,
    'error': message,
    'retriable': false,
  };

  /// 按名称、主机地址或登录目标匹配已保存的主机。
  SshHost? _matchRemoteHost(List<SshHost> hosts, String wanted) {
    final String needle = wanted.trim().toLowerCase();
    if (needle.isEmpty) {
      return null;
    }
    for (final host in hosts) {
      if (host.id == wanted) return host;
    }
    SshHost? byName;
    SshHost? byAddress;
    for (final SshHost host in hosts) {
      if (byName == null &&
          (host.id.toLowerCase() == needle ||
              host.displayName.toLowerCase() == needle)) {
        byName = host;
      }
      if (byAddress == null &&
          (host.host.toLowerCase() == needle ||
              host.target.toLowerCase() == needle)) {
        byAddress = host;
      }
    }
    return byName ?? byAddress;
  }

  Map<String, dynamic> _terminalSummary(TerminalSession session) => {
    'session_id': session.id,
    'title': session.title,
    'kind': session.kind.wireName,
    'user_controlled': session.userControlled,
    'can_send': session.acceptsAgentInput,
    'status': session.statusLabel,
    'columns': session.columns,
    'rows': session.lines,
    'alternate_screen': session.screen.isAlternateScreen,
    if (session.sshHost != null) ...{
      'host': session.sshHost!.displayName,
      'host_id': session.sshHost!.id,
      'reconnect_state': session.reconnectState.phase.name,
      'reconnect_attempt': session.reconnectState.attempt,
    },
    if (session.hasEnded && session.exitCode != null)
      'exit_code': session.exitCode,
    if (session.endReason != null) 'end_reason': session.endReason!.name,
    'idle_ms': session.idleMs,
    'idle': session.isIdle,
    'polling_tier': session.pollingTier.name,
  };

  Map<String, dynamic> _terminalState(
    TerminalSession session, {
    int lines = 40,
    int offset = 0,
    int? since,
  }) {
    final frame = session.readScreen(
      count: lines,
      offset: offset,
      since: since,
    );
    return {
      'ok': true,
      ..._terminalSummary(session),
      'origin': session.origin.label,
      if (session.ownerConversationId.isNotEmpty)
        'owner_conversation_id': session.ownerConversationId,
      if (session.errorMessage != null) 'error': session.errorMessage,
      if (frame.cursor != null) 'screen_cursor': frame.cursor,
      'screen_mode': frame.mode,
      if (frame.reset != null) 'screen_reset': frame.reset,
      'screen': frame.text,
    };
  }

  Iterable<TerminalSession> _ownedTerminals(
    String conversationId,
    String? spaceId,
  ) => ref
      .read(terminalSessionsProvider)
      .sessions
      .where(
        (session) =>
            conversationId.isNotEmpty &&
            session.isAgentOwned &&
            (spaceId == null || session.ownerSpaceId == spaceId) &&
            session.ownerConversationId == conversationId,
      );

  /// 列表、权限检查与实际输入从同一组可见终端查找，不按标题或默认会话回退。
  TerminalSession? _ownedTerminal(
    String sessionId,
    String conversationId, [
    String? spaceId,
  ]) {
    if (sessionId.isEmpty) return null;
    for (final session in _ownedTerminals(conversationId, spaceId)) {
      if (session.id == sessionId) return session;
    }
    return null;
  }

  /// 异步启动或写入后只在控制权仍属于原对话时附带画面。
  Map<String, dynamic>? _controlChangeAfterWait(
    TerminalSession session,
    String conversationId, {
    String? spaceId,
  }) {
    final linked = identical(
      _ownedTerminal(session.id, conversationId, spaceId),
      session,
    );
    if (linked && session.agentControlled) return null;
    return <String, dynamic>{
      'session_id': session.id,
      'user_controlled': session.userControlled,
      'can_send': false,
      if (!linked && session.userControlled) 'released_to_user': true,
      'notice': linked ? '用户已接管。暂停该终端相关操作，等用户指示。' : '终端已关闭或断开关联。不要重复发送或另开终端重试。',
    };
  }

  Future<void> _awaitRemoteReady(
    TerminalSession session, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (session.hasEnded || session.userControlled || session.isRunning) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    // 给登录横幅与提示符留出渲染时间，返回的屏幕才有内容可看。
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }

  @override
  Future<Map<String, dynamic>> openTerminal(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  }) async {
    if (conversationId.isEmpty) return _terminalError('终端需要明确的会话归属。');
    // `kind` 决定后端；省略时按默认的 PowerShell 处理。
    final String rawKind = '${args['kind'] ?? ''}'.trim();
    final String kindName = rawKind.isEmpty ? 'powershell' : rawKind;
    final TerminalKind? kind = _terminalKinds[kindName];
    if (kind == null) {
      return _terminalError('kind 必须是 ${_terminalKinds.keys.join(' / ')} 之一。');
    }
    final String name = '${args['name'] ?? ''}'.trim();
    final String cwd = '${args['cwd'] ?? ''}'.trim();
    // 后台终端跨工具调用保留，限制每会话同时占用的数量，避免模型反复开新终端。
    final int active = ref
        .read(terminalSessionsProvider.notifier)
        .agentTerminalCount(conversationId);
    if (active >= 4) {
      return _terminalError(
        '本会话已有 $active 个后台终端在运行，最多同时保留 4 个；'
        '请先用 terminal_close 关闭不用的终端。',
      );
    }
    if (kind == TerminalKind.ssh) {
      final String wanted = '${args['host'] ?? ''}'.trim();
      if (wanted.isEmpty) {
        return _terminalError('kind=ssh 时 host 不能为空。');
      }
      final SshHostRepository repository = ref.read(sshHostRepositoryProvider);
      final List<SshHost> hosts = await repository.loadHosts();
      final SshHost? host = _matchRemoteHost(hosts, wanted);
      if (host == null) {
        return _terminalError('没有找到主机「$wanted」。请确认已在终端 › SSH 连接管理中保存该主机。');
      }
      if (!host.allowAiAccess) {
        return _terminalError(
          '主机「${host.displayName}」未开启「允许 AI 访问」，'
          '请先在终端 › SSH 连接管理中打开并保存。',
        );
      }
      final String? ssh = TerminalLauncher.findExecutable(<String>['ssh']);
      if (ssh == null) {
        return _terminalError('没有找到 ssh.exe，请先安装 OpenSSH 客户端。');
      }
      final String? password = host.authMethod == SshAuthMethod.password
          ? await repository.readPassword(host.id)
          : null;
      final TerminalSession session = ref
          .read(terminalSessionsProvider.notifier)
          .createSsh(
            host,
            password: password,
            sshExecutable: ssh,
            origin: TerminalOrigin.agent,
            ownerSpaceId: spaceId,
            ownerConversationId: conversationId,
            title: name.isEmpty ? null : name,
          );
      await _awaitRemoteReady(session);
      final change = _controlChangeAfterWait(
        session,
        conversationId,
        spaceId: spaceId,
      );
      if (change != null) return {'ok': true, ...change};
      if (session.status == TerminalSessionStatus.failed) {
        return <String, dynamic>{
          ..._terminalState(session),
          'ok': false,
          'error': session.errorMessage ?? '远端终端启动失败。',
        };
      }
      if (session.status == TerminalSessionStatus.starting) {
        return <String, dynamic>{
          ..._terminalState(session),
          'ok': false,
          'error': '终端仍在连接，稍后用 terminal_read 查看屏幕。',
        };
      }
      return _terminalState(session, lines: 40);
    }

    if (!TerminalLauncher.isAvailable(kind)) {
      return _terminalError('没有找到可用的 ${kind.defaultTitle} 程序，请先安装后重试。');
    }
    final String workingDirectory = cwd.isNotEmpty ? cwd : workspaceDirectory;
    if (workingDirectory.isNotEmpty &&
        !Directory(workingDirectory).existsSync()) {
      return _terminalError('起始目录不存在：$workingDirectory');
    }
    final TerminalSession session = ref
        .read(terminalSessionsProvider.notifier)
        .createLocal(
          kind,
          origin: TerminalOrigin.agent,
          ownerSpaceId: spaceId,
          ownerConversationId: conversationId,
          title: name.isEmpty ? null : name,
          workingDirectory: workingDirectory.isEmpty ? null : workingDirectory,
        );
    // 首帧可能只有控制序列。最多等两秒，首屏文字不代表 shell 已就绪。
    for (
      int i = 0;
      i < 20 && !session.hasEnded && session.agentControlled;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (session.agentControlled &&
          session.screenTail(maxLines: 1).isNotEmpty) {
        break;
      }
    }
    final change = _controlChangeAfterWait(
      session,
      conversationId,
      spaceId: spaceId,
    );
    if (change != null) return {'ok': true, ...change};
    if (session.status == TerminalSessionStatus.failed) {
      return <String, dynamic>{
        ..._terminalState(session),
        'ok': false,
        'error': session.errorMessage ?? '终端启动失败。',
      };
    }
    return _terminalState(session, lines: 40);
  }

  /// 读取终端屏幕行数：DSH 用 `count`（新到旧偏移 `offset`），旧模板用 `lines`。
  ///
  /// 两个名字都接受，`count` 优先；结果都夹在 1–200 之间。
  int _terminalLines(Map<String, dynamic> args) {
    final num? raw = (args['count'] as num?) ?? (args['lines'] as num?);
    return (raw?.toInt() ?? 40).clamp(1, 200);
  }

  /// 从屏幕尾部往前跳过的行数，用于翻看更早的输出。
  int _terminalOffset(Map<String, dynamic> args) {
    final num? raw = args['offset'] as num?;
    return (raw?.toInt() ?? 0).clamp(0, 100000);
  }

  @override
  Future<Map<String, dynamic>> remoteFile(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    required String workspaceDirectory,
    required bool Function() allowed,
  }) async {
    if (conversationId.isEmpty || spaceId.isEmpty) {
      return _terminalError('远程文件需要明确的工作空间和会话。');
    }
    return runAssistantRemoteFile(
      ref,
      args,
      workspace: workspaceDirectory,
      allowed: allowed,
    );
  }

  @override
  Future<Map<String, dynamic>> readTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  }) async {
    final TerminalSession? session = _ownedTerminal(
      '${args['sessionId'] ?? args['session_id'] ?? ''}'.trim(),
      conversationId,
      spaceId,
    );
    if (session == null) {
      return _terminalError('没有找到本次对话打开的后台终端。');
    }
    // 读取即「有人还在看」：安静但被持续查看的终端不该按空闲回收。
    final result = _terminalState(
      session,
      lines: _terminalLines(args),
      offset: _terminalOffset(args),
      since: (args['since'] as num?)?.toInt(),
    );
    if (session.agentControlled) session.touchActivity();
    return result;
  }

  @override
  Future<Map<String, dynamic>> sendTerminalInput(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool Function()? allowed,
  }) async {
    final TerminalSession? session = _ownedTerminal(
      '${args['sessionId'] ?? args['session_id'] ?? ''}'.trim(),
      conversationId,
      spaceId,
    );
    if (session == null) {
      return {..._terminalError('没有找到本次对话打开的后台终端。'), 'input_sent': false};
    }
    final String input = '${args['text'] ?? args['input'] ?? ''}';
    if (input.isEmpty) {
      return {..._terminalError('text 不能为空。'), 'input_sent': false};
    }
    if (session.userControlled) {
      return {
        ..._terminalError('该终端已由用户接管，原对话仅可查看。暂停相关操作，等用户指示。'),
        'session_id': session.id,
        'user_controlled': true,
        'can_send': false,
        'input_sent': false,
      };
    }
    // DSH 的 `submit` 对应旧的 `press_enter`：默认提交 Enter。
    final bool submit = args.containsKey('submit')
        ? args['submit'] != false
        : args['press_enter'] != false;
    return session.queueAgentSend((sequence, output) async {
      // 排队期间用户可能接管或关闭，不能把待写入的命令转交给新控制者。
      if (allowed?.call() == false ||
          (spaceId != null && spaceId != session.ownerSpaceId)) {
        return {
          ..._terminalError('操作已取消或不再允许输入。'),
          'input_sent': false,
          'command_sequence': sequence,
        };
      }
      final changed = _controlChangeAfterWait(
        session,
        conversationId,
        spaceId: spaceId,
      );
      if (changed != null) {
        return {
          ...changed,
          ..._terminalError('终端已关闭或由用户接管，输入未发送。'),
          'input_sent': false,
          'command_sequence': sequence,
        };
      }
      final since =
          (args['since'] as num?)?.toInt() ?? session.lastScreenCursor;
      final result = session.sendAgentInput(submit ? '$input\r' : input);
      if (result != TerminalInputResult.sent) {
        final partial = result == TerminalInputResult.partial;
        return {
          ..._terminalSummary(session),
          ..._terminalError(
            partial
                ? '终端只收到部分输入，请先检查屏幕和输入行，不要直接重发。'
                : '终端未接收输入（${session.statusLabel}），请先读取最新状态。',
          ),
          'input_sent': false,
          if (partial) 'input_partial': true,
          'command_sequence': sequence,
          'command_status': 'unknown',
        };
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final change = _controlChangeAfterWait(
        session,
        conversationId,
        spaceId: spaceId,
      );
      return {
        'ok': true,
        'input_sent': true,
        'command_sequence': sequence,
        'command_status': 'unknown',
        if (change != null)
          ...change
        else ...{
          ..._terminalState(session, lines: _terminalLines(args), since: since),
          if (output.isNotEmpty) 'raw_output': output.toString(),
        },
      };
    });
  }

  @override
  Future<Map<String, dynamic>> closeTerminal(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
  }) async {
    final TerminalSession? session = _ownedTerminal(
      '${args['sessionId'] ?? args['session_id'] ?? ''}'.trim(),
      conversationId,
      spaceId,
    );
    if (session == null) {
      return _terminalError('没有找到本次对话打开的后台终端。');
    }
    final String sessionId = session.id;
    if (session.userControlled) {
      // 人已接管输入：只把终端移出 AGENT 的后台任务，进程与屏幕留给用户。
      ref.read(terminalSessionsProvider.notifier).releaseToUser(sessionId);
      return <String, dynamic>{
        'ok': true,
        'session_id': sessionId,
        'closed': false,
        'released_to_user': true,
      };
    }
    // AGENT 自己关闭的会话不再向它发结束通知；进程停稳后事件才广播。
    await ref
        .read(terminalSessionsProvider.notifier)
        .close(sessionId, reason: TerminalEndReason.closedByAgent);
    return <String, dynamic>{
      'ok': true,
      'session_id': sessionId,
      'closed': true,
    };
  }

  @override
  Future<Map<String, dynamic>> listTerminals(
    Map<String, dynamic> args, {
    required String conversationId,
    String? spaceId,
    bool includeSavedHosts = false,
  }) async {
    final hosts = includeSavedHosts && conversationId.isNotEmpty
        ? await ref.read(sshHostRepositoryProvider).loadHosts()
        : const <SshHost>[];
    final sessions = _ownedTerminals(conversationId, spaceId);
    return <String, dynamic>{
      'ok': true,
      if (includeSavedHosts)
        'saved_hosts': [
          for (final host in hosts)
            if (host.allowAiAccess && host.id.isNotEmpty)
              {
                'id': host.id,
                'name': host.displayName,
                'host': host.host,
                'port': host.port,
              },
        ],
      'terminals': [
        for (final session in sessions)
          {..._terminalSummary(session), 'started_at': session.startedAtMs},
      ],
    };
  }

  @override
  bool terminalRequiresRemote(
    String sessionId, {
    required String conversationId,
    String? spaceId,
  }) {
    final TerminalSession? session = _ownedTerminal(
      sessionId,
      conversationId,
      spaceId,
    );
    return session?.sshHost != null;
  }

  JobRegistry get _jobs => ref.read(jobRegistryProvider);

  /// 任务归属键：空间 + 会话，隔离不同会话的后台任务。
  String _jobOwner(String spaceId, String conversationId) =>
      '$spaceId\u0001$conversationId';

  /// 后台任务的起始目录：相对路径按会话工作目录解析，省略时也用会话工作目录。
  ///
  /// 与文件工具、`terminal_open` 一致；把相对路径直接交给 [Process.start] 会被
  /// 系统当成无效目录，调用方只能看到「目录名称无效」这种无法定位的失败。
  String _jobWorkingDirectory(
    String rawCwd, {
    required String workspaceDirectory,
  }) {
    final String base = workspaceDirectory.trim().isNotEmpty
        ? workspaceDirectory.trim()
        : Directory.current.path;
    final String trimmed = rawCwd.trim();
    if (trimmed.isEmpty) return p.normalize(p.absolute(base));
    return p.isAbsolute(trimmed)
        ? p.normalize(trimmed)
        : p.normalize(p.join(base, trimmed));
  }

  @override
  Future<Map<String, dynamic>> startJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
    String workspaceDirectory = '',
  }) async {
    final String command = '${args['command'] ?? ''}'.trim();
    if (command.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'command 不能为空。'};
    }
    final String shell = '${args['shell'] ?? 'powershell'}'.trim();
    final String workingDirectory = _jobWorkingDirectory(
      '${args['cwd'] ?? ''}',
      workspaceDirectory: workspaceDirectory,
    );
    if (!Directory(workingDirectory).existsSync()) {
      return <String, dynamic>{
        'ok': false,
        'error': '起始目录不存在：$workingDirectory',
      };
    }
    late final String executable;
    late final List<String> argv;
    late final String kind;
    if (shell == 'cmd') {
      executable = 'cmd';
      argv = <String>['/c', command];
      kind = 'cmd';
    } else if (shell == 'wsl') {
      executable = 'wsl';
      argv = <String>['--', 'bash', '-lc', command];
      kind = 'wsl';
    } else if (shell == 'bash') {
      executable = 'bash';
      argv = <String>['-lc', command];
      kind = 'bash';
    } else {
      executable = 'powershell';
      argv = <String>['-NoProfile', '-Command', command];
      kind = 'powershell';
    }
    final JobView view = await _jobs.start(
      JobSpec(
        kind: kind,
        label: command,
        executable: executable,
        arguments: argv,
        owner: _jobOwner(spaceId, conversationId),
        workingDirectory: workingDirectory,
      ),
    );
    if (view.status == JobStatus.failed) {
      // 进程根本没起来：没有可读取或停止的任务，把失败原因同步交还给模型。
      return <String, dynamic>{
        'ok': false,
        'error': view.detail ?? '后台任务未能启动。',
      };
    }
    return <String, dynamic>{'ok': true, ...view.toJson()};
  }

  int _jobTimeoutMs(Map<String, dynamic> args) {
    final Object? raw = args['timeout_ms'];
    if (raw is num) {
      return raw.toInt().clamp(0, 600000);
    }
    if (args['wait'] == true) return 30000;
    return 0;
  }

  @override
  Future<Map<String, dynamic>> readJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async {
    final String id = '${args['job_id'] ?? ''}'.trim();
    final JobView? view = _jobs.view(id);
    if (view == null || view.owner != _jobOwner(spaceId, conversationId)) {
      return <String, dynamic>{'ok': false, 'error': '未找到任务：$id'};
    }
    final int timeoutMs = _jobTimeoutMs(args);
    final JobRead read = await _jobs.read(
      id,
      // DSH 的 job_output 是「读上次之后的新输出」；`from` 仍可显式指定偏移。
      from: (args['from'] as num?)?.toInt() ?? 0,
      wait: timeoutMs > 0 ? Duration(milliseconds: timeoutMs) : null,
    );
    // 模型已拿到终态（非运行中）：记下已观测，避免结算后又被唤醒一次。
    if (!read.view.running) {
      _jobs.markObservedByModel(id);
    }
    return <String, dynamic>{
      'ok': true,
      'job_id': id,
      'status': read.view.status.wireName,
      'running': read.view.running,
      if (read.view.exitCode != null) 'exit_code': read.view.exitCode,
      'output': read.text,
      'next_offset': read.nextOffset,
      if (read.view.running && timeoutMs > 0)
        'hint': '等待超时或仍未结束：按等待策略结束本轮，结算会自动唤醒；需要再看时再 job_output。',
    };
  }

  @override
  Future<Map<String, dynamic>> killJob(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async {
    final String id = '${args['job_id'] ?? ''}'.trim();
    final JobView? view = _jobs.view(id);
    if (view == null || view.owner != _jobOwner(spaceId, conversationId)) {
      return <String, dynamic>{'ok': false, 'error': '未找到任务：$id'};
    }
    await _jobs.kill(
      id,
      reason: '${args['reason'] ?? 'agent'}'.trim().isEmpty
          ? 'agent'
          : '${args['reason']}'.trim(),
    );
    // 模型主动停止，已知道其终态，不再重复唤醒。
    _jobs.markObservedByModel(id);
    return <String, dynamic>{
      'ok': true,
      'job_id': id,
      'status': _jobs.view(id)?.status.wireName,
    };
  }

  @override
  Future<Map<String, dynamic>> listJobs(
    Map<String, dynamic> args, {
    required String spaceId,
    required String conversationId,
  }) async {
    return <String, dynamic>{
      'ok': true,
      'jobs': <Map<String, dynamic>>[
        for (final JobView view in _jobs.list(
          owner: _jobOwner(spaceId, conversationId),
        ))
          view.toJson(),
      ],
    };
  }
}
