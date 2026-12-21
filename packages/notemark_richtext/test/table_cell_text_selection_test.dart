import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

import 'windows_selection.dart';

TableModel _table() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'abcdef')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'ghijkl')]),
    ],
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'mnopqr')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'stuvwx')]),
    ],
  ],
  headerRows: 1,
);

NotemarkRichTextController _controller() {
  final NotemarkRichTextController controller = NotemarkRichTextController(
    document: RichTextDocument.of(<BlockNode>[
      TableBlockNode(id: 'tb', table: _table()),
    ]),
  );
  addTearDown(controller.dispose);
  return controller;
}

Widget _page(NotemarkRichTextController controller, {required bool readOnly}) =>
    MaterialApp(
      theme: NotemarkTheme.light(),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 720,
            height: 420,
            child: NotemarkRichTextEditor(
              controller: controller,
              readOnly: readOnly,
              showToolbar: false,
            ),
          ),
        ),
      ),
    );

Finder _cell(int row, int column) =>
    find.byKey(ValueKey<String>('table-cell-tb-$row-$column'));

TextField _field(WidgetTester tester, int row, int column) =>
    tester.widget<TextField>(
      find.byKey(ValueKey<String>('table-cell-field-$row-$column-tb')),
    );

TextSelection _selection(WidgetTester tester, int row, int column) =>
    _field(tester, row, column).controller!.selection;

WidgetStatesController _rowButtonStates(WidgetTester tester) => tester
    .widget<InkWell>(
      find.ancestor(of: find.text('行'), matching: find.byType(InkWell)).first,
    )
    .statesController!;

bool _isCellHovered(WidgetTester tester, int row, int column) => tester
    .widget<InputDecorator>(
      find.descendant(
        of: _cell(row, column),
        matching: find.byType(InputDecorator),
      ),
    )
    .isHovering;

List<String?> _captureClipboard() {
  final List<String?> written = <String?>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          written.add(
            (call.arguments as Map<Object?, Object?>)['text'] as String?,
          );
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return written;
}

Future<void> _pressCopy(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// 从 [from] 拖到 [to]，中途按帧移动，模拟真实鼠标拖选。
Future<void> _drag(WidgetTester tester, Offset from, Offset to) async {
  final TestGesture gesture = await tester.startGesture(
    from,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  for (int i = 1; i <= 10; i++) {
    await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Windows 只暴露跨格完整选区而不是锚点格，单击后清空', (tester) async {
    final clipboard = _captureClipboard();
    await tester.pumpWidget(_page(_controller(), readOnly: true));
    await tester.pumpAndSettle();
    final first = tester.getRect(_cell(0, 0));
    final last = tester.getRect(_cell(1, 1));
    await _drag(
      tester,
      first.centerLeft + const Offset(20, 0),
      last.centerRight - const Offset(16, 0),
    );
    expect(clipboard, isEmpty);
    final text = focusedSelectionText();
    expect(text, contains('\t'));
    expect(text, contains('\n'));
    await _pressCopy(tester);
    expect(clipboard, [text]);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.insert);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(clipboard, [text, text]);
    await tester.tap(_cell(0, 0));
    await tester.pumpAndSettle();
    expect(focusedSelectionText(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('合并错误只显示在当前表，删行后不允许继续操作旧选区', (tester) async {
    final controller = NotemarkRichTextController(
      document: RichTextDocument.of([
        TableBlockNode(
          id: 'tb',
          table: _table()
              .mergeCells(startRow: 0, startColumn: 0, endRow: 0, endColumn: 1)
              .table!,
        ),
        TableBlockNode(id: 'other', table: _table()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();
    await _drag(
      tester,
      tester.getCenter(_cell(0, 0)),
      tester.getCenter(_cell(1, 1)),
    );
    expect(find.text('合并'), findsNWidgets(2));
    await tester.tap(find.text('合并').first);
    await tester.pumpAndSettle();
    final notice = find.text('选区包含已合并的单元格，请先拆分。');
    expect(notice, findsOneWidget);
    expect(
      tester.getTopLeft(notice).dy,
      lessThan(tester.getTopLeft(_cell(0, 0)).dy),
    );
    await tester.tap(find.text('末行').first);
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
    expect(_selection(tester, 0, 0).isCollapsed, isTrue);
    await tester.tap(find.text('合并').first);
    await tester.pumpAndSettle();
    expect(find.text('合并范围超出表格边界。'), findsNothing);
  });

  for (final readOnly in [true, false]) {
    testWidgets('表格右键复制与 Ctrl+C 使用相同跨格选区（只读：$readOnly）', (tester) async {
      final clipboard = _captureClipboard();
      final controller = _controller();
      await tester.pumpWidget(_page(controller, readOnly: readOnly));
      await tester.pumpAndSettle();
      final first = tester.getRect(_cell(0, 0));
      final second = tester.getRect(_cell(0, 1));
      await _drag(
        tester,
        Offset(first.left + 20, first.center.dy),
        Offset(second.right - 16, second.center.dy),
      );
      await _pressCopy(tester);
      expect(clipboard.single, contains('\t'));
      await tester.tapAt(
        first.center,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();
      expect(clipboard, [clipboard.first, clipboard.first]);
      expect(controller.canUndo, isFalse);
    });
  }

  testWidgets('单元格右键剪切只删除格内选中文字', (tester) async {
    final clipboard = _captureClipboard();
    final controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();
    final cell = tester.getRect(_cell(0, 0));
    await tester.tapAt(cell.center);
    await tester.pump();
    _field(tester, 0, 0).controller!.selection = const TextSelection(
      baseOffset: 1,
      extentOffset: 4,
    );
    await tester.pump();
    await tester.tapAt(
      cell.center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('剪切'));
    await tester.pumpAndSettle();
    expect(clipboard, ['bcd']);
    expect(_field(tester, 0, 0).controller!.text, 'aef');
    expect(_field(tester, 0, 1).controller!.text, 'ghijkl');
    expect(controller.undo(), isTrue);
    await tester.pump();
    expect(_field(tester, 0, 0).controller!.text, 'abcdef');
  });

  testWidgets('编辑：单击单元格落在具体字符位置，不是整格选中', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(_cell(0, 0));
    await tester.tapAt(Offset(cell.right - 14, cell.center.dy));
    await tester.pumpAndSettle();

    final TextSelection selection = _selection(tester, 0, 0);
    expect(selection.isCollapsed, isTrue, reason: '单击只定位光标，不选整格');
    expect(
      selection.baseOffset,
      greaterThan(0),
      reason: '光标要落在点中的字符位置，而不是被拽到格首',
    );
  });

  testWidgets('编辑：格内拖选经过表格按钮不触发悬停，松开后可悬停和点击', (tester) async {
    final controller = _controller();
    await tester.pumpWidget(
      NotemarkDragScope(child: _page(controller, readOnly: false)),
    );
    await tester.pumpAndSettle();
    final states = _rowButtonStates(tester);
    final target = tester.getCenter(find.text('行'));
    final drag = await tester.startGesture(
      tester.getRect(_cell(0, 0)).centerLeft + const Offset(14, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(tester.getCenter(_cell(0, 1)));
    await tester.pump();
    expect(_isCellHovered(tester, 0, 1), isFalse);
    await drag.moveTo(target);
    await tester.pump();
    expect(states.value, isNot(contains(WidgetState.hovered)));
    await drag.up();
    await tester.pumpAndSettle();
    expect(_selection(tester, 0, 1).isCollapsed, isFalse);
    expect(states.value, contains(WidgetState.hovered));
    await drag.down(target);
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    expect(_cell(2, 0), findsOneWidget);
  });

  testWidgets('编辑：从正文快速拖进表格不触发按钮悬停，取消后输入框恢复悬停', (tester) async {
    final controller = NotemarkRichTextController(
      document: RichTextDocument.of([
        TextBlockNode(
          id: 'p',
          inlines: const [InlineNode(text: '上方正文')],
        ),
        TableBlockNode(id: 'tb', table: _table()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();
    final states = _rowButtonStates(tester);
    bool entered = false;
    states.addListener(() {
      if (states.value.contains(WidgetState.hovered)) entered = true;
    });
    final drag = await tester.startGesture(
      tester.getRect(find.byType(TextField).first).centerLeft +
          const Offset(10, 0),
      kind: PointerDeviceKind.mouse,
    );
    // 按下与首次移动之间不保证有一帧重建，不能先触发进入事件再撤回。
    await drag.moveTo(tester.getCenter(find.text('行')));
    await drag.moveTo(tester.getCenter(_cell(0, 0)));
    await tester.pump();
    expect(entered, isFalse);
    expect(_isCellHovered(tester, 0, 0), isFalse);
    expect(controller.selectedText(), contains('stuvwx'));
    await drag.cancel();
    await tester.pumpAndSettle();
    expect(NotemarkDragSession.isSuppressing, isFalse);
    expect(_isCellHovered(tester, 0, 0), isTrue);
  });

  testWidgets('编辑：单元格内部拖选得到字符选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(_cell(0, 0));
    await _drag(
      tester,
      Offset(cell.left + 12, cell.center.dy),
      Offset(cell.right - 14, cell.center.dy),
    );

    final TextSelection selection = _selection(tester, 0, 0);
    expect(selection.isCollapsed, isFalse, reason: '格内拖动应形成字符选区');
    expect(selection.end - selection.start, greaterThan(1));
  });

  testWidgets('编辑：格内拖动只选字符，不铺整格底色', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(_cell(0, 0));
    await _drag(
      tester,
      Offset(cell.left + 12, cell.center.dy),
      Offset(cell.right - 14, cell.center.dy),
    );

    final Container container = tester.widget<Container>(_cell(0, 0));
    final Color? color = (container.decoration! as BoxDecoration).color;
    final Color highlight = AppSelectionStyle.cellBackground(
      tester.element(_cell(0, 0)),
    );
    expect(
      color?.toARGB32(),
      isNot(highlight.toARGB32()),
      reason: '格内选字时整格不该铺上行列选区的底色，否则看起来像选中效果消失',
    );
    expect(_selection(tester, 0, 0).isCollapsed, isFalse, reason: '格内字符选区仍在');
  });

  testWidgets('编辑：跨格拖选时锚点格保持展开选区，不再挂输入光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 20, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    expect(
      _selection(tester, 0, 0).isCollapsed,
      isFalse,
      reason: '锚点格必须是展开的选区：折叠时输入光标会重新出现',
    );
    expect(
      _selection(tester, 0, 1).isCollapsed,
      isFalse,
      reason: '跨到的那一格同样要有字符选区',
    );
  });

  for (final bool readOnly in <bool>[false, true]) {
    final String mode = readOnly ? '只读' : '编辑';

    testWidgets('$mode：跨单元格拖选把经过的文字一并选中并可复制', (WidgetTester tester) async {
      final List<String?> clipboard = _captureClipboard();
      final NotemarkRichTextController controller = _controller();
      await tester.pumpWidget(_page(controller, readOnly: readOnly));
      await tester.pumpAndSettle();

      final Rect first = tester.getRect(_cell(0, 0));
      final Rect second = tester.getRect(_cell(0, 1));
      await _drag(
        tester,
        Offset(first.left + 20, first.center.dy),
        Offset(second.right - 16, second.center.dy),
      );

      expect(
        _selection(tester, 0, 0).isCollapsed,
        isFalse,
        reason: '$mode 下起点格要有字符选区',
      );
      expect(
        _selection(tester, 0, 1).isCollapsed,
        isFalse,
        reason: '$mode 下经过的格要接着选中，而不是只停在起点格',
      );

      await _pressCopy(tester);
      await tester.pumpAndSettle();

      expect(clipboard, isNotEmpty, reason: '$mode 下 Ctrl+C 要写出表格选区');
      final String text = clipboard.last!;
      expect(text, contains('\t'), reason: '同一行两个格之间按制表符拼接');
      expect(text, contains('gh'), reason: '$mode 下复制内容要包含第二格里被拖过的文字：$text');
      expect(text, isNot(contains('stuvwx')), reason: '没被拖过的行不应进入复制内容：$text');
    });
  }

  testWidgets('编辑：点编辑区以外的控件会收起表格选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Listener(
            // 模拟应用根：整棵树包一层指针广播。
            behavior: HitTestBehavior.translucent,
            onPointerDown: NotemarkPointerSignal.instance.dispatchDown,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 不可聚焦的控件：点它不会让编辑器失焦，清理只能来自
                // 应用级的指针广播。
                Align(
                  alignment: Alignment.centerLeft,
                  child: GestureDetector(
                    onTap: () {},
                    child: Container(
                      width: 120,
                      height: 36,
                      color: const Color(0xFFEEEEEE),
                      alignment: Alignment.center,
                      child: const Text('别处区域'),
                    ),
                  ),
                ),
                SizedBox(
                  height: 360,
                  child: NotemarkRichTextEditor(
                    controller: controller,
                    showToolbar: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 20, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    Color? cellColor(int row, int column) {
      final Container container = tester.widget<Container>(_cell(row, column));
      return (container.decoration! as BoxDecoration).color;
    }

    final Color highlight = AppSelectionStyle.cellBackground(
      tester.element(_cell(0, 0)),
    );
    expect(
      cellColor(0, 0)?.toARGB32(),
      highlight.toARGB32(),
      reason: '前提：跨格选区把格子铺上了行列选区色',
    );

    await tester.tap(find.text('别处区域'));
    await tester.pumpAndSettle();

    expect(
      cellColor(0, 0)?.toARGB32(),
      isNot(highlight.toARGB32()),
      reason: '点了编辑区以外的位置，表格的行列选区要一起收起',
    );
  });

  testWidgets('编辑：应用别处的按下会收起表格选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 20, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    Color? cellColor() {
      final Container container = tester.widget<Container>(_cell(0, 0));
      return (container.decoration! as BoxDecoration).color;
    }

    final Color highlight = AppSelectionStyle.cellBackground(
      tester.element(_cell(0, 0)),
    );
    expect(
      cellColor()?.toARGB32(),
      highlight.toARGB32(),
      reason: '前提：跨格选区把格子铺上了行列选区色',
    );

    // 应用根在窗口任何位置按下都会发这条广播；落点在表外就该收起。
    NotemarkPointerSignal.instance.dispatchDown(
      const PointerDownEvent(position: Offset(9999, 9999)),
    );
    await tester.pumpAndSettle();

    expect(
      cellColor()?.toARGB32(),
      isNot(highlight.toARGB32()),
      reason: '表格之外的按下要收起行列选区',
    );
  });

  testWidgets('编辑：跨格拖选期间起点格不画输入光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 20, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    final EditableTextState anchor = tester.state<EditableTextState>(
      find.descendant(of: _cell(0, 0), matching: find.byType(EditableText)),
    );
    expect(
      anchor.renderEditable.showCursor.value,
      isFalse,
      reason: '切到跨格选择时插入符要消失：此时选区不是格内的一个插入点',
    );
    expect(
      anchor.renderEditable.selection?.isCollapsed,
      isFalse,
      reason: '起点格应有展开选区占位，光标不在这格上的某一点',
    );
  });

  testWidgets('编辑：跨格拖选结束后单击仍能定位到具体字符', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 20, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    // 抬起后把交互式选区还给单元格：下一次单击又能落到字符位置。
    final Rect target = tester.getRect(_cell(0, 1));
    await tester.tapAt(Offset(target.right - 14, target.center.dy));
    await tester.pumpAndSettle();
    final EditableTextState clicked = tester.state<EditableTextState>(
      find.descendant(of: _cell(0, 1), matching: find.byType(EditableText)),
    );
    expect(clicked.widget.controller.selection.isCollapsed, isTrue);
    expect(clicked.renderEditable.showCursor.value, isTrue);
    expect(
      clicked.widget.controller.selection.baseOffset,
      greaterThan(0),
      reason: '光标落回点中的字符，而不是格首',
    );
  });

  testWidgets('编辑：正文光标在进入表格跨格选择时消失', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '正文一段')],
        ),
        TableBlockNode(id: 'tb', table: _table()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    // 先点正文：输入光标停在正文里。
    final Rect paragraphRect = tester.getRect(find.byType(TextField).first);
    await tester.tapAt(
      Offset(paragraphRect.left + 20, paragraphRect.center.dy),
    );
    await tester.pumpAndSettle();
    final EditableTextState paragraph = tester.state<EditableTextState>(
      find.byType(EditableText).first,
    );
    expect(paragraph.widget.focusNode.hasFocus, isTrue);
    expect(paragraph.widget.controller.selection.isCollapsed, isTrue);

    // 再从格子内边距拖到邻格：这是「整格框选」的起手位置，起点压在留白上
    // 时输入框自己拿不到焦点，正文光标会一直亮着。
    final Rect first = tester.getRect(_cell(0, 0));
    final Rect second = tester.getRect(_cell(0, 1));
    await _drag(
      tester,
      Offset(first.left + 3, first.center.dy),
      Offset(second.right - 16, second.center.dy),
    );

    expect(
      paragraph.widget.focusNode.hasFocus,
      isFalse,
      reason: '进入表格跨格选择后，正文不再是当前操作对象，光标不该继续闪',
    );
    final EditableTextState anchor = tester.state<EditableTextState>(
      find.descendant(of: _cell(0, 0), matching: find.byType(EditableText)),
    );
    expect(anchor.widget.focusNode.hasFocus, isTrue, reason: '焦点收到起点格');
    expect(
      anchor.widget.controller.selection.isCollapsed,
      isFalse,
      reason: '起点格是展开选区，不会画插入符',
    );
  });

  testWidgets('编辑：跨行跨列拖选按行列矩形整格复制', (WidgetTester tester) async {
    final List<String?> clipboard = _captureClipboard();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'tb',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '甲乙')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: '丙丁')]),
              ],
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '戊己')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: '庚辛')]),
              ],
            ],
          ),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();
    final Rect first = tester.getRect(_cell(0, 0));
    final Rect last = tester.getRect(_cell(1, 1));
    await _drag(
      tester,
      Offset(first.left + 16, first.center.dy),
      Offset(last.left + 18, last.center.dy),
    );
    await _pressCopy(tester);
    await tester.pumpAndSettle();

    final String text = clipboard.last!;
    expect(text.split('\n').length, 2, reason: '跨行时行间用换行拼接：$text');
    // 跨格拖选整格取：拖过的格整格进剪贴板，端点格不按字符截半格。
    expect(text, '甲乙\t丙丁\n戊己\t庚辛', reason: '整片矩形的格整格复制：$text');
  });

  for (final bool readOnly in <bool>[false, true]) {
    final String mode = readOnly ? '只读' : '编辑';

    testWidgets('$mode：从格子内边距起拖仍能在这一格里选字', (WidgetTester tester) async {
      final NotemarkRichTextController controller = _controller();
      await tester.pumpWidget(_page(controller, readOnly: readOnly));
      await tester.pumpAndSettle();

      // 起点压在格子左侧内边距上：这里没有字形，输入框拿不到这次按下，
      // 格内选字必须由表格层接起来，否则一次拖选什么都不选。
      final Rect cell = tester.getRect(_cell(0, 0));
      await _drag(
        tester,
        Offset(cell.left + 3, cell.center.dy),
        Offset(cell.left + 46, cell.center.dy),
      );

      final TextSelection selection = _selection(tester, 0, 0);
      expect(selection.isCollapsed, isFalse, reason: '$mode 下留白起拖也要拉出字符选区');
      expect(selection.end - selection.start, greaterThan(0));
    });
  }

  testWidgets('编辑：按住单元格期间不画插入符，抬起即恢复', (WidgetTester tester) async {
    final NotemarkRichTextController controller = _controller();
    await tester.pumpWidget(_page(controller, readOnly: false));
    await tester.pumpAndSettle();

    final Rect cell = tester.getRect(_cell(0, 0));
    final TestGesture gesture = await tester.startGesture(
      Offset(cell.left + 20, cell.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();

    expect(_field(tester, 0, 0).cursorColor?.a, 0, reason: '按下的那一下不该先闪出写入光标');
    expect(_field(tester, 0, 1).cursorColor?.a, 0, reason: '按住期间整张表的格子都不画光标');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(
      _field(tester, 0, 0).cursorColor,
      isNull,
      reason: '抬起后交回主题光标色，落点处正常闪烁',
    );
    expect(_selection(tester, 0, 0).isCollapsed, isTrue, reason: '落点仍是一个插入位置');
  });
}
