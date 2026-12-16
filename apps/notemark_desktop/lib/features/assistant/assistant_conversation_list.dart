import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart'
    show ScrollDirection, ScrollCacheExtent, RenderSliver, RenderSliverList;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_message_view.dart';

/// 首次布局已经知道滚动范围，在绘制前应用阅读位置，避免露出会话开头。
class _ConversationController extends ScrollController {
  double? restoreTarget;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ConversationPosition(
    controller: this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    keepScrollOffset: false,
  );
}

class _ConversationPosition extends ScrollPositionWithSingleContext {
  _ConversationPosition({
    required this.controller,
    required super.physics,
    required super.context,
    required super.oldPosition,
    required super.keepScrollOffset,
  });

  final _ConversationController controller;
  int _corrections = 0;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = controller.restoreTarget;
    // 惰性列表在到达尾部后会修订总高度，给修订后的落点再做校准。
    if (target != null && maxScrollExtent.isFinite && _corrections < 3) {
      final offset = target.clamp(minScrollExtent, maxScrollExtent);
      if ((pixels - offset).abs() > 0.5) {
        _corrections++;
        correctPixels(offset);
        return false;
      }
    }
    _corrections = 0;
    controller.restoreTarget = null;
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  @override
  bool correctForNewDimensions(
    ScrollMetrics oldPosition,
    ScrollMetrics newPosition,
  ) {
    if (oldPosition.viewportDimension != newPosition.viewportDimension &&
        oldPosition.extentAfter <= 0.5 &&
        !isScrollingNotifier.value &&
        newPosition.maxScrollExtent.isFinite &&
        (pixels - newPosition.maxScrollExtent).abs() > 0.5) {
      correctPixels(newPosition.maxScrollExtent);
      return false;
    }
    return super.correctForNewDimensions(oldPosition, newPosition);
  }
}

/// 对话滚动列表的控制器：持有滚动跟随、实测高度台账与宽度锚点。
///
/// 主对话消息区与子代理只读详情共用同一套滚动行为：
///
/// - 运行中自动贴底，用户上翻超过 [leaveDistance] 后停止跟随；
/// - 条目高度按实测值累加成总高，滚动条长度在整段滚动中保持恒定；
/// - 宽度变化期间暂停贴底，停稳后按锚点恢复阅读位置；
/// - 外层持续滚动、停在内层详情才换层，避免一次滑动穿透两层。
///
/// 宿主通过 [AssistantConversationList] 渲染条目，通过 [AssistantConversationScroll]
/// 读取或恢复滚动状态（会话切换、关闭标签时写回记忆）。
class AssistantConversationScroll extends ChangeNotifier {
  AssistantConversationScroll({
    this.leaveDistance = 24,
    this.resizeSettle = const Duration(milliseconds: 140),
  });

  /// 退出自动跟随的阈值（逻辑像素）：离开底部超过该距离才算用户上翻。
  ///
  /// 流式追加与大段内容落库时列表高度估算会小幅回修，贴底状态的偏移量
  /// 因而向下抖动；用一个小阈值区分「用户上翻」与「高度回修」。
  final double leaveDistance;

  /// 宽度停稳的判定时长：连续变化时顺延，停稳后统一校准一次。
  final Duration resizeSettle;

  final _controller = _ConversationController();
  ScrollController get controller => _controller;

  /// 消息区跨层滚动的连续滑动协调：外层持续滚动、停在内层才换层。
  final AssistantScrollCoordination coordination =
      AssistantScrollCoordination();

  /// 条目已测量高度：滚动条总高用它累加，不再让框架按已构建子项均值外推。
  final NotemarkExtentLedger extents = NotemarkExtentLedger();

  /// 是否跟随底部的对外通知：滚动期间每帧变化，但不重建整页。
  final ValueNotifier<bool> followNotifier = ValueNotifier<bool>(true);

  bool _followBottom = true;
  bool _scrollToEndScheduled = false;
  int _generation = 0;
  bool _applyingScroll = false;
  bool _animating = false;
  bool _userScrolling = false;

  /// 消息区里正拿着一段选中的文字。
  ///
  /// 这时不自动跟随到底：内容继续长，脚下却把用户选中的那段滚出视野，等于
  /// 一边让人选一边把选区搬走。选区清空后恢复跟随。
  bool _holdingForSelection = false;

  bool get holdingForSelection => _holdingForSelection;
  double? _lastOffset;
  final Set<int> _pointers = <int>{};

  /// 列表当前可用宽度；宽度只由本面板决定，与整窗宽度无必然关系。
  double _viewportWidth = 0;

  /// 正在拖动调整宽度。期间暂停贴底，宽度停稳后统一校准。
  bool _resizing = false;
  Timer? _resizeSettleTimer;
  _Anchor? _resizeAnchor;
  final GlobalKey _historyKey = GlobalKey();

  /// 上一次构建的条目签名顺序：捕获/恢复锚点时核对列表是否仍是同一批。
  List<String> _lastItemKeys = const <String>[];

  /// 本次构建登记的条目顺序；宿主在构建时填入，供锚点换算使用。
  List<String> get itemKeys => _lastItemKeys;

  bool get followBottom => _followBottom;
  bool get resizing => _resizing;

  /// 只有用户回到实际底部才恢复跟随；内容高度变化本身不改变阅读意图。
  bool get atBottom =>
      controller.hasClients && controller.position.extentAfter <= 2;

  /// 是否已被用户带离底部：离开超过 [leaveDistance] 才算离开。
  bool get leftBottom =>
      controller.hasClients && controller.position.extentAfter > leaveDistance;

  /// 流尾作为独立 sliver 布局。即使用户在读历史，插入卡片后也有真实高度。
  final GlobalKey _streamKey = GlobalKey();

  double get dynamicExtent {
    final render = _streamKey.currentContext?.findRenderObject();
    return render is RenderSliver ? render.geometry?.scrollExtent ?? 0 : 0;
  }

  void attach() => controller.addListener(_onScrollChanged);

  @override
  void dispose() {
    _resizeSettleTimer?.cancel();
    controller.removeListener(_onScrollChanged);
    controller.dispose();
    followNotifier.dispose();
    super.dispose();
  }

  void resetExtents() {
    extents.clear();
    _lastItemKeys = const [];
    _resizeAnchor = null;
  }

  /// 同一批历史复用测量结果。换批判断只扫描一次，避免逐键在旧列表中查找。
  double commitItems(List<String> keys) {
    final previous = _lastItemKeys;
    if (listEquals(previous, keys)) return extents.estimatedTotalFor(previous);
    if (previous.isNotEmpty &&
        (keys.isEmpty ||
            (keys.first != previous.first &&
                !keys.any(previous.toSet().contains)))) {
      resetExtents();
    }
    _lastItemKeys = keys;
    return extents.estimatedTotalFor(keys);
  }

  void _onScrollChanged() {
    if (!controller.hasClients) return;
    final double offset = controller.offset;
    final double? previous = _lastOffset;
    _lastOffset = offset;
    if (!_applyingScroll && !_resizing && previous != null) {
      if (offset < previous - 0.5) {
        // 高度回修会让贴底的偏移量小幅回落，只有真正离开底部才停止跟随。
        if (leftBottom) setFollowBottom(false);
      } else if (offset > previous + 0.5 &&
          atBottom &&
          !_userScrolling &&
          _pointers.isEmpty) {
        setFollowBottom(true);
      }
    }
    onOffsetChanged?.call(offset, _followBottom);
  }

  /// 滚动位置变化的回调：宿主据此写回会话滚动记忆。
  void Function(double offset, bool followBottom)? onOffsetChanged;

  /// 作废已排队的贴底任务，用户操作之后旧帧不能再写滚动位置。
  void cancelScrollToEnd() {
    _generation++;
    _controller.restoreTarget = null;
    _scrollToEndScheduled = false;
    _animating = false;
  }

  /// 跟随状态只驱动浮动按钮，滚动期间不重建整页。
  void setFollowBottom(bool followBottom) {
    if (!followBottom) cancelScrollToEnd();
    if (_followBottom == followBottom) return;
    _followBottom = followBottom;
    followNotifier.value = followBottom;
  }

  void handlePointerDown(PointerDownEvent event) {
    _pointers.add(event.pointer);
    if (_animating && controller.hasClients) {
      _applyingScroll = true;
      try {
        controller.jumpTo(controller.offset);
      } finally {
        _applyingScroll = false;
      }
      setFollowBottom(false);
    }
    cancelScrollToEnd();
  }

  void handlePointerEnd(PointerEvent event) {
    _pointers.remove(event.pointer);
    if (_pointers.isNotEmpty || _userScrolling) return;
    if (atBottom) setFollowBottom(true);
    scrollToEnd();
  }

  void handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || event.scrollDelta.dy == 0) return;
    // 指针不在内层详情上时，这次滑动归外层；在内层上时内层已先行判定，
    // 这里读到的是同一次连续滑动，不会改写归属。
    coordination.noteSignal(hitInner: false, innerCanScroll: false);
    // 滚轮位移先于滚动位置到达：只在已经离开底部时立即停止跟随，
    // 底部附近的小幅滚动交给 [_onScrollChanged] 按阈值判断。
    if (leftBottom) setFollowBottom(false);
  }

  bool handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical ||
        _applyingScroll) {
      return false;
    }
    if (notification is UserScrollNotification) {
      _userScrolling = notification.direction != ScrollDirection.idle;
      if (_userScrolling) {
        if (leftBottom) setFollowBottom(false);
      } else if (_pointers.isEmpty && atBottom) {
        setFollowBottom(true);
        scrollToEnd();
      }
    } else if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _userScrolling = true;
      if (leftBottom) setFollowBottom(false);
    } else if (notification is ScrollEndNotification) {
      _userScrolling = false;
      if (_pointers.isEmpty && atBottom) {
        setFollowBottom(true);
        scrollToEnd();
      }
    }
    onOffsetChanged?.call(controller.offset, _followBottom);
    return false;
  }

  bool handleMetricsNotification(ScrollMetricsNotification notification) {
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }
    // 拖动调整宽度期间内容高度在连续变化：此时不追帧贴底、也不改写滚动位置，
    // 等宽度停稳后由 [_settleResize] 统一校准一次，避免每帧 jumpTo 造成正文抖动。
    if (_resizing) return false;
    scrollToEnd();
    return false;
  }

  /// 观测列表可用宽度：宽度变化即进入 resizing，停稳后统一校准。
  ///
  /// 用局部约束而不是 MediaQuery 全窗宽度：整窗变化不一定改变本面板宽度，
  /// 反之亦然。以本面板实际可用宽度为准，正文行宽只随本面板连续变化。
  void observeWidth(double width, {required VoidCallback onSettled}) {
    if (width <= 0 || width == _viewportWidth) return;
    final bool firstLayout = _viewportWidth == 0;
    _viewportWidth = width;
    if (firstLayout) return;
    // 此时子列表仍保留上一次布局的偏移，不需要从第一条消息起累加估值。
    if (!_resizing) {
      final history = _historyKey.currentContext?.findRenderObject();
      _resizeAnchor = history is _RenderHistory
          ? history.visibleAnchor()
          : null;
      _resizing = true;
    }
    _resizeSettleTimer?.cancel();
    _resizeSettleTimer = Timer(resizeSettle, () => _settleResize(onSettled));
  }

  /// 宽度停稳：结束 resizing，让宿主重建一次用新台账，然后恢复原阅读位置。
  ///
  /// 这是把「每帧抖动」收敛成「结束时一次校准」的关键：resize 过程只做布局，
  /// 不写滚动位置；停稳后贴底则贴底，否则按锚点回到原阅读处。
  void _settleResize(VoidCallback onSettled) {
    _resizing = false;
    onSettled();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_followBottom) {
        scrollToEnd(force: true);
      } else {
        _applyResizeAnchor();
      }
    });
  }

  /// 宽度停稳后只按仍在布局中的同一条消息校准，换批或移出缓存则沿用自然位置。
  void _applyResizeAnchor() {
    final anchor = _resizeAnchor;
    _resizeAnchor = null;
    if (anchor == null ||
        !controller.hasClients ||
        !identical(anchor.keys, _lastItemKeys)) {
      return;
    }
    final history = _historyKey.currentContext?.findRenderObject();
    if (history is! _RenderHistory) return;
    final start = history.itemStart(anchor.index);
    if (start == null) return;
    final acc = controller.offset - history.constraints.scrollOffset + start;
    final double max = controller.position.maxScrollExtent;
    final double target = (acc + anchor.offsetWithin).clamp(0.0, max);
    if ((target - controller.offset).abs() <= 0.5) return;
    _applyingScroll = true;
    try {
      controller.jumpTo(target);
    } finally {
      _applyingScroll = false;
    }
  }

  /// 恢复滚动位置：首次打开跳到最底部，再打开回到上次离开的偏移量。
  ///
  /// 记录越界（内容变短）时收敛到 maxScrollExtent，并按落点决定是否跟随最新。
  /// [stillCurrent] 在帧末回调里复核是否仍属于发起恢复的那一屏（会话已切换则作废）。
  void restorePosition({
    required double? offset,
    required bool followBottom,
    required bool Function() stillCurrent,
    required VoidCallback onApplied,
  }) {
    cancelScrollToEnd();
    _userScrolling = false;
    _lastOffset = null;
    _controller.restoreTarget = followBottom || offset == null
        ? double.infinity
        : offset;
    final int generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation == _generation) _controller.restoreTarget = null;
      if (!controller.hasClients ||
          generation != _generation ||
          !stillCurrent()) {
        return;
      }
      final double max = controller.position.maxScrollExtent;
      // 布局期 correctPixels 不派发滚动事件，首次用户上翻仍需要参照点。
      _lastOffset = controller.offset;
      if (offset == null || followBottom || offset >= max) {
        scrollToEnd(force: true);
        return;
      }
      final double target = offset.clamp(0.0, max);
      _applyingScroll = true;
      try {
        if ((target - controller.offset).abs() > 0.5) {
          controller.jumpTo(target);
        }
      } finally {
        _applyingScroll = false;
      }
      setFollowBottom(false);
      onApplied();
    });
  }

  /// 主动回到最新时平缓滚动；任何新的滚动操作都可中断这次过渡。
  ///
  /// 点击即进入自动跟随：滚动到位后新消息、流式追加与工具块高度变化都会
  /// 继续贴底，直到用户再次上滑离开底部（超过 [leaveDistance]）。
  void scrollToLatest(BuildContext context) {
    cancelScrollToEnd();
    setFollowBottom(true);
    // 过渡本身会改变偏移量，重置比较基线，避免被当成一次用户上翻。
    _lastOffset = controller.hasClients ? controller.offset : null;
    final Duration duration = AppMotion.of(context, AppDuration.normal);
    if (!controller.hasClients || duration == Duration.zero) {
      scrollToEnd();
      return;
    }
    final int generation = _generation;
    _animating = true;
    unawaited(
      controller
          .animateTo(
            controller.position.maxScrollExtent,
            duration: duration,
            curve: AppDuration.easeStandard,
          )
          .whenComplete(() {
            if (generation != _generation) return;
            _animating = false;
            // 过渡期间若被用户中途接手（版本号变化）就已在上面的分支退出，
            // 到这里说明仍是这次「回到最新」，重新确认跟随再贴底。
            setFollowBottom(true);
            scrollToEnd();
          }),
    );
  }

  /// 消息区选区变化：持有选区期间暂停自动跟随，清空后追平一次。
  void setSelectionActive(bool active) {
    if (_holdingForSelection == active) return;
    _holdingForSelection = active;
    if (!active) scrollToEnd();
  }

  /// 每帧合并一次贴底，布局尺寸改变后再校准；用户交互期间不写滚动位置。
  void scrollToEnd({bool force = false}) {
    if (force) setFollowBottom(true);
    if (!_followBottom ||
        _holdingForSelection ||
        _resizing ||
        _animating ||
        _userScrolling ||
        _pointers.isNotEmpty ||
        _scrollToEndScheduled) {
      return;
    }
    _scrollToEndScheduled = true;
    final int generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (generation != _generation) return;
      _scrollToEndScheduled = false;
      if (!controller.hasClients ||
          !_followBottom ||
          _userScrolling ||
          _pointers.isNotEmpty) {
        return;
      }
      final double max = controller.position.maxScrollExtent;
      if ((max - controller.offset).abs() <= 0.5) {
        onOffsetChanged?.call(controller.offset, _followBottom);
        return;
      }
      _applyingScroll = true;
      try {
        controller.jumpTo(max);
      } finally {
        _applyingScroll = false;
      }
      onOffsetChanged?.call(controller.offset, _followBottom);
      // 惰性列表的高度估算可能在新落点修正，下一帧只在仍有偏差时继续。
      scrollToEnd();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }
}

/// 宽度调整前后的滚动锚点：视口顶部落在第 [index] 条的条内 [offsetWithin] 处。
class _Anchor {
  const _Anchor({
    required this.index,
    required this.offsetWithin,
    required this.keys,
  });

  final int index;
  final double offsetWithin;
  final List<String> keys;
}

/// 一条对话条目的进场包装：新条目首次出现才播淡入与轻微上移。
///
/// 只做透明度与位移，不参与布局，因此不会改变列表高度、滚动位置与贴底判断；
/// 展开完成后自动停在终态，不留下常驻 ticker。
class AssistantItemEntrance extends StatefulWidget {
  const AssistantItemEntrance({
    super.key,
    required this.child,
    this.animate = true,
  });

  final Widget child;

  /// 是否播放进场过渡；历史与已展示条目直接以终态出现。
  final bool animate;

  @override
  State<AssistantItemEntrance> createState() => _AssistantItemEntranceState();
}

class _AssistantItemEntranceState extends State<AssistantItemEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: AppDuration.easeEnter,
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.012),
    end: Offset.zero,
  ).animate(_curve);
  bool _started = false;
  bool _animated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!widget.animate) return;
    final duration = AppMotion.of(context, AppDuration.normal);
    if (duration == Duration.zero) return;
    _animated = true;
    _controller.duration = duration;
    _controller.forward();
  }

  @override
  void dispose() {
    if (_animated) {
      _curve.dispose();
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => !_animated
      ? widget.child
      : FadeTransition(
          opacity: _curve,
          child: SlideTransition(position: _slide, child: widget.child),
        );
}

/// 与历史、页脚区分，保持同一轮的流式气泡状态。
class AssistantStreamItemKey extends ValueKey<Object> {
  const AssistantStreamItemKey(super.value);
}

/// 历史只测量本次布局的子项，不经逐项帧末回调重建整个消息区。
class _HistorySliver extends SliverList {
  const _HistorySliver({
    super.key,
    required super.delegate,
    required this.scroll,
  });
  final AssistantConversationScroll scroll;

  @override
  RenderSliverList createRenderObject(BuildContext context) => _RenderHistory(
    childManager: context as SliverMultiBoxAdaptorElement,
    scroll: scroll,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderHistory renderObject) {
    renderObject.bind(scroll);
  }
}

class _RenderHistory extends RenderSliverList {
  _RenderHistory({
    required super.childManager,
    required AssistantConversationScroll scroll,
  }) : _scroll = scroll,
       _keys = scroll.itemKeys;

  AssistantConversationScroll _scroll;
  List<String> _keys;
  double? _extent;
  double? _width;
  bool _reachedEnd = false;

  void bind(AssistantConversationScroll scroll) {
    if (identical(_scroll, scroll) && identical(_keys, scroll.itemKeys)) return;
    _scroll = scroll;
    _keys = scroll.itemKeys;
    _extent = null;
    _reachedEnd = false;
    markNeedsLayout();
  }

  _Anchor? visibleAnchor() {
    final offset = constraints.scrollOffset;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      final start = childScrollOffset(child)!;
      final height = _scroll.extents.extentOf(_keys[indexOf(child)]) ?? 0;
      if (start + height > offset) {
        return _Anchor(
          index: indexOf(child),
          offsetWithin: offset - start,
          keys: _keys,
        );
      }
    }
    if (_reachedEnd && _extent != null && offset >= _extent!) {
      return _Anchor(
        index: _keys.length,
        offsetWithin: offset - _extent!,
        keys: _keys,
      );
    }
    return null;
  }

  double? itemStart(int index) {
    if (index == _keys.length) return _extent;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      if (indexOf(child) == index) return childScrollOffset(child);
    }
    return null;
  }

  @override
  void performLayout() {
    super.performLayout();
    final current = geometry;
    final last = lastChild;
    if (current == null ||
        current.scrollOffsetCorrection != null ||
        last == null) {
      return;
    }
    if (_width != constraints.crossAxisExtent) {
      if (_width != null) _scroll.extents.clear();
      _width = constraints.crossAxisExtent;
      _extent = null;
      _reachedEnd = false;
    }
    final ledger = _scroll.extents;
    final sampling = ledger.baselineExtent == null;
    double delta = 0;
    for (
      RenderBox? child = firstChild;
      child != null;
      child = childAfter(child)
    ) {
      final key = _keys[indexOf(child)];
      final height = paintExtentOf(child);
      final before = ledger.extentOf(key);
      if (ledger.record(key, height) && before != null) {
        delta += height - before;
      }
    }
    // 到达末条后，真实底部优先于任何估算。回看历史时保留它，已知卡片的
    // 展开和收起只增减自身高度，不能随当前可见条目的平均高度改写整段范围。
    final bottom = childScrollOffset(last)! + paintExtentOf(last);
    if (indexOf(last) == _keys.length - 1) {
      _extent = bottom;
      _reachedEnd = true;
    } else {
      if (!_reachedEnd &&
          (_extent == null || sampling) &&
          ledger.baselineExtent != null) {
        _extent = ledger.estimatedTotalFor(_keys);
      } else if (_extent != null) {
        _extent = _extent! + delta;
      }
      _extent = math.max(bottom, _extent ?? current.scrollExtent);
    }
    final extent = _extent!;
    if (current.scrollExtent != extent) {
      geometry = current.copyWith(scrollExtent: extent, maxPaintExtent: extent);
    }
  }
}

/// 对话条目列表：按实测总高惰性构建，并接好滚动跟随所需的全部监听。
///
/// 主对话消息区与子代理只读详情共用：宿主只负责给出条目与签名，滚动行为、
/// 实测台账、进场与宽度锚点都由 [AssistantConversationScroll] 与本组件承担。
class AssistantConversationList extends StatelessWidget {
  const AssistantConversationList({
    super.key,
    required this.scroll,
    required this.items,
    this.padding = const EdgeInsets.fromLTRB(
      AppSpacing.xl,
      AppSpacing.md,
      AppSpacing.xl,
      AppContentFade.conversation,
    ),
  });

  final AssistantConversationScroll scroll;

  /// 历史条目使用字符串键，后面可附流式气泡和页脚。
  final List<Widget> items;

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final keys = <String>[];
    for (final item in items) {
      final key = item.key;
      if (key is! ValueKey<String> || key.value.isEmpty) break;
      keys.add(key.value);
    }
    scroll.commitItems(keys);
    // 滚动区底部留出与渐隐带等高的内边距：停在底部时最后一条正文完整可见，
    // 只有滚动途中的正文穿过渐隐带时变淡。
    return AssistantMessageScrollScope(
      controller: scroll.controller,
      coordination: scroll.coordination,
      child: Listener(
        onPointerDown: scroll.handlePointerDown,
        onPointerUp: scroll.handlePointerEnd,
        onPointerCancel: scroll.handlePointerEnd,
        onPointerSignal: scroll.handlePointerSignal,
        child: NotificationListener<ScrollNotification>(
          onNotification: scroll.handleScrollNotification,
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: scroll.handleMetricsNotification,
            child: NotemarkScrollbar(
              controller: scroll.controller,
              child: CustomScrollView(
                key: const ValueKey<String>('assistant-message-list'),
                controller: scroll.controller,
                // 预留足够的缓存高度：行高随窗口宽度连续变化时，避免可见区外刚
                // 回收的条目被反复重建、进而抬高实测总高估算。
                scrollCacheExtent: const ScrollCacheExtent.pixels(1600),
                slivers: <Widget>[
                  SliverPadding(
                    padding: padding,
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        if (keys.isNotEmpty)
                          _HistorySliver(
                            key: scroll._historyKey,
                            scroll: scroll,
                            delegate: SliverChildBuilderDelegate(
                              (context, index) => items[index],
                              childCount: keys.length,
                              addRepaintBoundaries: false,
                            ),
                          ),
                        for (final item in items.skip(keys.length))
                          SliverToBoxAdapter(
                            key: item.key is AssistantStreamItemKey
                                ? scroll._streamKey
                                : null,
                            child: item,
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 会话滚动位置记忆：记住上次停在的偏移量与是否跟随最新。
class AssistantConversationScrollState {
  const AssistantConversationScrollState({
    required this.offset,
    required this.followBottom,
  });

  /// 上次离开时的滚动偏移量。
  final double offset;

  /// 离开时是否停留在底部附近。
  final bool followBottom;
}

/// 进程内按空间与会话记住滚动位置，页面重建（关闭标签后重新打开）仍可恢复。
///
/// 键含空间 id，避免不同空间里同名会话互相串位；只有真正记录过位置的会话才
/// 算「已初始化」，首次打开时据此决定直接跳到最底部。
class AssistantConversationScrollMemory {
  /// 进程内单例：消息区在任何宿主里都读写同一份记忆。
  ///
  /// 主对话、子代理只读详情与团队会话面板共用它，位置记忆因此跨面板一致，
  /// 也不必要求每个宿主都处在同一个 ProviderScope 下。
  static final AssistantConversationScrollMemory instance =
      AssistantConversationScrollMemory();

  final Map<String, AssistantConversationScrollState> _states =
      <String, AssistantConversationScrollState>{};

  static String keyOf(String first, String second) => '$first::$second';

  AssistantConversationScrollState? read(
    String spaceId,
    String conversationId,
  ) => readKey(keyOf(spaceId, conversationId));

  /// 按完整键读取：键由调用方决定（主对话用空间 + 会话，只读详情用会话 + 运行）。
  AssistantConversationScrollState? readKey(String key) => _states[key];

  void write(
    String spaceId,
    String conversationId, {
    required double offset,
    required bool followBottom,
  }) => writeKey(
    keyOf(spaceId, conversationId),
    offset: offset,
    followBottom: followBottom,
  );

  /// 按完整键写入，语义与 [write] 一致。
  void writeKey(
    String key, {
    required double offset,
    required bool followBottom,
  }) {
    _states[key] = AssistantConversationScrollState(
      offset: offset < 0 ? 0 : offset,
      followBottom: followBottom,
    );
  }
}

/// 消息区位置记忆的键：主对话用会话本身，只读详情用具体运行。
///
/// 两种宿主都带空间 id 与 [scope]，同一份进程内记忆里既不会跨空间串位，
/// 也不会让不同运行互相覆盖。
String assistantTranscriptMemoryKey({
  required String? spaceId,
  required String? conversationId,
  String? scope,
}) {
  if (conversationId == null) return '';
  return AssistantConversationScrollMemory.keyOf(
    spaceId ?? '',
    scope == null || scope.isEmpty ? conversationId : '$conversationId::$scope',
  );
}

final Provider<AssistantConversationScrollMemory>
assistantConversationScrollMemoryProvider =
    Provider<AssistantConversationScrollMemory>(
      (Ref ref) => AssistantConversationScrollMemory.instance,
    );
