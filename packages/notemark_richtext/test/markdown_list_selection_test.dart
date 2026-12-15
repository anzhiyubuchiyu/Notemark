import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _view(String markdown) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: NotemarkMarkdownView(markdown: markdown)),
);

void main() {
  testWidgets('有序列表的序号参与选区，不再被禁用容器的边界挡住', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_view('1. 第一条列表项\n2. 第二条列表项'));
    await tester.pump();

    final Finder marker = find.text('1.');
    expect(marker, findsOneWidget);
    expect(
      find.ancestor(
        of: marker,
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is SelectionContainer && widget.delegate == null,
        ),
      ),
      findsNothing,
      reason: '序号若被 SelectionContainer.disabled 包住，从序号起拖永远选不中',
    );
  });

  testWidgets('无序列表的项目符号参与选区', (WidgetTester tester) async {
    await tester.pumpWidget(_view('- 第一条列表项\n- 第二条列表项'));
    await tester.pump();

    final Finder marker = find.text('•');
    expect(marker, findsWidgets);
    expect(
      find.ancestor(
        of: marker.first,
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is SelectionContainer && widget.delegate == null,
        ),
      ),
      findsNothing,
    );
  });
}