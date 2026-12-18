import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_memory_graph_view.dart';

/// 分栏与整窗下记忆图谱画布的典型尺寸。
const List<Size> _canvases = <Size>[
  Size(320, 240),
  Size(420, 320),
  Size(700, 460),
  Size(1220, 754),
];

/// 3D 标签的最坏尺寸：文字宽度截断在 132、字号 12 的行高约 17.4，
/// 四周各 3 的内边距把标签撑到 138×23.4，这里取 138×24 覆盖最坏情况。
const Size _widestLabel = Size(138, 24);

/// 测试用的节点半径。
const double _nodeRadius = 8;

/// 标签与节点圆周的间距。
const double _labelGap = 6;

/// 标签到画布边缘的留白。
const double _labelEdge = 2;

/// 画布底部状态行的高度，标签底边停在它上方。
const double _statusRowHeight = 30;

/// 列距上限 128 与行距上限 44 合成的邻居到焦点距离上限。
const double _focusReach = 140;

const Key _canvasKey = ValueKey<String>('graph-canvas');

void main() {
  test('小图的每个节点都落在画布可用区域内', () {
    for (final Size size in _canvases) {
      final Rect rect = memoryGraphViewportRect(size);
      expect(rect.left, greaterThan(2));
      expect(rect.top, greaterThan(2));
      expect(rect.right, lessThan(size.width - 2));
      expect(rect.bottom, lessThan(size.height - 2));
      for (int count = 1; count <= 8; count++) {
        final List<Offset> positions = projectMemoryGraphNodes(
          _nodes(count),
          size,
        );
        expect(positions, hasLength(count));
        for (final Offset position in positions) {
          expect(
            _inside(rect, position),
            isTrue,
            reason: '$size 下 $count 个节点的节点中心 $position 越出 $rect',
          );
        }
      }
    }
  });

  test('节点布局随画布尺寸等比适配并居中', () {
    final List<AssistantMemoryGraphNode> nodes = _nodes(4);
    final List<Offset> small = projectMemoryGraphNodes(
      nodes,
      const Size(400, 300),
    );
    final List<Offset> large = projectMemoryGraphNodes(
      nodes,
      const Size(800, 600),
    );
    final Rect smallRect = memoryGraphViewportRect(const Size(400, 300));
    final Rect largeRect = memoryGraphViewportRect(const Size(800, 600));
    final Rect smallBounds = _boundsOf(small);
    final Rect largeBounds = _boundsOf(large);

    // 节点整体按可用区域等比放大，而不是固定像素散布。
    expect(largeBounds.width / smallBounds.width, greaterThan(2));
    expect(largeBounds.height / smallBounds.height, greaterThan(2));

    // 内容居中，且占满可用区域的短边，不稀疏散布到四角。
    for (final (Rect rect, Rect bounds) in <(Rect, Rect)>[
      (smallRect, smallBounds),
      (largeRect, largeBounds),
    ]) {
      expect(bounds.center.dx, closeTo(rect.center.dx, .01));
      expect(bounds.center.dy, closeTo(rect.center.dy, .01));
      expect(
        max(bounds.width / rect.width, bounds.height / rect.height),
        greaterThan(.75),
      );
    }
  });

  test('小图的节点与可见标签都完整显示在画布内，标签一律挂在节点下方', () {
    for (final Size size in _canvases) {
      for (int count = 1; count <= 8; count++) {
        final List<MemoryGraphLabelCandidate> candidates = _candidatesAt(
          projectMemoryGraphNodes(_nodes(count), size),
        );
        final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
          candidates: candidates,
          size: size,
        );
        expect(slots, hasLength(count), reason: '$size 下 $count 个节点的标签各有一个落位');
        final Map<String, Offset> centers = <String, Offset>{
          for (final MemoryGraphLabelCandidate candidate in candidates)
            candidate.id: candidate.center,
        };
        for (final MemoryGraphLabelSlot slot in slots) {
          _expectLabelBelow(
            slot.rect,
            centers[slot.id]!,
            _nodeRadius,
            _widestLabel,
            size,
            reason: '$size 下 $count 个节点的标签 ${slot.id}',
          );
        }
      }
    }
  });

  test('标签横向夹进画布，贴边节点也不换到左右两侧', () {
    for (final Size size in _canvases) {
      for (final Offset center in <Offset>[
        Offset(_labelEdge, size.height / 2),
        Offset(size.width / 2, size.height / 2),
        Offset(size.width - _labelEdge, size.height / 2),
        Offset(0, size.height / 2),
        Offset(size.width, size.height / 2),
      ]) {
        final Rect rect = layoutMemoryGraphLabels(
          items: <(Offset, double, Size)>[(center, _nodeRadius, _widestLabel)],
          size: size,
        ).single;
        _expectLabelBelow(
          rect,
          center,
          _nodeRadius,
          _widestLabel,
          size,
          reason: '$size 下节点 $center 的标签',
        );
      }
    }
  });

  test('接近底部时标签整体上移，不压底部状态行', () {
    for (final Size size in _canvases) {
      final double footerTop = size.height - _statusRowHeight;
      for (final double dy in <double>[
        footerTop - _labelEdge - _widestLabel.height,
        footerTop - 1,
        size.height - 4,
        size.height + 40,
      ]) {
        final Offset center = Offset(size.width / 2, dy);
        final Rect rect = layoutMemoryGraphLabels(
          items: <(Offset, double, Size)>[(center, _nodeRadius, _widestLabel)],
          size: size,
        ).single;
        expect(
          rect.top,
          lessThanOrEqualTo(center.dy + _nodeRadius + _labelGap),
          reason: '$size 下贴底节点 $center 的标签只会整体上移，不会被推到更下面',
        );
        expect(
          rect.bottom,
          lessThanOrEqualTo(footerTop),
          reason: '$size 下贴底节点 $center 的标签不压底部 30 像素状态行',
        );
        _expectLabelBelow(
          rect,
          center,
          _nodeRadius,
          _widestLabel,
          size,
          reason: '$size 下贴底节点 $center 的标签',
        );
      }
    }
  });

  test('被近处节点盖住大半的节点不画标签', () {
    const Size size = Size(420, 320);
    final MemoryGraphLabelCandidate near = _candidate(
      'near',
      const Offset(200, 120),
      depth: -.4,
    );
    final MemoryGraphLabelCandidate far = _candidate(
      'far',
      const Offset(211, 120),
      depth: .6,
    );
    // 圆心距 11 不超过近节点半径 8 加远节点半径的一半 4，远节点算被遮挡。
    expect(
      memoryGraphVisibleLabelIds(
        candidates: <MemoryGraphLabelCandidate>[near, far],
        size: size,
      ),
      <String>['near'],
      reason: '远节点的圆被近节点吃掉大半，不再画它的标签',
    );

    // 圆心距 13 超过遮挡阈值 12，远近两个节点都可见；远的先画。
    final MemoryGraphLabelCandidate edge = _candidate(
      'edge',
      const Offset(213, 120),
      depth: .6,
    );
    final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
      candidates: <MemoryGraphLabelCandidate>[near, edge],
      size: size,
    );
    expect(
      slots.map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['edge', 'near'],
      reason: '没被盖住的节点照常出标签，远节点的标签先画',
    );
    final Map<String, Rect> rects = <String, Rect>{
      for (final MemoryGraphLabelSlot slot in slots) slot.id: slot.rect,
    };
    _expectLabelBelow(
      rects['edge']!,
      const Offset(213, 120),
      _nodeRadius,
      _widestLabel,
      size,
      reason: '未被遮挡的远节点标签',
    );
  });

  test('节点投影中心在画布之外时不画标签，贴边节点仍有标签', () {
    const Size size = Size(420, 320);
    for (final Offset center in <Offset>[
      const Offset(-20, 160),
      const Offset(440, 160),
      const Offset(210, -10),
      const Offset(210, 330),
    ]) {
      expect(
        memoryGraphVisibleLabelIds(
          candidates: <MemoryGraphLabelCandidate>[_candidate('node', center)],
          size: size,
        ),
        isEmpty,
        reason: '$center 的节点已经消失在画布外，标签也不出现',
      );
    }
    // 中心刚出画布 2 像素以内仍算可见，标签夹回画布内。
    for (final Offset center in <Offset>[
      const Offset(-_labelEdge, 160),
      Offset(size.width + _labelEdge, 160),
      const Offset(210, -_labelEdge),
    ]) {
      final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
        candidates: <MemoryGraphLabelCandidate>[_candidate('node', center)],
        size: size,
      );
      expect(slots, hasLength(1), reason: '$center 仍在 2 像素余量内');
      final Rect rect = slots.single.rect;
      expect(rect.left, greaterThanOrEqualTo(_labelEdge - .01));
      expect(rect.right, lessThanOrEqualTo(size.width - _labelEdge + .01));
      expect(rect.top, greaterThanOrEqualTo(-.01));
      expect(
        rect.bottom,
        lessThanOrEqualTo(size.height - _statusRowHeight + .01),
      );
    }
  });

  test('标签夹进画布后仍放不下时就不画', () {
    final MemoryGraphLabelCandidate wide = _candidate(
      'wide',
      const Offset(60, 40),
    );
    expect(
      memoryGraphVisibleLabelIds(
        candidates: <MemoryGraphLabelCandidate>[wide],
        size: const Size(120, 100),
      ),
      isEmpty,
      reason: '画布比最宽标签还窄，夹完仍放不下',
    );
    final MemoryGraphLabelCandidate low = _candidate(
      'low',
      const Offset(160, 20),
      size: const Size(60, 24),
    );
    expect(
      memoryGraphVisibleLabelIds(
        candidates: <MemoryGraphLabelCandidate>[low],
        size: const Size(320, 40),
      ),
      isEmpty,
      reason: '画布高度放不下状态行上方的标签',
    );
    expect(
      memoryGraphVisibleLabelIds(
        candidates: <MemoryGraphLabelCandidate>[wide],
        size: const Size(320, 240),
      ),
      <String>['wide'],
      reason: '正常画布上同一标签照常出现',
    );
  });

  test('标签按深度从远到近绘制', () {
    const Size size = Size(420, 320);
    final List<MemoryGraphLabelCandidate> candidates =
        <MemoryGraphLabelCandidate>[
          _candidate(
            'mid',
            const Offset(200, 140),
            radius: 4,
            depth: .1,
            size: const Size(60, 20),
          ),
          _candidate(
            'far',
            const Offset(100, 100),
            radius: 4,
            depth: .8,
            size: const Size(60, 20),
          ),
          _candidate(
            'near',
            const Offset(300, 220),
            radius: 4,
            depth: -.6,
            size: const Size(60, 20),
          ),
        ];
    final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
      candidates: candidates,
      size: size,
    );
    expect(
      slots.map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['far', 'mid', 'near'],
      reason: '远的先画、近的后画，近处标签盖住远处标签',
    );
  });

  test('标签重叠时保留优先级高者，选中与悬停的必留', () {
    const Size size = Size(420, 320);
    final MemoryGraphLabelCandidate base = _candidate(
      'base',
      const Offset(200, 100),
      depth: .5,
      priority: 2,
      size: const Size(60, 20),
    );
    final MemoryGraphLabelCandidate under = _candidate(
      'under',
      const Offset(210, 118),
      depth: -.2,
      priority: 0,
      size: const Size(60, 20),
    );
    // 圆心距 20.6 超过遮挡阈值 12，两个节点都可见；标签矩形在纵向叠 2 像素。
    expect(
      layoutMemoryGraphVisibleLabels(
        candidates: <MemoryGraphLabelCandidate>[under, base],
        size: size,
      ).map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['base'],
      reason: '标签重叠时剔除低优先级标签',
    );
    expect(
      layoutMemoryGraphVisibleLabels(
        candidates: <MemoryGraphLabelCandidate>[under, base],
        size: size,
        selectedId: 'under',
      ).map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['base', 'under'],
      reason: '选中节点的标签必留，远处标签先画',
    );
    expect(
      layoutMemoryGraphVisibleLabels(
        candidates: <MemoryGraphLabelCandidate>[under, base],
        size: size,
        hoveredId: 'under',
      ).map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['base', 'under'],
      reason: '悬停节点的标签必留',
    );
    final MemoryGraphLabelCandidate peer = _candidate(
      'peer',
      const Offset(200, 100),
      depth: .5,
      priority: 0,
      size: const Size(60, 20),
    );
    expect(
      layoutMemoryGraphVisibleLabels(
        candidates: <MemoryGraphLabelCandidate>[peer, under],
        size: size,
      ).map((MemoryGraphLabelSlot slot) => slot.id),
      <String>['peer', 'under'],
      reason: '优先级相同时都保留，由绘制顺序决定前后',
    );
  });

  test('选中节点即使被遮挡、贴边，标签仍出现', () {
    const Size size = Size(420, 320);
    final List<MemoryGraphLabelCandidate> candidates =
        <MemoryGraphLabelCandidate>[
          _candidate('near', const Offset(200, 120), depth: -.4),
          _candidate('far', const Offset(211, 120), depth: .6),
        ];
    final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
      candidates: candidates,
      size: size,
      selectedId: 'far',
    );
    expect(slots.map((MemoryGraphLabelSlot slot) => slot.id), <String>[
      'far',
      'near',
    ], reason: '选中节点被近处节点挡住时仍保留标签');
    final Map<String, Rect> rects = <String, Rect>{
      for (final MemoryGraphLabelSlot slot in slots) slot.id: slot.rect,
    };
    _expectLabelBelow(
      rects['far']!,
      const Offset(211, 120),
      _nodeRadius,
      _widestLabel,
      size,
      reason: '被选中节点的标签仍挂在它下方',
    );

    final MemoryGraphLabelCandidate edge = _candidate(
      'edge',
      const Offset(_labelEdge, 160),
    );
    final List<MemoryGraphLabelSlot> edgeSlots = layoutMemoryGraphVisibleLabels(
      candidates: <MemoryGraphLabelCandidate>[edge],
      size: size,
      selectedId: 'edge',
    );
    expect(edgeSlots, hasLength(1), reason: '贴边节点被选中时标签仍出现');
    expect(edgeSlots.single.rect.left, _labelEdge);
  });

  test('旋转与缩放后标签仍在对应节点下方，不左右跳变', () {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    const List<double> yaws = <double>[-2.4, -.8, .6, 2, 3];
    const List<double> pitches = <double>[-1.2, 0, .3, 1.2];
    const List<double> zooms = <double>[.6, 1];
    for (final Size size in _canvases) {
      for (final double yaw in yaws) {
        for (final double pitch in pitches) {
          for (final double zoom in zooms) {
            final List<MemoryGraphLabelCandidate> candidates = _candidatesAt(
              projectMemoryGraphNodes(
                graph.nodes,
                size,
                yaw: yaw,
                pitch: pitch,
                zoom: zoom,
              ),
            );
            final List<MemoryGraphLabelSlot> slots =
                layoutMemoryGraphVisibleLabels(
                  candidates: candidates,
                  size: size,
                );
            expect(slots, hasLength(graph.nodes.length));
            final Map<String, Offset> centers = <String, Offset>{
              for (final MemoryGraphLabelCandidate candidate in candidates)
                candidate.id: candidate.center,
            };
            for (final MemoryGraphLabelSlot slot in slots) {
              _expectLabelBelow(
                slot.rect,
                centers[slot.id]!,
                _nodeRadius,
                _widestLabel,
                size,
                reason:
                    '$size 下 yaw=$yaw pitch=$pitch zoom=$zoom 的标签 ${slot.id}',
              );
            }
          }
        }
      }
      // 聚焦布局走另一套投影，标签规则相同。
      for (final AssistantMemoryGraphNode focus in graph.nodes) {
        final List<MemoryGraphLabelCandidate> candidates = _candidatesAt(
          projectMemoryGraphFocusNodes(graph, size, focus.id),
        );
        final List<MemoryGraphLabelSlot> slots = layoutMemoryGraphVisibleLabels(
          candidates: candidates,
          size: size,
        );
        expect(slots, hasLength(graph.nodes.length));
        final Map<String, Offset> centers = <String, Offset>{
          for (final MemoryGraphLabelCandidate candidate in candidates)
            candidate.id: candidate.center,
        };
        for (final MemoryGraphLabelSlot slot in slots) {
          _expectLabelBelow(
            slot.rect,
            centers[slot.id]!,
            _nodeRadius,
            _widestLabel,
            size,
            reason: '$size 下聚焦 ${focus.id} 的标签 ${slot.id}',
          );
        }
      }
    }
  });

  test('同一份数据重复排布的结果完全一致', () {
    for (final Size size in _canvases) {
      final List<Offset> positions = projectMemoryGraphNodes(_nodes(6), size);
      final List<MemoryGraphLabelCandidate> candidates =
          <MemoryGraphLabelCandidate>[
            for (int index = 0; index < positions.length; index++)
              _candidate(
                'node-$index',
                positions[index],
                size: Size(40.0 + index * 8, 21),
              ),
          ];
      final List<MemoryGraphLabelSlot> first = layoutMemoryGraphVisibleLabels(
        candidates: candidates,
        size: size,
      );
      for (int round = 0; round < 3; round++) {
        expect(
          layoutMemoryGraphVisibleLabels(candidates: candidates, size: size),
          first,
          reason: '$size 下同一份数据第 $round 次重复排布应与首次完全一致',
        );
      }
    }
  });

  test('典型图谱的连线长度不超过画布短边', () {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    final Map<String, int> indexOf = <String, int>{
      for (int index = 0; index < graph.nodes.length; index++)
        graph.nodes[index].id: index,
    };
    for (final Size size in _canvases) {
      final List<Offset> positions = projectMemoryGraphNodes(graph.nodes, size);
      final double limit = min(size.width, size.height) * .8;
      for (final AssistantMemoryGraphEdge edge in graph.edges) {
        final double length =
            (positions[indexOf[edge.from]!] - positions[indexOf[edge.to]!])
                .distance;
        expect(
          length,
          lessThanOrEqualTo(limit),
          reason: '$size 下 ${edge.from} → ${edge.to} 的连线长 $length',
        );
      }
    }
  });

  test('聚焦布局把焦点与一跳邻居收进画布', () {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    for (final Size size in _canvases) {
      final Rect rect = memoryGraphViewportRect(size);
      for (final AssistantMemoryGraphNode focus in graph.nodes) {
        final List<Offset> positions = projectMemoryGraphFocusNodes(
          graph,
          size,
          focus.id,
        );
        expect(positions, hasLength(graph.nodes.length));
        expect(positions.last, rect.center);
        for (final Offset position in positions) {
          expect(
            _inside(rect, position),
            isTrue,
            reason: '$size 下聚焦 ${focus.id} 的节点 $position 越出 $rect',
          );
        }
        for (final Offset position in positions.take(positions.length - 1)) {
          expect((position - rect.center).distance, lessThan(_focusReach));
        }
      }
    }
  });

  test('旋转角度不设上限：连续上下拖动可以一直翻转', () {
    // 俯仰不再夹在 ±1.4：一次大幅下拖就能越过旧上限。
    final ({double yaw, double pitch}) far = nextGraphRotation(
      yaw: .6,
      pitch: .3,
      delta: const Offset(0, 400),
    );
    expect(far.pitch.abs(), greaterThan(1.4), reason: '俯仰越过旧夹取上限');
    expect(far.pitch.abs(), lessThanOrEqualTo(pi), reason: '角度归一到一圈内');
    expect(
      far.pitch,
      closeTo(.3 + 400 * .008 - 2 * pi, 1e-9),
      reason: '归一只为精度，等价于直接累加',
    );

    // 继续翻转：俯仰一直变化，不会被夹回同一个值。
    ({double yaw, double pitch}) state = (yaw: .6, pitch: .3);
    final List<double> pitches = <double>[];
    for (int step = 0; step < 12; step++) {
      state = nextGraphRotation(
        yaw: state.yaw,
        pitch: state.pitch,
        delta: const Offset(30, 120),
      );
      expect(state.yaw.isFinite, isTrue);
      expect(state.pitch.isFinite, isTrue);
      pitches.add(state.pitch);
    }
    expect(pitches.toSet().length, greaterThan(6), reason: '俯仰应持续变化');
    expect(
      pitches.every((double value) => value.abs() <= pi),
      isTrue,
      reason: '任何一帧的角度都在一圈内',
    );

    // 细碎拖动时角度连续变化，不因越过极点出现跳变。
    final ({double yaw, double pitch}) before = nextGraphRotation(
      yaw: 0,
      pitch: pi / 2 - .004,
      delta: Offset.zero,
    );
    final ({double yaw, double pitch}) after = nextGraphRotation(
      yaw: before.yaw,
      pitch: before.pitch,
      delta: const Offset(0, 2),
    );
    expect((after.pitch - before.pitch).abs(), lessThan(.02));
  });

  test('任意俯仰角下节点投影与标签仍然有效', () {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    const List<double> pitches = <double>[-6, -3, -1.6, 1.6, 3, 6];
    const List<double> yaws = <double>[-2.4, .6, 3];
    for (final Size size in _canvases) {
      for (final double yaw in yaws) {
        for (final double pitch in pitches) {
          final List<MemoryGraphLabelCandidate> candidates = _candidatesAt(
            projectMemoryGraphNodes(graph.nodes, size, yaw: yaw, pitch: pitch),
          );
          final Rect viewport = memoryGraphViewportRect(size);
          for (final MemoryGraphLabelCandidate candidate in candidates) {
            expect(
              candidate.center.dx.isFinite && candidate.center.dy.isFinite,
              isTrue,
              reason: '$size yaw=$yaw pitch=$pitch 投影不能出现 NaN/Inf',
            );
            expect(
              _inside(viewport, candidate.center),
              isTrue,
              reason: '$size yaw=$yaw pitch=$pitch 节点越出画布：${candidate.center}',
            );
          }
          final List<MemoryGraphLabelSlot> slots =
              layoutMemoryGraphVisibleLabels(
                candidates: candidates,
                size: size,
              );
          expect(slots, hasLength(candidates.length));
          final Map<String, Offset> centers = <String, Offset>{
            for (final MemoryGraphLabelCandidate candidate in candidates)
              candidate.id: candidate.center,
          };
          for (final MemoryGraphLabelSlot slot in slots) {
            _expectLabelBelow(
              slot.rect,
              centers[slot.id]!,
              _nodeRadius,
              _widestLabel,
              size,
              reason: '$size yaw=$yaw pitch=$pitch 的标签 ${slot.id}',
            );
          }
        }
      }
    }
  });

  testWidgets('只为可见节点画标签，标签整体留在画布内', (WidgetTester tester) async {
    const Size size = Size(700, 460);
    const int count = 6;
    final AssistantMemoryGraphSnapshot graph = AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        for (int index = 0; index < count; index++)
          AssistantMemoryGraphNode(
            id: 'module-$index',
            title: '模块节点 $index',
            kind: 'module',
          ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: SizedBox.fromSize(
              size: size,
              child: AssistantMemoryGraph3D(graph: graph),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    final List<Offset> labelOrigins = _labelOrigins();
    expect(
      labelOrigins,
      hasLength(count),
      reason: '默认视图里所有节点都没有被遮挡，每个节点画出自己的标签',
    );
    for (final Offset origin in labelOrigins) {
      expect(origin.dx, greaterThan(0));
      expect(origin.dy, greaterThan(0));
      expect(origin.dx, lessThan(size.width));
      expect(
        origin.dy,
        lessThan(size.height - _statusRowHeight),
        reason: '标签文字不压底部状态行',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('缩小视图后被遮挡与已经消失的节点不再画文字', (WidgetTester tester) async {
    const Size size = Size(320, 240);
    const int count = 20;
    final AssistantMemoryGraphSnapshot graph = AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        for (int index = 0; index < count; index++)
          AssistantMemoryGraphNode(
            id: 'module-$index',
            title: '模块节点 $index',
            kind: 'module',
          ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: SizedBox.fromSize(
              size: size,
              child: AssistantMemoryGraph3D(graph: graph),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));
    final int before = _labelOrigins().length;
    expect(before, greaterThan(0), reason: '初始视图里节点都在画布内');

    // 滚轮缩小到 0.25 倍左右，节点挤在一起，近处节点盖住远处节点。
    final Offset center = tester.getCenter(find.byType(AssistantMemoryGraph3D));
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 1400)));
    await tester.pump(const Duration(milliseconds: 16));

    final List<Offset> origins = _labelOrigins();
    expect(origins.length, lessThan(count), reason: '被近处节点盖住的节点不再画标签');
    expect(origins, isNotEmpty, reason: '最前面的节点仍然有标签');
    expect(origins.length, lessThan(before));
    for (final Offset origin in origins) {
      expect(origin.dx, greaterThan(0));
      expect(origin.dy, greaterThan(0));
      expect(origin.dx, lessThan(size.width));
      expect(
        origin.dy,
        lessThan(size.height - _statusRowHeight),
        reason: '标签文字不压底部状态行',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('默认视图按适配坐标布点，画布尺寸变化后重新适配', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    final List<String> selected = <String>[];
    Size size = const Size(420, 320);

    Widget host() => MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox.fromSize(
            size: size,
            child: AssistantMemoryGraph3D(
              graph: graph,
              onSelect: (AssistantMemoryGraphNode node) =>
                  selected.add(node.id),
            ),
          ),
        ),
      ),
    );

    Future<void> tapNode(int index, Size canvas) async {
      final Offset origin = tester.getTopLeft(
        find.byType(AssistantMemoryGraph3D),
      );
      final List<Offset> positions = projectMemoryGraphNodes(
        graph.nodes,
        canvas,
      );
      await tester.tapAt(origin + positions[index]);
      await tester.pump(const Duration(milliseconds: 16));
    }

    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 16));
    await tapNode(2, size);
    expect(selected, <String>[graph.nodes[2].id]);

    size = const Size(300, 220);
    await tester.pumpWidget(host());
    await tester.pump(const Duration(milliseconds: 16));
    selected.clear();
    await tapNode(2, size);
    expect(selected, <String>[
      graph.nodes[2].id,
    ], reason: '画布缩小后节点按新尺寸重新适配，命中位置跟随');
  });

  testWidgets('拖拽与滚轮缩放后的视图不会被重建拉回初始适配', (WidgetTester tester) async {
    final AssistantMemoryGraphSnapshot graph = _codeSnapshot();
    final ValueNotifier<int> revision = ValueNotifier<int>(0);
    addTearDown(revision.dispose);

    await tester.pumpWidget(
      ValueListenableBuilder<int>(
        valueListenable: revision,
        builder: (BuildContext context, int value, Widget? child) =>
            MaterialApp(
              home: Scaffold(
                body: Center(
                  child: RepaintBoundary(
                    key: _canvasKey,
                    child: SizedBox.fromSize(
                      size: const Size(420, 320),
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
        child: AssistantMemoryGraph3D(graph: graph),
      ),
    );
    await tester.pump(const Duration(milliseconds: 16));

    final Uint8List initial = await _pixels(tester);
    await tester.drag(
      find.byType(AssistantMemoryGraph3D),
      const Offset(140, -40),
    );
    await tester.pump(const Duration(milliseconds: 16));
    final Uint8List rotated = await _pixels(tester);
    expect(listEquals(initial, rotated), isFalse, reason: '拖拽旋转应改变画面');
    revision.value = 1;
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      listEquals(await _pixels(tester), rotated),
      isTrue,
      reason: '重建不得把旋转后的视图拉回初始适配',
    );

    final Offset center = tester.getCenter(find.byType(AssistantMemoryGraph3D));
    final TestPointer pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pump(const Duration(milliseconds: 16));
    final Uint8List zoomed = await _pixels(tester);
    expect(listEquals(rotated, zoomed), isFalse, reason: '滚轮应改变缩放');
    revision.value = 2;
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      listEquals(await _pixels(tester), zoomed),
      isTrue,
      reason: '重建不得把缩放后的视图拉回初始适配',
    );
  });
}

List<AssistantMemoryGraphNode> _nodes(int count) => <AssistantMemoryGraphNode>[
  for (int index = 0; index < count; index++)
    AssistantMemoryGraphNode(
      id: 'node-$index',
      title: '节点 $index',
      kind: index.isEven ? 'module' : 'code-file',
    ),
];

/// 构造一个标签候选；默认用测试用的节点半径与最宽标签。
MemoryGraphLabelCandidate _candidate(
  String id,
  Offset center, {
  double radius = _nodeRadius,
  double depth = 0,
  int priority = 0,
  Size size = _widestLabel,
}) => MemoryGraphLabelCandidate(
  id: id,
  center: center,
  radius: radius,
  depth: depth,
  priority: priority,
  size: size,
);

/// 把投影坐标包成等深度的标签候选，只验证落位与可见性判定。
List<MemoryGraphLabelCandidate> _candidatesAt(
  List<Offset> positions, {
  Size label = _widestLabel,
}) => <MemoryGraphLabelCandidate>[
  for (int index = 0; index < positions.length; index++)
    _candidate('slot-$index', positions[index], size: label),
];

/// 收集当前画布上实际画出的标签文字落笔位置。
List<Offset> _labelOrigins() {
  final Finder painter = find
      .descendant(
        of: find.byType(AssistantMemoryGraph3D),
        matching: find.byType(CustomPaint),
      )
      .first;
  final List<Offset> origins = <Offset>[];
  expect(
    painter,
    paints..everything((Symbol method, List<dynamic> arguments) {
      if (method == #drawParagraph) {
        origins.add(arguments[1] as Offset);
      }
      return true;
    }),
  );
  return origins;
}

/// 与截图同构的四个 项目认知 对象：两个轮询对象在极点两端，连线最长。
AssistantMemoryGraphSnapshot _codeSnapshot() =>
    const AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        AssistantMemoryGraphNode(
          id: 'object:code:index.html',
          title: 'index.html',
          kind: 'code-file',
        ),
        AssistantMemoryGraphNode(
          id: 'object:code:AGENTS.md',
          title: 'AGENTS.md',
          kind: 'code-file',
        ),
        AssistantMemoryGraphNode(
          id: 'object:database:catalog',
          title: 'catalog.db',
          kind: 'code-symbol',
        ),
        AssistantMemoryGraphNode(
          id: 'memory:convention',
          title: '页面约定',
          kind: 'fact',
        ),
      ],
      edges: <AssistantMemoryGraphEdge>[
        AssistantMemoryGraphEdge(
          'object:code:index.html',
          'object:code:AGENTS.md',
          '对象引用',
        ),
        AssistantMemoryGraphEdge(
          'object:code:AGENTS.md',
          'object:database:catalog',
          '定义',
        ),
        AssistantMemoryGraphEdge(
          'object:database:catalog',
          'memory:convention',
          '提及',
        ),
      ],
    );

Rect _boundsOf(List<Offset> points) {
  double left = double.infinity, top = double.infinity;
  double right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final Offset point in points) {
    left = min(left, point.dx);
    right = max(right, point.dx);
    top = min(top, point.dy);
    bottom = max(bottom, point.dy);
  }
  return Rect.fromLTRB(left, top, right, bottom);
}

bool _inside(Rect rect, Offset point) =>
    point.dx >= rect.left - .01 &&
    point.dx <= rect.right + .01 &&
    point.dy >= rect.top - .01 &&
    point.dy <= rect.bottom + .01;

/// 断言一个标签槽位符合「始终挂在节点正下方」的规则。
///
/// 横向以节点为中心，只有贴住画布左右边缘时才夹到留白处；纵向紧贴节点圆周下方，
/// 接近底部状态行时整体上移、底边停在状态行上方。两种夹取都不会把标签换到
/// 节点的上方、左侧或右侧。
void _expectLabelBelow(
  Rect rect,
  Offset center,
  double radius,
  Size label,
  Size size, {
  String reason = '',
}) {
  String withReason(String message) =>
      reason.isEmpty ? message : '$reason：$message';
  // Rect 的宽高是两边相减得到，浮点误差下用容差比较。
  expect(
    rect.width,
    closeTo(label.width, .01),
    reason: withReason('标签宽度等于测量出的宽度'),
  );
  expect(
    rect.height,
    closeTo(label.height, .01),
    reason: withReason('标签高度等于测量出的高度'),
  );

  final double naturalTop = center.dy + radius + _labelGap;
  final double bottomLimit =
      size.height - _statusRowHeight - _labelEdge - label.height;
  final bool clampedBottom = naturalTop > bottomLimit + .01;
  expect(
    rect.top,
    closeTo(clampedBottom ? bottomLimit : naturalTop, .01),
    reason: withReason(clampedBottom ? '接近底部时整体上移，底边停在状态行上方' : '标签紧贴节点圆周下方'),
  );
  if (clampedBottom) {
    expect(
      rect.bottom,
      closeTo(size.height - _statusRowHeight - _labelEdge, .01),
      reason: withReason('底部夹取时标签底边停在状态行上方的留白处'),
    );
  } else {
    expect(
      rect.top,
      greaterThanOrEqualTo(center.dy + radius),
      reason: withReason('标签完整落在节点圆周下方'),
    );
  }

  final double naturalLeft = center.dx - label.width / 2;
  final double maxLeft = max(_labelEdge, size.width - _labelEdge - label.width);
  expect(
    rect.left,
    closeTo(naturalLeft.clamp(_labelEdge, maxLeft), .01),
    reason: withReason('横向以节点中心对齐，越出画布时才夹到留白处'),
  );
  expect(
    rect.left,
    greaterThanOrEqualTo(_labelEdge - .01),
    reason: withReason('标签不越出画布左边'),
  );
  expect(
    rect.right,
    lessThanOrEqualTo(size.width - _labelEdge + .01),
    reason: withReason('标签不越出画布右边'),
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(size.height - _statusRowHeight + .01),
    reason: withReason('标签不压底部状态行'),
  );
  // 标签整体不在节点的左侧或右侧：旋转时不会在上下左右之间跳变。
  expect(
    rect.left,
    lessThanOrEqualTo(center.dx + radius + .01),
    reason: withReason('标签不整体落在节点右侧'),
  );
  expect(
    rect.right,
    greaterThanOrEqualTo(center.dx - radius - .01),
    reason: withReason('标签不整体落在节点左侧'),
  );
}

Future<Uint8List> _pixels(WidgetTester tester) async {
  final RenderRepaintBoundary boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(_canvasKey));
  late Uint8List pixels;
  await tester.runAsync(() async {
    final ui.Image image = await boundary.toImage();
    try {
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      pixels = data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  });
  return pixels;
}
