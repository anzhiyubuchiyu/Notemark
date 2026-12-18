import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

void main() {
  NotemarkV2PathsImpl pathsFor(Directory root) {
    final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(root.path);
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    database.close();
    return paths;
  }

  late AssistantSubAgentRegistry registry;
  late DesktopToolExecutor executor;
  late AssistantRunCancellation cancellation;
  setUp(() {
    final root = Directory.systemTemp.createTempSync('notemark_wait_');
    addTearDown(() => root.deleteSync(recursive: true));
    registry = AssistantSubAgentRegistry();
    addTearDown(registry.dispose);
    cancellation = AssistantRunCancellation();
    executor = DesktopToolExecutor(
      paths: pathsFor(root),
      spaceId: 's1',
      conversationId: 'c1',
      subAgentRegistry: registry,
      waitCancellation: cancellation,
    );
  });
  Future<Map<String, dynamic>> invoke(
    String tool,
    Map<String, dynamic> args,
  ) async => jsonDecode(
    await executor.execute(
      AssistantToolCall(id: 'c1', name: tool, argumentsJson: jsonEncode(args)),
    ),
  );
  void finish(String id, String text) => registry.registerResult(
    AssistantSubAgentResult(id: id, text: text, toolCalls: 0, cancelled: false),
  );
  test('any 和 all 区分交接与终态，超时保留运行', () async {
    for (final id in ['a', 'b']) {
      registry.registerStart(id, conversationId: 'c1');
    }
    registry.markAwaitingParent('a');
    final args = {
      'run_ids': ['a', 'b'],
      'timeout_ms': 0,
    };
    expect(
      (await invoke('wait_agent', {...args, 'mode': 'all'}))['reason'],
      'timeout',
    );
    expect((await invoke('wait_agent', args))['reason'], 'report');
    expect((await invoke('wait_agent', args))['timed_out'], true);
    finish('a', '第一份交付');
    final waiting = invoke('wait_agent', {
      ...args,
      'mode': 'all',
      'until': 'finished',
      'include_text': true,
      'timeout_ms': 2000,
    });
    await Future<void>.delayed(const Duration(milliseconds: 10));
    finish('b', '第二份交付');
    final result = await waiting;
    expect(result['reason'], 'finished');
    expect((result['runs'] as List).map((r) => r['text']), ['第一份交付', '第二份交付']);
  });
  test('等待拒绝过长超时和树外运行', () async {
    registry.registerStart('foreign', conversationId: 'other');
    expect(
      (await invoke('wait_agent', {'timeout_ms': 300001}))['code'],
      'invalid_arguments',
    );
    expect(
      (await invoke('wait_agent', {
        'run_ids': ['foreign'],
      }))['code'],
      'unknown_run',
    );
    for (final tool in ['interrupt_agent', 'agent_result']) {
      expect(
        (await invoke(tool, {'run_id': 'foreign'}))['code'],
        'unknown_run',
      );
    }
  });
  test('取消等待不会取消代理，停止请求仅影响指定运行', () async {
    final child = AssistantRunCancellation();
    registry.registerStart('a', conversationId: 'c1', cancellation: child);
    final pending = invoke('wait_agent', {});
    cancellation.cancel();
    expect(
      (await pending.timeout(const Duration(seconds: 2)))['code'],
      'cancelled',
    );
    expect(child.isCancelled, isFalse);
    expect(
      (await invoke('interrupt_agent', {'run_id': 'a'}))['status'],
      'cancelling',
    );
    expect(child.isCancelled, isTrue);
  });
  test('常驻成员换轮后仍可分页读旧交付，不能用旧轮次中止当前任务', () async {
    registry.registerStart(
      'member',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    final run = registry.runIdOf('member');
    registry.recordDelivery(run!, ['img'], ['补充验证']);
    finish('member', '甲🌳乙<think>私有内容</think>');
    registry.registerStart(
      'member',
      conversationId: 'c1',
      kind: AssistantSubAgentKind.team,
    );
    final args = {'run_id': run, 'limit': 2};
    final first = await invoke('agent_result', args);
    expect(first['text'], '甲🌳');
    final restored = AssistantSubAgentRegistry();
    addTearDown(restored.dispose);
    restored.restore(
      'member',
      jsonDecode(jsonEncode(registry.snapshot('member'))),
    );
    expect(restored.runInfo(run)!['attachments'], ['img']);
    expect(restored.runInfo(run)!['remaining_issues'], ['补充验证']);
    expect(
      restored.runInfo(restored.runIdOf('member')!)!['attachments'],
      isEmpty,
    );
    expect(
      restored.runInfo(restored.runIdOf('member')!)!['status'],
      'interrupted',
    );
    expect(first.toString(), isNot(contains('私有内容')));
    final next = await invoke('agent_result', {
      'run_id': run,
      'offset': first['next_offset'],
    });
    expect(next['text'], startsWith('乙'));
    expect(
      (await invoke('interrupt_agent', {'run_id': run}))['code'],
      'run_finished',
    );
    expect(registry.runInfo(registry.runIdOf('member')!)!['status'], 'queued');
  });

  test('相同会话 ID 不能跨空间读取交付，用户历史与交接均先脱敏', () async {
    registry.bindSpace('s2', 'c1');
    registry.registerStart('id', conversationId: 'c1');
    finish('id', '结论<think>未公开推理</think> 测试密钥内容');
    expect(
      (await invoke('agent_result', {'run_id': 'id'}))['code'],
      'permission_denied',
    );
    const config = AiProviderConfig(
      providerId: 'test',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'https://example.test',
      model: 'fixture',
      apiKey: '测试密钥内容',
    );
    Future<List<AssistantMessage>> parent() async => const [
      AssistantMessage(role: AssistantRole.user, content: '实际任务 测试密钥内容'),
      AssistantMessage(role: AssistantRole.assistant, content: '无关回答'),
    ];
    final seed = await const AgentAssignment(task: '任务')
        .seed(registry, 'c1', config, parent);
    expect(seed.single.content, '实际任务 [已隐藏]');
    final report = await const AgentAssignment(
      task: '任务',
      mode: 'handoff',
      source: 'id',
    ).seed(registry, 'c1', config, parent);
    expect(report.single.content, contains('结论'));
    expect(report.single.content, isNot(contains('测试密钥内容')));
    expect(report.single.content, isNot(contains('未公开推理')));
    expect(report.single.content, isNot(contains('实际任务')));
  });
  test('wait_agent 只属于主 agent，子代理不可再派发', () {
    expect(AssistantSubAgentRuntime.isNonDelegatable('wait_agent'), isTrue);
    expect(
      AssistantSubAgentRuntime.isNonDelegatable('read_library_items'),
      isFalse,
    );
  });
}
