import 'dart:ffi';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

/// 全窗口的「隐藏光标」开关，跟随斜杠命令输入。
///
/// 输入以 `/` 开头的瞬间开启：除了用覆盖层拦住 Flutter 侧的光标，还会真正
/// 调用系统 API 把鼠标指针从屏幕上消除；指针一移动就关闭，光标即刻恢复。
/// 用全局单例是为了让输入框不必感知它在视图树里的位置：只需在文本变化时
/// 翻动开关，覆盖层由应用根统一维护。
class NotemarkCursorHider {
  NotemarkCursorHider._();

  static final NotemarkCursorHider instance = NotemarkCursorHider._();

  final ValueNotifier<bool> hidden = ValueNotifier<bool>(false);

  /// 仅供测试替换系统光标实现；传 null 恢复默认的系统调用。
  void Function(bool visible)? _systemCursorOverride;

  void debugSetSystemCursor(void Function(bool visible)? fn) =>
      _systemCursorOverride = fn;

  Object? _owner;

  void release(Object owner) {
    if (identical(_owner, owner)) reveal();
  }

  /// 多个输入框共用窗口时，由最后使用键盘的输入框负责释放。
  void hide({Object? owner}) {
    _owner = owner;
    if (hidden.value) return;
    hidden.value = true;
    _toggleSystemCursor(false);
  }

  /// 指针移动或离开斜杠输入：恢复系统光标。
  void reveal() {
    if (!hidden.value) return;
    _owner = null;
    hidden.value = false;
    _toggleSystemCursor(true);
  }

  void _toggleSystemCursor(bool visible) {
    final void Function(bool visible)? override = _systemCursorOverride;
    if (override != null) {
      override(visible);
      return;
    }
    // 平台不支持或调用失败时静默降级：覆盖层仍提供 Flutter 侧的视觉隐藏，
    // 不能让光标控制异常打断正常输入。
    try {
      if (visible) {
        _SystemCursor.show();
      } else {
        _SystemCursor.hide();
      }
    } on Object {
      // 静默降级。
    }
  }
}

/// 应用根的隐藏光标覆盖层。
///
/// 两层作用：
/// 1. `opaque: false` 的 MouseRegion 把自己加入光标命中的 hit-test 路径，
///    用 [SystemMouseCursors.none] 盖住输入框的 text 光标与控件的 click/grab
///    光标，不吞点击；
/// 2. 它的 [onHover] 是「移动即恢复」的探测器：系统光标虽然已被消除，鼠标
///    位置仍在变化，第一次移动就触发 [NotemarkCursorHider.reveal]。
///
/// 另监听应用生命周期：系统级隐藏是全局的，切到别的窗口后我们收不到 hover，
/// 必须失焦/退出时主动恢复，否则光标会在别的程序里也消失。
class NotemarkCursorHideLayer extends StatefulWidget {
  const NotemarkCursorHideLayer({
    super.key,
    required this.child,
    required this.controller,
  });

  final Widget child;
  final NotemarkCursorHider controller;

  @override
  State<NotemarkCursorHideLayer> createState() =>
      _NotemarkCursorHideLayerState();
}

class _NotemarkCursorHideLayerState extends State<NotemarkCursorHideLayer>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 兜底：覆盖层卸载（应用关闭）时恢复光标，绝不把隐藏状态留在系统里。
    widget.controller.reveal();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 系统光标隐藏是全局的：切后台后本窗口收不到 hover，若不在此时恢复，
    // 用户在别的窗口里也看不到指针。失焦、暂停、脱离都视为离开前台。
    if (state != AppLifecycleState.resumed) {
      widget.controller.reveal();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 保持内容在树中的位置固定，显隐指针时保留输入焦点与浮层锚点。
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        widget.child,
        Positioned.fill(
          child: ValueListenableBuilder<bool>(
            valueListenable: widget.controller.hidden,
            builder: (BuildContext context, bool hidden, Widget? child) {
              if (!hidden) return const SizedBox.shrink();
              return Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (_) => widget.controller.reveal(),
                onPointerSignal: (_) => widget.controller.reveal(),
                onPointerMove: (_) => widget.controller.reveal(),
                child: MouseRegion(
                  opaque: false,
                  cursor: SystemMouseCursors.none,
                  onExit: (_) => widget.controller.reveal(),
                  onHover: (event) {
                    if (!event.synthesized && event.delta != Offset.zero) {
                      widget.controller.reveal();
                    }
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Windows `user32.dll!ShowCursor` 的最小绑定。
///
/// `ShowCursor` 是引用计数式的：每次 FALSE 递减、TRUE 递增，计数小于 0 时
/// 光标才隐藏。所以隐藏要一路减到负值，恢复要一路加回非负，两者严格配对，
/// 避免计数器失衡导致光标永久隐藏或需要反复移动才恢复。非 Windows 或符号
/// 解析失败时保持不可用，所有调用静默跳过。
abstract final class _SystemCursor {
  static int Function(int)? _showCursor;

  /// 本应用为了隐藏光标而减掉的次数；恢复时原样加回，保持系统计数对称。
  static int _adjustment = 0;

  static void ensureLoaded() {
    if (_showCursor != null) return;
    if (!Platform.isWindows) return;
    try {
      final DynamicLibrary library = DynamicLibrary.open('user32.dll');
      _showCursor = library
          .lookupFunction<Int32 Function(Int32), int Function(int)>(
            'ShowCursor',
          );
    } on Object {
      // 不可用：保持 _showCursor 为 null，后续调用静默跳过。
    }
  }

  /// 把系统光标计数减到负值，真正隐藏指针。
  static void hide() {
    // 已经隐藏过就不再减，避免重复进入时计数失衡。
    if (_adjustment > 0) return;
    ensureLoaded();
    final int Function(int)? call = _showCursor;
    if (call == null) return;
    // ShowCursor(FALSE) 返回递减后的计数；一直减到负值指针才真正消失。
    // 记录减了多少次，恢复时加回同样次数，不破坏系统既有计数。
    while (_adjustment < 64) {
      _adjustment++;
      if (call(0) < 0) break;
    }
  }

  /// 把本应用减掉的计数原样加回，恢复指针。
  static void show() {
    if (_adjustment <= 0) return;
    ensureLoaded();
    final int Function(int)? call = _showCursor;
    if (call == null) return;
    for (int i = 0; i < _adjustment; i++) {
      call(1);
    }
    _adjustment = 0;
  }
}
