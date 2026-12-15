import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show ScrollDirection, ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_message_view.dart';

/// 对话滚动列表的控制器：持有滚动跟随、实测高度台账与宽度锚点。
///
/// 主对话消息区与子代理只读详情共用同一套滚动行为：
///
/// - 运行中自动贴底，用户上翻超过 [leaveDistance] 后停止跟随；
/// - 条目高度按实测值累加成总高，滚动条长度在整段滚动中保持恒定；
/// - 宽度变化期间冻结贴底与台账重建，停稳后按锚点恢复阅读位置；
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

  final ScrollController controller = ScrollController();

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

  /// 高度台账有变化，下一次构建时据此刷新列表的总高。
  bool _ledgerDirty = false;

  /// 因总高变化重建列表的次数；长对话滚动期间它必须基本不动。
  ///
  /// 滚动中新条目陆续被实测，但它们的估算值本来就是本批基线，总高不会因此变化；
  /// 若每次实测都重建整页，滚动就变成每帧重排。
  int get ledgerRebuilds => _ledgerRebuilds;
  int _ledgerRebuilds = 0;

  /// 记一次「总高变化触发列表重建」。
  void noteLedgerRebuild() => _ledgerRebuilds++;

  /// 列表当前可用宽度；宽度只由本面板决定，与整窗宽度无必然关系。
  double _viewportWidth = 0;

  /// 正在拖动调整宽度。期间冻结贴底与台账重建，宽度停稳后统一校准。
  bool _resizing = false;
  Timer? _resizeSettleTimer;
  _Anchor? _resizeAnchor;
  _Anchor? _lastStableAnchor;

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

  void attach() => controller.addListener(_onScrollChanged);

  @override
  void dispose() {
    _resizeSettleTimer?.cancel();
    controller.removeListener(_onScrollChanged);
    controller.dispose();
    followNotifier.dispose();
    super.dispose();
  }

  /// 记下一条已完成布局的条目高度；返回是否需要重建列表的总高。
  ///
  /// 只有总高确实变化才重建：滚动中新条目陆续被实测，它们的估算值本来就是本批
  /// 冻结的补齐基线，换成实测值往往分毫不动；此时若每帧重建，长对话滚动期间会
  /// 反复重排整页。已测条目的高度再次变化才真正改变总高，必须重建。
  bool recordExtent(String key, double extent) {
    final bool known = extents.extentOf(key) != null;
    if (!extents.record(key, extent)) return false;
    // 宽度调整期间只累积实测值，停稳后由宿主统一重建一次。
    if (_resizing || known) {
      _ledgerDirty = true;
      return true;
    }
    // 基线冻结前估算总高只能随实测累积，这一阶段需要重建。
    if (extents.baselineExtent == null) {
      _ledgerDirty = true;
      return true;
    }
    return false;
  }

  /// 丢弃全部实测高度：换了一屏内容后，旧条目的测量值不再适用。
  ///
  /// 条目键按内容身份生成，两屏之间可能重复（例如同为 `turn:1000` 的新一轮），
  /// 残留值会让总高把这一屏的条目按上一屏的高度算，因此整份丢弃。
  void resetExtents() {
    extents.clear();
    _ledgerDirty = true;
  }

  /// 登记本次构建的条目顺序，并取出整批条目的估算总高。
  ///
  /// 调用方在构建列表时调用：它同时刷新锚点缓存与「台账有新增值」的重建信号。
  /// 总高按整批条目给出（未测条目用本批冻结的补齐基线），因此滚动中新条目被
  /// 实测只替换自身那一份估值，总高不随滚动位置增长。
  double commitItems(List<String> keys) {
    final List<String> previous = _lastItemKeys;
    if (previous.isNotEmpty &&
        keys.isNotEmpty &&
        !keys.any((String key) => previous.contains(key))) {
      // 整批换成另一批条目（同一会话里内容被整段替换、或从别处切回同一份滚动
      // 状态）：旧实测与冻结基线不再代表这一屏。沿用它们会把这一屏的总高按
      // 上一批条目的高度补齐，滚动范围远超真实内容，滚到底时尾部留下一大片
      // 空白。
      extents.clear();
    }
    _lastItemKeys = keys;
    if (!_resizing) _lastStableAnchor = _captureAnchor();
    return extents.estimatedTotalFor(keys);
  }

  /// 单条条目的估算高度：与列表总高同一口径（基线内条目按实测，其余按基线均高）。
  ///
  /// 锚点按条目顺序逐条累加，单条口径必须与 [commitItems] 的总高一致，否则累加
  /// 结果与实际总高对不上，恢复位置会偏移。
  double _estimatedExtentOf(String key) =>
      extents.baselineExtentFor(key) ??
      extents.extentOf(key) ??
      extents.averageMeasuredExtent;

  /// 取走「台账有新增实测值」的标记；宿主据此决定是否在下一帧重建。
  bool takeLedgerDirty() {
    final bool dirty = _ledgerDirty;
    _ledgerDirty = false;
    return dirty;
  }

  /// 本帧是否该重建列表：台账有新增实测值且不在宽度调整中。
  ///
  /// 宽度调整进行中不重建：让台账在后台累积，结束后统一重建一次，
  /// 断开「测量→重排→再测量」的每帧反馈环。
  bool get needsLedgerRebuild => _ledgerDirty && !_resizing;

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
      // 滚动静止时刷新稳定态锚点：下次宽度调整直接复用这个准确位置。
      if (!_resizing) _lastStableAnchor = _captureAnchor();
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
    // 宽度变化发生在构建期：把真正的状态切换推迟到帧末，避免构建中 setState。
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _beginResize(onSettled),
    );
  }

  void _beginResize(VoidCallback onSettled) {
    if (!_resizing) {
      // 复用稳定态缓存的锚点（宽度变化前的换算）：现场再算会读到变化后的新高度。
      _resizeAnchor = _lastStableAnchor;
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

  /// 捕获滚动锚点：滚动偏移落在哪一条（索引 + 条内偏移）。
  ///
  /// 依据实测台账逐条累加高度定位；可见区域内的条目都已测量，因此命中精确。
  /// 返回 null 表示无法定位（无客户端、列表空、越界），此时停稳后只做贴底/clamp。
  _Anchor? _captureAnchor() {
    if (!controller.hasClients) return null;
    final List<String> keys = _lastItemKeys;
    if (keys.isEmpty) return null;
    final double offset = controller.offset;
    // 从内容顶部（列表上内边距）逐条累加定位；offset 落在 padding 区时条内
    // 偏移为负，经同样补偿仍能精确还原到原位置。
    double acc = AppSpacing.md;
    for (int i = 0; i < keys.length; i++) {
      final double h = _estimatedExtentOf(keys[i]);
      if (h <= 0) return null;
      if (acc + h > offset) {
        return _Anchor(
          index: i,
          offsetWithin: offset - acc,
          keys: List<String>.of(keys),
        );
      }
      acc += h;
    }
    return null;
  }

  /// 停稳后按新台账恢复锚点：让视口顶部仍落在同一条的同一位置。
  void _applyResizeAnchor() {
    final _Anchor? anchor = _resizeAnchor;
    _resizeAnchor = null;
    if (anchor == null || !controller.hasClients) return;
    // 列表条目增删过（例如流式落库）就不是同一批，放弃锚定，交给自然 clamp。
    if (!listEquals(anchor.keys, _lastItemKeys)) return;
    double acc = AppSpacing.md;
    for (int i = 0; i < anchor.index && i < _lastItemKeys.length; i++) {
      acc += _estimatedExtentOf(_lastItemKeys[i]);
    }
    final double max = controller.position.maxScrollExtent;
    final double target = (acc + anchor.offsetWithin).clamp(0.0, max);
    if ((target - controller.offset).abs() <= 0.5) return;
    _applyingScroll = true;
    try {
      controller.jumpTo(target);
    } finally {
      _applyingScroll = false;
    }
    // 跳跃后刷新稳定态锚点，供下一次宽度调整复用准确位置。
    _lastStableAnchor = _captureAnchor();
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
    final int generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!controller.hasClients ||
          generation != _generation ||
          !stillCurrent()) {
        return;
      }
      final double max = controller.position.maxScrollExtent;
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
    this.onMeasured,
  });

  final Widget child;

  /// 是否播放进场过渡；历史与已展示条目直接以终态出现。
  final bool animate;

  /// 本条目完成布局后的实际高度；用于给滚动条提供精确的内容总高。
  final ValueChanged<double>? onMeasured;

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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final Duration duration = AppMotion.of(context, AppDuration.normal);
    _controller.duration = duration;
    if (!widget.animate || duration == Duration.zero) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// 取本 State 自己的渲染对象尺寸并上报；已停用时静默跳过。
  void _reportCurrentSize() {
    if (!mounted) return;
    final RenderObject? box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    _reportSize(box.size);
  }

  /// 上报自身高度：只在尺寸确实变化时回调，避免每帧重复写台账。
  void _reportSize(Size size) {
    final ValueChanged<double>? onMeasured = widget.onMeasured;
    if (onMeasured == null) return;
    if (size.height <= 0 || size.height == _reportedHeight) return;
    _reportedHeight = size.height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onMeasured(size.height);
    });
  }

  double? _reportedHeight;

  @override
  Widget build(BuildContext context) {
    // 用自身 State 的 context 上报：LayoutBuilder 的 builder context 在列表回收
    // 后变成已停用元素，跨帧再取 renderObject 会抛错。
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (SizeChangedLayoutNotification notification) {
        _reportCurrentSize();
        return true;
      },
      child: SizeChangedLayoutNotifier(
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            // 首次布局不触发 SizeChanged，这里补一次上报（只在高度与上次不同时才写）。
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _reportCurrentSize();
            });
            return FadeTransition(
              opacity: _curve,
              child: SlideTransition(position: _slide, child: widget.child),
            );
          },
        ),
      ),
    );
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

  /// 本帧的条目；每条须带 [ValueKey<String>]，其值即条目签名。
  final List<Widget> items;

  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final List<String> keys = <String>[
      for (final Widget item in items)
        if (item.key case final ValueKey<String> key)
          if (key.value.isNotEmpty) key.value,
    ];
    final double totalExtent = scroll.commitItems(keys);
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
                    // 内容总高交给实测台账。稳定 extent sliver 把 scrollExtent
                    // 固定为台账总高，消除 reachedEnd 分支在真实底部与估算值
                    // 之间硬跳导致的滚动条拇指长度突变。
                    sliver: NotemarkStableExtentSliver(
                      totalExtent: totalExtent,
                      delegate: NotemarkMeasuredExtentChildDelegate(
                        (BuildContext context, int index) => items[index],
                        childCount: items.length,
                        totalExtent: totalExtent,
                      ),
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
