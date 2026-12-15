import 'dart:async';

/// 一次 Agent 运行的取消句柄。
///
/// 运行时在每个模型回合、每个增量与每次工具执行前后检查是否已取消；
/// 取消后关闭网关以中断底层 HTTP 流。
class AssistantRunCancellation {
  AssistantRunCancellation() : _parent = null;
  AssistantRunCancellation._(this._parent);
  final AssistantRunCancellation? _parent;
  AssistantRunCancellation child() => AssistantRunCancellation._(this);
  bool _cancelled = false;
  final Completer<void> _completer = Completer<void>();

  /// 是否已请求取消。
  bool get isCancelled => _cancelled || (_parent?.isCancelled ?? false);

  /// 取消发生时完成的信号，供调用方等待收尾。
  Future<void> get whenCancelled => _parent == null
      ? _completer.future
      : Future.any(<Future<void>>[_completer.future, _parent.whenCancelled]);

  /// 请求取消。重复调用无副作用。
  void cancel() {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    _completer.complete();
  }
}
