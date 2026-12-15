import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

AssistantStreamSnapshot _snapshot(String headText, String tailText) =>
    AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        AssistantTimelineEntry.text(headText),
        AssistantTimelineEntry.tool(
          const AssistantActivity(toolName: 'bash', toolCallId: 'c1'),
        ),
        AssistantTimelineEntry.text(tailText),
      ],
      status: '正在生成…',
    );

Widget _page(ValueNotifier<AssistantStreamSnapshot> snapshot) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: SingleChildScrollView(
      child: SizedBox(
        width: 640,
        child: AssistantStreamingBubble(snapshot: snapshot),
      ),
    ),
  ),
);

/// 流式气泡里有运行计时器等周期刷新，不会真正静止：按帧推进而不是等静止。
Future<void> _settle(WidgetTester tester) async {
  for (int i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 40));
  }
}

void main() {
  testWidgets('按住正在写的那一块时只冻结它，其余块照常追最新', (
    WidgetTester tester,
  ) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          _snapshot('开头正文一', '尾一'),
        );
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(_page(snapshot));
    await _settle(tester);

    final Rect body = tester.getRect(find.text('尾一'));
    final TestGesture gesture = await tester.startGesture(
      Offset(body.left + 4, body.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();

    snapshot.value = _snapshot('开头正文二', '尾二');
    await _settle(tester);

    expect(
      find.text('尾一'),
      findsOneWidget,
      reason: '按住期间正在写的那一块停在按下时的内容，选区不会被文字顶跑',
    );
    expect(
      find.text('尾二'),
      findsNothing,
      reason: '末端块冻结时不应直接换成新内容',
    );
    expect(
      find.text('开头正文二'),
      findsOneWidget,
      reason: '只冻结末端块：前面的块照常更新',
    );

    await gesture.up();
    await _settle(tester);

    snapshot.value = _snapshot('开头正文三', '尾三');
    await _settle(tester);
    expect(
      find.text('尾三'),
      findsOneWidget,
      reason: '松手后追平最新内容，冻结期间的增量一次性出现',
    );
  });

  testWidgets('冻结期间后面又到了新块，被冻结的那一块仍停在按下时的内容', (
    WidgetTester tester,
  ) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          _snapshot('开头正文一', '尾一'),
        );
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(_page(snapshot));
    await _settle(tester);

    final Rect tail = tester.getRect(find.text('尾一'));
    final TestGesture gesture = await tester.startGesture(
      Offset(tail.left + 4, tail.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();

    // 冻结期间又追了一段正文：分组后尾块内容变了，后面还会多出新块。
    snapshot.value = AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        AssistantTimelineEntry.text('开头正文二'),
        AssistantTimelineEntry.tool(
          const AssistantActivity(toolName: 'bash', toolCallId: 'c1'),
        ),
        AssistantTimelineEntry.text('尾二'),
        AssistantTimelineEntry.text('新到的一段'),
      ],
      status: '正在生成…',
    );
    await _settle(tester);

    expect(
      find.text('尾一'),
      findsOneWidget,
      reason: '冻结按块身份匹配：即便它已经不是最后一块，也仍停在按下时的内容',
    );
    expect(find.text('尾二'), findsNothing);
    expect(find.text('开头正文二'), findsOneWidget, reason: '前面的块照常更新');

    await gesture.up();
    await _settle(tester);
  });

  testWidgets('不按在末端块里时整条都在更新', (WidgetTester tester) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          _snapshot('开头正文一', '尾一'),
        );
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(_page(snapshot));
    await _settle(tester);

    // 按在前面的正文块上：不该冻结末端块。
    final Rect head = tester.getRect(find.text('开头正文一'));
    final TestGesture gesture = await tester.startGesture(
      Offset(head.left + 4, head.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();

    snapshot.value = _snapshot('开头正文二', '尾二');
    await _settle(tester);

    expect(
      find.text('尾二'),
      findsOneWidget,
      reason: '没按在末端块里，末端块照常更新',
    );
    await gesture.up();
    await _settle(tester);
  });

  testWidgets('上一次拖选没收到抬起，下一次按下就解冻', (WidgetTester tester) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          _snapshot('开头正文一', '尾一'),
        );
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(_page(snapshot));
    await _settle(tester);

    final Rect tail = tester.getRect(find.text('尾一'));
    // 按下但一直不抬起：模拟指针在窗口外松手，up 事件丢失。
    final TestGesture gesture = await tester.startGesture(
      Offset(tail.left + 4, tail.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    snapshot.value = _snapshot('开头正文二', '尾二');
    await _settle(tester);
    expect(find.text('尾一'), findsOneWidget, reason: '前提：末端块已冻结');

    // 下一次按下（一次普通点击）要把上一轮残留的冻结解掉。
    await tester.tapAt(Offset(tail.left + 4, tail.center.dy));
    await _settle(tester);
    snapshot.value = _snapshot('开头正文三', '尾三');
    await _settle(tester);

    expect(
      find.text('尾三'),
      findsOneWidget,
      reason: '新的一次按下应当解除残留冻结，末端块继续追平',
    );
    await gesture.up();
    await _settle(tester);
  });

  testWidgets('流式气泡不再显示「流式更新已暂停」', (WidgetTester tester) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          _snapshot('开头正文一', '尾一'),
        );
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(_page(snapshot));
    await _settle(tester);

    expect(find.textContaining('流式更新已暂停'), findsNothing);
    expect(find.text('正在生成…'), findsOneWidget);
  });
}
