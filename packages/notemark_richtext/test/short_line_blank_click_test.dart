import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 点击短行右侧空白时的光标落点。
///
/// 场景来自录屏：若干段落里有一行只填了左半，右侧留出大片空白。用户点击那片
/// 空白，光标必须出现在被点击的那一行，而不是相邻的行，也不是完全不出现。

/// 首行写满、末行只剩几个字的段落。
const String _wrapped =
    '这是一段很长的中文正文，用来确保它一定会在输入区里自动折行，'
    '折成好几行之后，最后一行只剩下很少的几个字，这样它的右侧就会留出'
    '一大片空白，而这片空白正是「没有完全填充的行」的右侧空白区域。';

/// 单行短段落：文字只占左半。
const String _shortLine = 'This is the most important finding.';

String _describe(NotemarkRichTextController c) {
  final DocumentSelection s = c.selection;
  return '${s.anchor.blockIndex}:${s.anchor.offset}->'
      '${s.extent.blockIndex}:${s.extent.offset}';
}

RenderEditable? _editableOf(WidgetTester tester, Finder field) {
  RenderEditable? found;
  void visit(RenderObject o) {
    if (found != null) return;
    if (o is RenderEditable) {
      found = o;
      return;
    }
    o.visitChildren(visit);
  }

  field.evaluate().first.findRenderObject()?.visitChildren(visit);
  return found;
}

/// 文字末尾的全局坐标（未换行时等于末行行尾）。
Offset _textEnd(WidgetTester tester, Finder field) {
  final RenderEditable editable = _editableOf(tester, field)!;
  final int length = (editable.text?.toPlainText() ?? '').length;
  final Rect caret = editable.getLocalRectForCaret(
    TextPosition(offset: length),
  );
  return MatrixUtils.transformPoint(
    editable.getTransformTo(null),
    caret.bottomLeft,
  );
}

/// 独立的单次点击：间隔足够长，不触发双击/三击识别器。
Future<void> _isolatedClick(WidgetTester tester, Offset at) async {
  await tester.pump(const Duration(milliseconds: 600));
  final TestGesture gesture = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await gesture.addPointer(location: at);
  await tester.pump();
  await gesture.down(at);
  await tester.pump(const Duration(milliseconds: 30));
  await gesture.up();
  await tester.pump();
  await gesture.removePointer();
  await tester.pump();
}

/// 目标块的输入区是否真的持有焦点。
///
/// 录屏里的症状是「点了没反应」：选区变了但屏幕上不出现文本光标。选区断言抓不
/// 住这种情况——输入框没拿到焦点时它依然能写入选区。必须同时验证焦点。
bool _hasFocus(WidgetTester tester, Finder field) =>
    tester.widget<TextField>(field).focusNode?.hasFocus ?? false;

Future<NotemarkRichTextController> _pump(
  WidgetTester tester,
  List<BlockNode> blocks,
) async {
  tester.view.physicalSize = const Size(1502, 1074);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(blocks),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    NotemarkDragScope(
      child: MaterialApp(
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

List<BlockNode> _blocks() => <BlockNode>[
  TextBlockNode(
    id: 'b0',
    inlines: <InlineNode>[InlineNode(text: _wrapped)],
  ),
  TextBlockNode(
    id: 'b1',
    inlines: <InlineNode>[InlineNode(text: _shortLine)],
  ),
  TextBlockNode(
    id: 'b2',
    inlines: <InlineNode>[InlineNode(text: _wrapped)],
  ),
];

void main() {
  testWidgets('点击单行短段落的右侧空白，光标落在本段行尾', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect target = tester.getRect(fields.at(1));
    final Offset end = _textEnd(tester, fields.at(1));
    expect(end.dx, lessThan(target.right - 100), reason: '该段应留出右侧空白');

    for (final double dx in <double>[5, 30, 120, 400]) {
      await _isolatedClick(tester, Offset(end.dx + dx, end.dy - 8));
      expect(
        c.selection.isCollapsed,
        isTrue,
        reason: '点击右侧空白应把选区折叠成光标（dx=$dx）',
      );
      expect(
        c.selection.caret.blockIndex,
        1,
        reason: '光标必须留在被点击的那一段（dx=$dx，实际 ${_describe(c)}）',
      );
      expect(
        c.selection.caret.offset,
        _shortLine.length,
        reason: '光标应停在该行行尾（dx=$dx，实际 ${_describe(c)}）',
      );
      expect(
        _hasFocus(tester, fields.at(1)),
        isTrue,
        reason: '被点击的输入区必须拿到焦点，否则屏幕上不出现光标（dx=$dx）',
      );
    }
  });

  testWidgets('点击折行段落末行的右侧空白，光标落在本段末行行尾', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect target = tester.getRect(fields.at(0));
    final Offset end = _textEnd(tester, fields.at(0));
    expect(end.dx, lessThan(target.right - 100), reason: '末行应留出右侧空白');

    for (final double dx in <double>[5, 40, 200, 500]) {
      await _isolatedClick(tester, Offset(end.dx + dx, end.dy - 8));
      expect(
        c.selection.isCollapsed && c.selection.caret.blockIndex == 0,
        isTrue,
        reason: '光标必须留在被点击的那一段（dx=$dx，实际 ${_describe(c)}）',
      );
      expect(
        c.selection.caret.offset,
        _wrapped.length,
        reason: '光标应停在末行行尾（dx=$dx，实际 ${_describe(c)}）',
      );
      expect(
        _hasFocus(tester, fields.at(0)),
        isTrue,
        reason: '被点击的输入区必须拿到焦点，否则屏幕上不出现光标（dx=$dx）',
      );
    }
  });

  testWidgets('点击行间留白不把光标夹进相邻段的行首或行尾', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect above = tester.getRect(fields.at(0));
    final Rect target = tester.getRect(fields.at(1));

    // 块 1 顶边之上的行间留白：归属按输入区真实矩形判定，应落在最近的输入区。
    final Offset gap = Offset(target.left + 60, target.top - 1);
    expect(gap.dy, greaterThan(above.bottom - 6));
    await _isolatedClick(tester, gap);
    expect(
      c.selection.isCollapsed,
      isTrue,
      reason: '点行间留白也必须换出光标（实际 ${_describe(c)}）',
    );
    expect(
      c.selection.caret.blockIndex,
      anyOf(0, 1),
      reason: '光标只能落在上下相邻的两段之一（实际 ${_describe(c)}）',
    );
  });

  testWidgets('拖选后连点右侧空白，第二次点击仍同步选区', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder fields = find.byType(TextField);
    final Rect first = tester.getRect(fields.at(0));
    final Offset end = _textEnd(tester, fields.at(1));

    // 跨块拖选。
    final TestGesture drag = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    final Offset from = first.topLeft + const Offset(20, 10);
    final Offset to =
        tester.getRect(fields.at(1)).topLeft + const Offset(60, 8);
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
    expect(c.selection.isCollapsed, isFalse, reason: '拖选应产生非折叠选区');

    // 同一指针连点两次右侧空白：第二次是「连击」，onTap 默认不回调。
    final Offset blank = Offset(end.dx + 40, end.dy - 8);
    final TestGesture taps = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await taps.addPointer(location: blank);
    await tester.pump();
    for (int i = 0; i < 2; i++) {
      await taps.moveTo(blank);
      await tester.pump(const Duration(milliseconds: 80));
      await taps.down(blank);
      await tester.pump(const Duration(milliseconds: 30));
      await taps.up();
      await tester.pump(const Duration(milliseconds: 80));
    }
    await taps.removePointer();
    await tester.pump();

    expect(
      c.selection.isCollapsed,
      isTrue,
      reason: '连点右侧空白后选区应折叠（实际 ${_describe(c)}）',
    );
    expect(
      c.selection.caret.blockIndex,
      1,
      reason: '光标必须留在被点击的那一段（实际 ${_describe(c)}）',
    );
    expect(
      _hasFocus(tester, fields.at(1)),
      isTrue,
      reason: '连点后被点击的输入区必须持有焦点（实际 ${_describe(c)}）',
    );
  });

  testWidgets('点击提示框右侧空白，光标按落点定位而不是回到块首', (WidgetTester tester) async {
    final NotemarkRichTextController c = await _pump(tester, <BlockNode>[
      TextBlockNode(
        id: 'callout',
        type: BlockType.callout,
        attributes: const BlockAttributes(calloutVariant: 'note'),
        inlines: <InlineNode>[InlineNode(text: _wrapped)],
      ),
    ]);
    final Finder fields = find.byType(TextField);
    final Offset end = _textEnd(tester, fields.first);

    await _isolatedClick(tester, Offset(end.dx + 40, end.dy - 8));
    expect(
      c.selection.isCollapsed,
      isTrue,
      reason: '点击提示框右侧空白必须换出光标（实际 ${_describe(c)}）',
    );
    expect(
      c.selection.caret.offset,
      _wrapped.length,
      reason:
          '光标应停在落点所在行的行尾，而不是被拽回块首'
          '（实际 ${_describe(c)}）',
    );
    expect(
      _hasFocus(tester, fields.first),
      isTrue,
      reason: '提示框输入区必须拿到焦点，否则屏幕上不出现光标',
    );
  });
}
