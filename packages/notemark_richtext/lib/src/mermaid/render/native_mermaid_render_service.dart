import 'dart:async';

import '../config/responsive_config.dart';
import '../layout/layout_engine.dart';
import '../models/diagram.dart';
import '../models/scene.dart';
import '../parser/mermaid_parser.dart';
import 'render_models.dart';
import 'render_budget.dart';

/// 原生 Mermaid 渲染服务：解析 → 布局 → 场景。
class NativeMermaidRenderService {
  const NativeMermaidRenderService({
    this.layoutEngine = const MermaidLayoutEngine(),
  });

  final MermaidLayoutEngine layoutEngine;

  Future<MermaidRenderResult> render(
    String source, {
    required MermaidStyleConfig style,
    double maxWidth = 800,
    Duration timeout = const Duration(seconds: 4),
  }) {
    return Future<MermaidRenderResult>(
      () => renderSync(
        source,
        style: style,
        maxWidth: maxWidth,
        timeout: timeout,
      ),
    );
  }

  MermaidRenderResult renderSync(
    String source, {
    required MermaidStyleConfig style,
    double maxWidth = 800,
    Duration timeout = const Duration(seconds: 4),
  }) {
    return MermaidRenderBudget.run(timeout, () {
      final Stopwatch stopwatch = Stopwatch()..start();
      final LayoutInstrumentation instrumentation = LayoutInstrumentation();
      try {
        final MermaidChartModel diagram;
        try {
          diagram = parseMermaid(source);
        } on MermaidParseException catch (error) {
          throw MermaidRenderFailure(
            'parse_error',
            'Mermaid 图表包含语法错误：${error.message}',
            line: error.line,
          );
        }
        instrumentation.record('parse', stopwatch.elapsed);
        if (stopwatch.elapsed > timeout) {
          throw const MermaidRenderFailure('timeout', 'Mermaid 预览超时');
        }

        final MermaidScene scene = layoutEngine.layout(
          diagram,
          style: style,
          maxWidth: maxWidth,
        );
        instrumentation.record(
          'layout',
          stopwatch.elapsed -
              (instrumentation.phases['parse'] ?? Duration.zero),
        );
        if (stopwatch.elapsed > timeout) {
          throw const MermaidRenderFailure('timeout', 'Mermaid 预览超时');
        }
        stopwatch.stop();
        return MermaidRenderResult(
          diagram: diagram,
          scene: scene,
          elapsed: stopwatch.elapsed,
          phases: instrumentation.phases,
        );
      } on MermaidRenderFailure {
        rethrow;
      } catch (error, stackTrace) {
        throw MermaidRenderFailure(
          'internal_error',
          'Mermaid 预览服务发生内部错误：$error\n$stackTrace',
        );
      }
    });
  }
}
