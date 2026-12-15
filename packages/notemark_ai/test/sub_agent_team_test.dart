import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// 团队复用子代理的运行记录，但标识固定、可重复注册。
void main() {
  test('团队注册固定标识，重复注册只清结果不累积记录', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    registry.registerStart(
      'team:memory@c1',
      conversationId: 'c1',
      turnId: 't1',
      kind: AssistantSubAgentKind.team,
    );
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'team:memory@c1',
        text: '["a"]',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    expect(registry.activity('team:memory@c1')['finished'], isTrue);

    registry.registerStart(
      'team:memory@c1',
      conversationId: 'c1',
      turnId: 't2',
      kind: AssistantSubAgentKind.team,
    );
    expect(registry.activity('team:memory@c1')['finished'], isFalse);
    expect(registry.activity('team:memory@c1')['turnId'], 't2');
    expect(registry.idsOfKind(AssistantSubAgentKind.team), <String>[
      'team:memory@c1',
    ]);
  });

  test('种类隔离：团队不计入普通子代理标识', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    registry.registerStart(
      'team:memory@c1',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    registry.registerStart('sub-1', conversationId: 'c1');
    expect(registry.idsOfKind(AssistantSubAgentKind.team), <String>[
      'team:memory@c1',
    ]);
    expect(registry.idsOfKind(AssistantSubAgentKind.subAgent), <String>[
      'sub-1',
    ]);
    expect(registry.activity('sub-1')['kind'], 'subagent');
    expect(registry.activity('team:memory@c1')['kind'], 'team');
  });

  test('同一标识不可跨种类复用', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    registry.registerStart(
      'shared',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    expect(
      () => registry.registerStart('shared', conversationId: 'c1'),
      throwsStateError,
    );
  });

  test('团队保留已有消息，重新开始不清空收件箱', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry();
    registry.registerStart(
      'team:memory@c1',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    registry.sendMessage('team:memory@c1', '补充指令');
    registry.registerStart(
      'team:memory@c1',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    expect(registry.messages('team:memory@c1'), <String>['补充指令']);
  });
}
