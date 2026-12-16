import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// Pi 运行中自动压缩的事件识别与回执文案。
void main() {
  group('自动压缩事件识别', () {
    test('compaction_end 且未中止、有压缩后占用时判定为自动压缩', () {
      expect(
        AssistantRunEvent.isAutoCompactionEnd(<String, dynamic>{
          'type': 'end',
          'reason': 'threshold',
          'aborted': false,
          'tokensBefore': 12000,
          'tokensAfter': 2100,
        }),
        isTrue,
      );
    });

    test('中止的压缩不算完成', () {
      expect(
        AssistantRunEvent.isAutoCompactionEnd(<String, dynamic>{
          'type': 'end',
          'aborted': true,
          'tokensAfter': 2100,
        }),
        isFalse,
      );
    });

    test('start 事件与缺少压缩后占用都不算完成', () {
      expect(
        AssistantRunEvent.isAutoCompactionEnd(<String, dynamic>{
          'type': 'start',
          'reason': 'threshold',
        }),
        isFalse,
      );
      expect(
        AssistantRunEvent.isAutoCompactionEnd(<String, dynamic>{
          'type': 'end',
        }),
        isFalse,
      );
      expect(AssistantRunEvent.isAutoCompactionEnd(null), isFalse);
    });
  });
}
