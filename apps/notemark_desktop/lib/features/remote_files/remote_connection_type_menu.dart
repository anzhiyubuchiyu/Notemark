import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'remote_connection.dart';

/// 「选择连接类型」菜单。
///
/// 菜单顶部是不可选标题，分隔线之下按固定顺序列出三种协议；
/// 选中后打开对应协议的连接配置对话框。
Future<RemoteProtocol?> showRemoteProtocolMenu(
  BuildContext context, {
  RelativeRect? position,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  final RelativeRect anchor = position ?? _centerOf(context);
  return showMenu<RemoteProtocol>(
    context: context,
    position: anchor,
    color: context.surfaces.raised,
    elevation: 12,
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.lg),
      side: BorderSide(
        color: scheme.onSurface.withValues(
          alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
        ),
      ),
    ),
    constraints: const BoxConstraints(minWidth: 396, maxWidth: 396),
    items: <PopupMenuEntry<RemoteProtocol>>[
      PopupMenuItem<RemoteProtocol>(
        enabled: false,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: Text(
          '选择连接类型',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w400,
          ),
        ),
      ),
      const PopupMenuDivider(height: 1),
      for (final RemoteProtocol protocol in RemoteProtocol.values)
        PopupMenuItem<RemoteProtocol>(
          value: protocol,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: <Widget>[
              LucideIcon(
                remoteProtocolIcon(protocol),
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.md + 2),
              Expanded(
                child: Text(
                  protocol.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

/// 协议在菜单与列表里的图标。
String remoteProtocolIcon(RemoteProtocol protocol) => switch (protocol) {
  RemoteProtocol.sftp => 'shield',
  RemoteProtocol.ftp => 'globe',
  RemoteProtocol.smb => 'share-2',
};

/// 以触发按钮为锚点的菜单位置：左缘对齐、下缘贴在按钮下方。
RelativeRect remoteProtocolMenuPosition(BuildContext anchorContext) {
  final RenderBox button = anchorContext.findRenderObject()! as RenderBox;
  final RenderBox overlay =
      Navigator.of(anchorContext).overlay!.context.findRenderObject()!
          as RenderBox;
  final Offset topLeft = button.localToGlobal(Offset.zero, ancestor: overlay);
  // showMenu 把菜单左上角对准锚点矩形的左上角，因此锚点矩形落在按钮下缘之外。
  final Rect rect = Rect.fromLTWH(
    topLeft.dx,
    topLeft.dy + button.size.height + 4,
    1,
    1,
  );
  return RelativeRect.fromRect(rect, Offset.zero & overlay.size);
}

RelativeRect _centerOf(BuildContext context) {
  final RenderBox overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final Size size = overlay.size;
  final Rect rect = Rect.fromCenter(
    center: Offset(size.width / 2, size.height / 3),
    width: 44,
    height: 36,
  );
  return RelativeRect.fromRect(rect, Offset.zero & size);
}
