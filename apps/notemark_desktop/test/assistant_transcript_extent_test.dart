import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_conversation_list.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript_view.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 消息区总高：实测台账必须真正喂到列表，滚动中总高不随滚动位置抖动。
///
/// 滚动条拇指长度由「内容总高」直接决定。惰性列表自己只能按已构建子项均值
/// 外推，滚动时会不断变化；因此宿主用实测台账给出稳定总高。这条链路上有两处
/// 容易静默失效：台账键与列表条目键不同源（查不到值、总高恒为 0），以及测量
/// 完成后不重建（总高停在首次构建的空台账值）。两者都不会报错，只会表现为
/// 「滚动时滚动条长度一直变」，所以必须由测试兜住。
void main() {
  List<AssistantMessage> transcript(int turns) {
    final List<AssistantMessage> messages = <AssistantMessage>[];
    for (int i = 0; i < turns; i++) {
      messages.add(
        AssistantMessage(
          role: AssistantRole.user,
          content: '问题 $i',
          createdMs: 1000 + i * 10,
        ),
      );
      messages.add(
        AssistantMessage(
          role: AssistantRole.assistant,
          content: '回答 $i：${'较长的解释文字。' * (2 + i % 9)}',
          createdMs: 1001 + i * 10,
        ),
      );
    }
    return messages;
  }

  Future<AssistantConversationScroll> pumpTranscript(
    WidgetTester tester, {
    int turns = 150,
    String epoch = 'probe',
  }) async {
    await tester.binding.setSurfaceSize(const Size(1100, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final AssistantConversationScroll scroll = AssistantConversationScroll();
    addTearDown(scroll.dispose);
    scroll.attach();
    final ValueNotifier<AssistantStreamSnapshot> stream =
        ValueNotifier<AssistantStreamSnapshot>(const AssistantStreamSnapshot());
    addTearDown(stream.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: AssistantTranscriptView(
              scroll: scroll,
              messages: transcript(turns),
              stream: stream,
              epoch: epoch,
              memoryKey: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return scroll;
  }

  testWidgets('长会话测量和外层重建时复用历史，新内容和页脚分别更新', (WidgetTester tester) async {
    final scroll = AssistantConversationScroll()..attach();
    final stream = ValueNotifier<AssistantStreamSnapshot>(
      const AssistantStreamSnapshot(),
    );
    addTearDown(scroll.dispose);
    addTearDown(stream.dispose);
    final messages = transcript(150);
    int labels = 0;
    String label(AssistantMessage message) {
      labels++;
      return '';
    }

    Future<void> show(List<AssistantMessage> history, String footer) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: AssistantTranscriptView(
              scroll: scroll,
              stream: stream,
              messages: history,
              userLabelBuilder: label,
              footer: Text(footer),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(messages, '运行中');
    await show(messages, '完成');
    expect(labels, 150);
    final Finder list = find.byType(AssistantConversationList);
    expect(
      tester.widget<AssistantConversationList>(list).items,
      hasLength(301),
    );
    final updated = List<AssistantMessage>.of(messages);
    updated.first = const AssistantMessage(
      role: AssistantRole.user,
      content: '更新后的问题',
    );
    await show(updated, '已更新');
    scroll.controller.jumpTo(0);
    for (int frame = 0; frame < 80 && scroll.dynamicExtent == 0; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final question = tester.widget<AssistantUserMessageBubble>(
      find.byType(AssistantUserMessageBubble).first,
    );
    expect(question.message.content, '更新后的问题');
    expect(
      tester.widget<AssistantConversationList>(list).items,
      hasLength(301),
    );
  });

  testWidgets('实测台账喂到列表总高，滚动中保持稳定', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    scroll.controller.jumpTo(0);
    await tester.pumpAndSettle();

    final List<double> extents = <double>[];
    // 估算总高：已测条目按实测值、其余按本批冻结的基线。它必须与滚动位置无关，
    // 否则滚动区总高会随「滚到哪」一起变化，滚动条拇指跟着一直变短。
    final Set<double> estimates = <double>{};
    for (int step = 0; step < 16; step++) {
      final double max = scroll.controller.position.maxScrollExtent;
      extents.add(max);
      estimates.add(scroll.extents.estimatedTotalFor(scroll.itemKeys));
      scroll.controller.jumpTo((scroll.controller.offset + 600).clamp(0, max));
      await tester.pumpAndSettle();
    }
    expect(estimates, hasLength(1), reason: '估算总高必须与滚动位置无关，实测区间 $estimates');

    // 台账已覆盖大部分可见区条目：总高应远大于「只有首屏条目」的量级。
    expect(
      scroll.extents.totalFor(scroll.itemKeys),
      greaterThan(10000),
      reason: '台账必须真的被读取，否则 totalFor 恒为 0',
    );
    // 滚动中总高的变化只来自未测条目被精确化，幅度应很小。
    final double spread =
        extents.reduce((double a, double b) => a > b ? a : b) -
        extents.reduce((double a, double b) => a < b ? a : b);
    expect(spread, lessThan(400), reason: '滚动中总高应基本不变，实测区间 $extents');
  });

  testWidgets('台账键与列表条目键同源，每条都能查到实测高度', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    await tester.pumpAndSettle();

    final List<String> keys = scroll.itemKeys;
    expect(keys, isNotEmpty);
    final int measured = keys
        .where((String key) => scroll.extents.extentOf(key) != null)
        .length;
    // 首屏可见的条目都已上报过高度；若键不同源则一条都查不到。
    expect(measured, greaterThan(0), reason: '台账写入键与列表条目键必须一致，当前查不到任何实测值');
    expect(measured, lessThanOrEqualTo(keys.length), reason: '实测条目数不能超过条目总数');
  });

  testWidgets('估算偏低时滚到底没有假留白，最后一条完整可见', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    scroll.controller.jumpTo(0);
    await tester.pumpAndSettle();

    // 一直滚到底：真实布局兜底把滚动范围补齐到内容真正的高度。
    final ScrollPosition position = scroll.controller.position;
    for (int round = 0; round < 400; round++) {
      if (position.extentAfter <= 1) break;
      scroll.controller.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
    expect(position.extentAfter, lessThanOrEqualTo(1), reason: '必须真的能滚到内容底部');

    // 最后一条回复完整落在视口内：底部不能多出一段滚不到内容的留白。
    final Rect last = tester.getRect(find.textContaining('回答 149：').first);
    final Rect list = tester.getRect(
      find.byKey(const ValueKey<String>('assistant-message-list')),
    );
    expect(last.bottom, lessThanOrEqualTo(list.bottom));
    expect(
      list.bottom - last.bottom,
      lessThan(160),
      reason: '滚到底时最后一条下方只能是列表内边距，不能有滚不到的假留白',
    );
  });

  testWidgets('滚动中新条目被实测不再整页重建', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    scroll.controller.jumpTo(0);
    await tester.pumpAndSettle();

    final list = find.byType(AssistantConversationList);
    final before = tester.widget<AssistantConversationList>(list);
    for (int step = 0; step < 12; step++) {
      final double max = scroll.controller.position.maxScrollExtent;
      scroll.controller.jumpTo((scroll.controller.offset + 600).clamp(0, max));
      await tester.pumpAndSettle();
    }
    expect(tester.widget<AssistantConversationList>(list), same(before));
  });

  testWidgets('流式尾部高度计入滚动范围，运行结束后清除动态槽位', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = AssistantConversationScroll()
      ..attach();
    final ValueNotifier<AssistantStreamSnapshot> stream =
        ValueNotifier<AssistantStreamSnapshot>(const AssistantStreamSnapshot());
    addTearDown(scroll.dispose);
    addTearDown(stream.dispose);

    final List<AssistantMessage> history = <AssistantMessage>[
      ...transcript(120),
      const AssistantMessage(
        role: AssistantRole.assistant,
        content: '',
        createdMs: 9999,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: AssistantTranscriptView(
              scroll: scroll,
              messages: history,
              stream: stream,
              sending: true,
              streamSignature: 'stream:subagent-1',
            ),
          ),
        ),
      ),
    );
    for (int frame = 0; frame < 80 && scroll.dynamicExtent == 0; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final double initialDynamicExtent = scroll.dynamicExtent;
    final double initialMaxScrollExtent =
        scroll.controller.position.maxScrollExtent;
    expect(initialDynamicExtent, greaterThan(0));

    stream.value = AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        AssistantTimelineEntry.text('子代理正在输出。' * 180),
      ],
      status: '正在生成…',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));

    expect(
      scroll.dynamicExtent,
      greaterThan(initialDynamicExtent),
      reason: '流式气泡增长后必须更新动态高度槽位',
    );
    expect(
      scroll.controller.position.maxScrollExtent,
      greaterThan(initialMaxScrollExtent),
      reason: '流式 subagent 内容必须提前计入滚动范围',
    );

    final List<AssistantMessage> finishedHistory = transcript(120);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: AssistantTranscriptView(
              scroll: scroll,
              messages: finishedHistory,
              stream: stream,
              sending: false,
              streamSignature: 'stream:subagent-2',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(scroll.dynamicExtent, 0);
  });

  testWidgets('大量代理卡片离开缓存区后仍计入完整滚动范围', (tester) async {
    final scroll = AssistantConversationScroll()..attach();
    final stream = ValueNotifier(const AssistantStreamSnapshot());
    addTearDown(scroll.dispose);
    addTearDown(stream.dispose);
    final messages = [
      ...transcript(36),
      for (int i = 0; i < 36; i++)
        AssistantMessage(
          role: AssistantRole.system,
          isAgentNotice: true,
          agentName: 'focus-chain',
          content: '第 $i 条报告。\n' * 12,
          createdMs: 2000 + i,
        ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantTranscriptView(
            scroll: scroll,
            stream: stream,
            messages: messages,
            memoryKey: 'mixed-extent',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = scroll.controller.position;
    final bottom = position.maxScrollExtent;
    expect(position.extentAfter, lessThanOrEqualTo(1));
    scroll.controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(position.maxScrollExtent, closeTo(bottom, 1));
    scroll.controller.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(position.extentAfter, lessThanOrEqualTo(1));
    expect(
      tester
          .widgetList<AssistantAgentNoticeBubble>(
            find.byType(AssistantAgentNoticeBubble),
          )
          .last
          .message
          .createdMs,
      2035,
    );
  });

  testWidgets('上翻后收到代理卡片，滚动范围同步增长且阅读位置不变', (tester) async {
    final scroll = AssistantConversationScroll()..attach();
    final stream = ValueNotifier(const AssistantStreamSnapshot());
    addTearDown(scroll.dispose);
    addTearDown(stream.dispose);
    int labels = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantTranscriptView(
            scroll: scroll,
            stream: stream,
            sending: true,
            userLabelBuilder: (_) {
              labels++;
              return '';
            },
            messages: assistantRenderMessages(transcript(44), sending: true),
            memoryKey: 'live-extent',
          ),
        ),
      ),
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 32));
    }
    final position = scroll.controller.position;
    scroll.controller.jumpTo(140);
    await tester.pump();
    final before = position.maxScrollExtent;
    final tail = scroll.dynamicExtent;
    stream.value = AssistantStreamSnapshot(
      entries: [
        for (int i = 0; i < 6; i++)
          AssistantTimelineEntry.insert(
            AssistantMessage(
              role: AssistantRole.system,
              isAgentNotice: true,
              agentName: 'member-$i',
              content: '结论 $i\n' * 10,
              createdMs: 3000 + i,
            ),
          ),
      ],
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(position.pixels, closeTo(140, 1));
    expect(scroll.dynamicExtent - tail, greaterThan(1000));
    expect(
      position.maxScrollExtent - before,
      closeTo(scroll.dynamicExtent - tail, 1),
    );
    expect(labels, 44);
  });

  testWidgets('换一屏内容时丢弃旧实测高度', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    final double before = scroll.extents.totalFor(scroll.itemKeys);
    expect(before, greaterThan(0));

    // 换屏：条目键可能跨屏复用，残留高度会把这一屏的总高算错。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: AssistantTranscriptView(
              scroll: scroll,
              messages: transcript(3),
              stream: ValueNotifier<AssistantStreamSnapshot>(
                const AssistantStreamSnapshot(),
              ),
              epoch: 'another',
              memoryKey: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 新屏的条目数远少于旧屏：总高必须按新屏重算，不能带上旧屏的残留。
    final double after = scroll.extents.totalFor(scroll.itemKeys);
    expect(after, lessThan(before / 4), reason: '换屏后总高应按新条目重算，旧实测值不得残留');
  });

  testWidgets('同一会话内条目整批替换时丢弃旧基线', (WidgetTester tester) async {
    final AssistantConversationScroll scroll = await pumpTranscript(tester);
    expect(
      scroll.extents.baselineExtent,
      isNotNull,
      reason: '前提：长会话已累积足够实测，基线已冻结',
    );
    final double before = scroll.extents.totalFor(scroll.itemKeys);
    expect(before, greaterThan(0));

    // 内容被整段替换成另一批条目（键完全没有交集）：旧基线不再代表这一屏。
    final double total = scroll.commitItems(<String>['x1', 'x2', 'x3']);
    expect(scroll.extents.baselineExtent, isNull, reason: '换批后旧基线必须丢弃');
    expect(total, lessThan(before / 10), reason: '总高要按新批次重算，不能沿用旧条目的高度补齐');
  });
}
