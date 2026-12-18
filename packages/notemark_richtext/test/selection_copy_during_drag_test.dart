import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import 'windows_selection.dart';

/// 外部取词工具在拖选**期间**就发 Ctrl+C 的场景。
///
/// 划词翻译的鼠标钩子在系统派发 `WM_LBUTTONUP` 之前就拿到事件，它模拟的
/// Ctrl+C 往往比编辑器处理完抬手更早到达。从正文留白或行间起拖的跨块选区
/// 全程没有输入框持有焦点，那一刻按键落不到编辑器的快捷键链上，剪贴板保持
/// 旧内容——这是「取词时灵时不灵」剩下的那一半。
const String _first = 'This is the most important finding in the report.';
const String _second = 'Second paragraph with a short tail.';
const String _third = 'Third paragraph keeps the selection long enough.';

List<BlockNode> _blocks() => <BlockNode>[
  TextBlockNode(id: 'b0', inlines: <InlineNode>[InlineNode(text: _first)]),
  TextBlockNode(id: 'b1', inlines: <InlineNode>[InlineNode(text: _second)]),
  TextBlockNode(id: 'b2', inlines: <InlineNode>[InlineNode(text: _third)]),
];

Future<NotemarkRichTextController> _pump(
  WidgetTester tester, {
  void Function(String html, String text)? onWrite,
}) async {
  tester.view.physicalSize = const Size(1502, 1074);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(_blocks()),
  );
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    NotemarkDragScope(
      child: MaterialApp(
        home: Scaffold(
          body: NotemarkRichTextEditor(
            controller: controller,
            showToolbar: false,
            onWriteRichClipboard: onWrite == null
                ? null
                : (String html, String text) async => onWrite(html, text),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return controller;
}

/// 从 [from] 拖到 [to]，在**抬手之前**回调 [duringDrag]，模拟外部工具提前发键。
Future<void> _dragThenPaste(
  WidgetTester tester, {
  required Offset from,
  required Offset to,
  required Future<void> Function() duringDrag,
}) async {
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
  // 手指还按着：外部工具此时就发 Ctrl+C。
  await duringDrag();
  await tester.pump();
  await drag.up();
  await tester.pump();
  await drag.removePointer();
  await tester.pump();
}

Future<void> _pressCopy(WidgetTester tester, {bool insert = false}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(
    insert ? LogicalKeyboardKey.insert : LogicalKeyboardKey.keyC,
  );
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  testWidgets('Windows 跨块拖选与交回输入框后均提供同一完整选区，失焦不再提供', (tester) async {
    final written = <String>[];
    final controller = await _pump(
      tester,
      onWrite: (_, text) => written.add(text),
    );
    final fields = find.byType(TextField);
    final first = tester.getRect(fields.first);
    final last = tester.getRect(fields.at(2));
    late String selected;
    await _dragThenPaste(
      tester,
      from: Offset(first.left - 10, first.center.dy),
      to: Offset(last.left + 240, last.center.dy),
      duringDrag: () async {
        selected = controller.selectedText();
        expect(selected, contains(_second));
        expect(focusedSelectionText(), selected);
        expect(written, isEmpty);
        await _pressCopy(tester, insert: true);
        expect(written, [selected]);
      },
    );
    expect(focusedSelectionText(), selected);
    await _pressCopy(tester, insert: true);
    expect(written, [selected, selected]);
    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pumpAndSettle();
    expect(focusedSelectionText(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows 从输入框反向跨段拖选，再回到单段时恢复原生选区', (tester) async {
    final written = <String>[];
    final controller = await _pump(
      tester,
      onWrite: (_, text) => written.add(text),
    );
    final fields = find.byType(TextField);
    final first = tester.getRect(fields.first);
    final last = tester.getRect(fields.at(2));
    await tester.tapAt(last.centerLeft + const Offset(120, 0));
    await tester.pump();
    await _dragThenPaste(
      tester,
      from: last.centerLeft + const Offset(240, 0),
      to: first.centerLeft + const Offset(20, 0),
      duringDrag: () async {
        expect(focusedSelectionText(), contains(_second));
        expect(focusedSelectionText(), controller.selectedText());
      },
    );
    final selected = focusedSelectionText();
    expect(selected, contains(_second));
    expect(written, isEmpty);
    await _pressCopy(tester);
    expect(written, [selected]);
    await tester.tapAt(first.centerLeft + const Offset(50, 0));
    await tester.pumpAndSettle();
    expect(focusedSelectionText(), isNull);
    final field = tester.widget<TextField>(fields.first);
    field.controller!.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 4,
    );
    await tester.pump();
    expect(focusedSelectionText(), _first.substring(0, 4));
    expect(field.focusNode!.hasPrimaryFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('拖选尚未抬手时收到 Ctrl+C，也能把整段选中文字写入剪贴板', (
    WidgetTester tester,
  ) async {
    final List<String> written = <String>[];
    final NotemarkRichTextController c = await _pump(
      tester,
      onWrite: (String html, String text) => written.add(text),
    );
    final Finder fields = find.byType(TextField);
    final Rect r0 = tester.getRect(fields.at(0));
    final Rect r2 = tester.getRect(fields.at(2));
    // 行首槽位（正文列内、输入区外）起拖：全程没有输入框拿到焦点。
    await _dragThenPaste(
      tester,
      from: Offset(r0.left - 10, r0.center.dy),
      to: Offset(r2.left + 240, r2.center.dy),
      duringDrag: () => _pressCopy(tester),
    );

    expect(c.selection.isCollapsed, isFalse, reason: '拖选应形成跨块选区');
    expect(
      written,
      isNotEmpty,
      reason: '拖动期间收到的 Ctrl+C 必须把当前选区写进剪贴板（外部取词工具靠它取词）',
    );
    expect(written.first, contains('report'), reason: '首块文字必须在复制内容里');
    expect(written.first, contains('Third paragraph'), reason: '末块文字必须在复制内容里');
  });

  testWidgets('拖选期间与抬手之后各收到一次 Ctrl+C，只写一次剪贴板', (
    WidgetTester tester,
  ) async {
    final List<String> written = <String>[];
    final NotemarkRichTextController c = await _pump(
      tester,
      onWrite: (String html, String text) => written.add(text),
    );
    final Finder fields = find.byType(TextField);
    final Rect r0 = tester.getRect(fields.at(0));
    final Rect r2 = tester.getRect(fields.at(2));
    await _dragThenPaste(
      tester,
      from: Offset(r0.left - 10, r0.center.dy),
      to: Offset(r2.left + 240, r2.center.dy),
      duringDrag: () => _pressCopy(tester),
    );
    final int duringDragWrites = written.length;
    await _pressCopy(tester);
    await tester.pumpAndSettle();

    expect(c.selection.isCollapsed, isFalse);
    expect(
      written.length,
      duringDragWrites + 1,
      reason: '抬手后的一次 Ctrl+C 应当再写一次；但不能因为两处处理器同时生效而写两遍',
    );
  });

  testWidgets('只读编辑器拖选期间同样接管 Ctrl+C', (WidgetTester tester) async {
    final List<String> written = <String>[];
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(_blocks()),
    );
    addTearDown(controller.dispose);
    tester.view.physicalSize = const Size(1502, 1074);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      NotemarkDragScope(
        child: MaterialApp(
          home: Scaffold(
            body: NotemarkRichTextEditor(
              controller: controller,
              readOnly: true,
              showToolbar: false,
              onWriteRichClipboard: (String html, String text) async =>
                  written.add(text),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final Rect r0 = tester.getRect(find.byType(TextField).at(0));
    final TestGesture drag = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await drag.addPointer(location: Offset(r0.left - 10, r0.center.dy));
    await tester.pump();
    await drag.down(Offset(r0.left - 10, r0.center.dy));
    await tester.pump();
    for (int i = 1; i <= 8; i++) {
      await drag.moveTo(
        Offset(r0.left - 10 + i * 20, r0.center.dy + i * 12),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await _pressCopy(tester);
    await drag.up();
    await tester.pump();
    await drag.removePointer();
    await tester.pump();

    expect(
      written,
      isNotEmpty,
      reason: '只读只禁编辑动作，复制照常；否则只读视图里选中的内容拿不出去',
    );
  });
}
