import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import 'selection.dart';
import 'selection_geometry.dart';

/// 只读内容里文字选区的统一绘制层。
///
/// 框架在 [RenderParagraph] 内部按 [BoxHeightStyle.tight] 逐 run 画选区：同一行
/// 里正文、行内代码、上标、粗体各得到不同高度的窄条，看起来参差不齐；输入框
/// 那边又用另一套口径（`includeLineSpacingMiddle`，首末行与中间行高度不同），
/// 于是同一片内容在只读视图与编辑器里选中后行高对不上。这里接管只读侧的绘制：
/// 取子树里每个段落的选中区间，按 [AppSelectionGeometry] 归并成整行矩形，用
/// 同一层颜色画一次。
///
/// 用法是「包住一段可选文本」：[CustomPaint] 的 painter 先于 child 绘制，所以
/// 选区落在**这段文本自己的背景之上、字形之下**，与框架原生选区同一层级。因此
/// 外层气泡、卡片这类不透明底色不会盖住选区，字形也保持完整对比度；行内代码与
/// 高亮的半透明底色照旧盖在选区之上，深浅表现与之前一致。
///
/// 只画不接管命中：拖选、右键与复制仍由外层 [NotemarkSelectionArea] 处理；段落
/// 自身的原生选区色由它压成透明，同一片选区只保留这一层颜色。
class NotemarkSelectionBackdrop extends StatefulWidget {
  const NotemarkSelectionBackdrop({
    super.key,
    required this.child,
    this.repaint,
  });

  final Widget child;

  /// 选区变化信号；不传时用外层 [SelectionHighlightScope] 的信号。
  final Listenable? repaint;

  @override
  State<NotemarkSelectionBackdrop> createState() =>
      _NotemarkSelectionBackdropState();
}

class _NotemarkSelectionBackdropState extends State<NotemarkSelectionBackdrop> {
  /// 本块内容根：把各段落的局部坐标换算到本层坐标。
  final GlobalKey _content = GlobalKey();

  RenderBox? _resolveRoot() =>
      _content.currentContext?.findRenderObject() as RenderBox?;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _SelectionBackdropPainter(
        color: AppSelectionStyle.blockSurfaceFill(context),
        resolveRoot: _resolveRoot,
        repaint: widget.repaint ?? SelectionHighlightScope.of(context),
      ),
      child: KeyedSubtree(key: _content, child: widget.child),
    );
  }
}

/// 选区变化信号的作用域。
///
/// [NotemarkSelectionArea] 在顶层建一个信号，块内的每个
/// [NotemarkSelectionBackdrop] 订阅它：选区一变，各块的重绘层一起刷新，不必每块
/// 自己再挂一套选区监听。
class SelectionHighlightScope extends InheritedNotifier<Listenable> {
  const SelectionHighlightScope({
    super.key,
    required Listenable super.notifier,
    required super.child,
  });

  /// 取最近的选区信号；没有外层作用域时返回 null。
  static Listenable? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<SelectionHighlightScope>()
      ?.notifier;
}

class _SelectionBackdropPainter extends CustomPainter {
  _SelectionBackdropPainter({
    required this.color,
    required this.resolveRoot,
    required super.repaint,
  });

  final Color color;
  final RenderBox? Function() resolveRoot;

  final Paint _paint = Paint()..style = PaintingStyle.fill;

  @override
  void paint(Canvas canvas, Size size) {
    final RenderBox? root = resolveRoot();
    if (root == null || !root.attached || !root.hasSize) return;
    final List<RenderParagraph> paragraphs = <RenderParagraph>[];
    _collectParagraphs(root, paragraphs);
    if (paragraphs.isEmpty) return;
    final Offset rootOrigin = root.localToGlobal(Offset.zero);
    _paint.color = color;
    for (final RenderParagraph paragraph in paragraphs) {
      // 只画已经排版完成的段落：未排版时取框拿不到几何。
      //
      // 这里的判断只能用正式版同样有效的 API。RenderObject.debugNeedsLayout
      // 这类调试 getter 内部靠 assert 给 `late` 变量赋值，断言被剥离后取值
      // 本身就会抛 LateInitializationError；绘制阶段一抛异常，本层后面的
      // child（文字本体）就不再绘制，于是文字全部消失、而布局高度仍由排版
      // 阶段确定，表现为「占着高度却一个字都没有」。
      if (!paragraph.hasSize || !paragraph.size.isFinite) continue;
      // 段落维护的选中区间就是选区框架写入的真实结果，这里只读不改写。
      // ignore: invalid_use_of_visible_for_testing_member
      final List<TextSelection> selections = paragraph.selections;
      if (selections.isEmpty) continue;
      final Offset origin = paragraph.localToGlobal(Offset.zero) - rootOrigin;
      if (!origin.dx.isFinite || !origin.dy.isFinite) continue;
      for (final TextSelection selection in selections) {
        if (selection.isCollapsed) continue;
        final List<ui.TextBox> boxes;
        try {
          boxes = paragraph.getBoxesForSelection(
            selection,
            boxHeightStyle: AppSelectionGeometry.heightStyle,
            boxWidthStyle: AppSelectionGeometry.widthStyle,
          );
        } catch (_) {
          // 取框失败（例如段落尚未完成排版）只影响这一段的高亮：跳过它，
          // 绝不让一个段落的取框异常中断整块绘制——选区高亮是叠加层，
          // 文字本身必须照常显示。
          continue;
        }
        for (final Rect rect in AppSelectionGeometry.lineRects(boxes)) {
          final Rect target = rect.shift(origin);
          if (!target.isFinite || target.isEmpty) continue;
          canvas.drawRect(target, _paint);
        }
      }
    }
  }

  /// 收集子树里的段落，跳过输入框内部（编辑器自己绘制选区）。
  static void _collectParagraphs(RenderObject node, List<RenderParagraph> out) {
    if (node is RenderEditable) return;
    if (node is RenderParagraph) {
      out.add(node);
      return;
    }
    node.visitChildren((RenderObject child) {
      _collectParagraphs(child, out);
    });
  }

  @override
  bool shouldRepaint(covariant _SelectionBackdropPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.resolveRoot != resolveRoot;
}
