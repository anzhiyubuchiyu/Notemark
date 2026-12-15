import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('回答提问标记参与序列化与复制', () {
    const AssistantMessage message = AssistantMessage(
      role: AssistantRole.user,
      content: '回答模型提问\n\n问题 1：方向？\n回答：A',
      isQuestionAnswer: true,
      createdMs: 12,
    );
    final Map<String, dynamic> json = message.toJson();
    expect(json['isQuestionAnswer'], isTrue);
    expect(json['isSteer'], isNull);

    final AssistantMessage decoded = AssistantMessage.fromJson(json);
    expect(decoded.isQuestionAnswer, isTrue);
    expect(decoded.role, AssistantRole.user);
    expect(decoded.copyWith(content: '更新').isQuestionAnswer, isTrue);
    expect(decoded.copyWith(isQuestionAnswer: false).isQuestionAnswer, isFalse);
  });

  test('回答提问进入历史种子并按用户输入参与本轮判定', () {
    const AssistantSeedHistory history = AssistantSeedHistory();
    const AssistantMessage answer = AssistantMessage(
      role: AssistantRole.user,
      content: '回答模型提问\n\n问题 1：方向？\n回答：A',
      isQuestionAnswer: true,
      createdMs: 12,
    );
    final List<AssistantMessage> seed = history.normalize(<AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '开始',
        createdMs: 1,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '你想选哪个方向？',
        createdMs: 2,
      ),
      answer,
    ]);
    expect(seed.length, 3);
    expect(seed.last.isQuestionAnswer, isTrue);
    expect(history.inputOf(seed)?.content, answer.content);
  });
}
