import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// 内容渐进遮罩贴住哪一侧。
enum NotemarkFadeEdge { top, bottom }

/// 滚动内容贴近固定输入区时的渐进渐隐遮罩。
///
/// 只在靠近 [edge] 的一条渐隐带上把内容 alpha 由 1 过渡到 0，其余区域原样通过：
/// 正文滚到输入区上方时连续变淡，不再出现被卡片边缘硬切掉的断面。
///
/// 实现取 [ShaderMask] + 线性渐变（[BlendMode.dstIn] 只乘 alpha），不叠加
/// [BackdropFilter]：后者每个滚动帧都要重新采样背景做一次离屏模糊，桌面端高频
/// 滚动时开销明显；这里只多一层渐变合成，滚动路径上没有额外的逐帧绘制，也不含
/// 任何动画，因此不受「减少动效」偏好影响。
///
/// 渐隐带内用五段 alpha 逼近缓出曲线（贴边处衰减最快、靠近正文一侧最慢），
/// 正文不会一进入遮罩就整段消失。
class NotemarkContentFade extends StatelessWidget {
  const NotemarkContentFade({
    super.key,
    required this.child,
    this.edge = NotemarkFadeEdge.bottom,
    this.extent = AppContentFade.conversation,
  }) : assert(extent >= 0, '遮罩高度不能为负');

  final Widget child;

  /// 渐隐贴住哪一侧：输入区固定在底部时用 [NotemarkFadeEdge.bottom]。
  final NotemarkFadeEdge edge;

  /// 渐隐带高度：内容在这段距离内由不透明过渡到全透明。
  ///
  /// 为 0 时直通子件，不产生合成层（输入区隐藏的场景不需要遮罩）。
  final double extent;

  /// 渐隐带内的 alpha 分布：`(占渐隐带的比例, alpha)`。
  ///
  /// 比例 0 贴在 [edge] 一侧，比例 1 在渐隐带内侧（内容完全可见处）。
  static const List<({double at, double alpha})> _profile =
      <({double at, double alpha})>[
        (at: 0, alpha: 0),
        (at: 0.22, alpha: 0.20),
        (at: 0.48, alpha: 0.52),
        (at: 0.74, alpha: 0.80),
        (at: 1, alpha: 1),
      ];

  /// 生成遮罩渐变；[bounds] 是被遮罩内容的绘制区域。
  ///
  /// 抽成静态方法便于直接校验渐变分布，不必渲染整棵子树。
  static LinearGradient gradientFor({
    required Size bounds,
    required double extent,
    NotemarkFadeEdge edge = NotemarkFadeEdge.bottom,
  }) {
    final double height = bounds.height;
    // 内容比渐隐带还矮（或高度未知）时整块按渐隐带处理，避免除零。
    final double band = height <= 0 ? 1 : (extent / height).clamp(0.0, 1.0);
    final bool fadeAtBottom = edge == NotemarkFadeEdge.bottom;
    // 渐变坐标从「远离婚边的一侧」量起：alpha 在 [0, 1-band] 恒为 1，
    // 之后随接近 faded edge 递减到 0。
    final List<double> stops = <double>[];
    final List<Color> colors = <Color>[];
    void add(double stop, double alpha) {
      final double clamped = stop.clamp(0.0, 1.0);
      if (stops.isNotEmpty && clamped <= stops.last) return;
      stops.add(clamped);
      colors.add(Color.fromRGBO(0, 0, 0, alpha.clamp(0.0, 1.0)));
    }

    final double visibleEnd = 1 - band;
    if (visibleEnd > 0) add(0, 1);
    // 反向遍历：比例从内向外递减，对应的 stop 递增。
    for (final ({double at, double alpha}) step in _profile.reversed) {
      add(1 - step.at * band, step.alpha);
    }
    add(1, 0);
    return LinearGradient(
      begin: fadeAtBottom ? Alignment.topCenter : Alignment.bottomCenter,
      end: fadeAtBottom ? Alignment.bottomCenter : Alignment.topCenter,
      colors: colors,
      stops: stops,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (extent <= 0) return child;
    return ShaderMask(
      // 遮罩只改 alpha：内容 alpha × 渐变 alpha。
      blendMode: BlendMode.dstIn,
      shaderCallback: (Rect bounds) => gradientFor(
        bounds: bounds.size,
        extent: extent,
        edge: edge,
      ).createShader(bounds),
      child: child,
    );
  }
}
