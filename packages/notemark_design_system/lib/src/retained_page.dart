import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

/// 按需挂载页面；隐藏后保留状态、布局尺寸和草稿，暂停视觉动画。
///
/// 隐藏页面沿用最后可见时的约束与窗口尺寸，避免窗口缩放使所有标签同时重排。
/// 再次显示时，页面接收当前约束、窗口尺寸和最新配置。
class NotemarkRetainedPage extends StatefulWidget {
  const NotemarkRetainedPage({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  State<NotemarkRetainedPage> createState() => _NotemarkRetainedPageState();
}

class _NotemarkRetainedPageState extends State<NotemarkRetainedPage> {
  Widget? _page;
  BoxConstraints? _visibleConstraints;
  Size? _visibleViewSize;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData? media = MediaQuery.maybeOf(context);
    if (widget.visible) {
      _page = widget.child;
      _visibleViewSize = media?.size;
    }
    final Widget? page = _page;
    if (page == null) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        if (widget.visible) _visibleConstraints = constraints;
        final BoxConstraints held = _visibleConstraints ?? constraints;
        return Offstage(
          offstage: !widget.visible,
          child: TickerMode(
            enabled: widget.visible,
            child: ExcludeFocus(
              excluding: !widget.visible,
              child: OverflowBox(
                alignment: Alignment.topLeft,
                fit: OverflowBoxFit.deferToChild,
                minWidth: held.minWidth,
                maxWidth: held.maxWidth,
                minHeight: held.minHeight,
                maxHeight: held.maxHeight,
                child: RepaintBoundary(
                  child: media == null
                      ? page
                      : MediaQuery(
                          data: media.copyWith(size: _visibleViewSize),
                          child: page,
                        ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
