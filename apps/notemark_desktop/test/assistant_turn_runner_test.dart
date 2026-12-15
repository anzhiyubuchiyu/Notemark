import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';

void main() {
  test('工具图片先于或晚于活动到达，流式更新只保留对应调用的一份图片', () async {
    final chunks = StreamController<ChatChunk>();
    final runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    )..start();
    const image = AssistantImage(mimeType: 'image/png', dataBase64: 'YWJj');
    runner.recordToolImages('early', [image]);
    for (final id in ['early', 'late']) {
      chunks.add(ChatChunk(toolName: 'read', toolCallId: id, toolStatus: '读取'));
    }
    await Future<void>.delayed(Duration.zero);
    runner.recordToolImages('late', [image]);
    final entries = runner.stream.value.entries;
    expect(entries, hasLength(2));
    expect(entries.map((entry) => entry.images.single), [image, image]);
    chunks.add(const ChatChunk(toolCallId: 'late', toolStatus: '工具完成'));
    await chunks.close();
    final outcome = await runner.done;
    expect(outcome.toolImages['late']?.single, same(image));
    expect(runner.stream.value.entries.last.images.single, same(image));
    expect(runner.stream.value.entries.last.running, isFalse);
    runner.stream.dispose();
  });

  test('运行托管：页面不订阅也跑到结束，结果与工具活动完整', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRegistry registry = AssistantTurnRegistry();
    final AssistantTurnRunner runner = registry.put(
      AssistantTurnRunner(
        spaceId: 'space',
        conversationId: 'conversation',
        model: 'fixture',
        cancellation: AssistantRunCancellation(),
        starter: () => chunks.stream,
      ),
    );
    runner.start();
    expect(registry.isRunning('space', 'conversation'), isTrue);
    expect(runner.isRunning, isTrue);

    chunks
      ..add(const ChatChunk(reasoning: '先看资料'))
      ..add(const ChatChunk(text: '结论'))
      ..add(
        const ChatChunk(
          toolName: 'read',
          toolCallId: 'call-1',
          toolArguments: '{"path":"a.md"}',
          toolStatus: '正在调用工具：read',
        ),
      )
      ..add(
        const ChatChunk(
          toolCallId: 'call-1',
          toolResult: '文件内容',
          toolStatus: '工具完成：read',
        ),
      );
    await chunks.close();

    final AssistantTurnOutcome outcome = await runner.done;
    expect(outcome.runError, isNull);
    expect(outcome.content, '结论');
    expect(outcome.reasoning, '先看资料');
    expect(outcome.toolCalls.single.name, 'read');
    expect(outcome.toolCalls.single.argumentsJson, '{"path":"a.md"}');
    expect(outcome.toolResults['call-1'], '文件内容');
    // 结束后快照保留最后一帧，重开页面能直接还原时间线。
    final AssistantStreamSnapshot snapshot = runner.stream.value;
    expect(snapshot.entries.length, 3);
    expect(snapshot.entries.first.isThinking, isTrue);
    expect(snapshot.entries[1].text, '结论');
    expect(snapshot.entries.last.isTool, isTrue);
    expect(snapshot.entries.last.running, isFalse);
    expect(runner.isRunning, isFalse);

    await Future<void>.delayed(Duration.zero);
    expect(registry.isRunning('space', 'conversation'), isFalse);
    runner.stream.dispose();
  });

  test('文本替换只清理正文片段，保留此前思考步骤', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    runner.start();
    chunks
      ..add(const ChatChunk(reasoning: '思考一'))
      ..add(const ChatChunk(text: '草稿'))
      ..add(
        const ChatChunk(
          toolName: 'grep',
          toolCallId: 'call-2',
          toolStatus: '正在调用工具：grep',
        ),
      )
      ..add(const ChatChunk(textReplacement: '重写后的正文'));
    await chunks.close();

    final AssistantTurnOutcome outcome = await runner.done;
    expect(outcome.content, '重写后的正文');
    expect(outcome.reasoning, '思考一');
    final AssistantStreamSnapshot snapshot = runner.stream.value;
    expect(snapshot.entries.first.isThinking, isTrue);
    expect(
      snapshot.entries.where((AssistantTimelineEntry entry) => entry.isTool),
      isEmpty,
      reason: '文本整体替换时清掉正文片段与工具步骤，只保留思考',
    );
    expect(snapshot.entries.last.text, '重写后的正文');
    runner.stream.dispose();
  });

  test('停止请求落到取消句柄，重复停止不报错', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantRunCancellation cancellation = AssistantRunCancellation();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: cancellation,
      starter: () => chunks.stream,
    );
    runner.start();
    runner.stop();
    runner.stop();
    expect(cancellation.isCancelled, isTrue);
    await chunks.close();
    await runner.done;
    runner.stream.dispose();
  });

  test('轮次上限停止记为截断：保留已生成内容，不算运行错误', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    runner.start();
    chunks
      ..add(const ChatChunk(reasoning: '先查资料'))
      ..add(const ChatChunk(text: '已完成一半'));
    chunks.addError(const AssistantTurnLimitStop());
    await chunks.close();

    final AssistantTurnOutcome outcome = await runner.done;
    expect(outcome.stoppedAtTurnLimit, isTrue);
    expect(outcome.runError, isNull, reason: '截断不是失败，不产生运行错误');
    expect(outcome.content, '已完成一半', reason: '已生成正文完整保留');
    expect(outcome.reasoning, '先查资料', reason: '已生成思考同样保留');
    expect(runner.isRunning, isFalse);
    runner.stream.dispose();
  });

  test('重复调用保护提前收尾：记录结束原因，不算运行错误', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    runner.start();
    chunks
      ..add(const ChatChunk(text: '测试全部通过'))
      ..add(const ChatChunk(stopReason: '重复调用保护已阻止执行。', done: true));
    await chunks.close();

    final AssistantTurnOutcome outcome = await runner.done;
    expect(outcome.stopReason, contains('重复调用保护'));
    expect(outcome.stoppedEarly, isTrue);
    expect(outcome.runError, isNull, reason: '提前收尾不是失败');
    expect(outcome.content, '测试全部通过', reason: '已生成正文完整保留');
    expect(runner.isRunning, isFalse);
    runner.stream.dispose();
  });

  test('自动重试进度显示为运行状态，内容到达后清除', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    runner.start();
    chunks.add(
      const ChatChunk(
        retryAttempt: 1,
        retryMaxAttempts: 5,
        retryDelayMs: 1500,
        retryError: 'upstream 503',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(runner.status, '第 1/5 次重试，等待 1.5 秒后重新请求…');

    chunks.add(
      const ChatChunk(retryAttempt: 2, retryMaxAttempts: 5, retryDelayMs: 3000),
    );
    await Future<void>.delayed(Duration.zero);
    expect(runner.status, '第 2/5 次重试，等待 3 秒后重新请求…');

    chunks.add(const ChatChunk(text: '恢复后的正文'));
    await Future<void>.delayed(Duration.zero);
    expect(runner.status, isEmpty, reason: '真实内容到达后重试提示不再成立');

    chunks.add(
      const ChatChunk(
        retryAttempt: 2,
        retryMaxAttempts: 5,
        retryFinished: true,
        retrySucceeded: true,
      ),
    );
    await chunks.close();
    final AssistantTurnOutcome outcome = await runner.done;
    expect(outcome.content, '恢复后的正文');
    expect(outcome.runError, isNull);
    expect(runner.isRunning, isFalse);
    runner.stream.dispose();
  });
}
