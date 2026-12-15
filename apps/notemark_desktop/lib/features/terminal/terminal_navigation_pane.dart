import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ssh_hosts.dart';
import 'terminal_launch.dart';
import 'terminal_page_session_list.dart';
import 'terminal_providers.dart';
import 'terminal_session.dart';

/// 终端左侧导航面板：当前会话与已保存的连接。
///
/// 活动栏「终端」入口切到这里；会话画面在工作台标签里，选中会话或
/// 新建/重连成功后自动把编辑区切到终端标签。会话与主机清单都在全局
/// provider 里，面板收起再展开不丢正在运行的进程。
class TerminalNavigationPane extends ConsumerStatefulWidget {
  const TerminalNavigationPane({super.key});

  @override
  ConsumerState<TerminalNavigationPane> createState() =>
      _TerminalNavigationPaneState();
}

class _TerminalNavigationPaneState
    extends ConsumerState<TerminalNavigationPane> {
  final GlobalKey _newTerminalAnchor = GlobalKey();

  Future<void> _newTerminal() async {
    final TerminalSession? session = await TerminalLaunch.openTypeMenu(
      context,
      ref,
      anchorKey: _newTerminalAnchor,
    );
    if (!mounted || session == null) {
      return;
    }
    TerminalLaunch.openWorkspace(context);
  }

  Future<void> _connect(SshHost host) async {
    final TerminalSession? session = await TerminalLaunch.connectSavedHost(
      context,
      ref,
      host,
    );
    if (!mounted || session == null) {
      return;
    }
    TerminalLaunch.openWorkspace(context);
  }

  @override
  Widget build(BuildContext context) {
    final TerminalSessionsState sessions = ref.watch(terminalSessionsProvider);
    final List<SshHost> hosts =
        ref.watch(sshHostsProvider).value ?? const <SshHost>[];
    return TerminalSessionList(
      sessions: sessions.sessions,
      activeId: sessions.active?.id,
      savedHosts: hosts,
      onConnectHost: _connect,
      newTerminalAnchor: _newTerminalAnchor,
      onSelect: (String id) {
        ref.read(terminalSessionsProvider.notifier).select(id);
        TerminalLaunch.openWorkspace(context);
      },
      onClose: (String id) =>
          ref.read(terminalSessionsProvider.notifier).close(id),
      onNew: _newTerminal,
    );
  }
}
