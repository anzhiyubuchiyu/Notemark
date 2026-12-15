import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  const codec = MarkdownCodec();

  test('普通表格保持管道写法，合并格往返保留布局、样式、换行及邻接正文', () {
    final basic = codec.decode('|甲|乙|丙|\n|---|---|---:|\n|**一**|二|三|\n|四|五|六|');
    expect(codec.encode(basic), startsWith('|甲|乙|丙|'));
    final table = (basic.blockAt(0) as TableBlockNode).table;
    final merged = table
        .mergeCells(startRow: 1, startColumn: 0, endRow: 2, endColumn: 1)
        .table!;
    final source = codec.encode(
      RichTextDocument.of([TableBlockNode(id: 'table', table: merged)]),
    );
    expect(source, contains('rowspan="2"'));
    expect(source, contains('colspan="2"'));
    final decoded = codec.decode('前文\n$source后文');
    expect(decoded.blocks.length, 3);
    expect(decoded.blockAt(0).plainText, '前文');
    expect(decoded.blockAt(2).plainText, '后文');
    final restored = (decoded.blockAt(1) as TableBlockNode).table;
    expect(restored.cellAt(1, 0).text, '一\n二\n四\n五');
    expect(
      restored.cellAt(1, 0).inlines.first.marks,
      contains(InlineMark.bold),
    );
    expect(restored.cellAt(2, 1).hidden, isTrue);
    expect(restored.cellAt(2, 2).text, '六');
    expect(restored.columnAligns.last, BlockAlignment.right);
    expect(codec.encode(codec.decode(source)), source);
    final split = restored.splitCell(row: 1, column: 0).table!;
    final splitDoc = RichTextDocument.of([
      TableBlockNode(id: 'split', table: split),
    ]);
    final roundtrip =
        (codec.decode(codec.encode(splitDoc)).blockAt(0) as TableBlockNode)
            .table;
    expect(roundtrip.cellAt(1, 0).text, '一\n二\n四\n五');
    expect(roundtrip.cellAt(2, 1).hidden, isFalse);
  });

  test('HTML 表格只识别完整独立块，围栏、未闭合内容和同行尾文保持原样', () {
    const html = '<table><tr><td>文本</td></tr></table>';
    expect(MarkdownCodec.looksLikeMarkdown(html), isTrue);
    expect(MarkdownCodec.looksLikeMarkdown('$html 后文'), isFalse);
    expect(codec.decode('```html\n$html\n```').blockAt(0).plainText, html);
    expect(codec.decode('$html 后文').plainText, '$html 后文');
    expect(codec.decode('<table>\n未闭合').plainText, '<table>\n未闭合');
    expect(
      codec.decode('<table>\n<tr><td>1</td></tr>\n</table>').blockAt(0),
      isA<TableBlockNode>(),
    );
    expect(
      codec.decode('<table>\n```html\n</table>\n```').blockAt(1),
      isA<CodeBlockNode>(),
    );
    const excessive = '<table><tr><td colspan="999999999">文本</td></tr></table>';
    expect(codec.decode(excessive).plainText, excessive);
  });

  test('无表头与多行表头都不增加空行，格内特殊字符与属性只解码一次', () {
    const html =
        '<table><tr><td><a href="a&amp;b"><u>**a|b**</u></a><br />&amp;lt;</td></tr>'
        '<tr><td><span style="color:#abc">颜色</span></td></tr></table>';
    final table = (codec.decode(html).blockAt(0) as TableBlockNode).table;
    expect(table.headerRows, 0);
    for (final count in [0, 2]) {
      final doc = RichTextDocument.of([
        TableBlockNode(id: 't', table: table.setHeaderRows(count)),
      ]);
      final restored =
          (codec.decode(codec.encode(doc)).blockAt(0) as TableBlockNode).table;
      expect(restored.headerRows, count);
      expect(restored.rowCount, 2);
      final cell = restored.cellAt(0, 0);
      expect(cell.text, '**a|b**\n&lt;');
      expect(cell.inlines.first.link, 'a&b');
      expect(cell.inlines.first.marks, contains(InlineMark.underline));
      expect(restored.cellAt(1, 0).inlines.single.textColor, 0xffaabbcc);
    }
  });

  test('增删行列调整合并范围，删除锚点后保留剩余区域的内容', () {
    final table =
        (codec.decode('|甲|乙|丙|\n|---|---|---|\n|一|二|三|').blockAt(0)
                as TableBlockNode)
            .table;
    final merged = table
        .mergeCells(startRow: 0, startColumn: 0, endRow: 1, endColumn: 1)
        .table!;
    final expanded = merged.insertColumn(1).insertRow(1);
    expect(expanded.cellAt(0, 0).colSpan, 3);
    expect(expanded.cellAt(0, 0).rowSpan, 3);
    expect(expanded.cellAt(1, 1).hidden, isTrue);
    final smaller = expanded.deleteColumn(0).deleteRow(0);
    expect(smaller.cellAt(0, 0).text, '甲\n乙\n一\n二');
    expect(smaller.cellAt(0, 0).colSpan, 2);
    expect(smaller.cellAt(1, 1).hidden, isTrue);
    expect(smaller.cellAt(1, 2).text, '三');
    final single = smaller.deleteRow(1).deleteColumn(1);
    expect(single.cellAt(0, 0).merged, isFalse);
    expect(single.cellAt(0, 0).hidden, isFalse);
  });

  test('表格转义竖线在解析时保留在原单元格', () {
    final document = codec.decode(
      '| 表达式 | 说明 |\n| --- | --- |\n| a\\|b | 位运算 |',
    );
    final table = (document.blockAt(0) as TableBlockNode).table;
    expect(table.columnCount, 2);
    expect(table.cellAt(1, 0).text, 'a|b');
    expect(table.cellAt(1, 1).text, '位运算');
  });

  test('表格内联样式经过保存和重新打开后保留', () {
    final original = codec.decode('| 名称 |\n| --- |\n| **重要** |');
    final restored = codec.decode(codec.encode(original));
    final cell = (restored.blockAt(0) as TableBlockNode).table.cellAt(1, 0);
    expect(cell.text, '重要');
    expect(cell.inlines.single.marks, contains(InlineMark.bold));
  });

  test('无序列表打断有序列表后，保存的序号重新从 1 开始', () {
    final original = RichTextDocument.of([
      const TextBlockNode(
        id: 'n1',
        type: BlockType.numberedList,
        inlines: [InlineNode(text: '第一项')],
      ),
      const TextBlockNode(
        id: 'n2',
        type: BlockType.numberedList,
        inlines: [InlineNode(text: '第二项')],
      ),
      const TextBlockNode(
        id: 'b1',
        type: BlockType.bulletedList,
        inlines: [InlineNode(text: '无序项')],
      ),
      const TextBlockNode(
        id: 'n3',
        type: BlockType.numberedList,
        inlines: [InlineNode(text: '另一段第一项')],
      ),
    ]);
    final String markdown = codec.encode(original);
    expect(markdown, contains('1. 第一项'));
    expect(markdown, contains('2. 第二项'));
    expect(markdown, contains('1. 另一段第一项'));
    // 重新解析后的序号与保存文本一致。
    final restored = codec.decode(markdown);
    final Map<String, int> numbers = ListNumbering.numbersByBlockId(restored);
    expect(restored.blocks.items.map((block) => numbers[block.id]).toList(), [
      1,
      2,
      0,
      1,
    ]);
  });

  test('代码正文包含三个反引号围栏时保存后保留完整代码和后文', () {
    final original = RichTextDocument.of([
      const CodeBlockNode(
        id: 'code',
        language: 'markdown',
        code: '前半段\n```\n后半段',
      ),
      TextBlockNode(
        id: 'after',
        inlines: const [InlineNode(text: '代码之后')],
      ),
    ]);
    final restored = codec.decode(codec.encode(original));
    expect(restored.blocks.length, 2);
    expect((restored.blockAt(0) as CodeBlockNode).code, '前半段\n```\n后半段');
    expect(restored.blockAt(1).plainText, '代码之后');
  });

  test('四个反引号的围栏解析时正确闭合并保留后文', () {
    final document = codec.decode('````markdown\n```\n示例\n```\n````\n\n后文');
    expect(document.blocks.length, 2);
    expect((document.blockAt(0) as CodeBlockNode).code, '```\n示例\n```');
    expect(document.blockAt(1).plainText, '后文');
  });

  test('普通段落开头的数字和点号保存后不转换为列表', () {
    final original = RichTextDocument.of([
      TextBlockNode(
        id: 'paragraph',
        inlines: const [InlineNode(text: '1. 保留原文')],
      ),
    ]);
    final restored = codec.decode(codec.encode(original));
    expect(restored.blockAt(0).type, BlockType.paragraph);
    expect(restored.blockAt(0).plainText, '1. 保留原文');
  });

  for (final target in [
    'https://example.com/含 空格',
    'https://example.com/a(b)/c(d)',
    'https://example.com/a(b(c))/d',
    r'C:\docs\file (1).md',
    r'https://example.com/a\b(c)',
  ]) {
    test('链接目标往返保留：$target', () {
      final original = RichTextDocument.of([
        TextBlockNode(
          id: 'p',
          inlines: [InlineNode(text: '链接', link: target)],
        ),
      ]);
      final restored = codec.decode(codec.encode(original));
      final inline = (restored.blockAt(0) as TextBlockNode).inlines.single;
      expect(inline.text, '链接');
      expect(inline.link, target);
    });
  }

  for (final code in [r'a\*b', r'$x$ **粗体**', 'a`b', '`a`', '  a  ']) {
    test('内联代码内容往返保留：$code', () {
      final original = RichTextDocument.of([
        TextBlockNode(
          id: 'p',
          inlines: [
            InlineNode(text: code, marks: const {InlineMark.code}),
          ],
        ),
      ]);
      final restored = codec.decode(codec.encode(original));
      final inline = (restored.blockAt(0) as TextBlockNode).inlines.single;
      expect(inline.text, code);
      expect(inline.marks, contains(InlineMark.code));
    });
  }

  test('粗体与斜体叠加往返保留文字和两种样式', () {
    final original = RichTextDocument.of([
      TextBlockNode(
        id: 'p',
        inlines: const [
          InlineNode(text: '强调', marks: {InlineMark.bold, InlineMark.italic}),
        ],
      ),
    ]);
    final restored = codec.decode(codec.encode(original));
    final inlines = (restored.blockAt(0) as TextBlockNode).inlines;
    expect(InlineNodes.plainText(inlines), '强调');
    expect(
      inlines.single.marks,
      containsAll([InlineMark.bold, InlineMark.italic]),
    );
  });

  test('图片未设置宽度与对齐时仍输出纯 Markdown 语法', () {
    final document = RichTextDocument.of([
      const ImageBlockNode(id: 'img', source: 'assets/a.png', alt: '封面'),
    ]);
    expect(codec.encode(document), '![封面](assets/a.png)\n');
    final restored = codec.decode(codec.encode(document));
    final image = restored.blockAt(0) as ImageBlockNode;
    expect(image.width, isNull);
    expect(image.alignment, BlockAlignment.center);
  });

  test('图片宽度与对齐经过保存和重新打开后保留', () {
    final document = RichTextDocument.of([
      const ImageBlockNode(
        id: 'img',
        source: r'C:\space\assets\a.png',
        alt: '封面',
        width: 420,
        alignment: BlockAlignment.right,
      ),
    ]);
    final encoded = codec.encode(document);
    expect(encoded, contains('<img'));
    expect(encoded, contains('width="420"'));
    final restored = codec.decode(encoded);
    final image = restored.blockAt(0) as ImageBlockNode;
    expect(image.source, r'C:\space\assets\a.png');
    expect(image.alt, '封面');
    expect(image.width, 420);
    expect(image.alignment, BlockAlignment.right);
  });

  test('整行 img 标签解析为图片块，正文中的 img 标签不误判', () {
    final document = codec.decode(
      '正文含 <img src="a.png" alt="内联"> 标签\n\n'
      '<img src="b.png" alt="独立" width="300" data-align="left">',
    );
    expect(document.blocks.length, 2);
    expect(document.blockAt(0).plainText, contains('<img'));
    final image = document.blockAt(1) as ImageBlockNode;
    expect(image.source, 'b.png');
    expect(image.width, 300);
    expect(image.alignment, BlockAlignment.left);
  });

  test('文档序列化以换行结尾', () {
    final document = RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'p',
        inlines: const <InlineNode>[InlineNode(text: '正文')],
      ),
    ]);
    expect(codec.encode(document), endsWith('\n'));
  });

  test('表格与代码块相邻时中间保留空行', () {
    final document = RichTextDocument.of(<BlockNode>[
      TableBlockNode(
        id: 't',
        table: TableModel.empty(rowCount: 2, columnCount: 2),
      ),
      CodeBlockNode(id: 'c', code: 'const a = 1;', language: 'dart'),
    ]);
    final String markdown = codec.encode(document);
    expect(markdown, contains('|\n\n```dart'));
    // 反向相邻也应空行分隔。
    final reversed = RichTextDocument.of(<BlockNode>[
      CodeBlockNode(id: 'c', code: 'const a = 1;', language: 'dart'),
      TableBlockNode(
        id: 't',
        table: TableModel.empty(rowCount: 2, columnCount: 2),
      ),
    ]);
    expect(codec.encode(reversed), contains('```\n\n|'));
  });
}
