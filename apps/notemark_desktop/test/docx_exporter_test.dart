import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/docx_exporter.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

const String _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP8z8Dwn4GBgQEADQUCAOAHawIAAAAASUVORK5CYII=';

String _xml(Archive archive, String name) =>
    utf8.decode(archive.findFile(name)!.content as List<int>);

void main() {
  test('旧字符串接口输出真实 DOCX 部件、XML 转义及空段落', () async {
    final Uint8List bytes = await const DocumentDocxExporter().build(
      title: '标题 & <测试>',
      body: '第一行\n\n第二行 > 内容',
    );
    final Archive archive = ZipDecoder().decodeBytes(bytes);
    for (final String name in <String>[
      '[Content_Types].xml',
      '_rels/.rels',
      'word/document.xml',
      'word/styles.xml',
      'word/_rels/document.xml.rels',
    ]) {
      expect(archive.findFile(name), isNotNull);
    }
    final String document = _xml(archive, 'word/document.xml');
    expect(document, contains('标题 &amp; &lt;测试&gt;'));
    expect(document, contains('第二行 &gt; 内容'));
    expect(document, contains('<w:pStyle w:val="Title"/>'));
    expect(document, contains('<w:p/>'));
    expect(document, contains('<w:sectPr>'));
    expect(document, isNot(contains('altChunk')));
    expect(
      archive.files.any((ArchiveFile file) => file.name.endsWith('.html')),
      isFalse,
    );
  });

  test('标题、全部行内标记、颜色、超链接、公式和块样式使用 Word 结构', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      const TextBlockNode(
        id: 'h1',
        type: BlockType.heading1,
        inlines: <InlineNode>[InlineNode(text: '一级')],
      ),
      const TextBlockNode(
        id: 'h2',
        type: BlockType.heading2,
        inlines: <InlineNode>[InlineNode(text: '二级')],
      ),
      const TextBlockNode(
        id: 'h3',
        type: BlockType.heading3,
        inlines: <InlineNode>[InlineNode(text: '三级')],
      ),
      const TextBlockNode(
        id: 'marks',
        attributes: BlockAttributes(
          alignment: BlockAlignment.center,
          fontSize: 14,
        ),
        inlines: <InlineNode>[
          InlineNode(
            text: '粗斜下划删除',
            marks: <InlineMark>{
              InlineMark.bold,
              InlineMark.italic,
              InlineMark.underline,
              InlineMark.strikethrough,
            },
          ),
          InlineNode(text: '下标', marks: <InlineMark>{InlineMark.subscript}),
          InlineNode(text: '上标', marks: <InlineMark>{InlineMark.superscript}),
          InlineNode(
            text: '彩色代码',
            marks: <InlineMark>{InlineMark.code},
            textColor: 0xff123456,
            backgroundColor: 0xffaabbcc,
          ),
          InlineNode(text: '半透明', textColor: 0x80123456),
          InlineNode(text: '链接', link: 'https://example.test/?a=1&b=2'),
          InlineNode(text: r'\frac{a}{b}', formula: true),
          InlineNode(text: '换行\n制表\t文本'),
        ],
      ),
      const TextBlockNode(
        id: 'quote',
        type: BlockType.quote,
        inlines: <InlineNode>[InlineNode(text: '引用')],
      ),
      const TextBlockNode(
        id: 'callout',
        type: BlockType.callout,
        attributes: BlockAttributes(calloutVariant: 'warning'),
        inlines: <InlineNode>[InlineNode(text: '提示正文')],
      ),
      const TextBlockNode(
        id: 'toggle',
        type: BlockType.toggle,
        attributes: BlockAttributes(collapsed: true),
        inlines: <InlineNode>[InlineNode(text: '折叠标题')],
      ),
      const TextBlockNode(
        id: 'child',
        attributes: BlockAttributes(indent: 1),
        inlines: <InlineNode>[InlineNode(text: '折叠正文保留')],
      ),
      const CodeBlockNode(id: 'code', code: 'final x = 1;', language: 'dart'),
      const CodeBlockNode(
        id: 'formula',
        type: BlockType.formula,
        code: r'\sum_{i=1}^{n} i',
      ),
      const CodeBlockNode(
        id: 'mermaid',
        type: BlockType.mermaid,
        code: 'flowchart LR\n A --> B',
      ),
      const FileBlockNode(
        id: 'file',
        name: '附件.txt',
        path: 'file:///C:/attachments/a.txt',
      ),
      const EmbedBlockNode(
        id: 'embed',
        url: 'https://example.test/embed',
        title: '嵌入内容',
      ),
      const DividerBlockNode(id: 'rule', color: 0xff112233),
    ]);
    final Archive archive = ZipDecoder().decodeBytes(
      await const DocumentDocxExporter().build(
        title: '富文档',
        body: 'FALLBACK_MUST_NOT_APPEAR',
        richDocument: source,
      ),
    );
    final String document = _xml(archive, 'word/document.xml');
    for (final String fragment in <String>[
      'Heading1',
      'Heading2',
      'Heading3',
      '<w:b/>',
      '<w:i/>',
      '<w:u w:val="single"/>',
      '<w:strike/>',
      'w:val="subscript"',
      'w:val="superscript"',
      'w:val="123456"',
      'w:fill="AABBCC"',
      'w:val="8899AA"',
      'w:val="center"',
      '<w:br/>',
      '<w:tab/>',
      'w:val="Quote"',
      'w:val="Code"',
      'Consolas',
      'Cambria Math',
      r'$\frac{a}{b}$',
      r'\sum_{i=1}^{n} i',
      'A --&gt; B',
      '折叠正文保留',
      'w:color="112233"',
    ]) {
      expect(document, contains(fragment), reason: fragment);
    }
    expect(document, isNot(contains('FALLBACK_MUST_NOT_APPEAR')));
    final String relationships = _xml(archive, 'word/_rels/document.xml.rels');
    expect(
      relationships,
      contains(
        'Target="https://example.test/?a=1&amp;b=2" TargetMode="External"',
      ),
    );
    expect(relationships, contains('file:///C:/attachments/a.txt'));
    expect(document, contains('<w:hyperlink r:id="'));
    for (final RegExpMatch run in RegExp(
      r'<w:rPr>(.*?)</w:rPr>',
    ).allMatches(document)) {
      expect(
        RegExp('<w:shd ').allMatches(run.group(1)!).length,
        lessThanOrEqualTo(1),
      );
      expect(
        RegExp('<w:rFonts ').allMatches(run.group(1)!).length,
        lessThanOrEqualTo(1),
      );
    }
  });

  test('原生多级编号在新列表重新开始，任务项保留真实复选状态', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      const TextBlockNode(
        id: 'one',
        type: BlockType.numberedList,
        inlines: <InlineNode>[InlineNode(text: '第一项')],
      ),
      const TextBlockNode(
        id: 'nested',
        type: BlockType.numberedList,
        attributes: BlockAttributes(indent: 1),
        inlines: <InlineNode>[InlineNode(text: '子项')],
      ),
      const TextBlockNode(
        id: 'bullet',
        type: BlockType.bulletedList,
        inlines: <InlineNode>[InlineNode(text: '无序项')],
      ),
      const TextBlockNode(
        id: 'two',
        type: BlockType.numberedList,
        inlines: <InlineNode>[InlineNode(text: '第二项')],
      ),
      const TextBlockNode(
        id: 'separator',
        inlines: <InlineNode>[InlineNode(text: '分隔正文')],
      ),
      const TextBlockNode(
        id: 'restart',
        type: BlockType.numberedList,
        inlines: <InlineNode>[InlineNode(text: '重新开始')],
      ),
      const TextBlockNode(
        id: 'done',
        type: BlockType.todoList,
        attributes: BlockAttributes(checked: true),
        inlines: <InlineNode>[InlineNode(text: '完成')],
      ),
      const TextBlockNode(
        id: 'pending',
        type: BlockType.todoList,
        inlines: <InlineNode>[InlineNode(text: '待办')],
      ),
    ]);
    final Archive archive = ZipDecoder().decodeBytes(
      await const DocumentDocxExporter().build(
        title: '列表',
        richDocument: source,
      ),
    );
    final String document = _xml(archive, 'word/document.xml');
    final List<String> ids = RegExp(
      r'<w:numId w:val="(\d+)"/>',
    ).allMatches(document).map((RegExpMatch match) => match.group(1)!).toList();
    expect(ids.length, 5);
    expect(ids[0], ids[1]);
    expect(ids[0], ids[3]);
    expect(ids[0], isNot(ids[2]));
    expect(ids[0], isNot(ids[4]));
    expect(document, contains('<w:ilvl w:val="1"/>'));
    expect(document, contains('<w14:checked w14:val="1"/>'));
    expect(document, contains('<w14:checked w14:val="0"/>'));
    final String numbering = _xml(archive, 'word/numbering.xml');
    expect(numbering, contains('<w:numFmt w:val="bullet"/>'));
    expect(numbering, contains('<w:numFmt w:val="decimal"/>'));
    for (final String id in ids) {
      expect(numbering, contains('<w:num w:numId="$id">'));
    }
  });

  test('横纵合并表格、表头、列宽、背景与真实图片关系完整', () async {
    final Uint8List imageBytes = base64Decode(_pixel);
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      TableBlockNode(
        id: 'table',
        table: TableModel(
          columnWidths: <double?>[100, 150, 100],
          columnAligns: <BlockAlignment>[
            BlockAlignment.left,
            BlockAlignment.center,
            BlockAlignment.right,
          ],
          rows: <List<TableCell>>[
            const <TableCell>[
              TableCell(inlines: <InlineNode>[InlineNode(text: 'H1')]),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'H2')]),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'H3')]),
            ],
            const <TableCell>[
              TableCell(
                colSpan: 2,
                rowSpan: 2,
                backgroundColor: 0xffaabbcc,
                inlines: <InlineNode>[
                  InlineNode(
                    text: 'MERGED_CELL',
                    marks: <InlineMark>{InlineMark.bold},
                  ),
                ],
              ),
              TableCell(hidden: true),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'R1')]),
            ],
            const <TableCell>[
              TableCell(hidden: true),
              TableCell(hidden: true),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'R2')]),
            ],
          ],
        ),
      ),
      const ImageBlockNode(
        id: 'image',
        source: 'app://image',
        alt: '红色像素',
        width: 128,
        alignment: BlockAlignment.center,
      ),
    ]);
    final Archive archive = ZipDecoder().decodeBytes(
      await const DocumentDocxExporter().build(
        title: '表格与图片',
        richDocument: source,
        imageResolver: (String source) async =>
            source == 'app://image' ? imageBytes : null,
      ),
    );
    final String document = _xml(archive, 'word/document.xml');
    expect(RegExp('MERGED_CELL').allMatches(document).length, 1);
    expect(RegExp('<w:gridSpan w:val="2"/>').allMatches(document).length, 2);
    expect(document, contains('<w:vMerge w:val="restart"/>'));
    expect(document, contains('<w:vMerge/>'));
    expect(document, contains('<w:tblHeader/>'));
    expect(document, contains('<w:tblLayout w:type="fixed"/>'));
    expect(document, contains('<w:shd w:fill="AABBCC"/>'));
    final List<int> grid = RegExp(r'<w:gridCol w:w="(\d+)"/>')
        .allMatches(document)
        .map((RegExpMatch m) => int.parse(m.group(1)!))
        .toList();
    expect(grid.reduce((int a, int b) => a + b), 9026);
    expect(archive.findFile('word/media/image1.png')!.content, imageBytes);
    expect(
      _xml(archive, '[Content_Types].xml'),
      contains('Extension="png" ContentType="image/png"'),
    );
    final String relationshipId = RegExp(
      r'<a:blip r:embed="([^"]+)"/>',
    ).firstMatch(document)!.group(1)!;
    expect(
      _xml(archive, 'word/_rels/document.xml.rels'),
      contains(
        'Id="$relationshipId" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"',
      ),
    );
    expect(document, contains('<wp:extent cx="1219200" cy="609600"/>'));
    expect(document, contains('descr="红色像素"'));
  });

  test('WebP 图片转换为 Word 可直接读取的 PNG 部件', () async {
    final Uint8List webp = base64Decode(
      'UklGRhwAAABXRUJQVlA4TA8AAAAvAQAAAAcQ/Y/+ByKi/wEA',
    );
    final Archive archive = ZipDecoder().decodeBytes(
      await const DocumentDocxExporter().build(
        title: 'WebP',
        richDocument: RichTextDocument.of(<BlockNode>[
          const ImageBlockNode(id: 'webp', source: 'app://webp'),
        ]),
        imageResolver: (String source) async => webp,
      ),
    );
    final List<int> png =
        archive.findFile('word/media/image1.png')!.content as List<int>;
    expect(png.take(8), <int>[137, 80, 78, 71, 13, 10, 26, 10]);
    expect(_xml(archive, 'word/document.xml'), contains('<w:drawing>'));
  });

  test('图片从 data URI 或明确附件根目录解析，缺失图片保留替代信息', () async {
    final Directory directory = await Directory.systemTemp.createTemp(
      'notemark-docx-images-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final File file = File('${directory.path}/pixel.png');
    await file.writeAsBytes(base64Decode(_pixel));
    expect(
      await loadDocumentExportImage(
        'pixel.png',
        attachmentsRoot: directory.path,
      ),
      base64Decode(_pixel),
    );
    expect(
      await loadDocumentExportImage('data:image/png;base64,$_pixel'),
      base64Decode(_pixel),
    );
    expect(
      await loadDocumentExportImage(
        '../pixel.png',
        attachmentsRoot: directory.path,
      ),
      isNull,
    );
    expect(
      await loadDocumentExportImage('https://example.test/pixel.png'),
      isNull,
    );
    final Archive archive = ZipDecoder().decodeBytes(
      await const DocumentDocxExporter().build(
        title: '图片',
        richDocument: RichTextDocument.of(<BlockNode>[
          const ImageBlockNode(
            id: 'missing',
            source: 'missing.png',
            alt: '原图缺失',
          ),
        ]),
      ),
    );
    expect(_xml(archive, 'word/document.xml'), contains('[图片不可用：原图缺失]'));
  });

  test('导出文件支持旧调用与富文档参数', () async {
    final Directory directory = await Directory.systemTemp.createTemp(
      'notemark-docx-export-',
    );
    addTearDown(() => directory.delete(recursive: true));
    for (final bool rich in <bool>[false, true]) {
      final String path = '${directory.path}/${rich ? 'rich' : 'plain'}.docx';
      await const DocumentDocxExporter().exportDocx(
        title: '导出',
        body: '旧接口正文',
        targetPath: path,
        richDocument: rich
            ? RichTextDocument.of(<BlockNode>[
                const TextBlockNode(
                  id: 'rich',
                  type: BlockType.heading1,
                  inlines: <InlineNode>[InlineNode(text: '富文档正文')],
                ),
              ])
            : null,
      );
      final Archive archive = ZipDecoder().decodeBytes(
        await File(path).readAsBytes(),
      );
      expect(
        _xml(archive, 'word/document.xml'),
        contains(rich ? '富文档正文' : '旧接口正文'),
      );
    }
  });
}
