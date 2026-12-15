import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';

void main() {
  late AssistantSubAgentRegistry registry;

  setUp(() => registry = AssistantSubAgentRegistry());
  tearDown(() => registry.dispose());

  test('同轮同任务可查到已有运行，用于派发去重', () {
    registry.registerStart(
      'sub-1',
      conversationId: 'c1',
      turnId: 'turn-1',
      task: '写入记忆',
    );

    expect(
      registry.findSameTaskRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '写入记忆',
      ),
      'sub-1',
    );
    // 前后空白不影响判定。
    expect(
      registry.findSameTaskRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '  写入记忆  ',
      ),
      'sub-1',
    );
  });

  test('不同轮次或不同任务不复用', () {
    registry.registerStart(
      'sub-1',
      conversationId: 'c1',
      turnId: 'turn-1',
      task: '写入记忆',
    );

    expect(
      registry.findSameTaskRun(
        conversationId: 'c1',
        turnId: 'turn-2',
        task: '写入记忆',
      ),
      isNull,
      reason: '跨轮次应允许重新派发',
    );
    expect(
      registry.findSameTaskRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '另一个任务',
      ),
      isNull,
    );
    expect(
      registry.findSameTaskRun(
        conversationId: 'c2',
        turnId: 'turn-1',
        task: '写入记忆',
      ),
      isNull,
      reason: '跨会话不应复用',
    );
  });

  test('本轮已派发数量可统计，供单轮上限判定', () {
    for (int i = 0; i < 3; i++) {
      registry.registerStart(
        'sub-$i',
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '任务 $i',
      );
    }
    registry.registerStart(
      'sub-other',
      conversationId: 'c1',
      turnId: 'turn-2',
      task: '别轮任务',
    );

    expect(
      registry.idsFor(conversationId: 'c1', turnId: 'turn-1'),
      hasLength(3),
      reason: '只统计本轮派发数',
    );
  });

  test('团队运行不参与子任务去重', () {
    registry.registerStart(
      'team-1',
      conversationId: 'c1',
      turnId: 'turn-1',
      kind: AssistantSubAgentKind.team,
      task: '写入记忆',
    );
    expect(
      registry.findSameTaskRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '写入记忆',
      ),
      isNull,
      reason: '去重只针对 subAgent 种类，避免误复用团队运行',
    );
  });

  test('复用要求工具授权一致，且仅复用进行中的运行', () {
    registry.registerStart(
      'sub-1',
      conversationId: 'c1',
      turnId: 'turn-1',
      task: '写入记忆',
      allowedTools: const <String>{'read_todo'},
    );

    expect(
      registry.findReusableRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '写入记忆',
        allowedTools: const <String>{'read_todo'},
      ),
      'sub-1',
    );
    // 授权不同不复用：避免把只读运行当成可写运行的结果。
    expect(
      registry.findReusableRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '写入记忆',
        allowedTools: const <String>{'read_todo', 'remember_memory'},
      ),
      isNull,
    );

    // 结束后不再复用，模型可拿到新结果。
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'sub-1',
        text: '完成',
        toolCalls: 1,
        cancelled: false,
      ),
    );
    expect(
      registry.findReusableRun(
        conversationId: 'c1',
        turnId: 'turn-1',
        task: '写入记忆',
        allowedTools: const <String>{'read_todo'},
      ),
      isNull,
      reason: '已结束的运行不参与复用',
    );
  });
}
