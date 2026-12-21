import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/gestures.dart';

/// 全应用范围的指针按下广播。
///
/// 输入光标、表格选区这类「当前正在操作的对象」在别处一按就该让位，但它们
/// 各自身处很深的子树，拿不到整棵树的指针事件。应用根在指针按下时往这里发
/// 一次，已注册的单元自己判断落点是否还在自己身上，不在就收起自己的状态。
class NotemarkPointerSignal {
  NotemarkPointerSignal._();

  /// 应用级单例：应用根发，各处的选区单元收。
  static final NotemarkPointerSignal instance = NotemarkPointerSignal._();

  final Set<void Function(PointerDownEvent event)> _listeners =
      <void Function(PointerDownEvent event)>{};

  void addListener(void Function(PointerDownEvent event) listener) {
    _listeners.add(listener);
  }

  void removeListener(void Function(PointerDownEvent event) listener) {
    _listeners.remove(listener);
  }

  /// 指针按下时由应用根调用；落点由监听方自己判定。
  void dispatchDown(PointerDownEvent event) {
    for (final void Function(PointerDownEvent event) listener
        in _listeners.toList(growable: false)) {
      listener(event);
    }
  }
}

/// 全应用范围的「窗口失焦」广播。
///
/// 指针停在一条链接上、操作面板已经弹出时，用户切到别的应用再切回来：指针
/// 位置没变，系统不会再派发悬停事件，面板就那样挂在屏幕上。窗口失焦不属于
/// widget 层的指针事件，只能由平台侧（桌面端窗口事件）发出，这里只做广播，
/// 弹出层自己决定让位。
class NotemarkWindowSignal {
  NotemarkWindowSignal._();

  static final NotemarkWindowSignal instance = NotemarkWindowSignal._();

  final Set<VoidCallback> _listeners = <VoidCallback>{};

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  /// 窗口失焦时由平台侧调用。
  void dispatchBlur() {
    for (final VoidCallback listener in _listeners.toList(growable: false)) {
      listener();
    }
  }
}
