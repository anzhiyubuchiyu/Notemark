import 'package:notemark_core/notemark_core.dart';

/// 系统时钟。
class SystemClock implements ClockPort {
  const SystemClock();

  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;

  @override
  DateTime now() => DateTime.now();
}
