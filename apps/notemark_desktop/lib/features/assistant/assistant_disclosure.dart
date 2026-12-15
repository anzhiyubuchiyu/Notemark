import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 清单和图片共用的折叠过渡。收起期间保留末帧，完全收起后释放内容。
class AssistantDisclosure extends StatelessWidget {
  const AssistantDisclosure({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return expanded ? child : const SizedBox.shrink();
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: expanded ? 1 : 0),
      duration: expanded
          ? AppDuration.normal
          : AppMotion.exitOf(AppDuration.normal),
      curve: AppDuration.easeStandard,
      child: child,
      builder: (context, value, child) {
        if (value == 0) return const SizedBox.shrink();
        return IgnorePointer(
          ignoring: !expanded,
          child: ExcludeFocus(
            excluding: !expanded,
            child: ClipRect(
              child: Align(
                alignment: Alignment.topLeft,
                heightFactor: value,
                child: Opacity(opacity: value, child: child),
              ),
            ),
          ),
        );
      },
    );
  }
}
