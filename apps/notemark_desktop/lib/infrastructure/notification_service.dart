import 'package:flutter/foundation.dart';
import 'package:local_notifier/local_notifier.dart';

import 'main_window.dart';

/// 桌面通知：AI 长任务完成提醒。
///
/// 只在应用处于后台（窗口最小化或隐藏到托盘）时推送：应用在前台可见时用户
/// 已经能看到结果，不再额外弹系统通知打扰。
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  bool _ready = false;

  bool get ready => _ready;

  /// 应用是否处于前台可见；默认查询原生窗口，测试可替换。
  @visibleForTesting
  Future<bool> Function()? foregroundProbe;

  /// 实际下发通知；默认走 local_notifier，测试可替换以断言是否发送。
  @visibleForTesting
  Future<void> Function(String title, String body)? senderOverride;

  Future<void> init({String appName = 'Notemark'}) async {
    if (_ready) {
      return;
    }
    try {
      await localNotifier.setup(appName: appName);
      _ready = true;
    } catch (_) {
      // 通知不可用时静默降级。
      _ready = false;
    }
  }

  Future<void> show({
    required String title,
    required String body,
    bool enabled = true,
  }) async {
    if (!enabled || !_ready || body.isEmpty) {
      return;
    }
    // 应用在前台可见时不打扰：只有最小化或隐藏到托盘后才推送。
    if (await _appInForeground()) {
      return;
    }
    final Future<void> Function(String, String)? override = senderOverride;
    if (override != null) {
      await override(title, body);
      return;
    }
    try {
      await LocalNotification(title: title, body: body).show();
    } catch (_) {
      // 通知失败不影响主流程。
    }
  }

  /// 应用窗口是否可见且未最小化。
  ///
  /// 取不到窗口状态（无原生窗口的测试环境或查询失败）时按后台处理，由上层
  /// 开关与 ready 状态决定是否真正下发，避免误吞通知。
  Future<bool> _appInForeground() async {
    final Future<bool> Function()? probe = foregroundProbe;
    if (probe != null) {
      return probe();
    }
    try {
      return MainWindow.instance.isForeground;
    } catch (_) {
      return false;
    }
  }

  @visibleForTesting
  void debugMarkReady() => _ready = true;

  @visibleForTesting
  void debugReset() {
    _ready = false;
    foregroundProbe = null;
    senderOverride = null;
  }
}
