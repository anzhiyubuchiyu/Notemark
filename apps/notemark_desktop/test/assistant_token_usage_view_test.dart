import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_token_usage_view.dart';

AssistantTokenUsageReport _report() =>
    AssistantTokenUsageReport.fromConversations(<List<AssistantMessage>>[
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: 'a',
          model: 'deepseek-v4.1-flash-1017',
          promptTokens: 6235788,
          completionTokens: 380237,
          cachedTokens: 1000000,
        ),
      ],
      <AssistantMessage>[
        const AssistantMessage(
          role: AssistantRole.assistant,
          content: 'b',
          model: 'buddy-ai/deepseek-v4.1-flash',
          promptTokens: 2274662,
          completionTokens: 1529415,
        ),
      ],
    ]);

Future<void> _pump(
  WidgetTester tester,
  AssistantTokenUsageReport report, {
  required ui.Size size,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: AssistantTokenUsageView(report: report),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('用量视图展示总消耗、缓存指标与模型排行', (WidgetTester tester) async {
    await _pump(tester, _report(), size: const ui.Size(900, 900));

    expect(find.text('总消耗'), findsOneWidget);
    expect(find.text('请求次数'), findsOneWidget);
    expect(find.text('缓存命中率'), findsOneWidget);
    expect(find.text('按模型'), findsOneWidget);
    expect(find.text('deepseek-v4.1-flash-1017'), findsOneWidget);
    expect(find.text('buddy-ai/deepseek-v4.1-flash'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄宽度下指标卡纵向排列且不溢出', (WidgetTester tester) async {
    await _pump(tester, _report(), size: const ui.Size(520, 900));

    expect(find.text('总消耗'), findsOneWidget);
    expect(find.text('缓存命中率'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有用量时显示空态', (WidgetTester tester) async {
    await _pump(
      tester,
      const AssistantTokenUsageReport(),
      size: const ui.Size(900, 700),
    );

    expect(find.text('还没有 Token 用量'), findsOneWidget);
    expect(find.text('按模型'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
