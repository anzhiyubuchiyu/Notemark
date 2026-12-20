import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 链接悬停的分级时长。
///
/// 指针停在链接上先立即高亮；持续停留满 [hoverDelay] 后才弹出操作面板，
/// 避免鼠标扫过正文时一路弹出浮层。
abstract final class LinkHoverTiming {
  /// 高亮后到弹出操作面板的延时。
  static const Duration hoverDelay = Duration(milliseconds: 420);

  /// 指针离开链接后到收起操作面板的宽限，给指针移向面板留出时间。
  static const Duration closeDelay = Duration(milliseconds: 220);
}

/// 链接高亮底色：与选区、行内代码底色都能区分。
Color linkHoverHighlightColor(ThemeData theme) => theme.colorScheme.primary
    .withValues(alpha: theme.brightness == Brightness.dark ? 0.20 : 0.12);

/// 一段命中到的链接：用于高亮与弹窗。
class LinkHoverTarget {
  const LinkHoverTarget({
    required this.url,
    required this.label,
    this.range,
    this.anchor,
    this.dedupeKey,
  });

  /// 指向的地址或文件路径。
  final String url;

  /// 链接文字（用于展示，不参与去重）。
  final String label;

  /// 在所属段落纯文本里的字符区间；只读渲染用它定位高亮片段。
  final TextRange? range;

  /// 命中的渲染对象（只读渲染里的 [RenderParagraph]），高亮按它取字形矩形。
  final Object? anchor;

  /// 显式去重键；为空时按区间、地址与文字。
  final Object? dedupeKey;

  /// 去重依据。
  Object get key => dedupeKey ?? '${range?.start}:${range?.end}:$url:$label';
}

/// 链接悬停的分级交互宿主：先高亮，再延时弹出红框操作面板。
///
/// 编辑器与只读 Markdown 预览共用这一层：
/// 1. 指针移到链接上，立即回调 [onHighlight] 让链接出现悬停底色；
/// 2. 持续停留 [LinkHoverTiming.hoverDelay] 后，在指针下方弹出红框面板，
///    展示链接地址与操作（打开 / 复制 / 编辑 / 移除）；
/// 3. 指针离开链接或面板后，等 [LinkHoverTiming.closeDelay] 再收起，
///    指针移入面板时保持展开，方便点击面板按钮。
///
/// 面板不申请焦点，正文输入框的焦点与光标不受影响。
class LinkHoverPopup extends StatefulWidget {
  const LinkHoverPopup({
    super.key,
    required this.child,
    required this.resolve,
    required this.onHighlight,
    required this.onOpen,
    this.onEdit,
    this.onRemove,
    this.readOnly = false,
    this.enabled = true,
  });

  /// 被包裹的内容；悬停区覆盖它的整个矩形。
  final Widget child;

  /// 按全局坐标命中链接；没有命中返回 null。
  final LinkHoverTarget? Function(Offset globalPosition) resolve;

  /// 高亮目标变化：命中链接、离开或清空时回调。
  final ValueChanged<LinkHoverTarget?> onHighlight;

  /// 面板里点击「打开链接」。
  final ValueChanged<LinkHoverTarget> onOpen;

  /// 面板里点击「编辑」；为空时不显示该按钮。
  final ValueChanged<LinkHoverTarget>? onEdit;

  /// 面板里点击「移除」；为空时不显示该按钮。
  final ValueChanged<LinkHoverTarget>? onRemove;

  /// 只读时不显示「编辑」「移除」。
  final bool readOnly;

  /// 为 false 时完全不响应悬停（例如没有打开回调的只读视图）。
  final bool enabled;

  @override
  State<LinkHoverPopup> createState() => _LinkHoverPopupState();
}

class _LinkHoverPopupState extends State<LinkHoverPopup> {
  OverlayEntry? _entry;
  Timer? _popupTimer;
  Timer? _closeTimer;
  LinkHoverTarget? _target;

  /// 面板当前是否已插入 Overlay（高亮与弹出是两个阶段）。
  bool _popupVisible = false;

  /// 指针是否正在面板内；进入面板后暂停收起。
  bool _pointerInPanel = false;

  /// 指针最近一次位置（全局坐标）：面板贴着命中处下方展开。
  Offset _pointer = Offset.zero;

  @override
  void didUpdateWidget(covariant LinkHoverPopup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled) {
      _clear();
    }
  }

  @override
  void dispose() {
    _popupTimer?.cancel();
    _closeTimer?.cancel();
    _removeEntry();
    super.dispose();
  }

  void _removeEntry() {
    _entry?.remove();
    _entry?.dispose();
    _entry = null;
    _popupVisible = false;
    _pointerInPanel = false;
  }

  void _cancelPopupTimer() {
    _popupTimer?.cancel();
    _popupTimer = null;
  }

  void _cancelCloseTimer() {
    _closeTimer?.cancel();
    _closeTimer = null;
  }

  /// 收起面板与高亮。
  void _clear() {
    _cancelPopupTimer();
    _cancelCloseTimer();
    _removeEntry();
    if (_target != null) {
      _target = null;
      widget.onHighlight(null);
    }
  }

  /// 延时收起：给指针从链接移到面板的时间。
  ///
  /// 已经在等待收起时不重置计时：指针在链接外持续移动不会让面板一直挂着。
  void _closeLater() {
    if (_closeTimer != null) return;
    _closeTimer = Timer(LinkHoverTiming.closeDelay, () {
      _closeTimer = null;
      if (!mounted) return;
      if (_pointerInPanel) return;
      _clear();
    });
  }

  /// 指针移到某个链接上（或离开所有链接）。
  void _handleHover(Offset globalPosition) {
    if (!widget.enabled) return;
    _pointer = globalPosition;
    final LinkHoverTarget? target = widget.resolve(globalPosition);
    if (target == null) {
      // 不在链接上：已经弹出的面板走延时收起；未弹出的高亮立即清掉，
      // 并取消尚未到时的弹出计时。
      _cancelPopupTimer();
      if (_popupVisible) {
        _closeLater();
      } else if (_target != null) {
        _clear();
      }
      return;
    }
    _cancelCloseTimer();
    // 指针从链接移入面板：保持当前链接，不重复弹窗。
    if (_pointerInPanel && _target?.key == target.key) return;
    _pointerInPanel = false;
    if (_target?.key == target.key) return;
    final bool hadPopup = _popupVisible;
    _cancelPopupTimer();
    _removeEntry();
    _target = target;
    widget.onHighlight(target);
    if (!hadPopup) {
      _popupTimer = Timer(LinkHoverTiming.hoverDelay, () {
        _popupTimer = null;
        if (!mounted || _target?.key != target.key) return;
        _showPopup(target);
      });
      return;
    }
    // 指针从一条链接直接划到另一条且面板已经显示：直接换到新链接，不再等待。
    _showPopup(target);
  }

  void _showPopup(LinkHoverTarget target) {
    _removeEntry();
    final Size size = MediaQuery.sizeOf(context);
    final double width = (size.width - 24).clamp(120.0, 380.0);
    // 面板贴在链接最后一行下方；拿不到字形矩形时退回指针位置。超出窗口时向内收。
    Offset anchor = _pointer;
    final Object? anchorBox = target.anchor;
    final TextRange? range = target.range;
    if (anchorBox is RenderParagraph && range != null && anchorBox.attached) {
      final List<Rect> rects = linkSpanRects(anchorBox, range);
      if (rects.isNotEmpty) {
        Rect lowest = rects.first;
        for (final Rect rect in rects) {
          if (rect.bottom > lowest.bottom) lowest = rect;
        }
        final Offset bottomLeft = anchorBox.localToGlobal(
          Offset(lowest.left, lowest.bottom),
        );
        anchor = bottomLeft;
      }
    }
    final double left = anchor.dx.clamp(
      8.0,
      (size.width - width - 8).clamp(8.0, size.width),
    );
    final double top = (anchor.dy + 6).clamp(
      8.0,
      (size.height - 96).clamp(8.0, size.height),
    );
    _entry = OverlayEntry(
      builder: (BuildContext overlayContext) => Positioned(
        left: left,
        top: top,
        width: width,
        child: NotemarkHoverRegion(
          onEnter: (_) {
            _pointerInPanel = true;
            _cancelCloseTimer();
          },
          onExit: (_) {
            _pointerInPanel = false;
            if (_popupVisible) _closeLater();
          },
          child: _LinkActionPanel(
            target: target,
            readOnly: widget.readOnly,
            onOpen: () {
              _clear();
              widget.onOpen(target);
            },
            onCopy: () {
              Clipboard.setData(ClipboardData(text: target.url));
              _clear();
            },
            onEdit: widget.onEdit == null || widget.readOnly
                ? null
                : () {
                    _clear();
                    widget.onEdit!(target);
                  },
            onRemove: widget.onRemove == null || widget.readOnly
                ? null
                : () {
                    _clear();
                    widget.onRemove!(target);
                  },
          ),
        ),
      ),
    );
    _popupVisible = true;
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  @override
  Widget build(BuildContext context) {
    return NotemarkHoverRegion(
      onHover: (PointerHoverEvent event) => _handleHover(event.position),
      onExit: (_) {
        if (!widget.enabled) return;
        if (_popupVisible) {
          _closeLater();
        } else {
          _clear();
        }
      },
      child: widget.child,
    );
  }
}

/// 红框链接操作面板：错误色外框 + 地址 + 操作按钮。
///
/// 与右键菜单同样的浮层表面（surfaceContainer + 圆角 + 投影），外圈改用
/// 错误色描边，悬停链接时一眼可辨。
class _LinkActionPanel extends StatelessWidget {
  const _LinkActionPanel({
    required this.target,
    required this.readOnly,
    required this.onOpen,
    required this.onCopy,
    required this.onEdit,
    required this.onRemove,
  });

  final LinkHoverTarget target;
  final bool readOnly;
  final VoidCallback onOpen;
  final VoidCallback onCopy;
  final VoidCallback? onEdit;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: scheme.surfaceContainer,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: scheme.error, width: 1.5),
          boxShadow: AppElevation.popover,
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                target.url,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 4,
                children: <Widget>[
                  TextButton(
                    onPressed: onOpen,
                    child: const Text('打开链接'),
                  ),
                  TextButton(
                    onPressed: onCopy,
                    child: const Text('复制'),
                  ),
                  if (!readOnly && onEdit != null)
                    TextButton(
                      onPressed: onEdit,
                      child: const Text('编辑'),
                    ),
                  if (!readOnly && onRemove != null)
                    TextButton(
                      onPressed: onRemove,
                      child: const Text('移除'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 只看文字的字形矩形，不渲染、不占布局：链接高亮与命中共用它的测量口径。
///
/// 只读 Markdown 的链接是文本流里的 [TextSpan]，没有自己的渲染对象。
/// [RenderParagraph] 按整段文字排布，把链接片段的字符区间映射成 [Rect]，
/// 就能得到与屏幕上字形一致的多行矩形（换行后的每一段各一块）。
List<Rect> linkSpanRects(
  RenderParagraph paragraph,
  TextRange range,
) {
  if (!paragraph.hasSize || range.isCollapsed) return const <Rect>[];
  final int length = paragraph.text.toPlainText().length;
  if (range.start < 0 || range.end > length) return const <Rect>[];
  return paragraph
      .getBoxesForSelection(
        TextSelection(baseOffset: range.start, extentOffset: range.end),
      )
      .map((TextBox box) => box.toRect())
      .toList(growable: false);
}

/// 在一棵 [InlineSpan] 树里按指针位置命中带链接的 [TextSpan]。
///
/// [linkUrlOf] 给出某个片段的链接地址；返回 null 表示该片段不是链接。
/// [paragraph] 用来把落点换算成字符位置并用字形框确认指针真正压在文字上。
LinkHoverTarget? hitTestLinkSpan({
  required RenderParagraph paragraph,
  required Offset localPosition,
  required String? Function(TextSpan span) linkUrlOf,
}) {
  if (!paragraph.hasSize) return null;
  final InlineSpan root = paragraph.text;
  final String plain = root.toPlainText();
  if (plain.isEmpty) return null;
  final int offset = paragraph
      .getPositionForOffset(localPosition)
      .offset
      .clamp(0, plain.length);
  bool insideCharacter(int index) {
    if (index < 0 || index >= plain.length) return false;
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: index, extentOffset: index + 1),
    );
    for (final TextBox box in boxes) {
      if (box.toRect().contains(localPosition)) return true;
    }
    return false;
  }

  int hitOffset = offset;
  if (!insideCharacter(hitOffset)) {
    // 行尾落点或命中空白：向前找同一行上真正被指针压住的字符。
    if (hitOffset > 0 && insideCharacter(hitOffset - 1)) {
      hitOffset -= 1;
    } else {
      return null;
    }
  }
  final InlineSpan? spanAt = root.getSpanForPosition(
    TextPosition(offset: hitOffset),
  );
  if (spanAt is! TextSpan) return null;
  final String? url = linkUrlOf(spanAt);
  if (url == null || url.isEmpty) return null;
  final TextRange? range = spanRangeIn(root, spanAt);
  if (range == null) return null;
  return LinkHoverTarget(
    url: url,
    label: spanAt.text ?? '',
    range: range,
    anchor: paragraph,
  );
}

/// 找出 [target] 在整棵片段树里的字符区间。
///
/// [TextSpan] 没有反查父节点的能力，这里递归遍历并累加前面片段的长度。
TextRange? spanRangeIn(InlineSpan root, TextSpan target) {
  int offset = 0;
  TextRange? found;
  void visit(InlineSpan span, {required bool includeSelf}) {
    if (found != null) return;
    if (span is TextSpan) {
      final String text = span.text ?? '';
      if (includeSelf && identical(span, target)) {
        found = TextRange(start: offset, end: offset + text.length);
        return;
      }
      offset += text.length;
      for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
        visit(child, includeSelf: true);
        if (found != null) return;
      }
    } else {
      offset += span.toPlainText().length;
    }
  }

  visit(root, includeSelf: false);
  return found;
}

/// 在 [paragraph] 子树里找出包含指定全局落点的 [RenderParagraph]。
///
/// 只读 Markdown 的每段文字各自一个 [RenderParagraph]；悬停区包住整块，
/// 需要先从落点找到指针下真正的那一个段落，才能做字形级命中。
RenderParagraph? paragraphAtGlobalPoint(
  RenderBox root,
  Offset globalPosition,
) {
  if (!root.hasSize) return null;
  RenderParagraph? found;
  void visit(RenderObject node) {
    if (found != null) return;
    if (node is RenderParagraph) {
      if (!node.attached || !node.hasSize) return;
      final Offset local = node.globalToLocal(globalPosition);
      if (local.dx.isFinite &&
          local.dy.isFinite &&
          local.dx >= 0 &&
          local.dy >= 0 &&
          local.dx < node.size.width &&
          local.dy < node.size.height) {
        found = node;
      }
      return;
    }
    node.visitChildren(visit);
  }

  visit(root);
  return found;
}

/// 把全局坐标换算为 [RenderParagraph] 的本地坐标；段落未上屏返回 null。
Offset? paragraphLocalPosition(
  RenderParagraph paragraph,
  Offset globalPosition,
) {
  if (!paragraph.attached || !paragraph.hasSize) return null;
  final Offset local = paragraph.globalToLocal(globalPosition);
  if (!local.dx.isFinite || !local.dy.isFinite) return null;
  return local;
}
