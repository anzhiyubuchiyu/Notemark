import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  final root = AssistantSubAgentRegistry.rootIdFor('c');
  final other = AssistantSubAgentRegistry.rootIdFor('other');
  const team = AssistantSubAgentKind.team;

  AssistantSubAgentRegistry create() {
    final registry = AssistantSubAgentRegistry();
    addTearDown(registry.dispose);
    return registry;
  }

  AssistantSubAgentRegistry restore(
    AssistantSubAgentRegistry from,
    String id,
  ) => create()
    ..restore(
      id,
      jsonDecode(jsonEncode(from.snapshot(id))) as Map<String, dynamic>,
    );

  void settle(
    AssistantSubAgentRegistry registry,
    String id,
    String text, {
    String? error,
  }) {
    registry.registerResult(
      AssistantSubAgentResult(
        id: id,
        text: text,
        cancelled: false,
        toolCalls: 0,
        error: error,
      ),
    );
  }

  test('名册无虚构运行，同一成员多轮交付与历史隔离，可跨重启独立读取', () {
    final registry = create()
      ..restore('m', {
        'kind': 'team',
        'conversationId': 'c',
        'name': 'tester',
        'finished': true,
      });
    expect(registry.runIdOf('m'), isNull);
    registry.registerStart(
      'm',
      kind: team,
      conversationId: 'c',
      writeScopes: ['lib'],
    );
    final first = registry.runIdOf('m')!;
    expect(registry.runInfo(first)!['status'], 'queued');
    registry.recordModelRequest('m');
    expect(registry.runInfo(first)!['status'], 'running');
    registry.recordMessage(
      'm',
      const AssistantMessage(role: AssistantRole.user, content: '甲'),
    );
    registry.recordEvent(
      'm',
      const AssistantRunEvent(
        toolName: 'write',
        toolCallId: 'a',
        toolStatus: '工具完成：write',
        toolArguments: '{"path":"lib/a"}',
      ),
    );
    final firstText = '执行🙂' * 150;
    settle(registry, 'm', firstText);
    final firstInfo = registry.runInfo(first)!;
    expect(firstInfo['status'], 'succeeded');
    expect(firstInfo['name'], 'tester');
    expect(firstInfo['write_scopes'], ['lib']);
    expect(firstInfo['changed_files'], ['lib/a']);
    expect(firstInfo['summary'].runes.length, lessThan(firstText.runes.length));
    registry.registerStart('m', kind: team, conversationId: 'c');
    final second = registry.runIdOf('m')!;
    expect(second, isNot(first));
    expect(registry.runInfo(second)!['tool_calls'], 0);
    expect(registry.runInfo(second)!['changed_files'], isEmpty);
    registry.recordMessage(
      'm',
      const AssistantMessage(role: AssistantRole.user, content: '乙'),
    );
    settle(registry, 'm', '部分交付', error: '失败原因');
    final saved = restore(registry, 'm');
    for (final r in [registry, saved]) {
      expect(r.agentForRun(root, first), 'm');
      expect(r.agentForRun(other, first), isNull);
      expect(r.agentForRun('c', second), isNull);
      expect(r.runInfo(first), firstInfo);
      expect(r.runText(first), firstText);
      expect(r.runHistory(first).single.content, '甲');
      expect(r.runHistory(second).single.content, '乙');
      expect(r.runText(second), '部分交付');
      expect(r.runInfo(second)!['status'], 'failed');
      expect(r.history('m'), hasLength(2));
      (r.runInfo(first)!['changed_files'] as List).clear();
      expect(r.runInfo(first)!['changed_files'], ['lib/a']);
    }
    saved.registerStart('m', kind: team, conversationId: 'c');
    final third = saved.runIdOf('m')!;
    expect({first, second, third}, hasLength(3));
    expect(saved.runHistory(third), isEmpty);
    final restarted = restore(restore(saved, 'm'), 'm');
    expect(restarted.runInfo(third)!['status'], 'interrupted');
    expect(restarted.runInfo(third)!['finished'], isTrue);
    expect(restarted.runText(first), firstText);
    expect(restarted.runInfo(second)!['error'], '失败原因');
    restarted.removeConversation('c');
    for (final id in [first, second, third]) {
      expect(restarted.runInfo(id), isNull);
      expect(restarted.runHistory(id), isEmpty);
      expect(restarted.runText(id), isNull);
      expect(restarted.agentForRun(root, id), isNull);
    }
  });

  test('临时代理按会话隔离，同级已登记的团队名称与普通代理共享占位', () {
    final registry = create()
      ..registerStart('m', kind: team, name: 'worker', conversationId: 'c')
      ..registerStart('once', agentName: 'worker', conversationId: 'other');
    expect(registry.runIdOf('once'), 'once');
    expect(registry.agentForRun(root, 'once'), isNull);
    expect(registry.resolveAgent(rootId: root, reference: 'worker'), 'm');
    expect(registry.resolveAgent(rootId: other, reference: 'worker'), 'once');
    expect(
      registry.resolveAgent(rootId: 'unknown', reference: 'worker'),
      isNull,
    );
    expect(
      () => registry.claimAgentName(parentId: root, requested: 'worker'),
      throwsFormatException,
    );
    expect(
      () => registry.registerStart(
        'another',
        conversationId: 'c',
        agentName: 'worker',
      ),
      throwsFormatException,
    );
    expect(
      () => registry.registerStart('m', conversationId: 'other', kind: team),
      throwsStateError,
    );
    registry.claimAgentName(parentId: root, requested: 'new');
    registry.removeConversation('c');
    expect(registry.claimAgentName(parentId: root, requested: 'new'), 'new');
    expect(registry.agentForRun(other, 'once'), 'once');
  });

  test('写入范围参与去重，忽略重复与顺序，保留路径中的逗号', () {
    final registry = create()
      ..registerStart(
        'a',
        conversationId: 'c',
        turnId: 't',
        task: '修改',
        writeScopes: ['lib,b', 'a'],
      );
    String? match(List<String> scopes) => registry.findReusableRun(
      conversationId: 'c',
      turnId: 't',
      task: '修改',
      allowedTools: {},
      writeScopes: scopes,
    );
    expect(match(['a', 'lib,b', 'a']), 'a');
    expect(match(['a', 'lib', 'b']), isNull);
    expect(match([]), isNull);
    registry.cancel('a');
    expect(match(['lib,b', 'a']), isNull);
  });

  test('直接或父级取消均通知等待方，取消请求与结算分开，未结算的快照恢复为中断', () async {
    for (final throughParent in [true, false]) {
      final parent = AssistantRunCancellation();
      final registry = create()
        ..registerStart('once', cancellation: parent.child());
      final change = registry.changes.first;
      final summary = registry.summaryChanges.first;
      if (throughParent) {
        parent.cancel();
      } else {
        registry.cancel('once');
      }
      expect(registry.runInfo('once')!['status'], 'cancelling');
      expect(registry.runInfo('once')!['finished'], isFalse);
      expect(
        await Future.wait([change, summary])
            .timeout(const Duration(seconds: 2)),
        ['once', 'once'],
      );
      final restarted = restore(registry, 'once');
      expect(restarted.runInfo('once')!['status'], 'interrupted');
      settle(registry, 'once', '部分输出');
      expect(registry.runInfo('once')!['status'], 'cancelled');
      expect(restore(registry, 'once').runInfo('once')!['status'], 'cancelled');
    }
  });

  test('并发调用按 ID 匹配，文件仅采信成功事件，验证记录过滤输出、命令参数及未确认的结果', () {
    final registry = create()..registerStart('r');
    void emit(
      String id,
      String name, {
      String args = '',
      String status = '正在调用工具',
      String result = '',
    }) {
      registry.recordEvent(
        'r',
        AssistantRunEvent(
          toolCallId: id,
          toolName: name,
          toolStatus: '$status：$name',
          toolArguments: args,
          toolResult: result,
        ),
      );
    }

    emit('1', 'write', args: '{"path":"a","content":"private-content"}');
    emit('2', 'edit', args: '{"path":"b"}');
    emit(
      '3',
      'powershell',
      args: '{"command":"dart test --token=private-token"}',
    );
    emit('2', 'edit', status: '工具失败');
    emit('1', 'write', status: '工具完成');
    emit(
      '3',
      'powershell',
      status: '工具完成',
      result: '{"exit_code":0,"output":"private-output"}',
    );
    emit('4', 'bash', args: '{"command":"rtk npm test"}', status: '工具退出码 1');
    emit(
      '5',
      'bash',
      args: '{"command":"dart analyze"}',
      status: '工具完成',
      result: '没有错误',
    );
    emit(
      '6',
      'bash',
      args: '{"command":"echo ok"}',
      status: '工具完成',
      result: '[exit code: 0]',
    );
    emit(
      '7',
      'manage_file',
      args: '{"action":"move","from":"a","to":"d"}',
      status: '工具完成',
    );
    emit(
      '8',
      'edit',
      args: '{"path":"b"}',
      status: '工具完成',
      result: '{"ok":false}',
    );
    emit('9', 'edit', args: '{"path":"ignored"}', status: '工具取消');
    emit(
      '10',
      'bash',
      args: '{"command":"flutter test"}',
      status: '工具失败',
      result: 'private-output\nCommand exited with code 2',
    );
    emit('11', 'write', args: '{broken', status: '工具完成');
    registry.recordMessage(
      'r',
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        toolCalls: [
          AssistantToolCall(
            id: '3',
            name: 'powershell',
            argumentsJson: '{"command":"dart test --token=private-token"}',
          ),
        ],
      ),
    );
    registry.recordMessage(
      'r',
      const AssistantMessage(
        role: AssistantRole.tool,
        toolCallId: '3',
        toolName: 'powershell',
        content: 'private-output',
      ),
    );
    settle(registry, 'r', '还修改了 guessed.dart，flutter analyze 也通过了');
    expect(jsonEncode(registry.snapshot('r')), isNot(contains('private-')));
    for (final r in [registry, restore(registry, 'r')]) {
      final info = r.runInfo('r')!;
      expect(info['changed_files'], ['a', 'd']);
      expect(info['verification'], [
        {'command': 'dart test', 'exit_code': 0},
        {'command': 'npm test', 'exit_code': 1},
        {'command': 'flutter test', 'exit_code': 2},
      ]);
      expect(jsonEncode(info), isNot(contains('private-')));
    }
  });
}
