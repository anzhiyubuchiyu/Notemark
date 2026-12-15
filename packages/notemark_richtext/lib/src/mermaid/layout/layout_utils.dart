import '../render/render_budget.dart';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/scene.dart';

/// 布局通用：文本测量与场景文本。
abstract final class LayoutText {
  static Size measure(
    String text,
    TextStyle style, {
    double maxWidth = 100000,
  }) {
    MermaidRenderBudget.check();
    final TextPainter painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: null,
    )..layout(maxWidth: maxWidth);
    return Size(painter.width, painter.height);
  }

  static SceneText centeredIn(
    Rect rect,
    String text,
    TextStyle style, {
    double padding = 8,
  }) {
    final double width = math.max(20, rect.width - padding * 2);
    final Size size = measure(text, style, maxWidth: width);
    return SceneText(
      text: text,
      offset: Offset(
        rect.center.dx - size.width / 2,
        rect.center.dy - size.height / 2,
      ),
      style: style,
      maxWidth: width,
      textAlign: TextAlign.center,
    );
  }

  static SceneText at(Offset offset, String text, TextStyle style) =>
      SceneText(text: text, offset: offset, style: style);
}
