import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 把次级按键（鼠标右键）从「点击」里摘出来的拦截层。
///
/// Flutter 的文本框与只读选区容器都会把右键当成一次点击：文本框会把光标移到
/// 落点并抢走焦点，只读选区容器会把已有选区折叠成光标。这里用一个只接受次级
/// 按键的 [EagerGestureRecognizer]，在按下瞬间就赢下手势竞技场，内层的点击
/// 识别器随之被拒绝，于是既不会移动光标、也不会折叠选区。
///
/// 右键落点由本层自己的 [Listener] 记录，在抬起时交给 [onSecondaryTap]，由调用
/// 方决定弹什么菜单；左键点击、拖选与滚轮都不受影响。
class NotemarkSecondaryTapInterceptor extends StatefulWidget {
  const NotemarkSecondaryTapInterceptor({
    super.key,
    required this.onSecondaryTap,
    required this.child,
    this.enabled = true,
    this.behavior = HitTestBehavior.deferToChild,
  });

  /// 右键抬起时回调，参数是按下时的全局坐标。
  final ValueChanged<Offset> onSecondaryTap;

  /// 为 false 时完全不拦截，事件按原样交给子树。
  final bool enabled;

  final HitTestBehavior behavior;

  final Widget child;

  @override
  State<NotemarkSecondaryTapInterceptor> createState() =>
      _NotemarkSecondaryTapInterceptorState();
}

class _NotemarkSecondaryTapInterceptorState
    extends State<NotemarkSecondaryTapInterceptor> {
  /// 本次按下是否为次级按键；是则记下位置，抬起时回调。
  Offset? _secondaryDownPosition;

  static bool _isSecondary(PointerEvent event) =>
      event.buttons & kSecondaryButton != 0;

  void _handlePointerDown(PointerDownEvent event) {
    _secondaryDownPosition = _isSecondary(event) ? event.position : null;
  }

  void _handlePointerUp(PointerUpEvent event) {
    final Offset? position = _secondaryDownPosition;
    _secondaryDownPosition = null;
    if (position != null) {
      widget.onSecondaryTap(position);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget child = Listener(
      onPointerDown: _handlePointerDown,
      onPointerUp: _handlePointerUp,
      onPointerCancel: (PointerCancelEvent _) => _secondaryDownPosition = null,
      child: widget.child,
    );
    if (!widget.enabled) {
      return child;
    }
    return RawGestureDetector(
      behavior: widget.behavior,
      gestures: <Type, GestureRecognizerFactory>{
        EagerGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
              () => EagerGestureRecognizer(
                // 只接管右键：左键点击、拖选、中键与滚轮照原样下传。
                allowedButtonsFilter: (int buttons) =>
                    buttons & kSecondaryButton != 0,
              ),
              (EagerGestureRecognizer instance) {},
            ),
      },
      child: child,
    );
  }
}

/// 选区容器内的右键菜单：只给「复制」与「全选」，不改选区也不移动光标。
///
/// 必须放在选区容器（SelectableRegion / SelectionArea）内部：复制与全选都是
/// 经 [Actions] 找到选区容器的动作执行的，本组件只提供入口，不自己读选中文本。
class NotemarkSelectionCopyMenu extends StatelessWidget {
  const NotemarkSelectionCopyMenu({super.key, required this.child});

  final Widget child;

  Future<void> _showMenu(BuildContext context, Offset globalPosition) async {
    final OverlayState? overlay = Overlay.maybeOf(context);
    final RenderBox? overlayBox =
        overlay?.context.findRenderObject() as RenderBox?;
    if (overlay == null || overlayBox == null) {
      return;
    }
    final Offset anchor = overlayBox.globalToLocal(globalPosition);
    // 右键菜单按「此刻有没有选中文字」区分：没有选区时不存在可复制的内容，
    // 只保留「全选」。选区由外层 SelectionArea 维护，菜单自己不去猜。
    final SelectableRegionState? region = context
        .findAncestorStateOfType<SelectionAreaState>()
        ?.selectableRegion;
    final bool hasSelection =
        region?.contextMenuButtonItems.any(
          (ContextMenuButtonItem item) =>
              item.type == ContextMenuButtonType.copy,
        ) ??
        false;
    final String? action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        anchor.dx,
        anchor.dy,
        overlayBox.size.width - anchor.dx,
        overlayBox.size.height - anchor.dy,
      ),
      items: <PopupMenuEntry<String>>[
        if (hasSelection)
          const PopupMenuItem<String>(
            value: 'copy',
            height: 34,
            child: Text('复制'),
          ),
        const PopupMenuItem<String>(
          value: 'selectAll',
          height: 34,
          child: Text('全选'),
        ),
      ],
    );
    if (!context.mounted) {
      return;
    }
    switch (action) {
      case 'copy':
        Actions.maybeInvoke<CopySelectionTextIntent>(
          context,
          CopySelectionTextIntent.copy,
        );
      case 'selectAll':
        Actions.maybeInvoke<SelectAllTextIntent>(
          context,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
      case _:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotemarkSecondaryTapInterceptor(
      onSecondaryTap: (Offset globalPosition) =>
          unawaited(_showMenu(context, globalPosition)),
      child: child,
    );
  }
}
