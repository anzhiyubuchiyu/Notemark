import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';

import 'windows_text_selection_bridge.dart';

/// 块级选区单元：把一块只读内容包成一个选择单元，复制时在末尾补一个换行。
///
/// 框架把各段可选文本的可复制内容直接首尾相接：[SelectionArea] 复制多段正文
/// 会得到「第一段第二段」这样粘成一行。这里以「块」为单位各补一个换行，
/// 于是跨块选中复制出来按段分行，和屏幕上看到的一致；行内片段（同一段里的
/// 多个文本）仍属于同一个块，不会被拆开。
///
/// 末尾的换行由 [NotemarkSelectionTrim] 在整层拼接完后统一裁掉。本组件不消费
/// 任何手势事件：拖选、手柄与右键菜单照原样工作。
class NotemarkBlockSelection extends StatefulWidget {
  const NotemarkBlockSelection({
    super.key,
    required this.child,
    this.trailingNewline = true,
    this.constrainToLine = false,
    this.registrar,
  });

  final Widget child;

  /// 被选中时是否在复制内容末尾补换行。行内片段传 false。
  final bool trailingNewline;

  /// 限高视口内，拖进短行外的空白仍按该行取点，不能跳到视口外的段首或段尾。
  final bool constrainToLine;

  /// 显式指定这块挂到哪个选区注册器。
  ///
  /// 块的上层若被 [SelectionContainer.disabled] 切断了默认注册器（例如正文流
  /// 里的独立滚动视口），必须把外层共享选区的注册器显式传进来，否则本块注册
  /// 不到任何注册器，既选不中也复制不到。为空时按上下文就近取。
  final SelectionRegistrar? registrar;

  @override
  State<NotemarkBlockSelection> createState() => _NotemarkBlockSelectionState();
}

class _NotemarkBlockSelectionState extends State<NotemarkBlockSelection> {
  late final _BlockSelectionDelegate _delegate = _BlockSelectionDelegate(
    trailingNewline: widget.trailingNewline,
    constrainToLine: widget.constrainToLine,
  );

  @override
  void didUpdateWidget(covariant NotemarkBlockSelection oldWidget) {
    super.didUpdateWidget(oldWidget);
    _delegate.trailingNewline = widget.trailingNewline;
    _delegate.constrainToLine = widget.constrainToLine;
  }

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionContainer(
    registrar: widget.registrar,
    delegate: _delegate,
    child: widget.child,
  );
}

/// 按「可见顶端」给可选单元排序。
///
/// 框架默认比较各单元屏幕矩形的并集：先按上下，两个矩形纵向重叠时改按左右。
/// 限高滚动区里的正文，其内容盒远高于可视区，矩形会跨过紧随其后的正文块；
/// 两者纵向重叠，于是转按左右定序，后面的正文排到了滚动区正文前面。拖选终点
/// 沿这个顺序逐段试探，先撞上下方正文块（落点在其上方，该块返回上一段），试探
/// 就停住，滚动区里的文字永远进不了选区——多个展开的分析块叠在正文流里时，
/// 表现为选区不再跟随鼠标、复制结果与拖选路径不一致。
///
/// 这里只比顶端：正文流里各块自上而下排列，顶端顺序就是屏幕顺序，与矩形本身
/// 有多高无关。内容被滚出容器上缘时顶端按容器上缘算，避免一大段内容的原始顶端
/// 把它排到前面几块之前。
mixin _VisibleTopOrderMixin on MultiSelectableSelectionContainerDelegate {
  /// 纵向比较阈值：顶端差值不超过它视为同一行，转由横向决定先后。
  static const double _rowThreshold = 3;

  @override
  Comparator<Selectable> get compareOrder => _compareByVisibleTop;

  int _compareByVisibleTop(Selectable a, Selectable b) {
    final Rect rectA = _visibleRectOf(a);
    final Rect rectB = _visibleRectOf(b);
    final double topDelta = rectA.top - rectB.top;
    if (topDelta.abs() > _rowThreshold) {
      return topDelta > 0 ? 1 : -1;
    }
    if ((rectA.left - rectB.left).abs() > _rowThreshold) {
      return rectA.left > rectB.left ? 1 : -1;
    }
    if ((rectA.right - rectB.right).abs() > _rowThreshold) {
      return rectA.right > rectB.right ? 1 : -1;
    }
    return 0;
  }

  /// 单元在屏幕坐标下的矩形；顶端不下沉到容器上缘之上。
  Rect _visibleRectOf(Selectable selectable) {
    final List<Rect> boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return Rect.zero;
    final Matrix4 transform = selectable.getTransformTo(null);
    Rect rect = MatrixUtils.transformRect(transform, boxes.first);
    for (int index = 1; index < boxes.length; index++) {
      rect = rect.expandToInclude(
        MatrixUtils.transformRect(transform, boxes[index]),
      );
    }
    final Rect? container = _containerGlobalRect;
    if (container != null && rect.top < container.top) {
      rect = Rect.fromLTRB(rect.left, container.top, rect.right, rect.bottom);
    }
    return rect;
  }

  /// 本容器在屏幕坐标下的矩形；尚未完成布局时为 null。
  Rect? get _containerGlobalRect {
    if (!hasSize) return null;
    return MatrixUtils.transformRect(
      getTransformTo(null),
      Rect.fromLTWH(0, 0, containerSize.width, containerSize.height),
    );
  }
}

/// 把子树的可复制内容聚成一块，并在末尾补换行。
class _BlockSelectionDelegate extends StaticSelectionContainerDelegate
    with _VisibleTopOrderMixin {
  _BlockSelectionDelegate({
    required this.trailingNewline,
    required this.constrainToLine,
  });

  bool trailingNewline;
  bool constrainToLine;

  /// 拖选越界死区：指针横向离开文字左右边界后，在这么多逻辑像素内仍按「当前
  /// 视觉行的行首/行尾」处理，越过这么多像素才交给框架吸附到整段首尾。
  ///
  /// 框架的 [SelectionUtils.adjustDragOffset] 只要指针越过段落矩形的左右边界
  /// 就把落点夹到矩形的左上角/右下角：一段软换行的文字有多行时，从中间往左
  /// 刚越过某个视觉行的行首字，落点就被吸附到整段开头，选区分量从「这一行的
  /// 前半段」直接跳到整段——触发过于灵敏。这里在边界外留出一段死区，死区内
  /// 把落点夹到该行行首/行尾，使选区停在当前行，超出死区才允许跨段跳转。
  static const double _edgeDeadZone = 24;

  @override
  SelectionResult dispatchSelectionEventToChild(
    Selectable selectable,
    SelectionEvent event,
  ) {
    if (event is SelectionEdgeUpdateEvent) {
      final Offset adjusted = _clampIntoLineEdge(
        selectable,
        event.globalPosition,
      );
      if (adjusted != event.globalPosition) {
        event = event.type == SelectionEventType.startEdgeUpdate
            ? SelectionEdgeUpdateEvent.forStart(
                globalPosition: adjusted,
                granularity: event.granularity,
              )
            : SelectionEdgeUpdateEvent.forEnd(
                globalPosition: adjusted,
                granularity: event.granularity,
              );
      }
    }
    return super.dispatchSelectionEventToChild(selectable, event);
  }

  /// 普通段落只在死区内收拢横坐标，限高视口内则始终按当前视觉行取点。
  Offset _clampIntoLineEdge(Selectable selectable, Offset global) {
    final Rect? rect = _globalTextRect(selectable);
    if (rect == null) return global;
    final keepLine =
        constrainToLine && global.dy >= rect.top && global.dy < rect.bottom;
    if (global.dx < rect.left &&
        (keepLine || global.dx >= rect.left - _edgeDeadZone)) {
      return Offset(rect.left + 0.5, global.dy);
    }
    if (keepLine && global.dx >= rect.right ||
        global.dx > rect.right && global.dx <= rect.right + _edgeDeadZone) {
      return Offset(rect.right - 0.5, global.dy);
    }
    return global;
  }

  /// 可选单元内文字在屏幕坐标下的外接矩形；几何尚未就绪时为 null。
  Rect? _globalTextRect(Selectable selectable) {
    final List<Rect> boxes = selectable.boundingBoxes;
    if (boxes.isEmpty) return null;
    final Matrix4 transform = selectable.getTransformTo(null);
    Rect rect = MatrixUtils.transformRect(transform, boxes.first);
    for (int index = 1; index < boxes.length; index++) {
      rect = rect.expandToInclude(
        MatrixUtils.transformRect(transform, boxes[index]),
      );
    }
    return rect;
  }

  @override
  SelectedContent? getSelectedContent() {
    final StringBuffer buffer = StringBuffer();
    for (final Selectable selectable in selectables) {
      final SelectedContent? content = selectable.getSelectedContent();
      if (content == null) continue;
      buffer.write(content.plainText);
    }
    if (buffer.isEmpty) {
      return null;
    }
    if (trailingNewline) {
      buffer.write('\n');
    }
    return SelectedContent(plainText: buffer.toString());
  }
}

/// 裁掉整层拼接结果末尾的换行：块尾换行只是块间分隔，不该出现在复制结果里。
class NotemarkSelectionTrim extends StatefulWidget {
  const NotemarkSelectionTrim({super.key, required this.child});

  final Widget child;

  @override
  State<NotemarkSelectionTrim> createState() => _NotemarkSelectionTrimState();
}

class _NotemarkSelectionTrimState extends State<NotemarkSelectionTrim> {
  final _TrimSelectionDelegate _delegate = _TrimSelectionDelegate();

  @override
  void dispose() {
    _delegate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = SelectionContainer(
      delegate: _delegate,
      child: widget.child,
    );
    if (!WindowsTextSelectionBridge.supported) return content;
    final focus = Focus.maybeOf(context);
    return WindowsTextSelectionBridge.wrap(
      changes: _delegate,
      selectedText: () => focus?.hasPrimaryFocus == true
          ? _delegate.getSelectedContent()?.plainText
          : null,
      child: content,
    );
  }
}

class _TrimSelectionDelegate extends StaticSelectionContainerDelegate
    with _VisibleTopOrderMixin {
  @override
  SelectedContent? getSelectedContent() {
    final StringBuffer buffer = StringBuffer();
    for (final Selectable selectable in selectables) {
      final SelectedContent? content = selectable.getSelectedContent();
      if (content == null) continue;
      buffer.write(content.plainText);
    }
    final String text = buffer.toString().replaceFirst(RegExp(r'\n+$'), '');
    if (text.isEmpty) {
      return null;
    }
    return SelectedContent(plainText: text);
  }
}
