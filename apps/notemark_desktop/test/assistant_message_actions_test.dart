import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

/// 助手消息底部的「重试」操作行。
void main() {
  Widget host(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  const AssistantMessage reply = AssistantMessage(
    role: AssistantRole.assistant,
    content: '已完成第一章。',
  );

  testWidgets('最后一条回复显示重试', (WidgetTester tester) async {
    int retried = 0;
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: reply,
          toolResults: const <String, String>{},
          onRetry: () => retried++,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('重试'), findsOneWidget);
    expect(find.text('继续'), findsNothing);

    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retried, 1);
  });

  testWidgets('未提供回调时不显示操作', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: reply,
          toolResults: const <String, String>{},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('继续'), findsNothing);
    expect(find.text('重试'), findsNothing);
  });

  testWidgets('运行中禁用操作，点击不触发', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: reply,
          toolResults: const <String, String>{},
          onRetry: () {},
          actionsEnabled: false,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('重试'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
  });

  testWidgets('空回复不显示操作行', (WidgetTester tester) async {
    await tester.pumpWidget(
      host(
        AssistantMessageView(
          message: const AssistantMessage(
            role: AssistantRole.assistant,
            content: '',
          ),
          toolResults: const <String, String>{},
          onRetry: () {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('继续'), findsNothing);
    expect(find.text('重试'), findsNothing);
  });
}
