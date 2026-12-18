import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

AssistantTimelineEntry _thinking(String text) =>
    AssistantTimelineEntry.thinking(text);

AssistantTimelineEntry _tool({
  String id = 'call-read',
  String name = 'read',
  String argumentsJson = '{"path":"a.txt"}',
  String result = '',
  String status = '工具完成',
  bool running = false,
}) => AssistantTimelineEntry.tool(
  AssistantActivity(
    toolName: name,
    toolCallId: id,
    argumentsJson: argumentsJson,
    result: result,
    status: status,
  ),
  running: running,
);

Widget _host(Widget child) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

/// 分析块内的步骤行：28px 的紧凑单行。
Finder _stepRows() => find.descendant(
  of: find.byType(AssistantAnalysisBlock),
  matching: find.byWidgetPredicate(
    (Widget widget) =>
        widget is SizedBox &&
        widget.height == AppControlHeight.small &&
        widget.width == null,
  ),
);

/// 点开或收起分析块的折叠头：折叠头是块内最外层的 InkWell。
///
/// 展开过渡未结束时步骤行高度仍为 0，点不中行内目标，因此点完推进一帧
/// 过渡时长再交回用例。
Future<void> _toggleBlock(WidgetTester tester) async {
  await tester.tap(
    find
        .descendant(
          of: find.byType(AssistantAnalysisBlock),
          matching: find.byType(InkWell),
        )
        .first,
  );
  await tester.pump();
  // 展开前有 kAssistantExpandBuffer 的起播延迟，动画由延迟结束后的 Timer 驱动，
  // 单帧大跨度不足以推进动画，因此按「跨过延迟 → 走完动画」分两次推进。
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump(const Duration(milliseconds: 320));
}

/// 取文本所在步骤行的实际高度。
double _rowHeight(WidgetTester tester, Finder text) => tester
    .getSize(find.ancestor(of: text, matching: find.byType(SizedBox)).first)
    .height;

void main() {
  test('相邻的思考与工具合成一个分析块，正文收束当前块', () {
    final List<AssistantTimelineBlock> blocks =
        groupAssistantTimeline(<AssistantTimelineEntry>[
          _thinking('先看资料。'),
          _tool(),
          _thinking('再确认外部能力。'),
          AssistantTimelineEntry.text('正文结论。'),
          _thinking('正文之后的复盘。'),
        ]);

    expect(blocks.length, 3);
    expect(blocks[0].isAnalysis, isTrue);
    expect(blocks[0].steps.length, 3, reason: '思考、工具、思考属于同一个分析块');
    expect(blocks[1].isAnalysis, isFalse);
    expect(blocks[1].text, '正文结论。');
    expect(blocks[2].isAnalysis, isTrue);
    expect(blocks[2].steps.length, 1, reason: '正文之后的思考另起一个分析块');
  });

  test('只有思考与工具的消息整条就是一个分析块', () {
    final List<AssistantTimelineBlock> blocks = groupAssistantTimeline(
      <AssistantTimelineEntry>[_thinking('思考一。'), _tool(), _tool(id: 'b')],
    );
    expect(blocks.length, 1);
    expect(blocks.single.isAnalysis, isTrue);
    expect(blocks.single.steps.length, 3);
  });

  test('折叠头文案按块内动作拼合成概括性短语', () {
    String header(List<AssistantTimelineEntry> steps) =>
        assistantAnalysisHeaderText(steps);

    expect(header(<AssistantTimelineEntry>[_thinking('想一下。')]), '已思考');
    expect(header(<AssistantTimelineEntry>[_tool(name: 'read')]), '已搜索代码并读取文件');
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'grep', argumentsJson: '{"pattern":"Editor"}'),
      ]),
      '已搜索代码并读取文件',
    );
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'find', argumentsJson: '{"glob":"*.dart"}'),
      ]),
      '已搜索代码并读取文件',
    );
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'ls', argumentsJson: '{"path":"lib"}'),
      ]),
      '已搜索代码并读取文件',
    );
    expect(header(<AssistantTimelineEntry>[_tool(name: 'write')]), '已修改文件');
    expect(header(<AssistantTimelineEntry>[_tool(name: 'edit')]), '已修改文件');
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'bash', argumentsJson: '{"command":"flutter analyze"}'),
      ]),
      '已执行命令',
    );
    expect(
      header(<AssistantTimelineEntry>[_tool(name: 'powershell')]),
      '已执行命令',
    );

    // 混合动作按主要动作拼合，仍保持一行。
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'read'),
        _tool(id: 'call-edit', name: 'edit'),
      ]),
      '已搜索代码并修改文件',
    );
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'grep'),
        _tool(id: 'call-bash', name: 'bash'),
      ]),
      '已搜索代码并执行命令',
    );
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'write'),
        _tool(id: 'call-shell', name: 'powershell'),
      ]),
      '已修改文件并执行命令',
    );
    expect(
      header(<AssistantTimelineEntry>[
        _tool(name: 'read'),
        _tool(id: 'call-write', name: 'write'),
        _tool(id: 'call-bash', name: 'bash'),
      ]),
      '已搜索代码、修改文件并执行命令',
    );

    // 思考与工具混合时以工具动作为主。
    expect(
      header(<AssistantTimelineEntry>[_thinking('先看。'), _tool(name: 'read')]),
      '已搜索代码并读取文件',
    );
    // 未列入映射的工具按「调用工具」概括。
    expect(header(<AssistantTimelineEntry>[_tool(name: 'read_note')]), '已调用工具');
  });

  test('步骤行动作名按工具名映射中文，其它工具保留原名', () {
    const Map<String, String> expected = <String, String>{
      'read': '读取',
      'grep': '搜索文件内容',
      'find': '查找文件',
      'ls': '浏览目录',
      'bash': '执行命令',
      'powershell': '执行命令',
      'write': '写入文件',
      'edit': '编辑文件',
    };
    for (final MapEntry<String, String> entry in expected.entries) {
      expect(
        assistantAnalysisActionLabel(entry.key),
        entry.value,
        reason: entry.key,
      );
    }
    expect(assistantAnalysisActionLabel('read_note'), 'read_note');
    expect(
      assistantAnalysisActionLabel('mcp.notes__search'),
      'mcp.notes__search',
    );
  });

  testWidgets('折叠头一行：14px chevron + 概括文案，历史消息默认折叠', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            _thinking('先看资料。'),
            _tool(result: '读取结果正文'),
            _thinking('再确认外部能力。'),
            AssistantTimelineEntry.text('正文结论。'),
            _thinking('正文之后的复盘。'),
          ],
        ),
      ),
    );
    await tester.pump();

    // 两个分析块各一行概括文案，不显示步骤数与运行文案。
    expect(find.text('已搜索代码并读取文件'), findsOneWidget);
    expect(find.text('已思考'), findsOneWidget);
    expect(find.textContaining('步'), findsNothing);
    expect(find.textContaining('正在分析请求'), findsNothing);

    // 折叠头整行可点击，高度 32；左侧 chevron 为 14px 灰色图标。
    final Finder firstHeader = find.text('已搜索代码并读取文件');
    final Finder headerRow = find
        .ancestor(of: firstHeader, matching: find.byType(InkWell))
        .first;
    expect(tester.getSize(headerRow).height, AppControlHeight.regular);
    final List<LucideIcon> headerIcons = tester
        .widgetList<LucideIcon>(
          find.descendant(of: headerRow, matching: find.byType(LucideIcon)),
        )
        .toList();
    expect(headerIcons.length, 1, reason: '折叠头右侧没有图标或计数');
    expect(headerIcons.single.name, 'chevron-right');
    expect(headerIcons.single.size, 14);

    // 没有任何卡片外观：块内不出现带背景的容器。
    expect(
      find.descendant(
        of: find.byType(AssistantAnalysisBlock),
        matching: find.byType(Container),
      ),
      findsNothing,
    );

    // 历史消息默认折叠：步骤行不渲染。
    expect(find.textContaining('思考 · '), findsNothing);
    expect(find.textContaining('读取 · a.txt'), findsNothing);

    await tester.tap(firstHeader);
    await tester.pump();
    expect(find.textContaining('思考 · 先看资料。'), findsOneWidget);
    final List<LucideIcon> expandedIcons = tester
        .widgetList<LucideIcon>(
          find.descendant(of: headerRow, matching: find.byType(LucideIcon)),
        )
        .toList();
    expect(expandedIcons.single.name, 'chevron-down', reason: '展开后箭头向下');
  });

  testWidgets('展开后每步一行：动作名 · 摘要，28px 紧凑行，不使用工具大卡片', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AssistantAnalysisBlock(
          steps: <AssistantTimelineEntry>[
            _thinking('先看资料。'),
            _tool(result: '读取结果正文'),
            _tool(
              id: 'call-grep',
              name: 'grep',
              argumentsJson: '{"pattern":"EditorColumnsLayout","path":"lib"}',
            ),
            _tool(
              id: 'call-bash',
              name: 'bash',
              argumentsJson: '{"command":"flutter analyze"}',
            ),
            _tool(id: 'call-write', name: 'write'),
          ],
        ),
      ),
    );
    await tester.pump();

    // 出现时默认折叠，展开后才逐行显示。
    expect(find.textContaining('思考 · 先看资料。'), findsNothing);
    await _toggleBlock(tester);

    expect(find.textContaining('思考 · 先看资料。'), findsOneWidget);
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);
    expect(find.textContaining('搜索文件内容 · EditorColumnsLayout'), findsOneWidget);
    expect(find.textContaining('执行命令 · flutter analyze'), findsOneWidget);
    expect(find.textContaining('写入文件 · a.txt'), findsOneWidget);

    // 步骤行与思考行同款 28px 紧凑行，块内没有工具大卡片。
    expect(_stepRows(), findsNWidgets(5));
    expect(_rowHeight(tester, find.textContaining('读取 · a.txt')), 28);
    expect(_rowHeight(tester, find.textContaining('思考 · 先看资料。')), 28);
    expect(
      find.descendant(
        of: find.byType(AssistantAnalysisBlock),
        matching: find.byType(AssistantToolCallCard),
      ),
      findsNothing,
    );
    expect(find.text('参数'), findsNothing);
    expect(find.text('结果'), findsNothing);
  });

  testWidgets('思考行与工具行都可点开查看具体内容', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAnalysisBlock(
          steps: <AssistantTimelineEntry>[
            _thinking('第一行思考。\n第二行思考细节。'),
            _tool(result: '读取结果正文'),
          ],
        ),
      ),
    );
    await tester.pump();
    await _toggleBlock(tester);

    expect(find.textContaining('第二行思考细节。'), findsNothing);
    await tester.tap(find.textContaining('思考 · 第一行思考。'));
    await tester.pump();
    expect(find.textContaining('第二行思考细节。'), findsOneWidget);
    // 展开的思考正文参与外层共享选区，不再自建独立选区域。
    expect(find.byType(SelectableText), findsNothing);

    // 再点一次收起。
    await tester.tap(find.textContaining('思考 · 第一行思考。'));
    await tester.pump();
    expect(find.textContaining('第二行思考细节。'), findsNothing);

    // 工具行点开后原位展开参数与结果，具体内容可读可复制。
    await tester.tap(find.textContaining('读取 · a.txt'));
    await tester.pump();
    expect(find.text('参数'), findsOneWidget);
    expect(find.text('结果'), findsOneWidget);
    expect(find.textContaining('"path": "a.txt"'), findsOneWidget);
    expect(find.textContaining('读取结果正文'), findsWidgets);

    // 再点一次收起。
    await tester.tap(find.textContaining('读取 · a.txt'));
    await tester.pump();
    expect(find.text('参数'), findsNothing);
    expect(find.text('结果'), findsNothing);
  });

  test('纯空白正文不切分分析块，也不自成段落', () {
    final List<AssistantTimelineBlock> blocks =
        groupAssistantTimeline(<AssistantTimelineEntry>[
          _thinking('先看资料。'),
          _tool(),
          AssistantTimelineEntry.text('\n\n'),
          _thinking('再确认外部能力。'),
        ]);
    expect(blocks.length, 1, reason: '空白正文不可见，不应把同一段分析切成两块');
    expect(blocks.single.isAnalysis, isTrue);
    expect(blocks.single.steps.length, 3);
  });

  testWidgets('运行中的分析块出现时默认折叠，展开后末尾一行按秒计时', (WidgetTester tester) async {
    final ValueNotifier<bool> running = ValueNotifier<bool>(true);
    addTearDown(running.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: running,
            builder: (BuildContext context, bool value, Widget? child) =>
                AssistantAnalysisBlock(
                  steps: <AssistantTimelineEntry>[_thinking('正在核对。')],
                  running: value,
                ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 运行中同样默认折叠：计时行只随用户展开出现。
    expect(find.text('已思考'), findsOneWidget);
    expect(find.textContaining('思考 · 正在核对。'), findsNothing);
    expect(find.textContaining('深度求索中'), findsNothing);

    await _toggleBlock(tester);
    expect(find.text('深度求索中，用时 0秒…'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('深度求索中，用时 1秒…'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    expect(find.text('深度求索中，用时 3秒…'), findsOneWidget);

    // 结束运行：计时行消失，用户展开的块保持展开。
    running.value = false;
    await tester.pump();
    expect(find.textContaining('深度求索中'), findsNothing);
    expect(find.textContaining('已用 '), findsNothing);
    expect(find.textContaining('思考 · 正在核对。'), findsOneWidget);
    expect(find.text('已思考'), findsOneWidget);

    // 本轮结束后仍可手动收起。
    await _toggleBlock(tester);
    expect(find.textContaining('思考 · 正在核对。'), findsNothing);
  });

  testWidgets('最后一步已完成的运行块展开后显示已用秒数', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        AssistantAnalysisBlock(
          steps: <AssistantTimelineEntry>[
            _thinking('先看资料。'),
            _tool(result: '读取结果正文'),
          ],
          running: true,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('已用 '), findsNothing);

    await _toggleBlock(tester);
    expect(find.text('已用 0 秒'), findsOneWidget);
    expect(find.textContaining('深度求索中'), findsNothing);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('已用 1 秒'), findsOneWidget);
  });

  testWidgets('用户手动切换后保留其选择，不再随运行状态改变', (WidgetTester tester) async {
    final ValueNotifier<bool> running = ValueNotifier<bool>(true);
    addTearDown(running.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: running,
            builder: (BuildContext context, bool value, Widget? child) =>
                AssistantAnalysisBlock(
                  steps: <AssistantTimelineEntry>[_thinking('正在核对。')],
                  running: value,
                ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('思考 · 正在核对。'), findsNothing);

    // 运行中手动展开，结束后保持展开。
    await _toggleBlock(tester);
    expect(find.textContaining('思考 · 正在核对。'), findsOneWidget);

    running.value = false;
    await tester.pump();
    expect(
      find.textContaining('思考 · 正在核对。'),
      findsOneWidget,
      reason: '轮次结束不把用户展开的块收起来',
    );

    // 手动折叠后同样保持。
    await _toggleBlock(tester);
    expect(find.textContaining('思考 · 正在核对。'), findsNothing);
  });

  testWidgets('会话作用域下展开选择跨列表重建与会话内容更新保留', (WidgetTester tester) async {
    // 宿主重建（列表刷新、流式气泡换成落库消息视图）时分析块会重新创建，
    // 展开选择由会话级状态表持有，不应回落到默认折叠。
    final ValueNotifier<List<AssistantTimelineEntry>> entries =
        ValueNotifier<List<AssistantTimelineEntry>>(<AssistantTimelineEntry>[
          _thinking('先看资料。'),
          _tool(result: '读取结果正文'),
        ]);
    addTearDown(entries.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantAnalysisExpansionHost(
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
      ),
    );
    await tester.pump();
    expect(find.byType(AssistantAnalysisBlock), findsOneWidget);
    expect(find.textContaining('读取 · a.txt'), findsNothing);

    await _toggleBlock(tester);
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);

    // 会话内容更新：块内追加步骤，块被重新渲染。
    entries.value = <AssistantTimelineEntry>[
      _thinking('先看资料。'),
      _tool(result: '读取结果正文'),
      _tool(
        id: 'call-grep',
        name: 'grep',
        argumentsJson: '{"pattern":"EditorColumnsLayout"}',
      ),
    ];
    await tester.pump();
    expect(
      find.textContaining('读取 · a.txt'),
      findsOneWidget,
      reason: '会话内容更新不收起用户展开的块',
    );
    expect(find.textContaining('搜索文件内容 · EditorColumnsLayout'), findsOneWidget);

    // 消息列表重建：时间线子树被整体换掉，作用域仍在。
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantAnalysisExpansionHost(
            child: Column(
              children: <Widget>[AssistantTimelineView(entries: entries.value)],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(
      find.textContaining('读取 · a.txt'),
      findsOneWidget,
      reason: '重建后沿用同一条用户选择',
    );
  });

  testWidgets('切标签页回默认折叠，窗口失焦不清空展开', (WidgetTester tester) async {
    final ValueNotifier<bool> visible = ValueNotifier<bool>(true);
    addTearDown(visible.dispose);
    final Widget timeline = AssistantTimelineView(
      entries: <AssistantTimelineEntry>[
        _thinking('先看资料。'),
        _tool(result: '读取结果正文'),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (BuildContext context, bool value, Widget? child) =>
              TickerMode(
                enabled: value,
                child: AssistantAnalysisExpansionHost(child: timeline),
              ),
        ),
      ),
    );
    await tester.pump();

    await _toggleBlock(tester);
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);

    // 切到别的标签页再切回：页面被保留，TickerMode 关→开，回到默认折叠。
    visible.value = false;
    await tester.pump();
    visible.value = true;
    await tester.pump();
    expect(
      find.textContaining('读取 · a.txt'),
      findsNothing,
      reason: '切回对话标签时恢复默认折叠',
    );
    expect(find.byType(AssistantAnalysisBlock), findsOneWidget);

    // 窗口短暂失焦（按快捷键、切到其他应用）不清空展开。
    await _toggleBlock(tester);
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(
      find.textContaining('读取 · a.txt'),
      findsOneWidget,
      reason: '窗口短暂失焦不应清空展开',
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.textContaining('读取 · a.txt'), findsOneWidget);
  });

  test('工具行使工具的折叠标题带文件名或参数摘要', () {
    expect(
      AssistantToolDisplay.of(
        'read_file',
        '{"path":"apps/x/lib/foo.dart"}',
      ).title,
      '读取 · lib/foo.dart',
    );
    expect(
      AssistantToolDisplay.of(
        'write_file',
        '{"path":"C:\\\\work\\\\src\\\\main.dart"}',
      ).title,
      '修改 · src/main.dart',
    );
    expect(
      AssistantToolDisplay.of(
        'search_files',
        '{"pattern":"EditorColumnsLayout","path":"lib"}',
      ).title,
      '搜索 · EditorColumnsLayout · lib',
    );
    expect(
      AssistantToolDisplay.of(
        'run_command',
        '{"command":"flutter analyze"}',
      ).title,
      '执行 · flutter analyze',
    );
    expect(
      AssistantToolDisplay.of('unknown_tool', '{"note":"临时参数"}').title,
      '工具 · 临时参数',
    );
    // 没有可用参数时退回原来的类别文案。
    expect(AssistantToolDisplay.of('read_file', '{}').title, '读取内容');
  });

  testWidgets('同轮多条模型消息合并：分析块只按正文切分，不按调用切分', (WidgetTester tester) async {
    // 一次回复分三次模型调用：前两次只有思考与工具，第三次才输出正文。
    final AssistantMessage first = AssistantMessage(
      role: AssistantRole.assistant,
      content: '',
      reasoning: '第一轮思考。',
      createdMs: 1000,
      toolCalls: const <AssistantToolCall>[
        AssistantToolCall(
          id: 'call-1',
          name: 'read_note',
          argumentsJson: '{"id":"n1"}',
        ),
      ],
    );
    final AssistantMessage second = AssistantMessage(
      role: AssistantRole.assistant,
      content: '',
      reasoning: '第二轮思考。',
      createdMs: 2000,
      toolCalls: const <AssistantToolCall>[
        AssistantToolCall(
          id: 'call-2',
          name: 'read_note',
          argumentsJson: '{"id":"n2"}',
        ),
      ],
    );
    final AssistantMessage third = AssistantMessage(
      role: AssistantRole.assistant,
      content: '这是最终正文。',
      reasoning: '收尾思考。',
      createdMs: 3000,
    );
    await tester.pumpWidget(
      _host(
        AssistantTurnView(
          messages: <AssistantMessage>[first, second, third],
          toolResults: const <String, String>{'call-1': '结果一', 'call-2': '结果二'},
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 三次调用的思考与工具合并为一个分析块：3 个思考 + 2 个工具 = 5 步。
    expect(find.byType(AssistantAnalysisBlock), findsOneWidget);
    expect(find.text('已调用工具'), findsOneWidget);
    expect(find.textContaining('这是最终正文'), findsWidgets);

    // 展开后 5 个步骤行按发生顺序排列。
    await tester.tap(find.text('已调用工具'));
    await tester.pump();
    expect(_stepRows(), findsNWidgets(5));
    expect(find.textContaining('read_note · n1'), findsOneWidget);
    expect(find.textContaining('read_note · n2'), findsOneWidget);
  });

  testWidgets('整条时间线共用一个选区域，正文与展开的分析内容可跨块选中', (WidgetTester tester) async {
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            AssistantTimelineEntry.text('第一段正文。'),
            _thinking('中间的思考内容。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 只有一个选区容器：每个正文块自建 SelectionArea 时，嵌套会让外层选区
    // 直接失效，隔着分析块的正文就再也选不中。
    expect(
      find.descendant(
        of: find.byType(AssistantTimelineView),
        matching: find.byType(SelectionArea),
      ),
      findsOneWidget,
    );
    // 分析块内的正文不再用自带编辑器的 SelectableText。
    expect(
      find.descendant(
        of: find.byType(AssistantTimelineView),
        matching: find.byType(SelectableText),
      ),
      findsNothing,
    );
  });

  testWidgets('Windows 共享时间线向系统提供跨段选区，不含折叠分析内容', (tester) async {
    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: [
            AssistantTimelineEntry.text('第一段正文。'),
            _thinking('中间的思考内容。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final start = tester.getTopLeft(find.textContaining('第一段正文'));
    final end = tester.getBottomRight(find.textContaining('第二段正文'));
    final drag = await tester.startGesture(
      start + const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(start + const Offset(40, 8));
    await tester.pump();
    await drag.moveTo(end - const Offset(4, 8));
    await drag.up();
    await tester.pumpAndSettle();
    final field = find.semantics
        .byPredicate(
          (n) =>
              n.flagsCollection.isTextField &&
              n.flagsCollection.isFocused == ui.Tristate.isTrue,
        )
        .evaluate()
        .single;
    expect(field.textSelection!.textInside(field.value), '第一段正文。\n第二段正文。');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('折叠的分析块不参与选区：跨分析块拖选只选中正文', (WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            AssistantTimelineEntry.text('第一段正文。'),
            _thinking('中间的思考内容。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 从第一段正文一路拖到第二段正文，中途压过折叠的分析块。
    final Offset start = tester.getTopLeft(find.textContaining('第一段正文'));
    final Offset end = tester.getBottomRight(find.textContaining('第二段正文'));
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(40, 8));
    await tester.pump();
    await gesture.moveTo(end - const Offset(4, 8));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(copied, isNotNull);
    // 两段正文都在：跨分析块拖选没有被切断。
    expect(copied, contains('第一段正文'));
    expect(copied, contains('第二段正文'));
    // 折叠头与步骤行是导航控件，不进复制结果。
    expect(
      copied,
      isNot(contains('已思考')),
      reason: '分析块折叠头不应被选中',
    );
  });

  testWidgets('展开后的分析块内容可以被选中并复制', (WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            AssistantTimelineEntry.text('第一段正文。'),
            _thinking('展开后的思考正文内容。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 展开分析块，让思考正文真正渲染出来。
    // 先点块级折叠头露出步骤行，再点步骤行展开思考全文。
    await _toggleBlock(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('思考 · '));
    await tester.pumpAndSettle();
    // 必须精确匹配展开的正文 Text：步骤行摘要也是 Text.rich，含同一段文字，
    // 用 textContaining 会选到被 disabled 包住的摘要行。
    final Finder detail = find.byWidgetPredicate(
      (Widget widget) =>
          widget is Text && widget.data == '展开后的思考正文内容。',
    );
    expect(detail, findsOneWidget);

    // 在展开的思考正文上拖选：它是用户要看要复制的内容，必须可选。
    final Offset start = tester.getTopLeft(detail);
    final Offset end = tester.getBottomRight(detail);
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(40, 6));
    await tester.pump();
    await gesture.moveTo(end - const Offset(2, 6));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(copied, isNotNull);
    expect(
      copied,
      contains('展开后的思考正文内容'),
      reason: '展开后的思考正文必须可以被选中复制',
    );
  });

  testWidgets('拖选可一次选中隔着分析块的正文并复制完整内容', (WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            AssistantTimelineEntry.text('第一段正文。'),
            _thinking('中间的思考内容。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 真实拖选：从第一段正文拖到第二段正文，中途跨过折叠的分析块。
    final Offset start = tester.getTopLeft(find.textContaining('第一段正文'));
    final Offset end = tester.getBottomRight(find.textContaining('第二段正文'));
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(40, 8));
    await tester.pump();
    await gesture.moveTo(end - const Offset(4, 8));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 复制到剪贴板：两段正文与中间的分析块标题都在，说明选区没有被分析块切断。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(copied, isNotNull);
    expect(copied, contains('第一段正文'));
    expect(copied, contains('第二段正文'));
  });

  testWidgets('拖选后右键不折叠选区，菜单里的复制取到整段正文', (WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      _host(
        AssistantTimelineView(
          entries: <AssistantTimelineEntry>[
            AssistantTimelineEntry.text('第一段正文。'),
            AssistantTimelineEntry.text('第二段正文。'),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset start = tester.getTopLeft(find.textContaining('第一段正文'));
    final Offset end = tester.getBottomRight(find.textContaining('第二段正文'));
    final TestGesture gesture = await tester.startGesture(
      start + const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(start + const Offset(40, 8));
    await tester.pump();
    await gesture.moveTo(end - const Offset(4, 8));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 在选区内右键：菜单出现，且不改动已有选区。
    await tester.tapAt(
      end - const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget, reason: '右键必须给出选区菜单');

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied, isNotNull);
    expect(copied, contains('第一段正文'), reason: '右键若折叠了选区，菜单里的复制只能拿到空串');
  });

  testWidgets('折叠态的长工具结果不参与排版：展开后才截到显示上限', (
    WidgetTester tester,
  ) async {
    // 真实会话里工具结果动辄数十万字符。折叠态若把它整段交给 Text 排版，
    // 一次展开就是漫长的布局与绘制；这里断言折叠态不出现结果正文，
    // 展开后只到上限。
    final String huge = <String>[
      for (int i = 0; i < 4000; i++) '第 $i 行：工具返回的长内容，含路径 src/a.dart。',
    ].join('\n');
    await tester.pumpWidget(
      _host(
        AssistantAnalysisBlock(
          steps: <AssistantTimelineEntry>[
            _tool(argumentsJson: '{}', result: huge),
          ],
        ),
      ),
    );
    await tester.pump();
    await _toggleBlock(tester);

    expect(find.textContaining('第 0 行'), findsOneWidget, reason: '摘要取首行');
    expect(find.text('结果'), findsNothing, reason: '折叠态不展开结果正文');

    await tester.tap(find.textContaining('读取 · 第 0 行'));
    await tester.pump();
    expect(find.text('结果'), findsOneWidget);

    final Text body = tester.widget<Text>(
      find.descendant(
        of: find.byType(AssistantToolDetailSection),
        matching: find.byType(Text),
      ).last,
    );
    expect(
      body.data!.length,
      lessThanOrEqualTo(20001),
      reason: '详情正文必须按显示上限截断，否则整段排版会拖住主线程',
    );
  });
}
