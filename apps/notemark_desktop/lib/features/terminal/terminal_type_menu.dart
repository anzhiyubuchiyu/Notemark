import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'terminal_kind.dart';

/// 「选择终端类型」菜单。
///
/// 菜单顶部是不可选标题，分隔线之下按固定顺序列出六种终端；
/// 文案里的「（需安装）」直接标出本机缺失的类型，点击会给出原因。
Future<TerminalKind?> showTerminalTypeMenu(
  BuildContext context, {
  RelativeRect? position,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  final RelativeRect anchor = position ?? _centerOf(context);
  return showMenu<TerminalKind>(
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
    items: <PopupMenuEntry<TerminalKind>>[
      PopupMenuItem<TerminalKind>(
        enabled: false,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: Text(
          '选择终端类型',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w400,
          ),
        ),
      ),
      const PopupMenuDivider(height: 1),
      for (final TerminalKind kind in TerminalKind.values)
        PopupMenuItem<TerminalKind>(
          value: kind,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: <Widget>[
              LucideIcon(kind.icon, size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: AppSpacing.md + 2),
              Expanded(
                child: Text(
                  kind.menuLabel,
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

/// 以触发按钮为锚点的菜单位置：左缘对齐、下缘贴在按钮下方。
RelativeRect terminalMenuPosition(BuildContext anchorContext) {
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
