import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _view(String markdown) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: NotemarkMarkdownView(markdown: markdown)),
);

void main() {
  testWidgets('首帧只排正文，图片块在下一帧才挂上', (WidgetTester tester) async {
    await tester.pumpWidget(
      _view('正文第一句。\n\n![截图](https://example.com/a.png)'),
    );

    expect(
      find.byType(Image),
      findsNothing,
      reason: '首帧不解析图片，正文先落帧',
    );
    expect(find.textContaining('正文第一句'), findsWidgets);

    await tester.pump();
    await tester.pump();

    expect(
      find.byType(Image),
      findsWidgets,
      reason: '首帧结束后图片再挂上，不会和正文抢同一帧',
    );
  });
}