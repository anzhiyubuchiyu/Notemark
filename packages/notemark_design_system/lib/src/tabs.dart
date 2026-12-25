import 'package:material_ui/material_ui.dart';

import 'drag_isolation.dart';
import 'icons.dart';
import 'tokens.dart';

/// 标签页高亮视觉令牌：工作台标签条、文件标签条与页面分区 TabBar 的统一取值。
///
/// 全应用标签统一采用纯扁平下划线风格：无背景块、无圆角盒、无投影。
/// - 聚焦活动标签：文字、图标与底部 2px 指示线同取主题色（或分组色）；
/// - 非聚焦分栏的活动标签：文字柔和提亮、图标与指示线弱化半透明，可辨识且不抢焦点；
/// - 悬停非活动标签：仅文字提亮至主前景色，图标保持次级色，避免与选中混淆；
/// - 非活动标签：文字与图标均取次级色，无底部指示线。
abstract final class AppTabStyle {
  /// 底部选中指示线厚度。
  static const double indicatorWidth = 2;

  /// 标签文字颜色。
  static Color labelColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    bool hovered = false,
    Color? accent,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (active && focused) return accent ?? scheme.primary;
    if (hovered) return scheme.onSurface;
    if (active) return scheme.onSurface.withValues(alpha: 0.78);
    return scheme.onSurfaceVariant;
  }

  /// 标签图标颜色：仅活动态与运行态着主题色，悬停不改变图标颜色。
  static Color iconColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    bool running = false,
    Color? accent,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color tint = accent ?? scheme.primary;
    if ((active && focused) || running) return tint;
    if (active) return tint.withValues(alpha: 0.45);
    return scheme.onSurfaceVariant;
  }

  /// 底部指示线颜色。
  static Color indicatorColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    Color? accent,
  }) {
    if (!active) return Colors.transparent;
    final Color tint = accent ?? Theme.of(context).colorScheme.primary;
    return focused ? tint : tint.withValues(alpha: 0.38);
  }

  /// 扁平标签底框装饰：仅通过底部指示线表达当前标签。
  static BoxDecoration decoration(
    BuildContext context, {
    required bool active,
    bool focused = true,
    Color? accent,
  }) {
    return BoxDecoration(
      border: active
          ? Border(
              bottom: BorderSide(
                color: indicatorColor(
                  context,
                  active: active,
                  focused: focused,
                  accent: accent,
                ),
                width: indicatorWidth,
              ),
            )
          : null,
    );
  }
}

/// 页面与对话框通用的扁平下划线标签栏，统一承载 Material [TabBar]。
class NotemarkTabBar extends StatelessWidget {
  const NotemarkTabBar({
    super.key,
    required this.tabs,
    this.controller,
    this.isScrollable = true,
    this.tabAlignment,
    this.padding,
    this.labelPadding,
    this.showDivider = true,
    this.height = 40,
  });

  /// 仅含文字标题的快捷构造。
  NotemarkTabBar.labels({
    super.key,
    required List<String> labels,
    this.controller,
    this.isScrollable = true,
    this.tabAlignment,
    this.padding,
    this.labelPadding,
    this.showDivider = true,
    this.height = 40,
  }) : tabs = <Widget>[
         for (final String label in labels) Tab(height: height, text: label),
       ];

  final List<Widget> tabs;
  final TabController? controller;
  final bool isScrollable;
  final TabAlignment? tabAlignment;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? labelPadding;
  final bool showDivider;
  final double height;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isLight = scheme.brightness == Brightness.light;
    return Container(
      padding: padding,
      decoration: showDivider
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: scheme.onSurface.withValues(
                    alpha: isLight ? 0.07 : 0.06,
                  ),
                ),
              ),
            )
          : null,
      child: TabBar(
        controller: controller,
        isScrollable: isScrollable,
        tabAlignment:
            tabAlignment ??
            (isScrollable ? TabAlignment.start : TabAlignment.fill),
        dividerColor: Colors.transparent,
        indicatorColor: scheme.primary,
        indicatorWeight: AppTabStyle.indicatorWidth,
        indicatorSize: TabBarIndicatorSize.label,
        labelColor: scheme.primary,
        unselectedLabelColor: scheme.onSurfaceVariant,
        labelStyle: const TextStyle(
          fontSize: AppTextSize.body,
          fontWeight: FontWeight.w600,
        ),
        unselectedLabelStyle: const TextStyle(fontSize: AppTextSize.body),
        labelPadding:
            labelPadding ??
            (isScrollable
                ? const EdgeInsets.symmetric(horizontal: AppSpacing.lg)
                : null),
        tabs: tabs,
      ),
    );
  }
}

/// 扁平标签条内的单个可关闭标签项，与工作台标签共用 [AppTabStyle] 高亮规则。
class NotemarkTabStripItem extends StatefulWidget {
  const NotemarkTabStripItem({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.focused = true,
    this.dirty = false,
    this.tooltip,
    this.leading,
    this.onClose,
    this.closeTooltip = '关闭',
    this.height = AppControlHeight.tabPill,
    this.maxWidth,
  });

  final String label;
  final bool active;
  final bool focused;
  final bool dirty;
  final String? tooltip;
  final Widget? leading;
  final VoidCallback onTap;
  final VoidCallback? onClose;
  final String closeTooltip;
  final double height;
  final double? maxWidth;

  @override
  State<NotemarkTabStripItem> createState() => _NotemarkTabStripItemState();
}

class _NotemarkTabStripItemState extends State<NotemarkTabStripItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool focusedActive = widget.active && widget.focused;
    final bool highlighted = focusedActive || _hovered;
    final Color labelColor = AppTabStyle.labelColor(
      context,
      active: widget.active,
      focused: widget.focused,
      hovered: _hovered,
    );
    final Color iconColor = AppTabStyle.iconColor(
      context,
      active: widget.active,
      focused: widget.focused,
    );
    final Duration colorMotion = AppMotion.of(context, AppDuration.fast);

    Widget labelWidget = AnimatedDefaultTextStyle(
      duration: colorMotion,
      curve: AppDuration.easeStandard,
      style: theme.textTheme.bodySmall!.copyWith(
        fontSize: AppTextSize.callout,
        color: labelColor,
      ),
      child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    if (widget.tooltip != null) {
      labelWidget = Tooltip(message: widget.tooltip!, child: labelWidget);
    }

    Widget content = Container(
      height: widget.height,
      constraints: widget.maxWidth == null
          ? null
          : BoxConstraints(maxWidth: widget.maxWidth!),
      decoration: AppTabStyle.decoration(
        context,
        active: widget.active,
        focused: widget.focused,
      ),
      padding: EdgeInsets.only(
        left: AppSpacing.md - 2,
        right: widget.onClose == null ? AppSpacing.md - 2 : AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (widget.leading != null) ...<Widget>[
            IconTheme(
              data: IconThemeData(size: 13, color: iconColor),
              child: widget.leading!,
            ),
            const SizedBox(width: 6),
          ],
          if (widget.dirty) ...<Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: 0.72),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(child: labelWidget),
          if (widget.onClose != null) ...<Widget>[
            const SizedBox(width: 4),
            Tooltip(
              message: widget.closeTooltip,
              child: InkWell(
                onTap: widget.onClose,
                borderRadius: BorderRadius.circular(AppRadius.xs),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 5,
                  ),
                  child: LucideIcon(
                    'x',
                    size: 12,
                    color: highlighted
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return NotemarkHoverRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTertiaryTapUp: widget.onClose == null
            ? null
            : (_) => widget.onClose!(),
        child: content,
      ),
    );
  }
}
