import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  late NotemarkRichTextController controller;

  setUp(() {
    controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[TextBlockNode(id: 'b1')]),
    );
    controller.setCaret(0, 0);
    controller.insertText('alpha');
    controller.enter();
    controller.insertText('beta');
    controller.enter();
    controller.insertText('gamma');
  });

  tearDown(() => controller.dispose());

  test('菜单全选一次选中整篇，与 Ctrl+A 两次后的终态一致', () {
    controller.setCaret(1, 1);
    controller.selectAllDocument();
    final DocumentSelection menuSel = controller.selection;
    expect(menuSel.start.blockIndex, 0);
    expect(menuSel.start.offset, 0);
    expect(menuSel.end.blockIndex, controller.document.blocks.length - 1);
    expect(
      controller.selectedText().replaceAll(String.fromCharCode(10), ''),
      'alphabetagamma',
    );

    // Ctrl+A 两级：第一次选当前块，第二次扩到整篇，终态与菜单一致。
    controller.setCaret(1, 1);
    controller.selectAllIncremental();
    expect(controller.selectedText(), 'beta');
    controller.selectAllIncremental();
    expect(
      controller.selectedText().replaceAll(String.fromCharCode(10), ''),
      'alphabetagamma',
    );
  });

  test('跨块复制生成块载荷并按偏移截断首尾块', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(2, 2)),
    );
    final String payload = controller.copySelectionPayload();
    expect(payload, isNotEmpty);

    final Object? decoded = jsonDecode(payload);
    expect(decoded, isA<Map<String, dynamic>>());
    final Map<String, dynamic> data = decoded! as Map<String, dynamic>;
    expect(data['kind'], NotemarkRichTextController.blocksPayloadKind);
    expect(data['text'], 'pha\nbeta\nga');
    expect(data['blocks'], hasLength(3));
  });

  test('粘贴块载荷在光标块之后插入完整结构', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(2, 2)),
    );
    final String payload = controller.copySelectionPayload();
    final Set<String> originalIds = controller.document.blockIds.toSet();

    controller.setCaret(0, 0);
    expect(controller.pasteBlocksPayload(payload), isTrue);
    expect(controller.document.plainText, 'alpha\npha\nbeta\nga\nbeta\ngamma');
    expect(controller.document.blocks.length, 6);
    final Set<String> ids = controller.document.blockIds.toSet();
    expect(ids.length, 6);
    expect(ids.intersection(originalIds), originalIds);
  });

  test('折叠选区不产生载荷', () {
    controller.setCaret(1, 2);
    expect(controller.copySelectionPayload(), isEmpty);
    expect(controller.blocksForSelection(), isEmpty);
  });

  test('非块载荷与只读模式不执行粘贴', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 0), DocumentPosition(0, 3)),
    );
    final String payload = controller.copySelectionPayload();
    controller.setCaret(2, 5);

    expect(controller.pasteBlocksPayload('普通文本'), isFalse);
    expect(controller.pasteBlocksPayload('{"kind":"other"}'), isFalse);
    expect(controller.document.blocks.length, 3);

    controller.readOnly = true;
    expect(controller.pasteBlocksPayload(payload), isFalse);
    expect(
      controller.pasteBlocks(<BlockNode>[TextBlockNode(id: 'tmp')]),
      isFalse,
    );
    expect(controller.document.blocks.length, 3);
  });

  test('HTML 往返可粘贴为块', () {
    final String html = controller.toHtml();
    expect(html, contains('alpha'));
    expect(html, contains('gamma'));

    controller.setCaret(0, 0);
    expect(controller.pasteHtml(html), isTrue);
    expect(controller.document.blocks.length, greaterThan(3));
    expect(controller.document.plainText, contains('alpha'));
    expect(controller.document.plainText, contains('gamma'));
  });

  test('无有效内容的 HTML 不执行粘贴', () {
    final int before = controller.document.blocks.length;
    expect(controller.pasteHtml(''), isFalse);
    expect(controller.pasteHtml('   '), isFalse);
    expect(controller.pasteHtml('<html></html>'), isFalse);
    expect(controller.document.blocks.length, before);
  });

  test('内部块载荷与 HTML 剪贴板保留超过 32 列的合并格及拆分范围', () {
    final table = TableModel.empty(rowCount: 2, columnCount: 33)
        .setCell(0, 0, const TableCell(inlines: [InlineNode(text: '内容')]))
        .mergeCells(startRow: 0, startColumn: 0, endRow: 1, endColumn: 32)
        .table!;
    final source = NotemarkRichTextController(
      document: RichTextDocument.of([
        TableBlockNode(id: 'wide-table', table: table),
      ]),
    );
    addTearDown(source.dispose);
    source.selectAllIncremental();
    final payload = source.copySelectionPayload();
    final html = source.selectedHtml();
    expect(controller.pasteBlocksPayload(payload), isTrue);
    expect(controller.pasteHtml(html), isTrue);
    final tables = controller.document.blocks.items.whereType<TableBlockNode>();
    expect(tables, hasLength(2));
    for (final block in tables) {
      expect(block.table.cellAt(0, 0).colSpan, 33);
      expect(block.table.cellAt(0, 0).text, '内容');
      expect(block.table.isCovered(1, 32), isTrue);
      final split = block.table.splitCell(row: 0, column: 0).table!;
      expect(split.cellAt(1, 32).hidden, isFalse);
    }
  });

  test('粘贴外部 HTML 表格得到表格块而不是拼成一行的段落', () {
    const String html =
        '<table><thead><tr><th>文件</th><th>行数</th></tr></thead>'
        '<tbody><tr><td>a.parquet</td><td>200,000</td></tr></tbody></table>';
    controller.setCaret(0, 0);
    expect(controller.pasteHtml(html), isTrue);
    final Iterable<TableBlockNode> tables = controller.document.blocks.items
        .whereType<TableBlockNode>();
    expect(tables, hasLength(1));
    final TableModel table = tables.first.table;
    expect(table.columnCount, 2);
    expect(table.cellAt(1, 1).text, '200,000');
  });

  test('只有表格的 Markdown 文本可粘贴为表格块', () {
    const String source =
        '| 文件 | 行数 |\n| --- | --- |\n| a.parquet | 200,000 |\n| b.parquet | 50,043 |';
    controller.setCaret(0, 0);
    expect(controller.pasteMarkdown(source), isTrue);
    final Iterable<TableBlockNode> tables = controller.document.blocks.items
        .whereType<TableBlockNode>();
    expect(tables, hasLength(1));
    expect(tables.first.table.rowCount, 3);
    expect(tables.first.table.cellAt(2, 0).text, 'b.parquet');
  });

  test('剪切复制载荷并删除选区', () {
    controller.setSelection(
      const DocumentSelection(DocumentPosition(0, 2), DocumentPosition(2, 2)),
    );
    final String payload = controller.copySelectionPayload();
    expect(payload, isNotEmpty);

    final String cut = controller.cutSelection();
    expect(cut, 'pha\nbeta\nga');
    expect(controller.document.plainText, 'almma');
    expect(controller.document.blocks.length, 1);
  });

  test('toMarkdown 导出整篇 Markdown 源码', () {
    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'h',
          type: BlockType.heading2,
          inlines: const <InlineNode>[InlineNode(text: '标题')],
        ),
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[InlineNode(text: '正文')],
        ),
      ]),
    );
    addTearDown(controller.dispose);

    final String markdown = controller.toMarkdown();
    expect(markdown, contains('## 标题'));
    expect(markdown, contains('正文'));
    // 导出结果必须能被自身重新解析回等价内容。
    final RichTextDocument restored = const MarkdownCodec().decode(markdown);
    expect(restored.blockAt(0).type, BlockType.heading2);
    expect(restored.plainText, contains('正文'));
  });
}
