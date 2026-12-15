import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

/// 子代理树的身份上下文：根与子代理各自看到什么。
void main() {
  test('根的身份上下文声明自己、并给出联系与发现方式', () {
    final String text = agentIdentityInstruction(self: 'lead');
    expect(text, contains('你是主代理“lead”'));
    expect(text, contains('用 send_message 联系其他代理'));
    expect(text, contains('list_agents'));
    expect(
      text,
      isNot(contains('协作树根为')),
      reason: '根不是被别人派发的代理',
    );
    expect(text, isNot(contains('协作树根为')), reason: '根不是被别人派发的代理');
  });

  test('子代理的身份上下文写明派发者、自己的名字与完成时的回报要求', () {
    final String text = agentIdentityInstruction(
      self: 'reviewer',
      parent: 'lead',
    );
    expect(text, contains('代理“lead”派发的子代理“reviewer”'));
    expect(text, contains('协作树根为“lead”'));
    expect(text, contains('发送可独立阅读的增量'));
    expect(text, contains('发送消息不结束本轮'));
    expect(text, contains('list_agents'));
  });

  test('身份上下文不引用本轮未提供的通信工具', () {
    final String text = agentIdentityInstruction(
      self: 'worker',
      parent: 'lead',
      canMessageAgents: false,
      canListAgents: false,
    );
    expect(text, isNot(contains('send_message')));
    expect(text, isNot(contains('list_agents')));
  });
}
