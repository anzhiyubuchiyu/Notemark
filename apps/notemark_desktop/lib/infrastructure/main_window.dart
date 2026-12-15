import 'dart:async';
import 'dart:ui' as ui;

import 'package:nativeapi_flutter/nativeapi_flutter.dart';

export 'package:nativeapi_flutter/nativeapi_flutter.dart'
    show
        EventRequest,
        ListenerId,
        TitleBarStyle,
        Window,
        WindowBlurredEvent,
        WindowCloseRequestedEvent,
        WindowEvent,
        WindowFocusedEvent,
        WindowMaximizedEvent,
        WindowMinimizedEvent,
        WindowMovedEvent,
        WindowResizedEvent,
        WindowRestoredEvent;

/// 应用主窗口。
///
/// 窗口由平台 runner 创建，Dart 侧通过 nativeapi 取到它的句柄后直接读写窗口
/// 属性、订阅窗口事件：属性即时生效，没有「等就绪再执行」的回调队列。
///
/// 关闭由原生关闭请求表达：订阅者拿到 [WindowCloseRequestedEvent] 后，在回调
/// 结束前调用 `event.request.cancel()` 才留下窗口；不取消则请求继续走 runner
/// 的关闭流程（销毁窗口并退出进程）。
///
/// 没有原生窗口时（测试环境、原生库不可用）[available] 为 false，所有读写与
/// 事件订阅都静默跳过，界面测试不需要真实窗口。
class MainWindow {
  MainWindow._();

  static final MainWindow instance = MainWindow._();

  Window? _window;
  bool _resolving = false;
  bool _unavailable = false;

  /// 是否已经拿到原生窗口句柄。
  bool get available => _window != null;

  /// 解析主窗口句柄；已经拿到时立即返回。
  ///
  /// runner 在 Dart 入口之前创建窗口，正常情况下一次就取到。取不到时按固定
  /// 间隔重试，覆盖窗口尚未登记到 nativeapi 的极短窗口期；原生库不可用时
  /// 立即放弃，不做无谓等待。
  Future<void> ensureReady({int attempts = 40}) async {
    if (_window != null || _resolving) return;
    _resolving = true;
    try {
      for (int attempt = 0; attempt < attempts; attempt++) {
        final Window? resolved = _resolve();
        if (resolved != null) {
          _window = resolved;
          return;
        }
        if (_unavailable) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    } finally {
      _resolving = false;
    }
  }

  Window? _resolve() {
    try {
      return WindowManager.instance.getCurrent();
    } on ArgumentError {
      // 测试环境没有原生库：句柄解析不出，也不再重试。
      _unavailable = true;
      return null;
    }
  }

  /// 应用是否在前台可见：窗口可见且未最小化。
  bool get isForeground => isVisible && !isMinimized;

  bool get isVisible => _read<bool>((Window w) => w.isVisible) ?? false;

  bool get isMinimized => _read<bool>((Window w) => w.isMinimized) ?? false;

  bool get isMaximized => _read<bool>((Window w) => w.isMaximized) ?? false;

  bool get isFocused => _read<bool>((Window w) => w.isFocused) ?? false;

  bool get isAlwaysOnTop =>
      _read<bool>((Window w) => w.isAlwaysOnTop) ?? false;

  set isAlwaysOnTop(bool value) =>
      _write((Window w) => w.isAlwaysOnTop = value);

  ui.Rect get bounds =>
      _read<ui.Rect>((Window w) => w.bounds.toRect()) ?? ui.Rect.zero;

  set size(ui.Size value) =>
      _write((Window w) => w.setSize(value.toNative(), false));

  set minimumSize(ui.Size value) =>
      _write((Window w) => w.minimumSize = value.toNative());

  set position(ui.Offset value) =>
      _write((Window w) => w.position = value.toNative());

  set title(String value) => _write((Window w) => w.title = value);

  set titleBarStyle(TitleBarStyle value) =>
      _write((Window w) => w.titleBarStyle = value);

  set backgroundColor(ui.Color value) =>
      _write((Window w) => w.backgroundColor = value.toNative());

  void show() => _write((Window w) => w.show());

  void hide() => _write((Window w) => w.hide());

  void focus() => _write((Window w) => w.focus());

  void minimize() => _write((Window w) => w.minimize());

  void maximize() => _write((Window w) => w.maximize());

  void unmaximize() => _write((Window w) => w.unmaximize());

  void center() => _write((Window w) => w.center());

  void startDragging() => _write((Window w) => w.startDragging());

  /// 请求关闭窗口：原生关闭请求先交给 [addListener] 的订阅者确认。
  bool close() => _read<bool>((Window w) => w.close()) ?? false;

  /// 结束进程：关闭请求被拒后仍要退出的兜底路径。
  void quit() => _write((Window _) => Application.instance.quit(0));

  /// 订阅窗口事件；没有原生窗口时返回 null。
  ///
  /// 回调可以返回 Future：关闭请求这类需要异步确认的事件在回调完成前一直
  /// 有效，确认结果必须在 Future 结束前给出。
  ListenerId? addListener(FutureOr<void> Function(WindowEvent) callback) =>
      _read<ListenerId>((Window w) => w.addListener(callback));

  void removeListener(ListenerId? id) {
    if (id == null) return;
    _write((Window w) => w.removeListener(id));
  }

  /// 读窗口属性；没有窗口或原生库不可用时返回 null。
  T? _read<T>(T Function(Window window) body) {
    final Window? window = _window;
    if (window == null) return null;
    try {
      return body(window);
    } on ArgumentError {
      return null;
    }
  }

  /// 改窗口属性；没有窗口或原生库不可用时静默跳过。
  void _write(void Function(Window window) body) {
    final Window? window = _window;
    if (window == null) return;
    try {
      body(window);
    } on ArgumentError {
      // 原生库不可用：忽略。
    }
  }
}
