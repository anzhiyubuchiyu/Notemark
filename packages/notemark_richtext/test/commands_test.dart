import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  late NotemarkRichTextController controller;

  setUp(() {
    controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
  });

  tearDown(() => controller.dispose());

  test('插入文本与退格', () {
    controller.setCaret(0, 0);
    controller.insertText('你好世界');
    expect(controller.document.plainText, '你好世界');
    expect(controller.selection.caret.offset, 4);

    controller.deleteBackward();
    expect(controller.document.plainText, '你好世');

    controller.undo();
    expect(controller.document.plainText, '你好世界');
    controller.redo();
    expect(controller.document.plainText, '你好世');
  });

  test('回车分割块并在块首退格合并', () {
    controller.setCaret(0, 0);
    controller.insertText('第一行');
    controller.enter();
    controller.insertText('第二行');
    expect(controller.document.blocks.length, 2);
    expect(controller.document.blockAt(0).plainText, '第一行');
    expect(controller.document.blockAt(1).plainText, '第二行');

    controller.setCaret(1, 0);
    controller.deleteBackward();
    expect(controller.document.blocks.length, 1);
    expect(controller.document.plainText, '第一行第二行');
  });

  test('选区加粗与取消', () {
    controller.setCaret(0, 0);
    controller.insertText('abcdef');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(0, 4)),
    );
    expect(controller.toggleMark(InlineMark.bold), isTrue);
    TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    final String boldText = InlineNodes.plainText(
      block.inlines
          .where((InlineNode n) => n.marks.contains(InlineMark.bold))
          .toList(),
    );
    expect(boldText, 'bcd');

    controller.toggleMark(InlineMark.bold);
    block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.any((InlineNode n) => n.marks.contains(InlineMark.bold)),
      isFalse,
    );
  });

  test('块类型与列表切换', () {
    controller.setCaret(0, 0);
    controller.insertText('标题');
    controller.setBlockType(BlockType.heading2);
    expect(controller.document.blockAt(0).type, BlockType.heading2);
    controller.toggleList(BlockType.bulletedList);
    expect(controller.document.blockAt(0).type, BlockType.bulletedList);
    controller.toggleList(BlockType.bulletedList);
    expect(controller.document.blockAt(0).type, BlockType.paragraph);
  });

  test('Markdown 快捷输入', () {
    controller.setCaret(0, 0);
    controller.applyTextEdit('b1', '# 标题', caretOffset: 3);
    expect(controller.document.blockAt(0).type, BlockType.heading1);
    expect(controller.document.blockAt(0).plainText, '标题');

    controller.setCaret(0, controller.document.blockAt(0).plainText.length);
    controller.enter();
    controller.applyTextEdit(
      controller.document.blockAt(1).id,
      '- 项目',
      caretOffset: 3,
    );
    expect(controller.document.blockAt(1).type, BlockType.bulletedList);
    expect(controller.document.blockAt(1).plainText, '项目');

    controller.enter();
    final String id = controller.document.blockAt(2).id;
    controller.applyTextEdit(id, '1. 第一项', caretOffset: 6);
    expect(controller.document.blockAt(2).type, BlockType.numberedList);
    expect(controller.document.blockAt(2).plainText, '第一项');
  });

  test('表格插入与增删行列', () {
    controller.setCaret(0, 0);
    expect(controller.insertTable(rows: 2, columns: 2), isTrue);
    TableBlockNode table = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .first;
    expect(table.table.rowCount, 2);
    expect(table.table.columnCount, 2);

    controller.insertRow(table.id, 2);
    controller.insertColumn(table.id, 2);
    table = controller.document.blockById(table.id)! as TableBlockNode;
    expect(table.table.rowCount, 3);
    expect(table.table.columnCount, 3);

    controller.setTableCellText(table.id, 0, 0, '值');
    table = controller.document.blockById(table.id)! as TableBlockNode;
    expect(table.table.cellAt(0, 0).text, '值');

    controller.deleteRow(table.id, 2);
    controller.deleteColumn(table.id, 2);
    table = controller.document.blockById(table.id)! as TableBlockNode;
    expect(table.table.rowCount, 2);
    expect(table.table.columnCount, 2);
  });

  test('表格单元格文本编辑保留未修改片段的内联样式', () {
    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'table',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(
                  inlines: const <InlineNode>[
                    InlineNode(
                      text: '粗体',
                      marks: <InlineMark>{InlineMark.bold},
                    ),
                    InlineNode(text: ' 普通'),
                  ],
                ),
              ],
            ],
          ),
        ),
      ]),
    );

    expect(controller.setTableCellText('table', 0, 0, '粗体 改过'), isTrue);
    final TableCell cell = (controller.document.blockAt(0) as TableBlockNode)
        .table
        .cellAt(0, 0);
    expect(cell.text, '粗体 改过');
    expect(cell.inlines, hasLength(2));
    expect(cell.inlines.first.text, '粗体');
    expect(cell.inlines.first.marks, contains(InlineMark.bold));
    expect(cell.inlines.last.text, ' 改过');
    expect(cell.inlines.last.marks, isNot(contains(InlineMark.bold)));
  });

  test('表格文本差异编辑不拆开 Unicode 代理对的格式', () {
    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'table',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                const TableCell(
                  inlines: <InlineNode>[
                    InlineNode(
                      text: '😀',
                      marks: <InlineMark>{InlineMark.bold},
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ]),
    );

    expect(controller.setTableCellText('table', 0, 0, '😁'), isTrue);
    final TableCell cell = (controller.document.blockAt(0) as TableBlockNode)
        .table
        .cellAt(0, 0);
    expect(cell.text, '😁');
    expect(cell.inlines, hasLength(1));
    expect(cell.inlines.single.marks, isNot(contains(InlineMark.bold)));
  });

  test('表格单元格文本编辑拒绝越界坐标', () {
    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[
        TableBlockNode(
          id: 'table',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                const TableCell(inlines: <InlineNode>[InlineNode(text: '值')]),
              ],
            ],
          ),
        ),
      ]),
    );
    final RichTextDocument before = controller.document;

    expect(controller.setTableCellText('table', -1, 0, '越界'), isFalse);
    expect(controller.setTableCellText('table', 0, 1, '越界'), isFalse);
    expect(
      controller.replaceTableCellRange(
        'table',
        row: 1,
        column: 0,
        start: 0,
        end: 1,
        text: '越界',
      ),
      isFalse,
    );
    expect(identical(controller.document, before), isTrue);
  });

  test('文本差异编辑保留前后样式', () {
    controller.setCaret(0, 0);
    controller.insertText('abcdef');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 2)),
    );
    controller.toggleMark(InlineMark.bold);

    controller.applyTextEdit('b1', 'abXcdef', caretOffset: 3);
    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(block.plainText, 'abXcdef');
    expect(block.inlines.first.marks, contains(InlineMark.bold));
  });

  test('多行输入拆分为多个块', () {
    controller.setCaret(0, 0);
    controller.applyTextEdit('b1', '甲\n乙\n丙', caretOffset: 3);
    expect(controller.document.blocks.length, 3);
    expect(controller.document.blockAt(0).plainText, '甲');
    expect(controller.document.blockAt(1).plainText, '乙');
    expect(controller.document.blockAt(2).plainText, '丙');
  });

  test('查找替换', () {
    controller.setCaret(0, 0);
    controller.insertText('foo bar foo');
    final NotemarkFindReplaceController find = NotemarkFindReplaceController(
      controller,
    );
    find.search('foo');
    expect(find.matches.length, 2);
    expect(find.replaceAll('baz'), 2);
    expect(controller.document.plainText, 'baz bar baz');
    find.dispose();
  });

  test('大纲', () {
    controller.setCaret(0, 0);
    controller.applyTextEdit('b1', '正文内容', caretOffset: 4);
    controller.enter();
    controller.setBlockType(BlockType.heading2);
    final NotemarkOutlineController outline = NotemarkOutlineController(
      controller,
    );
    expect(outline.entries.length, 1);
    expect(outline.entries.first.level, 2);
    outline.dispose();
  });

  test('合并与拆分表格单元格', () {
    controller.insertTable(rows: 2, columns: 2);
    TableBlockNode table = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .first;
    controller.setTableCellText(table.id, 0, 0, 'A');
    controller.setTableCellText(table.id, 0, 1, 'B');
    controller.setTableCellText(table.id, 1, 0, 'C');

    expect(
      controller.mergeTableCells(
        table.id,
        startRow: 0,
        startColumn: 0,
        endRow: 1,
        endColumn: 1,
      ),
      isNull,
    );
    table = controller.document.blockById(table.id)! as TableBlockNode;
    expect(table.table.cellAt(0, 0).colSpan, 2);
    expect(table.table.cellAt(0, 0).rowSpan, 2);
    expect(table.table.cellAt(0, 0).text, 'A\nB\nC');
    expect(table.table.cellAt(0, 1).hidden, isTrue);
    expect(table.table.cellAt(1, 0).hidden, isTrue);
    expect(table.table.cellAt(1, 1).hidden, isTrue);
    expect(table.table.isCovered(1, 1), isTrue);

    expect(controller.splitTableCell(table.id, row: 0, column: 0), isNull);
    table = controller.document.blockById(table.id)! as TableBlockNode;
    expect(table.table.cellAt(0, 0).colSpan, 1);
    expect(table.table.cellAt(0, 0).rowSpan, 1);
    expect(table.table.cellAt(0, 1).hidden, isFalse);
    expect(table.table.cellAt(1, 1).hidden, isFalse);
    expect(table.table.isCovered(1, 1), isFalse);
  });

  test('表格合并的边界与重叠校验返回中文提示', () {
    controller.insertTable(rows: 2, columns: 2);
    final TableBlockNode table = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .first;
    expect(
      controller.mergeTableCells(
        table.id,
        startRow: 0,
        startColumn: 0,
        endRow: 0,
        endColumn: 0,
      ),
      '请选择至少两个单元格再合并。',
    );
    expect(
      controller.mergeTableCells(
        table.id,
        startRow: 0,
        startColumn: 0,
        endRow: 5,
        endColumn: 1,
      ),
      '合并范围超出表格边界。',
    );
    expect(
      controller.mergeTableCells(
        table.id,
        startRow: 0,
        startColumn: 0,
        endRow: 0,
        endColumn: 1,
      ),
      isNull,
    );
    expect(
      controller.mergeTableCells(
        table.id,
        startRow: 0,
        startColumn: 0,
        endRow: 1,
        endColumn: 1,
      ),
      '选区包含已合并的单元格，请先拆分。',
    );
    expect(
      controller.splitTableCell(table.id, row: 0, column: 1),
      '该单元格属于合并区域，请拆分锚点单元格。',
    );
  });

  test('越界移动、原地移动和无效删除不能清空相邻格或写入撤销记录', () {
    controller.insertTable(rows: 2, columns: 2);
    final id = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .single
        .id;
    controller.setTableCellText(id, 0, 0, '原文');
    final before = controller.document;
    for (final (r, c) in [(-1, 0), (0, -1), (2, 0), (0, 2), (0, 0)]) {
      expect(
        controller.moveTableCell(
          id,
          fromRow: 0,
          fromColumn: 0,
          toRow: r,
          toColumn: c,
        ),
        isFalse,
      );
      expect(
        controller.moveTableCell(
          id,
          fromRow: r,
          fromColumn: c,
          toRow: 0,
          toColumn: 0,
        ),
        isFalse,
      );
    }
    expect(
      controller.moveTableCellVertical(id, row: -1, column: 0, delta: 1),
      isFalse,
    );
    expect(
      controller.moveTableCellVertical(id, row: 0, column: 2, delta: 1),
      isFalse,
    );
    expect(
      controller.moveTableCellVertical(id, row: 0, column: 0, delta: 0),
      isFalse,
    );
    expect(controller.deleteRow(id, 2), isFalse);
    expect(controller.deleteColumn(id, -1), isFalse);
    expect(controller.document, same(before));
    controller.undo();
    expect(
      (controller.document.blockById(id)! as TableBlockNode).table
          .cellAt(0, 0)
          .text,
      isEmpty,
    );
  });

  test('合并后表格 JSON 往返一致', () {
    final TableModel merged = TableModel.empty(
      rowCount: 2,
      columnCount: 2,
    ).mergeCells(startRow: 0, startColumn: 0, endRow: 0, endColumn: 1).table!;
    final TableModel decoded = TableModel.fromJson(merged.toJson());
    expect(decoded.cellAt(0, 0).colSpan, 2);
    expect(decoded.cellAt(0, 1).hidden, isTrue);
    expect(decoded.toJson(), merged.toJson());
  });

  test('插入与更新图片、视频、文件块', () {
    expect(
      controller.insertImage(source: 'https://example.test/a.png', alt: '示意图'),
      isTrue,
    );
    final ImageBlockNode image = controller.document.blocks.items
        .whereType<ImageBlockNode>()
        .first;
    expect(image.source, 'https://example.test/a.png');
    expect(image.alt, '示意图');
    expect(controller.updateImage(image.id, alt: '新说明', width: 240), isTrue);
    final ImageBlockNode updatedImage =
        controller.document.blockById(image.id)! as ImageBlockNode;
    expect(updatedImage.alt, '新说明');
    expect(updatedImage.width, 240);
    expect(controller.updateImage(image.id, clearAlt: true), isTrue);
    expect(
      (controller.document.blockById(image.id)! as ImageBlockNode).alt,
      isNull,
    );

    expect(
      controller.insertFile(
        name: '报告.pdf',
        path: 'C:/tmp/报告.pdf',
        byteSize: 2048,
      ),
      isTrue,
    );
    final FileBlockNode file = controller.document.blocks.items
        .whereType<FileBlockNode>()
        .first;
    expect(file.name, '报告.pdf');
    expect(file.byteSize, 2048);
    expect(controller.updateFile(file.id, mimeType: 'application/pdf'), isTrue);
    final FileBlockNode updatedFile =
        controller.document.blockById(file.id)! as FileBlockNode;
    expect(updatedFile.mimeType, 'application/pdf');
    expect(updatedFile.path, 'C:/tmp/报告.pdf');
  });

  test('输入法组合期间不触发 Markdown 快捷输入', () {
    controller.composing = true;
    controller.applyTextEdit('b1', '# 标题');
    expect(controller.document.blockAt(0).type, BlockType.paragraph);
    expect(controller.document.plainText, '# 标题');

    controller.composing = false;
    controller.setCaret(0, 4);
    expect(controller.applyMarkdownShortcut(), isTrue);
    expect(controller.document.blockAt(0).type, BlockType.heading1);
    expect(controller.document.plainText, '标题');
  });

  test('插入文本块与块范围移动', () {
    controller.applyTextEdit('b1', '第一段');
    expect(controller.insertTextBlockAtSelection(), isTrue);
    expect(controller.document.blocks.length, 2);
    final String secondId = controller.document.blockAt(1).id;
    controller.applyTextEdit(secondId, '第二段');
    expect(controller.document.blockAt(0).plainText, '第一段');

    expect(controller.moveBlockRange(from: 0, count: 1, to: 2), isTrue);
    expect(controller.document.blockAt(0).plainText, '第二段');
    expect(controller.document.blockAt(1).plainText, '第一段');
  });

  test('行内公式与公式块命令', () {
    // 键入 `$x^2$` 时内联快捷已自动转为公式，无需再调手动命令。
    controller.applyTextEdit('b1', '公式 \$x^2\$');
    expect(controller.document.plainText, '公式 x^2');
    final TextBlockNode textBlock =
        controller.document.blockAt(0) as TextBlockNode;
    expect(
      textBlock.inlines.any(
        (InlineNode node) => node.formula && node.text == 'x^2',
      ),
      isTrue,
    );

    // 手动命令仍可用于未自动转换的场景（整段写入后显式补转）。
    final NotemarkRichTextController manual = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'm1')]),
    );
    addTearDown(manual.dispose);
    manual.applyTextEdit('m1', r'公式 $x^2$');
    manual.setSelection(
      const DocumentSelection(DocumentPosition(0, 3), DocumentPosition(0, 8)),
    );
    expect(manual.document.plainText, '公式 x^2');

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 3), DocumentPosition(0, 6)),
    );
    expect(controller.updateInlineFormula('y+1'), isTrue);
    expect(controller.document.plainText, '公式 y+1');

    expect(controller.setBlockType(BlockType.formula), isTrue);
    final BlockNode formulaBlock = controller.document.blockAt(0);
    expect(formulaBlock, isA<CodeBlockNode>());
    expect(controller.updateBlockFormula(formulaBlock.id, 'a^2+b^2'), isTrue);
    expect((controller.document.blockAt(0) as CodeBlockNode).code, 'a^2+b^2');
    expect(controller.document.blockAt(0).type, BlockType.formula);
  });

  test('表格列宽、范围对齐与单元格移动', () {
    controller.insertTable(rows: 2, columns: 2);
    final TableBlockNode table = controller.document.blocks.items
        .whereType<TableBlockNode>()
        .first;
    expect(
      controller.setTableColumnWidth(table.id, column: 0, width: 120),
      isTrue,
    );
    expect(
      (controller.document.blockById(table.id)! as TableBlockNode)
          .table
          .columnWidths[0],
      120,
    );
    expect(
      controller.setTableCellRangeAlignment(
        table.id,
        startColumn: 0,
        endColumn: 1,
        alignment: BlockAlignment.center,
      ),
      isTrue,
    );
    expect(
      (controller.document.blockById(table.id)! as TableBlockNode)
          .table
          .columnAligns,
      everyElement(BlockAlignment.center),
    );

    controller.setTableCellText(table.id, 0, 0, '甲');
    controller.setTableCellText(table.id, 0, 1, '乙');
    expect(
      controller.moveTableCell(
        table.id,
        fromRow: 0,
        fromColumn: 0,
        toRow: 0,
        toColumn: 1,
      ),
      isTrue,
    );
    final TableBlockNode moved =
        controller.document.blockById(table.id)! as TableBlockNode;
    expect(moved.table.cellAt(0, 0).text, '乙');
    expect(moved.table.cellAt(0, 1).text, '甲');

    expect(
      controller.moveTableCellVertical(table.id, row: 0, column: 0, delta: 1),
      isTrue,
    );
    expect(
      (controller.document.blockById(table.id)! as TableBlockNode).table
          .cellAt(1, 0)
          .text,
      '乙',
    );
  });

  test('清除文字颜色与背景色', () {
    controller.applyTextEdit('b1', '彩色文字');
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 4)),
    );
    expect(controller.toggleMark(InlineMark.textColor), isTrue);
    expect(controller.toggleMark(InlineMark.backgroundColor), isTrue);
    expect(controller.clearTextColor(), isTrue);
    expect(controller.clearTextBackground(), isTrue);
    final TextBlockNode block = controller.document.blockAt(0) as TextBlockNode;
    expect(
      block.inlines.every(
        (InlineNode node) =>
            !node.marks.contains(InlineMark.textColor) &&
            !node.marks.contains(InlineMark.backgroundColor),
      ),
      isTrue,
    );
  });

  test('跨块选区文本、剪切与删除', () {
    controller.applyTextEdit('b1', '第一段');
    controller.insertTextBlockAtSelection();
    final String secondId = controller.document.blockAt(1).id;
    controller.applyTextEdit(secondId, '第二段');
    controller.insertTextBlockAtSelection();
    final String thirdId = controller.document.blockAt(2).id;
    controller.applyTextEdit(thirdId, '第三段');
    expect(controller.document.blocks.length, 3);

    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 1), DocumentPosition(2, 2)),
    );
    expect(controller.selectedText(), '一段\n第二段\n第三');

    final String cut = controller.cutSelection();
    expect(cut, '一段\n第二段\n第三');
    expect(controller.document.blocks.length, 1);
    expect(controller.document.plainText, '第段');
  });

  test('内联 Markdown 快捷输入', () {
    void reset() => controller.loadDocument(
      RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );

    void type(String text) {
      reset();
      final StringBuffer buffer = StringBuffer();
      for (final int rune in text.runes) {
        buffer.write(String.fromCharCode(rune));
        final String blockId = controller.document.blocks.items.first.id;
        controller.applyTextEdit(
          blockId,
          buffer.toString(),
          caretOffset: buffer.length,
        );
      }
    }

    TextBlockNode block() => controller.document.blockAt(0) as TextBlockNode;
    bool marked(InlineMark mark) =>
        block().inlines.any((InlineNode node) => node.marks.contains(mark));

    type('**粗体**');
    expect(block().plainText, '粗体');
    expect(marked(InlineMark.bold), isTrue);

    type('*斜体*');
    expect(block().plainText, '斜体');
    expect(marked(InlineMark.italic), isTrue);
    expect(marked(InlineMark.bold), isFalse);

    type('<u>下划线</u>');
    expect(block().plainText, '下划线');
    expect(marked(InlineMark.underline), isTrue);

    type('~~删除~~');
    expect(block().plainText, '删除');
    expect(marked(InlineMark.strikethrough), isTrue);

    type('`code`');
    expect(block().plainText, 'code');
    expect(marked(InlineMark.code), isTrue);

    type('==高亮==');
    expect(block().plainText, '高亮');
    expect(marked(InlineMark.highlight), isTrue);

    type('[文字](https://example.com)');
    expect(block().plainText, '文字');
    expect(
      block().inlines.any(
        (InlineNode node) => node.link == 'https://example.com',
      ),
      isTrue,
    );

    type(r'$x^2$');
    expect(block().plainText, 'x^2');
    expect(block().inlines.any((InlineNode node) => node.formula), isTrue);

    type('https://example.com');
    expect(
      block().inlines.any(
        (InlineNode node) => node.link == 'https://example.com',
      ),
      isTrue,
    );

    type(r'\*不转换\*');
    expect(marked(InlineMark.italic), isFalse);
    expect(block().plainText, r'\*不转换\*');
  });

  test('内联 Markdown 单步撤销且在列表与引用块内生效', () {
    controller.applyTextEdit('b1', '- ', caretOffset: 2);
    expect(controller.document.blockAt(0).type, BlockType.bulletedList);
    final String listId = controller.document.blockAt(0).id;
    final StringBuffer listBuffer = StringBuffer();
    for (final int rune in '**粗体**'.runes) {
      listBuffer.write(String.fromCharCode(rune));
      controller.applyTextEdit(
        listId,
        listBuffer.toString(),
        caretOffset: listBuffer.length,
      );
    }
    final TextBlockNode listBlock =
        controller.document.blockAt(0) as TextBlockNode;
    expect(listBlock.type, BlockType.bulletedList);
    expect(listBlock.plainText, '粗体');
    expect(
      listBlock.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.bold),
      ),
      isTrue,
    );

    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'q1')]),
    );
    controller.applyTextEdit('q1', '> ', caretOffset: 2);
    expect(controller.document.blockAt(0).type, BlockType.quote);
    final String quoteId = controller.document.blockAt(0).id;
    final StringBuffer quoteBuffer = StringBuffer();
    for (final int rune in '*斜体*'.runes) {
      quoteBuffer.write(String.fromCharCode(rune));
      controller.applyTextEdit(
        quoteId,
        quoteBuffer.toString(),
        caretOffset: quoteBuffer.length,
      );
    }
    final TextBlockNode quoteBlock =
        controller.document.blockAt(0) as TextBlockNode;
    expect(quoteBlock.type, BlockType.quote);
    expect(quoteBlock.plainText, '斜体');
    expect(
      quoteBlock.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.italic),
      ),
      isTrue,
    );

    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    final StringBuffer undoBuffer = StringBuffer();
    for (final int rune in '**粗体**'.runes) {
      undoBuffer.write(String.fromCharCode(rune));
      controller.applyTextEdit(
        'b1',
        undoBuffer.toString(),
        caretOffset: undoBuffer.length,
      );
    }
    expect(controller.document.plainText, '粗体');
    expect(controller.undo(), isTrue);
    expect(controller.document.plainText, '**粗体*');
    final TextBlockNode undone =
        controller.document.blockAt(0) as TextBlockNode;
    expect(
      undone.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.bold),
      ),
      isFalse,
    );
  });

  test('表格快捷输入', () {
    controller.setCaret(0, 0);
    controller.applyTextEdit('b1', '| ', caretOffset: 2);
    final BlockNode block = controller.document.blockAt(0);
    expect(block, isA<TableBlockNode>());
    final TableModel table = (block as TableBlockNode).table;
    expect(table.rowCount, 2);
    expect(table.columnCount, 2);
    expect(controller.undo(), isTrue);
    expect(controller.document.blockAt(0).type, BlockType.paragraph);
    expect(controller.document.plainText, isEmpty);
  });

  test('粘贴 Markdown 解析为块', () {
    controller.setCaret(0, 0);
    final bool pasted = controller.pasteMarkdown('# 标题\n\n- 第一项\n\n**粗体** 内容');
    expect(pasted, isTrue);
    expect(
      controller.document.blocks.items.any(
        (BlockNode block) => block.type == BlockType.heading1,
      ),
      isTrue,
    );
    expect(
      controller.document.blocks.items.any(
        (BlockNode block) => block.type == BlockType.bulletedList,
      ),
      isTrue,
    );
    final TextBlockNode paragraph = controller.document.blocks.items
        .whereType<TextBlockNode>()
        .firstWhere((TextBlockNode block) => block.plainText.contains('粗体'));
    expect(
      paragraph.inlines.any(
        (InlineNode node) => node.marks.contains(InlineMark.bold),
      ),
      isTrue,
    );
  });

  test('普通文本与算式不误判为 Markdown', () {
    expect(controller.pasteMarkdown('第一行\n第二行\n第三行'), isFalse);
    expect(controller.pasteMarkdown('2 * 3'), isFalse);
    expect(controller.document.plainText, isEmpty);
  });

  test('按词删除', () {
    controller.applyTextEdit('b1', 'hello world');
    controller.setCaret(0, 11);
    expect(controller.deleteWordBackward(), isTrue);
    expect(controller.document.plainText, 'hello ');
    expect(controller.selection.caret.offset, 6);

    controller.applyTextEdit('b1', 'hello world');
    controller.setCaret(0, 0);
    expect(controller.deleteWordForward(), isTrue);
    expect(controller.document.plainText, ' world');
    expect(controller.selection.caret.offset, 0);

    controller.applyTextEdit('b1', '你好，世界');
    controller.setCaret(0, 5);
    expect(controller.deleteWordBackward(), isTrue);
    expect(controller.document.plainText, '你好，');
  });

  test('提示框变体、代码语言与代码块缩进', () {
    controller.applyTextEdit('b1', '内容');
    expect(controller.setCalloutVariant('tip'), isTrue);
    final TextBlockNode callout =
        controller.document.blockAt(0) as TextBlockNode;
    expect(callout.type, BlockType.callout);
    expect(callout.attributes.calloutVariant, 'tip');
    expect(controller.undo(), isTrue);
    expect(controller.document.blockAt(0).type, BlockType.paragraph);

    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[
        const CodeBlockNode(id: 'c', code: 'a\nb'),
      ]),
    );
    expect(controller.setCodeLanguage('dart', blockId: 'c'), isTrue);
    expect((controller.document.blockAt(0) as CodeBlockNode).language, 'dart');
    expect(controller.setCodeLanguage('', blockId: 'c'), isTrue);
    expect((controller.document.blockAt(0) as CodeBlockNode).language, isNull);

    expect(controller.indentCodeBlock(1, blockId: 'c'), isTrue);
    expect((controller.document.blockAt(0) as CodeBlockNode).code, '  a\n  b');
    expect(controller.indentCodeBlock(-1, blockId: 'c'), isTrue);
    expect((controller.document.blockAt(0) as CodeBlockNode).code, 'a\nb');
  });

  test('删除唯一块时留一个空段落，图片块也能被删掉', () {
    controller.loadDocument(
      RichTextDocument.of(<BlockNode>[
        const ImageBlockNode(id: 'img', source: '/tmp/a.png'),
      ]),
    );
    expect(
      controller.executeCommand(const DeleteBlockCommand(blockIndex: 0)),
      isTrue,
      reason: '只有一个图片块的文档也要能删除图片',
    );
    expect(controller.document.blocks.length, 1);
    final BlockNode only = controller.document.blockAt(0);
    expect(only, isA<TextBlockNode>());
    expect((only as TextBlockNode).inlines, isEmpty);

    // 已经是唯一空段落时再删除不做任何事，避免反复产生新块。
    expect(
      controller.executeCommand(const DeleteBlockCommand(blockIndex: 0)),
      isFalse,
    );
  });
}
