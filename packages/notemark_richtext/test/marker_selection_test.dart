import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _editor(NotemarkRichTextController controller, {bool readOnly = false}) =>
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: NotemarkRichTextEditor(controller: controller, readOnly: readOnly),
      ),
    );

NotemarkRichTextController _numberedList() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'l0',
        type: BlockType.numberedList,
        inlines: const <InlineNode>[InlineNode(text: '第一条列表项')],
      ),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets('选区从块首开始时序号跟着铺选中底色', (WidgetTester tester) async {
    final controller = _numberedList();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder markerFill = find.byKey(
      const ValueKey<String>('rich-editor-marker-selection-l0'),
    );
    expect(markerFill, findsNothing, reason: '没有选区时序号不带底色');

    controller.setSelection(
      const DocumentSelection(
        DocumentPosition(0, 0),
        DocumentPosition(0, 6),
      ),
    );
    await tester.pump();
    expect(markerFill, findsOneWidget, reason: '整行被选中时序号也应当是选中态');
  });

  testWidgets('选区从块内开始时序号不跟着变色', (WidgetTester tester) async {
    final controller = _numberedList();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    controller.setSelection(
      const DocumentSelection(
        DocumentPosition(0, 2),
        DocumentPosition(0, 6),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('rich-editor-marker-selection-l0')),
      findsNothing,
      reason: '选区没覆盖块首时序号保持原样',
    );
  });

  testWidgets('输入框原生选区被压成透明，选中色只剩叠加层这一层', (
    WidgetTester tester,
  ) async {
    final controller = _numberedList();
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder transparentTheme = find.byWidgetPredicate(
      (Widget widget) =>
          widget is TextSelectionTheme &&
          widget.data.selectionColor != null &&
          widget.data.selectionColor!.a == 0 &&
          widget.data.selectionHandleColor != null &&
          widget.data.selectionHandleColor!.a == 0,
    );
    expect(
      transparentTheme,
      findsWidgets,
      reason: '原生选区色若不为透明，编辑态会叠出与只读视图不同的第二层颜色',
    );
  });
}