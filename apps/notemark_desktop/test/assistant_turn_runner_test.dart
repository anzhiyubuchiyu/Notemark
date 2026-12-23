import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';

AssistantTurnRunner _start(Stream<ChatChunk> chunks) => AssistantTurnRunner(
  spaceId: 'space',
  conversationId: 'conversation',
  model: 'fixture',
  cancellation: AssistantRunCancellation(),
  starter: () => chunks,
)..start();

void main() {
  const startRead = ChatChunk(
    toolName: 'read',
    toolCallId: 'call',
    toolArguments: '{"path":"a"}',
    toolStatus: '正在调用工具：read',
  );
  const endRead = ChatChunk(
    toolCallId: 'call',
    toolResult: '文件内容',
    toolStatus: '工具完成：read',
  );

  testWidgets('正文后立即调用工具并暂停，节流窗口结束即能看到运行中的分析块', (tester) async {
    final chunks = StreamController<ChatChunk>();
    final runner = _start(chunks.stream);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AssistantStreamingBubble(snapshot: runner.stream)),
      ),
    );
    chunks
      ..add(const ChatChunk(text: '先读文件'))
      ..add(startRead);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(runner.isRunning, isTrue);
    expect(find.text('先读文件'), findsOneWidget);
    expect(find.text('已搜索代码并读取文件'), findsOneWidget);
    chunks.add(endRead);
    await chunks.close();
    await runner.done;
    final last = runner.stream.value;
    expect(last.entries.last.running, isFalse);
    await tester.pump(const Duration(milliseconds: 50));
    expect(runner.stream.value, same(last));
    await tester.pumpWidget(const SizedBox());
    runner.stream.dispose();
  });

  test('嵌套终端活动实时完整显示，结束快照单独保存而不混入模型工具调用', () async {
    final runner = _start(
      Stream.fromIterable(const [
        ChatChunk(
          toolName: 'codemode',
          toolCallId: 'batch',
          toolArguments: '{}',
          toolStatus: '正在调用工具：codemode',
        ),
        ChatChunk(
          toolName: 'terminal_send',
          toolCallId: 'batch/1',
          parentToolCallId: 'batch',
          toolArguments: '{"text":"echo one"}',
          toolStatus: '正在调用工具：terminal_send',
        ),
        ChatChunk(
          toolName: 'terminal_send',
          toolCallId: 'batch/1',
          parentToolCallId: 'batch',
          toolResult:
              '{"input_sent":true,"screen":"one","raw_output":"one\\r\\n"}',
          toolStatus: '工具完成：terminal_send',
        ),
        ChatChunk(
          toolCallId: 'batch',
          toolResult: 'Script completed',
          toolStatus: '工具完成：codemode',
        ),
      ]),
    );
    addTearDown(runner.stream.dispose);
    final outcome = await runner.done;
    expect(outcome.toolCalls.map((call) => call.name), ['codemode']);
    expect(outcome.terminalSteps, hasLength(1));
    expect(outcome.terminalSteps.single['parentToolCallId'], 'batch');
    expect(outcome.terminalSteps.single['toolResult'], contains('raw_output'));
    final entries = runner.stream.value.entries;
    expect(entries.map((entry) => entry.activity?.toolCallId), [
      'batch',
      'batch/1',
    ]);
    expect(entries.last.activity?.isTerminalStep, isTrue);
  });

  test('重试只回退未提交正文，已完成工具和前后分析块仍在原位', () async {
    final runner = _start(
      Stream.fromIterable(const [
        ChatChunk(reasoning: '先思考'),
        ChatChunk(text: '说明'),
        startRead,
        endRead,
        ChatChunk(reasoning: '继续分析'),
        ChatChunk(text: '半截'),
        ChatChunk(textReplacement: '说明'),
        ChatChunk(text: '结论'),
      ]),
    );
    addTearDown(runner.stream.dispose);
    expect((await runner.done).content, '说明结论');
    final blocks = groupAssistantTimeline(runner.stream.value.entries);
    expect(blocks, hasLength(4));
    expect(blocks.first.steps.single.reasoning, '先思考');
    expect(blocks[1].text, '说明');
    expect(blocks[2].steps.first.activity?.result, '文件内容');
    expect(blocks[2].steps.last.reasoning, '继续分析');
    expect(blocks.last.text, '结论');
  });

  test('已结束的调用标识在下一步复用，两次分析各自保留参数和结果', () async {
    final runner = _start(
      Stream.fromIterable(const [
        startRead,
        endRead,
        ChatChunk(text: '再读另一个文件'),
        ChatChunk(
          toolName: 'read',
          toolCallId: 'call',
          toolArguments: '{"path":"b"}',
          toolStatus: '正在调用工具：read',
        ),
        ChatChunk(
          toolCallId: 'call',
          toolResult: '第二份',
          toolStatus: '工具完成：read',
        ),
      ]),
    );
    addTearDown(runner.stream.dispose);
    await runner.done;
    final entries = runner.stream.value.entries;
    expect(entries, hasLength(3));
    expect(entries.first.activity?.argumentsJson, '{"path":"a"}');
    expect(entries.first.activity?.result, '文件内容');
    expect(entries[1].text, '再读另一个文件');
    expect(entries.last.activity?.argumentsJson, '{"path":"b"}');
    expect(entries.last.activity?.result, '第二份');
  });

  test('多工具乱序完成时，重试删除前文不影响工具与结果的对应关系', () async {
    const count = 600;
    final runner = _start(
      Stream.fromIterable([
        const ChatChunk(text: '回退的临时说明'),
        for (int i = 0; i < count; i++)
          ChatChunk(
            toolName: 'read',
            toolCallId: 'id-$i',
            toolStatus: '正在调用工具',
          ),
        const ChatChunk(textReplacement: ''),
        for (int i = count - 1; i >= 0; i--)
          ChatChunk(
            toolCallId: 'id-$i',
            toolStatus: '工具完成',
            toolResult: '结果 $i',
          ),
      ]),
    );
    addTearDown(runner.stream.dispose);
    addTearDown(runner.usage.dispose);
    final outcome = await runner.done;
    expect(outcome.runError, isNull);
    expect(outcome.toolCalls, hasLength(count));
    final entries = runner.stream.value.entries;
    expect(entries, hasLength(count));
    for (int i = 0; i < count; i++) {
      expect(entries[i].activity?.result, '结果 $i');
      expect(entries[i].running, isFalse);
    }
  });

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

  test('每次模型请求覆盖更新侧栏用量，上下文含缓存读写', () async {
    final StreamController<ChatChunk> chunks = StreamController<ChatChunk>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 'space',
      conversationId: 'conversation',
      model: 'fixture',
      cancellation: AssistantRunCancellation(),
      starter: () => chunks.stream,
    );
    runner.start();

    // 第一次请求：非缓存输入 100 + 缓存读 40 + 缓存写 10。
    chunks.add(
      const ChatChunk(
        promptTokens: 100,
        cachedTokens: 40,
        cacheWriteTokens: 10,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(runner.usage.value?.contextTokens, 150);
    expect(runner.usage.value?.cachedTokens, 40);

    // 第二次请求：覆盖为新的完整输入用量，不累加。
    chunks.add(
      const ChatChunk(promptTokens: 20, cachedTokens: 200, cacheWriteTokens: 0),
    );
    await Future<void>.delayed(Duration.zero);
    expect(runner.usage.value?.contextTokens, 220);
    expect(runner.usage.value?.cachedTokens, 200);

    // 纯缓存命中请求：input 为 0 仍刷新为当次上下文。
    chunks.add(const ChatChunk(promptTokens: 0, cachedTokens: 260));
    await Future<void>.delayed(Duration.zero);
    expect(runner.usage.value?.contextTokens, 260);
    expect(runner.usage.value?.cachedTokens, 260);

    await chunks.close();
    await runner.done;
    runner.stream.dispose();
    runner.usage.dispose();
  });
}
