import 'dart:ffi';
import 'dart:io';

/// 长时间运行期间保持系统唤醒；多个运行重叠时用计数避免提前释放。
///
/// Windows 上用 `SetThreadExecutionState` 声明「显示器与系统都别睡」，其余
/// 平台没有对应实现，直接静默降级：调用方只关心「运行期间别休眠」，拿不到
/// 能力时业务照常进行。
class WakeLockService {
  WakeLockService({Future<void> Function(bool)? toggle})
    : _toggle = toggle ?? _defaultToggle;

  final Future<void> Function(bool) _toggle;
  int _active = 0;

  static Future<void> _defaultToggle(bool enable) async {
    _ThreadExecution.ensureLoaded();
    _ThreadExecution.setDisplayRequired(enable);
  }

  Future<void> acquire() async {
    _active++;
    if (_active == 1) {
      try {
        await _toggle(true);
      } catch (_) {
        // 平台不支持或调用失败时业务继续运行。
      }
    }
  }

  Future<void> release() async {
    if (_active == 0) return;
    _active--;
    if (_active == 0) {
      try {
        await _toggle(false);
      } catch (_) {
        // 同上。
      }
    }
  }
}

/// `SetThreadExecutionState` 的最小绑定。
///
/// 只声明本服务需要的一个函数与两个标志位：`ES_CONTINUOUS` 表示状态一直有效
/// 到下次调用，`ES_DISPLAY_REQUIRED` 表示期间显示器不关闭（随之系统也不进入
/// 睡眠）。调用是线程级的，Dart 侧所有调用都在同一个 UI 线程上，计数由
/// [WakeLockService] 统一维护，不需要额外同步。
abstract final class _ThreadExecution {
  static const int _esContinuous = 0x80000000;
  static const int _esDisplayRequired = 0x00000002;

  static DynamicLibrary? _library;
  static int Function(int)? _setThreadExecutionState;

  /// 载入 kernel32 并解析符号；非 Windows 或解析失败时保持不可用。
  static void ensureLoaded() {
    if (_setThreadExecutionState != null || _library != null) return;
    if (!Platform.isWindows) return;
    try {
      final DynamicLibrary library = DynamicLibrary.open('kernel32.dll');
      _setThreadExecutionState = library
          .lookupFunction<
            Uint32 Function(Uint32),
            int Function(int)
          >('SetThreadExecutionState');
      _library = library;
    } on ArgumentError {
      // 找不到符号：保持不可用，后续调用静默跳过。
      _library = null;
    }
  }

  /// 打开或关闭「显示器常亮」；不可用时什么都不做。
  static void setDisplayRequired(bool required) {
    final int Function(int)? call = _setThreadExecutionState;
    if (call == null) return;
    final int flags = required
        ? _esContinuous | _esDisplayRequired
        : _esContinuous;
    call(flags);
  }
}
