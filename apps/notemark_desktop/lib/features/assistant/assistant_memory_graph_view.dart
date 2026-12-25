import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 记忆关系的三维投影，支持旋转、缩放、节点命中与执行状态。
class AssistantMemoryGraph3D extends StatefulWidget {
  const AssistantMemoryGraph3D({
    super.key,
    this.modules = const <AssistantMemoryModule>[],
    this.activeModuleId,
    this.graph,
    this.selectedId,
    this.onSelect,
    this.showRelations = true,
    this.onRefresh,
    this.evidenceView = false,
    this.focusLayout = false,
  });
  final List<AssistantMemoryModule> modules;
  final String? activeModuleId;
  final AssistantMemoryGraphSnapshot? graph;
  final String? selectedId;
  final ValueChanged<AssistantMemoryGraphNode>? onSelect;
  final bool showRelations;
  final VoidCallback? onRefresh;
  final bool evidenceView;
  final bool focusLayout;
  @override
  State<AssistantMemoryGraph3D> createState() => _AssistantMemoryGraph3DState();
}

class _AssistantMemoryGraph3DState extends State<AssistantMemoryGraph3D>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  final _GraphViewState _view = _GraphViewState();
  final Map<String, TextPainter> _labels = <String, TextPainter>{};
  late final Listenable _repaint;
  late AssistantMemoryGraphSnapshot _snapshot;
  bool _disableAnimations = false;
  _GraphFit _fit = const _GraphFit.identity();
  Size? _fitSize;
  String? _fitFocusId;
  int _fitNodes = -1;
  bool _fitStale = true;

  AssistantMemoryGraphSnapshot get _graph => _snapshot;

  void _updateSnapshot() {
    _snapshot =
        widget.graph ??
        AssistantMemoryGraphSnapshot.fromRecords(
          modules: widget.modules,
          records: const <AssistantMemoryRecord>[],
        );
  }

  void _clearLabels() {
    for (final TextPainter text in _labels.values) {
      text.dispose();
    }
    _labels.clear();
  }

  /// 聚焦布局要求选中的节点存在于当前快照，缺失时退回总览布局。
  String? _resolveFocusId() {
    final String? selected = widget.focusLayout ? widget.selectedId : null;
    if (selected == null) return null;
    return _graph.nodes.any(
          (AssistantMemoryGraphNode node) => node.id == selected,
        )
        ? selected
        : null;
  }

  /// 只在首次布局、画布尺寸变化、布局模式或节点数变化、以及复位时重新适配。
  ///
  /// 拖拽旋转与滚轮缩放只改视图角度与缩放，不会触发重新适配。
  void _syncFit(Size size, String? focusId) {
    if (!_fitStale &&
        _fitSize == size &&
        _fitFocusId == focusId &&
        _fitNodes == _graph.nodes.length) {
      return;
    }
    _fitStale = false;
    _fitSize = size;
    _fitFocusId = focusId;
    _fitNodes = _graph.nodes.length;
    if (focusId != null) {
      _fit = const _GraphFit.identity();
      return;
    }
    _fit = _fitGraphViewport(
      _sphereSamples(
        _graph.nodes.length,
        _view.yaw,
        _view.pitch,
      ).map((_SphereSample sample) => sample.unit),
      size,
    );
  }

  void _resetView() {
    setState(() {
      _view.reset();
      _fitStale = true;
    });
  }

  @override
  void initState() {
    super.initState();
    _updateSnapshot();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    );
    _repaint = Listenable.merge(<Listenable>[_view, _pulse]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant AssistantMemoryGraph3D oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.graph != widget.graph ||
        oldWidget.modules != widget.modules) {
      _updateSnapshot();
    }
    if (oldWidget.focusLayout != widget.focusLayout ||
        (widget.focusLayout && oldWidget.selectedId != widget.selectedId)) {
      _view.reset();
    }
    _syncPulse();
  }

  void _syncPulse() {
    _disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (!_disableAnimations &&
        (_graph.nodes.any((AssistantMemoryGraphNode node) => node.executing) ||
            widget.activeModuleId != null)) {
      if (!_pulse.isAnimating) _pulse.repeat();
    } else {
      _pulse.stop();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    _view.dispose();
    _clearLabels();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (BuildContext context, BoxConstraints constraints) {
      final Size size = Size(constraints.maxWidth, constraints.maxHeight);
      final AssistantMemoryGraphSnapshot graph = _graph;
      final String? focusId = _resolveFocusId();
      _syncFit(size, focusId);
      _clearLabels();
      return Stack(
        children: <Widget>[
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) {
                NotemarkDragSession.beginDrag();
                setState(() => _view.setDragging(true));
              },
              onPanEnd: (_) {
                NotemarkDragSession.endDrag();
                setState(() => _view.setDragging(false));
              },
              onPanCancel: () {
                NotemarkDragSession.endDrag();
                setState(() => _view.setDragging(false));
              },
              onPanUpdate: (details) {
                if (focusId == null) {
                  _view.rotate(details.delta);
                } else {
                  _view.pan(details.delta);
                }
              },
              onTapUp: (TapUpDetails details) {
                final List<_ProjectedNode> projected = _positions(
                  graph,
                  size,
                  _view,
                  focusId,
                  _fit,
                );
                projected.sort(
                  (
                    _ProjectedNode a,
                    _ProjectedNode b,
                  ) => (a.position - details.localPosition).distanceSquared
                      .compareTo(
                        (b.position - details.localPosition).distanceSquared,
                      ),
                );
                if (projected.isNotEmpty &&
                    (projected.first.position - details.localPosition)
                            .distance <=
                        16) {
                  widget.onSelect?.call(projected.first.node);
                }
              },
              child: NotemarkHoverRegion(
                cursor: _view.dragging
                    ? SystemMouseCursors.grabbing
                    : SystemMouseCursors.grab,
                onHover: (event) => _view.hover(event.localPosition),
                onExit: (_) => _view.hover(null),
                child: Listener(
                  onPointerSignal: (PointerSignalEvent event) {
                    if (event is PointerScrollEvent) {
                      GestureBinding.instance.pointerSignalResolver.register(
                        event,
                        (event) => _view.scale(
                          (event as PointerScrollEvent).scrollDelta.dy,
                        ),
                      );
                    }
                  },
                  child: ClipRect(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _MemoryGraphPainter(
                          graph: graph,
                          view: _view,
                          fit: _fit,
                          pulseAnimation: _pulse,
                          repaint: _repaint,
                          labels: _labels,
                          selectedId: widget.selectedId,
                          activeModuleId: widget.activeModuleId,
                          disableAnimations: _disableAnimations,
                          showRelations: widget.showRelations,
                          evidenceView: widget.evidenceView,
                          focusId: focusId,
                          colors: Theme.of(context).colorScheme,
                          labelStyle:
                              Theme.of(context).textTheme.labelSmall ??
                              const TextStyle(),
                          textScaler: MediaQuery.textScalerOf(context),
                        ),
                        size: size,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (focusId != null)
            Positioned(
              left: AppSpacing.md,
              right: AppSpacing.md,
              top: AppSpacing.sm,
              child: IgnorePointer(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    Text('来自', style: Theme.of(context).textTheme.labelSmall),
                    Text('指向', style: Theme.of(context).textTheme.labelSmall),
                  ],
                ),
              ),
            ),
          if (!widget.evidenceView)
            Positioned(
              left: 14,
              bottom: 12,
              child: IgnorePointer(
                child: Text(
                  '${graph.nodes.where((node) => node.record != null).length} 条记忆',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          Positioned(
            right: 6,
            bottom: 2,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                IconButton(
                  tooltip: '复位视图',
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  padding: EdgeInsets.zero,
                  icon: const LucideIcon('refresh-ccw'),
                  onPressed: _resetView,
                ),
                IconButton(
                  tooltip: '刷新图谱',
                  constraints: const BoxConstraints.tightFor(
                    width: 26,
                    height: 26,
                  ),
                  padding: EdgeInsets.zero,
                  icon: const LucideIcon('refresh-cw'),
                  onPressed: widget.onRefresh,
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

/// 画布中放置节点中心的区域：四周留出节点半径的余量。
///
/// 节点中心落在该区域内时，节点本体完整可见。标签一律挂在节点正下方并被
/// 夹进画布，不在这块区域里预留自己的位置。
@visibleForTesting
Rect memoryGraphViewportRect(Size size) {
  final double inset = min(_graphMargin, size.shortestSide * .18);
  return Rect.fromCenter(
    center: size.center(Offset.zero),
    width: max(1, size.width - inset * 2),
    height: max(1, size.height - inset * 2),
  );
}

/// 节点到画布边缘的最小留白。
const double _graphMargin = 40;

/// 标签与节点圆周之间的间距。
const double _labelGap = 6;

/// 标签背景与文字之间的内边距，四个方向相同。
const double _labelPad = 3;

/// 标签到画布边缘的留白。
const double _labelEdge = 2;

/// 画布底部状态行的高度，标签底边停在它上方。
const double _statusRowHeight = 30;

/// 单个标签的落位：始终放在节点正下方，横向夹在画布内。
///
/// 位置只由节点投影坐标决定，不因为遮挡、其它标签或优先级改到上方、左侧、
/// 右侧，旋转与缩放时标签不会在节点四周跳来跳去。接近底部状态行时整体上移，
/// 让标签底边停在状态行上方。可见性剔除与绘制顺序见
/// [memoryGraphVisibleLabelIds] 与 [layoutMemoryGraphVisibleLabels]。
///
/// 返回与 [items] 等长的矩形列表，下标一一对应；每项是节点中心、节点半径与
/// 标签尺寸。
@visibleForTesting
List<Rect> layoutMemoryGraphLabels({
  required List<(Offset, double, Size)> items,
  required Size size,
}) => <Rect>[
  for (final (Offset center, double radius, Size label) in items)
    _labelBelow(center, radius, label, size),
];

/// [center] 节点正下方的标签落位：横向夹进画布，纵向遇到底部状态行时上移。
Rect _labelBelow(Offset center, double radius, Size label, Size size) {
  final double left = (center.dx - label.width / 2).clamp(
    _labelEdge,
    max(_labelEdge, size.width - _labelEdge - label.width),
  );
  // 标签底边的上限是底部状态行上方一段留白。
  final double limit =
      size.height - _statusRowHeight - _labelEdge - label.height;
  final double top = min(
    center.dy + radius + _labelGap,
    max(_labelEdge, limit),
  );
  return Rect.fromLTWH(left, top, label.width, label.height);
}

/// 节点投影中心到画布边缘允许超出的余量，余量以内仍算可见。
const double _labelCenterSlack = 2;

/// 标签落位的浮点比较容差。
const double _labelFitTolerance = .01;

/// 一个节点标签的判定输入：投影中心、节点半径、深度、优先级与标签尺寸。
///
/// 深度沿用投影的取值，数值越小越靠近观察者。
@visibleForTesting
class MemoryGraphLabelCandidate {
  const MemoryGraphLabelCandidate({
    required this.id,
    required this.center,
    required this.radius,
    required this.depth,
    required this.priority,
    required this.size,
  });

  /// 节点 id，绘制端按它取回文字。
  final String id;

  /// 节点投影中心。
  final Offset center;

  /// 节点圆半径，用于遮挡判定。
  final double radius;

  /// 节点深度，越小越近。
  final double depth;

  /// 绘制与重叠剔除的优先级，数值越大越优先。
  final int priority;

  /// 标签尺寸，文字尺寸加四周内边距。
  final Size size;
}

/// 一个要绘制的标签：节点 id 与最终落位矩形。
@visibleForTesting
class MemoryGraphLabelSlot {
  const MemoryGraphLabelSlot(this.id, this.rect);

  final String id;
  final Rect rect;

  @override
  bool operator ==(Object other) =>
      other is MemoryGraphLabelSlot && other.id == id && other.rect == rect;

  @override
  int get hashCode => Object.hash(id, rect);
}

/// 悬停命中判定的节点：投影中心与深度（数值越小越靠近观察者）。
@visibleForTesting
typedef MemoryGraphHoverCandidate = ({String id, Offset center, double depth});

/// 悬停命中半径，指针落在这个距离内的节点才算被悬停。
const double memoryGraphHoverHitRadius = 14;

/// 两个节点投影重叠时判定「距离相同」的浮点容差。
const double _hoverDistanceTolerance = .01;

/// 指针悬停命中的唯一节点。
///
/// 先取屏幕距离最近的节点；两个节点圆心距指针一样近（投影重叠）时取更近
/// （深度更小、画在更上层）的那个，因此重叠区域只会高亮一个节点。
/// 指针为空（移出画布或正在拖动旋转）时不命中任何节点。
@visibleForTesting
String? memoryGraphHoveredNodeId({
  required List<MemoryGraphHoverCandidate> candidates,
  required Offset? pointer,
  double hitRadius = memoryGraphHoverHitRadius,
}) {
  if (pointer == null) return null;
  final double limit = hitRadius * hitRadius;
  String? hitId;
  double hitDistance = double.infinity;
  double hitDepth = double.infinity;
  for (final MemoryGraphHoverCandidate candidate in candidates) {
    final double distance = (pointer - candidate.center).distanceSquared;
    if (distance > limit) continue;
    final bool closer =
        distance < hitDistance - _hoverDistanceTolerance ||
        (distance - hitDistance).abs() <= _hoverDistanceTolerance &&
            candidate.depth < hitDepth;
    if (hitId == null || closer) {
      hitId = candidate.id;
      hitDistance = distance;
      hitDepth = candidate.depth;
    }
  }
  return hitId;
}

/// 可见标签的节点 id，按绘制顺序（远 → 近）排列。
///
/// 只包含满足以下条件的标签：节点投影中心仍在画布内（允许 [_labelCenterSlack]
/// 的余量）、没有被更近的节点圆盖住大半、按 [_labelBelow] 落位后仍能放进画布。
/// [selectedId] 指向的节点不受遮挡判定约束，贴边时标签夹进画布照常显示。
/// 标签矩形之间的重叠剔除见 [layoutMemoryGraphVisibleLabels]，这里只做可见性判定。
@visibleForTesting
List<String> memoryGraphVisibleLabelIds({
  required List<MemoryGraphLabelCandidate> candidates,
  required Size size,
  String? selectedId,
}) => <String>[
  for (final _VisibleLabel label in _visibleLabels(
    candidates: candidates,
    size: size,
    selectedId: selectedId,
  ))
    label.candidate.id,
];

/// 可见标签的落位与绘制顺序：先剔除与更高优先级标签重叠的标签，再按深度从
/// 远到近排出顺序，近处的标签后画、盖住远处的标签。
///
/// [selectedId] 与 [hoveredId] 指向的标签不会被重叠剔除；[selectedId] 指向的
/// 标签同时不受遮挡判定约束。同一位置冲突时只保留优先级高者，优先级相同时都
/// 保留，由绘制顺序决定前后。落位规则与 [layoutMemoryGraphLabels] 相同：标签
/// 固定在节点下方，越界时夹进画布，夹完仍放不下就不画。[limit] 按优先级保留
/// 靠前的若干个标签。
@visibleForTesting
List<MemoryGraphLabelSlot> layoutMemoryGraphVisibleLabels({
  required List<MemoryGraphLabelCandidate> candidates,
  required Size size,
  String? selectedId,
  String? hoveredId,
  int? limit,
}) {
  List<_VisibleLabel> visible = _visibleLabels(
    candidates: candidates,
    size: size,
    selectedId: selectedId,
  );
  if (limit != null && visible.length > limit) {
    visible = (visible.toList()..sort(_labelPriorityOrder))
        .take(limit)
        .toList();
  }
  // 优先级高的先落位，低优先级标签与已保留的高优先级标签重叠时被剔除。
  final List<_VisibleLabel> ordered = visible.toList()
    ..sort(_labelPriorityOrder);
  final List<_VisibleLabel> kept = <_VisibleLabel>[];
  for (final _VisibleLabel label in ordered) {
    final bool mustKeep =
        label.candidate.id == selectedId || label.candidate.id == hoveredId;
    if (!mustKeep &&
        kept.any(
          (_VisibleLabel other) =>
              other.candidate.priority > label.candidate.priority &&
              other.rect.overlaps(label.rect),
        )) {
      continue;
    }
    kept.add(label);
  }
  kept.sort(_labelDrawOrder);
  return <MemoryGraphLabelSlot>[
    for (final _VisibleLabel label in kept)
      MemoryGraphLabelSlot(label.candidate.id, label.rect),
  ];
}

/// 一条可见标签：候选节点与它落位后的矩形。
typedef _VisibleLabel = ({MemoryGraphLabelCandidate candidate, Rect rect});

/// 通过可见性判定、且落位后能放进画布的标签，按绘制顺序（远 → 近）排列。
List<_VisibleLabel> _visibleLabels({
  required List<MemoryGraphLabelCandidate> candidates,
  required Size size,
  String? selectedId,
}) {
  final List<_VisibleLabel> visible = <_VisibleLabel>[];
  for (final MemoryGraphLabelCandidate candidate in candidates) {
    if (!_labelCenterVisible(candidate.center, size)) continue;
    if (candidate.id != selectedId &&
        _labelOccludedByCloserNode(candidate, candidates)) {
      continue;
    }
    final Rect rect = _labelBelow(
      candidate.center,
      candidate.radius,
      candidate.size,
      size,
    );
    if (!_labelFits(size, rect)) continue;
    visible.add((candidate: candidate, rect: rect));
  }
  visible.sort(_labelDrawOrder);
  return visible;
}

/// 节点投影中心是否仍在画布可视区内，边缘留 [_labelCenterSlack] 的余量。
bool _labelCenterVisible(Offset center, Size size) =>
    center.dx >= -_labelCenterSlack &&
    center.dx <= size.width + _labelCenterSlack &&
    center.dy >= -_labelCenterSlack &&
    center.dy <= size.height + _labelCenterSlack;

/// [candidate] 的圆是否被更近的节点盖住大半。
///
/// 对每个更近的节点 B，圆心距不超过 B 半径加 [candidate] 半径的一半时，
/// 认为 [candidate] 已被遮挡。
bool _labelOccludedByCloserNode(
  MemoryGraphLabelCandidate candidate,
  List<MemoryGraphLabelCandidate> candidates,
) {
  final double reach = candidate.radius * .5;
  for (final MemoryGraphLabelCandidate other in candidates) {
    if (other.depth >= candidate.depth) continue;
    if ((other.center - candidate.center).distance <= other.radius + reach) {
      return true;
    }
  }
  return false;
}

/// 标签是否完整落在画布内、且不压底部 30 像素状态行。
bool _labelFits(Size size, Rect rect) =>
    rect.left >= -_labelFitTolerance &&
    rect.top >= -_labelFitTolerance &&
    rect.right <= size.width - _labelEdge + _labelFitTolerance &&
    rect.bottom <= size.height - _statusRowHeight + _labelFitTolerance;

/// 绘制顺序：远的先画、近的后画；深度相同时优先级低的先画，最后按 id 稳定排序。
int _labelDrawOrder(_VisibleLabel a, _VisibleLabel b) {
  final int byDepth = b.candidate.depth.compareTo(a.candidate.depth);
  if (byDepth != 0) return byDepth;
  final int byPriority = a.candidate.priority.compareTo(b.candidate.priority);
  if (byPriority != 0) return byPriority;
  return a.candidate.id.compareTo(b.candidate.id);
}

/// 优先级顺序：优先级高的在前，其次近的在前，最后按 id 稳定排序。
int _labelPriorityOrder(_VisibleLabel a, _VisibleLabel b) {
  final int byPriority = b.candidate.priority.compareTo(a.candidate.priority);
  if (byPriority != 0) return byPriority;
  final int byDepth = a.candidate.depth.compareTo(b.candidate.depth);
  if (byDepth != 0) return byDepth;
  return a.candidate.id.compareTo(b.candidate.id);
}

/// 标签优先级：选中 > 悬停/执行中 > 项目 > 模块 > 记忆 > 实体/对象。
///
/// 优先级只决定重叠时保留谁与同深度标签的前后层次，不改变标签相对节点的位置。
int _labelPriority(
  String kind, {
  required bool selected,
  required bool active,
}) {
  if (selected) return 5;
  if (active) return 4;
  return switch (kind) {
    'project' => 3,
    'module' => 2,
    'entity' || 'object' || 'code-file' || 'code-symbol' => 0,
    _ => 1,
  };
}

/// 内容包围盒占画布短边的比例上限，稀疏图谱不会被拉伸到贴满画布。
const double _maxFitRatio = .42;

/// 透视强度：深度越正越远，投影按此系数收缩。
const double _perspectiveDepth = .45;

/// 包围盒在某方向上小于该值时视为没有跨度，缩放改由另一方向决定。
const double _minExtent = .001;

/// 聚焦布局的列距上限与行距。
const double _focusLane = 128;
const double _focusRowGap = 44;

/// 内容适配结果：单位空间坐标缩放 [scale] 后以 [boundsCenter] 对齐 [anchor]。
class _GraphFit {
  const _GraphFit({
    required this.scale,
    required this.anchor,
    required this.boundsCenter,
  });

  /// 未适配时的单位投影，聚焦布局直接按像素排布，不使用适配结果。
  const _GraphFit.identity()
    : scale = 1,
      anchor = Offset.zero,
      boundsCenter = Offset.zero;

  final double scale;
  final Offset anchor;
  final Offset boundsCenter;

  Offset map(Offset unit, double zoom) =>
      anchor + (unit - boundsCenter) * (scale * zoom);

  @override
  bool operator ==(Object other) =>
      other is _GraphFit &&
      other.scale == scale &&
      other.anchor == anchor &&
      other.boundsCenter == boundsCenter;

  @override
  int get hashCode => Object.hash(scale, anchor, boundsCenter);
}

/// 球面上的节点位置：单位坐标由包围盒换算，深度用于远近排序与半径衰减。
class _SphereSample {
  const _SphereSample(this.unit, this.depth);
  final Offset unit;
  final double depth;
}

/// 把一组单位空间坐标等比缩放并居中到画布的可用区域。
_GraphFit _fitGraphViewport(Iterable<Offset> units, Size size) {
  final Rect area = memoryGraphViewportRect(size);
  final Rect bounds = _boundsOf(units);
  return _GraphFit(
    scale: _fitScale(bounds, area),
    anchor: area.center,
    boundsCenter: bounds.center,
  );
}

double _fitScale(Rect bounds, Rect area) {
  final double horizontal = bounds.width > _minExtent
      ? area.width / bounds.width
      : double.infinity;
  final double vertical = bounds.height > _minExtent
      ? area.height / bounds.height
      : double.infinity;
  final double fitted = min(horizontal, vertical);
  // 所有节点共点重合时包围盒没有跨度，缩放不影响落点，取固定比例即可。
  if (!fitted.isFinite) return area.shortestSide * .5;
  return min(fitted, area.shortestSide * _maxFitRatio);
}

Rect _boundsOf(Iterable<Offset> units) {
  double left = double.infinity, top = double.infinity;
  double right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final Offset unit in units) {
    left = min(left, unit.dx);
    right = max(right, unit.dx);
    top = min(top, unit.dy);
    bottom = max(bottom, unit.dy);
  }
  if (!left.isFinite) return Rect.zero;
  return Rect.fromLTRB(left, top, right, bottom);
}

/// 把 [count] 个节点按等面积球面分布投影到单位空间。
List<_SphereSample> _sphereSamples(int count, double yaw, double pitch) {
  final double cy = cos(yaw), sy = sin(yaw), cp = cos(pitch), sp = sin(pitch);
  final List<_SphereSample> samples = <_SphereSample>[];
  for (var index = 0; index < count; index++) {
    final double y = count <= 1 ? 0 : 1 - index * 2 / (count - 1);
    final double ring = sqrt(max(0, 1 - y * y));
    final double angle = index * pi * (3 - sqrt(5));
    final double x = cos(angle) * ring, z = sin(angle) * ring;
    final double rx = x * cy - z * sy, rz = x * sy + z * cy;
    final double ry = y * cp - rz * sp, depth = rz * cp + y * sp;
    final double perspective = 1 / (1 + depth * _perspectiveDepth);
    samples.add(
      _SphereSample(Offset(rx * perspective, ry * perspective), depth),
    );
  }
  return samples;
}

/// 总览布局的节点投影：适配结果保证节点落在可用区域内，[zoom] 由用户滚动改变。
List<_ProjectedNode> _overviewPositions(
  List<AssistantMemoryGraphNode> nodes,
  _GraphFit fit,
  double yaw,
  double pitch,
  double zoom,
  Offset pan,
) {
  final List<_SphereSample> samples = _sphereSamples(nodes.length, yaw, pitch);
  return <_ProjectedNode>[
    for (int index = 0; index < nodes.length; index++)
      _ProjectedNode(
        nodes[index],
        fit.map(samples[index].unit, zoom) + pan,
        samples[index].depth,
      ),
  ];
}

/// 总览模式的节点投影：先按画布适配，再叠加用户缩放与平移。
///
/// 绘制与命中共用该坐标。
@visibleForTesting
List<Offset> projectMemoryGraphNodes(
  List<AssistantMemoryGraphNode> nodes,
  Size size, {
  double yaw = .6,
  double pitch = .3,
  double zoom = 1,
}) => <Offset>[
  for (final _ProjectedNode item in _overviewPositions(
    nodes,
    _fitGraphViewport(
      _sphereSamples(
        nodes.length,
        yaw,
        pitch,
      ).map((_SphereSample sample) => sample.unit),
      size,
    ),
    yaw,
    pitch,
    zoom,
    Offset.zero,
  ))
    item.position,
];

/// 聚焦模式的节点投影：焦点居中，指向它的邻居排在左列、其余邻居排在右列。
///
/// 列距与行距由画布可用区域给出，[zoom] 与 [pan] 是用户在聚焦视图里的缩放和平移。
@visibleForTesting
List<Offset> projectMemoryGraphFocusNodes(
  AssistantMemoryGraphSnapshot graph,
  Size size,
  String? focusId, {
  double zoom = 1,
  Offset pan = Offset.zero,
}) {
  final AssistantMemoryGraphNode? focus = graph.nodes
      .where((node) => node.id == focusId)
      .firstOrNull;
  if (focus == null) {
    return projectMemoryGraphNodes(graph.nodes, size, zoom: zoom);
  }
  return <Offset>[
    for (final _ProjectedNode item in _focusPositions(
      graph,
      size,
      focus,
      zoom,
      pan,
    ))
      item.position,
  ];
}

List<_ProjectedNode> _focusPositions(
  AssistantMemoryGraphSnapshot graph,
  Size size,
  AssistantMemoryGraphNode focus,
  double zoom,
  Offset pan,
) {
  final Rect area = memoryGraphViewportRect(size);
  final Offset center = area.center + pan;
  final Set<String> incoming = <String>{
    for (final AssistantMemoryGraphEdge edge in graph.edges)
      if (edge.to == focus.id) edge.from,
  };
  final List<AssistantMemoryGraphNode> left = <AssistantMemoryGraphNode>[];
  final List<AssistantMemoryGraphNode> right = <AssistantMemoryGraphNode>[];
  for (final AssistantMemoryGraphNode node in graph.nodes) {
    if (node.id == focus.id) continue;
    (incoming.contains(node.id) ? left : right).add(node);
  }
  final double lane = min(_focusLane, area.width / 2) * zoom;
  Iterable<_ProjectedNode> arrange(
    List<AssistantMemoryGraphNode> nodes,
    double dx,
  ) sync* {
    final double span =
        min(area.height, max(0, nodes.length - 1) * _focusRowGap) * zoom;
    for (int index = 0; index < nodes.length; index++) {
      final double ratio = nodes.length == 1
          ? 0
          : index / (nodes.length - 1) - .5;
      yield _ProjectedNode(nodes[index], center + Offset(dx, span * ratio), 0);
    }
  }

  return <_ProjectedNode>[
    ...arrange(left, -lane),
    ...arrange(right, lane),
    _ProjectedNode(focus, center, -1),
  ];
}

List<_ProjectedNode> _positions(
  AssistantMemoryGraphSnapshot graph,
  Size size,
  _GraphViewState view,
  String? focusId,
  _GraphFit fit,
) {
  final AssistantMemoryGraphNode? focus = graph.nodes
      .where((node) => node.id == focusId)
      .firstOrNull;
  if (focus == null) {
    return _overviewPositions(
      graph.nodes,
      fit,
      view.yaw,
      view.pitch,
      view.zoom,
      view.panOffset,
    );
  }
  return _focusPositions(graph, size, focus, view.zoom, view.panOffset);
}

/// 相机旋转的下一帧角度：俯仰与偏航都不设上限，可以一直翻转下去。
///
/// 投影只用角度的 sin/cos，把角度归一到一圈内与直接累加完全等价，因此不会出现
/// 视觉跳变，同时避免长时间拖拽后数值过大损失精度。
@visibleForTesting
({double yaw, double pitch}) nextGraphRotation({
  required double yaw,
  required double pitch,
  required Offset delta,
}) => (
  yaw: _wrapTurn(yaw + delta.dx * .008),
  pitch: _wrapTurn(pitch + delta.dy * .008),
);

/// 把一个角度归一到 (-π, π]，与不归一在三角投影上等价。
double _wrapTurn(double value) {
  const double turn = 2 * pi;
  final double wrapped = value % turn;
  if (wrapped > pi) return wrapped - turn;
  if (wrapped < -pi) return wrapped + turn;
  return wrapped;
}

/// 拖动旋转期间生效的选中节点：拖动中按未选中处理。
///
/// 旋转画布时画面要读成「在转画布」而不是「在拖元素」，所以不画选中环、不加
/// 节点半径、不强调边、也不强制显示选中标签；松手后原样返回，页面级选中状态
/// 与聚焦布局不受影响。
@visibleForTesting
String? memoryGraphEffectiveSelectedId({
  required bool dragging,
  String? selectedId,
}) => dragging ? null : selectedId;

class _GraphViewState extends ChangeNotifier {
  double yaw = .6, pitch = .3, zoom = 1;
  Offset panOffset = Offset.zero;
  Offset? pointer;
  bool dragging = false;

  void pan(Offset delta) {
    panOffset += delta;
    notifyListeners();
  }

  void rotate(Offset delta) {
    final ({double yaw, double pitch}) next = nextGraphRotation(
      yaw: yaw,
      pitch: pitch,
      delta: delta,
    );
    yaw = next.yaw;
    pitch = next.pitch;
    notifyListeners();
  }

  void reset() {
    yaw = .6;
    pitch = .3;
    zoom = 1;
    panOffset = Offset.zero;
    pointer = null;
    notifyListeners();
  }

  void scale(double delta) {
    final double next = (zoom * exp(-delta * .001)).clamp(.2, 4);
    if (next == zoom) return;
    zoom = next;
    notifyListeners();
  }

  void hover(Offset? value) {
    if (pointer == value) return;
    pointer = value;
    notifyListeners();
  }

  void setDragging(bool value) {
    if (dragging == value) return;
    dragging = value;
    notifyListeners();
  }
}

class _MemoryGraphPainter extends CustomPainter {
  _MemoryGraphPainter({
    required this.graph,
    required this.view,
    required this.fit,
    required this.pulseAnimation,
    required this.labels,
    required Listenable repaint,
    required this.disableAnimations,
    required this.colors,
    required this.labelStyle,
    required this.showRelations,
    required this.evidenceView,
    required this.textScaler,
    this.focusId,
    this.selectedId,
    this.activeModuleId,
  }) : super(repaint: repaint);
  final AssistantMemoryGraphSnapshot graph;
  final String? focusId;
  final String? selectedId;
  final String? activeModuleId;
  final _GraphViewState view;
  final _GraphFit fit;
  final Animation<double> pulseAnimation;
  final Map<String, TextPainter> labels;
  double get pulse => pulseAnimation.value;
  Offset? get pointer => view.dragging ? null : view.pointer;

  /// 绘制用的选中节点：拖动旋转中按未选中处理。
  String? get effectiveSelectedId => memoryGraphEffectiveSelectedId(
    dragging: view.dragging,
    selectedId: selectedId,
  );
  final bool disableAnimations;
  final ColorScheme colors;
  final TextStyle labelStyle;
  final TextScaler textScaler;
  final bool showRelations;
  final bool evidenceView;

  @override
  void paint(Canvas canvas, Size size) {
    if (evidenceView) _paintGrid(canvas, size);
    final List<_ProjectedNode> projected = _positions(
      graph,
      size,
      view,
      focusId,
      fit,
    );
    final Map<String, _ProjectedNode> byId = <String, _ProjectedNode>{
      for (final _ProjectedNode node in projected) node.node.id: node,
    };
    final Map<String, int> degrees = <String, int>{};
    for (final AssistantMemoryGraphEdge edge in graph.edges) {
      degrees.update(edge.from, (int count) => count + 1, ifAbsent: () => 1);
      degrees.update(edge.to, (int count) => count + 1, ifAbsent: () => 1);
    }
    final String? effectiveSelected = effectiveSelectedId;
    double radius(_ProjectedNode item) =>
        (item.node.id == effectiveSelected
            ? 10.0
            : item.node.kind == 'module'
            ? min(12.0, 7.0 + (degrees[item.node.id] ?? 0) / 2)
            : evidenceView
            ? 5.5
            : 4.0) *
        (1 - item.depth * 0.15);

    if (showRelations) {
      for (final AssistantMemoryGraphEdge edge in graph.edges) {
        final _ProjectedNode? from = byId[edge.from];
        final _ProjectedNode? to = byId[edge.to];
        if (from == null || to == null) continue;
        final bool focused =
            from.node.id == effectiveSelected ||
            to.node.id == effectiveSelected;
        final Color color = switch (edge.relation) {
          '对象引用' => Color.lerp(
            colors.surfaceContainerLowest,
            colors.primary,
            0.58,
          )!,
          '调用' => colors.primary,
          _ when focused => colors.primary,
          _ => colors.onSurfaceVariant,
        };
        final Paint line = Paint()
          ..strokeWidth = focused ? 1.6 : 0.8
          ..color = color.withValues(
            alpha: focused
                ? .8
                : evidenceView
                ? .34
                : .18,
          );
        if (evidenceView && (focused || edge.relation == '对象引用')) {
          _paintArrow(
            canvas,
            from.position,
            to.position,
            radius(from),
            radius(to),
            line,
            dashed: edge.relation == '对象引用',
          );
        } else {
          canvas.drawLine(from.position, to.position, line);
        }
      }
    }
    projected.sort((a, b) => b.depth.compareTo(a.depth));
    final List<MemoryGraphLabelCandidate> candidates =
        <MemoryGraphLabelCandidate>[];
    // 悬停只命中一个节点：投影重叠时取画在最上层（离相机最近）的那个，
    // 避免重叠区域同时给两个节点画高亮。
    final String? hoveredId = memoryGraphHoveredNodeId(
      candidates: <MemoryGraphHoverCandidate>[
        for (final _ProjectedNode item in projected)
          (id: item.node.id, center: item.position, depth: item.depth),
      ],
      pointer: pointer,
    );
    for (final _ProjectedNode item in projected) {
      final AssistantMemoryGraphNode node = item.node;
      final bool executing = node.executing || node.id == activeModuleId;
      final bool hovered = node.id == hoveredId;
      final bool selected = node.id == effectiveSelected;
      final Color color = executing
          ? colors.primary
          : switch (node.kind) {
              'project' => colors.primary,
              'module' => Color.lerp(
                colors.surfaceContainerLowest,
                colors.primary,
                0.76,
              )!,
              'fact' => Color.lerp(
                colors.surfaceContainerLowest,
                colors.primary,
                0.62,
              )!,
              'code-file' => Color.lerp(
                colors.surfaceContainerLowest,
                colors.primary,
                0.48,
              )!,
              'entity' || 'code-symbol' => colors.onSurfaceVariant,
              _ => Color.lerp(
                colors.surfaceContainerLowest,
                colors.onSurface,
                0.72,
              )!,
            };
      final double r = radius(item);
      if (executing && !disableAnimations) {
        canvas.drawCircle(
          item.position,
          r + 3 + sin(pulse * pi * 2) * 2,
          Paint()..color = color.withValues(alpha: 0.25),
        );
      }
      _paintNode(canvas, item.position, node.kind, r, color);
      if (selected || hovered || executing) {
        canvas.drawCircle(
          item.position,
          r + 4,
          Paint()
            ..color = selected ? colors.onSurface : color
            ..style = PaintingStyle.stroke
            ..strokeWidth = selected ? 1.5 : 1,
        );
      }
      candidates.add(
        MemoryGraphLabelCandidate(
          id: node.id,
          center: item.position,
          radius: r,
          depth: item.depth,
          priority: _labelPriority(
            node.kind,
            selected: selected,
            active: executing || hovered,
          ),
          size: _measureLabel(node),
        ),
      );
    }
    _paintLabels(canvas, size, candidates, byId, hoveredId, effectiveSelected);
  }

  void _paintGrid(Canvas canvas, Size size) {
    final Paint dot = Paint()
      ..color = colors.onSurfaceVariant.withValues(alpha: .16);
    const double spacing = 24;
    final Offset shift = focusId == null ? Offset.zero : view.panOffset;
    for (
      double x = (size.width / 2 + shift.dx) % spacing;
      x < size.width;
      x += spacing
    ) {
      for (
        double y = (size.height / 2 + shift.dy) % spacing;
        y < size.height;
        y += spacing
      ) {
        canvas.drawCircle(Offset(x, y), .85, dot);
      }
    }
  }

  void _paintNode(
    Canvas canvas,
    Offset position,
    String kind,
    double radius,
    Color color,
  ) {
    final Paint fill = Paint()..color = color;
    switch (kind) {
      case 'code-file':
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCircle(center: position, radius: radius),
            const Radius.circular(3),
          ),
          fill,
        );
      case 'code-symbol' || 'entity':
        canvas.drawPath(
          Path()
            ..moveTo(position.dx, position.dy - radius)
            ..lineTo(position.dx + radius, position.dy)
            ..lineTo(position.dx, position.dy + radius)
            ..lineTo(position.dx - radius, position.dy)
            ..close(),
          fill,
        );
      case 'module':
        canvas.drawCircle(position, radius, Paint()..color = colors.surface);
        canvas.drawCircle(
          position,
          radius,
          fill
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      default:
        canvas.drawCircle(position, radius, fill);
    }
  }

  static void _paintArrow(
    Canvas canvas,
    Offset from,
    Offset to,
    double fromRadius,
    double toRadius,
    Paint paint, {
    required bool dashed,
  }) {
    final Offset delta = to - from;
    final double distance = delta.distance;
    if (distance <= fromRadius + toRadius + 10) return;
    final Offset unit = delta / distance;
    final Offset start = from + unit * (fromRadius + 3);
    final Offset end = to - unit * (toRadius + 5);
    final double length = (end - start).distance;
    if (dashed) {
      for (double step = 0; step < length; step += 8) {
        canvas.drawLine(
          start + unit * step,
          start + unit * min(step + 4, length),
          paint,
        );
      }
    } else {
      canvas.drawLine(start, end, paint);
    }
    final Offset cross = Offset(-unit.dy, unit.dx);
    canvas.drawLine(end, end - unit * 6 + cross * 3, paint);
    canvas.drawLine(end, end - unit * 6 - cross * 3, paint);
  }

  /// 只为可见节点画标签，按远 → 近绘制，近处的标签盖住远处的标签。
  ///
  /// 可见性、落位、重叠剔除与绘制顺序都由 [layoutMemoryGraphVisibleLabels]
  /// 给出；这里只负责取回文字并落笔。标签固定在节点下方，不因遮挡换到其它方向。
  void _paintLabels(
    Canvas canvas,
    Size size,
    List<MemoryGraphLabelCandidate> candidates,
    Map<String, _ProjectedNode> byId,
    String? hoveredId,
    String? selected,
  ) {
    final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
      candidates: candidates,
      size: size,
      selectedId: selected,
      hoveredId: hoveredId,
      limit: evidenceView ? 24 : null,
    );
    for (final MemoryGraphLabelSlot slot in slots) {
      final _ProjectedNode? item = byId[slot.id];
      if (item == null) continue;
      canvas.drawRRect(
        RRect.fromRectAndRadius(slot.rect, const Radius.circular(4)),
        Paint()..color = colors.surface.withValues(alpha: 0.86),
      );
      _labelText(
        item.node,
      ).paint(canvas, slot.rect.topLeft + const Offset(_labelPad, _labelPad));
    }
  }

  TextPainter _labelText(AssistantMemoryGraphNode node) => labels.putIfAbsent(
    node.id,
    () => TextPainter(
      text: TextSpan(
        text: node.title,
        style: labelStyle.copyWith(fontSize: 12, color: colors.onSurface),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout(maxWidth: 132),
  );

  /// 标签尺寸＝文字尺寸＋四周内边距，背景矩形与文字都按这个尺寸落位。
  Size _measureLabel(AssistantMemoryGraphNode node) {
    final TextPainter text = _labelText(node);
    return Size(text.width + _labelPad * 2, text.height + _labelPad * 2);
  }

  @override
  bool shouldRepaint(covariant _MemoryGraphPainter oldDelegate) =>
      graph != oldDelegate.graph ||
      view != oldDelegate.view ||
      fit != oldDelegate.fit ||
      activeModuleId != oldDelegate.activeModuleId ||
      disableAnimations != oldDelegate.disableAnimations ||
      selectedId != oldDelegate.selectedId ||
      focusId != oldDelegate.focusId ||
      evidenceView != oldDelegate.evidenceView ||
      colors != oldDelegate.colors ||
      labelStyle != oldDelegate.labelStyle ||
      showRelations != oldDelegate.showRelations ||
      textScaler != oldDelegate.textScaler;
}

class _ProjectedNode {
  const _ProjectedNode(this.node, this.position, this.depth);
  final AssistantMemoryGraphNode node;
  final Offset position;
  final double depth;
}
