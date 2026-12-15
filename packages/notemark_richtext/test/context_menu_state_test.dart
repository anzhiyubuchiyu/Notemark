import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 右键菜单的条目按「此刻有没有选区」区分能力，避免出现点了没反应的动作。
void main() {
  Future<void> openMenu(WidgetTester tester) async {
    final Offset origin = tester.getTopLeft(find.byType(EditableText).first);
    await tester.tapAt(
      origin + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String label) {
    final InkWell well = tester.widget<InkWell>(
      find.ancestor(of: find.text(label), matching: find.byType(InkWell)).first,
    );
    return well.onTap != null;
  }

  NotemarkRichTextController controller() => NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'b1',
        inlines: const <InlineNode>[InlineNode(text: '正文内容')],
      ),
    ]),
  );

  testWidgets('没有选区时剪切、复制与只作用于选区的格式项不可用', (WidgetTester tester) async {
    final NotemarkRichTextController rich = controller();
    addTearDown(rich.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: rich)),
      ),
    );
    await tester.pump();

    await openMenu(tester);
    expect(enabled(tester, '剪切'), isFalse);
    expect(enabled(tester, '复制'), isFalse, reason: '没有选中内容就没有复制操作');
    expect(enabled(tester, '粘贴'), isTrue, reason: '文本输入框可以承载粘贴');
    expect(enabled(tester, '全选'), isTrue);

    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    expect(enabled(tester, '加粗'), isFalse);
    expect(enabled(tester, '斜体'), isFalse);
    expect(enabled(tester, '行内代码'), isFalse);
    expect(enabled(tester, '高亮'), isFalse);
  });

  testWidgets('有选区时复制与格式项恢复可用', (WidgetTester tester) async {
    final NotemarkRichTextController rich = controller();
    addTearDown(rich.dispose);
    rich.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotemarkRichTextEditor(controller: rich)),
      ),
    );
    await tester.pump();

    await openMenu(tester);
    expect(enabled(tester, '复制'), isTrue);
    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    expect(enabled(tester, '加粗'), isTrue);
    expect(enabled(tester, '高亮'), isTrue);
  });
}
