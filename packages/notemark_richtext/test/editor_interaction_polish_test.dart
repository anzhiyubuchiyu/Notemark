import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

Widget _editor(
  NotemarkRichTextController controller, {
  bool autofocus = true,
  double width = 900,
}) => MaterialApp(
  theme: NotemarkTheme.light(),
  home: Scaffold(
    body: SizedBox(
      width: width,
      height: 700,
      child: NotemarkRichTextEditor(
        controller: controller,
        autofocus: autofocus,
      ),
    ),
  ),
);

TextField _firstField(WidgetTester tester) =>
    tester.widget<TextField>(find.byType(TextField).first);

/// 把光标放到指定块的指定偏移。
///
/// 同时写控制器与块内输入框的选区：按键管线按输入框自己的选区判断退格位置，
/// 只写控制器会让按键仍从输入框里的旧选区出发（例如从行尾退格）。
void _caretAt(
  WidgetTester tester,
  NotemarkRichTextController controller,
  int blockIndex,
  int offset,
) {
  controller.setCaret(blockIndex, offset);
  final TextEditingController field = tester
      .widgetList<TextField>(find.byType(TextField))
      .elementAt(blockIndex)
      .controller!;
  field.selection = TextSelection.collapsed(offset: offset);
}

/// 按读屏标签的前缀找工具栏控件：标签里可能带快捷键后缀。
Finder _toolbarTooltip(String label) => find.byWidgetPredicate(
  (Widget widget) =>
      widget is Tooltip && (widget.message?.startsWith(label) ?? false),
);

/// 在正文第一行上点一次右键，打开编辑器的上下文菜单。
Future<void> _openContextMenu(WidgetTester tester) async {
  final Offset origin = tester.getTopLeft(find.byType(EditableText).first);
  await tester.tapAt(
    origin + const Offset(6, 6),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await tester.pumpAndSettle();
}

/// 打开右键菜单并展开「文字格式」子菜单。
Future<void> _openFormatMenu(WidgetTester tester) async {
  await _openContextMenu(tester);
  await tester.tap(find.text('文字格式'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('行与行之间保持文本输入光标', (WidgetTester tester) async {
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

    final Iterable<NotemarkHoverRegion> regions = tester
        .widgetList<NotemarkHoverRegion>(
          find.ancestor(
            of: find.byType(TextField).first,
            matching: find.byType(NotemarkHoverRegion),
          ),
        );
    expect(
      regions.any(
        (NotemarkHoverRegion region) =>
            region.cursor == SystemMouseCursors.text,
      ),
      isTrue,
      reason: '块内边距与行间留白也应是 I 形文本光标',
    );
  });

  testWidgets('Tab 在正文中按「增加缩进」处理且焦点不离开编辑区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    final TextField field = _firstField(tester);
    field.focusNode!.requestFocus();
    await tester.pump();
    controller.setCaret(0, 0);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(
      controller.document.blockAt(0).attributes.indent,
      1,
      reason: '正文的 Tab 与「增加缩进」是同一个动作',
    );
    expect(controller.document.plainText, '正文', reason: '正文不再插入空格，缩进是块级属性');
    expect(_firstField(tester).focusNode!.hasFocus, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(
      controller.document.blockAt(0).attributes.indent,
      0,
      reason: 'Shift+Tab 与「减少缩进」一致',
    );
    expect(_firstField(tester).focusNode!.hasFocus, isTrue);
  });

  testWidgets('引用与提示框的 Tab 也按块级缩进处理', (WidgetTester tester) async {
    for (final BlockType type in <BlockType>[
      BlockType.quote,
      BlockType.callout,
      BlockType.toggle,
    ]) {
      final NotemarkRichTextController controller = NotemarkRichTextController(
        document: RichTextDocument.of(<BlockNode>[
          TextBlockNode(
            id: 'p0',
            type: type,
            inlines: const <InlineNode>[InlineNode(text: '内容')],
          ),
        ]),
      );
      addTearDown(controller.dispose);
      await tester.pumpWidget(_editor(controller));
      await tester.pump();
      _firstField(tester).focusNode!.requestFocus();
      await tester.pump();
      controller.setCaret(0, 1);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(
        controller.document.blockAt(0).attributes.indent,
        1,
        reason: '$type 的 Tab 提升块级缩进',
      );
      expect(controller.document.plainText, '内容');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    }
  });

  testWidgets('列表行按 Tab 提升块级缩进', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          type: BlockType.bulletedList,
          inlines: const <InlineNode>[InlineNode(text: '列表项')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    final TextField field = _firstField(tester);
    field.focusNode!.requestFocus();
    await tester.pump();
    controller.setCaret(0, 1);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    expect(
      controller.document.blockAt(0).attributes.indent,
      1,
      reason: '列表行的 Tab 应提升块级缩进，而不是插入空格',
    );
    expect(controller.document.plainText, '列表项');
  });

  testWidgets('代码块 Tab 插入两个空格缩进', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        CodeBlockNode(
          id: 'c0',
          type: BlockType.codeBlock,
          code: 'const x = 1;',
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    final TextField field = _firstField(tester);
    field.focusNode!.requestFocus();
    await tester.pump();
    controller.setCaret(0, 0);
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();

    final CodeBlockNode block = controller.document.blockAt(0) as CodeBlockNode;
    expect(block.code, '  const x = 1;');
    expect(controller.selection.caret.offset, 2);
  });

  testWidgets('代码块 Shift+Tab 只删除当前行缩进，文档开头不越界', (tester) async {
    final controller = NotemarkRichTextController(
      document: RichTextDocument.of([
        const CodeBlockNode(id: 'c', code: '  abc'),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    final field = _firstField(tester);
    field.focusNode!.requestFocus();
    await tester.pump();
    for (final offset in [0, 5]) {
      field.controller!.selection = TextSelection.collapsed(offset: offset);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(controller.document.plainText, offset == 0 ? '  abc' : 'abc');
    }
    expect(controller.selection.caret.offset, 3);
  });

  testWidgets('Ctrl+Tab 不被正文当成缩进吃掉', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    _firstField(tester).focusNode!.requestFocus();
    await tester.pump();
    controller.setCaret(0, 0);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(controller.document.plainText, '正文');
  });

  testWidgets('表格单击后单元格获得输入焦点，不产生合并选区', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 't1',
          table: TableModel.empty(rowCount: 2, columnCount: 2),
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final Finder cells = find.byType(TextField);
    await tester.tap(cells.at(0));
    await tester.pump();
    expect(
      tester.widget<TextField>(cells.at(0)).focusNode!.hasFocus,
      isTrue,
      reason: '单击单元格应进入文本输入态',
    );
    await tester.tap(find.text('合并'));
    await tester.pump();
    final TableBlockNode table =
        controller.document.blockById('t1')! as TableBlockNode;
    expect(table.table.cellAt(0, 0).colSpan, 1);
    expect(table.table.cellAt(0, 0).rowSpan, 1);
  });

  testWidgets('上标与下标互斥且各自使用对应的字体特性', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上下标')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 3)),
    );

    controller.toggleMark(InlineMark.superscript);
    TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(block.inlines.single.marks, contains(InlineMark.superscript));

    controller.toggleMark(InlineMark.subscript);
    block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.single.marks,
      contains(InlineMark.subscript),
      reason: '单击下标后应开启下标',
    );
    expect(
      block.inlines.single.marks,
      isNot(contains(InlineMark.superscript)),
      reason: '上标与下标不能共存',
    );

    controller.toggleMark(InlineMark.superscript);
    block = controller.document.blockAt(0) as TextBlockNode;
    expect(block.inlines.single.marks, contains(InlineMark.superscript));
    expect(block.inlines.single.marks, isNot(contains(InlineMark.subscript)));

    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    final EditableText editable = tester.widget<EditableText>(
      find.byType(EditableText).first,
    );
    final TextSpan span = editable.controller.buildTextSpan(
      context: tester.element(find.byType(EditableText).first),
      withComposing: true,
    );
    final TextSpan? styled = _findSpanWithText(span, '上下标');
    expect(styled, isNotNull);
    expect(styled!.style?.fontFamily, 'Segoe UI');
    expect(
      styled.style?.fontFeatures?.map((FontFeature item) => item.feature),
      contains('sups'),
    );
  });

  testWidgets('点击提示框空白处能落回正文光标', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          type: BlockType.callout,
          inlines: const <InlineNode>[InlineNode(text: '提示内容')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    final TextField field = _firstField(tester);
    field.focusNode!.unfocus();
    await tester.pump();

    final Rect fieldRect = tester.getRect(find.byType(TextField).first);
    await tester.tapAt(Offset(fieldRect.left - 6, fieldRect.center.dy));
    await tester.pump();

    expect(
      _firstField(tester).focusNode!.hasFocus,
      isTrue,
      reason: '点击提示框的内边距也应进入输入态',
    );
    expect(controller.selection.caret.blockIndex, 0);
  });

  testWidgets('右键菜单打开与选择项目后输入框仍保持焦点', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    expect(_firstField(tester).focusNode!.hasFocus, isTrue);

    await _openContextMenu(tester);
    expect(
      _firstField(tester).focusNode!.hasFocus,
      isTrue,
      reason: '右键菜单打开期间正文仍应保持焦点',
    );

    await tester.tap(find.text('文字格式'));
    await tester.pumpAndSettle();
    expect(
      _firstField(tester).focusNode!.hasFocus,
      isTrue,
      reason: '展开子菜单同样不抢焦点',
    );

    await tester.tap(find.text('加粗'));
    await tester.pumpAndSettle();
    expect(
      _firstField(tester).focusNode!.hasFocus,
      isTrue,
      reason: '从菜单选择功能后应回到正文输入态',
    );
  });

  testWidgets('从工具栏插入提示框后点击即可继续输入', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(_toolbarTooltip('插入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('提示框'));
    await tester.pumpAndSettle();
    expect(controller.document.blockAt(0).type, BlockType.callout);

    final TextField field = _firstField(tester);
    field.focusNode!.unfocus();
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    expect(_firstField(tester).focusNode!.hasFocus, isTrue);
    await tester.enterText(find.byType(TextField).first, '提示正文');
    await tester.pump();
    expect(controller.document.plainText, '提示正文');
  });

  testWidgets('上下标与行内代码只作用于选区，光标折叠时置灰', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    controller.setCaret(0, 2);
    await tester.pump();
    await _openFormatMenu(tester);
    final Finder superscript = find.ancestor(
      of: find.text('上标'),
      matching: find.byType(InkWell),
    );
    expect(
      tester.widgetList<InkWell>(superscript).first.onTap,
      isNull,
      reason: '没有选区时上下标不可点，不留下持续生效的待选格式',
    );
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    await tester.pump();
    await _openFormatMenu(tester);
    await tester.tap(find.text('上标'));
    await tester.pumpAndSettle();

    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.superscript),
      ),
      isTrue,
      reason: '上标只作用于当前选区',
    );
    expect(find.text('上标'), findsNothing, reason: '点选后菜单收起');
  });

  testWidgets('文字颜色只作用于选区，光标折叠时不弹取色框', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    controller.setCaret(0, 1);
    await tester.pump();
    await _openFormatMenu(tester);
    expect(
      tester
          .widgetList<InkWell>(
            find.ancestor(
              of: find.text('文字颜色…'),
              matching: find.byType(InkWell),
            ),
          )
          .first
          .onTap,
      isNull,
      reason: '没有选区时颜色项不可点',
    );
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    await tester.pump();
    await _openFormatMenu(tester);
    await tester.tap(find.text('高亮'));
    await tester.pumpAndSettle();

    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.highlight),
      ),
      isTrue,
    );
    expect(find.text('高亮'), findsNothing, reason: '点选后菜单收起');
  });

  testWidgets('从工具栏插入表格后菜单收起', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'p0')]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(_toolbarTooltip('插入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('表格'));
    await tester.pumpAndSettle();

    expect(find.text('表格'), findsNothing, reason: '插入后菜单应收起');
    expect(
      controller.document.blocks.items.whereType<TableBlockNode>(),
      hasLength(1),
    );
  });

  testWidgets('工具栏与菜单打开期间都不弹悬停文字说明', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'p0')]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_toolbarTooltip('撤销')));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('撤销'), findsNothing, reason: '悬停工具栏按钮不再浮出文字提示');
    await mouse.moveTo(tester.getCenter(_toolbarTooltip('块类型')));
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('块类型'), findsNothing, reason: '块类型按钮同样不弹文字');
    await mouse.removePointer();
    await tester.pumpAndSettle();
  });

  testWidgets('输入法上屏文本与组合串一致时，退格仍能删掉末尾空行', (WidgetTester tester) async {
    // 上屏那一刻文本可能一字未变，`onChanged` 不触发；若组字标志只看最后一次
    // 回调就会永久停在 true，退格合并空行、Tab 缩进与即时保存会一起失效。
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
        TextBlockNode(id: 'p1'),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    controller.setCaret(0, 2);
    await tester.pump();

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '正文',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    expect(controller.isComposing, isTrue, reason: '组合区间未折叠时算组字中');

    // 上屏：文本相同，只是组合区间折叠。
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '正文',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(
      controller.isComposing,
      isFalse,
      reason: '上屏后必须立刻回到非组字态，不能停在最后一次回调的旧值',
    );

    // 末尾空行行首退格：应当与上一行合并。
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    controller.setCaret(1, 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();

    expect(controller.document.blocks.length, 1, reason: '上屏后应能正常退格删掉末尾空行');
    expect(controller.document.blockAt(0).plainText, '正文');
  });

  testWidgets('组字中 Tab 不缩进，上屏后 Tab 与「增加缩进」一致', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    controller.setCaret(0, 2);
    await tester.pump();

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '正文',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      controller.document.blockAt(0).attributes.indent,
      0,
      reason: '组字中按 Tab 不能抢输入法的候选切换',
    );

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '正文',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      controller.document.blockAt(0).attributes.indent,
      1,
      reason: '上屏后 Tab 恢复正常缩进',
    );
  });

  testWidgets('编辑器挂载时安装组字判定器，卸载时清掉', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'p0')]),
    );
    addTearDown(controller.dispose);
    expect(controller.composingProbe, isNull);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    expect(controller.composingProbe, isNotNull, reason: '挂载时安装判定器');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(controller.composingProbe, isNull, reason: '卸载时清掉，避免回读到已销毁的输入框');
  });

  testWidgets('行首退格先减少缩进，缩进归零后才合并整行', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上一行')],
        ),
        TextBlockNode(
          id: 'p1',
          attributes: const BlockAttributes(indent: 2),
          inlines: const <InlineNode>[InlineNode(text: '缩进行')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    _caretAt(tester, controller, 1, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(
      controller.document.blockAt(1).attributes.indent,
      1,
      reason: '第一次退格抵消一级缩进',
    );
    expect(controller.document.blocks.length, 2, reason: '不删行');
    expect(controller.document.blockAt(1).plainText, '缩进行');

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(
      controller.document.blockAt(1).attributes.indent,
      0,
      reason: '第二次退格把缩进清空',
    );
    expect(controller.document.blocks.length, 2, reason: '仍然不删行');

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.document.blocks.length, 1, reason: '缩进已经是 0，再退格才与上一行合并');
    expect(controller.document.blockAt(0).plainText, '上一行缩进行');
  });

  testWidgets('Tab 增加缩进后，行首退格能把缩进吃回去', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    _caretAt(tester, controller, 0, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(controller.document.blockAt(0).attributes.indent, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(
      controller.document.blockAt(0).attributes.indent,
      0,
      reason: 'Tab 加出来的缩进由行首退格抵消',
    );
    expect(controller.document.blockAt(0).plainText, '正文');
  });

  testWidgets('列表行带缩进时，行首退格先减缩进再降级为段落', (WidgetTester tester) async {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'p0',
          inlines: const <InlineNode>[InlineNode(text: '上文')],
        ),
        TextBlockNode(
          id: 'p1',
          type: BlockType.bulletedList,
          attributes: const BlockAttributes(indent: 1),
          inlines: const <InlineNode>[InlineNode(text: '列表项')],
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.tap(find.byType(TextField).last);
    await tester.pump();
    _caretAt(tester, controller, 1, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(controller.document.blockAt(1).attributes.indent, 0);
    expect(
      controller.document.blockAt(1).type,
      BlockType.bulletedList,
      reason: '先只吃缩进，列表类型保持不变',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(
      controller.document.blockAt(1).type,
      BlockType.paragraph,
      reason: '缩进清空后才把列表降级为正文段落',
    );
    expect(controller.document.plainText, '上文\n列表项');
  });
}

TextSpan? _findSpanWithText(InlineSpan span, String text) {
  if (span is! TextSpan) return null;
  if (span.text == text) return span;
  for (final InlineSpan child in span.children ?? const <InlineSpan>[]) {
    final TextSpan? found = _findSpanWithText(child, text);
    if (found != null) return found;
  }
  return null;
}
