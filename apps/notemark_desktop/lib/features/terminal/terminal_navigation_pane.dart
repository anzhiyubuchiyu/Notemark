import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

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

  /// 打开 SSH 连接管理对话框并定位到这条已保存主机。
  Future<void> _editHost(SshHost host) async {
    final TerminalSession? session = await TerminalLaunch.openSsh(
      context,
      ref,
      initialHost: host,
    );
    if (!mounted || session == null) {
      return;
    }
    TerminalLaunch.openWorkspace(context);
  }

  /// 删除一条已保存的 SSH 主机：与 SSH 连接对话框同款确认与清理。
  ///
  /// [SshHostRepository.deleteHost] 已清除配置、口令与 known_hosts 信任；
  /// 这里额外结束该主机上由 AGENT 打开的终端，再刷新两侧共享的主机清单。
  Future<void> _deleteHost(SshHost host) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除 SSH 连接'),
        content: Text('将删除「${host.displayName}」的配置、已保存密码与主机信任记录。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      await ref.read(sshHostRepositoryProvider).deleteHost(host.id);
      await TerminalLaunch.closeAiSessionsForHost(ref, host);
      await ref.read(sshHostsProvider.notifier).reload();
      if (!mounted) {
        return;
      }
      NotemarkToast.show(
        context,
        '已删除 SSH 连接「${host.displayName}」。',
        tone: NotemarkTone.success,
      );
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '删除失败：$error', tone: NotemarkTone.danger);
      }
    }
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
      onEditHost: _editHost,
      onDeleteHost: _deleteHost,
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
