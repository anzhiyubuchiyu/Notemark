import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_conversation_list.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_stream_accumulator.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript.dart';
import 'package:notemark_desktop/features/assistant/assistant_turn_runner.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript_view.dart';

Widget _host(Widget child) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

AssistantMessage _agentNotice(String text, {int createdMs = 30}) =>
    AssistantMessage(
      role: AssistantRole.system,
      content: text,
      isAgentNotice: true,
      agentName: 'sub-a',
      createdMs: createdMs,
    );

AssistantMessage _questionAnswer(String text, {int createdMs = 40}) =>
    AssistantMessage(
      role: AssistantRole.user,
      content: text,
      isQuestionAnswer: true,
      createdMs: createdMs,
    );

/// 一条正文、一段思考与插入消息交替的时间线：插入消息的位置就是它到达的时刻。
List<AssistantTimelineEntry> _timelineWithInsert(AssistantMessage insert) =>
    <AssistantTimelineEntry>[
      AssistantTimelineEntry.text('前半段输出。'),
      AssistantTimelineEntry.insert(insert),
      AssistantTimelineEntry.text('后半段输出。'),
    ];

void main() {
  testWidgets('连续输出复用已插入的代理卡片，同位置的新内容仍更新', (tester) async {
    final inserts = [
      for (int i = 0; i < 24; i++)
        AssistantTimelineEntry.insert(_agentNotice('结论 $i', createdMs: i + 1)),
    ];
    final stream = ValueNotifier(const AssistantStreamSnapshot());
    addTearDown(stream.dispose);
    int builds = 0;
    void publish(int i) {
      stream.value = AssistantStreamSnapshot(
        entries: [...inserts, AssistantTimelineEntry.text('持续生成 $i')],
      );
    }

    publish(0);
    await tester.pumpWidget(
      _host(
        AssistantStreamingBubble(
          snapshot: stream,
          insertBuilder: (message) {
            builds++;
            return AssistantAgentNoticeBubble(message: message);
          },
        ),
      ),
    );
    for (int i = 1; i <= 12; i++) {
      publish(i);
      await tester.pump(const Duration(milliseconds: 33));
    }
    expect(builds, inserts.length);
    inserts[3] = AssistantTimelineEntry.insert(
      _agentNotice('补充结论', createdMs: 4),
    );
    publish(13);
    await tester.pump();
    expect(builds, inserts.length + 1);
    expect(find.text('补充结论'), findsOneWidget);
  });

  testWidgets('运行中到达的代理消息落在前后两段输出之间，不堆到末尾', (WidgetTester tester) async {
    final AssistantMessage notice = _agentNotice('子代理回报：改动已完成。');
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: _timelineWithInsert(notice),
          running: true,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('代理消息 · 来自 sub-a'), findsOneWidget);
    final double beforeY = tester.getTopLeft(find.text('前半段输出。')).dy;
    final double noticeY = tester.getTopLeft(find.text('代理消息 · 来自 sub-a')).dy;
    final double afterY = tester.getTopLeft(find.text('后半段输出。')).dy;
    expect(beforeY, lessThan(noticeY), reason: '代理消息必须排在已生成的前半段输出之后');
    expect(noticeY, lessThan(afterY), reason: '代理消息必须排在后半段输出之前，而不是堆到末尾');
  });

  testWidgets('运行中到达的提问回答落在提问发生的位置', (WidgetTester tester) async {
    final AssistantMessage answer = _questionAnswer('回答：用方案二。');
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: _timelineWithInsert(answer),
          running: true,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('回答提问'), findsOneWidget);
    final double beforeY = tester.getTopLeft(find.text('前半段输出。')).dy;
    final double answerY = tester.getTopLeft(find.text('回答提问')).dy;
    final double afterY = tester.getTopLeft(find.text('后半段输出。')).dy;
    expect(beforeY, lessThan(answerY));
    expect(answerY, lessThan(afterY), reason: '提问回答不得被推到本轮输出之后');
  });

  testWidgets('后台终端通知走紧凑事件行，同样落在到达时刻的位置', (WidgetTester tester) async {
    final AssistantMessage notice = AssistantMessage(
      role: AssistantRole.user,
      content: '命令执行完毕，退出码 0。',
      isAgentNotice: true,
      agentName: '后台终端',
      createdMs: 50,
    );
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: _timelineWithInsert(notice),
          running: true,
          // 后台终端通知由宿主派发成紧凑事件行，与历史条目同一份排版。
          insertBuilder: (AssistantMessage message) =>
              AssistantTerminalNoticeLine(message: message),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('后台终端'), findsOneWidget);
    final double beforeY = tester.getTopLeft(find.text('前半段输出。')).dy;
    final double noticeY = tester.getTopLeft(find.text('后台终端')).dy;
    final double afterY = tester.getTopLeft(find.text('后半段输出。')).dy;
    expect(beforeY, lessThan(noticeY));
    expect(noticeY, lessThan(afterY));
  });

  test('插入消息收束分析块：前后两段思考不会并成一块', () {
    final List<AssistantTimelineBlock> blocks = groupAssistantTimeline(
      <AssistantTimelineEntry>[
        AssistantTimelineEntry.thinking('第一段分析。'),
        AssistantTimelineEntry.insert(_agentNotice('中间插进一条代理消息。')),
        AssistantTimelineEntry.thinking('第二段分析。'),
      ],
    );
    expect(blocks.length, 3);
    expect(blocks[0].isAnalysis, isTrue);
    expect(blocks[1].isInsert, isTrue);
    expect(blocks[2].isAnalysis, isTrue);
  });

  test('密集增量在快照、工具、替换与清空边界保序，旧快照保持不变', () {
    final timeline = AssistantTimelineAccumulator();
    for (int i = 0; i < 1000; i++) {
      timeline.appendThinking('思考');
    }
    final before = timeline.snapshot();
    timeline
      ..appendThinking('继续')
      ..appendText('正')
      ..appendText('文')
      ..startTool('read')
      ..appendThinking('新')
      ..appendThinking('分析');
    expect(before.entries.single.reasoning, '思考' * 1000);
    final entries = timeline.entries;
    expect(entries[0].reasoning, '${'思考' * 1000}继续');
    expect(entries[1].text, '正文');
    expect(entries[2].isTool, isTrue);
    expect(entries[3].reasoning, '新分析');
    timeline
      ..appendThinking('保留')
      ..replaceText('替换')
      ..appendText('内容');
    expect(timeline.snapshot().entries[1].reasoning, '新分析保留');
    expect(timeline.entries.last.text, '替换内容');
    timeline
      ..appendText('待清空')
      ..clear()
      ..appendText('下一轮');
    expect(timeline.entries.single.text, '下一轮');
  });

  test('聚合器按到达顺序插入，且同一条消息重复到达只保留一份', () {
    final AssistantTimelineAccumulator timeline =
        AssistantTimelineAccumulator();
    timeline.appendText('前半段输出。');
    final AssistantMessage notice = _agentNotice('子代理回报：改动已完成。');
    timeline.recordInsert(notice);
    timeline.appendText('后半段输出。');
    // 恢复后重喂同一条消息：身份相同，不产生第二条。
    timeline.recordInsert(notice);

    final List<AssistantTimelineEntry> entries = timeline.entries;
    expect(entries.length, 3);
    expect(entries[0].text, '前半段输出。');
    expect(entries[1].isInsert, isTrue);
    expect(entries[2].text, '后半段输出。');
    expect(timeline.insertedIdentities, hasLength(1));
  });

  test('插入消息不会被正文整体替换清掉，也不会被正文增量并进上一段', () {
    final AssistantTimelineAccumulator timeline = AssistantTimelineAccumulator();
    timeline.appendThinking('先想一下。');
    timeline.recordInsert(_agentNotice('子代理回报：改动已完成。'));
    // 自动重试回退正文：思考与插入消息都必须保留。
    timeline.replaceText('回退后的正文。');
    // 插入消息后面到的正文另起一段，不覆盖插入条目。
    timeline.appendText('后续正文。');

    final List<AssistantTimelineEntry> entries = timeline.entries;
    expect(entries.where((AssistantTimelineEntry e) => e.isInsert), hasLength(1));
    expect(entries.first.isThinking, isTrue);
    expect(entries[1].isInsert, isTrue);
    // 回退后的正文与随后到达的正文是相邻同类片段，并入同一段。
    expect(entries[2].text, '回退后的正文。后续正文。');
  });

  test('历史里已由时间线画过的消息不再重复成条目', () {
    final AssistantMessage notice = _agentNotice('子代理回报：改动已完成。');
    final AssistantMessage question = _questionAnswer('回答：用方案二。');
    final List<AssistantMessage> history = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '原始问题',
        createdMs: 10,
      ),
      notice,
      question,
    ];
    final Set<String> inserted = <String>{
      assistantMessageIdentity(notice),
      assistantMessageIdentity(question),
    };
    final List<AssistantMessage> visible = assistantWithoutInsertedMessages(
      history,
      inserted,
    );
    expect(visible, hasLength(1));
    expect(visible.single.content, '原始问题');

    // 时间线清空（本轮结束）后不再抑制：历史重新接管这两条消息。
    expect(assistantWithoutInsertedMessages(history, const <String>{}), history);
  });

  test('工具卡扣减口径只有一处定义：历史里最近一条助手消息的工具标识', () {
    final List<AssistantMessage> history = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '旧回复',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(id: 'old', name: 'read', argumentsJson: '{}'),
        ],
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '新回复',
        toolCalls: <AssistantToolCall>[
          AssistantToolCall(id: 'new-1', name: 'read', argumentsJson: '{}'),
          AssistantToolCall(id: 'new-2', name: 'bash', argumentsJson: '{}'),
        ],
      ),
    ];
    expect(assistantCommittedToolIds(history), <String>{'new-1', 'new-2'});
    expect(assistantCommittedToolIds(const <AssistantMessage>[]), isEmpty);

    // 写进聚合器后，流尾不再重复画这些卡。
    final AssistantTimelineAccumulator timeline = AssistantTimelineAccumulator();
    timeline.upsertTool(
      const AssistantActivity(toolName: 'read', toolCallId: 'new-1'),
      running: false,
    );
    timeline.markCommittedTools(assistantCommittedToolIds(history));
    expect(timeline.snapshot().entries, isEmpty);
  });

  test('运行托管：运行中投递的代理消息插在当前时刻，结束后的投递不再插入', () async {
    // 一轮永远不结束的运行：starter 挂住，便于在运行中投递消息。
    final Completer<void> release = Completer<void>();
    final AssistantTurnRunner runner = AssistantTurnRunner(
      spaceId: 's1',
      conversationId: 'c1',
      model: 'test',
      cancellation: AssistantRunCancellation(),
      starter: () async* {
        yield const ChatChunk(text: '前半段输出。');
        await release.future;
        yield const ChatChunk(text: '后半段输出。');
      },
    );
    addTearDown(() {
      if (!release.isCompleted) release.complete();
    });
    runner.start();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    runner.recordInsertedMessage(_agentNotice('子代理回报：改动已完成。'));
    final List<AssistantTimelineEntry> live = runner.stream.value.entries;
    expect(live, hasLength(2));
    expect(live.first.text, '前半段输出。');
    expect(live.last.isInsert, isTrue, reason: '运行中的代理消息应插在当前时刻');

    // 本轮结束：时间线不再接受新插入，历史已经接手这些消息。
    release.complete();
    await runner.done;
    runner.recordInsertedMessage(_agentNotice('迟到的通知。', createdMs: 99));
    expect(
      runner.insertedIdentities,
      hasLength(1),
      reason: '运行结束后到达的消息由历史渲染，不再插进流式时间线',
    );
  });

  testWidgets('运行中插入的消息只出现一次：历史副本被抑制', (WidgetTester tester) async {
    final AssistantMessage notice = _agentNotice('子代理回报：改动已完成。');
    final ValueNotifier<AssistantStreamSnapshot> stream =
        ValueNotifier<AssistantStreamSnapshot>(
          AssistantStreamSnapshot(
            entries: <AssistantTimelineEntry>[
              AssistantTimelineEntry.text('前半段输出。'),
              AssistantTimelineEntry.insert(notice),
            ],
          ),
        );
    addTearDown(stream.dispose);

    final List<AssistantMessage> messages = <AssistantMessage>[
      const AssistantMessage(
        role: AssistantRole.user,
        content: '原始问题',
        createdMs: 10,
      ),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '前半段输出。',
        model: 'test',
        createdMs: 20,
      ),
      notice,
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        model: 'test',
        createdMs: 0,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantTranscriptView(
            scroll: AssistantConversationScroll(),
            messages: messages,
            stream: stream,
            sending: true,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('代理消息 · 来自 sub-a'),
      findsOneWidget,
      reason: '运行中到达的代理消息只画一次，历史副本不得重复',
    );
    expect(
      find.byType(AssistantAgentNoticeBubble),
      findsOneWidget,
      reason: '同一条代理消息不能同时出现在历史条目与流式时间线里',
    );
  });
}
