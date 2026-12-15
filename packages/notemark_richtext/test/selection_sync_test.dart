import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 验证真实拖选后右键菜单作用于完整选区。
void main() {
  Future<NotemarkRichTextController> pump(
    WidgetTester tester,
    String text,
  ) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: <InlineNode>[InlineNode(text: text)],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  /// 打开右键菜单并展开「文字格式」子菜单。
  Future<void> openFormatMenu(WidgetTester tester) async {
    await tester.tapAt(
      tester.getTopLeft(find.byType(EditableText).first) + const Offset(6, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
  }

  String markedText(NotemarkRichTextController controller, InlineMark mark) {
    final BlockNode block = controller.document.blocks.items.first;
    if (block is! TextBlockNode) {
      return '';
    }
    return InlineNodes.plainText(
      block.inlines
          .where((InlineNode node) => node.marks.contains(mark))
          .toList(),
    );
  }

  testWidgets('TextField 选区变化同步到控制器', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好呀');
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    editable.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 3,
    );
    await tester.pumpAndSettle();

    expect(controller.selection.isCollapsed, isFalse);
    expect(controller.selection.start.offset, 0);
    expect(controller.selection.end.offset, 3);
  });

  testWidgets('拖选后从右键菜单点加粗作用于完整选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好呀');
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    editable.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 3,
    );
    await tester.pumpAndSettle();

    await openFormatMenu(tester);
    await tester.tap(find.text('加粗'));
    await tester.pumpAndSettle();
    expect(markedText(controller, InlineMark.bold), '你好呀');
  });

  testWidgets('拖选后从右键菜单点斜体作用于完整选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '你好呀');
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    editable.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 3,
    );
    await tester.pumpAndSettle();

    await openFormatMenu(tester);
    await tester.tap(find.text('斜体'));
    await tester.pumpAndSettle();
    expect(markedText(controller, InlineMark.italic), '你好呀');
  });

  testWidgets('跨块选区按 Ctrl+C 把完整选中文本写入剪贴板', (WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (MethodCall call) async {
        if (call.method == 'Clipboard.setData') {
          final Map<Object?, Object?> args =
              call.arguments as Map<Object?, Object?>;
          copied = args['text'] as String?;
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

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b1',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'b2',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 900,
            height: 700,
            child: NotemarkRichTextEditor(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 让第一块输入框持有焦点，键盘事件才会进入编辑器的 Focus.onKeyEvent。
    tester
        .widgetList<TextField>(find.byType(TextField))
        .first
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    // 文档选区跨两块：模拟划词翻译选中跨段文字后按 Ctrl+C。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(1, 2)),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(copied, '一段\n第二', reason: '跨块选区必须由编辑器统一复制，外部划词工具才能拿到完整文本');
  });

  testWidgets('输入 *你好呀* 自动转斜体', (WidgetTester tester) async {
    final NotemarkRichTextController controller = await pump(tester, '');
    await tester.enterText(find.byType(TextField).first, '*你好呀*');
    await tester.pumpAndSettle();

    expect(controller.document.plainText, '你好呀');
    expect(markedText(controller, InlineMark.italic), '你好呀');
  });
}
