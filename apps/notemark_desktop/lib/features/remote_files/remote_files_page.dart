import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/file_drop_target.dart';
import 'remote_connection.dart';
import 'remote_entry_table.dart';
import 'remote_files_providers.dart';
import 'remote_files_workspace.dart';

/// 远程文件管理页：远端目录浏览。
///
/// 连接清单与新建入口由外壳的左侧导航面板承载，这里只负责浏览、上传、
/// 下载与删除。连接状态在工作区 provider 里，面板与页面共享同一份；
/// 连接不随标签创建销毁，由面板的「断开」或删除连接结束。
class RemoteFilesPage extends ConsumerStatefulWidget {
  const RemoteFilesPage({super.key});

  @override
  ConsumerState<RemoteFilesPage> createState() => _RemoteFilesPageState();
}

class _RemoteFilesPageState extends ConsumerState<RemoteFilesPage> {
  /// 是否有外部文件正悬停在浏览器上：用一圈描边提示「松手即上传」。
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final RemoteFilesWorkspaceState state = ref.watch(
      remoteFilesWorkspaceProvider,
    );
    final RemoteSession? session = state.session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _TransferQueue(),
        Expanded(
          child: NotemarkFadeSwitcher(
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                session == null ? 'remote-empty' : 'remote-browser',
              ),
              child: session == null
                  ? _buildEmptyState(context, state)
                  : _buildBrowser(context, session, state),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    RemoteFilesWorkspaceState state,
  ) {
    if (state.error != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: NotemarkFadeSwitcher(
            child: KeyedSubtree(
              key: ValueKey<String>(state.error!),
              child: NotemarkBanner(
                tone: NotemarkTone.danger,
                icon: const LucideIcon('circle-alert'),
                title: '连接失败',
                message: state.error!,
                onDismiss: () => ref
                    .read(remoteFilesWorkspaceProvider.notifier)
                    .clearError(),
              ),
            ),
          ),
        ),
      );
    }
    return NotemarkEmptyState(
      icon: const LucideIcon('network'),
      title: '还没有连接远程主机',
      message:
          '点击左侧「+」新建连接，或展开「已保存的连接」选一条已保存的连接。'
          '连接成功后即可浏览、上传、下载与删除远端文件。',
      action: state.connecting
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
    );
  }

  Widget _buildBrowser(
    BuildContext context,
    RemoteSession session,
    RemoteFilesWorkspaceState state,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    // 把本地文件拖进浏览器即上传到当前远端目录：与工具栏「上传」共用同一条
    // 传输队列，进度、失败提示与刷新行为一致。
    return NotemarkFileDropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: () => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(
          workspace.uploadPaths(
            context,
            details.files.map((NotemarkDroppedFile file) => file.path),
          ),
        );
      },
      child: Container(
        decoration: _dragging
            ? BoxDecoration(border: Border.all(color: scheme.primary, width: 2))
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _browserToolbar(context, session, theme, scheme),
            Divider(
              height: 1,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
              ),
            ),
            _breadcrumbs(context, session, theme, scheme),
            Divider(
              height: 1,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
              ),
            ),
            Expanded(
              // 目录切换与刷新结果交叉淡入：数据到达才换内容，逐帧进度不参与切换。
              child: NotemarkFadeSwitcher(
                alignment: Alignment.topCenter,
                child: KeyedSubtree(
                  key: ValueKey<String>(
                    '${session.path}|${state.loadingEntries || session.loading}|'
                    '${session.entries.length}',
                  ),
                  child: RemoteEntryTable(
                    entries: session.entries,
                    loading: state.loadingEntries || session.loading,
                    protocol: session.connection.protocol,
                    currentPath: session.path,
                    onOpenDirectory: (RemoteEntry entry) => unawaited(
                      workspace.openPath(
                        context,
                        RemotePath.join(
                          session.connection.protocol,
                          session.path,
                          entry.name,
                        ),
                      ),
                    ),
                    onDownload: (RemoteEntry entry) =>
                        unawaited(workspace.download(context, entry)),
                    onDelete: (RemoteEntry entry) =>
                        unawaited(workspace.delete(context, entry)),
                    onCopyPath: (RemoteEntry entry) =>
                        unawaited(workspace.copyPath(context, entry)),
                    onOpenFile: (RemoteEntry entry) =>
                        unawaited(workspace.download(context, entry)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _browserToolbar(
    BuildContext context,
    RemoteSession session,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Row(
        children: <Widget>[
          NotemarkIconTile(
            icon: const LucideIcon('network'),
            tone: AppTone.gray,
            size: 24,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  session.connection.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          _toolbarButton(
            icon: 'arrow-up',
            tooltip: '上级目录',
            onPressed: () => unawaited(
              workspace.openPath(
                context,
                RemotePath.parent(session.connection.protocol, session.path),
              ),
            ),
          ),
          _toolbarButton(
            icon: 'refresh-cw',
            tooltip: '刷新',
            onPressed: () => unawaited(workspace.refresh(context)),
          ),
          _toolbarButton(
            icon: 'folder-plus',
            tooltip: '新建目录',
            onPressed: () => unawaited(workspace.createDirectory(context)),
          ),
          _toolbarButton(
            icon: 'upload',
            tooltip: '上传文件',
            onPressed: () => unawaited(workspace.upload(context)),
          ),
          const SizedBox(width: AppSpacing.sm),
          OutlinedButton(
            key: const ValueKey<String>('remote-disconnect-button'),
            onPressed: () => unawaited(
              ref.read(remoteFilesWorkspaceProvider.notifier).disconnect(),
            ),
            child: const Text('断开'),
          ),
        ],
      ),
    );
  }

  Widget _toolbarButton({
    required String icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 16),
    );
  }

  /// 目录栏：返回按钮 + 逐级可点的面包屑，尾部固定显示当前目录本身。
  ///
  /// 「返回」按浏览历史回退，与「上级目录」互补：历史里可能是从另一棵子树
  /// 跳过来的目录，只看路径前缀无法回到那里。
  Widget _breadcrumbs(
    BuildContext context,
    RemoteSession session,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    final List<RemotePathSegment> segments = RemotePath.segmentsOf(
      session.connection.protocol,
      session.path,
    );
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      alignment: Alignment.centerLeft,
      child: Row(
        children: <Widget>[
          IconButton(
            key: const ValueKey<String>('remote-go-back'),
            tooltip: session.canGoBack ? '返回上一个目录' : '没有可返回的目录',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            onPressed: session.canGoBack
                ? () => unawaited(workspace.goBack(context))
                : null,
            icon: const LucideIcon('arrow-left', size: 15),
          ),
          const SizedBox(width: AppSpacing.xxs),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (
                    int index = 0;
                    index < segments.length;
                    index += 1
                  ) ...<Widget>[
                    if (index > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xxs,
                        ),
                        child: LucideIcon(
                          'chevron-right',
                          size: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    _crumb(
                      context,
                      workspace,
                      label: segments[index].label,
                      path: segments[index].path,
                      current: index == segments.length - 1,
                      theme: theme,
                      scheme: scheme,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crumb(
    BuildContext context,
    RemoteFilesWorkspace workspace, {
    required String label,
    required String path,
    required bool current,
    required ThemeData theme,
    required ColorScheme scheme,
  }) {
    return InkWell(
      onTap: current
          ? null
          : () => unawaited(workspace.openPath(context, path)),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: theme.textTheme.bodySmall?.copyWith(
            color: current ? scheme.onSurface : scheme.onSurfaceVariant,
            fontWeight: current ? FontWeight.w600 : FontWeight.w400,
            fontFamily: current ? null : NotemarkTheme.monoFont,
            fontFamilyFallback: current ? null : NotemarkTheme.monoFallback,
          ),
        ),
      ),
    );
  }
}

class _TransferQueue extends ConsumerWidget {
  const _TransferQueue();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref
        .watch(remoteTransfersProvider)
        .where((task) => !task.done);
    if (active.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 140),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          0,
        ),
        children: [
          for (final task in active)
            _transferRow(task, theme, theme.colorScheme),
        ],
      ),
    );
  }

  Widget _transferRow(
    RemoteTransferTask task,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final String direction = switch (task.direction) {
      RemoteTransferDirection.upload => '上传',
      RemoteTransferDirection.download => '下载',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          LucideIcon('arrow-up-down', size: 14, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '$direction ${task.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                LinearProgressIndicator(
                  value: task.totalBytes > 0 ? task.progress : null,
                  minHeight: 2,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            task.totalBytes > 0
                ? '${(task.progress * 100).round()}%'
                : RemoteFileFormat.bytes(task.transferred),
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
