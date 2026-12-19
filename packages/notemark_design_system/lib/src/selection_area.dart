import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/rendering.dart' show RenderParagraph, SelectedContent;

import 'pointer_signal.dart';
import 'secondary_tap.dart';
import 'selection_backdrop.dart';
import 'selection_flow.dart';

/// 只读内容的统一选区容器：跨段复制按段分行，拖到视口边缘会继续滚动选区。
///
/// 三件事在这里一次装好，调用方只包一层：
/// - [SelectionArea] 建唯一的选区容器，块内不再各自建；
/// - [NotemarkBlockSelection]（由各块自己挂）在块尾补换行，这里用
///   [NotemarkSelectionTrim] 把整层末尾多余的换行裁掉；
/// - [NotemarkSelectionAutoScroll] 让拖到视口上下边缘时继续滚动并延伸选区。
///
/// 选区本身的绘制也由这里接管：整层的原生字形选区压成透明，改由
/// [NotemarkSelectionBackdrop] 按 [AppSelectionGeometry] 的整行口径统一画一层。
/// 只读视图里同一行内的正文、行内代码、上标与粗体因此高度一致，行与行之间
/// 严丝合缝，观感与编辑器里的选区相同。
///
/// 整层铺 I 形文本光标：选区的可读区域包含段间留白、短行右侧与容器块的空白，
/// 只给字形本身设光标时，拖选停在空白处指针会变成箭头。外部划词工具会按
/// 「鼠标松开时指针是不是 I 形」判断这里有没有选中文字，箭头会被当成「没有
/// 选中」直接跳过，取词就时灵时不灵；整层统一成文本光标后，选区落在正文
/// 任何位置都能被识别为文本选择。可点击标记与控件各自的光标仍在更内层覆盖。
///
/// 右键的拦截与「复制 / 全选」菜单放在选区容器内部：框架默认把右键当点击，
/// 会把已有选区折叠成光标，拖选完再右键就白选了。
///
/// 选区还能被「在别处按下指针」收起：选区容器里大量区域（折叠头、步骤行、
/// 内边距、气泡空白）用 [SelectionContainer.disabled] 关掉了命中，框架在这些
/// 位置收不到点击，选区就一直挂着。这里订阅应用级的 [NotemarkPointerSignal]，
/// 指针按下时若落点不在当前选区的绘制矩形内就 [SelectableRegionState.clearSelection]，
/// 落在选中文字上则不处理，避免打断正常拖选与点选。
class NotemarkSelectionArea extends StatefulWidget {
  const NotemarkSelectionArea({
    super.key,
    required this.child,
    this.contextMenu = true,
    this.autoScroll = true,
    this.onSelectionChanged,
  });

  final Widget child;

  /// 是否提供「复制 / 全选」的右键菜单与右键拦截。
  final bool contextMenu;

  /// 是否在拖到视口边缘时继续滚动并延伸选区。
  final bool autoScroll;

  /// 选区变化回调：选区存在时给出选中内容，清空时给出 null。
  ///
  /// 流式内容用它冻结更新：文本增长时选区端点会跟着重排漂移，先冻结画面
  /// 才能稳定拖选。
  final ValueChanged<SelectedContent?>? onSelectionChanged;

  @override
  State<NotemarkSelectionArea> createState() => _NotemarkSelectionAreaState();
}

class _NotemarkSelectionAreaState extends State<NotemarkSelectionArea> {
  /// 选区底色的重绘信号。
  ///
  /// 选区高亮是独立一层，不随正文重绘：选区范围变化与滚动（内层视口滚动后
  /// 段落位置变了，高亮要跟着走）都要显式通知它重绘。
  final _HighlightSignal _highlight = _HighlightSignal();

  /// 内部 [SelectionArea] 的 state：指针按下时经它拿到选区容器并清空。
  final GlobalKey<SelectionAreaState> _areaKey = GlobalKey<SelectionAreaState>();

  /// 当前是否有选中文字，由 [SelectionArea.onSelectionChanged] 维护。
  ///
  /// 每次指针按下都会广播给应用里所有选区容器（长会话里每个气泡一个），先按
  /// 这个标志筛掉没有选区的容器，省掉逐容器读选区内容与几何的开销。
  bool _hasSelection = false;

  @override
  void initState() {
    super.initState();
    NotemarkPointerSignal.instance.addListener(_handleGlobalPointerDown);
  }

  @override
  void dispose() {
    NotemarkPointerSignal.instance.removeListener(_handleGlobalPointerDown);
    _highlight.dispose();
    super.dispose();
  }

  void _handleSelectionChanged(SelectedContent? content) {
    _hasSelection = content != null;
    _highlight.ping();
    widget.onSelectionChanged?.call(content);
  }

  /// 应用任何地方按下指针：落点不在选中文字上就收起本容器的选区。
  ///
  /// 没有选区时什么都不做，避免每次点击都白算一遍几何。落点在选中文字上
  /// （含跨段的选区框）不清：那是用户点选或重新拖选的起点，清了会打断操作。
  /// 只在按下这一刻判断一次，拖动过程中不再介入。
  ///
  /// 右键（次级按键）一律不清：它只用于弹出「复制 / 全选」菜单，菜单要作用在
  /// 当前选区上。可见高亮按整行绘制，而命中的是紧贴字形框，右键落在行距、行尾
  /// 这些视觉上已选中、却不在字形框内的位置时，若仍按「点在外面」处理，会把用户
  /// 刚拖好的选区清掉，随后的复制只能拿到空内容。
  void _handleGlobalPointerDown(PointerDownEvent event) {
    if (!mounted || !_hasSelection) return;
    if (event.buttons & kSecondaryButton != 0) return;
    final SelectionAreaState? area = _areaKey.currentState;
    if (area == null) return;
    if (_isPointInSelection(event.position)) return;
    area.selectableRegion.clearSelection();
  }

  /// 落点是否落在当前选区的绘制矩形内。
  ///
  /// [SelectableRegionState] 没有公开选区几何，这里按选区框架写回各段落的
  /// 真实结果取框：遍历本容器子树里的 [RenderParagraph]，只取带非折叠选区的
  /// 段落，用 [RenderParagraph.getBoxesForSelection] 得到逐行文字框，换算到
  /// 全局坐标后判断是否命中。命中只认字形的绘制矩形，段尾空白、行间距、
  /// 折叠头与内边距都不算，因而这些位置按下都会收起选区。
  bool _isPointInSelection(Offset globalPosition) {
    final RenderObject? root = _areaKey.currentContext?.findRenderObject();
    if (root == null || !root.attached) return false;
    final List<RenderParagraph> paragraphs = <RenderParagraph>[];
    void collect(RenderObject object) {
      if (object is RenderParagraph) {
        paragraphs.add(object);
        return;
      }
      object.visitChildren(collect);
    }

    collect(root);
    for (final RenderParagraph paragraph in paragraphs) {
      if (!paragraph.attached || !paragraph.hasSize) continue;
      if (!paragraph.size.width.isFinite || !paragraph.size.height.isFinite) {
        continue;
      }
      // 段落维护的选中区间是选区框架写入的真实结果，这里只读不改写。
      // ignore: invalid_use_of_visible_for_testing_member
      final List<TextSelection> selections = paragraph.selections;
      if (selections.isEmpty) continue;
      for (final TextSelection selection in selections) {
        if (selection.isCollapsed) continue;
        final List<ui.TextBox> boxes;
        try {
          boxes = paragraph.getBoxesForSelection(selection);
        } catch (_) {
          continue;
        }
        for (final ui.TextBox box in boxes) {
          final Offset topLeft = paragraph.localToGlobal(
            Offset(box.left, box.top),
          );
          if (!topLeft.dx.isFinite || !topLeft.dy.isFinite) continue;
          final Rect rect = topLeft &
              Size(box.right - box.left, box.bottom - box.top);
          if (rect.contains(globalPosition)) return true;
        }
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    Widget content = widget.autoScroll
        ? NotemarkSelectionAutoScroll(child: widget.child)
        : widget.child;
    if (widget.contextMenu) {
      content = NotemarkSelectionCopyMenu(child: content);
    }
    content = NotemarkSelectionTrim(child: content);
    content = MouseRegion(cursor: SystemMouseCursors.text, child: content);
    // 内层滚动视口滚动时段落位置变化，高亮要跟着重画。
    content = NotificationListener<ScrollNotification>(
      onNotification: (ScrollNotification notification) {
        _highlight.ping();
        return false;
      },
      child: content,
    );
    return SelectionArea(
      key: _areaKey,
      onSelectionChanged: _handleSelectionChanged,
      child: SelectionHighlightScope(
        notifier: _highlight,
        // 原生字形选区压成透明：屏幕上只剩各块统一高亮层这一层，不会与它
        // 叠成两层。只作用于可选中文本（[DefaultSelectionStyle] 不管输入框），
        // 编辑器内部的输入框仍由自己的叠加层绘制。
        child: DefaultSelectionStyle(
          selectionColor: const Color(0x00000000),
          child: content,
        ),
      ),
    );
  }
}

/// 只发信号的 [ChangeNotifier]：内容不重要，只用来触发重绘。
class _HighlightSignal extends ChangeNotifier {
  void ping() => notifyListeners();
}

/// 拖选到滚动视口上下边缘时继续滚动，并把滚动后的位置重新交给选区。
///
/// [SelectionArea] 自身不滚动：指针停在视口边缘不动，选区就停在当前可见处，
/// 快速拖到底部时中间的内容根本没进入选区。这里在按住主键拖动时按 frame
/// 节拍滚动覆盖指针的滚动视口，再补发一次移动事件，让选区按滚动后的排版
/// 重新计算终点。
///
/// 目标视口按指针位置挑，而不是固定取祖先：正文流里叠着各自限高的展开详情，
/// 指针停在某个详情内部时它才是该滚的那一层。只按祖先取会一直滚外层列表，
/// 详情内容始终进不了选区，表现为选区停在详情可见边界、不再跟随鼠标。
///
/// 只转发位置、不改写选区；抬起或取消立即停止。
class NotemarkSelectionAutoScroll extends StatefulWidget {
  const NotemarkSelectionAutoScroll({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkSelectionAutoScroll> createState() =>
      _NotemarkSelectionAutoScrollState();
}

class _NotemarkSelectionAutoScrollState
    extends State<NotemarkSelectionAutoScroll>
    with WidgetsBindingObserver {
  /// 触发滚动的边缘宽度与每拍滚动距离。
  static const double _edgeExtent = 36;
  static const double _step = 14;

  /// 补发事件收进内容列时距离视口边缘的余量。
  static const double _columnInset = 2;

  Timer? _timer;

  /// 正在拖动的指针；-1 表示没有按住主键。
  int _pointer = -1;
  Offset _position = Offset.zero;
  Duration _timestamp = Duration.zero;

  /// 补发移动事件时的微小位移开关：让每拍的事件都有一个非零位移。
  bool _jitter = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 指针在窗口外抬起时收不到 up 事件：窗口失活就当作松手，免得计时器
    // 一直跑着合成移动事件。
    if (state != AppLifecycleState.resumed) _stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  void _handleDown(PointerDownEvent event) {
    if (event.buttons & kPrimaryButton == 0) return;
    _pointer = event.pointer;
    _position = event.position;
    _timestamp = event.timeStamp;
  }

  void _handleMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    _position = event.position;
    _timestamp = event.timeStamp;
    _ensureTimer();
  }

  void _handleUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _stop();
  }

  void _stop() {
    _pauseAutoScroll();
    _pointer = -1;
  }

  // 拖离边缘只暂停滚动，仍需跟踪同一次拖选进入下一个滚动视口。
  void _pauseAutoScroll() {
    _timer?.cancel();
    _timer = null;
  }

  void _ensureTimer() {
    if (_timer != null) return;
    if (_targetScrollable() == null) return;
    _timer = Timer.periodic(const Duration(milliseconds: 16), (_) => _tick());
  }

  /// 本次该滚的滚动视口：指针覆盖到的视口里最靠内的那一层。
  ///
  /// 候选来自两处——本组件子树里的独立滚动视口（正文流里限高的展开详情），
  /// 以及本组件上方的滚动视口（消息列表、页面滚动区）。指针落在哪个视口里
  /// 就滚哪个，落在多层里时取最内层；都没有指针覆盖的视口时退回上方的列表。
  ///
  /// 只在计时器节拍里调用，不参与构建。
  ScrollableState? _targetScrollable() {
    final List<ScrollableState> candidates = <ScrollableState>[];
    void collect(Element element) {
      if (element is StatefulElement && element.state is ScrollableState) {
        candidates.add(element.state as ScrollableState);
      }
      element.visitChildElements(collect);
    }

    context.visitChildElements(collect);
    final ScrollableState? ancestor = Scrollable.maybeOf(context);
    if (ancestor != null) {
      candidates.add(ancestor);
    }
    ScrollableState? best;
    double bestArea = double.infinity;
    for (final ScrollableState scrollable in candidates) {
      final Rect? viewport = _viewportOf(scrollable);
      if (viewport == null) continue;
      // 详情有缩进，横向可从正文列拖入；纵向离开后不能再滚动这个详情。
      // 外层列表仍允许拖出窗口后继续滚动。
      if (scrollable != ancestor &&
          (_position.dy < viewport.top || _position.dy >= viewport.bottom)) {
        continue;
      }
      final double delta = _edgeDeltaIn(viewport);
      if (delta == 0) continue;
      final ScrollPosition position = scrollable.position;
      if (!position.hasContentDimensions) continue;
      final bool canScrollFurther = delta > 0
          ? position.pixels < position.maxScrollExtent - 0.5
          : position.pixels > position.minScrollExtent + 0.5;
      if (!canScrollFurther) continue;
      // 越靠内的视口越小：指针同时覆盖内外两层时滚内层。
      final double area = viewport.width * viewport.height;
      if (area < bestArea) {
        bestArea = area;
        best = scrollable;
      }
    }
    return best;
  }

  /// 滚动视口的全局可视矩形；尚未完成布局或尺寸不可用时为 null。
  Rect? _viewportOf(ScrollableState scrollable) {
    final RenderObject? box = scrollable.context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    if (!box.size.width.isFinite || !box.size.height.isFinite) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// 指针离给定视口上/下边缘还有多少：负值向上、正值向下，0 表示不在边缘区。
  double _edgeDeltaIn(Rect viewport) {
    if (viewport.height <= _edgeExtent * 2) return 0;
    if (_position.dy < viewport.top + _edgeExtent) return -_step;
    if (_position.dy > viewport.bottom - _edgeExtent) return _step;
    return 0;
  }

  void _tick() {
    final ScrollableState? scrollable = _targetScrollable();
    if (scrollable == null) {
      _pauseAutoScroll();
      return;
    }
    final Rect? viewport = _viewportOf(scrollable);
    final double delta = viewport == null ? 0 : _edgeDeltaIn(viewport);
    if (delta == 0) {
      _pauseAutoScroll();
      return;
    }
    final ScrollPosition position = scrollable.position;
    final double offset = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (offset == position.pixels) {
      _pauseAutoScroll();
      return;
    }
    position.jumpTo(offset);
    // 滚动后补发一次同一位置的移动事件：选区按新的滚动偏移重新测量终点。
    //
    // 必须等这一帧的布局落地后再补发：jumpTo 只改了滚动偏移，视口内容的新
    // 位置要下一次 layout 才生效；同一拍里立刻补发，选区仍按旧排版测量，
    // 端点会停在滚动前那一行，表现为高亮落后于鼠标。
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_pointer < 0) return;
      _replayMove();
    }, debugLabel: 'NotemarkSelectionAutoScroll.replay');
  }

  void _replayMove() {
    if (_pointer < 0) return;
    _timestamp += const Duration(milliseconds: 16);
    // 位置必须和上一次略有差别：拖拽识别器在位移为 0 时不会重算选区，
    // 而滚动之后要的是「同一个落点、新的排版」。
    _jitter = !_jitter;
    final Offset position =
        Offset(_replayX(), _position.dy) + Offset(0, _jitter ? 0.5 : -0.5);
    GestureBinding.instance.handlePointerEvent(
      PointerMoveEvent(
        pointer: _pointer,
        position: position,
        // 合成事件不参与鼠标悬停跟踪：MouseTracker 只跟踪 mouse 与 stylus，
        // 用 unknown 派发同样能把「同一个落点、新的排版」交给选区，却不会把
        // 悬停目标搬到这里。否则拖到边缘继续滚动时，悬停底色与提示会粘在
        // 合成落点上，指针移开也不散，看起来像停着一个虚拟鼠标。
        kind: PointerDeviceKind.unknown,
        buttons: kPrimaryButton,
        timeStamp: _timestamp,
      ),
    );
  }

  /// 补发事件的水平坐标：夹进目标滚动视口的内容列。
  ///
  /// 展开详情相对正文是缩进的，它的文字列比正文窄且不覆盖正文的起始列。从正文
  /// 左边缘起拖时，指针的横坐标落在详情文字列的左侧；此时即使详情已经滚动、
  /// 落点纵向覆盖了详情里的行，那一行仍不在指针横坐标之下，段落按「落点在本段
  /// 左侧」把自己判成已越过终点，终点于是停在滚动前的位置——画面上就是详情一直
  /// 在滚、高亮却不动。
  ///
  /// 指针纵向停在这一层边缘时，这一层就是用户要选的那一层，因此把横坐标收进
  /// 它的内容列，让落点真正落在该层的文字上。
  double _replayX() {
    final ScrollableState? scrollable = _targetScrollable();
    if (scrollable == null) return _position.dx;
    final Rect? viewport = _viewportOf(scrollable);
    if (viewport == null) return _position.dx;
    if (_position.dx >= viewport.left && _position.dx <= viewport.right) {
      return _position.dx;
    }
    return _position.dx < viewport.left
        ? viewport.left + _columnInset
        : viewport.right - _columnInset;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: _handleDown,
      onPointerMove: _handleMove,
      onPointerUp: _handleUp,
      onPointerCancel: _handleUp,
      child: widget.child,
    );
  }
}
