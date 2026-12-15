import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'remote_connection.dart';
import 'remote_connection_form.dart';
import 'remote_files_providers.dart';
import 'remote_files_workspace.dart';

/// 远程文件左侧导航面板：已保存的连接、连接表单与连接操作。
///
/// 活动栏「远程文件」入口切到这里；远端目录浏览在工作台标签里，点选
/// 连接或提交表单后自动把编辑区切到远程文件标签。连接状态由
/// [remoteFilesWorkspaceProvider] 持有，面板与标签页共享同一份。
class RemoteFilesNavigationPane extends ConsumerStatefulWidget {
  const RemoteFilesNavigationPane({super.key});

  @override
  ConsumerState<RemoteFilesNavigationPane> createState() =>
      _RemoteFilesNavigationPaneState();
}

class _RemoteFilesNavigationPaneState
    extends ConsumerState<RemoteFilesNavigationPane> {
  final GlobalKey<RemoteConnectionFormState> _formKey =
      GlobalKey<RemoteConnectionFormState>();

  /// 把编辑区切到远程文件标签：连接与表单属于这个工作区的内容区。
  void _openWorkspace() {
    final GoRouter? router = GoRouter.maybeOf(context);
    if (router != null && router.state.uri.path != AppRoutes.remoteFiles) {
      router.go(AppRoutes.remoteFiles);
    }
  }

  Future<void> _select(RemoteConnection connection) async {
    _formKey.currentState?.apply(connection);
    _openWorkspace();
    await ref
        .read(remoteFilesWorkspaceProvider.notifier)
        .selectConnection(context, connection);
  }

  void _startNew() {
    _formKey.currentState?.reset();
    ref.read(remoteFilesWorkspaceProvider.notifier).startNewConnection();
  }

  Future<void> _connect(RemoteConnection connection, String? password) async {
    _openWorkspace();
    await ref
        .read(remoteFilesWorkspaceProvider.notifier)
        .connect(context, connection, password);
  }

  Future<void> _submitFromForm() async {
    await _formKey.currentState?.submit();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final RemoteFilesWorkspaceState workspace = ref.watch(
      remoteFilesWorkspaceProvider,
    );
    final AsyncValue<List<RemoteConnection>> connections = ref.watch(
      remoteConnectionsProvider,
    );
    // 删除当前正在编辑的连接会清空编辑态：表单随之回到新建模式。
    ref.listen<String>(
      remoteFilesWorkspaceProvider.select(
        (RemoteFilesWorkspaceState state) => state.editing?.id ?? '',
      ),
      (String? previous, String next) {
        if (previous != null && previous.isNotEmpty && next.isEmpty) {
          _formKey.currentState?.reset();
        }
      },
    );
    final RemoteConnection? editing = workspace.editing;
    return ColoredBox(
      color: context.surfaces.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _paneHeader(theme, scheme, connections, workspace.connecting),
          Divider(height: 1, color: context.surfaces.line),
          if (connections.isLoading && !connections.hasValue)
            const Padding(
              padding: EdgeInsets.all(AppSpacing.lg),
              child: LinearProgressIndicator(),
            )
          else if (connections.value?.isNotEmpty ?? false)
            // 连接清单按内容定高、最多 200 像素：不参与 Column 的剩余空间
            // 分配，否则它会和下方表单平分高度，把底部动作条挤到半空。
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 200),
              child: ListView.builder(
                key: const ValueKey<String>('remote-saved-connections'),
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs,
                ),
                itemCount: connections.value!.length,
                itemBuilder: (BuildContext context, int index) {
                  final RemoteConnection connection = connections.value![index];
                  return _SavedConnectionRow(
                    connection: connection,
                    selected: editing?.id == connection.id,
                    onTap: () => unawaited(_select(connection)),
                    onDelete: () => unawaited(
                      ref
                          .read(remoteFilesWorkspaceProvider.notifier)
                          .removeConnection(context, connection),
                    ),
                  );
                },
              ),
            ),
          // 表单占满连接清单以下的全部高度：底部动作条始终贴住面板下沿。
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.md,
                AppSpacing.lg,
                AppSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      LucideIcon(
                        'plus',
                        size: 15,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpacing.xs + 2),
                      Text(
                        editing == null ? '新建连接' : '连接设置',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      const Spacer(),
                      if (editing != null)
                        TextButton(
                          onPressed: workspace.connecting ? null : _startNew,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(0, 24),
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                            ),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          child: const Text('新建'),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  RemoteConnectionForm(
                    key: _formKey,
                    busy: workspace.connecting,
                    initial: editing,
                    hasSavedPassword: workspace.hasSavedPassword,
                    onConnect: _connect,
                    onClearPassword: editing == null
                        ? null
                        : () => ref
                              .read(remoteFilesWorkspaceProvider.notifier)
                              .clearPassword(context, editing),
                    onClearTrust: editing == null
                        ? null
                        : () => ref
                              .read(remoteFilesWorkspaceProvider.notifier)
                              .clearTrust(context, editing),
                  ),
                ],
              ),
            ),
          ),
          // 主操作固定在左栏底部：变高的表单不会把「连接」挤出视野。
          Divider(height: 1, color: context.surfaces.line),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: RemoteConnectActions(
              busy: workspace.connecting,
              onConnect: _submitFromForm,
              onClearPassword: editing == null
                  ? null
                  : () => ref
                        .read(remoteFilesWorkspaceProvider.notifier)
                        .clearPassword(context, editing),
              onClearTrust: editing == null
                  ? null
                  : () => ref
                        .read(remoteFilesWorkspaceProvider.notifier)
                        .clearTrust(context, editing),
            ),
          ),
        ],
      ),
    );
  }

  Widget _paneHeader(
    ThemeData theme,
    ColorScheme scheme,
    AsyncValue<List<RemoteConnection>> connections,
    bool busy,
  ) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 列表面板默认宽度放不下完整抬头，窄面板只保留标题与两个图标按钮。
        final bool narrow = constraints.maxWidth < 260;
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.sm,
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
              if (!narrow) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                Text(
                  '${connections.value?.length ?? 0} 个连接',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const Spacer(),
              IconButton(
                tooltip: '导入连接配置',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                onPressed: busy
                    ? null
                    : () => unawaited(
                        ref
                            .read(remoteFilesWorkspaceProvider.notifier)
                            .importConnections(context),
                      ),
                icon: const LucideIcon('upload', size: 15),
              ),
              IconButton(
                tooltip: '导出连接配置',
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                onPressed: busy
                    ? null
                    : () => unawaited(
                        ref
                            .read(remoteFilesWorkspaceProvider.notifier)
                            .exportConnections(context),
                      ),
                icon: const LucideIcon('download', size: 15),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 已保存连接的一行：名称、摘要与删除入口。
///
/// 底色与图标颜色由 [NotemarkInteractive] 的悬停进度插值，选中态保持
/// 主色浅底；删除按钮按同一进度淡入并在隐藏时让出指针，行高不变。
class _SavedConnectionRow extends StatelessWidget {
  const _SavedConnectionRow({
    required this.connection,
    required this.selected,
    required this.onTap,
    required this.onDelete,
  });

  final RemoteConnection connection;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return NotemarkInteractive(
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        final double highlight = (state.hover * 0.7 + state.press * 0.3).clamp(
          0.0,
          1.0,
        );
        final bool showDelete = state.hover > 0.35;
        return DecoratedBox(
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: selected,
            hovered: highlight > 0,
          ),
          child: Stack(
            children: <Widget>[
              // 选中墨条：连接行与悬停只差一层极淡底色，加竖条才能分清。
              if (selected)
                Positioned(
                  left: 0,
                  top: 4,
                  bottom: 4,
                  width: 3,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppSelectionStyle.indicator(context),
                      borderRadius: const BorderRadius.horizontal(
                        right: Radius.circular(2),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: AppSpacing.xs + 2,
                ),
                child: Row(
                  children: <Widget>[
                    IconTheme(
                      data: IconThemeData(
                        size: 16,
                        color: selected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                      child: const LucideIcon('network'),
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
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: selected
                                  ? scheme.primary
                                  : scheme.onSurface,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            connection.summary,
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
                    // 删除入口占固定槽位：淡入淡出不改变行宽与行高。
                    SizedBox(
                      width: 26,
                      height: 26,
                      child: AnimatedOpacity(
                        duration: AppMotion.of(context, AppDuration.fast),
                        curve: AppDuration.easeStandard,
                        opacity: showDelete ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !showDelete,
                          child: IconButton(
                            tooltip: '删除连接',
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(
                              width: 26,
                              height: 26,
                            ),
                            onPressed: onDelete,
                            icon: const LucideIcon('trash-2', size: 14),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
