import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 图片预览：暗色遮罩 + 居中圆角大图 + 右上角浮动圆形按钮。
///
/// 不设标题栏与文件名行——图片本身是主体，只保留浮动的圆形「另存为／关闭」。
/// 点击图片之外的空白处关闭；图片可滚轮缩放、拖动平移。
///
/// [image] 由调用方提供（已设好 `BoxFit`），以便按来源选用 [Image.memory] 或
/// [Image.file] 这类懒加载方式，弹层同步打开、不等待字节读取；[onSave] 为真时
/// 才显示「另存为」。
Future<void> showAssistantImageViewer(
  BuildContext context, {
  required Widget image,
  Future<void> Function()? onSave,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭图片预览',
    barrierColor: Colors.black.withValues(alpha: 0.74),
    transitionDuration: AppMotion.of(context, AppDuration.normal),
    pageBuilder: (BuildContext context, _, _) =>
        _AssistantImageViewer(image: image, onSave: onSave),
    transitionBuilder:
        (
          BuildContext context,
          Animation<double> animation,
          Animation<double> secondary,
          Widget child,
        ) {
          final CurvedAnimation curved = CurvedAnimation(
            parent: animation,
            curve: AppDuration.easeStandard,
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.97, end: 1).animate(curved),
              child: child,
            ),
          );
        },
  );
}

class _AssistantImageViewer extends StatelessWidget {
  const _AssistantImageViewer({required this.image, this.onSave});

  final Widget image;
  final Future<void> Function()? onSave;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        // 底层承载“点空白关闭”：只铺满可点击的透明层，不拦截图片上的手势。
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).maybePop(),
            child: const ColoredBox(color: Colors.transparent),
          ),
        ),
        // 图片层：居中、限定在视口内，圆角裁剪后可缩放平移。
        Positioned.fill(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.xl + AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.xl,
            ),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 5,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth,
                      maxHeight: constraints.maxHeight,
                    ),
                    child: Center(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        child: image,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        Positioned(
          top: AppSpacing.md,
          right: AppSpacing.md,
          child: Row(
            children: <Widget>[
              if (onSave != null) ...<Widget>[
                _CircleButton(
                  icon: 'download',
                  tooltip: '另存为',
                  onTap: onSave!,
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              _CircleButton(
                icon: 'x',
                tooltip: '关闭',
                onTap: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 半透明圆形浮动按钮：贴近 dsh 的关闭按钮观感，始终压在图片之上。
class _CircleButton extends StatelessWidget {
  const _CircleButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final String icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.black.withValues(alpha: 0.42),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: SizedBox.square(
            dimension: 40,
            child: Center(
              child: LucideIcon(icon, size: 18, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }
}
