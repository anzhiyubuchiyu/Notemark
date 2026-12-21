import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// 选中态视觉：列表行选中、悬停，以及文字选区在各类块上的统一取值。
///
/// 列表侧只靠一层极淡的品牌色底，浅色与深色主题下都会和悬停态混在一起，
/// 看不出哪一项才是当前项。这里把「底色 + 描边 + 左侧墨条」固定成一套可
/// 辨识的组合：底色给出区域，描边画清边界，墨条给出与悬停完全不同的形状
/// 信号。
///
/// 选区侧以 [selectionColor] 为唯一来源：正文与跨块叠加层直接用它绘制；
/// 容器块（代码块、表格）在只读 Markdown 视图里同样直接铺这一层并把块内
/// 字形选区设为透明，编辑器里则用 [blockSurfaceFill] 换算成落在页面表面上
/// 的实心结果。同一片选区里只保留一层颜色，不会出现深浅不一的色块。所有
/// 列表行与可被选区覆盖的容器块都从这里取值，避免各页面各写一套不透明度
/// 而再次分叉。
abstract final class AppSelectionStyle {
  /// 选中行底色。
  static Color rowBackground(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool dark = scheme.brightness == Brightness.dark;
    return scheme.primary.withValues(alpha: dark ? 0.22 : 0.13);
  }

  /// 选中行描边：把选中项的边界画出来，深浅主题都保持可见。
  static Color rowBorder(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool dark = scheme.brightness == Brightness.dark;
    return scheme.primary.withValues(alpha: dark ? 0.45 : 0.32);
  }

  /// 悬停底色：中性提亮，不与选中的品牌色混淆。
  static Color hoverBackground(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool dark = scheme.brightness == Brightness.dark;
    return scheme.onSurface.withValues(alpha: dark ? 0.06 : 0.04);
  }

  /// 左侧墨条色。
  static Color indicator(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  /// 文字选区色：与 `TextField` 原生选区取同一个来源。
  ///
  /// 跨块叠加层、容器块与表格格子都从这里取值。同一片选区里正文、代码块
  /// 与表格格子的颜色必须完全一致，否则看起来一块深一块浅。
  static Color selectionColor(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return theme.textSelectionTheme.selectionColor ??
        theme.colorScheme.primary.withValues(alpha: 0.22);
  }

  /// 行容器装饰：描边宽度恒定为 1，悬停与选中之间切换不改变布局尺寸。
  static BoxDecoration rowDecoration(
    BuildContext context, {
    required bool selected,
    required bool hovered,
    double radius = AppRadius.md,
  }) {
    return BoxDecoration(
      color: selected
          ? rowBackground(context)
          : (hovered ? hoverBackground(context) : Colors.transparent),
      border: Border.all(
        color: selected ? rowBorder(context) : Colors.transparent,
      ),
      borderRadius: BorderRadius.circular(radius),
    );
  }

  /// 容器块被选区覆盖时的实心底色（已知背景为页面表面时使用）。
  ///
  /// 容器块（编辑器里的代码块、表格）自己持有底色，把半透明选区色叠在
  /// 字形上会与原生选区重复叠加、同一行深浅不一。这里给出「选区色落在页面
  /// 表面上」的不透明结果，由容器自己当作底色用。只读 Markdown 视图不假设
  /// 背景，直接铺一层 [selectionColor] 并让块内字形选区透明，效果相同。
  static Color blockSurfaceFill(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Color.alphaBlend(selectionColor(context), theme.colorScheme.surface);
  }

  /// 容器块被选区覆盖时叠加的描边。
  ///
  /// 只用于容器块的外圈：底色已换成 [selectionColor] 或 [blockSurfaceFill]，
  /// 这里再用一道与选区同色系的描边把块的边界画出来。
  static Color blockBorder(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool dark = scheme.brightness == Brightness.dark;
    return scheme.primary.withValues(alpha: dark ? 0.62 : 0.5);
  }

  /// 表格单元格被选区覆盖时的底色。
  ///
  /// 与容器块共用同一个不透明结果：单元格原有的表头底色、单元格自定义底色
  /// 都不再参与叠加，避免同一张表里表头格比正文格更深。
  static Color cellBackground(BuildContext context) =>
      blockSurfaceFill(context);

  /// 表格行列选区的边界：铺色之外再围一道同色系的实线。
  ///
  /// 整格铺色只说明「这几格被选中」，被标签、合并格与表头灰底夹在中间时
  /// 边界并不清楚；范围内外只差一层底色，视线很难判断选到哪一行哪一列。
  /// 这里给出与 [blockBorder] 同一来源的描边，只画在矩形范围的外圈。
  static Color rangeBorder(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool dark = scheme.brightness == Brightness.dark;
    return scheme.primary.withValues(alpha: dark ? 0.72 : 0.6);
  }
}
