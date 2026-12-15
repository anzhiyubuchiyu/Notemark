import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'drag_isolation.dart';
import 'icons.dart';
import 'tokens.dart';

/// 交互统一动效组件。
///
/// 页面与浮层里重复出现的「切换内容」「展开收起」「状态图标」「按住反馈」
/// 都收敛到这里，避免各页面自己写毫秒数与曲线。所有组件都经过
/// [AppMotion]，系统开启「减少动态效果」时直达终态、不留过渡。

/// 内容交叉淡入：子件身份变化时，旧内容淡出、新内容淡入并轻微上移。
///
/// 子件需要带 `key`（或类型不同）才会触发切换；同类型内容变化时用
/// `KeyedSubtree(key: ValueKey(signature), child: ...)` 包一层即可。
/// 切换不改变布局占位，避免列表或面板在过渡中跳动。
class NotemarkFadeSwitcher extends StatelessWidget {
  const NotemarkFadeSwitcher({
    super.key,
    required this.child,
    this.duration = AppDuration.normal,
    this.slideOffset = 0.012,
    this.alignment = Alignment.topCenter,
  });

  /// 当前内容；身份变化时触发交叉淡入。
  final Widget child;

  /// 进入时长；退出时长约为其 65%。
  final Duration duration;

  /// 新内容进场时的纵向位移，以自身高度为比例。
  final double slideOffset;

  /// 新旧内容在过渡期内的对齐方式。
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return child;
    }
    final Duration enter = AppMotion.of(context, duration);
    return AnimatedSwitcher(
      duration: enter,
      reverseDuration: AppMotion.of(context, AppMotion.exitOf(duration)),
      switchInCurve: AppDuration.easeEnter,
      switchOutCurve: AppDuration.easeExit,
      layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) =>
          Stack(
            alignment: alignment,
            children: <Widget>[...previousChildren, ?currentChild],
          ),
      transitionBuilder: (Widget transitionChild, Animation<double> animation) {
        return FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: Offset(0, slideOffset),
              end: Offset.zero,
            ).animate(animation),
            child: transitionChild,
          ),
        );
      },
      child: child,
    );
  }
}

/// 可收起的伸展容器：横向或纵向在 0 与给定尺寸之间动画。
///
/// 内容按终态尺寸布局，过渡中只改变可视裁剪与透明度，不逐帧重排子件；
/// 收起后内容仍挂在树上（不重建、不丢状态），并暂停动画与焦点。
class NotemarkAnimatedExtent extends StatefulWidget {
  const NotemarkAnimatedExtent({
    super.key,
    required this.visible,
    required this.extent,
    required this.child,
    this.axis = Axis.horizontal,
    this.duration = AppDuration.slow,
    this.alignment = Alignment.topLeft,
  });

  final bool visible;

  /// 展开后的尺寸；收起时为 0。
  final double extent;

  final Widget child;
  final Axis axis;

  /// 展开时长；收起时长约为其 65%。
  final Duration duration;

  /// 子件在裁剪区内的对齐方式。
  final Alignment alignment;

  @override
  State<NotemarkAnimatedExtent> createState() => _NotemarkAnimatedExtentState();
}

class _NotemarkAnimatedExtentState extends State<NotemarkAnimatedExtent>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.visible ? 1 : 0,
  );

  /// 是否曾经展开过：首次收起时无需把内容挂到树上。
  late bool _mounted = widget.visible;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _controller.duration = Duration.zero;
      _controller.value = widget.visible ? 1 : 0;
    } else if (_controller.duration == Duration.zero) {
      _controller.duration = widget.duration;
    }
  }

  @override
  void didUpdateWidget(covariant NotemarkAnimatedExtent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = AppMotion.reduced(context)
          ? Duration.zero
          : widget.duration;
    }
    if (oldWidget.visible == widget.visible) {
      return;
    }
    if (AppMotion.reduced(context)) {
      _controller.value = widget.visible ? 1 : 0;
      return;
    }
    if (widget.visible) {
      _mounted = true;
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool expanded = widget.visible;
    final Widget? content = _mounted ? widget.child : null;
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) {
        final double t = _controller.value;
        final bool interactive = expanded || t > 0;
        final bool horizontal = widget.axis == Axis.horizontal;
        return SizedBox(
          width: horizontal ? widget.extent * t : null,
          height: horizontal ? null : widget.extent * t,
          child: child == null
              ? null
              : ClipRect(
                  child: OverflowBox(
                    alignment: widget.alignment,
                    minWidth: horizontal ? widget.extent : null,
                    maxWidth: horizontal ? widget.extent : null,
                    minHeight: horizontal ? null : widget.extent,
                    maxHeight: horizontal ? null : widget.extent,
                    child: TickerMode(
                      enabled: interactive,
                      child: IgnorePointer(
                        ignoring: !expanded,
                        child: ExcludeFocus(
                          excluding: !expanded,
                          child: Opacity(
                            opacity: Curves.easeOut.transform(t),
                            child: child,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        );
      },
      child: content,
    );
  }
}

/// 展开/收起：高度（或宽度）与透明度一起过渡，子件在收起后保持挂载。
class NotemarkAnimatedExpand extends StatefulWidget {
  const NotemarkAnimatedExpand({
    super.key,
    required this.expanded,
    required this.child,
    this.axis = Axis.vertical,
    this.duration = AppDuration.normal,
    this.fade = true,
  });

  final bool expanded;
  final Widget child;
  final Axis axis;
  final Duration duration;

  /// 是否同时淡入淡出；大块内容保持开启，纯占位可关掉。
  final bool fade;

  @override
  State<NotemarkAnimatedExpand> createState() => _NotemarkAnimatedExpandState();
}

class _NotemarkAnimatedExpandState extends State<NotemarkAnimatedExpand>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.expanded ? 1 : 0,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduced(context)) {
      _controller.duration = Duration.zero;
      _controller.value = widget.expanded ? 1 : 0;
    } else if (_controller.duration == Duration.zero) {
      _controller.duration = widget.duration;
    }
  }

  @override
  void didUpdateWidget(covariant NotemarkAnimatedExpand oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = AppMotion.reduced(context)
          ? Duration.zero
          : widget.duration;
    }
    if (oldWidget.expanded == widget.expanded) {
      return;
    }
    if (AppMotion.reduced(context)) {
      _controller.value = widget.expanded ? 1 : 0;
      return;
    }
    if (widget.expanded) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool horizontal = widget.axis == Axis.horizontal;
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? child) {
        final double progress = Curves.easeOut.transform(_controller.value);
        final Widget sized = ClipRect(
          child: Align(
            alignment: horizontal ? Alignment.centerLeft : Alignment.topCenter,
            widthFactor: horizontal ? progress : 1,
            heightFactor: horizontal ? 1 : progress,
            child: widget.fade
                ? Opacity(opacity: progress, child: child)
                : child,
          ),
        );
        return IgnorePointer(
          ignoring: !widget.expanded,
          child: ExcludeFocus(
            excluding: !widget.expanded,
            child: TickerMode(enabled: widget.expanded, child: sized),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// 可展开槽位：隐藏时卸载子件，出现时从 0 尺寸展开并淡入。
///
/// 与 [NotemarkAnimatedExpand] 的取舍：本组件不保留子件状态（隐藏即释放），
/// 适合查找栏、大纲、折叠设置段这类需要随开随建、关闭后不该继续占资源的面板；
/// 需要保留输入与滚动状态的区域用 [NotemarkAnimatedExpand]。
class NotemarkAnimatedRevealSlot extends StatelessWidget {
  const NotemarkAnimatedRevealSlot({
    super.key,
    required this.visible,
    required this.child,
    this.axis = Axis.vertical,
    this.duration = AppDuration.normal,
    this.alignment,
  });

  final bool visible;
  final Widget child;
  final Axis axis;
  final Duration duration;

  /// 展开时子件的对齐方式；省略时纵向取顶部、横向取左侧。
  final Alignment? alignment;

  @override
  Widget build(BuildContext context) {
    final Duration motion = AppMotion.of(context, duration);
    final Alignment resolved =
        alignment ??
        (axis == Axis.vertical ? Alignment.topCenter : Alignment.centerLeft);
    if (AppDuration.isZero(motion)) {
      // 零时长下 AnimatedSize 会在自身布局里重新标脏，直接摆放终态。
      return visible
          ? child
          : SizedBox(
              width: axis == Axis.horizontal ? 0 : null,
              height: axis == Axis.vertical ? 0 : null,
            );
    }
    return AnimatedSize(
      duration: motion,
      curve: AppDuration.easeStandard,
      alignment: resolved,
      child: visible
          ? _NotemarkRevealOnce(duration: motion, child: child)
          : SizedBox(
              width: axis == Axis.horizontal ? 0 : null,
              height: axis == Axis.vertical ? 0 : null,
            ),
    );
  }
}

/// 首次挂载时淡入一次；之后的尺寸变化由外层 [AnimatedSize] 负责。
class _NotemarkRevealOnce extends StatelessWidget {
  const _NotemarkRevealOnce({required this.duration, required this.child});

  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (AppDuration.isZero(duration)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: duration,
      curve: AppDuration.easeEnter,
      child: child,
      builder: (BuildContext context, double value, Widget? child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 4),
          child: child,
        ),
      ),
    );
  }
}

/// 状态图标切换：同尺寸的图标之间淡入淡出，可带一点旋转。
///
/// 典型用法是主题切换（太阳/月亮）、面板开关（收起/展开）、播放/暂停。
/// 尺寸由 [size] 固定，切换不改变布局。
class NotemarkIconSwap extends StatelessWidget {
  const NotemarkIconSwap({
    super.key,
    required this.name,
    this.size = 16,
    this.color,
    this.duration = AppDuration.fast,
    this.rotate = false,
  });

  /// 当前图标名；名称变化即触发切换。
  final String name;
  final double size;
  final Color? color;
  final Duration duration;

  /// 是否在切换时带一点旋转，用于方向或开关类图标。
  final bool rotate;

  @override
  Widget build(BuildContext context) {
    final Widget icon = LucideIcon(
      name,
      key: ValueKey<String>(name),
      size: size,
      color: color,
    );
    if (AppMotion.reduced(context) || AppDuration.isZero(duration)) {
      return icon;
    }
    return AnimatedSwitcher(
      duration: AppMotion.of(context, duration),
      reverseDuration: AppMotion.of(context, AppMotion.exitOf(duration)),
      switchInCurve: AppDuration.easeEnter,
      switchOutCurve: AppDuration.easeExit,
      layoutBuilder: (Widget? currentChild, List<Widget> previousChildren) =>
          Stack(
            alignment: Alignment.center,
            children: <Widget>[...previousChildren, ?currentChild],
          ),
      transitionBuilder: (Widget transitionChild, Animation<double> animation) {
        Widget result = FadeTransition(
          opacity: animation,
          child: transitionChild,
        );
        if (rotate) {
          result = RotationTransition(
            turns: Tween<double>(begin: -0.08, end: 0).animate(animation),
            child: result,
          );
        }
        return result;
      },
      child: icon,
    );
  }
}

/// 展开箭头：指向右的图标在展开时旋转 90° 指向下。
class NotemarkChevron extends StatelessWidget {
  const NotemarkChevron({
    super.key,
    required this.expanded,
    this.size = 16,
    this.color,
    this.duration = AppDuration.fast,
  });

  final bool expanded;
  final double size;
  final Color? color;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final Widget icon = LucideIcon('chevron-right', size: size, color: color);
    if (AppMotion.reduced(context)) {
      return Transform.rotate(
        angle: expanded ? 1.5707963267948966 : 0,
        child: icon,
      );
    }
    return AnimatedRotation(
      turns: expanded ? 0.25 : 0,
      duration: AppMotion.of(context, duration),
      curve: AppDuration.easeStandard,
      child: icon,
    );
  }
}

/// 指针交互状态：0 表示未激活、1 表示完全激活，过渡由组件自己插值。
@immutable
class NotemarkInteractionState {
  const NotemarkInteractionState({
    required this.hover,
    required this.press,
    this.focused = false,
  });

  /// 悬停进度。
  final double hover;

  /// 按住进度。
  final double press;

  /// 键盘焦点是否落在该区域；调用方据此绘制焦点环。
  final bool focused;

  /// 是否处于任一激活状态。
  bool get active => hover > 0 || press > 0;
}

typedef NotemarkInteractionBuilder =
    Widget Function(BuildContext context, NotemarkInteractionState state);

/// 自绘交互区：把悬停与按住翻译成 0→1 的过渡值，供底色、描边、缩放插值。
///
/// 拖拽期间遵循 [NotemarkHoverRegion] 的抑制规则：悬停立即回落，
/// 按住状态在指针抬起或取消时释放。键盘焦点与 Enter/Space 激活同样生效，
/// 自定义行不会因为自绘而丢掉键盘可达性。
class NotemarkInteractive extends StatefulWidget {
  const NotemarkInteractive({
    super.key,
    required this.builder,
    this.onTap,
    this.onSecondaryTapDown,
    this.onTertiaryTapUp,
    this.cursor = SystemMouseCursors.click,
    this.enabled = true,
    this.hoverDuration = AppDuration.fast,
    this.pressDuration = AppDuration.fast,
  });

  final NotemarkInteractionBuilder builder;
  final VoidCallback? onTap;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;
  final ValueChanged<TapUpDetails>? onTertiaryTapUp;
  final MouseCursor cursor;
  final bool enabled;
  final Duration hoverDuration;
  final Duration pressDuration;

  @override
  State<NotemarkInteractive> createState() => _NotemarkInteractiveState();
}

class _NotemarkInteractiveState extends State<NotemarkInteractive>
    with TickerProviderStateMixin {
  late final AnimationController _hover = AnimationController(
    vsync: this,
    duration: widget.hoverDuration,
  );
  late final AnimationController _press = AnimationController(
    vsync: this,
    duration: widget.pressDuration,
  );
  late final Listenable _progress = Listenable.merge(<Listenable>[
    _hover,
    _press,
  ]);
  bool _focused = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bool reduced = AppMotion.reduced(context);
    _hover.duration = reduced ? Duration.zero : widget.hoverDuration;
    _press.duration = reduced ? Duration.zero : widget.pressDuration;
  }

  @override
  void didUpdateWidget(covariant NotemarkInteractive oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool reduced = AppMotion.reduced(context);
    _hover.duration = reduced ? Duration.zero : widget.hoverDuration;
    _press.duration = reduced ? Duration.zero : widget.pressDuration;
    if (!widget.enabled) {
      _press.value = 0;
    }
  }

  @override
  void dispose() {
    _hover.dispose();
    _press.dispose();
    super.dispose();
  }

  void _setHovered(bool value) {
    if (!widget.enabled) {
      return;
    }
    if (value) {
      _hover.forward();
    } else {
      _hover.reverse();
      _press.reverse();
    }
  }

  void _setPressed(bool value) {
    if (!widget.enabled) {
      return;
    }
    if (value) {
      _press.forward();
    } else {
      _press.reverse();
    }
  }

  void _setFocused(bool value) {
    if (_focused == value) {
      return;
    }
    setState(() => _focused = value);
  }

  void _activate() => widget.onTap?.call();

  @override
  Widget build(BuildContext context) {
    return FocusableActionDetector(
      enabled: widget.enabled,
      onShowFocusHighlight: _setFocused,
      actions: widget.onTap == null
          ? null
          : <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (ActivateIntent intent) {
                  _activate();
                  return null;
                },
              ),
            },
      shortcuts: widget.onTap == null
          ? null
          : const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            },
      child: NotemarkHoverRegion(
        cursor: widget.enabled ? widget.cursor : MouseCursor.defer,
        onEnter: (_) => _setHovered(true),
        onExit: (_) => _setHovered(false),
        child: Listener(
          onPointerDown: widget.enabled ? (_) => _setPressed(true) : null,
          onPointerUp: widget.enabled ? (_) => _setPressed(false) : null,
          onPointerCancel: widget.enabled ? (_) => _setPressed(false) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.enabled ? widget.onTap : null,
            onSecondaryTapDown: widget.onSecondaryTapDown,
            onTertiaryTapUp: widget.onTertiaryTapUp,
            child: AnimatedBuilder(
              animation: _progress,
              builder: (BuildContext context, Widget? child) => widget.builder(
                context,
                NotemarkInteractionState(
                  hover: _hover.value,
                  press: _press.value,
                  focused: _focused,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 按住缩放：按钮与图标块按下时轻微收缩，给出直接的触感反馈。
class NotemarkPressScale extends StatelessWidget {
  const NotemarkPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.onSecondaryTapDown,
    this.cursor = SystemMouseCursors.click,
    this.enabled = true,
    this.scale = 0.96,
  });

  final Widget child;
  final VoidCallback? onTap;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;
  final MouseCursor cursor;
  final bool enabled;

  /// 按下时的缩放比例。
  final double scale;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduced(context)) {
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? onTap : null,
        onSecondaryTapDown: onSecondaryTapDown,
        child: NotemarkHoverRegion(
          cursor: enabled ? cursor : MouseCursor.defer,
          child: child,
        ),
      );
    }
    return NotemarkInteractive(
      onTap: onTap,
      onSecondaryTapDown: onSecondaryTapDown,
      cursor: cursor,
      enabled: enabled,
      builder: (BuildContext context, NotemarkInteractionState state) {
        return Transform.scale(
          scale: 1 - (1 - scale) * state.press,
          child: child,
        );
      },
    );
  }
}

/// 打开应用内对话框：淡入 + 轻微缩放与上浮，退场约为进场 65%。
///
/// 与 `showDialog` 参数兼容，返回结果与关闭方式一致；主题通过
/// [InheritedTheme.capture] 带到根导航器，浮层与调用处保持同一套主题。
Future<T?> showNotemarkDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  bool fullscreenDialog = false,
  bool? requestFocus,
}) {
  final NavigatorState navigator = Navigator.of(
    context,
    rootNavigator: useRootNavigator,
  );
  final CapturedThemes themes = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  );
  // 遮罩色按与 showDialog 相同的顺序解析：调用方 → 对话框主题 → 默认半透明黑。
  final DialogThemeData dialogTheme = DialogTheme.of(context);
  final ThemeData theme = Theme.of(context);
  return navigator.push<T>(
    NotemarkDialogRoute<T>(
      context: context,
      builder: builder,
      themes: themes,
      barrierDismissible: barrierDismissible,
      barrierColor:
          barrierColor ??
          dialogTheme.barrierColor ??
          theme.dialogTheme.barrierColor ??
          Colors.black54,
      barrierLabel: barrierLabel,
      useSafeArea: useSafeArea,
      settings: routeSettings,
      fullscreenDialog: fullscreenDialog,
      requestFocus: requestFocus,
    ),
  );
}

/// 对话框路由：保留 Material 对话框的遮罩、焦点与安全区行为，只替换过渡。
class NotemarkDialogRoute<T> extends DialogRoute<T> {
  NotemarkDialogRoute({
    required super.context,
    required super.builder,
    super.themes,
    super.barrierColor,
    super.barrierDismissible,
    super.barrierLabel,
    super.useSafeArea,
    super.settings,
    super.requestFocus,
    super.fullscreenDialog,
  });

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (AppMotion.reduced(context)) {
      return child;
    }
    return _NotemarkDialogTransition(animation: animation, child: child);
  }
}

class _NotemarkDialogTransition extends StatefulWidget {
  const _NotemarkDialogTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_NotemarkDialogTransition> createState() =>
      _NotemarkDialogTransitionState();
}

class _NotemarkDialogTransitionState extends State<_NotemarkDialogTransition> {
  late CurvedAnimation _curve = _createCurve();

  CurvedAnimation _createCurve() => CurvedAnimation(
    parent: widget.animation,
    curve: AppDuration.easeEnter,
    reverseCurve: AppDuration.easeExit,
  );

  @override
  void didUpdateWidget(covariant _NotemarkDialogTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curve.dispose();
      _curve = _createCurve();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(_curve),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.97, end: 1).animate(_curve),
          child: widget.child,
        ),
      ),
    );
  }
}
