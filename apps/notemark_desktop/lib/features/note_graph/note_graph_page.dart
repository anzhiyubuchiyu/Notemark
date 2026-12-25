import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'note_graph_layout.dart';
import '../knowledge/knowledge_providers.dart';

/// 关系图谱页的视图：按当前笔记列出引用，或以力导向图展示全部引用关系。
enum NoteGraphView { list, graph }

/// 笔记选择器弹窗的尺寸与行高：列表用固定行高的虚拟化滚动。
const double _selectorDialogWidth = 560;
const double _selectorDialogHeight = 520;
const double _selectorRowHeight = 44;

/// 画布绘制区的定位键：像素级断言与预览都靠它取图。
const Key noteGraphCanvasBoundaryKey = ValueKey<String>(
  'note-graph-canvas-boundary',
);

/// 孤立节点开关的定位键：窗口右上角的小图标按钮。
const Key noteGraphIsolatedToggleKey = ValueKey<String>(
  'note-graph-isolated-toggle',
);

/// 关系图谱：列表视图按笔记列出引用与反向链接，图谱视图按内容链接绘制力导向图。
class NoteGraphPage extends ConsumerStatefulWidget {
  const NoteGraphPage({super.key, this.contentId});

  /// 入口带回的内容 id：只有「从笔记进入」的入口会带它。
  ///
  /// 该内容存在时进入页面即选中它；为空表示从别处打开，页面保持「未选中笔记」。
  final String? contentId;

  @override
  ConsumerState<NoteGraphPage> createState() => _NoteGraphPageState();
}

class _NoteGraphPageState extends ConsumerState<NoteGraphPage>
    with SingleTickerProviderStateMixin {
  static const double _canvasWidth = 1600;
  static const double _canvasHeight = 1100;
  static const double _inspectorWidth = 260;

  /// 「选择笔记」按钮的最大宽度。
  static const double _selectorMaxWidth = 320;

  /// 控制条宽度低于该值时，图谱操作收敛为图标按钮并允许换行。
  static const double _compactBarWidth = 820;

  final TransformationController _transform = TransformationController();

  /// 入口带回的内容 id 规范化后缓存：只在加载完成时用来定位初始选中项。
  String? _requestedContentId;

  List<NoteGraphNode> _nodes = <NoteGraphNode>[];
  List<NoteGraphNode> _candidates = <NoteGraphNode>[];
  List<NoteGraphEdge> _edges = <NoteGraphEdge>[];
  bool _loading = true;
  String? _error;

  /// 是否把孤立节点（没有任何引用的内容）也画出来；默认显示全部节点。
  bool _showIsolated = true;
  int _seed = 17;
  String? _selectedId;
  String? _hoverId;

  /// 正在拖动的节点：拖动期间不呈现选中与悬停强调，松手恢复。
  NoteGraphNode? _dragNode;
  Size _viewport = Size.zero;
  int _revision = 0;
  bool _fitScheduled = false;
  bool _needsFit = true;

  /// 强调过渡：上一刻焦点、当前焦点与 0–1 的进度。
  ///
  /// 悬停或选中变化时在 [noteGraphEmphasisTransition] 内过渡；拖动节点与系统
  /// 开启「减少动效」时直接落位。
  late final AnimationController _emphasisController;
  String? _emphasisId;
  String? _emphasisPreviousId;
  double _emphasisT = 1;

  /// 最近一次自动取景写入的变换：用来判断视图是否已被手动平移或缩放。
  Matrix4? _fitTransform;

  /// 用户手动平移或缩放过：此后视图不再跟随取景，避免被自动拉回。
  bool _userAdjusted = false;
  double _scale = 1;
  NoteGraphView _view = NoteGraphView.list;
  bool _outgoingOpen = true;
  bool _incomingOpen = true;

  @override
  void initState() {
    super.initState();
    _requestedContentId = _normalizeContentId(widget.contentId);
    _emphasisController =
        AnimationController(vsync: this, duration: noteGraphEmphasisTransition)
          ..addListener(() {
            if (mounted) {
              setState(() => _emphasisT = _emphasisController.value);
            }
          });
    _transform.addListener(_onTransformChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_load()));
  }

  @override
  void didUpdateWidget(covariant NoteGraphPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.contentId == widget.contentId) {
      return;
    }
    _requestedContentId = _normalizeContentId(widget.contentId);
    // 换了入口上下文（例如从另一篇笔记再打开一次）：先清掉旧项目的选中项，
    // 由新 id 重新定位；新 id 不存在时页面停在未选中。
    _selectedId = null;
    _dragNode = null;
    unawaited(_load());
  }

  /// 入口参数的规范形式：空白与空串都视为「没有带回内容」。
  static String? _normalizeContentId(String? value) {
    final String? trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    _emphasisController.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final Matrix4 value = _transform.value;
    final Matrix4? fit = _fitTransform;
    // 变换不是取景写入的那一份，说明用户手动平移或缩放过。
    if (fit != null && !_sameMatrix(value, fit)) {
      _userAdjusted = true;
    }
    final double scale = value.storage[0].abs();
    if ((scale - _scale).abs() > 0.0005 && mounted) {
      setState(() => _scale = scale);
    }
  }

  static bool _sameMatrix(Matrix4 left, Matrix4 right) {
    final List<double> a = left.storage;
    final List<double> b = right.storage;
    for (int i = 0; i < a.length; i += 1) {
      if ((a[i] - b[i]).abs() > 0.0001) {
        return false;
      }
    }
    return true;
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    SpaceSessionHandle? session;
    try {
      session = await ref.read(activeSpaceSessionProvider.future);
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '数据空间打开失败：$error';
        });
      }
      return;
    }
    if (session == null) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '当前没有打开的数据空间。';
        _nodes = <NoteGraphNode>[];
        _candidates = <NoteGraphNode>[];
        _edges = <NoteGraphEdge>[];
        _selectedId = null;
        _dragNode = null;
      });
      _retargetEmphasis();
      return;
    }
    try {
      // 把正文中的双链索引到 links 表，保证图谱读取到最新引用。
      try {
        final store = await ref.read(knowledgeStoreProvider.future);
        await store?.rebuildLinks();
      } catch (_) {
        // 索引失败不阻断已有手工链接的展示。
      }
      final List<ContentEntity> all = await session.content.list(limit: 600);
      // 待办附属笔记只随待办维护，不进入双链图谱。
      final List<ContentEntity> contents = <ContentEntity>[
        for (final ContentEntity item in all)
          if (item.kind != ContentKind.todoNote) item,
      ];
      final List<ContentEntity> graphContents = <ContentEntity>[
        for (final ContentEntity item in contents)
          if (item.kind != ContentKind.folder) item,
      ];
      final List<ContentLink> links = await session.links.allLinks();
      final Set<String> existing = <String>{
        for (final ContentEntity item in graphContents) item.id,
      };
      final List<NoteGraphEdge> edges = <NoteGraphEdge>[];
      final Set<String> seen = <String>{};
      for (final ContentLink link in links) {
        if (link.sourceId == link.targetId) {
          continue;
        }
        if (!existing.contains(link.sourceId) ||
            !existing.contains(link.targetId)) {
          continue;
        }
        final String key = '${link.sourceId}>${link.targetId}';
        if (!seen.add(key)) {
          continue;
        }
        edges.add(
          NoteGraphEdge(sourceId: link.sourceId, targetId: link.targetId),
        );
      }
      final List<NoteGraphNode> nodes = <NoteGraphNode>[
        for (final ContentEntity item in contents)
          NoteGraphNode(
            id: item.id,
            title: item.title.trim().isEmpty ? '未命名内容' : item.title.trim(),
            kind: item.kind.wireName,
          ),
      ];
      NoteGraphLayout.compute(
        nodes,
        edges,
        width: _canvasWidth,
        height: _canvasHeight,
        seed: _seed,
      );
      // 列表与「选择笔记」只承载可互链的内容，文件夹不参与引用关系。
      final List<NoteGraphNode> candidates = <NoteGraphNode>[
        for (final NoteGraphNode node in nodes)
          if (node.kind != ContentKind.folder.wireName) node,
      ]..sort(_compareNodeTitle);
      if (!mounted) {
        return;
      }
      setState(() {
        _nodes = nodes;
        _candidates = candidates;
        _edges = edges;
        _loading = false;
        _selectedId = _selectionAfterLoad(candidates);
        // 数据变化后节点重新布局：之前拖动的位移一并清零。
        _dragNode = null;
        _revision += 1;
      });
      _retargetEmphasis();
      _scheduleFit();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  /// 加载完成后的选中项：保留仍然存在的当前选中，否则只认入口带回的内容。
  ///
  /// 不再自动挑一篇笔记：没有内容的入口进来时页面保持「未选中笔记」，
  /// 由用户自己点选或在「选择笔记」里挑。
  String? _selectionAfterLoad(List<NoteGraphNode> candidates) {
    bool exists(String? id) =>
        id != null && candidates.any((NoteGraphNode node) => node.id == id);
    final String? current = _selectedId;
    if (exists(current)) {
      return current;
    }
    final String? requested = _requestedContentId;
    return exists(requested) ? requested : null;
  }

  /// 校正选中项：选中的内容不在候选里（例如已删除）时清空，不自动补选。
  void _ensureSelection() {
    if (_selectedId == null) {
      return;
    }
    if (_candidates.any((NoteGraphNode node) => node.id == _selectedId)) {
      return;
    }
    _selectedId = null;
    _retargetEmphasis();
  }

  /// 当前强调焦点：悬停优先，其次选中；拖动节点时不分主次。
  String? get _emphasisTarget =>
      _dragNode != null ? null : (_hoverId ?? _selectedId);

  /// 焦点变化时按 [noteGraphEmphasisTransition] 过渡到新的主次关系。
  ///
  /// 系统开启「减少动效」时直接落位；焦点没变时不重启过渡。
  void _retargetEmphasis() {
    final String? next = _emphasisTarget;
    if (next == _emphasisId) {
      return;
    }
    final bool reduceMotion = AppMotion.reduced(context);
    setState(() {
      _emphasisPreviousId = _emphasisId;
      _emphasisId = next;
      if (reduceMotion) {
        _emphasisT = 1;
      } else {
        _emphasisT = 0;
      }
    });
    if (!reduceMotion) {
      _emphasisController.forward(from: 0);
    } else {
      _emphasisController.stop();
    }
  }

  List<NoteGraphNode> get _visibleNodes {
    if (_showIsolated) {
      return _nodes;
    }
    final Set<String> linked = <String>{};
    for (final NoteGraphEdge edge in _edges) {
      linked.add(edge.sourceId);
      linked.add(edge.targetId);
    }
    return <NoteGraphNode>[
      for (final NoteGraphNode node in _nodes)
        if (linked.contains(node.id)) node,
    ];
  }

  List<NoteGraphEdge> get _visibleEdges {
    if (_showIsolated) {
      return _edges;
    }
    final Set<String> visible = <String>{
      for (final NoteGraphNode node in _visibleNodes) node.id,
    };
    return <NoteGraphEdge>[
      for (final NoteGraphEdge edge in _edges)
        if (visible.contains(edge.sourceId) && visible.contains(edge.targetId))
          edge,
    ];
  }

  NoteGraphNode? get _selectedNode {
    final String? id = _selectedId;
    if (id == null) {
      return null;
    }
    for (final NoteGraphNode node in _nodes) {
      if (node.id == id) {
        return node;
      }
    }
    return null;
  }

  /// 以当前笔记为端点的邻居节点；[outgoing] 为真时取出链，否则取反向链接。
  List<NoteGraphNode> _linkedNodes({required bool outgoing}) {
    final String? id = _selectedId;
    if (id == null) {
      return <NoteGraphNode>[];
    }
    final Map<String, NoteGraphNode> byId = <String, NoteGraphNode>{
      for (final NoteGraphNode node in _nodes) node.id: node,
    };
    final List<NoteGraphNode> result = <NoteGraphNode>[];
    for (final NoteGraphEdge edge in _edges) {
      final String otherId;
      if (outgoing) {
        if (edge.sourceId != id) {
          continue;
        }
        otherId = edge.targetId;
      } else {
        if (edge.targetId != id) {
          continue;
        }
        otherId = edge.sourceId;
      }
      final NoteGraphNode? other = byId[otherId];
      if (other != null) {
        result.add(other);
      }
    }
    return result..sort(_compareNodeTitle);
  }

  void _setView(NoteGraphView view) {
    if (view == _view) {
      return;
    }
    setState(() {
      _view = view;
      if (view == NoteGraphView.list) {
        _ensureSelection();
      }
    });
    if (view == NoteGraphView.graph && _needsFit) {
      _scheduleFit();
    }
  }

  void _expandAll() {
    setState(() {
      _outgoingOpen = true;
      _incomingOpen = true;
    });
  }

  void _collapseAll() {
    setState(() {
      _outgoingOpen = false;
      _incomingOpen = false;
    });
  }

  void _resetView() => _fitToView();

  /// 取景留白：节点包围盒四周各留 48px，取景后节点不会贴着画布边缘。
  static const double _fitMargin = 48;

  /// 按当前可见节点取景：缩放并居中，四周留出 [_fitMargin]。
  ///
  /// 只算「可见节点」（受「孤立节点」开关影响）与节点半径：被开关隐藏的节点
  /// 不参与取景，否则稀疏图会被隐藏节点撑开到整张画布，点「适应窗口」时视觉
  /// 上几乎没有变化。视口还没测量（页面在列表视图或画布尚未布局）时保持待适应
  /// 标记，等画布布局完成后再适应一次。
  void _fitToView() {
    final Size viewport = _viewport;
    if (viewport.width <= 0 ||
        viewport.height <= 0 ||
        !viewport.width.isFinite ||
        !viewport.height.isFinite) {
      _needsFit = true;
      return;
    }
    final double availableWidth = math.max(viewport.width - _fitMargin * 2, 1);
    final double availableHeight = math.max(
      viewport.height - _fitMargin * 2,
      1,
    );
    // 以节点包围盒为基准：布局把节点收在画布中部，直接按画布缩放会让内容
    // 显得偏在一侧。这里按实际节点范围取景，打开即以节点为中心。
    final Rect bounds = _nodeBounds(_visibleNodes);
    final double contentWidth = math.max(bounds.width, 1);
    final double contentHeight = math.max(bounds.height, 1);
    final double scale = math
        .min(availableWidth / contentWidth, availableHeight / contentHeight)
        .clamp(0.2, 2.6);
    final double dx =
        (viewport.width - contentWidth * scale) / 2 - bounds.left * scale;
    final double dy =
        (viewport.height - contentHeight * scale) / 2 - bounds.top * scale;
    _needsFit = false;
    final Matrix4 fit = Matrix4.identity()
      ..translateByDouble(dx, dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    _fitTransform = fit;
    _transform.value = fit;
  }

  /// 一组节点的包围盒（含节点半径）；没有节点时返回画布中心的一个小矩形。
  Rect _nodeBounds(List<NoteGraphNode> nodes) {
    if (nodes.isEmpty) {
      return Rect.fromCenter(
        center: Offset(_canvasWidth / 2, _canvasHeight / 2),
        width: 1,
        height: 1,
      );
    }
    double left = double.infinity, top = double.infinity;
    double right = -double.infinity, bottom = -double.infinity;
    for (final NoteGraphNode node in nodes) {
      final double r = _radiusOf(node);
      left = math.min(left, node.x - r);
      top = math.min(top, node.y - r);
      right = math.max(right, node.x + r);
      bottom = math.max(bottom, node.y + r);
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  void _zoomBy(double factor) {
    if (_viewport.isEmpty) return;
    final Offset center = Offset(_viewport.width / 2, _viewport.height / 2);
    final double current = _transform.value.storage[0].abs();
    final double target = (current * factor).clamp(0.2, 4.0);
    final double applied = target / current;
    if ((applied - 1).abs() < 0.001) return;
    final Matrix4 zoom = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(applied, applied, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
    _transform.value = zoom.multiplied(_transform.value);
  }

  /// 是否还需要自动取景。
  ///
  /// 两种情况要取景：首次加载与重新布局后的待适应；视图还没被用户手动平移或
  /// 缩放，但画布视口变了（首帧的视口可能与最终布局差一点，要按新视口重取景）。
  bool get _shouldFit => _needsFit || (!_userAdjusted && _fitTransform != null);

  /// 在下一帧按当前可见节点取景。
  ///
  /// 只有需要取景时才排队：用户手动平移缩放过的视图不会被数据刷新或切换视图
  /// 拉回；排队期间重复调用只排一次。
  void _scheduleFit() {
    if (_fitScheduled || !_shouldFit) {
      return;
    }
    _fitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _fitScheduled = false;
      if (!mounted) return;
      _fitToView();
    });
  }

  void _relayout() {
    _seed += 1;
    NoteGraphLayout.compute(
      _nodes,
      _edges,
      width: _canvasWidth,
      height: _canvasHeight,
      seed: _seed,
    );
    setState(() {
      _needsFit = true;
      // 重新布局会重算所有节点坐标：手动拖动的位置随之清零。
      _dragNode = null;
      _revision += 1;
    });
    _resetView();
  }

  /// 开始拖动节点：拖动期间不呈现选中与悬停强调，也不触点点选。
  void _startNodeDrag(DragStartDetails details, List<NoteGraphNode> nodes) {
    final NoteGraphNode? node = _nodeAt(details.localPosition, nodes);
    if (node == null) {
      return;
    }
    setState(() {
      _dragNode = node;
      _hoverId = null;
    });
    _retargetEmphasis();
  }

  /// 拖动节点：位移按画布坐标累计，松手前一直保留（重新布局或数据变化清零）。
  void _updateNodeDrag(DragUpdateDetails details) {
    final NoteGraphNode? node = _dragNode;
    if (node == null) {
      return;
    }
    setState(() {
      node.x = (node.x + details.delta.dx).clamp(0, _canvasWidth);
      node.y = (node.y + details.delta.dy).clamp(0, _canvasHeight);
      _revision += 1;
    });
  }

  void _endNodeDrag() {
    if (_dragNode == null) {
      return;
    }
    setState(() => _dragNode = null);
    _retargetEmphasis();
  }

  NoteGraphNode? _nodeAt(Offset position, List<NoteGraphNode> nodes) {
    NoteGraphNode? best;
    double bestDistance = double.infinity;
    for (final NoteGraphNode node in nodes) {
      final double dx = node.x - position.dx;
      final double dy = node.y - position.dy;
      final double distance = math.sqrt(dx * dx + dy * dy);
      if (distance <= _radiusOf(node) + 6 && distance < bestDistance) {
        best = node;
        bestDistance = distance;
      }
    }
    return best;
  }

  double _radiusOf(NoteGraphNode node) =>
      node.degree == 0 ? 6 : (6 + math.min(node.degree, 8) * 1.4);

  /// 视口坐标反变换回画布坐标，缩放和平移后点选仍然准确。
  Offset _toCanvas(Offset viewportPoint) {
    final Matrix4 inverse = Matrix4.inverted(_transform.value);
    return MatrixUtils.transformPoint(inverse, viewportPoint);
  }

  void _select(NoteGraphNode? node) {
    if (node?.id == _selectedId) {
      return;
    }
    setState(() => _selectedId = node?.id);
    // 选中变化后主次高亮跟着走：选中的节点与它的直接邻居最亮。
    _retargetEmphasis();
  }

  /// 悬停节点：高亮它的关系；移开画布或悬停空白时恢复主次。
  void _setHover(String? id) {
    if (_hoverId == id) {
      return;
    }
    setState(() => _hoverId = id);
    _retargetEmphasis();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(knowledgeSnapshotProvider, (previous, next) {
      if (_loading || !next.hasValue) return;
      if (previous?.hasValue == true && previous?.value == next.value) return;
      unawaited(_load());
    });
    final ThemeData theme = Theme.of(context);
    final List<NoteGraphNode> visibleNodes = _visibleNodes;
    final List<NoteGraphEdge> visibleEdges = _visibleEdges;
    return NotemarkPage(
      maxWidth: AppLayout.wide,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildControlBar(theme, visibleNodes.length, visibleEdges.length),
          if (_view == NoteGraphView.list && _error == null) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            _buildListContextBar(
              theme,
              visibleNodes.length,
              visibleEdges.length,
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Expanded(child: _buildBody(theme, visibleNodes, visibleEdges)),
        ],
      ),
    );
  }

  /// 顶部一行紧凑控制：页面标识、视图切换与随视图变化的操作。
  Widget _buildControlBar(ThemeData theme, int nodeCount, int edgeCount) {
    final Widget pageTitle = Text(
      '关系图谱',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      ),
    );
    final Widget switchControl = SegmentedButton<NoteGraphView>(
      style: const ButtonStyle(
        visualDensity: VisualDensity.compact,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: WidgetStatePropertyAll<EdgeInsetsGeometry>(
          EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        ),
      ),
      showSelectedIcon: false,
      segments: const <ButtonSegment<NoteGraphView>>[
        ButtonSegment<NoteGraphView>(
          value: NoteGraphView.list,
          label: Text('列表'),
        ),
        ButtonSegment<NoteGraphView>(
          value: NoteGraphView.graph,
          label: Text('图谱'),
        ),
      ],
      selected: <NoteGraphView>{_view},
      onSelectionChanged: (Set<NoteGraphView> selection) =>
          _setView(selection.single),
    );
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < _compactBarWidth;
        final List<Widget> trailing = <Widget>[
          if (_view == NoteGraphView.graph) ...<Widget>[
            if (compact)
              _GraphIconAction(
                tooltip: '适应窗口',
                icon: 'focus',
                onPressed: _resetView,
              )
            else
              _ToolbarButton(
                icon: const LucideIcon('focus'),
                label: '适应窗口',
                onPressed: _resetView,
              ),
            if (compact)
              _GraphIconAction(
                tooltip: '重新布局',
                icon: 'refresh-cw',
                onPressed: _relayout,
              )
            else
              _ToolbarButton(
                icon: const LucideIcon('refresh-cw'),
                label: '重新布局',
                onPressed: _relayout,
              ),
            // 孤立节点开关：窗口右上角的单图标按钮，默认显示全部节点。
            _GraphIconAction(
              key: noteGraphIsolatedToggleKey,
              tooltip: _showIsolated ? '隐藏孤立节点' : '显示孤立节点',
              icon: _showIsolated ? 'eye' : 'eye-off',
              onPressed: () => setState(() => _showIsolated = !_showIsolated),
            ),
            NotemarkPill(
              label: '$nodeCount 个节点',
              icon: const LucideIcon('circle'),
            ),
            NotemarkPill(
              label: '$edgeCount 条引用',
              icon: const LucideIcon('arrow-right'),
            ),
          ] else ...<Widget>[
            _GraphIconAction(
              tooltip: '展开全部',
              icon: 'chevron-down',
              onPressed: _expandAll,
            ),
            _GraphIconAction(
              tooltip: '折叠全部',
              icon: 'chevron-up',
              onPressed: _collapseAll,
            ),
          ],
          if (_loading)
            const SizedBox(
              width: 56,
              child: LinearProgressIndicator(minHeight: 2),
            ),
        ];
        if (compact) {
          return Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(child: pageTitle),
                  const SizedBox(width: AppSpacing.md),
                  switchControl,
                ],
              ),
              ...trailing,
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            pageTitle,
            const SizedBox(width: AppSpacing.md),
            switchControl,
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: trailing,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 列表上下文：当前笔记选择按钮与全图计数。
  ///
  /// 「当前笔记」是按钮上方的小标签，「选择笔记」是按钮本身：未选中时按钮显示
  /// 占位文案，选中后显示当前笔记标题。
  Widget _buildListContextBar(ThemeData theme, int nodeCount, int edgeCount) {
    final bool hasCandidates = _candidates.isNotEmpty;
    final Widget label = Text(
      '当前笔记',
      style: theme.textTheme.labelMedium?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    final List<Widget> counts = <Widget>[
      NotemarkPill(label: '$nodeCount 个节点', icon: const LucideIcon('circle')),
      const SizedBox(width: AppSpacing.xs),
      NotemarkPill(
        label: '$edgeCount 条引用',
        icon: const LucideIcon('arrow-right'),
      ),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (constraints.maxWidth >= 560) {
          return Row(
            children: <Widget>[
              if (hasCandidates) ...<Widget>[
                label,
                const SizedBox(width: AppSpacing.sm),
                SizedBox(
                  width: math.min(
                    _selectorMaxWidth,
                    constraints.maxWidth - 220,
                  ),
                  child: _buildNoteSelector(theme),
                ),
              ],
              const Spacer(),
              ...counts,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (hasCandidates) ...<Widget>[
              Row(
                children: <Widget>[
                  label,
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: _buildNoteSelector(theme)),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
            ],
            Row(children: counts),
          ],
        );
      },
    );
  }

  /// 「选择笔记」按钮：显示当前笔记标题，点击打开弹窗式选择器。
  ///
  /// 下拉在笔记数量多时难以浏览，这里换成可搜索的弹窗列表；按钮本身只占一行，
  /// 窄窗口下标题单行省略，布局不溢出。
  Widget _buildNoteSelector(ThemeData theme) {
    final NoteGraphNode? selected = _selectedNode;
    final bool available = _candidates.isNotEmpty;
    return Tooltip(
      message: available ? '选择笔记：打开可搜索的笔记列表' : '当前空间还没有可选择的笔记',
      child: OutlinedButton(
        style: ButtonStyle(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const WidgetStatePropertyAll<EdgeInsetsGeometry>(
            EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          ),
          alignment: Alignment.centerLeft,
        ),
        onPressed: available ? () => unawaited(_openNoteSelector()) : null,
        child: Row(
          children: <Widget>[
            _iconForContentKind(
              selected?.kind ?? ContentKind.document.wireName,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                selected?.title ?? '选择笔记',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: selected == null
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.onSurface,
                ),
              ),
            ),
            LucideIcon(
              'chevron-down',
              size: 14,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  /// 打开笔记选择器弹窗；选中一行即切到该笔记，取消（Esc / 遮罩）保持原选中。
  Future<void> _openNoteSelector() async {
    if (_candidates.isEmpty) {
      return;
    }
    final KnowledgeSnapshot? snapshot = ref
        .read(knowledgeSnapshotProvider)
        .value;
    final NoteGraphNode? picked = await showNotemarkDialog<NoteGraphNode>(
      context: context,
      builder: (BuildContext context) => _NoteSelectorDialog(
        candidates: _candidates,
        selectedId: _selectedId,
        tagNames: _tagNamesOf(snapshot),
      ),
    );
    if (!mounted || picked == null) {
      return;
    }
    setState(() => _selectedId = picked.id);
    _retargetEmphasis();
  }

  /// 内容 id 到标签名的映射：标签还没载入时返回空表，弹窗行里只显示类型。
  Map<String, List<String>> _tagNamesOf(KnowledgeSnapshot? snapshot) {
    if (snapshot == null) {
      return const <String, List<String>>{};
    }
    final Map<String, String> names = <String, String>{
      for (final Tag tag in snapshot.tags) tag.id: tag.name,
    };
    final Map<String, List<String>> result = <String, List<String>>{};
    for (final MapEntry<String, Set<String>> entry
        in snapshot.entityTags.entries) {
      final List<String> tags = <String>[
        for (final String id in entry.value)
          if ((names[id] ?? '').trim().isNotEmpty) names[id]!.trim(),
      ]..sort();
      if (tags.isNotEmpty) {
        result[entry.key] = tags;
      }
    }
    return result;
  }

  Widget _buildBody(
    ThemeData theme,
    List<NoteGraphNode> visibleNodes,
    List<NoteGraphEdge> visibleEdges,
  ) {
    if (_loading && _nodes.isEmpty) {
      return const Center(child: NotemarkLoading());
    }
    if (_error != null) {
      return NotemarkEmptyState(
        icon: const LucideIcon('circle-alert'),
        title: '图谱读取失败',
        message: _error,
        action: FilledButton.tonal(onPressed: _load, child: const Text('重试')),
      );
    }
    if (_view == NoteGraphView.list) {
      // 未选中空态与选中后的列表之间交叉淡入，切换笔记不瞬切内容区。
      return NotemarkFadeSwitcher(
        duration: AppDuration.fast,
        alignment: Alignment.topCenter,
        child: KeyedSubtree(
          key: ValueKey<String>('graph-list-${_selectedNode?.id ?? 'none'}'),
          child: _buildListView(theme),
        ),
      );
    }
    return _buildGraphView(theme, visibleNodes, visibleEdges);
  }

  Widget _buildListView(ThemeData theme) {
    final NoteGraphNode? selected = _selectedNode;
    if (selected == null) {
      // 未选中不是空数据：列表仍可用，上方「选择笔记」入口保持可点。
      return NotemarkEmptyState(
        icon: const LucideIcon('workflow'),
        title: _candidates.isEmpty ? '还没有可展示的内容' : '未选中笔记',
        message: _candidates.isEmpty
            ? '先创建文档或笔记，列表会显示它们之间的引用与反向链接。'
            : '从一篇笔记打开关系图谱，或在上方「选择笔记」里挑一篇，查看它的引用与反向链接。',
      );
    }
    final List<NoteGraphNode> outgoing = _linkedNodes(outgoing: true);
    final List<NoteGraphNode> incoming = _linkedNodes(outgoing: false);
    return NotemarkScrollbar(
      child: ListView(
        padding: const EdgeInsets.only(
          bottom: AppSpacing.xl,
          right: AppScrollbar.gap,
        ),
        children: <Widget>[
          _NoteGraphLinkGroup(
            title: '引用的笔记（${outgoing.length}）',
            open: _outgoingOpen,
            onToggle: () => setState(() => _outgoingOpen = !_outgoingOpen),
            emptyHint: '还没有引用其他内容。',
            rows: <Widget>[
              for (final NoteGraphNode node in outgoing) _buildLinkRow(node),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _NoteGraphLinkGroup(
            title: '反向链接（${incoming.length}）',
            open: _incomingOpen,
            onToggle: () => setState(() => _incomingOpen = !_incomingOpen),
            emptyHint: '暂无其他内容指向它。',
            rows: <Widget>[
              for (final NoteGraphNode node in incoming) _buildLinkRow(node),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildLinkRow(NoteGraphNode node) {
    return NotemarkListRow(
      title: node.title,
      icon: _iconForContentKind(node.kind),
      tone: _toneForContentKind(node.kind),
      dense: true,
      onTap: () => context.go(AppRoutes.document(node.id)),
    );
  }

  Widget _buildGraphView(
    ThemeData theme,
    List<NoteGraphNode> visibleNodes,
    List<NoteGraphEdge> visibleEdges,
  ) {
    if (visibleNodes.isEmpty) {
      return NotemarkEmptyState(
        icon: const LucideIcon('workflow'),
        title: _showIsolated ? '还没有可展示的内容' : '还没有建立引用',
        message: _showIsolated
            ? '先创建几篇文档，图谱会按引用关系自动连线。'
            : '在文档编辑器工具栏点击“插入双链”，选择另一篇文档或笔记。',
      );
    }
    final NoteGraphNode? selected = _selectedNode;
    if (selected == null) {
      return _buildCanvas(theme, visibleNodes, visibleEdges);
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // 窄分栏放不下右侧信息条时，改为画布下方的横向信息条。
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(child: _buildCanvas(theme, visibleNodes, visibleEdges)),
              const SizedBox(height: AppSpacing.sm),
              _buildInspector(theme, selected),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: _buildCanvas(theme, visibleNodes, visibleEdges)),
            const SizedBox(width: AppSpacing.md),
            SizedBox(
              width: _inspectorWidth,
              child: Align(
                alignment: Alignment.topCenter,
                child: _buildInspector(theme, selected),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCanvas(
    ThemeData theme,
    List<NoteGraphNode> nodes,
    List<NoteGraphEdge> edges,
  ) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLowest,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: theme.colorScheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          // 画布视口取描边以内的内容区：外框描边会把内容内缩，视口不能按外框
          // 尺寸算，否则取景会整体偏移一两像素。视口变化时补排一次取景，页面
          // 先前在列表视图里排队的取景不会因为视口为空被跳过后再无重试。
          final Size viewport = constraints.biggest;
          if (viewport != _viewport) {
            _viewport = viewport;
            _scheduleFit();
          }
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              MouseRegion(
                cursor: SystemMouseCursors.grab,
                onHover: (PointerHoverEvent event) {
                  final NoteGraphNode? hit = _nodeAt(
                    _toCanvas(event.localPosition),
                    nodes,
                  );
                  _setHover(hit?.id);
                },
                onExit: (_) => _setHover(null),
                child: InteractiveViewer(
                  transformationController: _transform,
                  constrained: false,
                  minScale: 0.2,
                  maxScale: 4.0,
                  // 不设可感知的平移边界：拖到画布外也能继续移动，
                  // 避免用户感觉图谱被「框」在一个矩形里。
                  boundaryMargin: const EdgeInsets.all(double.infinity),
                  panAxis: PanAxis.free,
                  // Flutter 滚轮缩放公式为 exp(-scrollDelta.dy / scaleFactor)。
                  // 取 1000 即 exp(-dy * 0.001)，与记忆图谱的指数连续缩放完全一致。
                  scaleFactor: 1000,
                  interactionEndFrictionCoefficient: 0.00009,
                  child: RawGestureDetector(
                    behavior: HitTestBehavior.opaque,
                    gestures: <Type, GestureRecognizerFactory>{
                      // 点选：点在节点上选中它，点空白取消选中。
                      TapGestureRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            TapGestureRecognizer
                          >(() => TapGestureRecognizer(debugOwner: this), (
                            TapGestureRecognizer instance,
                          ) {
                            instance.onTapUp = (TapUpDetails details) =>
                                _select(_nodeAt(details.localPosition, nodes));
                          }),
                      // 节点拖动：只从节点圆点上起拖；空白处的拖动不进入竞技场，
                      // 仍然交给外层 InteractiveViewer 平移画布。
                      _NoteGraphNodeDragRecognizer:
                          GestureRecognizerFactoryWithHandlers<
                            _NoteGraphNodeDragRecognizer
                          >(
                            () => _NoteGraphNodeDragRecognizer(
                              canStartAt: (Offset localPosition) =>
                                  _nodeAt(localPosition, nodes) != null,
                              debugOwner: this,
                            ),
                            (_NoteGraphNodeDragRecognizer instance) {
                              instance.onStart = (DragStartDetails details) {
                                NotemarkDragSession.beginDrag();
                                _startNodeDrag(details, nodes);
                              };
                              instance.onUpdate = _updateNodeDrag;
                              instance.onEnd = (DragEndDetails details) {
                                NotemarkDragSession.endDrag();
                                _endNodeDrag();
                              };
                              instance.onCancel = () {
                                NotemarkDragSession.endDrag();
                                _endNodeDrag();
                              };
                            },
                          ),
                    },
                    child: SizedBox(
                      width: _canvasWidth,
                      height: _canvasHeight,
                      child: RepaintBoundary(
                        key: noteGraphCanvasBoundaryKey,
                        child: CustomPaint(
                          painter: _GraphPainter(
                            nodes: nodes,
                            edges: edges,
                            // 拖动节点期间不呈现选中与悬停：画布回到统一亮度。
                            selectedId: _dragNode == null ? _selectedId : null,
                            hoverId: _dragNode == null ? _hoverId : null,
                            emphasisId: _emphasisId,
                            previousEmphasisId: _emphasisPreviousId,
                            emphasisT: _emphasisT,
                            scheme: theme.colorScheme,
                            textTheme: theme.textTheme,
                            radiusOf: _radiusOf,
                            revision: _revision,
                            scale: _scale,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: AppSpacing.md,
                bottom: AppSpacing.md,
                child: _GraphZoomControls(
                  scale: _scale,
                  onZoomIn: () => _zoomBy(1.18),
                  onZoomOut: () => _zoomBy(1 / 1.18),
                  onFit: _fitToView,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 图谱选中节点的轻量信息条：身份、计数与两个出口。
  Widget _buildInspector(ThemeData theme, NoteGraphNode node) {
    int incoming = 0;
    int outgoing = 0;
    for (final NoteGraphEdge edge in _edges) {
      if (edge.targetId == node.id) {
        incoming += 1;
      }
      if (edge.sourceId == node.id) {
        outgoing += 1;
      }
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: theme.brightness == Brightness.light
            ? Border.all(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
              )
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              _iconForContentKind(node.kind),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  node.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              IconButton(
                tooltip: '关闭',
                visualDensity: VisualDensity.compact,
                onPressed: () => _select(null),
                icon: const LucideIcon('x', size: 15),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: <Widget>[
              NotemarkPill(label: _kindLabel(node.kind)),
              NotemarkPill(label: '入 $incoming · 出 $outgoing'),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: <Widget>[
              FilledButton.tonalIcon(
                onPressed: () => context.go(AppRoutes.document(node.id)),
                icon: const LucideIcon('external-link', size: 15),
                label: const Text('打开文档'),
              ),
              OutlinedButton.icon(
                onPressed: () => _setView(NoteGraphView.list),
                icon: const LucideIcon('list', size: 15),
                label: const Text('在列表中查看'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 节点按标题排序；标题相同时按 ID 保持稳定顺序。
int _compareNodeTitle(NoteGraphNode a, NoteGraphNode b) {
  final int byTitle = a.title.compareTo(b.title);
  return byTitle != 0 ? byTitle : a.id.compareTo(b.id);
}

String _kindLabel(String kind) {
  return switch (kind) {
    'document' => '知识库',
    'note' => '笔记',
    'todo' || 'todoProject' => '待办',
    _ => '内容',
  };
}

Widget _iconForContentKind(String kind) {
  return switch (kind) {
    'note' => const LucideIcon('square-pen', size: 15),
    'todoProject' || 'todo' => const LucideIcon('list-tree', size: 15),
    _ => const LucideIcon('file-text', size: 15),
  };
}

AppTone _toneForContentKind(String kind) => AppTone.gray;

/// 可折叠分组：标题带计数，点击标题展开或收起内容。
class _NoteGraphLinkGroup extends StatelessWidget {
  const _NoteGraphLinkGroup({
    required this.title,
    required this.open,
    required this.onToggle,
    required this.emptyHint,
    required this.rows,
  });

  final String title;
  final bool open;
  final VoidCallback onToggle;
  final String emptyHint;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final NotemarkSurfaces surfaces = context.surfaces;
    final Widget content = open
        ? _buildContent(theme, surfaces)
        : const SizedBox(width: double.infinity);
    return Container(
      decoration: BoxDecoration(
        color: surfaces.raised,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: theme.brightness == Brightness.light
            ? Border.all(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.07),
              )
            : null,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    NotemarkChevron(
                      expanded: open,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
          // 折叠内容出现/收起带高度过渡；零时长下 AnimatedSize 会自标脏，直接摆放终态。
          AppMotion.reduced(context)
              ? content
              : AnimatedSize(
                  duration: AppMotion.of(context, AppDuration.normal),
                  curve: AppDuration.easeStandard,
                  alignment: Alignment.topCenter,
                  child: content,
                ),
        ],
      ),
    );
  }

  Widget _buildContent(ThemeData theme, NotemarkSurfaces surfaces) {
    if (rows.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Text(
          emptyHint,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Container(
          height: 1,
          color: theme.colorScheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: rows,
          ),
        ),
      ],
    );
  }
}

class _GraphZoomControls extends StatelessWidget {
  const _GraphZoomControls({
    required this.scale,
    required this.onZoomIn,
    required this.onZoomOut,
    required this.onFit,
  });

  final double scale;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomOut;
  final VoidCallback onFit;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    Widget action(String icon, String tooltip, VoidCallback onPressed) {
      return IconButton(
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 30, height: 30),
        onPressed: onPressed,
        icon: LucideIcon(icon, size: 15),
      );
    }

    return Material(
      color: scheme.surfaceContainerHigh.withValues(alpha: 0.94),
      elevation: theme.brightness == Brightness.light ? 2 : 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        side: BorderSide(
          color: scheme.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
          ),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            action('minus', '缩小', onZoomOut),
            SizedBox(
              width: 48,
              child: NotemarkNumeric(
                '${(scale * 100).round()}%',
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            action('plus', '放大', onZoomIn),
            Container(
              width: 1,
              height: 18,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
              ),
            ),
            action('focus', '适应窗口', onFit),
          ],
        ),
      ),
    );
  }
}

class _ToolbarButton extends StatelessWidget {
  const _ToolbarButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final Widget icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: IconTheme(data: const IconThemeData(size: 15), child: icon),
      label: Text(label),
    );
  }
}

/// 紧凑模式下的图标按钮：窄分栏里保留完整操作、只收起文字。
class _GraphIconAction extends StatelessWidget {
  const _GraphIconAction({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final String icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(
        width: AppControlHeight.iconButton,
        height: AppControlHeight.iconButton,
      ),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 15),
    );
  }
}

/// 笔记选择器弹窗：搜索框 + 固定行高的虚拟化列表。
///
/// 打开时自动聚焦搜索框，按标题 / 类型 / 标签即时过滤；当前笔记高亮，行内显示
/// 类型与已载入的标签；回车选第一条，Esc 或点击遮罩关闭。
class _NoteSelectorDialog extends StatefulWidget {
  const _NoteSelectorDialog({
    required this.candidates,
    required this.selectedId,
    required this.tagNames,
  });

  final List<NoteGraphNode> candidates;
  final String? selectedId;

  /// 内容 id 到标签名的映射；标签还没载入时为空表。
  final Map<String, List<String>> tagNames;

  @override
  State<_NoteSelectorDialog> createState() => _NoteSelectorDialogState();
}

class _NoteSelectorDialogState extends State<_NoteSelectorDialog> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<NoteGraphNode> get _matches {
    final String term = _search.text.trim().toLowerCase();
    if (term.isEmpty) {
      return widget.candidates;
    }
    return <NoteGraphNode>[
      for (final NoteGraphNode node in widget.candidates)
        if (_matchesNode(node, term)) node,
    ];
  }

  bool _matchesNode(NoteGraphNode node, String term) {
    if (node.title.toLowerCase().contains(term)) {
      return true;
    }
    if (_kindLabel(node.kind).toLowerCase().contains(term)) {
      return true;
    }
    for (final String tag in widget.tagNames[node.id] ?? const <String>[]) {
      if (tag.toLowerCase().contains(term)) {
        return true;
      }
    }
    return false;
  }

  void _pick(NoteGraphNode node) => Navigator.of(context).pop(node);

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final List<NoteGraphNode> matches = _matches;
    final Size screen = MediaQuery.sizeOf(context);
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).pop(),
      },
      child: Dialog(
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          width: math.min(_selectorDialogWidth, screen.width - 48),
          height: math.min(_selectorDialogHeight, screen.height - 96),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.xs,
                ),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text('选择笔记', style: theme.textTheme.titleSmall),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 30,
                        height: 30,
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const LucideIcon('x', size: 15),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: '搜索笔记标题、类型或标签',
                    prefixIconConstraints: BoxConstraints.tightFor(
                      width: 32,
                      height: 32,
                    ),
                    prefixIcon: Center(child: LucideIcon('search', size: 14)),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    final List<NoteGraphNode> current = _matches;
                    if (current.isNotEmpty) {
                      _pick(current.first);
                    }
                  },
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Expanded(
                child: matches.isEmpty
                    ? Center(
                        child: Text(
                          '没有匹配的笔记',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      )
                    : NotemarkScrollbar(
                        child: ListView.builder(
                          itemCount: matches.length,
                          itemExtent: _selectorRowHeight,
                          itemBuilder: (BuildContext context, int index) =>
                              _buildRow(theme, matches[index]),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRow(ThemeData theme, NoteGraphNode node) {
    final ColorScheme scheme = theme.colorScheme;
    final bool current = node.id == widget.selectedId;
    final List<String> tags = widget.tagNames[node.id] ?? const <String>[];
    return Material(
      color: current
          ? scheme.primary.withValues(alpha: 0.09)
          : Colors.transparent,
      child: InkWell(
        onTap: () => _pick(node),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
          child: Row(
            children: <Widget>[
              _iconForContentKind(node.kind),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  node.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: current ? scheme.primary : scheme.onSurface,
                    fontWeight: current ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                _kindLabel(node.kind),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (tags.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 150),
                  child: Padding(
                    padding: const EdgeInsets.only(left: AppSpacing.xs),
                    child: Text(
                      tags.take(2).join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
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

class _GraphPainter extends CustomPainter {
  _GraphPainter({
    required this.nodes,
    required this.edges,
    required this.selectedId,
    required this.hoverId,
    required this.emphasisId,
    required this.previousEmphasisId,
    required this.emphasisT,
    required this.scheme,
    required this.textTheme,
    required this.radiusOf,
    required this.revision,
    required this.scale,
  });

  final List<NoteGraphNode> nodes;
  final List<NoteGraphEdge> edges;
  final String? selectedId;
  final String? hoverId;

  /// 当前强调焦点（悬停优先，其次选中）与过渡起点；为空表示不分主次。
  final String? emphasisId;
  final String? previousEmphasisId;

  /// 强调过渡进度 0–1：从上一份焦点平滑过渡到当前焦点。
  final double emphasisT;
  final ColorScheme scheme;
  final TextTheme textTheme;
  final double Function(NoteGraphNode node) radiusOf;
  final int revision;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    final Map<String, NoteGraphNode> byId = <String, NoteGraphNode>{
      for (final NoteGraphNode node in nodes) node.id: node,
    };
    final double effectiveScale = scale.clamp(0.2, 4.0);
    final double stroke = 1 / effectiveScale;
    final Set<String> emphasis = noteGraphEmphasisNodes(
      edges: edges,
      focusId: emphasisId,
    );
    final Set<String> previousEmphasis = noteGraphEmphasisNodes(
      edges: edges,
      focusId: previousEmphasisId,
    );
    // 过渡中的节点不透明度：上一份焦点里的节点与当前焦点里的节点，按进度插值。
    double nodeOpacity(String id) => noteGraphEmphasisOpacity(
      previous: previousEmphasisId == null || previousEmphasis.contains(id)
          ? 1
          : noteGraphDimmedAlpha,
      next: emphasisId == null || emphasis.contains(id)
          ? 1
          : noteGraphDimmedAlpha,
      progress: emphasisT,
    );
    Color edgeColor(bool active, bool hasFocus) => active
        ? scheme.primary.withValues(alpha: 0.72)
        : scheme.outline.withValues(alpha: hasFocus ? 0.08 : 0.16);
    final Paint baseEdgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final Paint activeEdgePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6 * stroke;
    // 箭头与所在连线同色：连线强调时一起变亮变粗。
    final Paint arrowPaint = Paint()..style = PaintingStyle.fill;
    final Path arrowPath = Path();

    for (final NoteGraphEdge edge in edges) {
      final NoteGraphNode? source = byId[edge.sourceId];
      final NoteGraphNode? target = byId[edge.targetId];
      if (source == null || target == null) {
        continue;
      }
      final bool active =
          emphasisId != null &&
          (edge.sourceId == emphasisId || edge.targetId == emphasisId);
      final bool activeBefore =
          previousEmphasisId != null &&
          (edge.sourceId == previousEmphasisId ||
              edge.targetId == previousEmphasisId);
      final Color color =
          Color.lerp(
            edgeColor(activeBefore, previousEmphasisId != null),
            edgeColor(active, emphasisId != null),
            emphasisT,
          ) ??
          edgeColor(active, emphasisId != null);
      final Paint linePaint = active ? activeEdgePaint : baseEdgePaint;
      linePaint.color = color;
      final Offset sourceCenter = Offset(source.x, source.y);
      final Offset targetCenter = Offset(target.x, target.y);
      // 引用方向 source → target：线段收在目标圆外沿，实心箭头指向目标。
      final NoteGraphEdgeArrow? arrow = noteGraphEdgeArrow(
        from: sourceCenter,
        to: targetCenter,
        fromRadius: radiusOf(source),
        toRadius: radiusOf(target),
      );
      canvas.drawLine(
        arrow?.start ?? sourceCenter,
        arrow?.tip ?? targetCenter,
        linePaint,
      );
      if (arrow == null) {
        continue;
      }
      arrowPath.reset();
      arrowPath.addPolygon(arrow.triangle, true);
      arrowPaint.color = color;
      canvas.drawPath(arrowPath, arrowPaint);
    }

    for (final NoteGraphNode node in nodes) {
      final double radius = radiusOf(node);
      final bool selected = node.id == selectedId;
      final bool focused = selected || node.id == hoverId;
      final double opacity = nodeOpacity(node.id);
      final Color base = _colorForKind(node.kind);
      final Paint fill = Paint()
        ..color = base.withValues(alpha: opacity)
        ..style = PaintingStyle.fill;
      canvas.drawCircle(Offset(node.x, node.y), radius, fill);
      if (focused) {
        canvas.drawCircle(
          Offset(node.x, node.y),
          radius + 4,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 * stroke
            ..color = scheme.primary,
        );
      }
      // 可见节点都画标题：缩小视图时提高字号补偿，标题置于节点下方避开横向连线。
      final double labelBoost = effectiveScale < 1
          ? (1 / effectiveScale).clamp(1.0, 2.2)
          : 1.0;
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: _clip(node.title),
          style: (textTheme.labelSmall ?? const TextStyle()).copyWith(
            color: scheme.onSurface.withValues(alpha: opacity),
            fontSize:
                (selected || node.id == hoverId ? 12.5 : 11.5) * labelBoost,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: 148 * labelBoost);
      final double labelX = (node.x - painter.width / 2)
          .clamp(2.0, math.max(2.0, size.width - painter.width - 2))
          .toDouble();
      final double labelY = (node.y + radius + 5 * labelBoost)
          .clamp(2.0, math.max(2.0, size.height - painter.height - 2))
          .toDouble();
      painter.paint(canvas, Offset(labelX, labelY));
    }
  }

  String _clip(String value) =>
      value.length <= 16 ? value : '${value.substring(0, 15)}…';

  Color _colorForKind(String kind) {
    return switch (kind) {
      'document' => scheme.primary,
      'note' =>
        Color.lerp(scheme.surfaceContainerLowest, scheme.primary, 0.56)!,
      'todo' || 'todoProject' =>
        Color.lerp(
          scheme.surfaceContainerLowest,
          scheme.onSurfaceVariant,
          0.72,
        )!,
      _ => scheme.outline,
    };
  }

  @override
  bool shouldRepaint(_GraphPainter oldDelegate) {
    return oldDelegate.revision != revision ||
        oldDelegate.nodes != nodes ||
        oldDelegate.edges != edges ||
        oldDelegate.selectedId != selectedId ||
        oldDelegate.hoverId != hoverId ||
        oldDelegate.emphasisId != emphasisId ||
        oldDelegate.previousEmphasisId != previousEmphasisId ||
        oldDelegate.emphasisT != emphasisT ||
        oldDelegate.scheme != scheme ||
        oldDelegate.textTheme != textTheme ||
        oldDelegate.scale != scale;
  }
}

/// 只从节点上起拖的拖拽识别器。
///
/// 空白处按下时它不进入手势竞技场（[isPointerAllowed] 直接拒绝），空白拖动
/// 仍然由外层 InteractiveViewer 平移画布；节点上起拖才由它接管并移动节点。
class _NoteGraphNodeDragRecognizer extends PanGestureRecognizer {
  _NoteGraphNodeDragRecognizer({required this.canStartAt, super.debugOwner});

  final bool Function(Offset localPosition) canStartAt;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      canStartAt(event.localPosition) && super.isPointerAllowed(event);
}
