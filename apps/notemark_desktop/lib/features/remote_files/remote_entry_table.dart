import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'remote_connection.dart';

/// 远端目录内容表：名称、大小 / 类型、修改时间与行操作。
///
/// 表格按「目录在前」的固定顺序渲染；单击只选中，双击才进入目录或下载文件，
/// 避免误触在远端触发一次完整传输。每行的操作按钮提供下载、删除与复制路径。
class RemoteEntryTable extends StatelessWidget {
  const RemoteEntryTable({
    super.key,
    required this.entries,
    required this.loading,
    required this.onOpenDirectory,
    required this.onOpenFile,
    required this.onDownload,
    required this.onDelete,
    required this.onCopyPath,
    required this.protocol,
    required this.currentPath,
  });

  final List<RemoteEntry> entries;
  final bool loading;

  /// 双击目录：进入该目录。
  final ValueChanged<RemoteEntry> onOpenDirectory;

  /// 双击文件：下载到本机。
  final ValueChanged<RemoteEntry> onOpenFile;

  final ValueChanged<RemoteEntry> onDownload;
  final ValueChanged<RemoteEntry> onDelete;
  final ValueChanged<RemoteEntry> onCopyPath;

  /// 协议决定路径分隔符，复制路径时按远端形态拼接。
  final RemoteProtocol protocol;
  final String currentPath;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    if (loading && entries.isEmpty) {
      return const Center(child: NotemarkLoading());
    }
    if (entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconTheme(
              data: IconThemeData(
                size: 28,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
              ),
              child: const LucideIcon('folder-open'),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '这个目录是空的',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return Column(
      key: const ValueKey<String>('remote-entry-table'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _HeaderRow(theme: theme),
        Divider(
          height: 1,
          color: scheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.zero,
            itemCount: entries.length,
            itemBuilder: (BuildContext context, int index) {
              final RemoteEntry entry = entries[index];
              return _EntryRow(
                entry: entry,
                onOpen: entry.isDirectory
                    ? () => onOpenDirectory(entry)
                    : () => onOpenFile(entry),
                onDownload: () => onDownload(entry),
                onDelete: () => onDelete(entry),
                onCopyPath: () => onCopyPath(entry),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.theme});

  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = theme.colorScheme;
    final TextStyle? style = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
      fontWeight: FontWeight.w600,
    );
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      alignment: Alignment.centerLeft,
      child: Row(
        children: <Widget>[
          const SizedBox(width: 18 + AppSpacing.sm),
          Expanded(child: Text('名称', style: style)),
          SizedBox(
            width: 132,
            child: Text('大小 / 类型', style: style, textAlign: TextAlign.right),
          ),
          const SizedBox(width: AppSpacing.lg),
          SizedBox(width: 108, child: Text('修改时间', style: style)),
          const SizedBox(width: AppSpacing.sm + _EntryRow.trailingActionsWidth),
        ],
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    required this.entry,
    required this.onOpen,
    required this.onDownload,
    required this.onDelete,
    required this.onCopyPath,
  });

  static const double rowActionWidth = 28;
  static const double trailingActionsWidth = rowActionWidth * 3;

  final RemoteEntry entry;

  /// 双击：目录进入、文件下载。
  final VoidCallback onOpen;

  final VoidCallback onDownload;
  final VoidCallback onDelete;
  final VoidCallback onCopyPath;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final RemoteEntry item = entry;
    // 单击不触发任何远端操作，双击才进入目录或下载：这是桌面文件列表的
    // 通行手势，也避免误触在远端触发一次完整传输。
    //
    // 双击只挂在「信息区」上，行尾的操作按钮不参与：与按钮自身的点击识别器
    // 争用同一个手势竞技场会让点击被双击判定窗口延迟 300ms，删除之类的操作
    // 会明显变迟钝。
    return NotemarkInteractive(
      cursor: SystemMouseCursors.click,
      builder: (BuildContext context, NotemarkInteractionState state) {
        // 悬停与按住进度插值行底色，行高固定，表格不因悬停跳动。
        final double highlight = (state.hover * 0.8 + state.press * 0.2).clamp(
          0.0,
          1.0,
        );
        final bool showActions = state.hover > 0.35;
        return ColoredBox(
          color: scheme.onSurface.withValues(alpha: 0.04 * highlight),
          child: SizedBox(
            height: AppControlHeight.listRow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onDoubleTap: onOpen,
                      child: Row(
                        children: <Widget>[
                          IconTheme(
                            data: IconThemeData(
                              size: 18,
                              color: scheme.onSurfaceVariant,
                            ),
                            child: LucideIcon(
                              item.isDirectory ? 'folder' : 'file',
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              item.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 132,
                            child: NotemarkNumeric(
                              item.isDirectory
                                  ? item.typeLabel
                                  : item.sizeLabel,
                              textAlign: TextAlign.right,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.lg),
                          SizedBox(
                            width: 108,
                            child: NotemarkNumeric(
                              item.modifiedLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  SizedBox(
                    width: trailingActionsWidth,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: <Widget>[
                        if (!item.isDirectory)
                          _rowAction(
                            context,
                            icon: 'download',
                            tooltip: '下载到本机',
                            onPressed: onDownload,
                            visible: showActions,
                          )
                        else
                          const SizedBox(width: rowActionWidth),
                        _rowAction(
                          context,
                          icon: 'copy',
                          tooltip: '复制远端路径',
                          onPressed: onCopyPath,
                          visible: showActions,
                        ),
                        _rowAction(
                          context,
                          icon: 'trash-2',
                          tooltip: '删除',
                          onPressed: onDelete,
                          visible: showActions,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _rowAction(
    BuildContext context, {
    required String icon,
    required String tooltip,
    required VoidCallback onPressed,
    required bool visible,
  }) {
    return AnimatedOpacity(
      duration: AppMotion.of(context, AppDuration.fast),
      opacity: visible ? 1 : 0,
      child: IgnorePointer(
        ignoring: !visible,
        child: IconButton(
          tooltip: tooltip,
          style: IconButton.styleFrom(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints.tightFor(
            width: rowActionWidth,
            height: rowActionWidth,
          ),
          onPressed: onPressed,
          icon: LucideIcon(icon, size: 15),
        ),
      ),
    );
  }
}
