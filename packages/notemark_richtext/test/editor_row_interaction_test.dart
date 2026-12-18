import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

const String _longCellText =
    '这是很长的单元格内容，用来验证表格行高是否跟随文本撑开，以及单元格内部是否还会出现滚动条。'
    '这是很长的单元格内容，用来验证表格行高是否跟随文本撑开，以及单元格内部是否还会出现滚动条。'
    '这是很长的单元格内容，用来验证表格行高是否跟随文本撑开，以及单元格内部是否还会出现滚动条。'
    '这是很长的单元格内容，用来验证表格行高是否跟随文本撑开，以及单元格内部是否还会出现滚动条。';

Widget _editor(NotemarkRichTextController controller) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(body: NotemarkRichTextEditor(controller: controller)),
);

/// 拦截剪贴板写入，返回按顺序记录的文本。
List<String> _captureClipboard() {
  final List<String> clipboard = <String>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, (
        MethodCall call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          final Object? arguments = call.arguments;
          if (arguments is Map) {
            final Object? text = arguments['text'];
            if (text is String) clipboard.add(text);
          }
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return clipboard;
}

void main() {
  testWidgets('表格单元格内容撑开行高，单元格内部不出现滚动条', (WidgetTester tester) async {
    // 单元格滚动条只在桌面平台出现，这里用桌面平台覆盖。
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[
          TableBlockNode(
            id: 't1',
            table: TableModel.empty(rowCount: 2, columnCount: 2).setCell(
              0,
              0,
              const TableCell(
                inlines: <InlineNode>[InlineNode(text: _longCellText)],
              ),
            ),
          ),
        ]),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(_editor(controller));
      await tester.pump();

      final Finder cells = find.byWidgetPredicate(
        (Widget widget) =>
            widget is TextField && widget.decoration?.hintText == '单元格',
      );
      expect(cells, findsNWidgets(4));

      for (int index = 0; index < 4; index++) {
        final Finder field = cells.at(index);
        final Finder scrollable = find.descendant(
          of: field,
          matching: find.byType(Scrollable),
        );
        final ScrollableState state = tester.state<ScrollableState>(
          scrollable.first,
        );
        expect(
          state.position.maxScrollExtent,
          0,
          reason: '第 $index 个单元格的内容没有被行高覆盖，单元格内部产生了滚动',
        );
        expect(
          find.descendant(of: field, matching: find.byType(Scrollbar)),
          findsNothing,
          reason: '第 $index 个单元格不应出现内部滚动条',
        );
      }

      // 长文本单元格的高度必须覆盖全部文本。
      final Finder longCell = cells.at(0);
      final double cellHeight = tester.getSize(longCell).height;
      expect(cellHeight, greaterThan(80));
      expect(
        find.byKey(const ValueKey<String>('editor-table-scroll-t1')),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('合并单元格跨行时按内容补足高度，内部不产生滚动', (WidgetTester tester) async {
    final TableModel merged = TableModel.empty(rowCount: 2, columnCount: 2)
        .setCell(
          0,
          0,
          const TableCell(
            inlines: <InlineNode>[InlineNode(text: _longCellText)],
          ),
        )
        .mergeCells(startRow: 0, startColumn: 0, endRow: 1, endColumn: 0)
        .table!;
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 't1', table: merged),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder cells = find.byWidgetPredicate(
      (Widget widget) =>
          widget is TextField && widget.decoration?.hintText == '单元格',
    );
    // 合并后剩三个可编辑单元格：合并锚点 + 右侧两行。
    expect(cells, findsNWidgets(3));
    final Finder mergedCell = cells.at(0);
    final Finder scrollable = find.descendant(
      of: mergedCell,
      matching: find.byType(Scrollable),
    );
    final ScrollableState state = tester.state<ScrollableState>(
      scrollable.first,
    );
    expect(state.position.maxScrollExtent, 0);
    expect(tester.getSize(mergedCell).height, greaterThan(80));
  });

  testWidgets('表格删行列后释放单元格输入缓存', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 't-cache',
          table: TableModel.empty(rowCount: 2, columnCount: 2),
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder oldCell = find.byKey(
      const ValueKey<String>('table-cell-field-1-1-t-cache'),
    );
    final FocusNode oldFocusNode = tester.widget<TextField>(oldCell).focusNode!;

    expect(controller.deleteRow('t-cache', 1), isTrue);
    expect(controller.deleteColumn('t-cache', 1), isTrue);
    await tester.pump();
    await tester.pump();

    expect(controller.insertRow('t-cache', 1), isTrue);
    expect(controller.insertColumn('t-cache', 1), isTrue);
    await tester.pump();

    final Finder restoredCell = find.byKey(
      const ValueKey<String>('table-cell-field-1-1-t-cache'),
    );
    expect(restoredCell, findsOneWidget);
    expect(
      tester.widget<TextField>(restoredCell).focusNode,
      isNot(same(oldFocusNode)),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('正文末尾固定一个空行，点击空行插入新段落', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    expect(find.text('添加新行'), findsNothing);
    final Finder blank = find.byKey(
      const ValueKey<String>('rich-editor-trailing-blank'),
    );
    expect(blank, findsOneWidget);

    await tester.tap(blank);
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 2);
    expect(controller.document.blockAt(1).plainText, isEmpty);
    expect(controller.selection.caret.blockIndex, 1);
    // 新插入的空段落本身就是末尾空行，占位行随之消失。
    expect(blank, findsNothing);
  });

  testWidgets('末尾已是空段落时不再重复显示空行', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(id: 'p1'),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    expect(
      find.byKey(const ValueKey<String>('rich-editor-trailing-blank')),
      findsNothing,
    );
  });

  testWidgets('行首方块提供复制本段 Markdown与删除本段，菜单贴着方块展开', (WidgetTester tester) async {
    final List<String> clipboard = _captureClipboard();

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder handle = find.byKey(
      const ValueKey<String>('rich-editor-block-handle-p0'),
    );
    expect(handle, findsOneWidget);
    await tester.tap(handle);
    await tester.pumpAndSettle();

    expect(find.text('复制本段 Markdown'), findsOneWidget);
    expect(find.text('删除本段'), findsOneWidget);

    // 菜单贴着方块手柄的下沿展开，左缘与手柄对齐，不跟随点击点在方块内的偏移。
    final Rect handleRect = tester.getRect(handle);
    final Rect copyRect = tester.getRect(find.text('复制本段 Markdown'));
    expect(
      copyRect.top - handleRect.bottom,
      inInclusiveRange(0, 40),
      reason: '菜单紧贴方块下沿展开',
    );
    expect(
      copyRect.left - handleRect.left,
      inInclusiveRange(0, 40),
      reason: '菜单左缘与方块对齐',
    );

    await tester.tap(find.text('复制本段 Markdown'));
    await tester.pumpAndSettle();
    expect(clipboard, <String>['第一段']);

    await tester.tap(handle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除本段'));
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 1);
    expect(controller.document.blockAt(0).plainText, '第二段');
    expect(controller.selection.caret.blockIndex, 0);
  });

  testWidgets('菜单等待期间块索引变化仍按原块 ID 执行删除', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
        TextBlockNode(
          id: 'p2',
          inlines: const <InlineNode>[InlineNode(text: '第三段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.tap(
      find.byKey(const ValueKey<String>('rich-editor-block-handle-p1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('删除本段'), findsOneWidget);

    expect(
      controller.executeCommand(const DeleteBlockCommand(blockIndex: 0)),
      isTrue,
    );
    await tester.pump();
    await tester.tap(find.text('删除本段'));
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 1);
    expect(controller.document.blockAt(0).plainText, '第三段');
    expect(tester.takeException(), isNull);
  });

  testWidgets('行间留白点击命中邻近的行', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder fields = find.byType(TextField);
    final Rect first = tester.getRect(fields.at(0));
    final Rect second = tester.getRect(fields.at(1));
    expect(second.top, greaterThan(first.bottom), reason: '两行之间存在留白');

    // 第一段下沿的留白属于第一段的块内边距，焦点交给第一段。
    await tester.tapAt(Offset(first.left + 40, first.bottom + 1));
    await tester.pump();
    expect(controller.selection.caret.blockIndex, 0);
    expect(
      tester.widget<TextField>(fields.at(0)).focusNode!.hasFocus,
      isTrue,
      reason: '行间留白点击应聚焦邻近的第一段',
    );

    // 第二段上沿的留白属于第二段的块内边距，焦点交给第二段。
    await tester.tapAt(Offset(second.left + 40, second.top - 1));
    await tester.pump();
    expect(controller.selection.caret.blockIndex, 1);
    expect(
      tester.widget<TextField>(fields.at(1)).focusNode!.hasFocus,
      isTrue,
      reason: '行间留白点击应聚焦邻近的第二段',
    );
    expect(controller.selection.caret.offset, inInclusiveRange(0, 3));
  });

  testWidgets('复制表格块内容写入 Markdown 表格', (WidgetTester tester) async {
    final List<String> clipboard = _captureClipboard();
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 't1',
          table: TableModel.empty(rowCount: 2, columnCount: 2)
              .setCell(
                0,
                0,
                const TableCell(inlines: <InlineNode>[InlineNode(text: '甲')]),
              )
              .setCell(
                0,
                1,
                const TableCell(inlines: <InlineNode>[InlineNode(text: '乙')]),
              ),
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(
      find.byKey(const ValueKey<String>('rich-editor-block-handle-t1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制本段 Markdown'));
    await tester.pumpAndSettle();

    expect(clipboard, hasLength(1));
    expect(clipboard.single, contains('|---|---|'));
    expect(clipboard.single, contains('|甲|乙|'));
  });

  testWidgets('只读编辑器不提供行操作，也不补末尾空行', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: NotemarkRichTextEditor(controller: controller, readOnly: true),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('行操作'), findsNothing);
    expect(
      find.byKey(const ValueKey<String>('rich-editor-trailing-blank')),
      findsNothing,
    );
  });

  testWidgets('行首竖条默认完全隐藏，悬停到该行才显示', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    /// 取某个行首方块内部标记的当前不透明度。
    double handleOpacity(String blockId) {
      final Finder handle = find.byKey(
        ValueKey<String>('rich-editor-block-handle-$blockId'),
      );
      expect(handle, findsOneWidget);
      final Finder mark = find.descendant(
        of: handle,
        matching: find.byType(AnimatedOpacity),
      );
      return tester.widget<AnimatedOpacity>(mark).opacity;
    }

    // 静止时两行都完全不可见：不留任何残影。
    expect(handleOpacity('p0'), 0);
    expect(handleOpacity('p1'), 0);

    // 每个行首标记是一根宽 2、比正文行高略长的圆角竖条，而不是四个圆点。
    for (final String blockId in <String>['p0', 'p1']) {
      final Finder handle = find.byKey(
        ValueKey<String>('rich-editor-block-handle-$blockId'),
      );
      final Finder bar = find.descendant(
        of: handle,
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).borderRadius ==
                  BorderRadius.circular(1),
        ),
      );
      expect(bar, findsOneWidget);
      final BoxDecoration decoration =
          tester.widget<Container>(bar).decoration! as BoxDecoration;
      expect(decoration.shape, BoxShape.rectangle);
      final Size barSize = tester.getSize(bar);
      expect(barSize.width, 2);
      expect(barSize.height, greaterThan(14), reason: '竖条比正文行高略长');
      expect(
        find.descendant(of: handle, matching: find.byType(AnimatedContainer)),
        findsNothing,
        reason: '竖条外不应再有一层带底色的方块',
      );
    }
    // 2×2 圆点方阵已移除。
    expect(
      find.descendant(
        of: find.byType(NotemarkRichTextEditor),
        matching: find.byWidgetPredicate(
          (Widget widget) =>
              widget is Container &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
        ),
      ),
      findsNothing,
      reason: '不再绘制 2×2 圆形标记',
    );

    // 鼠标移到第一行：只有这一行显示。
    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.text('第一段')));
    await tester.pumpAndSettle();

    expect(handleOpacity('p0'), 1);
    expect(handleOpacity('p1'), 0, reason: '其它行不该跟着显形');
  });

  testWidgets('Ctrl+A 两级全选：先选当前块，再选整篇', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pumpAndSettle();
    // 焦点落到第一块，光标停在块内（不是块首，确保第一级是「选中整块」）。
    tester
        .widgetList<TextField>(find.byType(TextField))
        .first
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    controller.setCaret(0, 1);
    await tester.pump();

    Future<void> pressCtrlA() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await pressCtrlA();
    DocumentSelection selection = controller.selection;
    expect(selection.start.blockIndex, 0);
    expect(selection.end.blockIndex, 0);
    expect(selection.start.offset, 0);
    expect(selection.end.offset, 3, reason: '第一级只选中当前块全文');
    expect(controller.selectedText(), '第一段');

    await pressCtrlA();
    selection = controller.selection;
    expect(selection.start.blockIndex, 0);
    expect(selection.start.offset, 0);
    expect(selection.end.blockIndex, 1, reason: '第二级扩展到整篇');
    expect(selection.end.offset, 3);
    expect(
      controller.selectedText().replaceAll(String.fromCharCode(10), ''),
      '第一段第二段',
    );
  });

  testWidgets('Ctrl+A 之间移动光标后重新从第一级开始', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '第一段')],
        ),
        TextBlockNode(
          id: 'p1',
          inlines: const <InlineNode>[InlineNode(text: '第二段')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pumpAndSettle();
    tester
        .widgetList<TextField>(find.byType(TextField))
        .first
        .focusNode!
        .requestFocus();
    await tester.pumpAndSettle();
    controller.setCaret(0, 1);
    await tester.pump();

    Future<void> pressCtrlA() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await pressCtrlA();
    expect(controller.selectedText(), '第一段');

    // 用户移动到第二块中间：连续全选被打断，下一次只选第二块。
    controller.setCaret(1, 1);
    await tester.pump();
    await pressCtrlA();
    expect(controller.selectedText(), '第二段');
  });
}
