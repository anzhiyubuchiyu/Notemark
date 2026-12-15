import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_composer_input.dart';
import 'package:notemark_desktop/features/assistant/assistant_preferences_dialog.dart';

void main() {
  const AiProviderConfig config = AiProviderConfig(
    providerId: 'custom',
    protocol: AiProtocol.chatCompletions,
    baseUrl: 'https://example.test/v1',
    model: 'test-model',
    maxTurns: 64,
  );

  testWidgets('繁忙时的发送行为：行式布局 + 排队/插话下拉', (WidgetTester tester) async {
    AiProviderConfig? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () async {
                saved = await showDialog<AiProviderConfig>(
                  context: context,
                  builder: (BuildContext context) =>
                      const AssistantPreferencesDialog(config: config),
                );
              },
              child: const Text('打开偏好'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开偏好'));
    await tester.pumpAndSettle();

    expect(find.text('繁忙时的发送行为'), findsOneWidget);
    expect(
      find.text('智能体运行时 Enter 键和发送按钮的行为；Cmd/Ctrl+Enter 使用另一行为'),
      findsOneWidget,
    );
    // 默认排队发送。
    expect(find.text('排队发送'), findsOneWidget);
    expect(find.text('插话发送'), findsNothing);

    await tester.tap(find.text('排队发送'));
    await tester.pumpAndSettle();
    expect(find.text('插话发送'), findsOneWidget);
    await tester.tap(find.text('插话发送').last);
    await tester.pumpAndSettle();
    expect(find.text('插话发送'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();

    expect(saved, isNotNull);
    expect(saved!.sendWhileRunning, AssistantSendWhileRunning.steer);
    expect(saved!.maxTurns, 64);
  });

  testWidgets('AI 偏好在小窗口下字段分组清晰且不溢出', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(792, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (BuildContext context) =>
                    const AssistantPreferencesDialog(config: config),
              ),
              child: const Text('打开偏好'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开偏好'));
    await tester.pumpAndSettle();

    // 只保留轮次与发送行为两组字段；权限项已收敛到「应用权限」面板。
    expect(find.text('执行模式'), findsNothing);
    expect(find.text('允许修改应用数据'), findsNothing);
    expect(find.text('最大工具轮次'), findsOneWidget);
    expect(find.text('繁忙时的发送行为'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('生成中 Ctrl+Enter 使用与设置相反的行为', (WidgetTester tester) async {
    final GlobalKey<ScaffoldState> key = GlobalKey<ScaffoldState>();
    int submitted = 0;
    int alternate = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          key: key,
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: AssistantComposerInput(
              controller: TextEditingController(),
              enabled: true,
              hintText: '随心输入',
              onSubmit: () => submitted += 1,
              onAlternateSubmit: () => alternate += 1,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submitted, 1);
    expect(alternate, 0);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(alternate, 1, reason: 'Ctrl+Enter 走另一行为');
    expect(tester.takeException(), isNull);
  });
}
