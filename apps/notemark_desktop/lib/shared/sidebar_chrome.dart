import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 二级导航侧边栏的公共版式：单行衬线标题 + 行内计数、搜索框、分段计数与操作。
///
/// 各页面的左侧列表（AGENT 会话、笔记、知识库、待办、本地文件）共用这一套
/// 头部与分节样式：标题只占一行，计数跟在同一行里，操作收到右侧图标；
/// 侧栏垂直空间优先留给列表。
class PaneChrome {
  PaneChrome._();

  /// 头部留白：单行标题，上下各留少量呼吸。
  static const EdgeInsets headerPadding = EdgeInsets.fromLTRB(
    AppSpacing.sm,
    AppSpacing.sm,
    AppSpacing.xs,
    AppSpacing.xs,
  );

  /// 搜索框与分段控件的左右留白。
  static const EdgeInsets controlPadding = EdgeInsets.fromLTRB(
    AppSpacing.md,
    0,
    AppSpacing.md,
    AppSpacing.xs,
  );

  /// 列表内容的左右留白：右侧让出滚动条间距。
  static const EdgeInsets listPadding = EdgeInsets.only(
    left: AppSpacing.sm,
    right: AppScrollbar.gap,
  );

  /// 二级列表的底色与右缘极弱分割线：与活动栏同属 chrome 层。
  static BoxDecoration surface(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool isLight = scheme.brightness == Brightness.light;
    return BoxDecoration(
      color: context.surfaces.chrome,
      border: Border(
        right: BorderSide(
          color: scheme.onSurface.withValues(alpha: isLight ? 0.07 : 0.06),
        ),
      ),
    );
  }

  /// 等宽元信息样式：栏目名、编号、计数与时间。
  static TextStyle mono(
    ThemeData theme, {
    double size = AppTextSize.footnote,
    Color? color,
  }) => (theme.textTheme.labelSmall ?? theme.textTheme.bodySmall!).copyWith(
    fontFamily: NotemarkTheme.monoFont,
    fontFamilyFallback: NotemarkTheme.monoFallback,
    fontSize: size,
    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    height: 1.45,
    color: color ?? theme.colorScheme.onSurfaceVariant,
  );

  /// 侧栏小标题样式：现代无衬线字体，分节标题与分组名共用。
  static TextStyle serif(
    ThemeData theme, {
    double size = 16,
    FontWeight weight = FontWeight.w600,
    Color? color,
  }) => (theme.textTheme.titleSmall ?? theme.textTheme.bodyMedium!).copyWith(
    fontFamily: NotemarkTheme.displayFont,
    fontFamilyFallback: NotemarkTheme.displayFallback,
    fontSize: size,
    fontWeight: weight,
    letterSpacing: -0.2,
    height: 1.25,
    color: color ?? theme.colorScheme.onSurface,
  );
}

/// 侧边栏顶部：一行内完成标题、计数与右侧操作。
///
/// 不另占栏目名与小字说明的行：标题用衬线字体，计数用等宽小字跟在后面，
/// 需要更多上下文时靠悬停提示而不是常驻文字。
class SidebarHeader extends StatelessWidget {
  const SidebarHeader({
    super.key,
    required this.title,
    this.meta,
    this.actions = const <Widget>[],
  });

  final String title;

  /// 行内计数或状态，例如 `12 个会话`；为空时不占位。
  final String? meta;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Padding(
      padding: PaneChrome.headerPadding,
      child: Row(
        children: <Widget>[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: colors.primary,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: <InlineSpan>[
                  TextSpan(
                    text: title,
                    style: PaneChrome.serif(theme, size: AppTextSize.cardTitle + 1),
                  ),
                  if (meta != null && meta!.isNotEmpty)
                    TextSpan(text: ' $meta', style: PaneChrome.mono(theme)),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (actions.isNotEmpty) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            IconButtonTheme(
              data: IconButtonThemeData(
                style: IconButton.styleFrom(
                  minimumSize: const Size(26, 26),
                  fixedSize: const Size(26, 26),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: actions),
            ),
          ],
        ],
      ),
    );
  }
}

/// 侧边栏搜索框：浅底无描边，悬停加深、聚焦才出现发丝描边。
///
/// 不用全局输入框的常驻描边：侧栏是一列安静的文字，常驻边框会把搜索框
/// 变成一块显眼的控件。底色随悬停与聚焦轻微加深，清空按钮只在输入后出现。
class SidebarSearchField extends StatefulWidget {
  const SidebarSearchField({
    super.key,
    required this.controller,
    required this.hintText,
    required this.onChanged,
    this.onClear,
    this.fieldKey,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onClear;
  final Key? fieldKey;

  @override
  State<SidebarSearchField> createState() => _SidebarSearchFieldState();
}

class _SidebarSearchFieldState extends State<SidebarSearchField> {
  final FocusNode _focus = FocusNode();
  bool _focused = false;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_syncFocus);
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_syncFocus)
      ..dispose();
    super.dispose();
  }

  void _syncFocus() {
    if (_focused == _focus.hasFocus) return;
    setState(() => _focused = _focus.hasFocus);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final double fill = _focused ? 0.065 : (_hovering ? 0.055 : 0.035);
    return NotemarkHoverRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        height: AppControlHeight.listSearch,
        decoration: BoxDecoration(
          color: colors.onSurface.withValues(alpha: fill),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(
            color: _focused
                ? colors.primary.withValues(alpha: 0.55)
                : Colors.transparent,
            width: 1,
          ),
        ),
        child: Center(
          child: TextField(
            key: widget.fieldKey,
            controller: widget.controller,
            focusNode: _focus,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurface,
              height: 1.3,
            ),
            cursorColor: colors.primary,
            onChanged: widget.onChanged,
            decoration: InputDecoration(
              hintText: widget.hintText,
              hintStyle: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant.withValues(alpha: 0.7),
                height: 1.3,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                vertical: AppSpacing.sm - 1,
              ),
              prefixIcon: IconTheme(
                data: IconThemeData(
                  size: 13,
                  color: colors.onSurfaceVariant.withValues(
                    alpha: _focused ? 0.95 : 0.75,
                  ),
                ),
                child: const LucideIcon('search'),
              ),
              prefixIconConstraints: const BoxConstraints(minWidth: 28),
              suffixIconConstraints: const BoxConstraints(minWidth: 26),
              suffixIcon: widget.controller.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空搜索',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 24,
                        height: 24,
                      ),
                      icon: const LucideIcon('x', size: 12),
                      onPressed: widget.onClear,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 侧边栏头部的一枚图标按钮：幽灵态，30 像素见方。
class SidebarActionButton extends StatelessWidget {
  const SidebarActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.iconSize = 16,
  });

  final String tooltip;
  final String icon;
  final VoidCallback? onPressed;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 26,
      height: 26,
      child: IconButton(
        tooltip: tooltip,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 26, height: 26),
        onPressed: onPressed,
        icon: LucideIcon(icon, size: iconSize),
      ),
    );
  }
}

/// 侧边栏分段控件：等宽文字标签 + 计数，选中项以品牌色墨条标出。
///
/// 不用胶囊底色块，选中与未选中的差别只由文字颜色与左侧细线表达。
class SidebarSegments<T> extends StatelessWidget {
  const SidebarSegments({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.labelOf,
    required this.countOf,
  });

  final List<T> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final String Function(T) labelOf;
  final String Function(T) countOf;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Row(
      children: <Widget>[
        for (final T option in options)
          Expanded(
            child: _SidebarSegment<T>(
              option: option,
              selected: option == selected,
              label: labelOf(option),
              count: countOf(option),
              onTap: () => onSelected(option),
              theme: theme,
              colors: colors,
            ),
          ),
      ],
    );
  }
}

class _SidebarSegment<T> extends StatelessWidget {
  const _SidebarSegment({
    required this.option,
    required this.selected,
    required this.label,
    required this.count,
    required this.onTap,
    required this.theme,
    required this.colors,
  });

  final T option;
  final bool selected;
  final String label;
  final String count;
  final VoidCallback onTap;
  final ThemeData theme;
  final ColorScheme colors;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$label $count',
      child: NotemarkHoverRegion(
        cursor: SystemMouseCursors.click,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.xs),
          hoverColor: Colors.transparent,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          focusColor: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs + 2),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: selected ? colors.primary : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected
                        ? colors.onSurface
                        : colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  count,
                  maxLines: 1,
                  style: PaneChrome.mono(theme).copyWith(
                    color: selected ? colors.primary : colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 侧边栏分组标题：折叠箭头 + 分组名 + 计数，右侧可带分组操作。
class SidebarGroupHeader extends StatelessWidget {
  const SidebarGroupHeader({
    super.key,
    required this.title,
    required this.count,
    this.expanded = true,
    this.onToggle,
    this.leading,
    this.trailing = const <Widget>[],
    this.titleTooltip,
  });

  final String title;
  final int count;
  final bool expanded;
  final VoidCallback? onToggle;
  final Widget? leading;
  final List<Widget> trailing;
  final String? titleTooltip;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final Widget label = Row(
      children: <Widget>[
        if (onToggle != null) ...<Widget>[
          NotemarkChevron(
            expanded: expanded,
            size: 12,
            color: colors.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
        if (leading != null) ...<Widget>[
          IconTheme(
            data: IconThemeData(size: 14, color: colors.onSurfaceVariant),
            child: leading!,
          ),
          const SizedBox(width: AppSpacing.xs + 2),
        ],
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: PaneChrome.serif(theme, size: 14),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        Text('$count', style: PaneChrome.mono(theme)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: titleTooltip == null
                ? (onToggle == null
                      ? label
                      : InkWell(
                          onTap: onToggle,
                          borderRadius: BorderRadius.circular(AppRadius.xs),
                          child: label,
                        ))
                : Tooltip(
                    message: titleTooltip!,
                    child: onToggle == null
                        ? label
                        : InkWell(
                            onTap: onToggle,
                            borderRadius: BorderRadius.circular(AppRadius.xs),
                            child: label,
                          ),
                  ),
          ),
          for (final Widget action in trailing) action,
        ],
      ),
    );
  }
}

/// 侧边栏空态：居中的一行次要文字，可选补充说明。
class SidebarEmptyState extends StatelessWidget {
  const SidebarEmptyState({super.key, required this.message, this.hint});

  final String message;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            if (hint != null) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                hint!,
                textAlign: TextAlign.center,
                style: PaneChrome.mono(
                  theme,
                  color: colors.onSurfaceVariant.withValues(alpha: 0.8),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
