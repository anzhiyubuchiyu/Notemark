import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../shell/desktop_navigation_controller.dart';
import 'remote_connection.dart';
import 'remote_connection_dialog.dart';
import 'remote_connection_type_menu.dart';
import 'remote_files_providers.dart';
import 'remote_files_workspace.dart';

/// 新建远程连接与连接已保存主机的共享流程。
///
/// 连接清单在左侧导航面板、远端目录浏览在工作台标签里，两处都要触发同一套
/// 动作：选协议菜单、远程连接管理对话框、用保存的连接直接建连。流程集中在
/// 这里，面板与页面各调一份，行为不会走样。
abstract final class RemoteFilesLaunch {
  static bool _opening = false;

  /// 打开或激活远程文件标签。
  ///
  /// 远端目录浏览属于工作台内容区，左侧列表只负责选连接：新建或选中连接后
  /// 需要把编辑区切到 `/remote-files`，并让左侧栏回到远程文件入口；已经在
  /// 远程文件标签上时只校正左侧入口。
  static void openWorkspace(BuildContext context) {
    ProviderScope.containerOf(context, listen: false)
        .read(desktopNavigationSectionProvider.notifier)
        .select(AppRoutes.remoteFiles);
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && router.state.uri.path != AppRoutes.remoteFiles) {
      router.go(AppRoutes.remoteFiles);
    }
  }

  /// 弹出「选择连接类型」菜单并打开对应协议的连接对话框；取消时返回空。
  static Future<void> openTypeMenu(
    BuildContext context,
    WidgetRef ref, {
    GlobalKey? anchorKey,
  }) async {
    if (_opening) {
      return;
    }
    _opening = true;
    final RemoteProtocol? protocol;
    try {
      final BuildContext? anchor = anchorKey?.currentContext;
      protocol = await showRemoteProtocolMenu(
        context,
        position: anchor == null ? null : remoteProtocolMenuPosition(anchor),
      );
    } finally {
      _opening = false;
    }
    if (protocol == null || !context.mounted) {
      return;
    }
    await openDialog(context, ref, initialProtocol: protocol);
  }

  /// 打开远程连接管理对话框；保存并连接时直接建立会话。
  ///
  /// 对话框关闭后刷新已保存连接清单：保存、导入与删除都会改动它，
  /// 左侧面板依赖同一份清单更新。
  static Future<void> openDialog(
    BuildContext context,
    WidgetRef ref, {
    RemoteProtocol? initialProtocol,
    RemoteConnection? initialConnection,
    String? initialPassword,
  }) async {
    final RemoteDialogOutcome outcome = await showRemoteConnectionDialog(
      context,
      repository: ref.read(remoteConnectionRepositoryProvider),
      trustStore: ref.read(remoteTrustStoreProvider),
      initialProtocol: initialProtocol,
      initialConnection: initialConnection,
      initialPassword: initialPassword,
    );
    if (!context.mounted) {
      return;
    }
    await ref.read(remoteConnectionsProvider.notifier).reload();
    if (!context.mounted) {
      return;
    }
    switch (outcome.action) {
      case RemoteDialogAction.canceled:
        return;
      case RemoteDialogAction.deleted:
        final RemoteConnection? deleted = outcome.connection;
        if (deleted != null) {
          final RemoteFilesWorkspaceState workspace = ref.read(
            remoteFilesWorkspaceProvider,
          );
          if (workspace.session?.connection.sourceKey == deleted.sourceKey) {
            await ref.read(remoteFilesWorkspaceProvider.notifier).disconnect();
          }
        }
        return;
      case RemoteDialogAction.saved:
        final RemoteConnection? saved = outcome.connection;
        NotemarkToast.show(
          context,
          '已保存连接「${saved?.displayName ?? ''}」。',
          tone: NotemarkTone.success,
        );
        return;
      case RemoteDialogAction.savedAndConnected:
        final RemoteConnection? saved = outcome.connection;
        if (saved == null) {
          return;
        }
        openWorkspace(context);
        await ref
            .read(remoteFilesWorkspaceProvider.notifier)
            .selectConnection(context, saved);
        return;
    }
  }

  /// 用一条已保存的连接建连；口令已存时自动使用。
  static Future<void> connectSaved(
    BuildContext context,
    WidgetRef ref,
    RemoteConnection connection,
  ) async {
    final workspace = ref.read(remoteFilesWorkspaceProvider.notifier);
    final current = ref.read(remoteFilesWorkspaceProvider).session?.connection;
    // 切换标签后原终端的页面可能已卸载，认证交互由工作台导航器承载。
    final anchor = Navigator.of(context, rootNavigator: true).context;
    openWorkspace(context);
    if (current?.sourceKey == connection.sourceKey &&
        current?.updatedMs == connection.updatedMs) {
      return;
    }
    await workspace.selectConnection(anchor, connection);
  }
}
