import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

void main() {
  group('JSON 编解码', () {
    test('文本/样式/代码/表格往返', () {
      final RichTextDocument document = RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'h',
          type: BlockType.heading1,
          inlines: const <InlineNode>[InlineNode(text: '标题')],
        ),
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[
            InlineNode(text: '加粗', marks: <InlineMark>{InlineMark.bold}),
            InlineNode(text: '与链接', link: 'https://example.com'),
          ],
        ),
        const CodeBlockNode(id: 'c', code: 'final x = 1;', language: 'dart'),
        TableBlockNode(
          id: 't',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'A')]),
                TableCell(inlines: <InlineNode>[const InlineNode(text: 'B')]),
              ],
            ],
            headerRows: 1,
          ),
        ),
      ]);

      final String encoded = const RichTextJsonCodec().encode(document);
      final RichTextDocument restored = const RichTextJsonCodec().decode(
        encoded,
      );

      expect(restored.blocks.length, 4);
      expect(restored.blockAt(0).type, BlockType.heading1);
      expect(
        (restored.blockAt(1) as TextBlockNode).inlines.first.marks,
        contains(InlineMark.bold),
      );
      expect((restored.blockAt(2) as CodeBlockNode).language, 'dart');
      expect(
        (restored.blockAt(3) as TableBlockNode).table.cellAt(0, 1).text,
        'B',
      );
    });
  });

  group('Markdown 编解码', () {
    test('常用块往返', () {
      final RichTextDocument document = RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'h2',
          type: BlockType.heading2,
          inlines: const <InlineNode>[InlineNode(text: '二级标题')],
        ),
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[
            InlineNode(text: '粗体', marks: <InlineMark>{InlineMark.bold}),
            InlineNode(text: ' 普通'),
            InlineNode(text: '链接', link: 'https://a.b'),
          ],
        ),
        TextBlockNode(
          id: 'ul',
          type: BlockType.bulletedList,
          inlines: const <InlineNode>[InlineNode(text: '条目')],
        ),
        TextBlockNode(
          id: 'todo',
          type: BlockType.todoList,
          attributes: const BlockAttributes(checked: true),
          inlines: const <InlineNode>[InlineNode(text: '完成')],
        ),
        const CodeBlockNode(id: 'code', code: 'x = 1', language: 'python'),
        TextBlockNode(
          id: 'quote',
          type: BlockType.quote,
          inlines: const <InlineNode>[InlineNode(text: '引用行')],
        ),
        TableBlockNode(
          id: 'table',
          table: TableModel(
            rows: <List<TableCell>>[
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '列1')]),
              ],
              <TableCell>[
                TableCell(inlines: <InlineNode>[const InlineNode(text: '值1')]),
              ],
            ],
            headerRows: 1,
          ),
        ),
        const DividerBlockNode(id: 'hr'),
      ]);

      final String markdown = const MarkdownCodec().encode(document);
      expect(markdown, contains('## 二级标题'));
      expect(markdown, contains('- [x] 完成'));
      expect(markdown, contains('```python'));
      expect(markdown, contains('|列1|'));

      final RichTextDocument restored = const MarkdownCodec().decode(markdown);
      expect(
        restored.blocks.items.any(
          (BlockNode b) => b.type == BlockType.heading2,
        ),
        isTrue,
      );
      expect(
        restored.blocks.items.any(
          (BlockNode b) => b.type == BlockType.todoList,
        ),
        isTrue,
      );
      expect(
        restored.blocks.items.any(
          (BlockNode b) => b.type == BlockType.codeBlock,
        ),
        isTrue,
      );
      expect(
        restored.blocks.items.any((BlockNode b) => b.type == BlockType.table),
        isTrue,
      );
      final TextBlockNode paragraph = restored.blocks.items
          .whereType<TextBlockNode>()
          .firstWhere((TextBlockNode b) => b.type == BlockType.paragraph);
      expect(
        paragraph.inlines.any(
          (InlineNode n) => n.marks.contains(InlineMark.bold),
        ),
        isTrue,
      );
    });

    test('内联解析嵌套样式与转义', () {
      final List<InlineNode> nodes = const MarkdownCodec().parseInline(
        r'**粗体 *斜体*** 与 \*字面\*',
      );
      final String text = InlineNodes.plainText(nodes);
      expect(text, contains('粗体'));
      expect(text, contains('字面'));
      expect(
        nodes.any((InlineNode n) => n.marks.contains(InlineMark.bold)),
        isTrue,
      );
    });

    test('YAML frontmatter 编解码与 JSON 存储往返保留', () {
      const String source = '---\ntitle: 我的标题\ntags: [a, b]\n---\n\n正文';
      final RichTextDocument document = const MarkdownCodec().decode(source);
      expect(document.frontmatter, contains('title: 我的标题'));
      expect(document.plainText, contains('正文'));

      final String encoded = const MarkdownCodec().encode(document);
      expect(encoded, startsWith('---\n'));
      expect(encoded, contains('tags: [a, b]'));

      final RichTextDocument markdownRound = const MarkdownCodec().decode(
        encoded,
      );
      expect(markdownRound.frontmatter, contains('title: 我的标题'));
      expect(markdownRound.frontmatter, contains('tags: [a, b]'));

      final String json = const RichTextJsonCodec().encode(document);
      final RichTextDocument jsonRound = const RichTextJsonCodec().decode(json);
      expect(jsonRound.frontmatter, contains('title: 我的标题'));
    });

    test('非法 YAML frontmatter 不抛异常', () {
      final RichTextDocument document = const MarkdownCodec().decode(
        '---\n: : :\n  - [\n---\n正文',
      );
      expect(document.frontmatter, isNotNull);
      expect(document.plainText, contains('正文'));
    });

    test('文件/嵌入块 Markdown 往返，旧视频指令降级为文件块', () {
      final RichTextDocument document = RichTextDocument.of(<BlockNode>[
        const FileBlockNode(id: 'f', name: '说明.pdf', path: r'C:\files\说明.pdf'),
        const EmbedBlockNode(id: 'e', url: 'https://a.b/embed', title: '嵌入内容'),
      ]);
      final String markdown = const MarkdownCodec().encode(document);
      expect(markdown, contains('::file[说明.pdf]'));
      expect(markdown, contains('::embed[嵌入内容](https://a.b/embed)'));
      expect(markdown, isNot(contains('::video')));

      final RichTextDocument restored = const MarkdownCodec().decode(markdown);
      expect(restored.blocks.length, 2);
      expect(restored.blockAt(0), isA<FileBlockNode>());
      expect((restored.blockAt(0) as FileBlockNode).name, '说明.pdf');
      expect(restored.blockAt(1), isA<EmbedBlockNode>());
      expect((restored.blockAt(1) as EmbedBlockNode).url, 'https://a.b/embed');

      final RichTextDocument legacy = const MarkdownCodec().decode(
        '::video[演示视频](https://a.b/v.mp4)',
      );
      expect(legacy.blockAt(0), isA<FileBlockNode>());
      expect((legacy.blockAt(0) as FileBlockNode).name, '演示视频');
      expect((legacy.blockAt(0) as FileBlockNode).path, 'https://a.b/v.mp4');
    });

    test('旧 JSON 视频块解码为文件块', () {
      final BlockNode block = BlockNode.fromJson(<String, dynamic>{
        'id': 'v1',
        'type': 'video',
        'source': 'https://a.b/v.mp4',
        'title': '演示视频',
      });
      expect(block, isA<FileBlockNode>());
      expect((block as FileBlockNode).name, '演示视频');
      expect(block.path, 'https://a.b/v.mp4');
      expect(block.toJson()['type'], 'file');
    });

    test('Markdown 特征判别', () {
      expect(MarkdownCodec.looksLikeMarkdown('# 标题\n\n- 项目\n\n**粗体**'), isTrue);
      expect(MarkdownCodec.looksLikeMarkdown('第一段\n第二段\n第三段'), isFalse);
      expect(MarkdownCodec.looksLikeMarkdown('2 * 3'), isFalse);
    });

    test('只有表格特征也识别为 Markdown 并解析成表格块', () {
      const String source = '| 文件 | 行数 |\n| --- | --- |\n| a | 1 |\n| b | 2 |';
      expect(MarkdownCodec.looksLikeMarkdown(source), isTrue);
      final RichTextDocument document = const MarkdownCodec().decode(source);
      expect(document.blocks.length, 1);
      expect(document.blockAt(0).type, BlockType.table);
      final TableModel table = (document.blockAt(0) as TableBlockNode).table;
      expect(table.rowCount, 3);
      expect(table.cellAt(1, 0).text, 'a');
    });

    test('正文夹竖线加分割线不误判为表格', () {
      expect(MarkdownCodec.looksLikeMarkdown('文件名 a|b\n\n第一段\n第二段'), isFalse);
      expect(MarkdownCodec.looksLikeMarkdown('第一段\n第二段\n---\n第三段'), isFalse);
    });

    test('管道表格列数不齐时统一补齐到最宽一列', () {
      final RichTextDocument document = const MarkdownCodec().decode(
        '| a | b | c |\n| --- | --- | --- |\n| 1 |\n| 1 | 2 | 3 |',
      );
      final TableModel table = (document.blockAt(0) as TableBlockNode).table;
      expect(table.columnCount, 3);
      expect(table.cellAt(1, 1).text, isEmpty);
      expect(table.cellAt(2, 2).text, '3');
      expect(table.columnAligns.length, 3);
    });
  });

  group('HTML 编解码', () {
    test('编码常用标签并可解码回数量', () {
      final RichTextDocument document = RichTextDocument.of(<BlockNode>[
        TextBlockNode(
          id: 'h',
          type: BlockType.heading1,
          inlines: const <InlineNode>[InlineNode(text: '标题')],
        ),
        TextBlockNode(
          id: 'p',
          inlines: const <InlineNode>[
            InlineNode(text: '加粗', marks: <InlineMark>{InlineMark.bold}),
          ],
        ),
        const DividerBlockNode(id: 'hr'),
      ]);

      final String html = const HtmlCodec().encode(document);
      expect(html, contains('<h1>'));
      expect(html, contains('<strong>'));
      expect(html, contains('<hr />'));

      final RichTextDocument restored = const HtmlCodec().decode(html);
      expect(restored.blocks.length, greaterThanOrEqualTo(2));
      expect(restored.blockAt(0).type, BlockType.heading1);
    });

    test('外部 HTML 表格还原为表格块并保留单元格与列数', () {
      const String html =
          '<h2>已导出的数据</h2>'
          '<table><thead><tr><th>文件</th><th>行数</th><th>区间</th></tr></thead>'
          '<tbody>'
          '<tr><td><code>a.parquet</code></td><td>200,000</td><td>2018-05-31</td></tr>'
          '<tr><td><strong>重要</strong></td><td>50,043</td><td>8.5</td></tr>'
          '</tbody></table>'
          '<p>后续</p>';
      final RichTextDocument restored = const HtmlCodec().decode(html);
      expect(restored.blocks.length, 3);
      expect(restored.blockAt(0).type, BlockType.heading2);
      final TableModel table = (restored.blockAt(1) as TableBlockNode).table;
      expect(table.rowCount, 3);
      expect(table.columnCount, 3);
      expect(table.headerRows, 1);
      expect(table.cellAt(1, 0).text, 'a.parquet');
      expect(table.cellAt(2, 1).text, '50,043');
      expect(
        table
            .cellAt(2, 0)
            .inlines
            .any((InlineNode node) => node.marks.contains(InlineMark.bold)),
        isTrue,
      );
      expect(restored.blockAt(2).plainText, '后续');
    });

    test('HTML 表格跨行列与省略闭合标签均按网格展开', () {
      TableModel decodeTable(String html) =>
          (const HtmlCodec().decode(html).blockAt(0) as TableBlockNode).table;

      final TableModel colspan = decodeTable(
        '<table><tr><td colspan="2">合并</td><td>c</td></tr>'
        '<tr><td>1</td><td>2</td><td>3</td></tr></table>',
      );
      expect(colspan.columnCount, 3);
      expect(colspan.cellAt(0, 0).text, '合并');
      expect(colspan.cellAt(0, 0).colSpan, 2);
      expect(colspan.cellAt(0, 1).hidden, isTrue);
      expect(colspan.cellAt(0, 1).text, isEmpty);

      final TableModel rowspan = decodeTable(
        '<table><tr><td rowspan="2">纵向</td><td>b</td></tr>'
        '<tr><td>c</td></tr></table>',
      );
      expect(rowspan.rowCount, 2);
      expect(rowspan.columnCount, 2);
      expect(rowspan.cellAt(0, 0).text, '纵向');
      expect(rowspan.cellAt(0, 0).rowSpan, 2);
      expect(rowspan.cellAt(1, 0).hidden, isTrue);
      expect(rowspan.cellAt(1, 1).text, 'c');

      final TableModel unclosed = decodeTable(
        '<table><tr><td>a<td>b<tr><td>1<td>2</table>',
      );
      expect(unclosed.rowCount, 2);
      expect(unclosed.cellAt(0, 1).text, 'b');
      expect(unclosed.cellAt(1, 0).text, '1');
    });

    test('表格单元格压成单行并保留内联样式', () {
      final TableModel table =
          (const HtmlCodec()
                      .decode(
                        '<table><tr><td>a&nbsp;b</td><td>c|d</td></tr>'
                        '<tr><td><p>多行</p><p>段落</p></td><td>x</td></tr></table>',
                      )
                      .blockAt(0)
                  as TableBlockNode)
              .table;
      expect(table.cellAt(0, 0).text, 'a b');
      expect(table.cellAt(0, 1).text, 'c|d');
      expect(table.cellAt(1, 0).text, '多行 段落');
    });
  });

  test('Schema 保证至少一个块', () {
    const DocumentSchema schema = DocumentSchema();
    final RichTextDocument document = schema.normalize(
      RichTextDocument.of(<BlockNode>[]),
    );
    expect(document.blocks.length, 1);
    expect(document.blockAt(0).type, BlockType.paragraph);
  });
}
