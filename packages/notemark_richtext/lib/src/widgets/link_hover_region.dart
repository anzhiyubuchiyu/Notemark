import 'package:material_ui/material_ui.dart';

import 'link_hover_popup.dart';

/// 编辑器里一段链接的范围与目标地址。
class EditorLinkRange {
  const EditorLinkRange({
    required this.blockIndex,
    required this.start,
    required this.end,
    required this.url,
  });
  final int blockIndex;
  final int start;
  final int end;
  final String url;
}

/// 富文本编辑器的链接悬停区：先给链接铺高亮底色，停留后再弹出红框操作面板。
///
/// 高亮由编辑器按 [onHoverChanged] 给链接节点铺浅底；弹出与定位由
/// [LinkHoverPopup] 统一处理（与只读 Markdown 预览同一套分级交互）。
/// 面板不申请焦点，不会夺走正文焦点。
class LinkHoverRegion extends StatefulWidget {
  const LinkHoverRegion({
    super.key,
    required this.child,
    required this.resolve,
    required this.onOpen,
    required this.onEdit,
    required this.onRemove,
    this.readOnly = false,
    this.onHoverChanged,
    this.contentRevision,
  });
  final Widget child;
  final EditorLinkRange? Function(Offset globalPosition) resolve;
  final ValueChanged<EditorLinkRange> onOpen;
  final ValueChanged<EditorLinkRange> onEdit;
  final ValueChanged<EditorLinkRange> onRemove;
  final bool readOnly;

  /// 指针进入/离开一条链接时回调；编辑器用它给链接加一层悬停底色。
  final ValueChanged<EditorLinkRange?>? onHoverChanged;

  /// 文档版本：变化即说明链接文字或位置已不同，面板必须立刻收起。
  ///
  /// 编辑器在键入、撤销、切换文档时都会换文档对象；用它作版本，正文一变
  /// 面板就不会挂在一条已经不存在的链接上。
  final Object? contentRevision;
  @override
  State<LinkHoverRegion> createState() => _LinkHoverRegionState();
}

class _LinkHoverRegionState extends State<LinkHoverRegion> {
  EditorLinkRange? _rangeOf(LinkHoverTarget target) =>
      target.anchor is EditorLinkRange ? target.anchor as EditorLinkRange : null;

  @override
  Widget build(BuildContext context) {
    return LinkHoverPopup(
      resolve: (Offset position) {
        final EditorLinkRange? range = widget.resolve(position);
        if (range == null) return null;
        return LinkHoverTarget(
          url: range.url,
          label: range.url,
          anchor: range,
          dedupeKey:
              '${range.blockIndex}:${range.start}:${range.end}:${range.url}',
        );
      },
      onHighlight: (LinkHoverTarget? target) {
        widget.onHoverChanged?.call(target == null ? null : _rangeOf(target));
      },
      onOpen: (LinkHoverTarget target) {
        final EditorLinkRange? range = _rangeOf(target);
        if (range != null) widget.onOpen(range);
      },
      onEdit: widget.readOnly
          ? null
          : (LinkHoverTarget target) {
              final EditorLinkRange? range = _rangeOf(target);
              if (range != null) widget.onEdit(range);
            },
      onRemove: widget.readOnly
          ? null
          : (LinkHoverTarget target) {
              final EditorLinkRange? range = _rangeOf(target);
              if (range != null) widget.onRemove(range);
            },
      readOnly: widget.readOnly,
      contentRevision: widget.contentRevision,
      child: widget.child,
    );
  }
}
