import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 长文档里把插入符留在上方标题、再从一页多以外的位置快速向上反向拖选。
///
/// 这个场景曾经出问题：列表滚过一页后，已滚出视口、被列表保活的块其
/// RenderObject 尚未重新布局，变换里有 NaN，`globalToLocal` 退化成 (0,0)。
/// 旧的命中测试只比较 `local.dy` 与块高，NaN 参与比较恒为 false，于是把
/// 远在上方的标题块当成了按下点，锚点被定到标题处，随后向上拖选得到的是
/// 「从标题一路选到按下区」，方向正好反了。修复后锚点必须落在按下所在块。

String _paragraph(int i) {
  final String body = '这是一段用于撑高页面的正文内容，需要折行。' * 3;
  return '第$i段：$body';
}

void main() {
  testWidgets('长文档滚过一页后向上反向拖选，锚点仍在按下处', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 500);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'h',
          type: BlockType.heading1,
          inlines: const <InlineNode>[InlineNode(text: '上方标题')],
        ),
        for (int i = 0; i < 80; i++)
          TextBlockNode(
            id: 'p$i',
            inlines: <InlineNode>[InlineNode(text: _paragraph(i))],
          ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      NotemarkDragScope(
        child: MaterialApp(
          theme: NotemarkTheme.light(),
          home: Scaffold(
            body: NotemarkRichTextEditor(
              controller: controller,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Finder list = find.byType(CustomScrollView);
    final ScrollController scroll = tester
        .widget<CustomScrollView>(list)
        .controller!;
    final Rect viewport = tester.getRect(list);
    final Finder fields = find.byWidgetPredicate((Widget w) => w is TextField);

    // 一、用边缘自动滚动把文档向下滚过一页多。
    final TestGesture down = await tester.startGesture(
      tester.getTopLeft(fields.at(0)) + const Offset(20, 8),
      kind: PointerDeviceKind.mouse,
    );
    await down.moveTo(tester.getTopLeft(fields.at(1)) + const Offset(30, 8));
    await tester.pump();
    await down.moveTo(Offset(viewport.left + 120, viewport.bottom - 10));
    for (int i = 0; i < 160; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      scroll.offset,
      greaterThan(viewport.height),
      reason: '要滚过一页多，标题才会滚出视口并被列表保活',
    );
    await down.cancel();
    await tester.pump();

    // 插入符留在上方标题（此时在视口之外）。
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 0)),
    );
    await tester.pump();

    // 二、在视口底部找一个可见段落作为按下点。
    Element? pick;
    double lowest = -1;
    for (final Element element in fields.evaluate()) {
      final RenderObject? render = element.renderObject;
      if (render is! RenderBox) continue;
      final Rect rect = render.localToGlobal(Offset.zero) & render.size;
      if (rect.center.dy > lowest && rect.center.dy < viewport.bottom - 20) {
        lowest = rect.center.dy;
        pick = element;
      }
    }
    expect(pick, isNotNull, reason: '视口底部应有可见段落');
    final RenderBox pickBox = pick!.renderObject! as RenderBox;
    final Rect pickRect = pickBox.localToGlobal(Offset.zero) & pickBox.size;
    final String pickText = (pick.widget as TextField).controller!.text;
    final int pickIndex = controller.document.blocks.items
        .indexWhere((BlockNode b) => b.plainText == pickText);
    expect(pickIndex, greaterThan(5), reason: '按下点应远在标题下方');

    // 三、从按下点快速向上拖到顶端，靠自动滚动回到标题。
    final Offset from = Offset(pickRect.left + 30, pickRect.center.dy);
    final TestGesture up = await tester.startGesture(
      from,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await up.moveTo(Offset(from.dx, viewport.top + 8));
    await tester.pump(const Duration(milliseconds: 16));
    for (int i = 0; i < 400; i++) {
      await up.moveTo(Offset(from.dx, viewport.top + 8));
      await tester.pump(const Duration(milliseconds: 16));
      if (scroll.offset <= 0.5) break;
    }
    await up.up();
    await tester.pumpAndSettle();

    final DocumentSelection selection = controller.selection;
    expect(
      selection.anchor.blockIndex,
      pickIndex,
      reason: '锚点必须落在按下所在的段落，而不是被误判成上方的标题块',
    );
    expect(selection.start.blockIndex, 0, reason: '选区应一直延伸到上方标题');
    expect(
      selection.end.blockIndex,
      pickIndex,
      reason: '反向拖选的终点应在按下所在块',
    );
    expect(tester.takeException(), isNull);
  });
}
