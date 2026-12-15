import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 右键是次级按键，不是左键：它只能用来定菜单，不得移动光标、抢焦点或折叠选区。
///
/// 这些用例针对框架默认行为回归：文本框与只读选区容器都会把次级按键当成一次
/// 点击处理，前者把光标移到落点、后者把已有选区折叠掉。
void main() {
  Widget editorOf(
    NotemarkRichTextController controller, {
    bool readOnly = false,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: NotemarkRichTextEditor(
            controller: controller,
            readOnly: readOnly,
            showToolbar: false,
          ),
        ),
      ),
    );
  }

  NotemarkRichTextController twoLines({bool readOnly = false}) {
    return NotemarkRichTextController(
      readOnly: readOnly,
      document: RichTextDocument.of(<BlockNode>[
        const TextBlockNode(
          id: 'a',
          inlines: <InlineNode>[InlineNode(text: '第一行文本')],
        ),
        const TextBlockNode(
          id: 'b',
          inlines: <InlineNode>[InlineNode(text: '第二行文本')],
        ),
      ]),
    );
  }

  testWidgets('右键点击另一行不移动光标，也不把焦点抢过去', (WidgetTester tester) async {
    final NotemarkRichTextController controller = twoLines();
    addTearDown(controller.dispose);
    await tester.pumpWidget(editorOf(controller));
    await tester.pumpAndSettle();

    final Offset first = tester.getTopLeft(
      find.text('第一行文本', findRichText: true),
    );
    await tester.tapAt(
      first + const Offset(10, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(controller.selection.anchor.blockIndex, 0);

    final Offset second = tester.getTopLeft(
      find.text('第二行文本', findRichText: true),
    );
    await tester.tapAt(
      second + const Offset(30, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(controller.selection.anchor.blockIndex, 0, reason: '右键不得把光标移到被点的行');
    expect(controller.selection.anchor.offset, 1, reason: '右键不得改动光标位置');
    expect(find.text('粘贴'), findsOneWidget, reason: '右键仍要给出编辑器菜单');
  });

  testWidgets('只读编辑器里右键不移动光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = twoLines(readOnly: true);
    addTearDown(controller.dispose);
    await tester.pumpWidget(editorOf(controller, readOnly: true));
    await tester.pumpAndSettle();

    final Offset second = tester.getTopLeft(
      find.text('第二行文本', findRichText: true),
    );
    await tester.tapAt(
      second + const Offset(30, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(
      controller.selection.anchor.blockIndex,
      0,
      reason: '只读编辑器里右键同样只是定菜单的位置',
    );
    expect(controller.selection.anchor.offset, 0);
  });

  testWidgets('代码块里右键不移动光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        const TextBlockNode(
          id: 'a',
          inlines: <InlineNode>[InlineNode(text: '上一行')],
        ),
        const CodeBlockNode(
          id: 'code',
          code: 'void main() {}',
          language: 'dart',
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(editorOf(controller));
    await tester.pumpAndSettle();

    final Offset code = tester.getTopLeft(find.text('上一行', findRichText: true));
    await tester.tapAt(
      code + const Offset(10, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    final DocumentSelection before = controller.selection;

    final Offset target = tester.getCenter(find.text('void main() {}'));
    await tester.tapAt(
      target,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(controller.selection, before, reason: '代码块的右键同样不得移动光标');
    expect(find.text('粘贴'), findsOneWidget);
  });

  testWidgets('只读 Markdown 视图：右键后拖选的内容仍可复制', (WidgetTester tester) async {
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

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: NotemarkMarkdownView(markdown: '第一段文本内容\n\n第二段文本内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset first = tester.getTopLeft(
      find.text('第一段文本内容', findRichText: true),
    );
    final TestGesture gesture = await tester.startGesture(
      first + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(first + const Offset(80, 6));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final Offset second = tester.getTopLeft(
      find.text('第二段文本内容', findRichText: true),
    );
    await tester.tapAt(
      second + const Offset(40, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsOneWidget, reason: '右键必须给出复制入口');
    expect(find.text('全选'), findsOneWidget);

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(copied, '第一段文本内', reason: '右键若折叠了选区，复制只会得到空串或光标处的空内容');
  });
}
