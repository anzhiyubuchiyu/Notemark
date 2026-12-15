import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/assistant/assistant_analysis_group.dart';
import 'package:notemark_desktop/features/assistant/assistant_message_view.dart';

List<AssistantTimelineEntry> _steps() => <AssistantTimelineEntry>[
  const AssistantTimelineEntry.thinking('第一段思考'),
  const AssistantTimelineEntry.tool(
    AssistantActivity(toolName: 'bash', toolCallId: 'c1', result: '输出'),
  ),
];

void main() {
  testWidgets('导航行不拿键盘焦点：展开后不会残留焦点高亮', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: AssistantAnalysisBlock(blockKey: 'a', steps: _steps()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    for (final Element element in find
        .descendant(
          of: find.byType(AssistantAnalysisBlock),
          matching: find.byType(InkWell),
        )
        .evaluate()) {
      expect(
        (element.widget as InkWell).canRequestFocus,
        isFalse,
        reason: '折叠头与步骤行只是导航，点开后不该把焦点高亮留在那一行',
      );
      expect(
        (element.widget as InkWell).hoverColor,
        Colors.transparent,
        reason: '悬停底色由行自己管理，滚动时能清掉',
      );
    }
  });
}
