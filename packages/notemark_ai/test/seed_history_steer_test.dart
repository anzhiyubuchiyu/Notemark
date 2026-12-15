import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// 引导是会话历史的一部分：界面用专用样式区分，历史照常包含。
void main() {
  AssistantMessage user(String text, {bool steer = false}) => AssistantMessage(
    role: AssistantRole.user,
    content: text,
    isSteer: steer,
    createdMs: 1,
  );

  test('引导进入历史种子，并参与本轮输入判定', () {
    final List<AssistantMessage> messages = <AssistantMessage>[
      user('真实问题'),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '回答',
        createdMs: 2,
      ),
      user('引导文本', steer: true),
    ];
    final List<AssistantMessage> normalized =
        const AssistantSeedHistory().normalize(messages);
    expect(
      normalized.map((AssistantMessage message) => message.content),
      <String>['真实问题', '回答', '引导文本'],
    );
    // 历史末条用户消息就是本轮输入：引导是用户发出的输入，可以成为它。
    expect(const AssistantSeedHistory().inputOf(messages)?.content, '引导文本');
  });

  test('留痕标记随 JSON 往返保留', () {
    final AssistantMessage trail = user('引导文本', steer: true);
    final AssistantMessage restored = AssistantMessage.fromJson(trail.toJson());
    expect(restored.isSteer, isTrue);
    expect(restored.content, '引导文本');
    // 普通消息不写 isSteer 字段，回读为 false。
    expect(user('普通').toJson().containsKey('isSteer'), isFalse);
    expect(AssistantMessage.fromJson(user('普通').toJson()).isSteer, isFalse);
  });
}