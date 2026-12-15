import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('压缩错误翻译成面向用户的提示', () {
    expect(
      describeCompactionError('Nothing to compact (session too small)'),
      '上下文还很小，暂不需要压缩。',
    );
    expect(describeCompactionError('Already compacted'), '当前上下文已经压缩过，无需重复压缩。');
    expect(
      describeCompactionError('缺少模型标识，无法压缩会话。'),
      '尚未选择模型，无法压缩。',
    );
    expect(
      describeCompactionError('AssistantChatException: 当前会话没有可压缩的上下文。'),
      '当前会话还没有可压缩的上下文。',
    );
    expect(describeCompactionError('Compaction cancelled'), '已取消压缩。');
    expect(describeCompactionError(''), '压缩未完成。');
    expect(describeCompactionError('自定义失败'), '自定义失败');
  });
}