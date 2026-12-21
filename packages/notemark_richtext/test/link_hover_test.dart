import 'package:flutter/gestures.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 只读 Markdown 预览的链接悬停分级交互：
/// 先高亮，持续停留后才弹出红框操作面板；离开后收起。
void main() {
  Widget wrap(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );

  /// 找带链接语义标识的文本片段（链接 TextSpan）。
  TextSpan? linkSpanOf(WidgetTester tester, String target) {
    TextSpan? found;
    final Iterable<Text> texts = tester.widgetList<Text>(find.byType(Text));
    for (final Text text in texts) {
      final InlineSpan? root = text.textSpan;
      if (root == null) continue;
      root.visitChildren((InlineSpan span) {
        if (span is TextSpan &&
            span.semanticsIdentifier == 'notemark-link://$target') {
          found = span;
        }
        return true;
      });
    }
    return found;
  }

  testWidgets('预览链接：悬停先高亮，延时后才弹出红框面板', (WidgetTester tester) async {
    Uri? opened;
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '访问 [示例站点](https://example.com/a) 查看',
          onOpenLink: (Uri uri) => opened = uri,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder linkText = find.textContaining('示例站点');
    expect(linkText, findsOneWidget);
    final Offset center = tester.getCenter(linkText);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);
    await mouse.moveTo(center);
    await tester.pump();

    // 命中链接立即高亮：嵌入的 TextSpan 语义标识可被识别，且高亮层已就位。
    expect(linkSpanOf(tester, 'https://example.com/a'), isNotNull);
    expect(find.byType(LinkHoverPopup), findsOneWidget);

    // 刚进入时操作面板还没出现。
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('打开链接'), findsNothing);

    // 停留超过延时后弹出红框面板，展示地址与操作。
    await tester.pump(LinkHoverTiming.hoverDelay);
    await tester.pump();
    expect(find.text('打开链接'), findsOneWidget);
    expect(find.text('https://example.com/a'), findsOneWidget);

    // 面板外圈是错误色红框。
    final Iterable<Container> containers = tester.widgetList<Container>(
      find.byWidgetPredicate(
        (Widget w) =>
            w is Container &&
            w.decoration is BoxDecoration &&
            (w.decoration! as BoxDecoration).border is Border &&
            ((w.decoration! as BoxDecoration).border! as Border).top.color ==
                Theme.of(tester.element(find.text('打开链接'))).colorScheme.error,
      ),
    );
    expect(containers, isNotEmpty, reason: '操作面板应当有错误色红框');

    // 点「打开链接」走 onOpenLink。
    await tester.tap(find.text('打开链接'));
    await tester.pump();
    expect(opened, Uri.parse('https://example.com/a'));

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('预览链接：移出链接后面板与高亮收起', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '访问 [示例站点](https://example.com/a) 查看',
          onOpenLink: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Offset center = tester.getCenter(find.textContaining('示例站点'));

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);
    await mouse.moveTo(center);
    await tester.pump(LinkHoverTiming.hoverDelay + const Duration(milliseconds: 10));
    await tester.pump();
    expect(find.text('打开链接'), findsOneWidget);

    // 指针移到正文之外：超过宽限后收起。
    await mouse.moveTo(const Offset(4, 4));
    await tester.pump();
    await tester.pump(LinkHoverTiming.closeDelay + const Duration(milliseconds: 10));
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  editorLinkHoverTests();
  linkHoverResidueTests();

  testWidgets('预览链接：快速划过链接不弹面板', (WidgetTester tester) async {
    await tester.pumpWidget(
      wrap(
        NotemarkMarkdownView(
          markdown: '访问 [示例站点](https://example.com/a) 查看',
          onOpenLink: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Offset center = tester.getCenter(find.textContaining('示例站点'));

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);
    await mouse.moveTo(center);
    await tester.pump(const Duration(milliseconds: 80));
    // 未到延时即离开。
    await mouse.moveTo(const Offset(4, 4));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });
}

/// 富文本编辑器的链接悬停：先高亮，延时后弹出红框操作面板。
void editorLinkHoverTests() {
  Widget editor(NotemarkRichTextController controller, VoidCallback onOpen) =>
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: NotemarkRichTextEditor(
              controller: controller,
              onOpenFile: (String url) => onOpen(),
            ),
          ),
        ),
      );

  testWidgets('编辑器链接：悬停高亮，延时后弹出红框面板并可打开', (
    WidgetTester tester,
  ) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'b0',
          inlines: const <InlineNode>[
            InlineNode(text: '查看'),
            InlineNode(text: '示例站点', link: 'https://example.com/a'),
          ],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    int opened = 0;
    await tester.pumpWidget(editor(controller, () => opened++));
    await tester.pumpAndSettle();

    // 链接文字的全局位置：用第一段文字框的左上角向右偏移到链接处。
    final RenderBox box =
        tester.renderObject<RenderBox>(find.byType(TextField).first);
    final Offset origin = box.localToGlobal(Offset.zero);
    final Offset linkPoint = origin + const Offset(42, 10);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: linkPoint);
    await mouse.moveTo(linkPoint);
    await tester.pump();

    // 高亮先出现：悬停目标已记录，面板尚未弹出。
    expect(find.text('打开链接'), findsNothing);
    await tester.pump(LinkHoverTiming.hoverDelay);
    await tester.pump();
    expect(find.text('打开链接'), findsOneWidget);
    expect(find.text('https://example.com/a'), findsOneWidget);

    await tester.tap(find.text('打开链接'));
    await tester.pump();
    expect(opened, 1);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });
}

/// 残留态回归：面板弹出后指针不再移动，也必须能被各种外部动作收起。
void linkHoverResidueTests() {
  Widget preview(String markdown) => MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: NotemarkMarkdownView(markdown: markdown, onOpenLink: (_) {}),
      ),
    ),
  );

  const String body = '访问 [示例站点](https://example.com/a) 查看';

  /// 悬停在链接上并把面板弹出来。
  Future<TestGesture> openPanel(WidgetTester tester) async {
    final Offset center = tester.getCenter(find.textContaining('示例站点'));
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: center);
    await mouse.moveTo(center);
    await tester.pump(LinkHoverTiming.hoverDelay);
    await tester.pump();
    expect(find.text('打开链接'), findsOneWidget);
    return mouse;
  }

  testWidgets('面板弹出后点击别处即收起，指针不动也不残留', (WidgetTester tester) async {
    await tester.pumpWidget(preview(body));
    await tester.pumpAndSettle();
    final TestGesture mouse = await openPanel(tester);

    // 指针不动，直接在别处按下：面板必须让位，不能挂在屏幕上。
    NotemarkPointerSignal.instance.dispatchDown(
      const PointerDownEvent(position: Offset(4, 400)),
    );
    await tester.pump();
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('面板弹出后正文滚动即收起', (WidgetTester tester) async {
    await tester.pumpWidget(preview('$body\n\n${'填充段落。\n\n' * 40}'));
    await tester.pumpAndSettle();
    final TestGesture mouse = await openPanel(tester);

    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(120);
    await tester.pump();
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('面板弹出后内容变换，链接消失即收起', (WidgetTester tester) async {
    await tester.pumpWidget(preview(body));
    await tester.pumpAndSettle();
    final TestGesture mouse = await openPanel(tester);

    await tester.pumpWidget(preview('链接已删除，只剩正文。\n\n${'填充。' * 40}'));
    await tester.pump();
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('面板弹出后窗口失焦即收起', (WidgetTester tester) async {
    await tester.pumpWidget(preview(body));
    await tester.pumpAndSettle();
    final TestGesture mouse = await openPanel(tester);

    NotemarkWindowSignal.instance.dispatchBlur();
    await tester.pump();
    expect(find.text('打开链接'), findsNothing);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('面板弹出后进入拖选，面板收起', (WidgetTester tester) async {
    await tester.pumpWidget(preview(body));
    await tester.pumpAndSettle();
    final TestGesture mouse = await openPanel(tester);

    // 按住主键拖选正文：拖动期间不保留浮层。
    await mouse.down(tester.getCenter(find.textContaining('访问')));
    await mouse.moveBy(const Offset(60, 0));
    await tester.pump(LinkHoverTiming.staleCheck + const Duration(milliseconds: 20));
    expect(find.text('打开链接'), findsNothing);

    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
  });
}
