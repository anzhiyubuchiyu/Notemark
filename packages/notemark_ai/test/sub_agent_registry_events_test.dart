import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

/// 子代理增量事件与当前工具状态：面板只读消费，不改变既有字段语义。
void main() {
  test('连续增量只在状态变化时刷新列表，详情仍保留全部事件', () async {
    final registry = AssistantSubAgentRegistry();
    addTearDown(registry.dispose);
    final details = <String>[];
    final summaries = <String>[];
    final detail = registry.changes.listen(details.add);
    final summary = registry.summaryChanges.listen(summaries.add);
    addTearDown(summary.cancel);
    addTearDown(detail.cancel);
    registry.registerStart('stream');
    for (int i = 0; i < 1200; i++) {
      registry.recordEvent('stream', const AssistantRunEvent(text: '文'));
    }
    registry.recordEvent('stream', const AssistantRunEvent(reasoning: '检查'));
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 'stream',
        text: '结论',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(details, hasLength(1203));
    expect(summaries, hasLength(4));
    expect(
      registry.events('stream'),
      hasLength(AssistantSubAgentRegistry.eventHistoryLimit),
    );
    expect(
      registry.events('stream', afterSequence: 1200).first.kind,
      'reasoning',
    );
  });

  test('增量事件复用历史快照，提交消息后旧快照保持只读且不变', () {
    final registry = AssistantSubAgentRegistry()..registerStart('stream');
    addTearDown(registry.dispose);
    const message = AssistantMessage(role: AssistantRole.user, content: '任务');
    registry.recordMessage('stream', message);
    final history = registry.history('stream');
    registry.recordEvent('stream', const AssistantRunEvent(text: '内容'));
    expect(registry.history('stream'), same(history));
    expect(() => history.add(message), throwsUnsupportedError);
    registry.recordMessage(
      'stream',
      const AssistantMessage(role: AssistantRole.assistant, content: '结果'),
    );
    expect(history, hasLength(1));
    expect(registry.history('stream'), hasLength(2));
  });

  test('注册运行产生 started 事件，eventSequence 从 0 递增', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s1', conversationId: 'c1', turnId: 't1');
    expect(registry.eventSequence('s1'), 0);
    final List<AssistantSubAgentEvent> events = registry.events('s1');
    expect(events, hasLength(1));
    expect(events.single.kind, 'started');
    expect(events.single.sequence, 0);
    expect(events.single.atMs, greaterThan(0));
    expect(registry.eventSequence('missing'), -1);
    expect(registry.events('missing'), isEmpty);
    expect(registry.currentTool('s1'), isNull);
  });

  test('工具调用写入 tool_start 与当前工具，完成后清空', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s2');
    registry.recordEvent(
      's2',
      const AssistantRunEvent(
        toolName: 'write_note',
        toolCallId: 'call-1',
        toolArguments: '{}',
        toolStatus: '工具调用 write_note',
      ),
    );
    final AssistantSubAgentEvent? current = registry.currentTool('s2');
    expect(current, isNotNull);
    expect(current!.kind, 'tool_start');
    expect(current.toolName, 'write_note');
    expect(registry.activity('s2')['currentTool'], 'write_note');
    expect(
      registry.events('s2').map((AssistantSubAgentEvent e) => e.kind),
      <String>['started', 'tool_start', 'tool'],
    );

    registry.recordEvent(
      's2',
      const AssistantRunEvent(
        toolName: 'write_note',
        toolCallId: 'call-1',
        toolResult: 'ok',
        toolStatus: '工具完成 write_note',
      ),
    );
    expect(registry.currentTool('s2'), isNull);
    expect(registry.activity('s2')['currentTool'], '');
    expect(registry.activity('s2')['toolCalls'], 1);
  });

  test('工具失败与退出码都视为终态，不残留当前工具或重复计数', () {
    for (final String terminal in <String>[
      '工具失败：write_note',
      '工具退出码 1：bash',
      '工具取消：read',
      '工具中止：bash',
    ]) {
      final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
        ..registerStart('tool-${terminal.hashCode}');
      final String id = 'tool-${terminal.hashCode}';
      registry.recordEvent(
        id,
        AssistantRunEvent(
          toolName: 'lookup',
          toolCallId: 'call-${terminal.hashCode}',
          toolStatus: '工具调用 lookup',
        ),
      );
      registry.recordEvent(
        id,
        AssistantRunEvent(
          toolName: 'lookup',
          toolCallId: 'call-${terminal.hashCode}',
          toolStatus: terminal,
        ),
      );
      expect(registry.currentTool(id), isNull, reason: terminal);
      expect(registry.activity(id)['toolCalls'], 1, reason: terminal);
      expect(
        registry
            .events(id)
            .where((AssistantSubAgentEvent event) => event.kind == 'tool_start')
            .length,
        1,
        reason: '终态事件不能再次生成 tool_start：$terminal',
      );
    }
  });

  test('增量查询仅返回水位之后的新事件，终态追加事件', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s3');
    final int watermark = registry.eventSequence('s3');
    registry.recordEvent(
      's3',
      const AssistantRunEvent(text: '正在读取', reasoning: '思考'),
    );
    registry.recordEvent('s3', const AssistantRunEvent(text: '回答'));
    registry.registerResult(
      const AssistantSubAgentResult(
        id: 's3',
        text: '回答',
        toolCalls: 0,
        cancelled: false,
      ),
    );
    final List<AssistantSubAgentEvent> fresh = registry.events(
      's3',
      afterSequence: watermark,
    );
    expect(fresh.map((AssistantSubAgentEvent e) => e.kind), <String>[
      'reasoning',
      'response',
      'completed',
    ]);
    expect(registry.eventSequence('s3'), watermark + 3);
    expect(registry.activity('s3')['eventSequence'], watermark + 3);
    expect(
      registry.events('s3', afterSequence: registry.eventSequence('s3')),
      isEmpty,
    );
    expect(fresh.first.toJson()['kind'], 'reasoning');
  });

  test('事件超过上限仅保留最近 N 条，eventSequence 仍单调递增', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('s4');
    for (int i = 0; i < 600; i++) {
      registry.recordEvent('s4', AssistantRunEvent(text: '片段$i'));
    }
    final int highWater = registry.eventSequence('s4');
    final List<AssistantSubAgentEvent> all = registry.events('s4');
    expect(
      all.length,
      lessThanOrEqualTo(AssistantSubAgentRegistry.eventHistoryLimit),
    );
    expect(highWater, 600); // 600 条事件，累计序号不因丢弃回退
    expect(all.last.sequence, highWater);
    registry.recordEvent('s4', const AssistantRunEvent(text: '新片段'));
    expect(registry.eventSequence('s4'), highWater + 1);
    expect(
      registry
          .events('s4', afterSequence: highWater)
          .map((AssistantSubAgentEvent e) => e.text),
      <String>['新片段'],
    );
  });

  test('重新唤醒保留历史事件并继续递增水位', () {
    final AssistantSubAgentRegistry registry = AssistantSubAgentRegistry()
      ..registerStart('reused')
      ..recordEvent('reused', const AssistantRunEvent(text: '上一轮'));
    expect(registry.events('reused'), isNotEmpty);
    registry.registerStart('reused', conversationId: 'c1');
    expect(registry.eventSequence('reused'), 2);
    expect(
      registry.events('reused').map((AssistantSubAgentEvent e) => e.kind),
      <String>['started', 'response', 'started'],
    );
  });
}
