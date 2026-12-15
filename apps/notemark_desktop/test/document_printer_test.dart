import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/document_printer.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:pdf/pdf.dart';

const String _pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGP8z8Dwn4GBgQEADQUCAOAHawIAAAAASUVORK5CYII=';

String _pdf(Uint8List bytes) => latin1.decode(bytes);

/// 从未压缩的内容流读取 PDF 字符串，排除标题等文件元数据。
String _paintedText(String pdf) {
  final StringBuffer text = StringBuffer();
  for (final RegExpMatch stream in RegExp(
    r'stream\r?\n(.*?)endstream',
    dotAll: true,
  ).allMatches(pdf)) {
    final String content = stream.group(1)!;
    if (!content.contains('BT ') || !content.contains('TJ')) continue;
    for (final RegExpMatch literal in RegExp(
      r'\(((?:\\.|[^\\)])*)\)',
      dotAll: true,
    ).allMatches(content)) {
      text.write(
        literal.group(1)!.replaceAllMapped(
          RegExp(r'\\([nrtbf()\\]|[0-7]{1,3})'),
          (Match escape) {
            final String value = escape.group(1)!;
            final int? octal = int.tryParse(value, radix: 8);
            if (octal != null) return String.fromCharCode(octal);
            return switch (value) {
              'n' => '\n',
              'r' => '\r',
              't' => '\t',
              'b' => '\b',
              'f' => '\f',
              _ => value,
            };
          },
        ),
      );
    }
  }
  return text.toString();
}

bool _containsFill(String pdf, int red, int green, int blue) =>
    RegExp(r'([\d.]+) ([\d.]+) ([\d.]+) rg')
        .allMatches(pdf)
        .any(
          (RegExpMatch match) =>
              (double.parse(match.group(1)!) - red / 255).abs() < .0001 &&
              (double.parse(match.group(2)!) - green / 255).abs() < .0001 &&
              (double.parse(match.group(3)!) - blue / 255).abs() < .0001,
        );

void main() {
  test('旧字符串接口和文件导出继续可用', () async {
    final Uint8List bytes = await const DocumentPrinter(useSystemFonts: false)
        .buildPdf(
          title: 'Document',
          body: 'first line\nsecond line',
          compress: false,
        );
    expect(bytes.take(4), <int>[37, 80, 68, 70]);
    expect(_paintedText(_pdf(bytes)), contains('first line'));
    expect(_paintedText(_pdf(bytes)), contains('second line'));
    final Directory directory = await Directory.systemTemp.createTemp(
      'notemark-pdf-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final String path = '${directory.path}/document.pdf';
    await const DocumentPrinter(
      useSystemFonts: false,
    ).exportPdf(title: 'Document', body: 'Exported content', targetPath: path);
    expect(await File(path).length(), greaterThan(1000));
  });

  test('标题层级、字体标记、上下标、颜色和超链接进入真实 PDF', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      const TextBlockNode(
        id: 'h1',
        type: BlockType.heading1,
        inlines: <InlineNode>[InlineNode(text: 'HeadingOne')],
      ),
      const TextBlockNode(
        id: 'h2',
        type: BlockType.heading2,
        inlines: <InlineNode>[InlineNode(text: 'HeadingTwo')],
      ),
      const TextBlockNode(
        id: 'h3',
        type: BlockType.heading3,
        inlines: <InlineNode>[InlineNode(text: 'HeadingThree')],
      ),
      const TextBlockNode(
        id: 'styled',
        inlines: <InlineNode>[
          InlineNode(text: 'Bold', marks: <InlineMark>{InlineMark.bold}),
          InlineNode(text: 'Italic', marks: <InlineMark>{InlineMark.italic}),
          InlineNode(
            text: 'Both',
            marks: <InlineMark>{InlineMark.bold, InlineMark.italic},
          ),
          InlineNode(
            text: 'Decorations',
            marks: <InlineMark>{InlineMark.underline, InlineMark.strikethrough},
          ),
          InlineNode(text: 'Sub', marks: <InlineMark>{InlineMark.subscript}),
          InlineNode(text: 'Sup', marks: <InlineMark>{InlineMark.superscript}),
          InlineNode(
            text: 'Colored',
            textColor: 0xff123456,
            backgroundColor: 0xffaabbcc,
          ),
          InlineNode(text: 'LinkLabel', link: 'https://example.test/document'),
        ],
      ),
    ]);
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'Rich document',
        body: 'FALLBACK_MUST_NOT_APPEAR',
        richDocument: source,
        compress: false,
      ),
    );
    final String text = _paintedText(pdf);
    for (final String expected in <String>[
      'HeadingOne',
      'HeadingTwo',
      'HeadingThree',
      'Bold',
      'Italic',
      'Both',
      'Decorations',
      'Sub',
      'Sup',
      'Colored',
      'LinkLabel',
    ]) {
      expect(text, contains(expected), reason: expected);
    }
    expect(text, isNot(contains('FALLBACK_MUST_NOT_APPEAR')));
    for (final String font in <String>[
      'Helvetica-Bold',
      'Helvetica-Oblique',
      'Helvetica-BoldOblique',
    ]) {
      expect(pdf, matches(RegExp('/BaseFont\\s*/$font\\b')));
    }
    for (final double size in <double>[17, 15, 13, 8.25]) {
      expect(
        pdf,
        matches(RegExp('${size.toString().replaceAll('.0', '')} Tf')),
      );
    }
    expect(_containsFill(pdf, 0x12, 0x34, 0x56), isTrue);
    expect(_containsFill(pdf, 0xaa, 0xbb, 0xcc), isTrue);
    expect(pdf, matches(RegExp(r'/Subtype\s*/Link')));
    expect(pdf, contains('https://example.test/document'));
  });

  test('列表、任务、引用、提示、代码和数学源码保留正文与层级', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      const TextBlockNode(
        id: 'heading',
        type: BlockType.heading1,
        inlines: <InlineNode>[InlineNode(text: 'ContentsHeading')],
      ),
      const TextBlockNode(
        id: 'n1',
        type: BlockType.numberedList,
        inlines: <InlineNode>[InlineNode(text: 'FirstItem')],
      ),
      const TextBlockNode(
        id: 'n2',
        type: BlockType.numberedList,
        inlines: <InlineNode>[InlineNode(text: 'SecondItem')],
      ),
      const TextBlockNode(
        id: 'done',
        type: BlockType.todoList,
        attributes: BlockAttributes(checked: true),
        inlines: <InlineNode>[InlineNode(text: 'DoneItem')],
      ),
      const TextBlockNode(
        id: 'todo',
        type: BlockType.todoList,
        inlines: <InlineNode>[InlineNode(text: 'PendingItem')],
      ),
      const TextBlockNode(
        id: 'quote',
        type: BlockType.quote,
        inlines: <InlineNode>[InlineNode(text: 'QuotedText')],
      ),
      const TextBlockNode(
        id: 'callout',
        type: BlockType.callout,
        inlines: <InlineNode>[InlineNode(text: 'CalloutText')],
      ),
      const TextBlockNode(
        id: 'toggle',
        type: BlockType.toggle,
        inlines: <InlineNode>[InlineNode(text: 'ToggleText')],
      ),
      const TextBlockNode(
        id: 'child',
        attributes: BlockAttributes(indent: 1),
        inlines: <InlineNode>[InlineNode(text: 'ToggleBody')],
      ),
      const CodeBlockNode(id: 'code', code: 'print("code");', language: 'dart'),
      const TextBlockNode(
        id: 'math',
        inlines: <InlineNode>[InlineNode(text: r'\frac{a}{b}', formula: true)],
      ),
      const CodeBlockNode(
        id: 'formula',
        type: BlockType.formula,
        code: r'\sum_{i=1}^{n} i',
      ),
      const CodeBlockNode(
        id: 'mermaid',
        type: BlockType.mermaid,
        code: 'flowchart LR\nA --> B',
      ),
      const DividerBlockNode(id: 'divider'),
    ]);
    final String pdf = _pdf(
      await const DocumentPrinter().buildPdf(
        title: 'Blocks',
        richDocument: source,
        compress: false,
      ),
    );
    final String text = _paintedText(pdf);
    for (final String expected in <String>[
      '1. FirstItem',
      '2. SecondItem',
      '[x] DoneItem',
      '[ ] PendingItem',
      'QuotedText',
      'CalloutText',
      'ToggleText',
      'ToggleBody',
      'print("code");',
      r'\frac{a}{b}',
      r'\sum_{i=1}^{n} i',
      'flowchart LR',
      'A --> B',
    ]) {
      expect(text, contains(expected), reason: expected);
    }
    expect(RegExp('ContentsHeading').allMatches(text).length, 1);
    expect(pdf, matches(RegExp(r'/BaseFont\s*/Courier')));
  });

  test('原生图片与横纵合并表格产生图片对象及跨列矩形', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      const ImageBlockNode(id: 'image', source: 'app://pixel', width: 128),
      TableBlockNode(
        id: 'table',
        table: TableModel(
          rows: <List<TableCell>>[
            const <TableCell>[
              TableCell(inlines: <InlineNode>[InlineNode(text: 'HeaderA')]),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'HeaderB')]),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'HeaderC')]),
            ],
            const <TableCell>[
              TableCell(
                colSpan: 2,
                rowSpan: 2,
                inlines: <InlineNode>[InlineNode(text: 'MERGED_CELL')],
              ),
              TableCell(hidden: true),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'RightOne')]),
            ],
            const <TableCell>[
              TableCell(hidden: true),
              TableCell(hidden: true),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'RightTwo')]),
            ],
          ],
        ),
      ),
    ]);
    int resolved = 0;
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'Table and image',
        richDocument: source,
        compress: false,
        imageResolver: (String source) async {
          resolved++;
          expect(source, 'app://pixel');
          return base64Decode(_pixel);
        },
      ),
    );
    expect(resolved, 1);
    expect(pdf, matches(RegExp(r'/Subtype\s*/Image')));
    expect(pdf, matches(RegExp(r'/Width\s+2\b')));
    expect(pdf, matches(RegExp(r'/Height\s+1\b')));
    final String text = _paintedText(pdf);
    expect(RegExp('MERGED_CELL').allMatches(text).length, 1);
    expect(text, contains('RightOne'));
    expect(text, contains('RightTwo'));
    final double expectedWidth = (PdfPageFormat.a4.width - 72) * 2 / 3;
    final bool mergedRectangle = RegExp(r'[-\d.]+ [-\d.]+ ([\d.]+) ([\d.]+) re')
        .allMatches(pdf)
        .any(
          (RegExpMatch rect) =>
              (double.parse(rect.group(1)!) - expectedWidth).abs() < .1 &&
              double.parse(rect.group(2)!) >= 44,
        );
    expect(mergedRectangle, isTrue);
  });

  test('单个长段落启用 RichText 跨页且没有文字丢失或重复', () async {
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'Paragraph pagination',
        richDocument: RichTextDocument.of(<BlockNode>[
          TextBlockNode(
            id: 'paragraph',
            inlines: <InlineNode>[
              InlineNode(
                text:
                    '${List<String>.filled(2800, 'paragraph').join(' ')} PARAGRAPH_END',
              ),
            ],
          ),
        ]),
        compress: false,
      ),
    );
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
    final String text = _paintedText(pdf);
    expect(RegExp('paragraph').allMatches(text).length, 2800);
    expect(RegExp('PARAGRAPH_END').allMatches(text).length, 1);
  });

  test('单个长代码块的文字和背景跨页且保留全部行', () async {
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'Code pagination',
        richDocument: RichTextDocument.of(<BlockNode>[
          CodeBlockNode(
            id: 'code',
            code:
                '${List<String>.generate(100, (int i) => 'code_line_$i').join('\n')}\nCODE_END',
          ),
        ]),
        compress: false,
      ),
    );
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
    final String text = _paintedText(pdf);
    expect(RegExp(r'code_line_\d+').allMatches(text).length, 100);
    expect(RegExp('CODE_END').allMatches(text).length, 1);
  });

  test('单个长表格原生跨页、重复表头且每行只输出一次', () async {
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'Table pagination',
        richDocument: RichTextDocument.of(<BlockNode>[
          TableBlockNode(
            id: 'table',
            table: TableModel(
              rows: <List<TableCell>>[
                const <TableCell>[
                  TableCell(
                    inlines: <InlineNode>[InlineNode(text: 'TableHeader')],
                  ),
                  TableCell(inlines: <InlineNode>[InlineNode(text: 'Values')]),
                ],
                for (int i = 0; i < 150; i++)
                  <TableCell>[
                    TableCell(inlines: <InlineNode>[InlineNode(text: 'Row$i')]),
                    TableCell(
                      inlines: <InlineNode>[InlineNode(text: 'Value$i')],
                    ),
                  ],
              ],
            ),
          ),
        ]),
        compress: false,
      ),
    );
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
    final String text = _paintedText(pdf);
    expect(RegExp(r'Row\d+').allMatches(text).length, 150);
    expect(RegExp(r'Value\d+').allMatches(text).length, 150);
    expect(RegExp('TableHeader').allMatches(text).length, greaterThan(1));
  });

  test('长段落、代码与表格跨页且尾部内容完整', () async {
    final RichTextDocument source = RichTextDocument.of(<BlockNode>[
      TextBlockNode(
        id: 'long',
        inlines: <InlineNode>[
          InlineNode(
            text:
                '${List<String>.filled(2800, 'paragraph').join(' ')} PARAGRAPH_END',
          ),
        ],
      ),
      CodeBlockNode(
        id: 'code',
        code:
            '${List<String>.generate(100, (int i) => 'code_line_$i').join('\n')}\nCODE_END',
      ),
      TableBlockNode(
        id: 'table',
        table: TableModel(
          rows: <List<TableCell>>[
            const <TableCell>[
              TableCell(inlines: <InlineNode>[InlineNode(text: 'TableHeader')]),
              TableCell(inlines: <InlineNode>[InlineNode(text: 'Values')]),
            ],
            for (int i = 0; i < 150; i++)
              <TableCell>[
                TableCell(inlines: <InlineNode>[InlineNode(text: 'Row$i')]),
                TableCell(inlines: <InlineNode>[InlineNode(text: 'Value$i')]),
              ],
          ],
        ),
      ),
      const TextBlockNode(
        id: 'end',
        inlines: <InlineNode>[InlineNode(text: 'DOCUMENT_END')],
      ),
    ]);
    final String pdf = _pdf(
      await const DocumentPrinter(
        useSystemFonts: false,
      ).buildPdf(title: 'Pagination', richDocument: source, compress: false),
    );
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(3));
    final String text = _paintedText(pdf);
    for (final String expected in <String>[
      'PARAGRAPH_END',
      'CODE_END',
      'Row149',
      'Value149',
      'DOCUMENT_END',
    ]) {
      expect(text, contains(expected));
    }
    expect(RegExp('DOCUMENT_END').allMatches(text).length, 1);
    expect(RegExp('TableHeader').allMatches(text).length, greaterThan(1));
  });

  final File cjkFont = File(
    '${Platform.environment['WINDIR'] ?? 'C:/Windows'}/Fonts/msyh.ttc',
  );
  test('TTC 中文字体被抽取、子集嵌入并带有可检索 Unicode 映射', () async {
    final String pdf = _pdf(
      await const DocumentPrinter(useSystemFonts: false).buildPdf(
        title: 'CJK',
        richDocument: RichTextDocument.of(<BlockNode>[
          const TextBlockNode(
            id: 'chinese',
            inlines: <InlineNode>[InlineNode(text: '中文导出')],
          ),
        ]),
        fontData: await cjkFont.readAsBytes(),
        compress: false,
      ),
    );
    expect(pdf, contains('/FontFile2'));
    expect(pdf, contains('/ToUnicode'));
    expect(pdf.toLowerCase(), contains('<4e2d>'));
    expect(pdf.toLowerCase(), contains('<6587>'));
  }, skip: !cjkFont.existsSync());
}
