import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../config/responsive_config.dart';
import '../painter/mermaid_scene_painter.dart';
import '../render/native_mermaid_render_service.dart';
import '../render/render_models.dart';

/// Mermaid 图表组件：异步渲染、失败降级为源码。
class MermaidDiagram extends StatefulWidget {
  const MermaidDiagram({
    super.key,
    required this.source,
    this.maxWidth,
    this.padding = const EdgeInsets.all(12),
    this.showSourceOnError = true,
  });

  final String source;
  final double? maxWidth;
  final EdgeInsetsGeometry padding;
  final bool showSourceOnError;

  @override
  State<MermaidDiagram> createState() => _MermaidDiagramState();
}

class _MermaidDiagramState extends State<MermaidDiagram> {
  static const NativeMermaidRenderService _service =
      NativeMermaidRenderService();
  Future<MermaidRenderResult>? _future;
  String? _key;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ensureFuture();
  }

  @override
  void didUpdateWidget(covariant MermaidDiagram oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.maxWidth != widget.maxWidth) {
      _key = null;
      _ensureFuture();
    }
  }

  void _ensureFuture() {
    final ThemeData theme = Theme.of(context);
    final double width =
        widget.maxWidth ?? MediaQuery.sizeOf(context).width - 64;
    final String key =
        '${widget.source.hashCode}|${theme.brightness}|${theme.colorScheme.primary.toARGB32()}|${width.round()}';
    if (_key == key) {
      return;
    }
    _key = key;
    final MermaidStyleConfig style = MermaidStyleConfig.fromTheme(
      theme,
      maxWidth: width.clamp(240, 1200),
    );
    _future = _service.render(
      widget.source,
      style: style,
      maxWidth: width.clamp(240, 1200),
    );
  }

  @override
  Widget build(BuildContext context) {
    _ensureFuture();
    final Future<MermaidRenderResult>? future = _future;
    if (future == null) {
      return const SizedBox(height: 80);
    }
    return FutureBuilder<MermaidRenderResult>(
      future: future,
      builder:
          (BuildContext context, AsyncSnapshot<MermaidRenderResult> snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return _placeholder(
                context,
                const CircularProgressIndicator(strokeWidth: 2),
              );
            }
            if (snapshot.hasError) {
              return _error(context, snapshot.error);
            }
            final MermaidRenderResult result = snapshot.data!;
            return Container(
              padding: widget.padding,
              width: double.infinity,
              decoration: BoxDecoration(
                color: Theme.of(
                  context,
                ).colorScheme.surfaceContainerLow.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(8),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: result.scene.size.width,
                  height: result.scene.size.height,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      size: result.scene.size,
                      painter: MermaidScenePainter(scene: result.scene),
                    ),
                  ),
                ),
              ),
            );
          },
    );
  }

  Widget _placeholder(BuildContext context, Widget child) {
    return Container(
      height: 96,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.surfaceContainerLow.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(8),
      ),
      child: child,
    );
  }

  Widget _error(BuildContext context, Object? error) {
    final ThemeData theme = Theme.of(context);
    final MermaidRenderFailure? failure = error is MermaidRenderFailure
        ? error
        : null;
    final String message = failure?.message ?? '$error';
    return Container(
      width: double.infinity,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: theme.colorScheme.error.withValues(alpha: 0.4),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              LucideIcon(
                'triangle-alert',
                size: 16,
                color: theme.colorScheme.error,
              ),
              const SizedBox(width: 6),
              Text(
                'Mermaid 渲染失败',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(message, style: theme.textTheme.bodySmall),
          if (widget.showSourceOnError) ...<Widget>[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surface.withValues(alpha: 0.7),
                borderRadius: BorderRadius.circular(4),
              ),
              child: AppSelectableText(
                widget.source,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'Consolas',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 代码块内的 Mermaid 预览容器。
class MermaidCodeBlockWidget extends StatelessWidget {
  const MermaidCodeBlockWidget({super.key, required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    return MermaidDiagram(source: source);
  }
}
