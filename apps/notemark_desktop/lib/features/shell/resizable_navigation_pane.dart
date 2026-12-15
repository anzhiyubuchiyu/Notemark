import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 导航宽度在局部预览，松手后保存，取消则恢复拖动前的宽度。
class ResizableNavigationPane extends StatefulWidget {
  const ResizableNavigationPane({
    super.key,
    required this.savedWidth,
    required this.maximumWidth,
    required this.onCommit,
    required this.child,
    this.onPreview,
  });

  final double savedWidth;
  final double maximumWidth;
  final ValueChanged<double> onCommit;
  final Widget child;

  /// 拖动中的宽度预览：由外层容器同步终态宽度用，为空表示回到已保存宽度。
  ///
  /// 面板放在带裁剪的伸展容器里时，子件的 `SizedBox` 宽度会被外层的
  /// 紧约束覆盖，预览宽度需要在这里上报才能真实重排。
  final ValueChanged<double?>? onPreview;

  @override
  State<ResizableNavigationPane> createState() =>
      _ResizableNavigationPaneState();
}

class _ResizableNavigationPaneState extends State<ResizableNavigationPane> {
  double? _previewWidth;
  double? _previousWidth;
  double _startWidth = 0;

  @override
  void didUpdateWidget(covariant ResizableNavigationPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.savedWidth != widget.savedWidth) _previewWidth = null;
  }

  @override
  Widget build(BuildContext context) {
    final double maximum = widget.maximumWidth.clamp(
      AppLayout.listPanelMin,
      AppLayout.listPanelMax,
    );
    final double width = (_previewWidth ?? widget.savedWidth).clamp(
      AppLayout.listPanelMin,
      maximum,
    );
    return SizedBox(
      width: width,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          widget.child,
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            child: NotemarkResizeHandle(
              key: const ValueKey<String>('desktop-navigation-resizer'),
              onStart: () {
                _previousWidth = _previewWidth;
                _startWidth = width;
              },
              onUpdate: (double delta) {
                final double next = (_startWidth + delta).clamp(
                  AppLayout.listPanelMin,
                  maximum,
                );
                if (next != (_previewWidth ?? width)) {
                  setState(() => _previewWidth = next);
                  widget.onPreview?.call(next);
                }
              },
              onEnd: () {
                if (_previewWidth != null && _previewWidth != _startWidth) {
                  widget.onCommit(_previewWidth!);
                }
              },
              onCancel: () {
                setState(() => _previewWidth = _previousWidth);
                widget.onPreview?.call(_previousWidth);
              },
              onReset: () {
                final double next = AppLayout.listPanel.clamp(
                  AppLayout.listPanelMin,
                  maximum,
                );
                setState(() => _previewWidth = next);
                widget.onPreview?.call(next);
                widget.onCommit(next);
              },
            ),
          ),
        ],
      ),
    );
  }
}
