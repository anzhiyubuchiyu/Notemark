/// 日志级别。
enum DiagnosticLevel { debug, info, warning, error }

/// 单条诊断记录。
class DiagnosticEntry {
  const DiagnosticEntry({
    required this.timestampMs,
    required this.level,
    required this.message,
    this.context = const <String, Object?>{},
  });

  final int timestampMs;
  final DiagnosticLevel level;
  final String message;
  final Map<String, Object?> context;

  Map<String, Object?> toJson() => <String, Object?>{
        'ts': timestampMs,
        'level': level.name,
        'message': message,
        'context': context,
      };
}

/// 诊断聚合：按容量裁剪的内存环形缓冲。
class AppDiagnostics {
  AppDiagnostics({this.capacity = 2000}) : _entries = <DiagnosticEntry>[];

  final int capacity;
  final List<DiagnosticEntry> _entries;

  void log(DiagnosticLevel level, String message, {Map<String, Object?> context = const <String, Object?>{}}) {
    final DiagnosticEntry entry = DiagnosticEntry(
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      level: level,
      message: message,
      context: context,
    );
    _entries.add(entry);
    if (_entries.length > capacity) {
      _entries.removeRange(0, _entries.length - capacity);
    }
  }

  void debug(String message, {Map<String, Object?> context = const <String, Object?>{}}) =>
      log(DiagnosticLevel.debug, message, context: context);

  void info(String message, {Map<String, Object?> context = const <String, Object?>{}}) =>
      log(DiagnosticLevel.info, message, context: context);

  void warning(String message, {Map<String, Object?> context = const <String, Object?>{}}) =>
      log(DiagnosticLevel.warning, message, context: context);

  void error(String message, {Map<String, Object?> context = const <String, Object?>{}}) =>
      log(DiagnosticLevel.error, message, context: context);
}