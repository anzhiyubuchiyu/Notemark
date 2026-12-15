import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 选区连续性的回归测试：正文两侧留白、块间留白与分割线都不应该让落点
/// 跳变，也不应该破坏纵向扫描的单调性。

const String _long =
    '这一段用来确保正文一定折行，方便在同一块内检查纵向落点是否单调。'
    '再补一些字，让段落跨越多行，右侧与下方都留出空白区域。';

List<BlockNode> _blocks() => <BlockNode>[
  TextBlockNode(
    id: 'a',
    inlines: <InlineNode>[InlineNode(text: _long)],
  ),
  TextBlockNode(
    id: 'b',
    inlines: <InlineNode>[InlineNode(text: _long)],
  ),
  TextBlockNode(
    id: 'c',
    inlines: <InlineNode>[InlineNode(text: _long)],
  ),
];

List<BlockNode> _withDivider() => <BlockNode>[
  TextBlockNode(
    id: 'a',
    inlines: <InlineNode>[InlineNode(text: _long)],
  ),
  const DividerBlockNode(id: 'hr'),
  TextBlockNode(
    id: 'b',
    inlines: <InlineNode>[InlineNode(text: _long)],
  ),
];

Future<NotemarkRichTextController> _pump(
  WidgetTester tester,
  List<BlockNode> blocks,
) async {
  // 正文栏最大 1000 宽并居中；视口放宽到 1400 才会出现两侧留白。
  tester.view.physicalSize = const Size(1400, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(blocks),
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
  await tester.pump();
  return controller;
}

String _describe(NotemarkRichTextController c) {
  final DocumentSelection s = c.selection;
  return '${s.anchor}->${s.extent}';
}

/// 视口内第一个完整可见的输入区矩形。
Rect? _firstVisibleField(WidgetTester tester, Rect viewport) {
  final Finder fields = find.byType(TextField);
  for (int i = 0; i < fields.evaluate().length; i++) {
    final Rect rect = tester.getRect(fields.at(i));
    if (rect.top >= viewport.top && rect.bottom <= viewport.bottom) {
      return rect;
    }
  }
  return null;
}

/// 独立的单击：间隔足够长，不触发双击/三击识别器。
Future<void> _clickAt(WidgetTester tester, Offset at) async {
  await tester.pump(const Duration(milliseconds: 340));
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.addPointer(location: at);
  await tester.pump();
  await gesture.down(at);
  await tester.pump(const Duration(milliseconds: 24));
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 24));
  await gesture.removePointer();
  await tester.pump();
}

void main() {
  testWidgets('正文两侧留白点击落在该行行首与行尾', (WidgetTester tester) async {
    final List<BlockNode> blocks = _blocks();
    final NotemarkRichTextController c = await _pump(tester, blocks);
    final Finder fields = find.byType(TextField);
    for (int i = 0; i < blocks.length; i++) {
      final Rect rect = tester.getRect(fields.at(i));
      final double y = rect.center.dy;

      await _clickAt(tester, Offset(rect.left - 60, y));
      expect(
        c.selection.caret.blockIndex,
        i,
        reason: '左侧留白应落在被点击的那一块（${_describe(c)}）',
      );
      expect(c.selection.caret.offset, 0, reason: '左侧留白应落在行首（${_describe(c)}）');

      await _clickAt(tester, Offset(rect.right + 60, y));
      expect(
        c.selection.caret.blockIndex,
        i,
        reason: '右侧留白应落在被点击的那一块（${_describe(c)}）',
      );
      expect(
        c.selection.caret.offset,
        blocks[i].plainText.length,
        reason: '右侧留白应落在行尾（${_describe(c)}）',
      );
    }
  });

  testWidgets('从正文左侧留白起拖能选中下方块', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect first = tester.getRect(fields.at(0));
    final Rect last = tester.getRect(fields.at(2));
    final Offset from = Offset(first.left - 60, first.top + 4);
    final Offset to = Offset(last.center.dx, last.center.dy);

    final TestGesture drag = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await drag.addPointer(location: from);
    await tester.pump();
    await drag.down(from);
    await tester.pump();
    for (int i = 1; i <= 10; i++) {
      await drag.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pump();
    await drag.removePointer();
    await tester.pump();

    expect(
      c.selection.isCollapsed,
      isFalse,
      reason: '从留白起拖也应产生选区（${_describe(c)}）',
    );
    expect(c.selection.start.blockIndex, 0, reason: _describe(c));
    expect(c.selection.start.offset, 0, reason: '起点应在本块行首（${_describe(c)}）');
    expect(c.selection.end.blockIndex, 2, reason: '终点应到达第三块（${_describe(c)}）');
  });

  testWidgets('拖选纵向扫描时 extent 单调不递减', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect first = tester.getRect(fields.at(0));
    final Offset from = Offset(first.left - 60, first.top + 2);

    final TestGesture drag = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await drag.addPointer(location: from);
    await tester.pump();
    await drag.down(from);
    await tester.pump();

    DocumentPosition? previous;
    for (int i = 0; i < 3; i++) {
      final Rect rect = tester.getRect(fields.at(i));
      for (final double t in <double>[0.1, 0.5, 0.9]) {
        await drag.moveTo(Offset(rect.center.dx, rect.top + rect.height * t));
        await tester.pump(const Duration(milliseconds: 16));
        final DocumentPosition extent = c.selection.extent;
        if (previous != null) {
          expect(
            extent.compareTo(previous),
            greaterThanOrEqualTo(0),
            reason: '向下拖选 extent 不应回跳：$previous -> $extent（${_describe(c)}）',
          );
        }
        previous = extent;
      }
    }

    await drag.up();
    await tester.pump();
    await drag.removePointer();
    await tester.pump();
  });

  testWidgets('长文档滚动后点击视口顶部留白落在视口内首块', (WidgetTester tester) async {
    final List<BlockNode> blocks = <BlockNode>[
      for (int i = 0; i < 120; i++)
        TextBlockNode(
          id: 'p$i',
          inlines: <InlineNode>[InlineNode(text: '第 $i 段：$_long')],
        ),
    ];
    final NotemarkRichTextController c = await _pump(tester, blocks);
    final ScrollableState scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    scrollable.position.jumpTo(1800);
    await tester.pumpAndSettle();

    final Rect viewport = tester.getRect(find.byType(CustomScrollView));
    // 点击正文顶部留白（在 ListView 顶部内边距里，没有任何块覆盖）。
    await _clickAt(tester, Offset(viewport.center.dx, viewport.top + 6));
    final int byGeometry = c.selection.caret.blockIndex;

    final Rect? visible = _firstVisibleField(tester, viewport);
    expect(visible, isNotNull, reason: '滚动后应有完整可见的输入区');
    await _clickAt(tester, Offset(visible!.left - 60, visible.center.dy));
    final int byLive = c.selection.caret.blockIndex;

    expect(
      byGeometry,
      greaterThan(0),
      reason: '视口外定位不应回跳到文档首块（${_describe(c)}）',
    );
    expect(
      (byGeometry - byLive).abs(),
      lessThanOrEqualTo(1),
      reason: '累计高度定位应与真实几何一致：几何 $byGeometry，真实 $byLive',
    );
  });

  testWidgets('从同一块的左侧留白起拖能选中该块文字', (WidgetTester tester) async {
    // 红框区域（正文列外侧）起拖：以前块内拖选一律交给 TextField，而指针
    // 落在输入区外，TextField 拿不到拖动，选区拖不出来。现在外层接管。
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect first = tester.getRect(fields.at(0));
    final Offset from = Offset(first.left - 60, first.top + 4);
    final Offset to = Offset(first.center.dx, first.center.dy);

    final TestGesture drag = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await drag.addPointer(location: from);
    await tester.pump();
    await drag.down(from);
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await drag.moveTo(Offset.lerp(from, to, i / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pump();
    await drag.removePointer();
    await tester.pump();

    expect(
      c.selection.isCollapsed,
      isFalse,
      reason: '从留白起拖必须能选中文字（${_describe(c)}）',
    );
    expect(c.selection.start.blockIndex, 0, reason: _describe(c));
    expect(
      c.selection.end.blockIndex,
      0,
      reason: '拖到本块内应停在同一块（${_describe(c)}）',
    );
    expect(
      c.selection.end.offset,
      greaterThan(0),
      reason: '终点应在落点之后（${_describe(c)}）',
    );
  });

  testWidgets('选区底色由文档叠加层统一绘制，输入框原生选区透明', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    // 块内单块选区也要有叠加层：以前只有跨块才画。
    c.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(0, 8)),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('document-selection-a')),
      findsOneWidget,
      reason: '块内选区也必须由叠加层绘制',
    );

    final DefaultSelectionStyle style = tester.widget<DefaultSelectionStyle>(
      find
          .descendant(
            of: find.byType(NotemarkRichTextEditor),
            matching: find.byType(DefaultSelectionStyle),
          )
          .first,
    );
    expect(style.selectionColor?.a, 0, reason: '正文输入框的原生选区必须透明，否则与叠加层叠成两层');
  });

  testWidgets('编辑器与只读视图的选区行高一致（行内代码不拉低行高）', (
    WidgetTester tester,
  ) async {
    final List<BlockNode> blocks = <BlockNode>[
      TextBlockNode(
        id: 'a',
        inlines: <InlineNode>[
          const InlineNode(text: '普通文字 '),
          const InlineNode(text: 'inline_code()', marks: {InlineMark.code}),
          const InlineNode(text: ' 后面还有文字，让这一段折行，检查第二行的行高。'),
        ],
      ),
    ];
    final NotemarkRichTextController c = await _pump(tester, blocks);
    c.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 20)),
    );
    await tester.pumpAndSettle();

    // 输入框的取框口径必须与只读视图相同，否则同一片选区两边高度对不上。
    final List<RenderEditable> editables = <RenderEditable>[];
    void visit(RenderObject child) {
      if (child is RenderEditable) {
        editables.add(child);
        return;
      }
      child.visitChildren(visit);
    }

    tester.element(find.byType(NotemarkRichTextEditor)).renderObject!.visitChildren(
      visit,
    );
    expect(editables, isNotEmpty);
    for (final RenderEditable editable in editables) {
      expect(editable.selectionHeightStyle, AppSelectionGeometry.heightStyle);
      expect(editable.selectionWidthStyle, AppSelectionGeometry.widthStyle);
    }

    // 叠加层实际绘制的行盒高度必须一致。
    final Set<double> heights = <double>{};
    for (final RenderEditable editable in editables) {
      final List<Rect> rects = AppSelectionGeometry.lineRects(
        editable.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 20),
        ),
      );
      for (final Rect rect in rects) {
        heights.add(rect.height.roundToDouble());
      }
    }
    expect(heights.length, 1, reason: '块内每行高度必须一致（实际 $heights）');
  });

  testWidgets('分割线上下半穿透到相邻文字块且不绘制底色', (WidgetTester tester) async {
    final List<BlockNode> blocks = _withDivider();
    final NotemarkRichTextController c = await _pump(tester, blocks);
    final Finder divider = find.byType(Divider);
    final Rect rect = tester.getRect(divider);
    final double x = rect.center.dx;

    await _clickAt(tester, Offset(x, rect.top - 2));
    expect(
      c.selection.caret.blockIndex,
      0,
      reason: '分割线上半应落到上一块（${_describe(c)}）',
    );
    expect(
      c.selection.caret.offset,
      blocks[0].plainText.length,
      reason: _describe(c),
    );

    await _clickAt(tester, Offset(x, rect.bottom + 2));
    expect(
      c.selection.caret.blockIndex,
      2,
      reason: '分割线下半应落到下一块（${_describe(c)}）',
    );
    expect(c.selection.caret.offset, 0, reason: _describe(c));

    c.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 1)),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('document-selection-hr')),
      findsNothing,
      reason: '分割线不参与文字选择，不绘制底色',
    );
    expect(
      find.byKey(const ValueKey<String>('document-selection-a')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey<String>('document-selection-b')),
      findsOneWidget,
    );
  });
}
