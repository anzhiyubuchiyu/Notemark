import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

/// 子代理树的身份上下文：根与子代理各自看到什么。
void main() {
  test('根的身份上下文声明自己、并给出联系与发现方式', () {
    final String text = agentIdentityInstruction(self: 'lead');
    expect(text, contains('You are the primary agent "lead"'));
    expect(text, contains('Use send_message to contact other agents'));
    expect(text, contains('list_agents'));
    expect(
      text,
      isNot(contains('collaboration tree root is')),
      reason: '根不是被别人派发的代理',
    );
  });

  test('子代理的身份上下文写明派发者、自己的名字与完成时的回报要求', () {
    final String text = agentIdentityInstruction(
      self: 'reviewer',
      parent: 'lead',
    );
    expect(text, contains('subagent "reviewer", dispatched by agent "lead"'));
    expect(text, contains('collaboration tree root is "lead"'));
    expect(text, contains('self-contained incremental update'));
    expect(text, contains('sending a message does not end this turn'));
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
