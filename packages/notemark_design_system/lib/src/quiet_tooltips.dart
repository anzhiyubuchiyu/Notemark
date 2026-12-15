import 'package:material_ui/material_ui.dart';

/// 安静提示范围：范围内的 [Tooltip] 不弹任何悬停文字，只保留读屏说明。
///
/// 工具栏一级按钮的含义由图标自身与二级面板承担，鼠标扫过时再浮出一层文字
/// 会盖住正文、打断阅读。这里把主题里的 [TooltipThemeData.waitDuration] 拉到
/// 拖不出来的长度，并主动收起已经弹出或正在计时的提示。
///
/// 不改成 [TooltipTriggerMode.manual]：框架的鼠标悬停不看这个模式
/// （见 `RawTooltip.triggerMode` 文档说明），关不掉悬停弹出；
/// 也不用 [TooltipVisibility]，它会把 [Tooltip] 整个换成裸 child，
/// 按说明文字定位控件的测试与读屏标签会一起消失。
///
/// 只切主题数据、不增删组件：子树不会被重建，面板锚定与手势都不受影响。
class NotemarkQuietTooltips extends StatefulWidget {
  const NotemarkQuietTooltips({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkQuietTooltips> createState() => _NotemarkQuietTooltipsState();
}

/// 足够长：没有任何鼠标能悬停这么久，提示永远不会弹出。
const Duration _quietTooltipDelay = Duration(days: 1);

class _NotemarkQuietTooltipsState extends State<NotemarkQuietTooltips> {
  @override
  void initState() {
    super.initState();
    // 进入静默之前（上一帧）可能已经在计时或已弹出，初始化时先收一次。
    RawTooltip.dismissAllToolTips();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        tooltipTheme: theme.tooltipTheme.copyWith(
          waitDuration: _quietTooltipDelay,
        ),
      ),
      child: widget.child,
    );
  }
}
