import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/hover_action.dart';
import '../terminal/terminal_launch.dart';
import '../terminal/terminal_providers.dart';
import 'remote_connection.dart';
import 'remote_connection_type_menu.dart';
import 'remote_files_launch.dart';
import 'remote_files_providers.dart';
import 'remote_files_workspace.dart';

/// 远程文件左侧导航面板：当前连接与已保存的连接。
///
/// 活动栏「远程文件」入口切到这里；远端目录浏览在工作台标签里，选中连接或
/// 新建/保存并连接成功后自动把编辑区切到远程文件标签。连接状态由
/// [remoteFilesWorkspaceProvider] 持有，面板与标签页共享同一份。
///
/// 结构与终端侧边面板一致：顶部是标题与「+」，中间是当前会话，底部是默认
/// 折叠的「已保存的连接」；新建走「选择连接类型」菜单，填写走连接管理对话框。
class RemoteFilesNavigationPane extends ConsumerStatefulWidget {
  const RemoteFilesNavigationPane({super.key});

  @override
  ConsumerState<RemoteFilesNavigationPane> createState() =>
      _RemoteFilesNavigationPaneState();
}

class _RemoteFilesNavigationPaneState
    extends ConsumerState<RemoteFilesNavigationPane> {
  final GlobalKey _newConnectionAnchor = GlobalKey();

  Future<void> _newConnection() => RemoteFilesLaunch.openTypeMenu(
    context,
    ref,
    anchorKey: _newConnectionAnchor,
  );

  Future<void> _connect(RemoteConnection connection) =>
      RemoteFilesLaunch.connectSaved(context, ref, connection);

  /// 打开连接管理对话框并定位到这条已保存连接。
  Future<void> _edit(RemoteConnection connection) async {
    if (!connection.fromSsh) {
      await RemoteFilesLaunch.openDialog(
        context,
        ref,
        initialConnection: connection,
      );
      return;
    }
    final host = ref
        .read(sshHostsProvider)
        .value
        ?.where((h) => h.id == connection.id)
        .firstOrNull;
    if (host == null) return;
    final session = await TerminalLaunch.openSsh(
      context,
      ref,
      initialHost: host,
    );
    if (mounted && session != null) TerminalLaunch.openWorkspace(context);
  }

  Future<void> _delete(RemoteConnection connection) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除连接'),
        content: Text('将删除「${connection.displayName}」的配置、已保存口令与主机信任记录。'),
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
    final RemoteFilesWorkspaceState workspace = ref.read(
      remoteFilesWorkspaceProvider,
    );
    if (workspace.session?.connection.sourceKey == connection.sourceKey) {
      await ref.read(remoteFilesWorkspaceProvider.notifier).disconnect();
    }
    await ref.read(remoteTrustStoreProvider).clear(connection.id);
    await ref
        .read(remoteConnectionRepositoryProvider)
        .deleteConnection(connection.id);
    await ref.read(remoteConnectionsProvider.notifier).reload();
  }

  @override
  Widget build(BuildContext context) {
    final RemoteFilesWorkspaceState workspace = ref.watch(
      remoteFilesWorkspaceProvider,
    );
    final connections = ref.watch(savedFileConnectionsProvider);
    return RemoteFilesSessionList(
      active: workspace.session?.connection,
      connecting: workspace.connecting,
      savedConnections: connections,
      newConnectionAnchor: _newConnectionAnchor,
      onNew: _newConnection,
      onConnect: (RemoteConnection connection) =>
          unawaited(_connect(connection)),
      onEdit: (RemoteConnection connection) => unawaited(_edit(connection)),
      onDelete: (RemoteConnection connection) => unawaited(_delete(connection)),
    );
  }
}

/// 远程文件左侧的会话列表。
///
/// 上半部分是当前连接（已打开的远端会话），下半部分是默认折叠的已保存连接：
/// 保存的连接不占会话，点一下才建连，因此重启应用后仍能一键重连。
class RemoteFilesSessionList extends StatefulWidget {
  const RemoteFilesSessionList({
    super.key,
    required this.active,
    required this.connecting,
    required this.savedConnections,
    required this.newConnectionAnchor,
    required this.onNew,
    required this.onConnect,
    this.onEdit,
    this.onDelete,
  });

  final RemoteConnection? active;
  final bool connecting;
  final List<RemoteConnection> savedConnections;
  final GlobalKey newConnectionAnchor;
  final VoidCallback onNew;
  final ValueChanged<RemoteConnection> onConnect;

  /// 编辑一条已保存连接；为空时不显示编辑入口。
  final ValueChanged<RemoteConnection>? onEdit;

  /// 删除一条已保存连接；为空时不显示删除入口。
  final ValueChanged<RemoteConnection>? onDelete;

  @override
  State<RemoteFilesSessionList> createState() => _RemoteFilesSessionListState();
}

class _RemoteFilesSessionListState extends State<RemoteFilesSessionList> {
  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final RemoteConnection? active = widget.active;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          height: 42,
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.md,
              right: AppSpacing.xs,
            ),
            child: Row(
              children: <Widget>[
                Text(
                  '远程文件',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                const Spacer(),
                IconButton(
                  key: widget.newConnectionAnchor,
                  tooltip: '新建连接',
                  onPressed: widget.onNew,
                  icon: const LucideIcon('plus', size: 16),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
        ),
        Divider(
          height: 1,
          color: scheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
          ),
        ),
        Expanded(
          child: active == null
              ? Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Text(
                    widget.savedConnections.isEmpty
                        ? '还没有连接。点击右上角的「+」，选择一种连接类型开始。'
                        : '还没有连接。展开下方「已保存的连接」开始，或点击右上角的「+」。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.7,
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  children: <Widget>[
                    ..._sessionGroup(context, '我的连接', <RemoteConnection>[
                      active,
                    ]),
                  ],
                ),
        ),
        if (widget.savedConnections.isNotEmpty) ...<Widget>[
          Divider(
            height: 1,
            color: scheme.onSurface.withValues(
              alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
            ),
          ),
          _SavedConnectionSection(
            connections: widget.savedConnections,
            activeId: active?.sourceKey,
            onConnect: widget.onConnect,
            onEdit: widget.onEdit,
            onDelete: widget.onDelete,
          ),
        ],
      ],
    );
  }

  /// 一个带标题与计数的连接分组。
  List<Widget> _sessionGroup(
    BuildContext context,
    String title,
    List<RemoteConnection> group,
  ) {
    if (group.isEmpty) return const <Widget>[];
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          AppSpacing.xs,
        ),
        child: Row(
          children: <Widget>[
            Text(
              title,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            NotemarkPill(label: '${group.length}'),
          ],
        ),
      ),
      for (final RemoteConnection connection in group)
        _ActiveConnectionRow(
          connection: connection,
          connecting: widget.connecting,
        ),
    ];
  }
}

/// 当前已打开的远端连接：只读展示名称与协议摘要，连接中显示进度。
class _ActiveConnectionRow extends StatelessWidget {
  const _ActiveConnectionRow({
    required this.connection,
    required this.connecting,
  });

  final RemoteConnection connection;
  final bool connecting;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 1,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs + 2,
      ),
      decoration: AppSelectionStyle.rowDecoration(
        context,
        selected: true,
        hovered: false,
      ),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 3,
            height: 18,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppSelectionStyle.indicator(context),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm - 1),
          LucideIcon(
            remoteProtocolIcon(connection.protocol),
            size: 15,
            color: scheme.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  connection.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  connecting ? '正在连接…' : connection.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          if (connecting)
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else
            Tooltip(
              message: '已连接',
              child: IconTheme(
                data: IconThemeData(size: 13, color: scheme.onSurfaceVariant),
                child: const LucideIcon('shield-check'),
              ),
            ),
        ],
      ),
    );
  }
}

/// 已保存的连接：位于会话列表下方，默认折叠，展开后点击即用保存的连接建连。
///
/// 连接配置与口令都已落盘，这里不占会话，因此重启应用后依然可见。
/// 折叠只保留标题行与数量，展开后按内容定高、最多 240 像素。
class _SavedConnectionSection extends StatefulWidget {
  const _SavedConnectionSection({
    required this.connections,
    required this.activeId,
    required this.onConnect,
    required this.onEdit,
    required this.onDelete,
  });

  final List<RemoteConnection> connections;
  final String? activeId;
  final ValueChanged<RemoteConnection> onConnect;
  final ValueChanged<RemoteConnection>? onEdit;
  final ValueChanged<RemoteConnection>? onDelete;

  @override
  State<_SavedConnectionSection> createState() =>
      _SavedConnectionSectionState();
}

class _SavedConnectionSectionState extends State<_SavedConnectionSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<RemoteConnection> connections = widget.connections;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey<String>('remote-saved-connections-toggle'),
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.xs,
              ),
              child: Row(
                children: <Widget>[
                  NotemarkChevron(
                    expanded: _expanded,
                    size: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Text(
                    '已保存的连接',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  NotemarkPill(label: '${connections.length}'),
                ],
              ),
            ),
          ),
        ),
        NotemarkAnimatedRevealSlot(
          visible: _expanded,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: ListView.builder(
              key: const ValueKey<String>('remote-saved-connections'),
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              shrinkWrap: true,
              itemCount: connections.length,
              itemBuilder: (BuildContext context, int index) {
                final RemoteConnection connection = connections[index];
                return _SavedConnectionRow(
                  connection: connection,
                  selected: connection.sourceKey == widget.activeId,
                  onTap: () => widget.onConnect(connection),
                  onEdit: widget.onEdit == null
                      ? null
                      : () => widget.onEdit!(connection),
                  onDelete: widget.onDelete == null || connection.fromSsh
                      ? null
                      : () => widget.onDelete!(connection),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class _SavedConnectionRow extends StatelessWidget {
  const _SavedConnectionRow({
    required this.connection,
    required this.selected,
    required this.onTap,
    this.onEdit,
    this.onDelete,
  });

  final RemoteConnection connection;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkInteractive(
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        final double hover = state.hover.clamp(0.0, 1.0);
        return Container(
          margin: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 1,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: AppSpacing.xs + 2,
          ),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: selected,
            hovered: hover > 0,
          ),
          child: Row(
            children: <Widget>[
              LucideIcon(
                remoteProtocolIcon(connection.protocol),
                size: 15,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      connection.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: selected ? scheme.primary : scheme.onSurface,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      connection.fromSsh
                          ? 'SSH · ${connection.summary}'
                          : connection.summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontFamily: NotemarkTheme.monoFont,
                        fontFamilyFallback: NotemarkTheme.monoFallback,
                      ),
                    ),
                  ],
                ),
              ),
              // 右侧固定槽位：有操作入口时悬停淡入，否则显示连接箭头。
              if (onEdit != null || onDelete != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    if (onEdit != null)
                      HoverAction(
                        visible: hover > 0.35,
                        tooltip: connection.fromSsh ? '管理 SSH 主机' : '编辑连接',
                        icon: 'pencil',
                        onPressed: onEdit!,
                      ),
                    if (onDelete != null)
                      HoverAction(
                        visible: hover > 0.35,
                        tooltip: '删除连接',
                        icon: 'trash-2',
                        onPressed: onDelete!,
                      ),
                  ],
                )
              else
                SizedBox(
                  width: 18,
                  child: AnimatedOpacity(
                    opacity: hover,
                    duration: AppMotion.of(context, AppDuration.fast),
                    curve: AppDuration.easeStandard,
                    child: Transform.translate(
                      offset: Offset(3 * (1 - hover), 0),
                      child: IconTheme(
                        data: IconThemeData(
                          size: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                        child: const LucideIcon('chevron-right'),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
