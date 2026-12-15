import 'package:material_ui/material_ui.dart' show Size;

import '../models/diagram.dart';
import '../models/scene.dart';

/// Mermaid 渲染失败（可降级为源码显示）。
class MermaidRenderFailure implements Exception {
  const MermaidRenderFailure(this.code, this.message, {this.line});

  final String code;
  final String message;
  final int? line;

  @override
  String toString() => 'MermaidRenderFailure($code): $message';
}

/// 渲染结果。
class MermaidRenderResult {
  const MermaidRenderResult({
    required this.diagram,
    required this.scene,
    required this.elapsed,
    this.phases = const <String, Duration>{},
  });

  final MermaidChartModel diagram;
  final MermaidScene scene;
  final Duration elapsed;
  final Map<String, Duration> phases;

  Size get size => scene.size;
}

/// 布局阶段计时。
class LayoutInstrumentation {
  final Map<String, Duration> _phases = <String, Duration>{};

  void record(String phase, Duration duration) {
    _phases[phase] = (_phases[phase] ?? Duration.zero) + duration;
  }

  Map<String, Duration> get phases =>
      Map<String, Duration>.unmodifiable(_phases);

  Duration get total => _phases.values.fold<Duration>(
    Duration.zero,
    (Duration a, Duration b) => a + b,
  );
}
