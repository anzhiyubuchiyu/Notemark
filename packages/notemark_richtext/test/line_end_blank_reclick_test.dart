import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 选中文字后，点击行末空白（以及该点附近）仍必须唤出光标。
///
/// 场景来自录屏与用户复述：拖选一段文字后点一下取消选区，再点同一处没有
/// 光标；块内横向拖选还只能选中一个字。两者同源——外层兜底点击识别器与
/// 选区叠加层都会在第一次更新选区时打断输入框自己的拖选手势。
const String _shortLine = 'This is the most important finding in the report.';
const String _secondLine = 'Second paragraph with a short tail.';
const String _wrapped =
    '这是一段很长的中文正文，用来确保它一定会在输入区里自动折行，'
    '折成好几行之后，最后一行只剩下很少的几个字，这样它的右侧就会留出'
    '一大片空白，而这片空白正是「没有完全填充的行」的右侧空白区域。';

List<BlockNode> _blocks() => <BlockNode>[
  TextBlockNode(id: 'b0', inlines: <InlineNode>[InlineNode(text: _shortLine)]),
  TextBlockNode(id: 'b1', inlines: <InlineNode>[InlineNode(text: _secondLine)]),
  TextBlockNode(id: 'b2', inlines: <InlineNode>[InlineNode(text: _wrapped)]),
];

String _selectionOf(NotemarkRichTextController c) {
  final DocumentSelection s = c.selection;
  return '${s.anchor.blockIndex}:${s.anchor.offset}->'
      '${s.extent.blockIndex}:${s.extent.offset}';
}

RenderEditable? _editableOf(Finder field) {
  RenderEditable? found;
  void visit(RenderObject object) {
    if (found != null) return;
    if (object is RenderEditable) {
      found = object;
      return;
    }
    object.visitChildren(visit);
  }

  field.evaluate().first.findRenderObject()?.visitChildren(visit);
  return found;
}

/// 行尾（本段文字末尾）的全局坐标。
Offset _textEnd(Finder field) {
  final RenderEditable editable = _editableOf(field)!;
  final int length = (editable.text?.toPlainText() ?? '').length;
  return MatrixUtils.transformPoint(
    editable.getTransformTo(null),
    editable.getLocalRectForCaret(TextPosition(offset: length)).bottomLeft,
  );
}

/// 该输入框此刻是否真的会画出文字光标。
///
/// 只看 [FocusNode.hasFocus] 不够：控制器选区已更新、底部状态栏也变了，但
/// 输入框没有进入光标态时屏幕上一片空白，正是用户报出的现象。
bool _caretShows(Finder field) {
  final TextField textField = field.evaluate().first.widget as TextField;
  final RenderEditable? editable = _editableOf(field);
  return (textField.focusNode?.hasFocus ?? false) &&
      (editable?.hasFocus ?? false) &&
      (editable?.showCursor.value ?? false);
}

/// 在光标常显模式下运行：输入框已聚焦时不会因为闪烁周期落在暗半程。
Future<void> _withDeterministicCaret(Future<void> Function() body) async {
  EditableText.debugDeterministicCursor = true;
  try {
    await body();
  } finally {
    EditableText.debugDeterministicCursor = false;
  }
}

/// 独立的单次点击：间隔足够长，不与上一次点击组成双击。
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

/// 在 [from] 与 [to] 之间多步拖动，逐帧推进，模拟真实拖选。
Future<void> _drag(
  WidgetTester tester,
  Offset from,
  Offset to, {
  int steps = 12,
}) async {
  final TestGesture drag = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
  );
  await drag.addPointer(location: from);
  await tester.pump();
  await drag.down(from);
  await tester.pump();
  for (int i = 1; i <= steps; i++) {
    await drag.moveTo(Offset.lerp(from, to, i / steps)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await drag.up();
  await tester.pump();
  await drag.removePointer();
  await tester.pump();
}

void main() {
  testWidgets('块内横向拖选能连续扩展，不只在第一帧选中一个字', (
    WidgetTester tester,
  ) async {
    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder field = find.byType(TextField).at(1);
    final Rect rect = tester.getRect(field);
    final Offset from = rect.topLeft + const Offset(12, 10);
    final Offset to = rect.topLeft + const Offset(300, 10);
    await _drag(tester, from, to, steps: 8);

    final DocumentSelection selection = c.selection;
    expect(selection.isCollapsed, isFalse, reason: '拖选必须产生非折叠选区');
    expect(selection.start.blockIndex, 1);
    expect(selection.end.blockIndex, 1);
    expect(
      selection.end.offset,
      greaterThan(10),
      reason: '横向拖过 288 像素必须连续扩展到多个字符（实际 ${_selectionOf(c)}）',
    );
  });

  testWidgets('拖选后点行末空白取消选区，再点同一处能唤出光标', (
    WidgetTester tester,
  ) async {
    await _withDeterministicCaret(() async {
      final NotemarkRichTextController c = await _pump(tester, _blocks());
      final Finder field = find.byType(TextField).at(1);
      final Rect rect = tester.getRect(field);

      await _drag(
        tester,
        rect.topLeft + const Offset(12, 10),
        rect.topLeft + const Offset(200, 10),
      );
      expect(c.selection.isCollapsed, isFalse, reason: '先制造一段选区');

      final Offset end = _textEnd(field);
      final Offset blank = Offset(end.dx + 40, end.dy - 8);

      // 第一次：取消选区。
      await _isolatedClick(tester, blank);
      expect(
        c.selection.isCollapsed,
        isTrue,
        reason: '点行末空白应折叠选区（实际 ${_selectionOf(c)}）',
      );
      expect(_caretShows(field), isTrue, reason: '取消选区的这一下也必须留住光标');

      // 第二次、第三次：同一处必须照样唤出光标。
      for (int i = 0; i < 2; i++) {
        await _isolatedClick(tester, blank);
        expect(
          c.selection.caret.blockIndex,
          1,
          reason: '光标必须留在被点击的这一行（实际 ${_selectionOf(c)}）',
        );
        expect(
          c.selection.caret.offset,
          _secondLine.length,
          reason: '光标应停在该行行尾（实际 ${_selectionOf(c)}）',
        );
        expect(_caretShows(field), isTrue, reason: '第 ${i + 2} 次点击必须出光标');
      }

      // 取消选中点附近的一小块区域（行尾左侧与右侧各几像素）同样要出光标。
      for (final double dx in <double>[-6, 2, 6, 20]) {
        await _isolatedClick(tester, Offset(blank.dx + dx, blank.dy));
        expect(
          c.selection.caret.blockIndex,
          1,
          reason: '取消点附近 dx=$dx 仍应落在本行（实际 ${_selectionOf(c)}）',
        );
        expect(_caretShows(field), isTrue, reason: '取消点附近 dx=$dx 必须出光标');
      }

      // 直接点这一行的文字上也要出光标。
      await _isolatedClick(tester, rect.topLeft + const Offset(30, 10));
      expect(
        c.selection.caret.blockIndex,
        1,
        reason: '点本行文字必须把光标放到本行（实际 ${_selectionOf(c)}）',
      );
      expect(_caretShows(field), isTrue, reason: '点本行文字必须出光标');
    });
  });

  testWidgets('跨块选区取消后，点任一保留段的行末空白也出光标', (
    WidgetTester tester,
  ) async {
    await _withDeterministicCaret(() async {
      final NotemarkRichTextController c = await _pump(tester, _blocks());
      final Finder first = find.byType(TextField).at(0);
      final Finder third = find.byType(TextField).at(2);
      final Rect r0 = tester.getRect(first);
      final Rect r2 = tester.getRect(third);
      await _drag(
        tester,
        r0.topLeft + const Offset(20, 10),
        r2.topLeft + const Offset(260, 10),
      );
      expect(c.selection.isCollapsed, isFalse);
      expect(c.selection.start.blockIndex, 0);
      expect(c.selection.end.blockIndex, 2);

      // 选区内部的一行：点它的行末空白两次，两次都必须出光标。
      final Finder middle = find.byType(TextField).at(1);
      final Rect r1 = tester.getRect(middle);
      final Offset blank = Offset(r1.right - 60, r1.center.dy);
      for (int i = 0; i < 2; i++) {
        await _isolatedClick(tester, blank);
        expect(
          c.selection.caret.blockIndex,
          1,
          reason: '光标应落在被点击的中间行（实际 ${_selectionOf(c)}）',
        );
        expect(_caretShows(middle), isTrue, reason: '第 ${i + 1} 次点击必须出光标');
      }
    });
  });

  testWidgets('从留白起拖的跨块选区在抬头后交给输入框真实选中态并可 Ctrl+C', (
    WidgetTester tester,
  ) async {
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

    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder first = find.byType(TextField).at(0);
    final Rect r0 = tester.getRect(first);
    // 行首槽位（正文列内、输入区外）起拖：全程没有输入框拿到焦点。
    final Offset from = Offset(r0.left - 10, r0.center.dy);
    final Offset to = Offset(
      tester.getRect(find.byType(TextField).at(2)).left + 220,
      tester.getRect(find.byType(TextField).at(2)).center.dy,
    );
    await _drag(tester, from, to);

    expect(c.selection.isCollapsed, isFalse, reason: '必须形成跨块选区');
    expect(c.selection.start.blockIndex, 0);
    expect(c.selection.end.blockIndex, 2);

    // 抬头后必须有输入框承接焦点，且它自己的原生选区是真实的非折叠范围。
    final List<TextField> fields = tester.widgetList<TextField>(
      find.byType(TextField),
    ).toList();
    final TextField focused = fields.firstWhere(
      (TextField field) => field.focusNode?.hasFocus ?? false,
      orElse: () => throw StateError('跨块拖选抬头后没有任何输入框持有焦点'),
    );
    final TextSelection native = focused.controller!.selection;
    expect(
      native.isValid && !native.isCollapsed,
      isTrue,
      reason: '聚焦输入框必须持有本段真实选区，外部工具才能看到选中态（实际 $native）',
    );

    // 外部划词工具模拟 Ctrl+C：应拿到整段跨块选中文本。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(copied ?? '', contains('report'));
    expect(copied ?? '', contains('中文正文'));
  });

  testWidgets('块内拖选后模拟 Ctrl+C，剪贴板得到可见选中的整段文字', (
    WidgetTester tester,
  ) async {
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

    final NotemarkRichTextController c = await _pump(tester, _blocks());
    final Finder field = find.byType(TextField).at(0);
    final Rect rect = tester.getRect(field);
    await _drag(
      tester,
      rect.topLeft + const Offset(40, 12),
      rect.topLeft + const Offset(260, 12),
    );
    final String visible = c.selectedText();
    expect(visible.length, greaterThan(6), reason: '拖选必须真地覆盖多个字');
    expect(copied, isNull);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(
      copied,
      visible,
      reason: '外部工具模拟 Ctrl+C 必须得到屏幕上看到的那一段文字',
    );
  });
}