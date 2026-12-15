import 'package:material_ui/material_ui.dart';

/// 场景原语：布局结果只包含这些可绘制元素，绘制器无需了解图表语义。
sealed class MermaidSceneElement {
  const MermaidSceneElement();
}

class SceneRect extends MermaidSceneElement {
  const SceneRect({
    required this.rect,
    this.radius = 0,
    this.fill,
    this.stroke,
    this.strokeWidth = 1,
    this.dashed = false,
  });

  final Rect rect;
  final double radius;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final bool dashed;
}

class SceneEllipse extends MermaidSceneElement {
  const SceneEllipse({
    required this.rect,
    this.fill,
    this.stroke,
    this.strokeWidth = 1,
  });

  final Rect rect;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
}

class SceneLine extends MermaidSceneElement {
  const SceneLine({
    required this.start,
    required this.end,
    required this.stroke,
    this.strokeWidth = 1,
    this.dashed = false,
    this.arrowStart = false,
    this.arrowEnd = false,
  });

  final Offset start;
  final Offset end;
  final Color stroke;
  final double strokeWidth;
  final bool dashed;
  final bool arrowStart;
  final bool arrowEnd;
}

class ScenePath extends MermaidSceneElement {
  const ScenePath({
    required this.points,
    this.closed = false,
    this.fill,
    this.stroke,
    this.strokeWidth = 1,
    this.dashed = false,
    this.arrowEnd = false,
  });

  final List<Offset> points;
  final bool closed;
  final Color? fill;
  final Color? stroke;
  final double strokeWidth;
  final bool dashed;
  final bool arrowEnd;
}

class SceneArc extends MermaidSceneElement {
  const SceneArc({
    required this.rect,
    required this.startAngle,
    required this.sweepAngle,
    required this.fill,
    this.stroke,
    this.strokeWidth = 1,
  });

  final Rect rect;
  final double startAngle;
  final double sweepAngle;
  final Color fill;
  final Color? stroke;
  final double strokeWidth;
}

class SceneText extends MermaidSceneElement {
  const SceneText({
    required this.text,
    required this.offset,
    required this.style,
    this.maxWidth,
    this.textAlign = TextAlign.left,
  });

  final String text;
  final Offset offset;
  final TextStyle style;
  final double? maxWidth;
  final TextAlign textAlign;
}

/// 渲染场景：一组原语 + 画布尺寸。
class MermaidScene {
  const MermaidScene({
    required this.size,
    required this.elements,
    this.background,
  });

  final Size size;
  final List<MermaidSceneElement> elements;
  final Color? background;
}
