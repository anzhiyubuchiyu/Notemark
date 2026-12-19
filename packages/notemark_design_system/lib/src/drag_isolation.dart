import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show
        PointerEnterEventListener,
        PointerExitEventListener,
        PointerHoverEventListener;

/// 拖拽会话：拖动期间屏蔽全应用的悬停反馈。
///
/// Flutter 在按住指针移动时仍会重新命中并派发悬停事件——`RendererBinding`
/// 对 `PointerMoveEvent` 特意跳过命中缓存、重新执行命中测试（框架源码
/// `dispatchEvent` 的注释写明是为了「更新 hovering events」）。于是拖动滚动条
/// 拇指、分栏手柄、标签、滑杆或按住拖选正文时，指针划过的每个 `MouseRegion`、
/// `InkWell` 悬停高亮与悬停光标都会跟着变，像拖着一条线在捅沿途控件。
///
/// 指针一按下就进入抑制态：拖选、拖滚动条、拖标签都从按下那一刻开始，拖选
/// 开始后鼠标划过的位置不应再触发任何悬停反馈（onEnter / onHover / 悬停底色）。
/// 只按下未拖动时只收起提示，悬停高亮在松手后恢复；操作入口不会在按下瞬间
/// 被收起，抬手点击仍然命中。
///
/// 抑制由 [notemarkHoverFreeTheme] 完成：抑制期间用一份把悬停反馈全部压成
/// 静止态的主题数据重建子树，框架控件、自绘控件与提示一起失效；悬停区
/// （[NotemarkHoverRegion]）同时按会话标记兜底。
abstract final class NotemarkDragSession {
  /// 按住的指针数。
  static int _held = 0;

  /// 显式拖拽数。
  static int _drags = 0;

  /// 按住期间指针是否已经移动超过判定阈值。
  static bool _moved = false;

  static final List<VoidCallback> _listeners = <VoidCallback>[];

  /// 当前是否有指针按着（单击也算）。
  static bool get isDragging => _held > 0 || _drags > 0;

  /// 当前是否处于需要屏蔽悬停的拖动状态。
  ///
  /// 指针一按下就算：拖选、拖滚动条、拖标签都从按下那一刻开始，拖选开始后
  /// 鼠标划过的位置不应再触发任何悬停反馈（onEnter / onHover / 悬停底色）。
  /// 只按下未拖动时收起悬停提示，悬停高亮在松手后恢复。
  static bool get isSuppressing => _held > 0 || _drags > 0;

  /// 监听会话状态变化；返回取消订阅的闭包。
  ///
  /// 按下、移动进入抑制、显式拖拽开始/结束与抬起都会通知。
  static VoidCallback addListener(VoidCallback listener) {
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  /// 指针按下：开始按住会话。
  static void beginPress() => _change(() {
        if (_held == 0) _moved = false;
        _held++;
      });

  /// 指针抬起或取消：结束按住会话。
  ///
  /// 最后一个指针抬起时连同显式拖拽计数一起清零——没有指针按着，拖动不可能继续，
  /// 这样某个拖拽源漏写 [endDrag] 也不会让悬停永久失效。
  static void endPress() => _change(() {
        if (_held > 0) _held--;
        if (_held == 0) {
          _drags = 0;
          _moved = false;
        }
      });

  /// 按住期间指针移动超过阈值：进入悬停抑制。
  static void markPointerMoved() => _change(() {
        _moved = true;
      });

  /// 显式拖拽开始；与 [endDrag] 成对调用，支持嵌套。
  static void beginDrag() => _change(() {
        _drags++;
      });

  /// 显式拖拽结束；多余的调用不会把计数减到负值。
  static void endDrag() => _change(() {
        if (_drags > 0) _drags--;
      });

  /// 无条件结束全部会话，供异常路径兜底。
  static void reset() => _change(() {
        _held = 0;
        _drags = 0;
        _moved = false;
      });

  /// 修改状态并在是否抑制/是否按住发生变化时通知监听者。
  static void _change(VoidCallback mutate) {
    final bool wasDragging = isDragging;
    final bool wasSuppressing = isSuppressing;
    mutate();
    if (wasDragging != isDragging || wasSuppressing != isSuppressing) {
      _notify();
    }
  }

  static void _notify() {
    for (final VoidCallback listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }
}

/// 拖拽期间应使用的悬停色。
///
/// 显式传给 [InkWell.hoverColor] 的颜色优先于 [ThemeData.hoverColor]，
/// [notemarkHoverFreeTheme] 对它们无效；按住拖动滚动条、分隔条或标签时这些
/// 控件仍会闪出悬停底色。显式悬停色统一过这一层：拖动中返回透明。
///
/// 必须在 `build` 里调用而不是缓存到字段：抑制开始与结束时启用抑制装的子树
/// 会重建，颜色随之重新求值。
Color notemarkHoverColor(Color color) =>
    NotemarkDragSession.isSuppressing ? Colors.transparent : color;

/// 把一个状态属性包成「忽略 hovered」：解析时先摘掉 hovered，于是属性里所有
/// hovered 分支都不命中，回落到静止态。
///
/// 这样不误伤 pressed / focused / selected / disabled 等状态：按住、键盘聚焦、
/// 选中态的视觉反馈照常保留，只是「鼠标悬停」这一路被拿掉。
WidgetStateProperty<T?> _noHover<T extends Object>(
  WidgetStateProperty<T?>? source,
) => WidgetStateProperty.resolveWith<T?>((Set<WidgetState> states) {
      final Set<WidgetState> withoutHover = states
          .where((WidgetState state) => state != WidgetState.hovered)
          .toSet();
      return source?.resolve(withoutHover);
    });

/// 把一套按钮样式的悬停底色与悬停描边压掉。
///
/// Material 3 下按钮的悬停反馈不走 [ThemeData.hoverColor]，而是各自
/// [ButtonStyle] 的 overlayColor / backgroundColor / side 中的 hovered 分支；
/// 只覆盖 hoverColor 挡不住它们，拖选文本划过按钮仍会亮起。
ButtonStyle _noHoverButtonStyle(ButtonStyle? style) {
  if (style == null) return const ButtonStyle();
  return style.copyWith(
    backgroundColor: _noHover<Color>(style.backgroundColor),
    overlayColor: _noHover<Color>(style.overlayColor),
    side: _noHover<BorderSide>(style.side),
  );
}

/// 拖动期间使用的主题：把所有由 hovered 驱动的反馈压成静止态。
///
/// - [ThemeData.hoverColor] 覆盖为透明，管住裸 [InkWell] 与 [MouseRegion]；
/// - 各按钮主题的 hovered 状态色摘掉，管住 Material 3 按钮；
/// - 提示等待时长拉长并收起已弹出的提示，管住框架 [Tooltip]。
///
/// 只切主题数据、不改组件树：正在进行的拖动手势不会被重建打断。
ThemeData notemarkHoverFreeTheme(ThemeData theme) => theme.copyWith(
      hoverColor: Colors.transparent,
      tooltipTheme: theme.tooltipTheme.copyWith(
        waitDuration: _dragTooltipDelay,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: _noHoverButtonStyle(theme.filledButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: _noHoverButtonStyle(theme.outlinedButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: _noHoverButtonStyle(theme.textButtonTheme.style),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: _noHoverButtonStyle(theme.iconButtonTheme.style),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: _noHoverButtonStyle(theme.segmentedButtonTheme.style),
      ),
    );

/// 拖拽期间提示的等待时长：足够长，拖拽不可能持续这么久。
const Duration _dragTooltipDelay = Duration(days: 1);

/// 指针会话域：把指针按住、移动与拖拽翻译成会话状态。
///
/// 放在应用根即可覆盖所有页面、对话框与浮层。除了维护会话状态，它在拖动期间
/// 做三件事：
/// - 用 [notemarkHoverFreeTheme] 包一层主题：显式悬停色之外的框架悬停反馈
///   （裸 [InkWell]、[IconButton] 等）随主题值失效；
/// - 把提示的等待时长拉到拖拽不可能持续完的长度：框架的 [Tooltip] 自带鼠标
///   区域、不经过 [NotemarkHoverRegion]，否则按住拖动划过的按钮会弹出提示框；
///   这里只改主题值而不增删控件，子树不会在拖拽中途被重建（重建会卸载正在
///   手势中的控件，抬手时点击落空）；
/// - 主动收起已经弹出或正在计时的提示，不漏掉按下前刚进入的目标。
///
/// 主题只切换数据，内容子树与手势链保持不变。应用根的主题过渡层会在这层
/// 之外再套一次 [Theme]，由 `NotemarkRootScope` 让主题过渡层同样应用
/// [notemarkHoverFreeTheme]，避免内层主题把这里的抑制整棵盖掉。
class NotemarkDragScope extends StatefulWidget {
  const NotemarkDragScope({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkDragScope> createState() => _NotemarkDragScopeState();
}

class _NotemarkDragScopeState extends State<NotemarkDragScope> {
  /// 每个按下指针的起点：移动超过判定阈值后按显式拖拽计入会话。
  final Map<int, Offset> _downPositions = <int, Offset>{};
  late final VoidCallback _unsubscribe;
  bool _suppressing = false;

  /// 移动超过这个距离后进入显式拖拽态（与按下时即进入的抑制态叠加）。
  static const double _movedThreshold = 3;

  @override
  void initState() {
    super.initState();
    _suppressing = NotemarkDragSession.isSuppressing;
    _unsubscribe = NotemarkDragSession.addListener(_onSessionChanged);
  }

  @override
  void dispose() {
    _unsubscribe();
    for (final int _ in _downPositions.keys.toList()) {
      NotemarkDragSession.endPress();
    }
    _downPositions.clear();
    super.dispose();
  }

  void _onSessionChanged() {
    if (!mounted) return;
    final bool suppressing = NotemarkDragSession.isSuppressing;
    if (suppressing == _suppressing) return;
    _suppressing = suppressing;
    // 进入抑制时收起已弹出的提示：按下前刚悬停到控件上时它已在计时或已显示。
    if (suppressing) RawTooltip.dismissAllToolTips();
    setState(() {});
  }

  void _down(PointerDownEvent event) {
    _downPositions[event.pointer] = event.position;
    NotemarkDragSession.beginPress();
  }

  void _move(PointerMoveEvent event) {
    final Offset? start = _downPositions[event.pointer];
    if (start == null) return;
    if ((event.position - start).distance < _movedThreshold) return;
    NotemarkDragSession.markPointerMoved();
  }

  void _up(PointerEvent event) {
    if (_downPositions.remove(event.pointer) != null) {
      NotemarkDragSession.endPress();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // 始终套一层 Theme，只切换数据：中途插入或移除包装层会重建子树，
    // 正在进行的拖动手势会因此被中断。
    return Theme(
      data: _suppressing ? notemarkHoverFreeTheme(theme) : theme,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: widget.child,
      ),
    );
  }
}

/// 悬停反馈区：拖动期间不派发进入/离开/移动，光标回落到默认。
///
/// 替代直接使用 [MouseRegion]；不涉及拖拽的普通悬停行为完全一致。
class NotemarkHoverRegion extends StatefulWidget {
  const NotemarkHoverRegion({
    super.key,
    required this.child,
    this.cursor = MouseCursor.defer,
    this.opaque = true,
    this.onEnter,
    this.onExit,
    this.onHover,
  });

  final Widget child;
  final MouseCursor cursor;
  final bool opaque;
  final PointerEnterEventListener? onEnter;
  final PointerExitEventListener? onExit;
  final PointerHoverEventListener? onHover;
  @override
  State<NotemarkHoverRegion> createState() => _NotemarkHoverRegionState();
}

class _NotemarkHoverRegionState extends State<NotemarkHoverRegion> {
  late final VoidCallback _unsubscribe;

  /// 指针当前是否停在本区域内（按指针事件维护，与是否派发回调无关）。
  bool _inside = false;

  /// 调用方当前是否处于本区域派发出去的悬停态。
  bool _highlighted = false;

  /// 上一次构建时的抑制状态，只在翻转时重建。
  bool _suppressing = false;

  @override
  void initState() {
    super.initState();
    _suppressing = NotemarkDragSession.isSuppressing;
    _unsubscribe = NotemarkDragSession.addListener(_onSessionChanged);
  }

  @override
  void dispose() {
    _unsubscribe();
    super.dispose();
  }

  /// 抑制结束时若指针已经离开本区域，补一次离开，收起被抑制掉的高亮。
  ///
  /// 按下开始抑制时指针仍停在本区域内，不能把「按下」伪造成「离开」：
  /// 那会在按下的瞬间收起悬停才出现的操作入口，抬手时点击落空。
  /// 拖动期间划过的其他区域由主题抑制负责；指针确实离开的情况记在
  /// [_inside] 上，等松手后在这里补发一次离开。
  void _onSessionChanged() {
    if (!mounted) return;
    final bool suppressing = NotemarkDragSession.isSuppressing;
    if (suppressing == _suppressing) return;
    _suppressing = suppressing;
    if (!suppressing) {
      if (!_inside && _highlighted) {
        _highlighted = false;
        widget.onExit?.call(const PointerExitEvent());
      } else if (_inside && !_highlighted) {
        // 指针是在拖拽期间进入本区域的：进入事件被抑制，悬停态没有点亮。
        // 松手时指针仍停在这里，需要补发一次进入，否则要等指针移出再移回
        // 才会重新出现悬停反馈（标签图标会停在未悬停的灰色）。
        _highlighted = true;
        widget.onEnter?.call(const PointerEnterEvent());
      }
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // 直接读会话状态而不是只看 _suppressing：抑制可能是本帧刚开始的（移动
    // 事件在限位回调里同步发生），此处立即生效才盖得住同一帧后续的悬停派发。
    final bool suppressing = NotemarkDragSession.isSuppressing;
    return MouseRegion(
      cursor: suppressing ? MouseCursor.defer : widget.cursor,
      opaque: widget.opaque,
      onEnter: (PointerEnterEvent event) {
        _inside = true;
        if (suppressing) return;
        _highlighted = true;
        widget.onEnter?.call(event);
      },
      onExit: (PointerExitEvent event) {
        _inside = false;
        if (suppressing) return;
        _highlighted = false;
        widget.onExit?.call(event);
      },
      onHover: (PointerHoverEvent event) {
        if (suppressing) return;
        widget.onHover?.call(event);
      },
      child: widget.child,
    );
  }
}

/// 拖拽判定区：区域内按下后一旦移动就按显式拖拽计入会话。
///
/// 用于拖动行为由框架内部识别器处理、没有对外回调的区域——典型是 [Scrollbar]
/// 的拇指拖动。按下本身已由 [NotemarkDragScope] 计入按住会话，这里补的是
/// 「确实在拖」的显式计数，让拖拽源的开始/结束可嵌套、可单独统计。
class NotemarkDragSensor extends StatefulWidget {
  const NotemarkDragSensor({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkDragSensor> createState() => _NotemarkDragSensorState();
}

class _NotemarkDragSensorState extends State<NotemarkDragSensor> {
  bool _pressed = false;
  bool _dragging = false;

  void _down(PointerDownEvent event) => _pressed = true;

  void _move(PointerMoveEvent event) {
    if (!_pressed || _dragging) return;
    _dragging = true;
    NotemarkDragSession.beginDrag();
  }

  void _finish(PointerEvent event) {
    _pressed = false;
    if (!_dragging) return;
    _dragging = false;
    NotemarkDragSession.endDrag();
  }

  @override
  void dispose() {
    if (_dragging) NotemarkDragSession.endDrag();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _finish,
      onPointerCancel: _finish,
      child: widget.child,
    );
  }
}