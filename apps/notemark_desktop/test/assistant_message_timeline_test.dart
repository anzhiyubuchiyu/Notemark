import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/app/app_text_scale.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';
import 'package:notemark_desktop/features/assistant/assistant_transcript_view.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 对话消息区按真实发生顺序排列正文与分析块：正文先于其后的工具调用。
void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  double topOf(WidgetTester tester, Finder finder) =>
      tester.getTopLeft(finder).dy;

  testWidgets('终端发送在实时步骤和历史记录中都区分写入与命令结果', (tester) async {
    const reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '',
      createdMs: 1,
      toolCalls: [
        AssistantToolCall(
          id: 'send',
          name: 'terminal_send',
          argumentsJson: '{"sessionId":"cmd","text":"echo hi"}',
        ),
      ],
    );
    const sent = '{"ok":true,"input_sent":true,"command_status":"unknown"}';
    const label = '输入已发送 · 命令结果未确认';
    final history = messageTimelineEntries(reply, {'send': sent});
    expect(history.single.activity!.status, label);
    final denied = messageTimelineEntries(reply, {
      'send': '{"ok":false,"input_sent":false}',
    });
    expect(denied.single.activity!.status, '输入未发送');
    final live = AssistantTimelineEntry.tool(
      history.single.activity!.copyWith(
        status: commandToolStatus('工具完成：terminal_send', sent),
      ),
    );
    await tester.pumpWidget(
      host(AssistantTimelineView(entries: [live, ...history, ...denied])),
    );
    await tester.tap(find.text('已调用工具'));
    await tester.pumpAndSettle();
    expect(find.textContaining(label), findsNWidgets(2));
    expect(find.textContaining('输入未发送'), findsOneWidget);
  });

  testWidgets('终端批次默认折叠，展开后显示命令列表，点开命令查看详情', (tester) async {
    const reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '',
      createdMs: 1,
      toolCalls: [
        AssistantToolCall(id: 'batch', name: 'codemode', argumentsJson: '{}'),
      ],
    );
    const result = AssistantMessage(
      role: AssistantRole.tool,
      content: 'ok',
      toolCallId: 'batch',
      providerMetadata: {
        'terminalSteps': [
          {
            'parentToolCallId': 'batch',
            'toolCallId': 'batch/1',
            'toolName': 'terminal_send',
            'toolArguments': '{"sessionId":"s1","text":"echo one"}',
            'toolResult': '{"input_sent":true,"screen":"one"}',
            'toolStatus': '工具完成：terminal_send',
          },
          {
            'parentToolCallId': 'batch',
            'toolCallId': 'batch/2',
            'toolName': 'terminal_send',
            'toolArguments': '{"sessionId":"s1","text":"echo two"}',
            'toolResult': '{"input_sent":false,"error":"拒绝写入"}',
            'toolStatus': '工具完成：terminal_send',
          },
        ],
      },
    );
    final AssistantMessage projected = assistantMessagesWithTerminalSteps([
      reply,
      result,
    ]).first;
    final history = messageTimelineEntries(projected, {'batch': 'ok'});
    expect(history.map((e) => e.activity!.toolCallId), [
      'batch',
      'batch/1',
      'batch/2',
    ]);
    await tester.pumpWidget(host(AssistantTimelineView(entries: history)));
    await tester.pumpAndSettle();
    final batch = find.textContaining('终端批次 · 2');
    expect(batch, findsOneWidget);
    expect(find.textContaining('echo one'), findsNothing);
    expect(find.textContaining('输入已发送 · 命令结果未确认'), findsNothing);

    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(find.textContaining('echo one'), findsAtLeastNWidgets(1));
    expect(find.textContaining('echo two'), findsAtLeastNWidgets(1));
    expect(find.textContaining('输入已发送 · 命令结果未确认'), findsOneWidget);
    expect(find.textContaining('输入未发送'), findsOneWidget);
    expect(find.textContaining('拒绝写入'), findsNothing);

    await tester.tap(find.textContaining('#2 终端'));
    await tester.pumpAndSettle();
    expect(find.textContaining('拒绝写入'), findsOneWidget);

    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(find.textContaining('echo one'), findsNothing);
    await tester.tap(find.text('已调用工具'));
    await tester.pumpAndSettle();
    expect(batch, findsNothing);
  });

  testWidgets('连续追加 50 个分块不会在分析块内再套滚动视口', (tester) async {
    final entries = [
      for (int i = 1; i <= 50; i++)
        AssistantTimelineEntry.tool(
          AssistantActivity(
            toolCallId: 'batch/$i',
            toolName: 'terminal_send',
            parentToolCallId: 'batch',
            argumentsJson: '{"text":"part $i"}',
            status: '输入已发送 · 命令结果未确认',
            result: 'chunk $i ${'A' * 2500}',
          ),
        ),
    ];
    await tester.pumpWidget(host(AssistantTimelineView(entries: entries)));
    await tester.pumpAndSettle();
    final batch = find.textContaining('终端批次 · 50');
    expect(batch, findsOneWidget);
    expect(find.textContaining('chunk '), findsNothing);
    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(find.textContaining('part 50'), findsOneWidget);
    expect(find.textContaining('chunk '), findsNothing);
    expect(find.byType(ListView), findsNothing);
  });

  testWidgets('终端批次超过一页时只构建首批，加载更多分批展开', (tester) async {
    final entries = [
      for (int i = 1; i <= 120; i++)
        AssistantTimelineEntry.tool(
          AssistantActivity(
            toolCallId: 'batch/$i',
            toolName: 'terminal_send',
            parentToolCallId: 'batch',
            argumentsJson: '{"text":"item-${i.toString().padLeft(3, '0')}"}',
            status: '输入已发送 · 命令结果未确认',
            result: 'chunk $i',
          ),
        ),
    ];
    await tester.pumpWidget(host(AssistantTimelineView(entries: entries)));
    await tester.pumpAndSettle();
    final batch = find.textContaining('终端批次 · 120');
    expect(batch, findsOneWidget);

    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(find.textContaining('item-050'), findsOneWidget);
    expect(find.textContaining('item-051'), findsNothing);
    final firstMore = find.textContaining('加载更多 · 剩余 70 条');
    expect(firstMore, findsOneWidget);

    await tester.ensureVisible(firstMore);
    await tester.pumpAndSettle();
    await tester.tap(firstMore);
    await tester.pumpAndSettle();
    expect(find.textContaining('item-100'), findsOneWidget);
    expect(find.textContaining('item-101'), findsNothing);
    final secondMore = find.textContaining('加载更多 · 剩余 20 条');
    expect(secondMore, findsOneWidget);

    await tester.ensureVisible(secondMore);
    await tester.pumpAndSettle();
    await tester.tap(secondMore);
    await tester.pumpAndSettle();
    expect(find.textContaining('item-120'), findsOneWidget);
    expect(find.textContaining('加载更多'), findsNothing);

    // 收起后重新展开回到首批，避免保留全量行。
    await tester.ensureVisible(batch);
    await tester.pumpAndSettle();
    await tester.tap(batch);
    await tester.pumpAndSettle();
    await tester.tap(batch);
    await tester.pumpAndSettle();
    expect(find.textContaining('item-050'), findsOneWidget);
    expect(find.textContaining('item-051'), findsNothing);
    expect(find.textContaining('加载更多 · 剩余 70 条'), findsOneWidget);
  });

  testWidgets('已保存回复先显示正文，再显示本次响应的分析块', (WidgetTester tester) async {
    const AssistantMessage reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '先读取仓库状态，再决定下一步。',
      model: 'fixture',
      createdMs: 1,
      toolCalls: <AssistantToolCall>[
        AssistantToolCall(
          id: 'call-read',
          name: 'read',
          argumentsJson: '{"path":"a.txt"}',
        ),
      ],
    );
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: reply,
          toolResults: const <String, String>{'call-read': 'ok'},
        ),
      ),
    );
    await tester.pump();

    final Finder analysis = find.text('已搜索代码并读取文件');
    expect(analysis, findsOneWidget);
    final double text = topOf(tester, find.textContaining('先读取仓库状态，再决定下一步。'));
    final double header = topOf(tester, analysis);
    expect(text, lessThan(header), reason: '正文是该次响应先输出的内容，分析块应排在其后');
    // 历史消息的分析块默认折叠，展开后才显示紧凑步骤行。
    expect(find.textContaining('读取 · a.txt'), findsNothing);
    await tester.tap(analysis);
    await tester.pumpAndSettle();
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);
    expect(
      topOf(tester, find.textContaining('读取 · a.txt')),
      greaterThan(header),
    );
  });

  testWidgets('思考与工具在正文之后时生成新的分析块', (WidgetTester tester) async {
    const AssistantMessage reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '正文先给出结论。',
      reasoning: '先核对工具结果。',
      model: 'fixture',
      createdMs: 1,
      toolCalls: <AssistantToolCall>[
        AssistantToolCall(
          id: 'call-read',
          name: 'read',
          argumentsJson: '{"path":"a.txt"}',
        ),
      ],
    );
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: reply,
          toolResults: const <String, String>{'call-read': 'ok'},
        ),
      ),
    );
    await tester.pump();

    // 思考在正文之前、工具在正文之后：两个分析块夹着正文，折叠头各自概括。
    expect(find.text('已思考'), findsOneWidget);
    expect(find.text('已搜索代码并读取文件'), findsOneWidget);
    final double thinkingBlock = topOf(tester, find.text('已思考'));
    final double body = topOf(tester, find.textContaining('正文先给出结论。'));
    final double toolBlock = topOf(tester, find.text('已搜索代码并读取文件'));
    expect(thinkingBlock, lessThan(body));
    expect(body, lessThan(toolBlock));
  });

  testWidgets('同一轮连续的回复块只在第一块显示模型与时间', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const <Widget>[
            AssistantMessageView(
              message: AssistantMessage(
                role: AssistantRole.assistant,
                content: '第一条回复。',
                model: 'fixture',
                createdMs: 1,
              ),
              toolResults: <String, String>{},
            ),
            AssistantMessageView(
              message: AssistantMessage(
                role: AssistantRole.assistant,
                content: '第二条回复。',
                model: 'fixture',
                createdMs: 2,
              ),
              toolResults: <String, String>{},
              showMeta: false,
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('fixture'), findsOneWidget);
  });

  testWidgets('流式快照按条目顺序交错渲染正文片段与分析块', (WidgetTester tester) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          AssistantStreamSnapshot(
            entries: <AssistantTimelineEntry>[
              AssistantTimelineEntry.text('第一段说明。'),
              AssistantTimelineEntry.tool(
                AssistantActivity(
                  toolName: 'read',
                  toolCallId: 'call-read',
                  argumentsJson: '{"path":"a.txt"}',
                  result: 'ok',
                  status: '工具完成',
                ),
              ),
              AssistantTimelineEntry.text('第二段说明。'),
            ],
            status: '正在生成…',
          ),
        );
    addTearDown(snapshot.dispose);

    await tester.pumpWidget(host(AssistantStreamingBubble(snapshot: snapshot)));
    await tester.pump();

    // 流式期间分析块同样默认折叠；展开后正文与分析块按条目顺序交错。
    expect(find.textContaining('读取 · a.txt'), findsNothing);
    final double first = topOf(tester, find.textContaining('第一段说明。'));
    await tester.tap(find.text('已搜索代码并读取文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pump(const Duration(milliseconds: 320));
    final double card = topOf(tester, find.textContaining('读取 · a.txt'));
    final double second = topOf(tester, find.textContaining('第二段说明。'));
    expect(first, lessThan(card));
    expect(card, lessThan(second));
  });

  testWidgets('流式中思考排在其后的工具调用之前', (WidgetTester tester) async {
    final ValueNotifier<AssistantStreamSnapshot> snapshot =
        ValueNotifier<AssistantStreamSnapshot>(
          AssistantStreamSnapshot(
            entries: <AssistantTimelineEntry>[
              AssistantTimelineEntry.thinking('先确认文件位置，再读取内容。'),
              AssistantTimelineEntry.tool(
                AssistantActivity(
                  toolName: 'read',
                  toolCallId: 'call-read',
                  argumentsJson: '{"path":"a.txt"}',
                  status: '正在调用工具 read',
                ),
                running: true,
              ),
            ],
            status: '正在调用 read',
          ),
        );
    addTearDown(snapshot.dispose);

    await tester.pumpWidget(host(AssistantStreamingBubble(snapshot: snapshot)));
    await tester.pump();

    // 运行中的分析块默认折叠：折叠头概括动作，展开后末尾显示本地用时。
    expect(find.text('已搜索代码并读取文件'), findsOneWidget);
    expect(find.textContaining('思考 · 先确认文件位置，再读取内容。'), findsNothing);
    await tester.tap(find.text('已搜索代码并读取文件'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已用 0 秒'), findsOneWidget);
    final double thinking = topOf(
      tester,
      find.textContaining('思考 · 先确认文件位置，再读取内容。'),
    );
    final double tool = topOf(tester, find.textContaining('读取 · a.txt'));
    expect(thinking, lessThan(tool), reason: '思考发生在工具调用之前');
  });

  testWidgets('消息正文使用正文字号，正文树内复位文字缩放', (WidgetTester tester) async {
    const AssistantMessage reply = AssistantMessage(
      role: AssistantRole.assistant,
      content: '这是一段正文。',
      model: 'fixture',
      createdMs: 1,
    );
    await tester.pumpWidget(
      host(
        AppBodyFontSize(
          bodyFontSize: 20,
          child: AssistantMessageView(
            message: reply,
            toolResults: const <String, String>{},
          ),
        ),
      ),
    );
    await tester.pump();

    final Finder markdown = find.byType(NotemarkMarkdownView);
    expect(markdown, findsOneWidget);
    final NotemarkMarkdownView view = tester.widget<NotemarkMarkdownView>(
      markdown,
    );
    expect(view.baseStyle?.fontSize, 20, reason: '消息正文像素字号取「正文字体大小」');
    expect(
      MediaQuery.textScalerOf(tester.element(markdown)),
      TextScaler.noScaling,
      reason: '消息正文不受非正文字号二次放大',
    );
  });
}
