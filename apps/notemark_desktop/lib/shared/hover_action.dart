import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 悬停操作槽位：淡入淡出不改变行宽与行高。
///
/// 列表行右侧的编辑、删除等图标按钮共用这一槽位，保证不同列表的
/// 行操作在尺寸、动效与可点击范围上保持一致。
class HoverAction extends StatelessWidget {
  const HoverAction({
    super.key,
    required this.visible,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final bool visible;
  final String tooltip;
  final String icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 26,
      height: 26,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        child: IgnorePointer(
          ignoring: !visible,
          child: IconButton(
            tooltip: tooltip,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 26, height: 26),
            onPressed: onPressed,
            icon: LucideIcon(icon, size: 14),
          ),
        ),
      ),
    );
  }
}
