import 'dart:async';

import 'render_models.dart';

/// 解析与布局循环共享的截止时间，允许复杂图表在计算中终止。
abstract final class MermaidRenderBudget {
  static final Object _zoneKey = Object();

  static T run<T>(Duration timeout, T Function() work) => runZoned<T>(() {
    check();
    return work();
  }, zoneValues: <Object, Object>{_zoneKey: (Stopwatch()..start(), timeout)});

  static void check() {
    final (Stopwatch, Duration)? budget =
        Zone.current[_zoneKey] as (Stopwatch, Duration)?;
    if (budget != null && budget.$1.elapsed >= budget.$2) {
      throw const MermaidRenderFailure('timeout', 'Mermaid 预览超时');
    }
  }
}
