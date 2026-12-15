import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'drag_isolation.dart';
import 'tokens.dart';

/// 桌面缩放手柄：位移相对按下点累计，拖动结束与取消分别通知调用方。
class NotemarkResizeHandle extends StatefulWidget {
  const NotemarkResizeHandle({
    super.key,
    this.axis = Axis.horizontal,
    required this.onStart,
    required this.onUpdate,
    required this.onEnd,
    required this.onCancel,
    this.onReset,
    this.extent = 7,
    this.child,
  });

  final Axis axis;
  final VoidCallback onStart;
  final ValueChanged<double> onUpdate;
  final VoidCallback onEnd;
  final VoidCallback onCancel;
  final VoidCallback? onReset;
  final double extent;
  final Widget? child;

  @override
  State<NotemarkResizeHandle> createState() => _NotemarkResizeHandleState();
}

class _NotemarkResizeHandleState extends State<NotemarkResizeHandle> {
  Offset? _origin;
  bool _hovered = false;

  void _start(DragStartDetails details) {
    setState(() => _origin = details.globalPosition);
    NotemarkDragSession.beginDrag();
    widget.onStart();
  }

  void _update(DragUpdateDetails details) {
    final Offset? origin = _origin;
    if (origin == null) return;
    final Offset delta = details.globalPosition - origin;
    widget.onUpdate(widget.axis == Axis.horizontal ? delta.dx : delta.dy);
  }

  void _end(DragEndDetails details) {
    if (_origin == null) return;
    setState(() => _origin = null);
    NotemarkDragSession.endDrag();
    widget.onEnd();
  }

  void _cancel() {
    if (_origin == null) return;
    setState(() => _origin = null);
    NotemarkDragSession.endDrag();
    widget.onCancel();
  }

  @override
  void dispose() {
    // 拖动中被移除（例如拖动时切换了布局）：会话在这里收尾，不留悬挂标记。
    if (_origin != null) NotemarkDragSession.endDrag();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool horizontal = widget.axis == Axis.horizontal;
    final bool highlighted = _hovered || _origin != null;
    final ColorScheme colors = Theme.of(context).colorScheme;
    // 悬停与拖动时描边加粗并换成强调色：两个属性一起插值，避免颜色瞬切。
    final Duration motion = AppMotion.of(context, AppDuration.fast);
    return NotemarkHoverRegion(
      cursor: horizontal
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown,
      // 拖动期间光标由会话统一接管，这里的进入只用于未按下时的悬停描边。
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Listener(
        onPointerCancel: (_) => _cancel(),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: horizontal ? _start : null,
          onHorizontalDragUpdate: horizontal ? _update : null,
          onHorizontalDragEnd: horizontal ? _end : null,
          onHorizontalDragCancel: horizontal ? _cancel : null,
          onVerticalDragStart: horizontal ? null : _start,
          onVerticalDragUpdate: horizontal ? null : _update,
          onVerticalDragEnd: horizontal ? null : _end,
          onVerticalDragCancel: horizontal ? null : _cancel,
          onDoubleTap: widget.onReset,
          child:
              widget.child ??
              SizedBox(
                width: horizontal ? widget.extent : null,
                height: horizontal ? null : widget.extent,
                child: Center(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 1, end: highlighted ? 3 : 1),
                    duration: motion,
                    curve: AppDuration.easeStandard,
                    builder:
                        (BuildContext context, double extent, Widget? child) {
                          final double t = (extent - 1) / 2;
                          return Container(
                            width: horizontal ? extent : double.infinity,
                            height: horizontal ? double.infinity : extent,
                            color: Color.lerp(
                              colors.outlineVariant,
                              colors.primary,
                              t,
                            ),
                          );
                        },
                  ),
                ),
              ),
        ),
      ),
    );
  }
}
