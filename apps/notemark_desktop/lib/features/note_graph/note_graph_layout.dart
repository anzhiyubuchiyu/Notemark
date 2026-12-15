import 'dart:math' as math;
import 'dart:ui' show Offset;

/// 图谱节点：内容 ID、标题与类型，带可变的布局坐标与连接度。
class NoteGraphNode {
  NoteGraphNode({
    required this.id,
    required this.title,
    required this.kind,
    this.x = 0,
    this.y = 0,
    this.degree = 0,
  });

  final String id;
  final String title;
  final String kind;
  double x;
  double y;
  int degree;
}

/// 图谱边：由来源内容指向目标内容。
class NoteGraphEdge {
  const NoteGraphEdge({required this.sourceId, required this.targetId});

  final String sourceId;
  final String targetId;
}

/// 箭头尖端与目标圆外沿之间的空隙：箭头不压进节点圆里。
const double _arrowGap = 2;

/// 箭头沿连线方向的长度。
const double _arrowLength = 9;

/// 箭头宽度的一半：箭头总宽 8。
const double _arrowHalfWidth = 4;

/// 一条引用边的箭头几何：线段从来源圆外沿出发，实心箭头指向目标。
///
/// 线段在目标圆外沿再留 [_arrowGap] 处收尾，箭头尖端就是线段的终点，
/// 因此箭头整体落在目标节点圆外，不会盖住节点本身。
class NoteGraphEdgeArrow {
  const NoteGraphEdgeArrow({
    required this.start,
    required this.tip,
    required this.leftWing,
    required this.rightWing,
  });

  /// 线段起点：来源圆外沿上的一点。
  final Offset start;

  /// 箭头尖端：目标圆外沿再退 [_arrowGap]。
  final Offset tip;

  /// 箭头左翼顶点。
  final Offset leftWing;

  /// 箭头右翼顶点。
  final Offset rightWing;

  /// 实心箭头的三个顶点（尖端 + 两翼），可直接连成三角形填充。
  List<Offset> get triangle => <Offset>[tip, leftWing, rightWing];
}

/// 计算一条边的箭头几何；两端圆太近或两点重合时返回 null。
///
/// [from] / [to] 是两端节点圆心，[fromRadius] / [toRadius] 是两端节点半径。
/// 连线方向是 `from → to`：起点落在来源圆外沿，尖端落在目标圆外沿再留
/// 2px 空隙，两翼在尖端后方一个箭头长度、左右各半个箭头宽度，整体是
/// 指向目标的等腰三角形。
NoteGraphEdgeArrow? noteGraphEdgeArrow({
  required Offset from,
  required Offset to,
  required double fromRadius,
  required double toRadius,
}) {
  final Offset delta = to - from;
  final double distance = delta.distance;
  if (distance <= 0.001) {
    return null;
  }
  final Offset direction = delta / distance;
  final double tipDistance = distance - toRadius - _arrowGap;
  // 起点到尖端之间放不下一个箭头时直接不画：短边的箭头会压住来源圆。
  if (tipDistance - fromRadius < _arrowLength) {
    return null;
  }
  final Offset tip = from + direction * tipDistance;
  final Offset base = tip - direction * _arrowLength;
  final Offset normal = Offset(-direction.dy, direction.dx);
  return NoteGraphEdgeArrow(
    start: from + direction * fromRadius,
    tip: tip,
    leftWing: base + normal * _arrowHalfWidth,
    rightWing: base - normal * _arrowHalfWidth,
  );
}

/// 力导向布局（Fruchterman–Reingold）。
///
/// 纯函数式：只改写 [nodes] 的 `x` / `y`，不持有任何状态；同一输入与同一种子
/// 得到确定的布局，便于测试与「重新布局」的稳定对比。
abstract final class NoteGraphLayout {
  /// 四周留白。收紧该值会缩小可用面积，让理想边长 k 自然收敛，
  /// 节点被约束在更小的中心区域，整体与相邻间距同步缩小。
  /// Fruchterman–Reingold 的均衡距离约为 k，人为继续缩小 k 会削弱斥力 k²/d，
  /// 反而拉大相邻节点间距并造成聚团，因此间距收敛统一通过收紧 padding 实现。
  static const double padding = 100;

  static void compute(
    List<NoteGraphNode> nodes,
    List<NoteGraphEdge> edges, {
    required double width,
    required double height,
    int? iterations,
    int seed = 17,
  }) {
    if (nodes.isEmpty) {
      return;
    }
    if (nodes.length == 1) {
      nodes.first.x = width / 2;
      nodes.first.y = height / 2;
      return;
    }

    final Map<String, int> indexOf = <String, int>{
      for (int i = 0; i < nodes.length; i += 1) nodes[i].id: i,
    };
    final List<List<int>> adjacency = List<List<int>>.generate(
      nodes.length,
      (_) => <int>[],
    );
    final Set<String> paired = <String>{};
    for (final NoteGraphEdge edge in edges) {
      final int? source = indexOf[edge.sourceId];
      final int? target = indexOf[edge.targetId];
      if (source == null || target == null || source == target) {
        continue;
      }
      final String key = source < target
          ? '$source>$target'
          : '$target>$source';
      if (!paired.add(key)) {
        continue;
      }
      adjacency[source].add(target);
      adjacency[target].add(source);
    }
    for (int i = 0; i < nodes.length; i += 1) {
      nodes[i].degree = adjacency[i].length;
    }

    final math.Random random = math.Random(seed);
    final double usableWidth = math.max(width - padding * 2, 1);
    final double usableHeight = math.max(height - padding * 2, 1);
    // k 基于收紧后的可用面积自然变小，均衡距离随之缩短。
    final double k = math.sqrt(usableWidth * usableHeight / nodes.length);
    final double centerX = width / 2;
    final double centerY = height / 2;

    final double baseAngle = random.nextDouble() * 2 * math.pi;
    // 初始环半径基于同一可用面积，随 k 同步收敛。
    final double baseRadius = math.min(usableWidth, usableHeight) * 0.3;
    for (int i = 0; i < nodes.length; i += 1) {
      final double angle =
          baseAngle +
          2 * math.pi * i / nodes.length +
          (random.nextDouble() - 0.5) * 0.7;
      final double radius = baseRadius * (0.75 + random.nextDouble() * 0.5);
      nodes[i].x = centerX + math.cos(angle) * radius;
      nodes[i].y = centerY + math.sin(angle) * radius;
    }

    final int rounds =
        iterations ??
        (nodes.length <= 150 ? 240 : (nodes.length <= 400 ? 140 : 80));
    double temperature = math.min(usableWidth, usableHeight) / 8;
    final double cooling = temperature / rounds;
    final List<double> dispX = List<double>.filled(nodes.length, 0);
    final List<double> dispY = List<double>.filled(nodes.length, 0);

    for (int round = 0; round < rounds; round += 1) {
      for (int i = 0; i < nodes.length; i += 1) {
        dispX[i] = 0;
        dispY[i] = 0;
      }

      for (int i = 0; i < nodes.length; i += 1) {
        for (int j = i + 1; j < nodes.length; j += 1) {
          double dx = nodes[i].x - nodes[j].x;
          double dy = nodes[i].y - nodes[j].y;
          double distance = math.sqrt(dx * dx + dy * dy);
          if (distance < 0.01) {
            dx = (random.nextDouble() - 0.5) * 0.2;
            dy = (random.nextDouble() - 0.5) * 0.2;
            distance = 0.01;
          }
          final double force = k * k / distance;
          final double fx = dx / distance * force;
          final double fy = dy / distance * force;
          dispX[i] += fx;
          dispY[i] += fy;
          dispX[j] -= fx;
          dispY[j] -= fy;
        }
      }

      for (int i = 0; i < nodes.length; i += 1) {
        for (final int j in adjacency[i]) {
          if (j <= i) {
            continue;
          }
          final double dx = nodes[i].x - nodes[j].x;
          final double dy = nodes[i].y - nodes[j].y;
          final double distance = math.max(math.sqrt(dx * dx + dy * dy), 0.01);
          final double force = distance * distance / k;
          final double fx = dx / distance * force;
          final double fy = dy / distance * force;
          dispX[i] -= fx;
          dispY[i] -= fy;
          dispX[j] += fx;
          dispY[j] += fy;
        }
      }

      for (int i = 0; i < nodes.length; i += 1) {
        final double length = math.sqrt(
          dispX[i] * dispX[i] + dispY[i] * dispY[i],
        );
        if (length < 0.0001) {
          continue;
        }
        final double step = math.min(length, temperature);
        nodes[i].x += dispX[i] / length * step;
        nodes[i].y += dispY[i] / length * step;
        nodes[i].x = nodes[i].x.clamp(padding, width - padding);
        nodes[i].y = nodes[i].y.clamp(padding, height - padding);
      }

      temperature = math.max(0.6, temperature - cooling);
    }

    if (nodes.length <= compactNodeLimit) {
      _compactCluster(nodes, width: width, height: height);
    }
  }

  /// 节点数不超过该值时按紧凑簇归一：2–5 个节点的图不会摊到画布两端。
  static const int compactNodeLimit = 5;

  /// 紧凑簇最长边在画布短边上的占比：约占一半，居中且不成一条长线。
  static const double compactExtentRatio = 0.5;

  /// 紧凑簇内任意两个节点的中心最小间距，小图节点不会叠在一起。
  static const double compactMinGap = 56;

  /// 把稀疏图收成画布中部的紧凑簇。
  ///
  /// 力导向的理想边长 k 随可用面积与节点数变化：节点很少时 k 很大（只有两
  /// 个节点一条边时会被摊到画布两端）。这里先把过近的节点按最小间距推开，
  /// 再按节点坐标的包围盒等比归一到 [compactExtentRatio] 的画布短边尺度并把
  /// 包围盒中心对齐画布中心，最后夹回画布留白内，保证小图是一个居中的紧凑
  /// 簇、标签也不出画布。
  static void _compactCluster(
    List<NoteGraphNode> nodes, {
    required double width,
    required double height,
  }) {
    _separateNodes(nodes);
    double left = double.infinity;
    double top = double.infinity;
    double right = -double.infinity;
    double bottom = -double.infinity;
    for (final NoteGraphNode node in nodes) {
      left = math.min(left, node.x);
      top = math.min(top, node.y);
      right = math.max(right, node.x);
      bottom = math.max(bottom, node.y);
    }
    final double centerX = (left + right) / 2;
    final double centerY = (top + bottom) / 2;
    final double span = math.max(math.max(right - left, bottom - top), 1);
    final double target = math.min(width, height) * compactExtentRatio;
    final double scale = target / span;
    final double minX = padding;
    final double maxX = math.max(width - padding, minX);
    final double minY = padding;
    final double maxY = math.max(height - padding, minY);
    for (final NoteGraphNode node in nodes) {
      node.x = (width / 2 + (node.x - centerX) * scale).clamp(minX, maxX);
      node.y = (height / 2 + (node.y - centerY) * scale).clamp(minY, maxY);
    }
  }

  /// 把中心间距小于 [compactMinGap] 的节点沿两者连线推开。
  ///
  /// 力导向留下的间距通常已足够，这里只兜底过近与完全重合的节点：重合时按
  /// 索引决定错开方向，同一输入仍得到同一结果。
  static void _separateNodes(List<NoteGraphNode> nodes) {
    for (int round = 0; round < 16; round += 1) {
      bool moved = false;
      for (int i = 0; i < nodes.length; i += 1) {
        for (int j = i + 1; j < nodes.length; j += 1) {
          double dx = nodes[j].x - nodes[i].x;
          double dy = nodes[j].y - nodes[i].y;
          double distance = math.sqrt(dx * dx + dy * dy);
          if (distance >= compactMinGap) {
            continue;
          }
          if (distance < 0.001) {
            dx = j.isEven ? 1 : -1;
            dy = 0;
            distance = 1;
          }
          final double push = (compactMinGap - distance) / 2;
          final double ux = dx / distance;
          final double uy = dy / distance;
          nodes[i].x -= ux * push;
          nodes[i].y -= uy * push;
          nodes[j].x += ux * push;
          nodes[j].y += uy * push;
          moved = true;
        }
      }
      if (!moved) {
        return;
      }
    }
  }
}

/// 关系图谱的强调集合：焦点节点本身，以及和它直接相连（出链或入链）的节点。
///
/// [focusId] 为空表示不分主次，返回空集；焦点不在图上时集合里只有它自己。
/// 悬停与选中都用这一份规则：高亮的永远是「焦点 + 一跳邻居」，其余淡化。
Set<String> noteGraphEmphasisNodes({
  required List<NoteGraphEdge> edges,
  required String? focusId,
}) {
  if (focusId == null) {
    return const <String>{};
  }
  final Set<String> result = <String>{focusId};
  for (final NoteGraphEdge edge in edges) {
    if (edge.sourceId == focusId && edge.targetId != focusId) {
      result.add(edge.targetId);
    } else if (edge.targetId == focusId && edge.sourceId != focusId) {
      result.add(edge.sourceId);
    }
  }
  return result;
}

/// 有焦点时非强调节点与连线的目标不透明度：其余部分整体提亮，形成主次。
const double noteGraphDimmedAlpha = .3;

/// 强调与淡化之间的过渡时长：120–200ms 之间，尊重系统「减少动效」。
const Duration noteGraphEmphasisTransition = Duration(milliseconds: 160);

/// 强调过渡中的不透明度：[progress] 在 0–1 之间时在 [previous] 与 [next] 之间插值。
///
/// 拖动节点或动效被关闭时直接取 [next]（[progress] = 1）。
double noteGraphEmphasisOpacity({
  required double previous,
  required double next,
  required double progress,
}) => previous + (next - previous) * progress.clamp(0.0, 1.0);
