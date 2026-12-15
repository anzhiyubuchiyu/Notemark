import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 行内代码的底色：半透明中性灰（保留 alpha，不预先与表面混合成不透明色）。
///
/// 关键是不能用不透明的底色：`TextStyle.backgroundColor` 绘制在选中高亮之上，
/// 不透明就会把蓝色选区盖住，行内代码“能选中却看不见选中”。用半透明后，
/// 选区（绘制在下方）能透出来使选中可见；未选中时引擎把淡灰合成到表面色上，
/// 看上去仍是一块中性灰底，与蓝色选中高亮也不撞色。
Color inlineCodeBackground(ThemeData theme) {
  final bool dark = theme.brightness == Brightness.dark;
  return theme.colorScheme.onSurface.withValues(alpha: dark ? 0.12 : 0.07);
}

/// 行内代码的文本样式：等宽字体 + 中性灰底色（与蓝色选中高亮区分）。
///
/// 桌面主题的深色表面阶梯彼此接近，`surfaceContainerHighest` 与正文表面
/// 的明度差极小，只靠它会看不出行内代码的边界；底色改为中性灰，既保证深浅
/// 两种模式都能一眼分辨，又不会和蓝色选中高亮撞色。
///
/// 可编辑文本无法插入圆角背景，笔记编辑器使用本样式（矩形底色）；
/// 只读 Markdown 渲染同样复用这组配色。
TextStyle inlineCodeTextStyle(ThemeData theme, TextStyle base) {
  return base.copyWith(
    fontFamily: NotemarkTheme.monoFont,
    fontFamilyFallback: NotemarkTheme.monoFallback,
    backgroundColor: inlineCodeBackground(theme),
  );
}

/// 行内代码胶囊：等宽正文 + 圆角底色 + 细边框，供只读 Markdown 渲染使用。
class InlineCodeChip extends StatelessWidget {
  const InlineCodeChip({
    super.key,
    required this.text,
    required this.baseStyle,
  });

  final String text;
  final TextStyle baseStyle;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final TextStyle style = inlineCodeTextStyle(theme, baseStyle).copyWith(
      fontSize: (baseStyle.fontSize ?? 14) * 0.875,
      backgroundColor: null,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: inlineCodeBackground(theme),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: theme.colorScheme.outlineVariant, width: 0.5),
      ),
      child: Text(text, style: style),
    );
  }
}

/// 网址与文件标记胶囊：正文尺寸、强调色、前置图标；[onTap] 非空时可点击。
///
/// 只读 Markdown 渲染把行内代码里的网址、路径识别成这种标记，点击交给宿主
/// 打开链接或文件；识别本身来自 [InlineTokens]，渲染层不访问文件系统。
class InlineLinkChip extends StatelessWidget {
  const InlineLinkChip({
    super.key,
    required this.label,
    required this.icon,
    required this.baseStyle,
    this.onTap,
    this.tooltip,
  });

  final String label;
  final String icon;
  final TextStyle baseStyle;
  final VoidCallback? onTap;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final TextStyle style = baseStyle.copyWith(
      fontSize: (baseStyle.fontSize ?? 14) * 0.875,
      color: scheme.primary,
      fontWeight: FontWeight.w500,
    );
    final Widget content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.primary.withValues(
          alpha: theme.brightness == Brightness.dark ? 0.16 : 0.08,
        ),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          LucideIcon(
            icon,
            size: (style.fontSize ?? 12) + 1,
            color: scheme.primary,
          ),
          const SizedBox(width: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Text(
              label,
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    return Tooltip(
      message: tooltip ?? label,
      child: onTap == null
          ? content
          : InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(4),
              child: content,
            ),
    );
  }
}
