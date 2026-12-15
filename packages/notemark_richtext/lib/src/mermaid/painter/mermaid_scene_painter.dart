import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../models/scene.dart';

/// 统一场景绘制器：所有图表共用。
class MermaidScenePainter extends CustomPainter {
  const MermaidScenePainter({required this.scene});

  final MermaidScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    if (scene.background != null) {
      canvas.drawRect(Offset.zero & size, Paint()..color = scene.background!);
    }
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final MermaidSceneElement element in scene.elements) {
      switch (element) {
        case SceneRect():
          _paintRect(canvas, element);
        case SceneEllipse():
          _paintEllipse(canvas, element);
        case SceneLine():
          _paintLine(canvas, element);
        case ScenePath():
          _paintPath(canvas, element);
        case SceneArc():
          _paintArc(canvas, element);
        case SceneText():
          _paintText(canvas, element);
      }
    }
    canvas.restore();
  }

  void _paintRect(Canvas canvas, SceneRect element) {
    if (element.fill != null) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(element.rect, Radius.circular(element.radius)),
        Paint()..color = element.fill!,
      );
    }
    if (element.stroke != null) {
      final Paint paint = Paint()
        ..color = element.stroke!
        ..style = PaintingStyle.stroke
        ..strokeWidth = element.strokeWidth;
      final RRect rrect = RRect.fromRectAndRadius(
        element.rect,
        Radius.circular(element.radius),
      );
      if (element.dashed) {
        _drawDashedRRect(canvas, rrect, paint);
      } else {
        canvas.drawRRect(rrect, paint);
      }
    }
  }

  void _paintEllipse(Canvas canvas, SceneEllipse element) {
    if (element.fill != null) {
      canvas.drawOval(element.rect, Paint()..color = element.fill!);
    }
    if (element.stroke != null) {
      canvas.drawOval(
        element.rect,
        Paint()
          ..color = element.stroke!
          ..style = PaintingStyle.stroke
          ..strokeWidth = element.strokeWidth,
      );
    }
  }

  void _paintLine(Canvas canvas, SceneLine element) {
    final Paint paint = Paint()
      ..color = element.stroke
      ..strokeWidth = element.strokeWidth
      ..strokeCap = StrokeCap.round;
    if (element.dashed) {
      _drawDashedLine(canvas, element.start, element.end, paint);
    } else {
      canvas.drawLine(element.start, element.end, paint);
    }
    if (element.arrowEnd) {
      _drawArrowHead(
        canvas,
        element.start,
        element.end,
        element.stroke,
        element.strokeWidth,
      );
    }
    if (element.arrowStart) {
      _drawArrowHead(
        canvas,
        element.end,
        element.start,
        element.stroke,
        element.strokeWidth,
      );
    }
  }

  void _paintPath(Canvas canvas, ScenePath element) {
    if (element.points.isEmpty) {
      return;
    }
    final Path path = Path()
      ..moveTo(element.points.first.dx, element.points.first.dy);
    for (final Offset point in element.points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    if (element.closed) {
      path.close();
    }
    if (element.fill != null) {
      canvas.drawPath(path, Paint()..color = element.fill!);
    }
    if (element.stroke != null) {
      final Paint paint = Paint()
        ..color = element.stroke!
        ..style = PaintingStyle.stroke
        ..strokeWidth = element.strokeWidth
        ..strokeJoin = StrokeJoin.round;
      if (element.dashed) {
        _drawDashedPath(canvas, path, paint);
      } else {
        canvas.drawPath(path, paint);
      }
    }
    if (element.arrowEnd && element.points.length >= 2) {
      _drawArrowHead(
        canvas,
        element.points[element.points.length - 2],
        element.points.last,
        element.stroke ?? Colors.black,
        element.strokeWidth,
      );
    }
  }

  void _paintArc(Canvas canvas, SceneArc element) {
    canvas.drawArc(
      element.rect,
      element.startAngle,
      element.sweepAngle,
      true,
      Paint()..color = element.fill,
    );
    if (element.stroke != null) {
      canvas.drawArc(
        element.rect,
        element.startAngle,
        element.sweepAngle,
        true,
        Paint()
          ..color = element.stroke!
          ..style = PaintingStyle.stroke
          ..strokeWidth = element.strokeWidth,
      );
    }
  }

  void _paintText(Canvas canvas, SceneText element) {
    if (element.text.isEmpty) {
      return;
    }
    final TextPainter painter = TextPainter(
      text: TextSpan(text: element.text, style: element.style),
      textDirection: TextDirection.ltr,
      textAlign: element.textAlign,
      maxLines: null,
    )..layout(maxWidth: element.maxWidth ?? double.infinity);
    painter.paint(canvas, element.offset);
  }

  void _drawDashedLine(Canvas canvas, Offset start, Offset end, Paint paint) {
    const double dash = 6;
    const double gap = 4;
    final double total = (end - start).distance;
    if (total <= 0) {
      return;
    }
    final Offset unit = (end - start) / total;
    double drawn = 0;
    while (drawn < total) {
      final double segment = math.min(dash, total - drawn);
      canvas.drawLine(
        start + unit * drawn,
        start + unit * (drawn + segment),
        paint,
      );
      drawn += dash + gap;
    }
  }

  void _drawDashedPath(Canvas canvas, Path path, Paint paint) {
    for (final ui.PathMetric metric in path.computeMetrics()) {
      double distance = 0;
      while (distance < metric.length) {
        final double next = math.min(distance + 6, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += 10;
      }
    }
  }

  void _drawDashedRRect(Canvas canvas, RRect rrect, Paint paint) {
    final Path path = Path()..addRRect(rrect);
    _drawDashedPath(canvas, path, paint);
  }

  void _drawArrowHead(
    Canvas canvas,
    Offset from,
    Offset to,
    Color color,
    double strokeWidth,
  ) {
    final double angle = math.atan2(to.dy - from.dy, to.dx - from.dx);
    const double size = 8;
    final Path path = Path()
      ..moveTo(to.dx, to.dy)
      ..lineTo(
        to.dx - size * math.cos(angle - math.pi / 7),
        to.dy - size * math.sin(angle - math.pi / 7),
      )
      ..lineTo(
        to.dx - size * math.cos(angle + math.pi / 7),
        to.dy - size * math.sin(angle + math.pi / 7),
      )
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant MermaidScenePainter oldDelegate) =>
      !identical(oldDelegate.scene, scene);
}

/// 兼容导出：`dart:ui` 的 Picture 渲染入口。
ui.Picture paintMermaidSceneToPicture(
  MermaidScene scene, {
  double pixelRatio = 1,
}) {
  final ui.PictureRecorder recorder = ui.PictureRecorder();
  final Canvas canvas = Canvas(recorder);
  canvas.scale(pixelRatio);
  MermaidScenePainter(scene: scene).paint(canvas, scene.size);
  return recorder.endRecording();
}
