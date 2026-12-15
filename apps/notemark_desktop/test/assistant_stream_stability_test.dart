import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

Widget _host(Widget child) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: child),
);

/// 展开分析块：点折叠头并跨过展开缓冲。
Future<void> _expandBlock(WidgetTester tester) async {
  await tester.tap(
    find
        .descendant(
          of: find.byType(AssistantAnalysisBlock),
          matching: find.byType(InkWell),
        )
        .first,
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump(const Duration(milliseconds: 320));
}

Future<String?> _copyAll(WidgetTester tester) async {
  String? copied;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  final area = tester.state<SelectionAreaState>(find.byType(SelectionArea));
  area.selectableRegion.selectAll(SelectionChangedCause.keyboard);
  await tester.pump();
  area.selectableRegion.contextMenuButtonItems
      .firstWhere((item) => item.type == ContextMenuButtonType.copy)
      .onPressed!();
  await tester.pump();
  return copied;
}

void main() {
  testWidgets('流式尾部增长时复用前面已结束的分析块，同长度替换仍更新', (WidgetTester tester) async {
    const first = AssistantTimelineEntry.thinking('历史分析');
    AssistantStreamSnapshot frame(String body, String tail) =>
        AssistantStreamSnapshot(
          entries: <AssistantTimelineEntry>[
            first,
            AssistantTimelineEntry.text(body),
            AssistantTimelineEntry.thinking(tail),
          ],
        );
    final snapshot = ValueNotifier<AssistantStreamSnapshot>(frame('原文', '当前'));
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(
      _host(AssistantStreamingBubble(snapshot: snapshot)),
    );
    await tester.pump();
    final Finder header = find.text('已思考').first;
    final Widget title = tester.widget(header);
    snapshot.value = frame('改文', '当前分析');
    await tester.pump();
    expect(tester.widget(header), same(title));
    expect(find.text('改文'), findsOneWidget);
    expect(find.text('原文'), findsNothing);
  });

  testWidgets('长思考详情保留所有段落和换行，增量只更新末段', (WidgetTester tester) async {
    final String reasoning = '推理段落包含需要保留的内容。\n' * 900;
    AssistantStreamSnapshot frame(String text) => AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[AssistantTimelineEntry.thinking(text)],
    );
    final snapshot = ValueNotifier<AssistantStreamSnapshot>(frame(reasoning));
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(
      _host(AssistantStreamingBubble(snapshot: snapshot)),
    );
    await _expandBlock(tester);
    await tester.tap(find.textContaining('思考 · 推理段落'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder texts = find.descendant(
      of: find.byType(AssistantDetailScrollRegion),
      matching: find.byType(Text),
    );
    final Text first = tester.widget(texts.first);
    snapshot.value = frame('$reasoning追加');
    await tester.pump();
    expect(tester.widget(texts.first), same(first));
    expect(await _copyAll(tester), '$reasoning追加');
  });

  testWidgets('无换行长思考按显示行复用，换宽后复制不增加换行', (WidgetTester tester) async {
    final String reasoning = '单行内容📎混合文字和数字 123。' * 800;
    AssistantStreamSnapshot frame(String text) => AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[AssistantTimelineEntry.thinking(text)],
    );
    final snapshot = ValueNotifier<AssistantStreamSnapshot>(frame(reasoning));
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(
      _host(AssistantStreamingBubble(snapshot: snapshot)),
    );
    await _expandBlock(tester);
    await tester.tap(find.textContaining('思考 · 单行内容'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 300));
    final Finder texts = find.descendant(
      of: find.byType(AssistantDetailScrollRegion),
      matching: find.byType(Text),
    );
    final Text first = tester.widget(texts.first);
    snapshot.value = frame('$reasoning追加');
    await tester.pump();
    expect(tester.widget(texts.first), same(first));
    await tester.binding.setSurfaceSize(const Size(510, 650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    expect(await _copyAll(tester), '$reasoning追加');
    expect(tester.takeException(), isNull);
  });

  testWidgets('长分析流式追加和计时不重建已有步骤与前文', (WidgetTester tester) async {
    final List<AssistantTimelineEntry> history = <AssistantTimelineEntry>[
      const AssistantTimelineEntry.text('前文'),
      for (int i = 0; i < 120; i++) AssistantTimelineEntry.thinking('记录第 $i 步'),
    ];
    AssistantStreamSnapshot frame(int index) => AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        ...history,
        AssistantTimelineEntry.thinking('当前进度 $index'),
      ],
    );
    final snapshot = ValueNotifier<AssistantStreamSnapshot>(frame(0));
    addTearDown(snapshot.dispose);
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: AssistantStreamingBubble(snapshot: snapshot),
        ),
      ),
    );
    await _expandBlock(tester);
    final Finder first = find.textContaining('思考 · 记录第 0 步');
    final Widget firstRow = tester.widget(first);
    final Widget paragraph = tester.widget(find.text('前文'));
    for (int i = 1; i <= 4; i++) {
      snapshot.value = frame(i);
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(find.textContaining('思考 · 当前进度 4'), findsOneWidget);
    expect(tester.widget(first), same(firstRow));
    expect(tester.widget(find.text('前文')), same(paragraph));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget(first), same(firstRow));
    expect(find.text('深度求索中，用时 1秒…'), findsOneWidget);
  });

  testWidgets('短思考流式增长时不换块标识：展开的正文与内层状态保持', (WidgetTester tester) async {
    final ValueNotifier<List<AssistantTimelineEntry>> entries =
        ValueNotifier<List<AssistantTimelineEntry>>(<AssistantTimelineEntry>[
          AssistantTimelineEntry.thinking('短'),
        ]);
    addTearDown(entries.dispose);

    await tester.pumpWidget(
      _host(
        AssistantAnalysisExpansionHost(
          child: ValueListenableBuilder<List<AssistantTimelineEntry>>(
            valueListenable: entries,
            builder:
                (
                  BuildContext context,
                  List<AssistantTimelineEntry> value,
                  Widget? child,
                ) => AssistantTimelineView(entries: value),
          ),
        ),
      ),
    );
    await tester.pump();

    await _expandBlock(tester);
    await tester.tap(find.textContaining('思考 · 短'));
    await tester.pump();
    expect(find.text('短'), findsOneWidget, reason: '展开后应显示思考正文');

    // 流式追加：思考正文从 1 个字增长到 10 个字。块标识不得随正文变化，
    // 否则会话级展开记录换 key，正在看的正文会突然收起。
    entries.value = <AssistantTimelineEntry>[
      AssistantTimelineEntry.thinking('短句继续增长到十个字'),
    ];
    await tester.pump();
    expect(
      find.text('短句继续增长到十个字'),
      findsOneWidget,
      reason: '流式增长后展开的思考正文必须仍可见',
    );

    // 再追加一次，确认不是偶然。
    entries.value = <AssistantTimelineEntry>[
      AssistantTimelineEntry.thinking('短句继续增长到十个字，仍在继续'),
    ];
    await tester.pump();
    expect(find.text('短句继续增长到十个字，仍在继续'), findsOneWidget);
  });

  testWidgets('已完成段落的选区通知宿主，后续正文与状态行继续更新', (WidgetTester tester) async {
    final selectionChanges = <bool>[];
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          AssistantStreamSnapshot(
            entries: <AssistantTimelineEntry>[
              AssistantTimelineEntry.text('第一段正文内容，用于拖选。'),
              AssistantTimelineEntry.thinking('中间的思考内容。'),
            ],
            status: '正在生成…',
          ),
        );
    addTearDown(snapshot.dispose);

    await tester.pumpWidget(
      _host(
        AssistantStreamingBubble(
          snapshot: snapshot,
          onSelectionChanged: selectionChanges.add,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('第一段正文内容，用于拖选。'), findsOneWidget);

    // 拖选已完成的正文，末端仍在生成思考内容。
    final Finder body = find.text('第一段正文内容，用于拖选。');
    final Offset start = tester.getTopLeft(body);
    final Offset end = tester.getBottomRight(body);
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(80, 6));
    await tester.pump();
    await gesture.moveTo(end - const Offset(2, 6));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(selectionChanges, [true]);
    expect(find.text('正在生成…'), findsOneWidget);

    snapshot.value = AssistantStreamSnapshot(
      entries: <AssistantTimelineEntry>[
        AssistantTimelineEntry.text('第一段正文内容，用于拖选。'),
        AssistantTimelineEntry.thinking('中间的思考内容。'),
        AssistantTimelineEntry.text('新增的正文。'),
      ],
      status: '正在整理结果…',
    );
    await tester.pump();
    expect(find.text('第一段正文内容，用于拖选。'), findsOneWidget);
    expect(find.text('新增的正文。'), findsOneWidget);
    expect(find.text('正在整理结果…'), findsOneWidget);
    expect(selectionChanges, [true]);

    // 清空选区后，宿主可以恢复自动跟随。
    final SelectionAreaState area = tester.state<SelectionAreaState>(
      find.byType(SelectionArea),
    );
    area.selectableRegion.clearSelection();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(selectionChanges, [true, false]);
    expect(find.text('新增的正文。'), findsOneWidget);
  });
}
