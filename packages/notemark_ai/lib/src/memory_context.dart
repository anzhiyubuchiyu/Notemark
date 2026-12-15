import 'dart:convert';

import 'memory.dart';

/// 把检索到的记忆裁剪成可安全注入提示词的文本块。
///
/// 约束：默认最多 8 条、总量 3200 字符、单条 600 字符；模块目录记录不参与
/// 注入，避免模块名挤占历史证据的位置。
class AssistantMemoryContext {
  const AssistantMemoryContext._();

  static const int defaultMaxRecords = 8;
  static const int defaultMaxCharacters = 3200;
  static const int defaultMaxRecordCharacters = 600;

  static ({String text, List<String> ids}) build(
    Iterable<AssistantMemoryRecord> records, {
    int maxRecords = defaultMaxRecords,
    int maxCharacters = defaultMaxCharacters,
    int maxRecordCharacters = defaultMaxRecordCharacters,
  }) {
    final List<Map<String, Object?>> selected = <Map<String, Object?>>[];
    final List<String> ids = <String>[];
    var length = 0;
    for (final AssistantMemoryRecord record in records) {
      if (selected.length >= maxRecords) break;
      if (record.kind == AssistantMemoryKind.module) {
        continue;
      }
      final Map<String, Object?> item = <String, Object?>{
        'id': record.id,
        'kind': record.kind.wireName,
        'module': record.module,
        'createdMs': record.createdMs,
        if (record.objectRefs.isNotEmpty) 'objectRefs': record.objectRefs,
        'text': _truncate(record.text, maxRecordCharacters),
      };
      final int cost = jsonEncode(item).length + 2;
      if (cost > maxCharacters || length + cost > maxCharacters) continue;
      selected.add(item);
      ids.add(record.id);
      length += cost;
    }
    if (selected.isEmpty) {
      return (text: '', ids: const <String>[]);
    }
    return (text: jsonEncode(selected), ids: ids);
  }

  static String _truncate(String value, int maxRunes) {
    final List<int> runes = value.runes.toList();
    if (runes.length <= maxRunes) return value;
    return '${String.fromCharCodes(runes.take(maxRunes))}…';
  }
}
