import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../shell/desktop_navigation_controller.dart';
import 'ssh_connection_dialog.dart';
import 'ssh_hosts.dart';
import 'terminal_kind.dart';
import 'terminal_providers.dart';
import 'terminal_session.dart';
import 'terminal_type_menu.dart';

/// 新建终端与重连已保存主机的共享流程。
///
/// 会话列表在左侧导航面板、终端画面在工作台标签里，两处都要触发同一套
/// 动作：选类型菜单、SSH 连接对话框、用保存的连接直接建连。流程集中在这里，
/// 面板与页面各调一份，行为不会走样。
abstract final class TerminalLaunch {
  static bool _opening = false;

  /// 打开或激活终端标签。
  ///
  /// 终端画面属于工作台内容区，左侧列表只负责选会话：新建或选中会话后
  /// 需要把编辑区切到 `/terminal`，并让左侧栏回到终端入口；已经在终端
  /// 标签上时只校正左侧入口。
  static void openWorkspace(BuildContext context) {
    ProviderScope.containerOf(context, listen: false)
        .read(desktopNavigationSectionProvider.notifier)
        .select(AppRoutes.terminal);
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && router.state.uri.path != AppRoutes.terminal) {
      router.go(AppRoutes.terminal);
    }
  }

  /// 弹出「选择终端类型」菜单并新建会话；取消或建连失败时返回空。
  static Future<TerminalSession?> openTypeMenu(
    BuildContext context,
    WidgetRef ref, {
    GlobalKey? anchorKey,
  }) async {
    if (_opening) {
      return null;
    }
    _opening = true;
    try {
      final BuildContext? anchor = anchorKey?.currentContext;
      final TerminalKind? kind = await showTerminalTypeMenu(
        context,
        position: anchor == null ? null : terminalMenuPosition(anchor),
      );
      if (kind == null || !context.mounted) {
        return null;
      }
      return await openKind(context, ref, kind);
    } finally {
      _opening = false;
    }
  }

  /// 按类型新建会话：SSH 走连接对话框，其余直接启动本地程序。
  static Future<TerminalSession?> openKind(
    BuildContext context,
    WidgetRef ref,
    TerminalKind kind,
  ) async {
    if (kind == TerminalKind.ssh) {
      return openSsh(context, ref);
    }
    if (!TerminalLauncher.isAvailable(kind)) {
      NotemarkToast.show(
        context,
        '没有找到可用的${kind.defaultTitle}，请先安装后重试。',
        tone: NotemarkTone.warning,
      );
      return null;
    }
    return ref.read(terminalSessionsProvider.notifier).createLocal(kind);
  }

  /// 打开 SSH 连接管理对话框；保存并连接时返回新建的会话。
  ///
  /// [initialHost] 用于编辑一条已保存的主机：对话框打开时直接定位并
  /// 填入这条主机。对话框关闭后刷新已保存主机清单：保存、导入与删除
  /// 都会改动它，左侧面板依赖同一份清单更新。
  static Future<TerminalSession?> openSsh(
    BuildContext context,
    WidgetRef ref, {
    SshHost? initialHost,
  }) async {
    final SshHostRepository repository = ref.read(sshHostRepositoryProvider);
    final SshDialogOutcome outcome = await showSshConnectionDialog(
      context,
      repository: repository,
      initialHost: initialHost,
    );
    if (!context.mounted) {
      return null;
    }
    unawaited(ref.read(sshHostsProvider.notifier).reload());
    switch (outcome.action) {
      case SshDialogAction.canceled:
        return null;
      case SshDialogAction.deleted:
        final SshHost? deleted = outcome.host;
        if (deleted != null) {
          await closeAiSessionsForHost(ref, deleted);
        }
        return null;
      case SshDialogAction.saved:
        await closeAiSessionsIfRevoked(ref, outcome.host);
        if (!context.mounted) {
          return null;
        }
        NotemarkToast.show(
          context,
          '已保存 SSH 连接「${outcome.host?.displayName ?? ''}」。',
          tone: NotemarkTone.success,
        );
        return null;
      case SshDialogAction.savedAndConnected:
        final SshHost? host = outcome.host;
        if (host == null) {
          return null;
        }
        await closeAiSessionsIfRevoked(ref, host);
        if (!context.mounted) {
          return null;
        }
        final String? password = host.authMethod == SshAuthMethod.password
            ? await repository.readPassword(host.id)
            : null;
        if (!context.mounted) {
          return null;
        }
        final String? ssh = TerminalLauncher.findExecutable(<String>['ssh']);
        if (ssh == null) {
          NotemarkToast.show(
            context,
            '没有找到 ssh.exe，请先安装 OpenSSH 客户端。',
            tone: NotemarkTone.warning,
          );
          return null;
        }
        return ref
            .read(terminalSessionsProvider.notifier)
            .createSsh(host, password: password, sshExecutable: ssh);
    }
  }

  /// 用一条已保存的连接建新会话；口令已存时由会话在提示符出现后自动填入。
  static Future<TerminalSession?> connectSavedHost(
    BuildContext context,
    WidgetRef ref,
    SshHost host,
  ) async {
    final String? ssh = TerminalLauncher.findExecutable(<String>['ssh']);
    if (ssh == null) {
      NotemarkToast.show(
        context,
        '没有找到 ssh.exe，请先安装 OpenSSH 客户端。',
        tone: NotemarkTone.warning,
      );
      return null;
    }
    final String? password = host.authMethod == SshAuthMethod.password
        ? await ref.read(sshHostRepositoryProvider).readPassword(host.id)
        : null;
    return ref
        .read(terminalSessionsProvider.notifier)
        .createSsh(host, password: password, sshExecutable: ssh);
  }

  /// 关闭主机的「允许 AI 访问」后，结束它正在运行的 AI 远程终端。
  ///
  /// 与对话框里的说明一致：关闭并保存后终止 AI 连接；用户手工打开的会话不受影响。
  static Future<void> closeAiSessionsIfRevoked(
    WidgetRef ref,
    SshHost? host,
  ) async {
    if (host == null || host.allowAiAccess) {
      return;
    }
    await closeAiSessionsForHost(ref, host);
  }

  /// 结束某台主机上由 AGENT 打开的远程终端。
  static Future<void> closeAiSessionsForHost(
    WidgetRef ref,
    SshHost host,
  ) async {
    await ref
        .read(terminalSessionsProvider.notifier)
        .closeAgentSessionsForHost(host);
  }
}
