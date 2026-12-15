import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('429 冷却错误补出中文说明与上游建议等待时长', () {
    final String described = describeAssistantRunError(
      'upstream 429 error: model deepseek-v4.1-flash-1017 cooling down, '
      'retry after 39s（模型级繁忙/故障冷却中，换号无效）',
    );
    expect(
      described,
      startsWith('上游模型繁忙或限流（429），约 39 秒后可重试'),
    );
    expect(described, contains('原始错误：'));
    expect(described, contains('cooling down'), reason: '原始错误必须完整保留');
  });

  test('非限流错误原样返回', () {
    const String raw =
        'InferHub.001001018.406 Function name must contain only a-z, A-Z, 0-9, '
        'underscores and dashes';
    expect(describeAssistantRunError(raw), raw);
  });

  test('空错误文本保持空', () {
    expect(describeAssistantRunError('  '), isEmpty);
  });

  test('限流但没有等待建议时不伪造时长', () {
    final String described = describeAssistantRunError('429 Too Many Requests');
    expect(described, contains('上游模型繁忙或限流（429）'));
    expect(described, isNot(contains('秒后可重试')));
  });

  test('空回复码给出可读说明，并指出重试可用', () {
    const String raw = 'EMPTY_RESPONSE: 模型返回完成态，但没有任何内容块。';
    expect(isAssistantEmptyResponse(raw), isTrue);
    final String described = describeAssistantRunError(raw);
    expect(described, contains('没有返回任何内容'));
    expect(described, contains('模型返回完成态，但没有任何内容块'));
    expect(described, contains('重试'));
    expect(described, isNot(contains('继续')));
    expect(described, isNot(contains('429')), reason: '空回复不是限流');
  });

  test('不带详情前缀的空回复码同样可读', () {
    final String described = describeAssistantRunError('EMPTY_RESPONSE');
    expect(described, contains('没有返回任何内容'));
    expect(described, isNot(contains('原始错误')), reason: '空回复不走限流文案');
  });
}