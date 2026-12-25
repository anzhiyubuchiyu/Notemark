import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_memory_graph_levels.dart';

/// 悬停路径之外的元素淡化到的不透明度，以及过渡时长。
const double _hoverDimAlpha = .3;
const Duration _hoverFocusDuration = Duration(milliseconds: 160);

/// 拖节点时按住点离圆心的容许误差（画布坐标）：超过就不算按在圆点上。
const double _nodeDragSlack = 2;

/// 画布四周留给标签与状态行的径向内边距。
const double _canvasPadding = 46;

/// 背景网格点的间距与半径。
const double _gridSpacing = 26;
const double _gridDotRadius = .7;

/// 底部状态行与圆形按钮占用的高度。
const double _footerHeight = 34;

/// 标签单行最大宽度、与圆点边缘的间距。
const double _labelMaxWidth = 132;
const double _labelGap = 4;

/// 项目与模块的标签比叶子大一号，单行宽度上限也略宽。
const double _headingLabelMaxWidth = 156;
const double _headingLabelStep = 1.5;

/// 球面散布的固定视角与透视强度：节点在球面上等面积铺开，投影后自然疏密不一。
const double _sphereYaw = .6;
const double _spherePitch = .3;
const double _perspectiveDepth = .45;

/// 球面采样的黄金角：相邻采样点在球面上均匀错开。
const double _goldenAngle = 2.399963229728653;

/// 透视带来的轻微大小变化：近处略大、远处略小，幅度不到一个像素。
const double _depthSizeSpread = .9;

/// 圆点之间保留的最小间隙，松弛后圆点不互相压住。
const double _nodeGap = 6;

/// 散布松弛：向球面落点回拉的强度、两两推开的比例，以及两段迭代次数。
const double _scatterSpring = .045;
const double _scatterPush = .5;
const int _scatterIterations = 300;
const double _settlePush = .9;
const int _settleIterations = 160;

/// 入场缓动的时长与曲线：单次播放后停帧，空闲不持续跑动画。
const Duration _settleDuration = Duration(milliseconds: 420);
const Curve _settleCurve = Curves.easeOutCubic;

/// 视图缩放的上下限。
@visibleForTesting
const double memoryGraph2DMinScale = .4;

@visibleForTesting
const double memoryGraph2DMaxScale = 3;

/// 滚轮缩放灵敏度：滚动量 120 约放大 1.2 倍。
const double _zoomSensitivity = .0015;

/// 连续两次点击空白判定为双击的时间窗。
const Duration _doubleTapWindow = Duration(milliseconds: 320);

/// 布局参与的记忆节点类型。
const Set<String> _memoryKinds = <String>{
  'memory',
  'fact',
  'preference',
  'decision',
};

/// 归属类关系：边的起点是上级、终点是下级。
const Set<String> _ownershipRelations = <String>{
  '项目归属',
  '模块层级',
  '记忆归属',
  '手动归属',
};

/// 认知对象挂到模块或记忆上的关系：边的终点是对象。
const Set<String> _objectRelations = <String>{'模块归类', '对象引用'};

/// 实体挂到记忆上的关系名。
const String _mentionRelation = '提及';

/// 项目根与模块节点 id 的构成规则，与图谱快照一致。
const String _projectPrefix = 'project:';
const String _modulePrefix = 'module:';

/// 项目下代表「没有模块归属」的合成模块名。
const String _unclassifiedModuleName = '未分类';

/// 标签与别的圆点之间保留的间距。
const double _labelNodeGap = 2;

/// 项目根节点的 id。
String _projectNodeId(String projectId) => '$_projectPrefix$projectId';

/// 模块节点的 id：模块路径按项目隔离，两个项目的同名模块不会合并。
String _moduleNodeId(String projectId, String modulePath) => projectId.isEmpty
    ? '$_modulePrefix$modulePath'
    : '$_modulePrefix$projectId/$modulePath';

/// 模块路径的规范形式：统一分隔符、去掉空段。
String _normalizeModulePath(String path) {
  final List<String> parts = <String>[
    for (final String part in path.trim().replaceAll('\\', '/').split('/'))
      if (part.trim().isNotEmpty) part.trim(),
  ];
  return parts.join('/');
}

/// 二维记忆图谱：散落在画布上的圆点、细连线与圆点四周的标签。
///
/// 项目、模块、记忆与实体混布在同一张球面投影上：节点在球面上等面积铺开，
/// 透视让近处略大、远处略小，投影包围盒铺满整个画布，节点到画布中心的距离
/// 疏密不一而不是排在同心环上。多个项目按网格各占一格，簇内仍是同一套散布。
/// 标签按「左 → 右 → 下 → 上」的顺序取第一个不冲突的方位，项目与模块的标签
/// 更大更粗。布局只算一次目标坐标，入场用单次缓动把节点从簇中心送到目标，
/// 结束后停帧。画布支持滚轮与触控板缩放、空白处拖动平移、空白处双击或
/// 右下角按钮复位。
class AssistantMemoryGraph2D extends StatefulWidget {
  const AssistantMemoryGraph2D({
    super.key,
    required this.graph,
    this.selectedId,
    this.onSelect,
    this.showRelations = true,
    this.onRefresh,
  });

  final AssistantMemoryGraphSnapshot graph;
  final String? selectedId;
  final ValueChanged<AssistantMemoryGraphNode>? onSelect;
  final bool showRelations;
  final VoidCallback? onRefresh;

  @override
  State<AssistantMemoryGraph2D> createState() => _AssistantMemoryGraph2DState();
}

class _AssistantMemoryGraph2DState extends State<AssistantMemoryGraph2D>
    with TickerProviderStateMixin {
  /// 入场缓动：只负责 0→1 的进度，位置由目标坐标与起点插值得到。
  late final AnimationController _settle;

  /// 悬停高亮/淡化的过渡：0 是全部不透明，1 是悬停路径之外全部淡化。
  late final AnimationController _hoverFocus;
  late final Animation<double> _hoverFocusCurve;

  /// 用户拖动的节点位移（画布坐标向量）：布局重算与复位视图时清空。
  Map<String, Offset> _nodeOffsets = <String, Offset>{};

  /// 正在被拖动的节点 id；为空表示这一拖是在平移画布。
  String? _draggingNodeId;

  /// 布局目标坐标（画布坐标）。
  Map<String, Offset> _target = <String, Offset>{};

  /// 入场起点（画布坐标）：首次布局取簇中心，重排时取上一布局的当前位置。
  Map<String, Offset> _from = <String, Offset>{};

  /// 当前帧的节点坐标，命中测试与绘制共用。
  Map<String, Offset> _positions = <String, Offset>{};
  Map<String, double> _radii = <String, double>{};
  Map<String, Offset> _anchors = <String, Offset>{};
  Map<String, Size> _labelSizes = <String, Size>{};
  Map<String, TextStyle> _labelStyles = <String, TextStyle>{};
  Size _size = Size.zero;
  int? _graphKeyValue;
  int? _signatureValue;
  TextStyle? _labelStyle;
  TextScaler? _labelScaler;
  MemoryGraph2DViewport _viewport = MemoryGraph2DViewport.identity;
  double _progress = 1;
  bool _settlePending = false;
  String? _hovered;
  bool _dragging = false;
  bool _blankTapArmed = false;
  Timer? _blankTapTimer;
  double _pinchBaseScale = 1;

  /// 系统的「减少动态效果」：悬停淡化直接切换，不播过渡。
  bool _disableAnimations = false;

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(
      vsync: this,
      duration: _settleDuration,
      value: 1,
    )..addListener(_onSettleTick);
    _hoverFocus = AnimationController(
      vsync: this,
      duration: _hoverFocusDuration,
    );
    _hoverFocusCurve = CurvedAnimation(
      parent: _hoverFocus,
      curve: Curves.easeOut,
      reverseCurve: Curves.easeIn,
    );
  }

  @override
  void dispose() {
    _blankTapTimer?.cancel();
    _settle
      ..removeListener(_onSettleTick)
      ..dispose();
    _hoverFocus.dispose();
    super.dispose();
  }

  /// 缓动进度只在播放期间触发重建，结束后停在最终位置。
  void _onSettleTick() {
    if (!mounted) return;
    setState(() => _progress = _settle.value);
  }

  /// 悬停变化：记录新节点并推进淡化过渡。
  ///
  /// 减少动态效果（[MediaQuery.disableAnimationsOf]）时直接跳到终态。
  void _setHovered(String? id) {
    if (_hovered == id) return;
    setState(() => _hovered = id);
    _updateHoverFocus();
  }

  /// 悬停淡化只在「有悬停节点且没在拖动」时生效。
  void _updateHoverFocus() {
    final double target = _hovered != null && !_dragging ? 1 : 0;
    if (_disableAnimations) {
      _hoverFocus.value = target;
      return;
    }
    if (_hoverFocus.value == target && !_hoverFocus.isAnimating) return;
    _hoverFocus.animateTo(target, duration: _hoverFocusDuration);
  }

  void _clearNodeOffsets() {
    if (_nodeOffsets.isEmpty && _draggingNodeId == null) return;
    _nodeOffsets = <String, Offset>{};
    _draggingNodeId = null;
  }

  /// 布局变化时把悬停淡化清零。
  ///
  /// 布局在 build 期间计算，直接改动画值会触发标签层在 build 中重建；放到
  /// 帧末执行更稳妥，且淡化本身已经因为 hoverPath 变空而不参与绘制。
  void _resetHoverFocusDeferred() {
    if (_hoverFocus.value == 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _hoverFocus.value = 0;
    });
  }

  /// 图谱内容（节点与连线）的签名：内容变化时把视图复位到默认缩放与平移。
  int _graphSignature() => Object.hash(
    Object.hashAll(
      widget.graph.nodes.map(
        (AssistantMemoryGraphNode node) =>
            '${node.id}|${node.title}|${node.kind}|${node.module}|'
            '${node.projectId}|${node.executing}',
      ),
    ),
    Object.hashAll(
      widget.graph.edges.map(
        (AssistantMemoryGraphEdge edge) =>
            '${edge.from}|${edge.to}|${edge.relation}',
      ),
    ),
  );

  /// 节点、连线与尺寸决定布局；标题参与标签测量，所以一并参与签名。
  int _canvasSignature(Size size, int graphKey) =>
      Object.hash(size.width.round(), size.height.round(), graphKey);

  /// 布局与标签尺寸只在画布尺寸、图谱内容或排版样式变化时重算。
  void _ensureLayout(
    Size size,
    TextStyle labelStyle,
    TextScaler scaler,
    bool reducedMotion,
  ) {
    final int graphKey = _graphSignature();
    final int signature = _canvasSignature(size, graphKey);
    final bool graphChanged = graphKey != _graphKeyValue;
    final bool layoutChanged = signature != _signatureValue || size != _size;
    final bool styleChanged =
        labelStyle != _labelStyle || scaler != _labelScaler;
    if (!layoutChanged && !styleChanged) return;
    _labelStyle = labelStyle;
    _labelScaler = scaler;
    _labelStyles = <String, TextStyle>{
      for (final AssistantMemoryGraphNode node in widget.graph.nodes)
        node.id: _labelStyleFor(node, labelStyle),
    };
    _labelSizes = <String, Size>{
      for (final AssistantMemoryGraphNode node in widget.graph.nodes)
        node.id: _labelSize(
          node.title,
          _labelStyles[node.id] ?? labelStyle,
          scaler,
          _labelMaxWidthFor(node),
        ),
    };
    if (!layoutChanged) return;
    _graphKeyValue = graphKey;
    // 换成另一份图谱时回到默认视图；只改窗口尺寸时保留用户的缩放与平移。
    if (graphChanged) {
      _viewport = MemoryGraph2DViewport.identity;
      _hovered = null;
      _resetHoverFocusDeferred();
    }
    final Map<String, Offset> previous = _positions;
    _signatureValue = signature;
    _size = size;
    final ({
      Map<String, Offset> positions,
      Map<String, double> radii,
      Map<String, int> levels,
      Map<String, String> parents,
      Map<String, Offset> anchors,
    })
    layout = layoutMemoryGraph2D(
      nodes: widget.graph.nodes,
      edges: widget.graph.edges,
      size: size,
    );
    _target = layout.positions;
    _radii = layout.radii;
    _anchors = layout.anchors;
    // 数据或画布尺寸变化会重新布局：之前手动拖动的位移一并清空。
    _clearNodeOffsets();
    if (reducedMotion) {
      // 减少动态效果时直接落位：首帧即最终坐标，不占用任何帧。
      _settle.stop();
      _settlePending = false;
      _progress = 1;
      _from = Map<String, Offset>.of(_target);
    } else {
      _progress = 0;
      _from = <String, Offset>{
        for (final MapEntry<String, Offset> entry in _target.entries)
          entry.key:
              previous[entry.key] ??
              _anchors[entry.key] ??
              size.center(Offset.zero),
      };
      _settlePending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_settlePending) return;
        _settlePending = false;
        _settle.forward(from: 0);
      });
    }
    if (_hovered != null && !_target.containsKey(_hovered)) {
      // 悬停的节点在新布局里不存在了：连带清掉淡化进度，避免下次悬停直接跳终态。
      _hovered = null;
      _resetHoverFocusDeferred();
    }
  }

  /// 当前帧的节点坐标：按缓动进度在起点与目标之间插值，再叠加用户拖动位移。
  Map<String, Offset> _currentPositions() {
    final Map<String, Offset> base;
    if (_from.isEmpty || _progress >= 1) {
      base = _target;
    } else {
      final double progress = _settleCurve.transform(_progress.clamp(0.0, 1.0));
      base = <String, Offset>{
        for (final MapEntry<String, Offset> entry in _target.entries)
          entry.key: Offset.lerp(
            _from[entry.key] ?? entry.value,
            entry.value,
            progress,
          )!,
      };
    }
    if (_nodeOffsets.isEmpty) return base;
    return <String, Offset>{
      for (final MapEntry<String, Offset> entry in base.entries)
        entry.key: entry.value + (_nodeOffsets[entry.key] ?? Offset.zero),
    };
  }

  /// 标签按优先级逐个落位：依次尝试左侧、右侧、下方、上方，取第一个不冲突的方位。
  ///
  /// 位置按当前缩放与平移换算到屏幕坐标，字号不随缩放变化；与已画标签或别的
  /// 圆点相撞且四个方位都放不下时不画该标签。选中与悬停节点的标签始终显示；
  /// 节点中心已经移出画布可视区的那个节点不画标签。[focus] 是拖动中生效的
  /// 选中与悬停，拖动时为空，标签因此全部按未选中处理。
  List<({String id, Rect rect})> _placeLabels(
    Size size,
    Map<String, Offset> positions,
    ({String? selectedId, String? hoveredId}) focus,
  ) {
    final Offset center = size.center(Offset.zero);
    final double footerTop = math.max(0, size.height - _footerHeight);
    bool visible(Offset point) =>
        point.dx >= 0 &&
        point.dy >= 0 &&
        point.dx <= size.width &&
        point.dy <= footerTop;
    final List<MemoryGraph2DLabel> items = <MemoryGraph2DLabel>[
      for (final AssistantMemoryGraphNode node in widget.graph.nodes)
        if (positions[node.id] case final Offset position)
          if (_viewport.toScreen(position, center) case final Offset screen)
            (
              id: node.id,
              center: screen,
              radius: _viewport.radius(_radii[node.id] ?? 7),
              size: _labelSizes[node.id] ?? Size.zero,
              priority: memoryGraph2DLabelPriority(
                node,
                selectedId: focus.selectedId,
                hoveredId: focus.hoveredId,
              ),
              required:
                  node.id == focus.selectedId || node.id == focus.hoveredId,
              visible: visible(screen),
            ),
    ];
    return layoutMemoryGraph2DLabels(items: items, size: size);
  }

  /// 标签整个落在圆点左侧时文字右对齐，让文字尾部贴近圆点而不是远离它。
  bool _labelRightAligned(
    ({String id, Rect rect}) label,
    AssistantMemoryGraphNode node,
    Map<String, Offset> positions,
    Offset center,
  ) {
    final Offset? position = positions[node.id];
    if (position == null) return false;
    final Offset screen = _viewport.toScreen(position, center);
    return label.rect.right <= screen.dx;
  }

  /// 命中半径不小于圆点半径加余量，小圆点也点得到。
  AssistantMemoryGraphNode? _nodeAt(
    Offset local,
    Map<String, Offset> positions,
  ) {
    final Offset point = _viewport.toCanvas(local, _size.center(Offset.zero));
    AssistantMemoryGraphNode? best;
    double bestDistance = double.infinity;
    for (final AssistantMemoryGraphNode node in widget.graph.nodes) {
      final Offset? position = positions[node.id];
      if (position == null) continue;
      final double tolerance = math.max(
        (_radii[node.id] ?? 7) + 5,
        12 / _viewport.scale,
      );
      final double distance = (position - point).distance;
      if (distance <= tolerance && distance < bestDistance) {
        best = node;
        bestDistance = distance;
      }
    }
    return best;
  }

  /// 以指针为锚点缩放：指针下的节点在缩放后仍停在指针位置。
  void _applyZoom(Offset focal, double factor) {
    if (!factor.isFinite || factor <= 0) return;
    final MemoryGraph2DViewport next = _viewport.zoomedAt(
      focal: focal,
      center: _size.center(Offset.zero),
      factor: factor,
    );
    if (next == _viewport) return;
    setState(() => _viewport = next);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final Offset focal = event.localPosition;
    final double delta = event.scrollDelta.dy;
    GestureBinding.instance.pointerSignalResolver.register(event, (
      PointerSignalEvent resolved,
    ) {
      if (resolved is! PointerScrollEvent) return;
      _applyZoom(focal, memoryGraph2DZoomFactor(delta));
    });
  }

  void _handleTapUp(TapUpDetails details) {
    final AssistantMemoryGraphNode? node = _nodeAt(
      details.localPosition,
      _positions,
    );
    if (node != null) {
      _blankTapArmed = false;
      _blankTapTimer?.cancel();
      widget.onSelect?.call(node);
      return;
    }
    if (_blankTapArmed) {
      _blankTapArmed = false;
      _blankTapTimer?.cancel();
      _resetView();
      return;
    }
    _blankTapArmed = true;
    _blankTapTimer?.cancel();
    _blankTapTimer = Timer(_doubleTapWindow, () {
      _blankTapArmed = false;
    });
  }

  /// 复位缩放、平移与节点拖动位移，节点回到布局初始观感。
  void _resetView() {
    setState(() {
      _viewport = MemoryGraph2DViewport.identity;
      _hovered = null;
      _clearNodeOffsets();
    });
    _hoverFocus.value = 0;
  }

  /// 拖节点时的命中：只有按在圆点圆面（半径加少许容许误差）上才算拖节点，
  /// 其余位置一律按平移画布处理。
  AssistantMemoryGraphNode? _nodeForDrag(
    Offset local,
    Map<String, Offset> positions,
  ) {
    final Offset point = _viewport.toCanvas(local, _size.center(Offset.zero));
    AssistantMemoryGraphNode? best;
    var bestDistance = double.infinity;
    for (final AssistantMemoryGraphNode node in widget.graph.nodes) {
      final Offset? position = positions[node.id];
      if (position == null) continue;
      final double tolerance = (_radii[node.id] ?? 7) + _nodeDragSlack;
      final double distance = (position - point).distance;
      if (distance <= tolerance && distance < bestDistance) {
        best = node;
        bestDistance = distance;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    // 标签直接压在网格与圆点上，用画布色的柔和描边保证文字可读。
    final TextStyle labelStyle =
        (theme.textTheme.labelSmall ?? const TextStyle()).copyWith(
          fontSize: AppTextSize.footnote,
          height: 1.2,
          shadows: <Shadow>[
            Shadow(color: colors.surfaceContainerLowest, blurRadius: 2),
          ],
        );
    final TextScaler scaler = MediaQuery.textScalerOf(context);
    final bool reducedMotion = AppMotion.reduced(context);
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints bounds) {
        final Size size = Size(bounds.maxWidth, bounds.maxHeight);
        _ensureLayout(size, labelStyle, scaler, reducedMotion);
        if (widget.graph.nodes.isEmpty) {
          return Center(
            child: Text(
              '当前范围没有对象。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          );
        }
        final Map<String, Offset> positions = _currentPositions();
        _positions = positions;
        // 拖动平移中把选中与悬停都当空：绘制与标签布局共用这一份判断。
        final ({String? selectedId, String? hoveredId}) focus =
            memoryGraph2DEffectiveFocus(
              dragging: _dragging,
              selectedId: widget.selectedId,
              hoveredId: _hovered,
            );
        // 悬停路径：拖动中 hoveredId 已释放，淡化同时回到无悬停状态。
        final MemoryGraph2DHoverPath? hoverPath = memoryGraph2DHoverPath(
          widget.graph,
          focus.hoveredId,
        );
        final List<({String id, Rect rect})> labels = _placeLabels(
          size,
          positions,
          focus,
        );
        final Map<String, AssistantMemoryGraphNode> byId =
            <String, AssistantMemoryGraphNode>{
              for (final AssistantMemoryGraphNode node in widget.graph.nodes)
                node.id: node,
            };
        // 选中与悬停的标签最后画，压在所有标签上面。
        final List<({String id, Rect rect})> labelOrder = labels.toList()
          ..sort((({String id, Rect rect}) a, ({String id, Rect rect}) b) {
            bool focused(String id) =>
                id == focus.selectedId || id == focus.hoveredId;
            return (focused(a.id) ? 1 : 0).compareTo(focused(b.id) ? 1 : 0);
          });
        final Offset center = size.center(Offset.zero);
        // 标签不透明度：悬停路径上、悬停节点与选中节点保持全不透明，其余淡化。
        double labelAlpha(String id) {
          final MemoryGraph2DHoverPath? path = hoverPath;
          if (path == null) return 1;
          if (id == focus.selectedId || id == focus.hoveredId) return 1;
          if (path.nodes.contains(id)) return 1;
          return memoryGraph2DHoverDim(_hoverFocusCurve.value);
        }

        return ClipRect(
          child: Stack(
            children: <Widget>[
              Positioned.fill(
                child: NotemarkHoverRegion(
                  cursor: _dragging
                      ? SystemMouseCursors.grabbing
                      : _hovered != null
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.grab,
                  onHover: (PointerHoverEvent event) =>
                      _setHovered(_nodeAt(event.localPosition, positions)?.id),
                  onExit: (PointerExitEvent _) => _setHovered(null),
                  child: Listener(
                    onPointerSignal: _handlePointerSignal,
                    onPointerPanZoomStart: (PointerPanZoomStartEvent _) =>
                        _pinchBaseScale = _viewport.scale,
                    onPointerPanZoomUpdate: (PointerPanZoomUpdateEvent event) {
                      if (event.scale <= 0 || _pinchBaseScale <= 0) return;
                      _applyZoom(
                        event.localPosition,
                        _pinchBaseScale * event.scale / _viewport.scale,
                      );
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (DragStartDetails details) {
                        final AssistantMemoryGraphNode? node = _nodeForDrag(
                          details.localPosition,
                          positions,
                        );
                        NotemarkDragSession.beginDrag();
                        setState(() {
                          _dragging = true;
                          _draggingNodeId = node?.id;
                        });
                        _updateHoverFocus();
                      },
                      onPanEnd: (DragEndDetails _) {
                        NotemarkDragSession.endDrag();
                        setState(() {
                          _dragging = false;
                          _draggingNodeId = null;
                        });
                        _updateHoverFocus();
                      },
                      onPanCancel: () {
                        NotemarkDragSession.endDrag();
                        setState(() {
                          _dragging = false;
                          _draggingNodeId = null;
                        });
                        _updateHoverFocus();
                      },
                      onPanUpdate: (DragUpdateDetails details) {
                        final String? nodeId = _draggingNodeId;
                        if (nodeId == null) {
                          setState(
                            () => _viewport = _viewport.panned(details.delta),
                          );
                          return;
                        }
                        // 节点位移记在画布坐标里：缩放不改变已拖动的相对位置。
                        final Offset delta = details.delta / _viewport.scale;
                        setState(() {
                          _nodeOffsets = <String, Offset>{
                            ..._nodeOffsets,
                            nodeId:
                                (_nodeOffsets[nodeId] ?? Offset.zero) + delta,
                          };
                        });
                      },
                      onTapUp: _handleTapUp,
                      child: CustomPaint(
                        painter: _MemoryGraph2DPainter(
                          graph: widget.graph,
                          positions: positions,
                          radii: _radii,
                          center: center,
                          viewport: _viewport,
                          selectedId: focus.selectedId,
                          hoveredId: focus.hoveredId,
                          hoverPath: hoverPath,
                          hoverFocus: _hoverFocusCurve,
                          showRelations: widget.showRelations,
                          colors: colors,
                        ),
                        size: size,
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: _hoverFocusCurve,
                    builder: (BuildContext context, Widget? child) => Stack(
                      children: <Widget>[
                        for (final ({String id, Rect rect}) label in labelOrder)
                          if (byId[label.id]
                              case final AssistantMemoryGraphNode node)
                            Positioned.fromRect(
                              rect: label.rect,
                              child: Opacity(
                                opacity: labelAlpha(node.id),
                                child: Text(
                                  node.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign:
                                      _labelRightAligned(
                                        label,
                                        node,
                                        positions,
                                        center,
                                      )
                                      ? TextAlign.right
                                      : TextAlign.left,
                                  style:
                                      (_labelStyles[node.id] ??
                                              _labelStyleFor(node, labelStyle))
                                          .copyWith(
                                            color:
                                                node.id == focus.selectedId ||
                                                    node.id == focus.hoveredId
                                                ? colors.onSurface
                                                : node.kind == 'project' ||
                                                      node.kind == 'module'
                                                ? colors.onSurface
                                                : colors.onSurfaceVariant,
                                          ),
                                ),
                              ),
                            ),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: AppSpacing.md,
                right: AppSpacing.sm,
                bottom: AppSpacing.xs,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: <Widget>[
                    Expanded(
                      child: IgnorePointer(
                        child: NotemarkNumeric(
                          memoryGraph2DStats(widget.graph),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    _roundAction('复位视图', 'refresh-ccw', _resetView, colors),
                    const SizedBox(width: AppSpacing.xs),
                    _roundAction(
                      '刷新图谱',
                      'refresh-cw',
                      widget.onRefresh == null
                          ? null
                          : () {
                              // 刷新会重新取数：先清掉手动拖出的节点位移。
                              setState(_clearNodeOffsets);
                              widget.onRefresh!.call();
                            },
                      colors,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _roundAction(
    String tooltip,
    String icon,
    VoidCallback? onPressed,
    ColorScheme colors,
  ) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: LucideIcon(icon, size: 14),
    style: IconButton.styleFrom(
      shape: const CircleBorder(),
      fixedSize: const Size.square(26),
      minimumSize: const Size.square(26),
      padding: EdgeInsets.zero,
      backgroundColor: colors.surfaceContainerHighest,
      foregroundColor: colors.onSurfaceVariant,
      side: BorderSide(
        color: colors.onSurface.withValues(
          alpha: colors.brightness == Brightness.light ? 0.07 : 0.08,
        ),
      ),
    ),
  );
}

/// 二维画布的视图变换：以画布中心为原点的缩放加平移。
///
/// 屏幕坐标 = 中心 + (画布坐标 - 中心) * 缩放 + 平移；缩放锚点由 [zoomedAt]
/// 反解平移得到，指针下的内容在缩放前后保持不动。
@visibleForTesting
class MemoryGraph2DViewport {
  const MemoryGraph2DViewport({this.scale = 1, this.pan = Offset.zero});

  /// 复位后的默认视图。
  static const MemoryGraph2DViewport identity = MemoryGraph2DViewport();

  final double scale;
  final Offset pan;

  Offset toScreen(Offset point, Offset center) =>
      center + (point - center) * scale + pan;

  Offset toCanvas(Offset screen, Offset center) =>
      center + (screen - pan - center) / scale;

  /// 半径随缩放变化，缩放后圆点大小与画布观感一致。
  double radius(double value) => value * scale;

  MemoryGraph2DViewport panned(Offset delta) =>
      MemoryGraph2DViewport(scale: scale, pan: pan + delta);

  /// 以 [focal]（屏幕坐标）为锚点缩放 [factor] 倍，缩放夹在允许范围内。
  MemoryGraph2DViewport zoomedAt({
    required Offset focal,
    required Offset center,
    required double factor,
  }) {
    final double next = (scale * factor).clamp(
      memoryGraph2DMinScale,
      memoryGraph2DMaxScale,
    );
    if (next == scale) return this;
    final double ratio = next / scale;
    final Offset offset = focal - center;
    return MemoryGraph2DViewport(
      scale: next,
      pan: offset - (offset - pan) * ratio,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is MemoryGraph2DViewport &&
      other.scale == scale &&
      other.pan == pan;

  @override
  int get hashCode => Object.hash(scale, pan);
}

/// 滚轮滚动量折算成的缩放倍率：向上滚（负值）放大，向下滚缩小。
@visibleForTesting
double memoryGraph2DZoomFactor(double scrollDelta) =>
    math.exp(-scrollDelta * _zoomSensitivity);

/// 四类计数文案：项目、模块、记忆与其他对象。
@visibleForTesting
String memoryGraph2DStats(AssistantMemoryGraphSnapshot graph) {
  var projects = 0;
  var modules = 0;
  var memories = 0;
  var objects = 0;
  for (final AssistantMemoryGraphNode node in graph.nodes) {
    switch (node.kind) {
      case 'project':
        projects++;
      case 'module':
        modules++;
      default:
        if (node.record != null || _memoryKinds.contains(node.kind)) {
          memories++;
        } else {
          objects++;
        }
    }
  }
  return '$projects 个项目 · $modules 个模块 · $memories 条记忆 · $objects 个对象';
}

/// 节点圆点半径：项目最大，模块按度数在 14~20 之间，记忆 9，实体与代码对象 6~7。
@visibleForTesting
Map<String, double> memoryGraph2DNodeRadii(
  List<AssistantMemoryGraphNode> nodes,
  List<AssistantMemoryGraphEdge> edges,
) {
  final Map<String, int> degrees = <String, int>{};
  for (final AssistantMemoryGraphEdge edge in edges) {
    degrees.update(edge.from, (int count) => count + 1, ifAbsent: () => 1);
    degrees.update(edge.to, (int count) => count + 1, ifAbsent: () => 1);
  }
  final int maxDegree = degrees.values.fold<int>(1, math.max);
  return <String, double>{
    for (final AssistantMemoryGraphNode node in nodes)
      node.id: switch (node.kind) {
        'project' => 22,
        'module' => (14 + 6 * (degrees[node.id] ?? 0) / maxDegree).clamp(
          14,
          20,
        ),
        'entity' => 6,
        'code-file' || 'code-symbol' => 7,
        _ => _memoryKinds.contains(node.kind) ? 9 : 7,
      },
  };
}

/// 节点在图谱里的父节点：项目根 → 模块 → 记忆 → 实体与认知对象。
///
/// 归属类关系（[`项目归属`]、[`模块层级`]、[`记忆归属`]、[`手动归属`]）的起点
/// 是上级；[`模块归类`] 与 [`对象引用`] 的终点是认知对象；[`提及`] 的起点是
/// 实体。没有归属边的模块按自带路径推断父模块，记忆优先挂到路径对应的模块
/// 节点、其次挂到项目的「未分类」，没有模块路径时挂到项目的「未分类」。
/// 推断出的环会被原地拆掉，保证父链有限。
@visibleForTesting
Map<String, String> memoryGraph2DParents({
  required List<AssistantMemoryGraphNode> nodes,
  required List<AssistantMemoryGraphEdge> edges,
}) {
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in nodes) node.id: node,
      };
  final Map<String, String> parents = <String, String>{};
  void link(String child, String parent) {
    if (child == parent) return;
    final AssistantMemoryGraphNode? childNode = byId[child];
    final AssistantMemoryGraphNode? parentNode = byId[parent];
    if (childNode == null || parentNode == null) return;
    if (childNode.kind == 'project' && parentNode.kind == 'project') return;
    parents.putIfAbsent(child, () => parent);
  }

  for (final AssistantMemoryGraphEdge edge in edges) {
    if (_ownershipRelations.contains(edge.relation)) link(edge.to, edge.from);
  }
  for (final AssistantMemoryGraphEdge edge in edges) {
    if (_objectRelations.contains(edge.relation)) link(edge.to, edge.from);
  }
  for (final AssistantMemoryGraphEdge edge in edges) {
    if (edge.relation == _mentionRelation) link(edge.from, edge.to);
  }

  for (final AssistantMemoryGraphNode node in nodes) {
    if (node.kind == 'project' || parents.containsKey(node.id)) continue;
    final String path = _normalizeModulePath(node.module);
    final String root = _projectNodeId(node.projectId);
    if (path.isNotEmpty) {
      final List<String> parts = path.split('/');
      if (parts.length > 1) {
        link(
          node.id,
          _moduleNodeId(
            node.projectId,
            parts.sublist(0, parts.length - 1).join('/'),
          ),
        );
      }
    }
    if (!parents.containsKey(node.id) && byId.containsKey(root)) {
      final String ownModule = _moduleNodeId(node.projectId, path);
      if (node.kind == 'module') {
        link(node.id, root);
      } else if (path.isNotEmpty && byId.containsKey(ownModule)) {
        link(node.id, ownModule);
      } else {
        final String unclassified = _moduleNodeId(
          node.projectId,
          _unclassifiedModuleName,
        );
        link(node.id, byId.containsKey(unclassified) ? unclassified : root);
      }
    }
  }

  for (final String id in parents.keys.toList()) {
    final Set<String> seen = <String>{id};
    String? current = parents[id];
    while (current != null) {
      if (!seen.add(current)) {
        parents.remove(id);
        break;
      }
      current = parents[current];
    }
  }
  return parents;
}

/// 节点的层级分类：0 是项目根，1 是模块，2 是记忆，3 是实体与认知对象。
///
/// 没有父节点的非项目节点按模块层（1）处理；类别未知的节点同样按模块层处理。
/// 散布布局不使用这个分类决定落点，它只作为节点层级信息的查询入口。
@visibleForTesting
Map<String, int> memoryGraph2DLevels({
  required List<AssistantMemoryGraphNode> nodes,
  required Map<String, String> parents,
}) {
  int category(AssistantMemoryGraphNode node) => switch (node.kind) {
    'project' => 0,
    'module' => 1,
    'entity' || 'object' || 'code-file' || 'code-symbol' => 3,
    _ => node.record != null || _memoryKinds.contains(node.kind) ? 2 : 1,
  };
  return <String, int>{
    for (final AssistantMemoryGraphNode node in nodes)
      node.id: node.kind == 'project'
          ? 0
          : parents.containsKey(node.id)
          ? category(node)
          : 1,
  };
}

/// 球面散布布局：项目、模块、记忆与叶子混在同一张球面投影上，节点疏密不均。
///
/// 每个节点按固定视角（[_sphereYaw]、[_spherePitch]）取球面上的采样点，透视让
/// 近处略大、远处略小；投影包围盒在各个方向独立铺满所属簇的可用区域，节点到
/// 簇中心的距离天然有远有近，不排同心环、也不按层级分圈。节点数多时用带弹簧
/// 回拉的成对推开做松弛，保持有机疏密的同时把圆点拉开。多个项目按网格各占一
/// 格，簇内仍是同一套散布；返回的 [anchors] 是各节点入场缓动的起点（簇中心）。
@visibleForTesting
({
  Map<String, Offset> positions,
  Map<String, double> radii,
  Map<String, int> levels,
  Map<String, String> parents,
  Map<String, Offset> anchors,
})
layoutMemoryGraph2D({
  required List<AssistantMemoryGraphNode> nodes,
  required List<AssistantMemoryGraphEdge> edges,
  required Size size,
}) {
  final Map<String, double> baseRadii = memoryGraph2DNodeRadii(nodes, edges);
  final Map<String, String> parents = memoryGraph2DParents(
    nodes: nodes,
    edges: edges,
  );
  final Map<String, int> levels = memoryGraph2DLevels(
    nodes: nodes,
    parents: parents,
  );
  final Map<String, Offset> positions = <String, Offset>{};
  final Map<String, double> radii = <String, double>{};
  final Map<String, Offset> anchors = <String, Offset>{};
  if (nodes.isEmpty || size.isEmpty) {
    return (
      positions: positions,
      radii: baseRadii,
      levels: levels,
      parents: parents,
      anchors: anchors,
    );
  }
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in nodes) node.id: node,
      };
  final List<AssistantMemoryGraphNode> projects =
      <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in nodes)
          if (node.kind == 'project') node,
      ]..sort(
        (AssistantMemoryGraphNode a, AssistantMemoryGraphNode b) =>
            a.id.compareTo(b.id),
      );

  /// 节点所属的项目根：沿父链上溯，其次看节点自带的项目 id。
  String? ownerProject(String id) {
    var current = id;
    for (var step = 0; step < 64; step++) {
      final String? parent = parents[current];
      if (parent == null) break;
      if (byId[parent]?.kind == 'project') return parent;
      current = parent;
    }
    final String projectId = byId[id]?.projectId ?? '';
    if (projectId.isEmpty) return null;
    final String root = _projectNodeId(projectId);
    return byId.containsKey(root) ? root : null;
  }

  // 分簇：每个项目根一簇；完全没有项目时所有节点散布在整幅画布上。
  final List<({String? rootId, List<String> members, Rect box})> clusters =
      <({String? rootId, List<String> members, Rect box})>[];
  if (projects.isEmpty) {
    clusters.add((
      rootId: null,
      members: <String>[
        for (final AssistantMemoryGraphNode node in nodes) node.id,
      ],
      box: Offset.zero & size,
    ));
  } else {
    final Map<String, List<String>> groups = <String, List<String>>{
      for (final AssistantMemoryGraphNode project in projects)
        project.id: <String>[],
    };
    for (final AssistantMemoryGraphNode node in nodes) {
      if (node.kind == 'project') continue;
      final String owner = ownerProject(node.id) ?? projects.first.id;
      groups[owner]?.add(node.id);
    }
    final List<Rect> boxes = _clusterBoxes(size, projects.length);
    for (var index = 0; index < projects.length; index++) {
      final String id = projects[index].id;
      clusters.add((
        rootId: id,
        members: <String>[id, ...?groups[id]],
        box: boxes[index],
      ));
    }
  }

  for (final ({String? rootId, List<String> members, Rect box}) cluster
      in clusters) {
    _scatterCluster(
      cluster: cluster,
      baseRadii: baseRadii,
      positions: positions,
      radii: radii,
      anchors: anchors,
    );
  }

  // 每个圆点都有自己的半径，松弛没覆盖到的节点也给一个，绘制与命中保持一致。
  for (final AssistantMemoryGraphNode node in nodes) {
    radii.putIfAbsent(node.id, () => baseRadii[node.id] ?? 7);
  }
  // 兜底夹取：极小画布上节点中心仍留在画布内。
  for (final String id in positions.keys.toList()) {
    final double radius = radii[id] ?? 7;
    final Offset position = positions[id]!;
    positions[id] = Offset(
      position.dx
          .clamp(radius + 1, math.max(radius + 1, size.width - radius - 1))
          .toDouble(),
      position.dy
          .clamp(radius + 1, math.max(radius + 1, size.height - radius - 1))
          .toDouble(),
    );
  }
  return (
    positions: positions,
    radii: radii,
    levels: levels,
    parents: parents,
    anchors: anchors,
  );
}

/// 在一簇里散布节点：先取球面采样点铺满簇内区域，再松弛到圆点互不重叠。
void _scatterCluster({
  required ({String? rootId, List<String> members, Rect box}) cluster,
  required Map<String, double> baseRadii,
  required Map<String, Offset> positions,
  required Map<String, double> radii,
  required Map<String, Offset> anchors,
}) {
  final List<String> members = <String>[
    for (final String id in cluster.members)
      if (baseRadii.containsKey(id)) id,
  ];
  final Offset anchor = cluster.box.center;
  for (final String id in members) {
    anchors[id] = anchor;
  }
  if (members.isEmpty) return;
  final int count = members.length;
  final double cy = math.cos(_sphereYaw), sy = math.sin(_sphereYaw);
  final double cp = math.cos(_spherePitch), sp = math.sin(_spherePitch);
  ({double x, double y, double depth}) sampleAt(int index) {
    final double y = count <= 1 ? 0 : 1 - index * 2 / (count - 1);
    final double ring = math.sqrt(math.max(0, 1 - y * y));
    final double angle = index * _goldenAngle;
    final double sx = math.cos(angle) * ring;
    final double sz = math.sin(angle) * ring;
    final double rx = sx * cy - sz * sy;
    final double rz = sx * sy + sz * cy;
    final double ry = y * cp - rz * sp;
    final double depth = rz * cp + y * sp;
    final double perspective = 1 / (1 + depth * _perspectiveDepth);
    return (x: rx * perspective, y: ry * perspective, depth: depth);
  }

  // 采样序号按节点 id 的稳定散列分配：项目、模块与叶子的落点交错，不按层级排队。
  final List<String> order = members.toList()
    ..sort((String a, String b) {
      final int byHash = _stableHash(
        '$a#$count',
      ).compareTo(_stableHash('$b#$count'));
      return byHash != 0 ? byHash : a.compareTo(b);
    });
  final Map<String, ({double x, double y, double depth})> samples =
      <String, ({double x, double y, double depth})>{
        for (var index = 0; index < count; index++)
          order[index]: sampleAt(index),
      };

  double maxRadius = 0;
  for (final String id in members) {
    maxRadius = math.max(maxRadius, baseRadii[id] ?? 7);
  }
  final Rect area = _scatterArea(cluster.box, maxRadius);
  double left = double.infinity, top = double.infinity;
  double right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final String id in members) {
    final ({double x, double y, double depth}) sample = samples[id]!;
    left = math.min(left, sample.x);
    right = math.max(right, sample.x);
    top = math.min(top, sample.y);
    bottom = math.max(bottom, sample.y);
  }
  final Map<String, Offset> seeds = <String, Offset>{};
  for (final String id in members) {
    final ({double x, double y, double depth}) sample = samples[id]!;
    // 深度决定轻微的大小变化：近处略大、远处略小，项目始终比模块大。
    radii[id] = math.max(
      4,
      (baseRadii[id] ?? 7) + _depthSizeSpread * sample.depth,
    );
    seeds[id] = Offset(
      _fitAxis(sample.x, left, right - left, area.left, area.width),
      _fitAxis(sample.y, top, bottom - top, area.top, area.height),
    );
  }
  final Map<String, Offset> current = Map<String, Offset>.of(seeds);
  _relaxScatter(
    members: members,
    current: current,
    seeds: seeds,
    radii: radii,
    area: area,
    spring: _scatterSpring,
    push: _scatterPush,
    rounds: _scatterRounds(count),
  );
  _relaxScatter(
    members: members,
    current: current,
    seeds: seeds,
    radii: radii,
    area: area,
    spring: 0,
    push: _settlePush,
    rounds: _settleRounds(count),
  );
  positions.addAll(current);
}

/// 松弛迭代轮数：节点越多每轮越贵，按节点数把总计算量压在固定规模内。
int _scatterRounds(int count) =>
    math.min(_scatterIterations, math.max(40, 2400000 ~/ (count * count)));

/// 无弹簧收尾轮数：同样按节点数限流，大图谱不会拖慢窗口尺寸变化。
int _settleRounds(int count) =>
    math.min(_settleIterations, math.max(12, 900000 ~/ (count * count)));

/// 松弛：每轮先向球面落点回拉，再把相互重叠的圆点成对推开，最后夹回簇内区域。
void _relaxScatter({
  required List<String> members,
  required Map<String, Offset> current,
  required Map<String, Offset> seeds,
  required Map<String, double> radii,
  required Rect area,
  required double spring,
  required double push,
  required int rounds,
}) {
  final int count = members.length;
  for (var round = 0; round < rounds; round++) {
    if (spring > 0) {
      for (final String id in members) {
        current[id] = Offset.lerp(current[id]!, seeds[id]!, spring)!;
      }
    }
    for (var a = 0; a < count; a++) {
      final String idA = members[a];
      for (var b = a + 1; b < count; b++) {
        final String idB = members[b];
        final Offset pa = current[idA]!;
        final Offset pb = current[idB]!;
        final double required = radii[idA]! + radii[idB]! + _nodeGap;
        final Offset delta = pb - pa;
        final double distance = delta.distance;
        if (distance >= required) continue;
        final Offset direction = distance > .001
            ? delta / distance
            : _separationDirection(a, b);
        final double step = (required - distance) * push / 2;
        current[idA] = pa - direction * step;
        current[idB] = pb + direction * step;
      }
    }
    for (final String id in members) {
      final Offset point = current[id]!;
      current[id] = Offset(
        point.dx.clamp(area.left, area.right).toDouble(),
        point.dy.clamp(area.top, area.bottom).toDouble(),
      );
    }
  }
}

/// 簇内可用区域：从簇框内缩画布留白，再让出最大圆点半径，圆点整圆落在簇框内。
Rect _scatterArea(Rect box, double maxRadius) {
  final double inset = math.min(_canvasPadding, box.shortestSide * .16);
  final double margin = math.min(
    maxRadius,
    math.max(1, box.shortestSide - inset * 2) / 4,
  );
  final Rect area = Rect.fromLTRB(
    box.left + inset + margin,
    box.top + inset + margin,
    box.right - inset - margin,
    box.bottom - inset - margin,
  );
  if (area.width >= 2 && area.height >= 2) return area;
  return Rect.fromCenter(center: box.center, width: 2, height: 2);
}

/// 把球面采样坐标按某一轴线性映射到目标区间；采样没有跨度时落在区间中央。
double _fitAxis(
  double value,
  double start,
  double extent,
  double targetStart,
  double targetExtent,
) => extent <= .000001
    ? targetStart + targetExtent / 2
    : targetStart + (value - start) / extent * targetExtent;

/// 两个圆点完全重合时用来推开的方向：由下标推出固定角度，不引入随机数。
Offset _separationDirection(int a, int b) {
  final double angle = (a * 7 + b * 13) * _goldenAngle;
  return Offset(math.cos(angle), math.sin(angle));
}

/// 稳定的字符串散列：同一份图谱每次都得到同一套散布，不依赖随机数。
int _stableHash(String value) {
  var hash = 0x811c9dc5;
  for (final int unit in value.codeUnits) {
    hash = ((hash ^ unit) * 0x01000193) & 0x3fffffff;
  }
  return hash;
}

/// 多项目时按网格均分画布：每个项目根各占一格，簇与簇之间不互相压。
List<Rect> _clusterBoxes(Size size, int count) {
  if (count <= 1) return <Rect>[Offset.zero & size];
  final int columns = math.max(1, math.sqrt(count).ceil());
  final int rows = (count / columns).ceil();
  final double width = size.width / columns;
  final double height = size.height / rows;
  return <Rect>[
    for (var index = 0; index < count; index++)
      Rect.fromLTWH(
        (index % columns) * width,
        (index ~/ columns) * height,
        width,
        height,
      ),
  ];
}

/// 一个待排标签：所属节点、屏幕中心、圆点半径、标签尺寸、优先级、是否必画
/// 与节点中心是否还在画布可视区内。
typedef MemoryGraph2DLabel = ({
  String id,
  Offset center,
  double radius,
  Size size,
  int priority,
  bool required,
  bool visible,
});

/// 拖动平移期间生效的选中与悬停：两者都按空处理。
///
/// 拖动时画面要读成「在搬画布」而不是「在拖元素」，所以不画任何节点的选中与
/// 悬停特效（标签强制显示也按未选中处理）；松手后原样返回，页面级选中状态与
/// 右侧证据侧栏不受影响，也不回调 `onSelect`。
@visibleForTesting
({String? selectedId, String? hoveredId}) memoryGraph2DEffectiveFocus({
  required bool dragging,
  String? selectedId,
  String? hoveredId,
}) => dragging
    ? (selectedId: null, hoveredId: null)
    : (selectedId: selectedId, hoveredId: hoveredId);

/// 悬停高亮路径：路径节点与路径边（边按 from/to/relation 三元组标识）。
typedef MemoryGraph2DHoverPath = ({
  Set<String> nodes,
  Set<(String, String, String)> edges,
});

/// 悬停节点在归属链上的高亮集合。
///
/// 归属父子关系复用 [memoryGraphOwnershipParents]：从悬停节点沿父链上溯到
/// 项目根，再从悬停节点沿子链下探到全部子孙，整条路径上的节点与归属边进入
/// 高亮集合。
///
/// 悬停节点不在任何归属链上（没有父节点，或链顶不是项目根）时退化为「该节点
/// 加全部直接邻居」：此时高亮它相连的所有边，不区分关系类型。
/// [hoveredId] 为空或不在快照里时返回 null，表示没有任何节点需要淡化。
@visibleForTesting
MemoryGraph2DHoverPath? memoryGraph2DHoverPath(
  AssistantMemoryGraphSnapshot graph,
  String? hoveredId,
) {
  if (hoveredId == null) return null;
  final Map<String, AssistantMemoryGraphNode> byId =
      <String, AssistantMemoryGraphNode>{
        for (final AssistantMemoryGraphNode node in graph.nodes) node.id: node,
      };
  final AssistantMemoryGraphNode? hovered = byId[hoveredId];
  if (hovered == null) return null;

  final Set<String> nodes = <String>{hoveredId};
  final Set<(String, String, String)> edges = <(String, String, String)>{};

  // 祖先链：一直向上走到项目根；走不通或成环就退化。
  final Map<String, String> parents = memoryGraphOwnershipParents(graph);
  final List<String> chain = <String>[hoveredId];
  final Set<String> visited = <String>{hoveredId};
  var reachesProject = memoryGraphIsProjectNode(hovered);
  while (!reachesProject) {
    final String? parentId = parents[chain.last];
    if (parentId == null || !visited.add(parentId)) break;
    chain.add(parentId);
    final AssistantMemoryGraphNode? parent = byId[parentId];
    if (parent == null) break;
    reachesProject = memoryGraphIsProjectNode(parent);
  }
  if (!reachesProject) {
    // 退化：该节点与直接邻居，相邻边全部高亮。
    for (final AssistantMemoryGraphEdge edge in graph.edges) {
      if (edge.from != hoveredId && edge.to != hoveredId) continue;
      nodes.add(edge.from == hoveredId ? edge.to : edge.from);
      edges.add((edge.from, edge.to, edge.relation));
    }
    return (nodes: nodes, edges: edges);
  }

  // 祖先链上的父子对：chain[i+1] 是 chain[i] 的父节点。
  nodes.addAll(chain);
  final Set<(String, String)> pairs = <(String, String)>{};
  for (int index = 0; index + 1 < chain.length; index++) {
    pairs.add((chain[index + 1], chain[index]));
  }
  // 悬停节点的全部子孙：沿归属关系逐层展开。
  final Map<String, List<String>> children = memoryGraphOwnershipChildren(
    graph,
  );
  final List<String> queue = <String>[hoveredId];
  final Set<String> seen = <String>{...chain};
  while (queue.isNotEmpty) {
    final String id = queue.removeLast();
    for (final String childId in children[id] ?? const <String>[]) {
      if (!seen.add(childId)) continue;
      nodes.add(childId);
      pairs.add((id, childId));
      queue.add(childId);
    }
  }
  for (final AssistantMemoryGraphEdge edge in graph.edges) {
    if (!memoryGraphLevelRelations.contains(edge.relation)) continue;
    // 「提及」边是实体→记忆，父子方向与边方向相反。
    final bool mention = edge.relation == '提及';
    final (String, String) pair = mention
        ? (edge.to, edge.from)
        : (edge.from, edge.to);
    if (pairs.contains(pair)) edges.add((edge.from, edge.to, edge.relation));
  }
  return (nodes: nodes, edges: edges);
}

/// 高亮/淡化过渡的插值因子：0 = 全部不透明，1 = 滑入淡化终态。
///
/// 悬停路径之外的元素按 [progress] 在 1 与 [dimAlpha] 之间插值；[dimAlpha]
/// 默认取界面使用的淡化目标，便于测试直接断言半程值。
@visibleForTesting
double memoryGraph2DHoverDim(
  double progress, {
  double dimAlpha = _hoverDimAlpha,
}) => 1 - (1 - dimAlpha) * progress.clamp(0.0, 1.0);

/// 标签优先级：选中与悬停最高，其次项目、模块、记忆，实体与认知对象最低。
@visibleForTesting
int memoryGraph2DLabelPriority(
  AssistantMemoryGraphNode node, {
  String? selectedId,
  String? hoveredId,
}) {
  if (node.id == selectedId || node.id == hoveredId) return 4;
  return switch (node.kind) {
    'project' => 3,
    'module' => 2,
    'entity' || 'object' || 'code-file' || 'code-symbol' => 0,
    _ => node.record != null || _memoryKinds.contains(node.kind) ? 1 : 0,
  };
}

/// 标签避让排布：按优先级逐个尝试落位，返回真正要画的标签。
///
/// 每个标签依次尝试「左侧 → 右侧 → 下方 → 上方」，取第一个不冲突的方位。候选位
/// 必须完整落在画布内、不压到底部状态行、不与已画标签相交，也不压到别的圆点。
/// 四个方位都放不下就不画该标签；[MemoryGraph2DLabel.required]（选中与悬停）的
/// 标签始终画，画布内找不到空位时贴着画布边缘落位。节点中心在可视区外
/// （[MemoryGraph2DLabel.visible] 为假）的标签一律不画，它的圆点仍参与避让。
@visibleForTesting
List<({String id, Rect rect})> layoutMemoryGraph2DLabels({
  required List<MemoryGraph2DLabel> items,
  required Size size,
}) {
  final List<MemoryGraph2DLabel> ordered =
      items.where((MemoryGraph2DLabel item) => item.visible).toList()
        ..sort((MemoryGraph2DLabel a, MemoryGraph2DLabel b) {
          if (a.required != b.required) return a.required ? -1 : 1;
          final int byPriority = b.priority.compareTo(a.priority);
          if (byPriority != 0) return byPriority;
          final int byRadius = b.radius.compareTo(a.radius);
          return byRadius != 0 ? byRadius : a.id.compareTo(b.id);
        });
  final List<({String id, Rect rect})> drawn = <({String id, Rect rect})>[];
  final List<Rect> occupied = <Rect>[];
  final double footerTop = math.max(0, size.height - _footerHeight);
  bool insideCanvas(Rect rect) =>
      rect.left >= 0 &&
      rect.top >= 0 &&
      rect.right <= size.width &&
      rect.bottom <= footerTop;
  bool hitsLabel(Rect rect) =>
      occupied.any((Rect placed) => placed.inflate(1).overlaps(rect));
  bool hitsNode(MemoryGraph2DLabel item, Rect rect) => items.any((
    MemoryGraph2DLabel other,
  ) {
    if (other.id == item.id) return false;
    return _circleHitsRect(other.center, other.radius + _labelNodeGap, rect);
  });
  for (final MemoryGraph2DLabel item in ordered) {
    final List<Rect> candidates = _labelCandidates(item);
    Rect? placed;
    for (final Rect rect in candidates) {
      if (!insideCanvas(rect) || hitsLabel(rect) || hitsNode(item, rect)) {
        continue;
      }
      placed = rect;
      break;
    }
    if (placed == null && item.required) {
      // 必画标签：允许压圆点，但尽量不压已画标签，最后贴边兜底。
      for (final Rect rect in candidates) {
        if (hitsLabel(rect)) continue;
        placed = _clampLabel(rect, size, footerTop);
        break;
      }
      placed ??= _clampLabel(candidates.first, size, footerTop);
    }
    if (placed == null) continue;
    occupied.add(placed);
    drawn.add((id: item.id, rect: placed));
  }
  return drawn;
}

/// 一个标签的候选位置：左侧 → 右侧 → 下方 → 上方，取第一个不冲突的位置。
List<Rect> _labelCandidates(MemoryGraph2DLabel item) {
  final double width = item.size.width;
  final double height = item.size.height;
  final Offset center = item.center;
  final double radius = item.radius;
  return <Rect>[
    // 左侧：标签右边缘贴住圆点左边缘。
    Rect.fromLTWH(
      center.dx - radius - _labelGap - width,
      center.dy - height / 2,
      width,
      height,
    ),
    // 右侧：标签左边缘贴住圆点右边缘。
    Rect.fromLTWH(
      center.dx + radius + _labelGap,
      center.dy - height / 2,
      width,
      height,
    ),
    // 下方：标签上边缘贴住圆点下缘。
    Rect.fromLTWH(
      center.dx - width / 2,
      center.dy + radius + _labelGap,
      width,
      height,
    ),
    // 上方：标签下边缘贴住圆点上缘。
    Rect.fromLTWH(
      center.dx - width / 2,
      center.dy - radius - _labelGap - height,
      width,
      height,
    ),
  ];
}

/// 把标签矩形夹进画布并让开底部状态行。
Rect _clampLabel(Rect rect, Size size, double footerTop) {
  final double left = rect.left
      .clamp(0.0, math.max(0, size.width - rect.width))
      .toDouble();
  final double top = rect.top
      .clamp(0.0, math.max(0, footerTop - rect.height))
      .toDouble();
  return Rect.fromLTWH(left, top, rect.width, rect.height);
}

/// 圆点与矩形是否相交：圆心到矩形的最近点距离小于半径即认为压住。
bool _circleHitsRect(Offset center, double radius, Rect rect) {
  final double dx =
      center.dx - center.dx.clamp(rect.left, rect.right).toDouble();
  final double dy =
      center.dy - center.dy.clamp(rect.top, rect.bottom).toDouble();
  return dx * dx + dy * dy < radius * radius;
}

/// 标签文本尺寸：单行、超过 [maxWidth] 省略。
Size _labelSize(
  String title,
  TextStyle style,
  TextScaler scaler,
  double maxWidth,
) {
  final TextPainter painter = TextPainter(
    text: TextSpan(text: title, style: style),
    maxLines: 1,
    ellipsis: '…',
    textDirection: TextDirection.ltr,
    textScaler: scaler,
  )..layout(maxWidth: maxWidth);
  final Size size = Size(painter.width, painter.height);
  painter.dispose();
  return size;
}

/// 标签样式：项目与模块比叶子大一号并加粗，字号不随缩放变化。
TextStyle _labelStyleFor(AssistantMemoryGraphNode node, TextStyle base) {
  final double fontSize = base.fontSize ?? AppTextSize.footnote;
  return switch (node.kind) {
    'project' => base.copyWith(
      fontSize: fontSize + _headingLabelStep,
      fontWeight: FontWeight.w700,
    ),
    'module' => base.copyWith(
      fontSize: fontSize + _headingLabelStep,
      fontWeight: FontWeight.w600,
    ),
    _ => base,
  };
}

/// 标签单行宽度上限：项目与模块的标签比叶子略宽。
double _labelMaxWidthFor(AssistantMemoryGraphNode node) =>
    node.kind == 'project' || node.kind == 'module'
    ? _headingLabelMaxWidth
    : _labelMaxWidth;

/// 给定图谱与画布尺寸时实际会画的标签矩形，坐标是屏幕坐标（默认视图即画布坐标）。
///
/// [viewport] 是当前的缩放平移，用于检查「节点中心移出视口后不画标签」。供测试
/// 直接检查「已画标签互不相交」「标签落在圆点四周」与「选中标签一定在列」。
@visibleForTesting
List<({String id, Rect rect})> memoryGraph2DPlacedLabels({
  required List<AssistantMemoryGraphNode> nodes,
  required List<AssistantMemoryGraphEdge> edges,
  required Size size,
  TextStyle labelStyle = const TextStyle(
    fontSize: AppTextSize.footnote,
    height: 1.2,
  ),
  TextScaler textScaler = TextScaler.noScaling,
  String? selectedId,
  String? hoveredId,
  MemoryGraph2DViewport viewport = MemoryGraph2DViewport.identity,
}) {
  final ({
    Map<String, Offset> positions,
    Map<String, double> radii,
    Map<String, int> levels,
    Map<String, String> parents,
    Map<String, Offset> anchors,
  })
  layout = layoutMemoryGraph2D(nodes: nodes, edges: edges, size: size);
  final Offset center = size.center(Offset.zero);
  final double footerTop = math.max(0, size.height - _footerHeight);
  bool visible(Offset point) =>
      point.dx >= 0 &&
      point.dy >= 0 &&
      point.dx <= size.width &&
      point.dy <= footerTop;
  return layoutMemoryGraph2DLabels(
    items: <MemoryGraph2DLabel>[
      for (final AssistantMemoryGraphNode node in nodes)
        if (layout.positions[node.id] case final Offset position)
          if (viewport.toScreen(position, center) case final Offset screen)
            (
              id: node.id,
              center: screen,
              radius: viewport.radius(layout.radii[node.id] ?? 7),
              size: _labelSize(
                node.title,
                _labelStyleFor(node, labelStyle),
                textScaler,
                _labelMaxWidthFor(node),
              ),
              priority: memoryGraph2DLabelPriority(
                node,
                selectedId: selectedId,
                hoveredId: hoveredId,
              ),
              required: node.id == selectedId || node.id == hoveredId,
              visible: visible(screen),
            ),
    ],
    size: size,
  );
}

/// 圆点、连线与网格的画布绘制；标签由外层按槽位排成文本。
///
/// 悬停路径之外的元素按 [hoverFocus] 的进度淡化；路径本身保持全不透明，边
/// 同时加粗并换成品牌色。选中节点与它的选中特效不受淡化影响。
class _MemoryGraph2DPainter extends CustomPainter {
  _MemoryGraph2DPainter({
    required this.graph,
    required this.positions,
    required this.radii,
    required this.center,
    required this.viewport,
    required this.selectedId,
    required this.hoveredId,
    required this.showRelations,
    required this.colors,
    this.hoverPath,
    this.hoverFocus,
  }) : super(repaint: hoverFocus);

  final AssistantMemoryGraphSnapshot graph;
  final Map<String, Offset> positions;
  final Map<String, double> radii;
  final Offset center;
  final MemoryGraph2DViewport viewport;
  final String? selectedId;
  final String? hoveredId;
  final bool showRelations;
  final ColorScheme colors;

  /// 悬停高亮路径；为空表示没有悬停节点，全部保持不透明。
  final MemoryGraph2DHoverPath? hoverPath;

  /// 淡化过渡进度：0 → 全部不透明，1 → 路径之外到 [_hoverDimAlpha]。
  final Animation<double>? hoverFocus;

  /// 当前淡化插值因子（0 到 1），驱动绘制与标签同步过渡。
  double get _dimProgress => (hoverFocus?.value ?? 0).clamp(0.0, 1.0);

  /// 节点/边的淡化系数：路径内、悬停节点与选中节点为 1，其余向 0.3 过渡。
  double _dimFactorFor(String id) {
    final MemoryGraph2DHoverPath? path = hoverPath;
    if (path == null || _dimProgress <= 0) return 1;
    if (id == selectedId || id == hoveredId || path.nodes.contains(id)) {
      return 1;
    }
    return memoryGraph2DHoverDim(_dimProgress);
  }

  /// 边是否在悬停路径上。
  bool _onHoverPath(AssistantMemoryGraphEdge edge) =>
      hoverPath?.edges.contains((edge.from, edge.to, edge.relation)) ?? false;

  /// 边淡化系数：悬停路径上的边保持不透明，其余淡化；选中节点的一跳边优先。
  double _dimFactorForEdge(AssistantMemoryGraphEdge edge) {
    final MemoryGraph2DHoverPath? path = hoverPath;
    if (path == null || _dimProgress <= 0) return 1;
    if (_onHoverPath(edge)) return 1;
    if (selectedId != null &&
        (edge.from == selectedId || edge.to == selectedId)) {
      return 1;
    }
    return memoryGraph2DHoverDim(_dimProgress);
  }

  Offset _screen(String id) {
    final Offset? position = positions[id];
    return position == null ? Offset.zero : viewport.toScreen(position, center);
  }

  double _radius(String id) => viewport.radius(radii[id] ?? 7);

  /// 节点颜色收敛为单陶土主色与中性灰阶梯，与 3D / 思维导图保持一致。
  Color _kindColor(String kind) => switch (kind) {
    'project' => colors.primary,
    'module' => Color.lerp(colors.surfaceContainerLowest, colors.primary, 0.76)!,
    'fact' => Color.lerp(colors.surfaceContainerLowest, colors.primary, 0.62)!,
    'code-file' => Color.lerp(
      colors.surfaceContainerLowest,
      colors.primary,
      0.48,
    )!,
    'entity' || 'code-symbol' => colors.onSurfaceVariant,
    _ => Color.lerp(colors.surfaceContainerLowest, colors.onSurface, 0.72)!,
  };

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = colors.surfaceContainerLowest,
    );
    final Paint grid = Paint()
      ..color = colors.onSurfaceVariant.withValues(alpha: .16);
    for (double x = _gridSpacing / 2; x < size.width; x += _gridSpacing) {
      for (double y = _gridSpacing / 2; y < size.height; y += _gridSpacing) {
        canvas.drawCircle(Offset(x, y), _gridDotRadius, grid);
      }
    }
    if (showRelations) _paintEdges(canvas);
    _paintNodes(canvas);
  }

  /// 选中节点时高亮它的一跳邻接边，其余连线变淡；悬停路径上的边加粗强调。
  void _paintEdges(Canvas canvas) {
    for (final AssistantMemoryGraphEdge edge in graph.edges) {
      if (!positions.containsKey(edge.from) ||
          !positions.containsKey(edge.to)) {
        continue;
      }
      final Offset from = _screen(edge.from);
      final Offset to = _screen(edge.to);
      final bool active =
          selectedId != null &&
          (edge.from == selectedId || edge.to == selectedId);
      final bool onHoverPath = _onHoverPath(edge);
      final double dim = _dimFactorForEdge(edge);
      double alpha = selectedId == null
          ? .22
          : active
          ? .6
          : .1;
      double width = selectedId == null
          ? .9
          : active
          ? 1.4
          : .8;
      if (onHoverPath) {
        // 悬停路径上的边保持不透明并加粗，其余边随淡化过渡退后。
        alpha = .85;
        width = math.max(width, 1.6);
      }
      final Paint paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = width
        ..color =
            (active || onHoverPath ? colors.primary : colors.onSurfaceVariant)
                .withValues(alpha: (alpha * dim).clamp(0.0, 1.0));
      final double distance = (to - from).distance;
      if (distance < 1) continue;
      final Offset direction = (to - from) / distance;
      final Offset start = from + direction * (_radius(edge.from) + 2);
      final Offset end = to - direction * (_radius(edge.to) + 2);
      final Offset middle = (start + end) / 2;
      final Offset normal = Offset(-direction.dy, direction.dx);
      canvas.drawPath(
        Path()
          ..moveTo(start.dx, start.dy)
          ..quadraticBezierTo(
            middle.dx + normal.dx * (distance * .06),
            middle.dy + normal.dy * (distance * .06),
            end.dx,
            end.dy,
          ),
        paint,
      );
    }
  }

  /// 淡化一个颜色：把自身透明度再乘以 [dim]。
  Color _fade(Color color, double dim) =>
      color.withValues(alpha: (color.a * dim).clamp(0.0, 1.0));

  void _paintNodes(Canvas canvas) {
    final List<AssistantMemoryGraphNode> ordered =
        <AssistantMemoryGraphNode>[...graph.nodes]
          ..sort((AssistantMemoryGraphNode a, AssistantMemoryGraphNode b) {
            final int rankA = a.id == selectedId
                ? 2
                : a.id == hoveredId
                ? 1
                : 0;
            final int rankB = b.id == selectedId
                ? 2
                : b.id == hoveredId
                ? 1
                : 0;
            if (rankA != rankB) return rankA.compareTo(rankB);
            return (radii[b.id] ?? 0).compareTo(radii[a.id] ?? 0);
          });
    for (final AssistantMemoryGraphNode node in ordered) {
      if (!positions.containsKey(node.id)) continue;
      final Offset center = _screen(node.id);
      final double radius = _radius(node.id);
      final bool selected = node.id == selectedId;
      final bool hovered = node.id == hoveredId;
      final bool onHoverPath = hoverPath?.nodes.contains(node.id) ?? false;
      final double dim = _dimFactorFor(node.id);
      final Color color = _kindColor(node.kind);
      if (selected || node.executing) {
        canvas.drawCircle(
          center,
          radius + 5,
          Paint()
            ..color = _fade(
              (selected ? colors.primary : colors.tertiary).withValues(
                alpha: .18,
              ),
              dim,
            ),
        );
      }
      if (node.kind == 'module') {
        // 模块是描边圆：内部留出画布底色，环上取模块配色，与项目实心圆区分。
        canvas.drawCircle(
          center,
          radius,
          Paint()..color = _fade(colors.surfaceContainerLowest, dim),
        );
        canvas.drawCircle(
          center,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = _fade(color, dim),
        );
      } else {
        canvas.drawCircle(center, radius, Paint()..color = _fade(color, dim));
      }
      if (selected || hovered) {
        canvas.drawCircle(
          center,
          radius + 3,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = selected ? 1.6 : 1.1
            ..color = _fade(
              selected ? colors.onSurface : color.withValues(alpha: .8),
              dim,
            ),
        );
      } else if (onHoverPath) {
        // 悬停路径上的节点加强调：外圈品牌色细环，与淡化节点区分。
        canvas.drawCircle(
          center,
          radius + 2.5,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = _fade(colors.primary.withValues(alpha: .55), dim),
        );
      }
      if (node.executing) {
        canvas.drawCircle(
          center,
          radius + 2,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1
            ..color = _fade(colors.tertiary.withValues(alpha: .6), dim),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MemoryGraph2DPainter oldDelegate) =>
      oldDelegate.graph != graph ||
      oldDelegate.positions != positions ||
      oldDelegate.radii != radii ||
      oldDelegate.center != center ||
      oldDelegate.viewport != viewport ||
      oldDelegate.selectedId != selectedId ||
      oldDelegate.hoveredId != hoveredId ||
      oldDelegate.hoverPath != hoverPath ||
      oldDelegate.hoverFocus != hoverFocus ||
      oldDelegate.showRelations != showRelations ||
      oldDelegate.colors != colors;
}
