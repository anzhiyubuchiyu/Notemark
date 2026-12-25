import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'drag_isolation.dart';
import 'icons.dart';
import 'scroll.dart';
import 'selectable_text.dart';
import 'selection.dart';
import 'theme.dart';
import 'theme_profile.dart';
import 'tokens.dart';

// ═══════════════════════════════════════════════════════════════════════════
// 页面骨架
// ═══════════════════════════════════════════════════════════════════════════

// 黑白两种前景与底色的对比度在相对亮度约 0.179 处相等。
Color _contrastingInk(Color background) =>
    background.computeLuminance() > 0.179 ? Colors.black : Colors.white;

/// 工作台与新对话共用的问候标语。
class NotemarkGreeting extends StatelessWidget {
  const NotemarkGreeting(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Text(
      text,
      textAlign: TextAlign.center,
      style: theme.textTheme.displayMedium?.copyWith(
        fontWeight: FontWeight.w600,
        height: 1.25,
      ),
    );
  }
}

/// 页面容器：统一内容宽度、左右留白与页面前后间距。
///
/// 所有主页面都套在这一层里，窗口变窄时先收留白、再收内容宽度，
/// 页面之间的边距因此保持一致。`scrollable` 用于整页滚动的页面，
/// 默认按填充模式布局，内容内部自行滚动。
class NotemarkPage extends StatelessWidget {
  const NotemarkPage({
    super.key,
    required this.child,
    this.maxWidth = AppLayout.wide,
    this.scrollable = false,
    this.padding,
  });

  final Widget child;
  final double maxWidth;
  final bool scrollable;

  /// 覆盖默认留白；未指定时按窗口宽度自动收缩。
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double gutter = constraints.maxWidth >= AppLayout.tabletBreakpoint
            ? AppLayout.gutterDesktop
            : (constraints.maxWidth >= AppLayout.narrowBreakpoint
                  ? AppLayout.gutterTablet
                  : AppLayout.gutterNarrow);
        final Widget content = Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: child,
          ),
        );
        final Widget padded = Padding(
          padding:
              padding ??
              EdgeInsets.fromLTRB(
                gutter,
                AppLayout.pageTop,
                gutter,
                AppLayout.pageBottom,
              ),
          child: content,
        );
        if (!scrollable) {
          return padded;
        }
        return NotemarkScrollbar(child: SingleChildScrollView(child: padded));
      },
    );
  }
}

/// 页面头部：报头式排布（上下文标签 → 大标题 → 说明 → 操作）。
///
/// 标题采用衬线字体，说明限制在 620px 内。窄窗口中操作可下移换行。
class NotemarkPageHeader extends StatelessWidget {
  const NotemarkPageHeader({
    super.key,
    required this.title,
    this.description,
    this.actions,
    this.divider = false,
    this.eyebrow,
  });

  final String title;
  final String? description;
  final List<Widget>? actions;
  final bool divider;

  /// 标题上方的上下文标签，例如当前空间名。
  final String? eyebrow;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    final Widget? eyebrowRow = eyebrow == null
        ? null
        : Text(
            eyebrow!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.08,
              height: 1.3,
            ),
          );
    final Widget titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (eyebrowRow != null) ...<Widget>[
          eyebrowRow,
          const SizedBox(height: AppSpacing.sm),
        ],
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.headlineSmall?.copyWith(
            fontSize: AppTextSize.pageHeader,
            fontWeight: FontWeight.w600,
            letterSpacing: -0.3,
            height: 1.3,
            color: scheme.onSurface,
          ),
        ),
        if (description != null) ...<Widget>[
          const SizedBox(height: AppSpacing.sm),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Text(
              description!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
                height: 1.6,
              ),
            ),
          ),
        ],
      ],
    );
    final bool hasActions = actions != null && actions!.isNotEmpty;
    final Widget? actionRow = hasActions
        ? Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: actions!,
          )
        : null;

    return Padding(
      padding: EdgeInsets.only(bottom: divider ? AppSpacing.lg : AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final bool stacked =
                  actionRow != null && constraints.maxWidth < 640;
              if (stacked) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    titleBlock,
                    const SizedBox(height: AppSpacing.md),
                    actionRow,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: titleBlock),
                  if (actionRow != null) ...<Widget>[
                    const SizedBox(width: AppSpacing.xl),
                    Padding(
                      // 操作与标题首行对齐：有上下文标签时让开标签行高。
                      padding: EdgeInsets.only(
                        top: eyebrow == null ? AppSpacing.xxs : AppSpacing.lg + AppSpacing.xs,
                      ),
                      child: actionRow,
                    ),
                  ],
                ],
              );
            },
          ),
          if (divider) ...<Widget>[
            const SizedBox(height: AppSpacing.lg),
            Container(height: 1, color: surfaces.line),
          ],
        ],
      ),
    );
  }
}

/// 小标题：分组内容的标签行。
class NotemarkSectionHeader extends StatelessWidget {
  const NotemarkSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.compact = false,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// 紧凑模式：标题降为 14px，用于卡片内部的小节。
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? AppSpacing.sm : AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: compact
                      ? theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        )
                      // 区块标题比页面报头小一档，靠字重与收紧的字距保持层级。
                      : theme.textTheme.titleLarge?.copyWith(
                          fontSize: AppTextSize.sectionTitle,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                          color: scheme.onSurface,
                        ),
                ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            trailing!,
          ],
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 进场动效
// ═══════════════════════════════════════════════════════════════════════════

/// 进场动效：淡入并上移 6px，可按下标交错。
///
/// 只在首次构建时播放；重建不会重播，也不改变布局占位。
class NotemarkReveal extends StatelessWidget {
  const NotemarkReveal({super.key, required this.child, this.order = 0});

  final Widget child;

  /// 交错顺序：越靠后的条目延迟越长，超过上限后不再累加。
  final int order;

  @override
  Widget build(BuildContext context) {
    if (order >= AppMotion.staggerMaxCount || AppMotion.reduced(context)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.stagger(context, order),
      curve: Interval(
        AppMotion.staggerBegin(order),
        1,
        curve: AppDuration.easeEnter,
      ),
      builder: (BuildContext context, double value, Widget? child) {
        return Opacity(
          opacity: value,
          child: Transform.translate(
            offset: Offset(0, (1 - value) * 4),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 基础元素
// ═══════════════════════════════════════════════════════════════════════════

/// 彩色图标块：圆角方块 + 语义色 + 淡底。
///
/// 这是应用内最主要的视觉锚点。侧栏、列表行、快捷操作与设置行
/// 都用它标记条目类型，让密集列表在灰度背景上有清晰的节奏。
class NotemarkIconTile extends StatelessWidget {
  const NotemarkIconTile({
    super.key,
    required this.icon,
    this.tone = AppTone.gray,
    this.size = 30,
    this.filled = false,
  });

  final Widget icon;
  final AppTone tone;
  final double size;

  /// 实心模式使用高对比度的前景色。
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final Color fallback = AppToneColor.of(tone, theme.brightness);
    final Color color = switch (tone) {
      AppTone.blue => theme.colorScheme.primary,
      AppTone.red => theme.colorScheme.error,
      AppTone.gray => theme.colorScheme.onSurfaceVariant,
      AppTone.green =>
        context.themeProfile?.color(theme.brightness, 'success', fallback) ??
            fallback,
      AppTone.orange =>
        context.themeProfile?.color(theme.brightness, 'warning', fallback) ??
            fallback,
      AppTone.purple =>
        context.themeProfile?.color(theme.brightness, 'violet', fallback) ??
            fallback,
      _ => fallback,
    };
    // 色调与强调态变化时，块底色跟着过渡，避免列表选中时整块瞬变。
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: filled ? color : color.withValues(alpha: dark ? 0.18 : 0.1),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      // 居中并放宽约束：图标块给的是固定边长，图标本身仍按 size * 0.5 绘制。
      child: Center(
        child: IconTheme(
          data: IconThemeData(
            color: filled ? _contrastingInk(color) : color,
            size: size * 0.5,
          ),
          child: icon,
        ),
      ),
    );
  }
}

/// 胶囊标签：状态、分类与计数。
class NotemarkPill extends StatelessWidget {
  const NotemarkPill({
    super.key,
    required this.label,
    this.icon,
    this.tone,
    this.solid = false,
    this.toned = false,
  });

  final String label;
  final Widget? icon;
  final Color? tone;

  /// 实心：填充色 + 白字，用于「当前」这类唯一标记。
  final bool solid;

  /// 使用色调底而非中灰底。
  final bool toned;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color base =
        tone ?? (toned ? scheme.primary : scheme.onSurfaceVariant);
    final Color foreground = solid ? _contrastingInk(base) : base;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: solid ? base : base.withValues(alpha: toned ? 0.12 : 0.07),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            IconTheme(
              data: IconThemeData(color: foreground, size: 12),
              child: icon!,
            ),
            const SizedBox(width: AppSpacing.xs),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: foreground,
              fontWeight: FontWeight.w600,
              letterSpacing: 0,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// 状态点：连接与运行状态。
class NotemarkStatusDot extends StatelessWidget {
  const NotemarkStatusDot({
    super.key,
    required this.color,
    this.size = 7,
    this.glow = false,
  });

  final Color color;
  final double size;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: glow
            ? <BoxShadow>[
                BoxShadow(
                  color: color.withValues(alpha: 0.45),
                  blurRadius: 8,
                  spreadRadius: 1,
                ),
              ]
            : null,
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 容器
// ═══════════════════════════════════════════════════════════════════════════

/// 内容卡片：白面 + 细边 + 可选微阴影。
///
/// 卡片通过表面明度与画布区分层次，
/// 不依赖彩色描边，保持界面安静。可点击时悬停加深描边并轻微抬升。
class NotemarkCard extends StatefulWidget {
  const NotemarkCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.onTap,
    this.highlighted = false,
    this.elevated = false,
    this.radius = AppRadius.lg,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  /// 强调态：主题强调色描边，用于当前选中的项目。
  final bool highlighted;

  /// 是否投射阴影。密集小卡片可以关闭。
  final bool elevated;
  final double radius;

  @override
  State<NotemarkCard> createState() => _NotemarkCardState();
}

class _NotemarkCardState extends State<NotemarkCard> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    final double radius = widget.radius;
    final bool interactive = widget.onTap != null;

    return NotemarkHoverRegion(
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: interactive ? (_) => setState(() => _hovering = true) : null,
      onExit: interactive ? (_) => setState(() => _hovering = false) : null,
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        decoration: BoxDecoration(
          color: surfaces.raised,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: widget.highlighted
                ? scheme.primary
                : (_hovering && interactive
                      ? scheme.onSurface.withValues(
                          alpha: theme.brightness == Brightness.light
                              ? 0.1
                              : 0.09,
                        )
                      : (theme.brightness == Brightness.light
                            ? scheme.onSurface.withValues(alpha: 0.06)
                            : Colors.transparent)),
          ),
          boxShadow: (widget.elevated || (_hovering && interactive))
              ? (_hovering && interactive
                    ? surfaces.cardHoverShadow
                    : surfaces.cardShadow)
              : const <BoxShadow>[],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(radius),
            hoverColor: Colors.transparent,
            highlightColor: Colors.transparent,
            splashColor: Colors.transparent,
            child: Padding(padding: widget.padding, child: widget.child),
          ),
        ),
      ),
    );
  }
}

/// 应用内分组容器：把若干设置行或列表行组织成一张卡片。
class NotemarkPanel extends StatelessWidget {
  const NotemarkPanel({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.all(AppSpacing.xs),
    this.divider = true,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isLight = theme.brightness == Brightness.light;
    final NotemarkSurfaces surfaces = context.surfaces;
    return Container(
      decoration: BoxDecoration(
        color: surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: isLight
            ? Border.all(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
              )
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: padding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (
              int index = 0;
              index < children.length;
              index += 1
            ) ...<Widget>[
              if (divider && index > 0)
                Divider(
                  height: 1,
                  indent: AppSpacing.lg,
                  endIndent: AppSpacing.lg,
                  color: theme.colorScheme.onSurface.withValues(
                    alpha: isLight ? 0.07 : 0.06,
                  ),
                ),
              children[index],
            ],
          ],
        ),
      ),
    );
  }
}

/// 带独立页头的内容卡片：标题、说明、右侧操作与可滚动内容。
///
/// 用于「最近文档」「任务状态」这类需要把标题与内容绑在一起的分区。
class NotemarkSectionCard extends StatelessWidget {
  const NotemarkSectionCard({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.contentPadding = EdgeInsets.zero,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry contentPadding;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool isLight = theme.brightness == Brightness.light;
    return Container(
      decoration: BoxDecoration(
        color: context.surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: isLight
            ? Border.all(color: scheme.onSurface.withValues(alpha: 0.06))
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: padding,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (subtitle != null) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: AppSpacing.md),
                  trailing!,
                ],
              ],
            ),
          ),
          if (contentPadding != EdgeInsets.zero)
            Padding(padding: contentPadding, child: child)
          else
            child,
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 行
// ═══════════════════════════════════════════════════════════════════════════

/// 列表行：桌面端主要信息单元。
///
/// 行间不留分隔线，靠留白分组；悬停时整行浅灰，选中时整行品牌色底 +
/// 描边 + 左侧墨条。三种信号叠在一起，浅色与深色主题下都能一眼分辨当前项，
/// 不会和悬停态混淆。行高固定两档，同一列表内不会因副标题有无而高低不齐。
class NotemarkListRow extends StatefulWidget {
  const NotemarkListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.meta,
    this.icon,
    this.tone = AppTone.gray,
    this.leading,
    this.trailing,
    this.actions = const <Widget>[],
    this.onTap,
    this.selected = false,
    this.dense = false,
    this.order = 0,
    this.showChevron = false,
  });

  final String title;
  final String? subtitle;

  /// 单行附加信息，显示在标题右侧。
  final String? meta;
  final Widget? icon;
  final AppTone tone;
  final Widget? leading;
  final Widget? trailing;
  final List<Widget> actions;
  final VoidCallback? onTap;
  final bool selected;
  final bool dense;

  /// 进场交错顺序。
  final int order;

  /// 末尾是否显示右向箭头，用于「会跳转」的条目。
  final bool showChevron;

  @override
  State<NotemarkListRow> createState() => _NotemarkListRowState();
}

class _NotemarkListRowState extends State<NotemarkListRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool showActions =
        widget.actions.isNotEmpty && (_hovering || widget.selected);
    final double minHeight = widget.dense
        ? AppControlHeight.listRow
        : AppControlHeight.listRowComfortable;
    final double iconSize = widget.dense ? 26 : 30;
    final double verticalPadding = widget.dense ? AppSpacing.xs : AppSpacing.sm;

    return NotemarkReveal(
      order: widget.order,
      child: NotemarkHoverRegion(
        cursor: widget.onTap == null
            ? MouseCursor.defer
            : SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          constraints: BoxConstraints(minHeight: minHeight),
          decoration: AppSelectionStyle.rowDecoration(
            context,
            selected: widget.selected,
            hovered: _hovering,
          ),
          child: Stack(
            children: <Widget>[
              Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.md),
                child: InkWell(
                  onTap: widget.onTap,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  hoverColor: Colors.transparent,
                  splashColor: Colors.transparent,
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: verticalPadding,
                    ),
                    child: Row(
                      children: <Widget>[
                        if (widget.leading != null) ...<Widget>[
                          widget.leading!,
                          const SizedBox(width: AppSpacing.md),
                        ] else if (widget.icon != null) ...<Widget>[
                          NotemarkIconTile(
                            icon: widget.icon!,
                            tone: widget.tone,
                            size: iconSize,
                          ),
                          const SizedBox(width: AppSpacing.md),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  height: 1.35,
                                  color: widget.selected
                                      ? scheme.primary
                                      : scheme.onSurface,
                                ),
                              ),
                              if (widget.subtitle != null) ...<Widget>[
                                const SizedBox(height: 2),
                                Text(
                                  widget.subtitle!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (widget.meta != null &&
                            widget.actions.isNotEmpty) ...<Widget>[
                          const SizedBox(width: AppSpacing.md),
                          Stack(
                            alignment: Alignment.centerRight,
                            children: <Widget>[
                              AnimatedOpacity(
                                duration: AppMotion.of(
                                  context,
                                  AppDuration.fast,
                                ),
                                opacity: showActions ? 0 : 1,
                                child: NotemarkNumeric(
                                  widget.meta!,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              AnimatedOpacity(
                                duration: AppMotion.of(
                                  context,
                                  AppDuration.fast,
                                ),
                                opacity: showActions ? 1 : 0,
                                child: IgnorePointer(
                                  ignoring: !showActions,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: widget.actions,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ] else ...<Widget>[
                          if (widget.meta != null) ...<Widget>[
                            const SizedBox(width: AppSpacing.md),
                            NotemarkNumeric(
                              widget.meta!,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (widget.actions.isNotEmpty)
                            AnimatedOpacity(
                              duration: AppMotion.of(context, AppDuration.fast),
                              opacity: showActions ? 1 : 0,
                              child: IgnorePointer(
                                ignoring: !showActions,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    const SizedBox(width: AppSpacing.xs),
                                    ...widget.actions,
                                  ],
                                ),
                              ),
                            ),
                        ],
                        if (widget.trailing != null) ...<Widget>[
                          const SizedBox(width: AppSpacing.sm),
                          widget.trailing!,
                        ],
                        if (widget.showChevron) ...<Widget>[
                          const SizedBox(width: AppSpacing.xs),
                          AnimatedSlide(
                            duration: AppMotion.of(context, AppDuration.fast),
                            curve: AppDuration.easeStandard,
                            offset: Offset(_hovering ? 0.18 : 0, 0),
                            child: LucideIcon(
                              'chevron-right',
                              size: 16,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: _hovering ? 0.9 : 0.45,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              // 选中项左侧的墨条记号：只标记「当前项」，不改变行内容位置。
              // 紧凑行同样显示，否则同一列表里密集行只能靠底色分辨。
              if (widget.selected)
                Positioned(
                  left: 0,
                  top: 6,
                  bottom: 6,
                  width: 3,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppSelectionStyle.indicator(context),
                        borderRadius: const BorderRadius.horizontal(
                          right: Radius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 设置行：左图标块 + 标题说明，右侧控件。
class NotemarkSettingRow extends StatelessWidget {
  const NotemarkSettingRow({
    super.key,
    required this.title,
    this.description,
    this.icon,
    this.tone = AppTone.gray,
    this.leading,
    required this.trailing,
  });

  final String title;
  final String? description;
  final Widget? icon;
  final AppTone tone;
  final Widget? leading;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
      child: Row(
        children: <Widget>[
          if (leading != null) ...<Widget>[
            leading!,
            const SizedBox(width: AppSpacing.md),
          ] else if (icon != null) ...<Widget>[
            NotemarkIconTile(icon: icon!, tone: tone, size: 28),
            const SizedBox(width: AppSpacing.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                    height: 1.4,
                  ),
                ),
                if (description != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    description!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.lg),
          trailing,
        ],
      ),
    );
  }
}

/// 行内键值：设置与信息面板中的只读数据。
class NotemarkKeyValueRow extends StatelessWidget {
  const NotemarkKeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.trailing,
    this.mono = true,
  });

  final String label;
  final String value;
  final Widget? trailing;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          SizedBox(
            width: 104,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: AppSelectableText(
              value,
              maxLines: 2,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
                fontFamily: mono ? NotemarkTheme.monoFont : null,
                fontFamilyFallback: mono ? NotemarkTheme.monoFallback : null,
                fontSize: mono ? AppTextSize.footnote : null,
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                height: 1.45,
              ),
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            trailing!,
          ],
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 空态 / 加载 / 提示
// ═══════════════════════════════════════════════════════════════════════════

/// 空状态：居中图标块、标题、说明与可选操作。
///
/// 宿主高度不足时整块可滚动，滚动条是贴边的一条拇指。
class NotemarkEmptyState extends StatelessWidget {
  const NotemarkEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.compact = false,
    this.tone = AppTone.gray,
    this.secondaryAction,
  });

  final Widget icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool compact;
  final AppTone tone;
  final Widget? secondaryAction;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Widget content = NotemarkReveal(
      child: Padding(
        padding: EdgeInsets.all(compact ? AppSpacing.lg : AppSpacing.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            NotemarkIconTile(icon: icon, tone: tone, size: compact ? 34 : 44),
            SizedBox(height: compact ? AppSpacing.md : AppSpacing.lg),
            Text(
              title,
              textAlign: TextAlign.center,
              style:
                  (compact
                          ? theme.textTheme.titleMedium
                          : theme.textTheme.headlineSmall)
                      ?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface,
                      ),
            ),
            if (message != null) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 400),
                child: Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            if (action != null || secondaryAction != null) ...<Widget>[
              SizedBox(height: compact ? AppSpacing.md : AppSpacing.lg),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                alignment: WrapAlignment.center,
                children: <Widget>[?action, ?secondaryAction],
              ),
            ],
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (!constraints.maxHeight.isFinite) {
          return Center(child: content);
        }
        // 高度不足时兜底滚动：与页面主滚动区一样配一条贴边拇指，
        // 内容右侧让出 AppScrollbar.gap。
        return NotemarkScrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(right: AppScrollbar.gap),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Center(child: content),
            ),
          ),
        );
      },
    );
  }
}

/// 未知布局的短等待。首个瞬间不闪出转圈，减少动态效果时显示静态图标。
class NotemarkLoading extends StatelessWidget {
  const NotemarkLoading({super.key});

  @override
  Widget build(BuildContext context) {
    final bool reduced = AppMotion.reduced(context);
    return Semantics(
      label: '正在加载',
      child: SizedBox.square(
        dimension: 22,
        child: reduced
            ? LucideIcon(
                'loader-circle',
                size: 22,
                color: Theme.of(context).colorScheme.primary,
              )
            : TweenAnimationBuilder<double>(
                duration: AppDuration.normal,
                curve: const Interval(0.5, 1, curve: AppDuration.easeEnter),
                tween: Tween(begin: 0.0, end: 1.0),
                builder: (context, opacity, child) => opacity == 0
                    ? const SizedBox.shrink()
                    : Opacity(opacity: opacity, child: child),
                child: const CircularProgressIndicator(
                  strokeWidth: 2,
                  strokeCap: StrokeCap.round,
                ),
              ),
      ),
    );
  }
}

/// 一组骨架条共享时钟，逐帧只更新合成层透明度。
class NotemarkSkeletonGroup extends StatefulWidget {
  const NotemarkSkeletonGroup({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkSkeletonGroup> createState() => _NotemarkSkeletonGroupState();
}

class _NotemarkSkeletonGroupState extends State<NotemarkSkeletonGroup>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );
  late final Animation<double> _opacity = _pulse
      .drive(CurveTween(curve: Curves.easeInOut))
      .drive(Tween<double>(begin: 0.92, end: 0.52));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context) || !TickerMode.valuesOf(context).enabled) {
      _pulse.value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _opacity, child: widget.child);
}

/// 静态占位条，由 [NotemarkSkeletonGroup] 统一驱动呼吸效果。
class NotemarkSkeleton extends StatelessWidget {
  const NotemarkSkeleton({
    super.key,
    this.width,
    required this.height,
    this.radius = AppRadius.xs,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Color.lerp(context.surfaces.sunken, context.surfaces.line, 0.5),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }
}

/// 骨架列表：图标块 + 两行文字的重复占位。
class NotemarkSkeletonList extends StatelessWidget {
  const NotemarkSkeletonList({
    super.key,
    this.rows = 5,
    this.padding = const EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.sm,
    ),
  });

  final int rows;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final EdgeInsets insets = padding.resolve(Directionality.of(context));
    return NotemarkSkeletonGroup(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int index = 0; index < rows; index += 1)
            Padding(
              padding: EdgeInsets.only(
                left: insets.left,
                right: insets.right,
                top: AppSpacing.sm,
                bottom: AppSpacing.sm,
              ),
              child: Row(
                children: <Widget>[
                  const NotemarkSkeleton(
                    width: 30,
                    height: 30,
                    radius: AppRadius.sm,
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        NotemarkSkeleton(
                          width: 120.0 + (index % 3) * 46,
                          height: 11,
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        NotemarkSkeleton(
                          width: 78.0 + (index % 2) * 52,
                          height: 9,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 骨架卡片：大号数值 + 标签的指标占位。
class NotemarkSkeletonStat extends StatelessWidget {
  const NotemarkSkeletonStat({super.key});

  @override
  Widget build(BuildContext context) {
    return const NotemarkSkeletonGroup(
      child: Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            NotemarkSkeleton(width: 64, height: 10),
            SizedBox(height: AppSpacing.md),
            NotemarkSkeleton(width: 48, height: 26, radius: AppRadius.sm),
            SizedBox(height: AppSpacing.sm),
            NotemarkSkeleton(width: 92, height: 9),
          ],
        ),
      ),
    );
  }
}

/// 提示级别。
enum NotemarkTone { neutral, info, success, warning, danger }

/// 行内提示条：一次性说明、校验结果与操作反馈。
///
/// 常驻在内容流中，不遮挡内容；可关闭时右侧出现关闭按钮。
class NotemarkBanner extends StatelessWidget {
  const NotemarkBanner({
    super.key,
    required this.message,
    this.title,
    this.tone = NotemarkTone.info,
    this.icon,
    this.action,
    this.onDismiss,
  });

  final String message;
  final String? title;
  final NotemarkTone tone;
  final Widget? icon;
  final Widget? action;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final (Color color, String fallbackIcon) = switch (tone) {
      NotemarkTone.neutral => (scheme.onSurfaceVariant, 'info'),
      NotemarkTone.info => (scheme.primary, 'info'),
      NotemarkTone.success => (
        scheme.brightness == Brightness.light
            ? AppPalette.lightSuccess
            : AppPalette.darkSuccess,
        'circle-check',
      ),
      NotemarkTone.warning => (
        scheme.brightness == Brightness.light
            ? AppPalette.lightWarning
            : AppPalette.darkWarning,
        'triangle-alert',
      ),
      NotemarkTone.danger => (scheme.error, 'circle-alert'),
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: color.withValues(
          alpha: scheme.brightness == Brightness.dark ? 0.1 : 0.06,
        ),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (icon != null)
            IconTheme(
              data: IconThemeData(color: color, size: 15),
              child: icon!,
            )
          else
            LucideIcon(fallbackIcon, size: 15, color: color),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (title != null) ...<Widget>[
                  Text(
                    title!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                ],
                Text(
                  message,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
          if (action != null) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            action!,
          ],
          if (onDismiss != null)
            IconButton(
              tooltip: '关闭',
              onPressed: onDismiss,
              iconSize: 14,
              padding: const EdgeInsets.all(AppSpacing.xs),
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              icon: const LucideIcon('x'),
            ),
        ],
      ),
    );
  }
}

/// 轻提示：底部浮起的短消息，2.6 秒后自动消失。
///
/// 采用自绘浮层而非 SnackBar，避免遮挡底部状态栏与输入区，
/// 同时允许同屏只保留一条消息。
abstract final class NotemarkToast {
  static OverlayEntry? _entry;

  static void show(
    BuildContext context,
    String message, {
    NotemarkTone tone = NotemarkTone.neutral,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    final OverlayState? overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) {
      return;
    }
    dismiss();
    final OverlayEntry entry = OverlayEntry(
      builder: (BuildContext context) => _ToastHost(
        message: message,
        tone: tone,
        actionLabel: actionLabel,
        onAction: onAction,
        onClosed: dismiss,
      ),
    );
    _entry = entry;
    overlay.insert(entry);
  }

  static void dismiss() {
    _entry?.remove();
    _entry = null;
  }
}

class _ToastHost extends StatefulWidget {
  const _ToastHost({
    required this.message,
    required this.tone,
    required this.onClosed,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final NotemarkTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onClosed;

  @override
  State<_ToastHost> createState() => _ToastHostState();
}

class _ToastHostState extends State<_ToastHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppDuration.normal,
  );
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _controller.forward();
    _timer = Timer(const Duration(milliseconds: 2600), _close);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    _timer?.cancel();
    if (!mounted) {
      return;
    }
    await _controller.reverse();
    if (mounted) {
      widget.onClosed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    final Color toneColor = switch (widget.tone) {
      NotemarkTone.success => AppPalette.darkSuccess,
      NotemarkTone.warning => AppPalette.darkWarning,
      NotemarkTone.danger => AppPalette.darkDanger,
      _ => dark ? scheme.primary : scheme.inversePrimary,
    };
    final Widget icon = switch (widget.tone) {
      NotemarkTone.success => const LucideIcon('circle-check'),
      NotemarkTone.warning => const LucideIcon('triangle-alert'),
      NotemarkTone.danger => const LucideIcon('circle-alert'),
      _ => const LucideIcon('info'),
    };
    return Positioned(
      left: 0,
      right: 0,
      bottom: AppSpacing.xl + AppControlHeight.statusBar,
      child: IgnorePointer(
        ignoring: false,
        child: Center(
          child: FadeTransition(
            opacity: CurvedAnimation(
              parent: _controller,
              curve: AppDuration.easeEnter,
            ),
            child: SlideTransition(
              position:
                  Tween<Offset>(
                    begin: const Offset(0, 0.25),
                    end: Offset.zero,
                  ).animate(
                    CurvedAnimation(
                      parent: _controller,
                      curve: AppDuration.easeEnter,
                    ),
                  ),
              child: Material(
                color: Colors.transparent,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 460),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md + 2,
                    AppSpacing.sm + 2,
                    AppSpacing.sm,
                    AppSpacing.sm + 2,
                  ),
                  decoration: BoxDecoration(
                    color:
                        theme.snackBarTheme.backgroundColor ??
                        scheme.inverseSurface,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    boxShadow: AppElevation.popover,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      IconTheme(
                        data: IconThemeData(color: toneColor, size: 15),
                        child: icon,
                      ),
                      const SizedBox(width: AppSpacing.sm + 2),
                      Flexible(
                        child: Text(
                          widget.message,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color:
                                theme.snackBarTheme.contentTextStyle?.color ??
                                scheme.onInverseSurface,
                            height: 1.4,
                          ),
                        ),
                      ),
                      if (widget.actionLabel != null) ...<Widget>[
                        const SizedBox(width: AppSpacing.sm),
                        TextButton(
                          onPressed: () {
                            widget.onAction?.call();
                            _close();
                          },
                          style: TextButton.styleFrom(
                            foregroundColor:
                                theme.snackBarTheme.actionTextColor,
                            minimumSize: const Size(0, 24),
                            padding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.sm,
                            ),
                          ),
                          child: Text(widget.actionLabel!),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 筛选与分段
// ═══════════════════════════════════════════════════════════════════════════

/// 筛选胶囊：一组互斥条件，选中为实心强调色。
///
/// 用于替代占据整行的分段控件，把「全部 / 未完成 / 已完成」这类
/// 轻量筛选压到一行，为内容让出垂直空间。
class NotemarkFilterBar<T> extends StatelessWidget {
  const NotemarkFilterBar({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.labelOf,
    this.trailing,
  });

  final List<T> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final String Function(T option)? labelOf;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String Function(T option) label =
        labelOf ?? (T option) => option.toString();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xxs),
      decoration: BoxDecoration(
        color: context.surfaces.sunken.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (final T option in options)
            _FilterChip(
              label: label(option),
              selected: option == selected,
              onTap: () => onSelected(option),
              scheme: scheme,
            ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AppSpacing.xs),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _FilterChip extends StatefulWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.scheme,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final ColorScheme scheme;

  @override
  State<_FilterChip> createState() => _FilterChipState();
}

class _FilterChipState extends State<_FilterChip> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = widget.scheme;
    return NotemarkHoverRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: AppMotion.of(context, AppDuration.fast),
          curve: AppDuration.easeStandard,
          height: AppControlHeight.chip,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: widget.selected
                ? context.surfaces.raised
                : (_hovering
                      ? scheme.onSurface.withValues(alpha: 0.05)
                      : Colors.transparent),
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: widget.selected &&
                      theme.brightness == Brightness.light
                  ? scheme.onSurface.withValues(alpha: 0.07)
                  : Colors.transparent,
            ),
            boxShadow: widget.selected ? context.surfaces.cardShadow : null,
          ),
          child: Text(
            widget.label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontSize: AppTextSize.callout,
              fontWeight: widget.selected ? FontWeight.w600 : FontWeight.w400,
              color: widget.selected
                  ? scheme.onSurface
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 侧边抽屉
// ═══════════════════════════════════════════════════════════════════════════

/// 侧边抽屉：从右侧推入的编辑/详情面板。
///
/// 用于替代「频繁跳页 + 居中弹窗」：详情、编辑、确认都就地展开，
/// 背景保持可见，Esc 或点击遮罩关闭，宽度随窗口收缩。
class NotemarkSideSheet extends StatelessWidget {
  const NotemarkSideSheet({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.tone,
    required this.child,
    this.footer,
    this.headerActions,
    this.width = AppLayout.sheetWidth,
  });

  final String title;
  final String? subtitle;
  final Widget? icon;
  final AppTone? tone;
  final Widget child;
  final Widget? footer;
  final List<Widget>? headerActions;
  final double width;

  /// 打开抽屉；关闭时把结果回传给调用方。
  static Future<T?> show<T>(
    BuildContext context, {
    required String title,
    String? subtitle,
    Widget? icon,
    AppTone? tone,
    required Widget child,
    Widget? footer,
    List<Widget>? headerActions,
    double width = AppLayout.sheetWidth,
  }) {
    return Navigator.of(context, rootNavigator: true).push<T>(
      _SideSheetRoute<T>(
        builder: (BuildContext context) => NotemarkSideSheet(
          title: title,
          subtitle: subtitle,
          icon: icon,
          tone: tone,
          footer: footer,
          headerActions: headerActions,
          width: width,
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double maxWidth = constraints.maxWidth;
        final double sheetWidth =
            maxWidth < AppLayout.sheetMaxWidth + AppSpacing.xxl
            ? maxWidth
            : (width > AppLayout.sheetMaxWidth
                  ? AppLayout.sheetMaxWidth
                  : width);
        return Align(
          alignment: Alignment.centerRight,
          child: Material(
            color: scheme.surfaceContainerLowest,
            elevation: 0,
            child: Container(
              width: sheetWidth,
              height: double.infinity,
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLowest,
                border: Border(
                  left: BorderSide(
                    color: scheme.onSurface.withValues(
                      alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
                    ),
                  ),
                ),
                boxShadow: AppElevation.sheet,
              ),
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.xl,
                        AppSpacing.lg,
                        AppSpacing.md,
                        AppSpacing.md,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (icon != null) ...<Widget>[
                            NotemarkIconTile(
                              icon: icon!,
                              tone: tone ?? AppTone.gray,
                              size: 32,
                            ),
                            const SizedBox(width: AppSpacing.md),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(fontWeight: FontWeight.w600),
                                ),
                                if (subtitle != null) ...<Widget>[
                                  const SizedBox(height: 2),
                                  Text(
                                    subtitle!,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (headerActions != null)
                            ...headerActions!.expand(
                              (Widget action) => <Widget>[
                                const SizedBox(width: AppSpacing.xs),
                                action,
                              ],
                            ),
                          const SizedBox(width: AppSpacing.xs),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.of(context).maybePop(),
                            icon: const LucideIcon('x', size: 16),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: scheme.outlineVariant),
                    Expanded(child: child),
                    if (footer != null) ...<Widget>[
                      Divider(height: 1, color: scheme.outlineVariant),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.xl,
                          AppSpacing.md,
                          AppSpacing.xl,
                          AppSpacing.md,
                        ),
                        child: footer!,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SideSheetRoute<T> extends PopupRoute<T> {
  _SideSheetRoute({required this.builder});

  final WidgetBuilder builder;

  @override
  Color? get barrierColor => Colors.black.withValues(alpha: 0.24);

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭面板';

  @override
  Duration get transitionDuration => AppDuration.normal;

  @override
  Duration get reverseTransitionDuration => AppDuration.fast;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return builder(context);
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).chain(CurveTween(curve: AppDuration.easeEnter)).animate(animation),
      child: child,
    );
  }
}

/// 工作区背景：内容画布。
class NotemarkBlueprintBackdrop extends StatelessWidget {
  const NotemarkBlueprintBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(color: context.surfaces.canvas, child: child);
  }
}

/// 键帽提示：`Ctrl` + `S` 这类快捷键的可视化。
class NotemarkKbd extends StatelessWidget {
  const NotemarkKbd({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final NotemarkSurfaces surfaces = context.surfaces;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.xs),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(alpha: 0.08),
        ),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontFamily: NotemarkTheme.monoFont,
          fontFamilyFallback: NotemarkTheme.monoFallback,
          fontSize: AppTextSize.footnote,
          height: 1.5,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 数值文本：统一启用等宽数字。
///
/// KPI、计数、金额、百分比、时长与表格数字列都使用本组件，
/// 让数字在上下文中保持纵向对齐。
class NotemarkNumeric extends StatelessWidget {
  const NotemarkNumeric(
    this.text, {
    super.key,
    this.style,
    this.maxLines,
    this.overflow = TextOverflow.clip,
    this.textAlign,
  });

  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow overflow;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    final TextStyle base = style ?? DefaultTextStyle.of(context).style;
    return Text(
      text,
      maxLines: maxLines,
      overflow: overflow,
      textAlign: textAlign,
      style: base.copyWith(
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
  }
}

/// 快捷键焦点：让任意区域可以响应键盘。
///
/// 桌面端主要列表支持 `↑ ↓` 移动选中项、`Enter` 打开、`Delete` 删除。
class NotemarkKeyboardScope extends StatelessWidget {
  const NotemarkKeyboardScope({super.key, required this.child, this.onPressed});

  final Widget child;
  final ValueChanged<LogicalKeyboardKey>? onPressed;

  @override
  Widget build(BuildContext context) {
    if (onPressed == null) {
      return child;
    }
    return Focus(
      onKeyEvent: (FocusNode node, KeyEvent event) {
        if (event is! KeyDownEvent) {
          return KeyEventResult.ignored;
        }
        onPressed!(event.logicalKey);
        return KeyEventResult.handled;
      },
      child: child,
    );
  }
}
