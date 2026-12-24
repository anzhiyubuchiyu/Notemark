/// 给模型的时钟上下文：每次符合条件的模型请求采样一次本地时间。
///
/// 读数只用于让模型理解「现在是什么时候」与两轮之间过了多久，不是用户指令，
/// 也不进入会话历史。默认十分钟内最多注入一次，避免每个工具轮都累积一条。
class AssistantTimeContext {
  /// 两次读数之间的最小间隔。
  static const Duration minInterval = Duration(minutes: 10);

  /// 每个会话最近一次注入的时间；会话删除或进程重启后自然失效。
  final Map<String, int> _lastInjectionMs = <String, int>{};

  /// 组装本轮的时间读数；未到最小间隔时返回 null。
  ///
  /// [nowMs] 由宿主时钟提供，测试可以注入固定时间来验证节流与经过时长。
  String? readingFor({required String key, required int nowMs}) {
    final int? last = _lastInjectionMs[key];
    if (last != null &&
        nowMs >= last &&
        nowMs - last < minInterval.inMilliseconds) {
      return null;
    }
    _lastInjectionMs[key] = nowMs;
    final DateTime local = DateTime.fromMillisecondsSinceEpoch(nowMs);
    final String stamp = _stamp(local);
    final String zone = local.timeZoneName.isEmpty
        ? _offsetLabel(local.timeZoneOffset)
        : '${local.timeZoneName}（${_offsetLabel(local.timeZoneOffset)}）';
    final String elapsed = last == null
        ? 'unavailable (first reading in this session)'
        : _duration(nowMs - last);
    return '[Time Context]\n'
        'Sampled at: $stamp\n'
        'Time zone: $zone\n'
        'Elapsed since last reading: $elapsed\n'
        'Interpret unspecified time zones as local time; confirm first when multiple time zones are mixed.';
  }

  /// 会话结束后丢掉它的读数记录。
  void forget(String key) {
    _lastInjectionMs.remove(key);
  }

  static String _stamp(DateTime local) {
    String two(int value) => value.toString().padLeft(2, '0');
    final String offset = _offsetLabel(local.timeZoneOffset);
    return '${local.year.toString().padLeft(4, '0')}-${two(local.month)}-${two(local.day)}'
        'T${two(local.hour)}:${two(local.minute)}:${two(local.second)}$offset';
  }

  static String _offsetLabel(Duration offset) {
    final int total = offset.inMinutes;
    final String sign = total < 0 ? '-' : '+';
    final int absolute = total.abs();
    return '$sign${(absolute ~/ 60).toString().padLeft(2, '0')}:'
        '${(absolute % 60).toString().padLeft(2, '0')}';
  }

  static String _duration(int elapsedMs) {
    final int seconds = elapsedMs < 0 ? 0 : elapsedMs ~/ 1000;
    final int days = seconds ~/ 86400;
    final int hours = (seconds % 86400) ~/ 3600;
    final int minutes = (seconds % 3600) ~/ 60;
    final int rest = seconds % 60;
    final List<String> parts = <String>[
      if (days > 0) '${days}d',
      if (hours > 0) '${hours}h',
      if (minutes > 0) '${minutes}m',
      '${rest}s',
    ];
    return parts.join(' ');
  }
}
