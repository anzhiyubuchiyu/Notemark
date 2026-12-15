import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_time_context.dart';

void main() {
  const int base = 1700000000000;

  test('首次请求注入时间读数，包含时间、时区与不可用的经过时长', () {
    final AssistantTimeContext context = AssistantTimeContext();
    final String reading = context.readingFor(key: 's:c', nowMs: base)!;
    expect(reading, contains('【时间上下文】'));
    expect(
      RegExp(
        r'采样时间：\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}',
      ).hasMatch(reading),
      isTrue,
      reason: '时间戳必须带数字偏移，避免模型误读时区',
    );
    expect(reading, contains('时区：'));
    expect(reading, contains('不可用（本轮首次读数）'));
  });

  test('十分钟内不重复注入，到间隔后给出经过时长', () {
    final AssistantTimeContext context = AssistantTimeContext();
    expect(context.readingFor(key: 's:c', nowMs: base), isNotNull);
    expect(
      context.readingFor(
        key: 's:c',
        nowMs: base + const Duration(minutes: 1).inMilliseconds,
      ),
      isNull,
      reason: '同一会话连续请求不应累积读数',
    );
    final String later = context.readingFor(
      key: 's:c',
      nowMs: base + const Duration(minutes: 10).inMilliseconds,
    )!;
    expect(later, contains('距上次读数：10m 0s'));
  });

  test('不同会话各自节流', () {
    final AssistantTimeContext context = AssistantTimeContext();
    expect(context.readingFor(key: 's:a', nowMs: base), isNotNull);
    expect(context.readingFor(key: 's:b', nowMs: base), isNotNull);
    context.forget('s:a');
    expect(context.readingFor(key: 's:a', nowMs: base + 1000), isNotNull);
  });
}
