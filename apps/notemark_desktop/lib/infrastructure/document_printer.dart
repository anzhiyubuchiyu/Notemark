import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'docx_exporter.dart';

/// 原生 PDF 富文档排版与系统打印，优先嵌入系统中文字体。
/// 公式和 Mermaid 保留源码；媒体由明确附件根目录或图片解析器提供。
class DocumentPrinter {
  const DocumentPrinter({this.useSystemFonts = true});
  final bool useSystemFonts;

  Future<Uint8List> buildPdf({
    required String title,
    String body = '',
    RichTextDocument? richDocument,
    String? attachmentsRoot,
    DocumentExportImageResolver? imageResolver,
    Uint8List? fontData,
    bool compress = true,
  }) async {
    final pw.Font? regular = fontData != null
        ? pw.Font.ttf(_fontFace(fontData))
        : useSystemFonts
        ? await _loadFont(<String>[
            'msyh.ttc',
            'msyh.ttf',
            'simhei.ttf',
            'simsun.ttc',
          ])
        : null;
    final pw.Font? bold = useSystemFonts
        ? await _loadFont(<String>['msyhbd.ttc', 'msyhbd.ttf'])
        : null;
    final _RichPdfBuilder builder = _RichPdfBuilder(
      regular,
      bold,
      attachmentsRoot,
      imageResolver,
    );
    final List<pw.Widget> widgets = <pw.Widget>[
      builder.paragraph(
        <InlineNode>[
          InlineNode(text: title.trim().isEmpty ? '未命名文档' : title.trim()),
        ],
        size: 20,
        bold: true,
      ),
      pw.SizedBox(height: 6),
    ];
    if (richDocument == null) {
      for (final String line in body.split('\n')) {
        widgets.add(
          builder.paragraph(<InlineNode>[
            InlineNode(text: line.isEmpty ? ' ' : line),
          ]),
        );
      }
    } else {
      final Map<String, int> numbers = ListNumbering.numbersByBlockId(
        richDocument,
      );
      for (final BlockNode block in richDocument.blocks.items) {
        widgets.addAll(
          await builder.block(block, numbers[block.id], richDocument),
        );
      }
    }
    final pw.Document document = pw.Document(title: title, compress: compress);
    document.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(36),
        maxPages: 1000,
        build: (pw.Context context) => widgets,
      ),
    );
    return document.save();
  }

  Future<void> printDocument({
    required String title,
    String body = '',
    RichTextDocument? richDocument,
    String? attachmentsRoot,
    DocumentExportImageResolver? imageResolver,
  }) async {
    final Uint8List bytes = await buildPdf(
      title: title,
      body: body,
      richDocument: richDocument,
      attachmentsRoot: attachmentsRoot,
      imageResolver: imageResolver,
    );
    await Printing.layoutPdf(
      onLayout: (PdfPageFormat format) async => bytes,
      name: title,
    );
  }

  Future<void> exportPdf({
    required String title,
    String body = '',
    required String targetPath,
    RichTextDocument? richDocument,
    String? attachmentsRoot,
    DocumentExportImageResolver? imageResolver,
  }) async {
    final Uint8List bytes = await buildPdf(
      title: title,
      body: body,
      richDocument: richDocument,
      attachmentsRoot: attachmentsRoot,
      imageResolver: imageResolver,
    );
    await File(targetPath).writeAsBytes(bytes, flush: true);
  }

  Future<pw.Font?> _loadFont(List<String> names) async {
    final String windows = Platform.environment['WINDIR'] ?? 'C:/Windows';
    for (final String name in names) {
      try {
        final File file = File('$windows/Fonts/$name');
        if (!await file.exists()) continue;
        final ByteData data = _fontFace(await file.readAsBytes());
        return pw.Font.ttf(data);
      } on FileSystemException {
        continue;
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  /// TTC 的表偏移基于集合文件；抽取首个字体为独立 sfnt 后供 PDF 子集化。
  static ByteData _fontFace(Uint8List bytes) {
    final ByteData data = ByteData.sublistView(bytes);
    if (bytes.length < 16 || data.getUint32(0) != 0x74746366) return data;
    final int start = data.getUint32(12);
    if (start + 12 > bytes.length) throw const FormatException('无效 TTC 字体');
    final int count = data.getUint16(start + 4);
    final int headerLength = 12 + count * 16;
    if (start + headerLength > bytes.length) {
      throw const FormatException('无效 TTC 字体目录');
    }
    int length = headerLength;
    for (int i = 0; i < count; i++) {
      final int entry = start + 12 + i * 16;
      final int offset = data.getUint32(entry + 8);
      final int size = data.getUint32(entry + 12);
      if (offset + size > bytes.length) {
        throw const FormatException('无效 TTC 字体表');
      }
      length += (size + 3) & ~3;
    }
    final Uint8List font = Uint8List(length);
    font.setRange(0, headerLength, bytes, start);
    final ByteData output = ByteData.sublistView(font);
    int next = headerLength;
    int? head;
    for (int i = 0; i < count; i++) {
      final int entry = 12 + i * 16;
      final int offset = output.getUint32(entry + 8);
      final int size = output.getUint32(entry + 12);
      font.setRange(next, next + size, bytes, offset);
      output.setUint32(entry + 8, next);
      if (output.getUint32(entry) == 0x68656164 && size >= 12) {
        head = next;
        output.setUint32(next + 8, 0);
      }
      next += (size + 3) & ~3;
    }
    if (head != null) {
      int sum = 0;
      for (int offset = 0; offset + 3 < font.length; offset += 4) {
        sum = (sum + output.getUint32(offset)) & 0xffffffff;
      }
      output.setUint32(head + 8, (0xb1b0afba - sum) & 0xffffffff);
    }
    return output;
  }
}

class _RichPdfBuilder {
  _RichPdfBuilder(
    this.regular,
    this.boldFont,
    this.attachmentsRoot,
    this.imageResolver,
  );
  final pw.Font? regular;
  final pw.Font? boldFont;
  final String? attachmentsRoot;
  final DocumentExportImageResolver? imageResolver;

  pw.TextStyle style({
    double size = 11,
    bool bold = false,
    bool code = false,
  }) => pw.TextStyle(
    fontNormal: code ? pw.Font.courier() : pw.Font.helvetica(),
    fontBold: code ? pw.Font.courierBold() : pw.Font.helveticaBold(),
    fontItalic: code ? pw.Font.courierOblique() : pw.Font.helveticaOblique(),
    fontBoldItalic: code
        ? pw.Font.courierBoldOblique()
        : pw.Font.helveticaBoldOblique(),
    fontFallback: <pw.Font>[
      if (bold && boldFont != null) boldFont! else ?regular,
    ],
    fontSize: size,
    fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    wordSpacing: 0,
    lineSpacing: 3,
  );

  pw.TextSpan span(
    List<InlineNode> inlines,
    pw.TextStyle base, {
    String prefix = '',
  }) => pw.TextSpan(
    style: base,
    children: <pw.InlineSpan>[
      if (prefix.isNotEmpty) pw.TextSpan(text: prefix),
      for (final InlineNode node in inlines) _inline(node, base),
      if (inlines.isEmpty && prefix.isEmpty) const pw.TextSpan(text: ' '),
    ],
  );

  pw.TextSpan _inline(InlineNode node, pw.TextStyle base) {
    final Set<InlineMark> marks = node.marks;
    final bool bold =
        marks.contains(InlineMark.bold) ||
        base.fontWeight == pw.FontWeight.bold;
    final bool subscript = marks.contains(InlineMark.subscript);
    final bool superscript = marks.contains(InlineMark.superscript);
    final bool script = subscript || superscript;
    final bool code = marks.contains(InlineMark.code) || node.formula;
    final int? background =
        node.backgroundColor ??
        (marks.contains(InlineMark.highlight) ? 0xffffed99 : null);
    final pw.TextStyle inline = base
        .merge(
          style(
            size: (base.fontSize ?? 11) * (script ? .75 : 1),
            bold: bold,
            code: code,
          ),
        )
        .copyWith(
          fontStyle: marks.contains(InlineMark.italic)
              ? pw.FontStyle.italic
              : base.fontStyle,
          color: node.textColor != null ? _color(node.textColor!) : base.color,
          background: background != null
              ? pw.BoxDecoration(color: _color(background))
              : code
              ? const pw.BoxDecoration(color: PdfColors.grey100)
              : base.background,
          decoration: pw.TextDecoration.combine(<pw.TextDecoration>[
            if (marks.contains(InlineMark.underline))
              pw.TextDecoration.underline,
            if (marks.contains(InlineMark.strikethrough))
              pw.TextDecoration.lineThrough,
          ]),
        );
    return pw.TextSpan(
      text: node.formula
          ? '\$${node.text}\$'
          : node.text.replaceAll('\t', '    '),
      style: inline,
      baseline: superscript
          ? (base.fontSize ?? 11) * .35
          : subscript
          ? -(base.fontSize ?? 11) * .2
          : 0,
      annotation: node.link?.isNotEmpty == true
          ? pw.AnnotationUrl(node.link!)
          : null,
    );
  }

  _PdfParagraph paragraph(
    List<InlineNode> inlines, {
    BlockAttributes attributes = const BlockAttributes(),
    double size = 11,
    bool bold = false,
    bool code = false,
    String prefix = '',
    PdfColor? background,
    PdfColor? border,
  }) {
    pw.TextStyle textStyle =
        style(
          size: attributes.fontSize ?? size,
          bold: bold || (attributes.fontWeight ?? 0) >= 600,
          code: code,
        ).copyWith(
          color: attributes.textColor == null
              ? null
              : _color(attributes.textColor!),
          height: attributes.lineHeight,
        );
    if (code) {
      textStyle = textStyle.copyWith(
        background: const pw.BoxDecoration(color: PdfColors.grey100),
      );
    }
    return _PdfParagraph(
      text: span(inlines, textStyle, prefix: prefix),
      textAlign: _alignment(attributes.alignment),
      left:
          attributes.indent.clamp(0, 8) * 18.0 +
          (border != null || code ? 10 : 0),
      padding: background != null || code ? 6 : 0,
      background:
          background ??
          (attributes.backgroundColor == null
              ? null
              : _color(attributes.backgroundColor!)),
      border: border,
    );
  }

  Future<List<pw.Widget>> block(
    BlockNode block,
    int? number,
    RichTextDocument document,
  ) async {
    if (block is TableBlockNode) {
      return <pw.Widget>[_table(block.table), pw.SizedBox(height: 6)];
    }
    if (block is ImageBlockNode) {
      return <pw.Widget>[await _image(block), pw.SizedBox(height: 6)];
    }
    if (block is DividerBlockNode) {
      return <pw.Widget>[pw.Divider(color: _color(block.color ?? 0xffb7b7b7))];
    }
    if (block is FileBlockNode) {
      return <pw.Widget>[
        paragraph(<InlineNode>[
          InlineNode(text: block.name, link: block.path),
        ], attributes: block.attributes),
      ];
    }
    if (block is EmbedBlockNode) {
      return <pw.Widget>[
        paragraph(<InlineNode>[
          InlineNode(text: block.title ?? block.url, link: block.url),
        ], attributes: block.attributes),
      ];
    }
    if (block is CodeBlockNode) {
      final String? label = block.type == BlockType.formula
          ? '公式（LaTeX）'
          : block.type == BlockType.mermaid
          ? 'Mermaid'
          : block.language;
      return <pw.Widget>[
        if (label?.isNotEmpty == true)
          paragraph(<InlineNode>[InlineNode(text: label!)], size: 9),
        paragraph(
          <InlineNode>[
            InlineNode(
              text: block.code,
              marks: const <InlineMark>{InlineMark.code},
            ),
          ],
          attributes: block.attributes,
          code: true,
          background: PdfColors.grey100,
        ),
      ];
    }
    final BlockType type = block.type;
    final String prefix = switch (type) {
      BlockType.numberedList => '${number ?? 1}. ',
      BlockType.bulletedList => '• ',
      BlockType.todoList => block.attributes.checked ? '[x] ' : '[ ] ',
      BlockType.callout => '[${block.attributes.calloutVariant}] ',
      BlockType.toggle => '▾ ',
      _ => '',
    };
    final PdfColor? border = type == BlockType.quote
        ? PdfColors.grey500
        : type == BlockType.callout
        ? switch (block.attributes.calloutVariant) {
            'danger' || 'caution' => PdfColors.red700,
            'warning' => PdfColors.orange700,
            'success' => PdfColors.green700,
            _ => PdfColors.blue700,
          }
        : null;
    return <pw.Widget>[
      paragraph(
        block.inlines,
        attributes: block.attributes,
        size: type.isHeading
            ? <int, double>{1: 17, 2: 15, 3: 13}[type.headingLevel]!
            : 11,
        bold: type.isHeading,
        prefix: prefix,
        border: border,
        background: type == BlockType.callout ? PdfColors.grey100 : null,
      ),
    ];
  }

  pw.Widget _table(TableModel table) {
    if (table.rowCount == 0 || table.columnCount == 0) return pw.SizedBox();
    final List<pw.TableRow> groups = <pw.TableRow>[];
    int start = 0;
    while (start < table.rowCount) {
      int end = start == 0
          ? math.max(1, table.headerRows.clamp(0, table.rowCount))
          : start + 1;
      for (int r = start; r < end; r++) {
        for (int c = 0; c < table.columnCount; c++) {
          final TableCell cell = table.cellAt(r, c);
          if (!cell.hidden) {
            end = math.max(
              end,
              (r + cell.rowSpan).clamp(r + 1, table.rowCount),
            );
          }
        }
      }
      groups.add(
        pw.TableRow(
          repeat: start == 0 && end <= table.headerRows,
          children: <pw.Widget>[_PdfTableRows(table, start, end, this)],
        ),
      );
      start = end;
    }
    return pw.Table(
      children: groups,
      columnWidths: <int, pw.TableColumnWidth>{0: const pw.FlexColumnWidth()},
    );
  }

  Future<pw.Widget> _image(ImageBlockNode block) async {
    final Uint8List? bytes = await loadDocumentExportImage(
      block.source,
      attachmentsRoot: attachmentsRoot,
      imageResolver: imageResolver,
    );
    if (bytes != null) {
      try {
        final pw.MemoryImage image = pw.MemoryImage(bytes);
        final int imageWidth = image.width ?? 0;
        final int imageHeight = image.height ?? 0;
        if (imageWidth <= 0 || imageHeight <= 0) {
          throw const FormatException('无效图片尺寸');
        }
        double width = math.min(
          PdfPageFormat.a4.width - 72,
          (block.width ?? imageWidth.toDouble()) * .75,
        );
        double height = width * imageHeight / imageWidth;
        if (height > 680) {
          width *= 680 / height;
          height = 680;
        }
        return pw.Align(
          alignment: switch (block.alignment) {
            BlockAlignment.center => pw.Alignment.center,
            BlockAlignment.right => pw.Alignment.centerRight,
            _ => pw.Alignment.centerLeft,
          },
          child: pw.Image(
            image,
            width: width,
            height: height,
            fit: pw.BoxFit.contain,
          ),
        );
      } on Exception {
        if (utf8.decode(bytes, allowMalformed: true).contains('<svg')) {
          try {
            return pw.SvgImage(
              svg: utf8.decode(bytes),
              width: math.min(block.width ?? 450, PdfPageFormat.a4.width - 72),
            );
          } on Exception {
            // 无法解码的图片保留原始来源和替代文本。
          }
        }
      }
    }
    return paragraph(<InlineNode>[
      InlineNode(text: '[图片不可用：${block.alt ?? block.source}]'),
    ]);
  }

  static pw.TextAlign _alignment(BlockAlignment alignment) =>
      switch (alignment) {
        BlockAlignment.left => pw.TextAlign.left,
        BlockAlignment.center => pw.TextAlign.center,
        BlockAlignment.right => pw.TextAlign.right,
        BlockAlignment.justify => pw.TextAlign.justify,
      };

  static PdfColor _color(int argb) {
    final double alpha = ((argb >> 24) & 255) / 255;
    double channel(int shift) =>
        (((argb >> shift) & 255) * alpha + 255 * (1 - alpha)) / 255;
    return PdfColor(channel(16), channel(8), channel(0));
  }
}

/// 保留 RichText 的跨页状态，边框和背景随每个分页片段绘制。
class _PdfParagraph extends pw.RichText {
  _PdfParagraph({
    required super.text,
    super.textAlign,
    this.left = 0,
    this.padding = 0,
    this.background,
    this.border,
  }) : super(lineSplitter: _splitLine, overflow: pw.TextOverflow.span);
  final double left;
  final double padding;
  final PdfColor? background;
  final PdfColor? border;
  PdfRect? _inner;

  static List<String> _splitLine(String line) => RegExp(
    r'[\x21-\x7e]+|[\x00-\x20\x7f]|[^\x00-\x7f]',
    unicode: true,
  ).allMatches(line).map((Match match) => match.group(0)!).toList();

  @override
  void layout(
    pw.Context context,
    pw.BoxConstraints constraints, {
    bool parentUsesSize = false,
  }) {
    super.layout(
      context,
      constraints.copyWith(
        minWidth: 0,
        maxWidth: math.max(1, constraints.maxWidth - left - padding),
        minHeight: 0,
        maxHeight: math.max(0, constraints.maxHeight - padding * 2 - 6),
      ),
      parentUsesSize: parentUsesSize,
    );
    _inner = box;
    box = PdfRect(0, 0, constraints.maxWidth, _inner!.height + padding * 2 + 6);
  }

  @override
  void paint(pw.Context context) {
    final PdfRect outer = box!;
    if (background != null) {
      context.canvas
        ..setFillColor(background!)
        ..drawRect(outer.left, outer.bottom + 6, outer.width, outer.height - 6)
        ..fillPath();
    }
    if (border != null) {
      context.canvas
        ..setFillColor(border!)
        ..drawRect(outer.left, outer.bottom + 6, 3, outer.height - 6)
        ..fillPath();
    }
    box = PdfRect(
      outer.left + left,
      outer.bottom + padding + 6,
      _inner!.width,
      _inner!.height,
    );
    super.paint(context);
    box = outer;
  }
}

/// 表格按纵向合并的连通行分组，使用原生 PDF 文字、矩形和边线绘制。
class _PdfTableRows extends pw.Widget {
  _PdfTableRows(this.table, this.start, this.end, this.builder);
  final TableModel table;
  final int start;
  final int end;
  final _RichPdfBuilder builder;
  final List<({int row, int column, TableCell cell, pw.RichText text})> _cells =
      [];
  List<double> _widths = <double>[];
  List<double> _heights = <double>[];

  @override
  void layout(
    pw.Context context,
    pw.BoxConstraints constraints, {
    bool parentUsesSize = false,
  }) {
    final List<double> weights = <double>[
      for (int c = 0; c < table.columnCount; c++)
        c < table.columnWidths.length
            ? math.max(1.0, table.columnWidths[c] ?? 100)
            : 100,
    ];
    final double total = weights.reduce((double a, double b) => a + b);
    _widths = weights
        .map((double width) => width / total * constraints.maxWidth)
        .toList();
    _heights = List<double>.filled(end - start, 22);
    _cells.clear();
    for (int r = start; r < end; r++) {
      for (int c = 0; c < table.columnCount; c++) {
        final TableCell cell = table.cellAt(r, c);
        if (cell.hidden) continue;
        final int span = cell.colSpan.clamp(1, table.columnCount - c);
        final double width = _widths
            .sublist(c, c + span)
            .reduce((double a, double b) => a + b);
        final pw.RichText text = pw.RichText(
          text: builder.span(
            cell.inlines,
            builder.style(bold: r < table.headerRows),
          ),
          textAlign: _RichPdfBuilder._alignment(
            c < table.columnAligns.length
                ? table.columnAligns[c]
                : BlockAlignment.left,
          ),
          lineSplitter: _PdfParagraph._splitLine,
        );
        text.layout(
          context,
          pw.BoxConstraints(maxWidth: math.max(1, width - 10)),
        );
        _cells.add((row: r, column: c, cell: cell, text: text));
        if (cell.rowSpan == 1) {
          _heights[r - start] = math.max(
            _heights[r - start],
            text.box!.height + 8,
          );
        }
      }
    }
    for (final entry in _cells) {
      final int last = (entry.row + entry.cell.rowSpan).clamp(
        entry.row + 1,
        end,
      );
      final double height = _heights
          .sublist(entry.row - start, last - start)
          .reduce((double a, double b) => a + b);
      final double extra =
          math.max(0, entry.text.box!.height + 8 - height) / (last - entry.row);
      for (int r = entry.row; r < last; r++) {
        _heights[r - start] += extra;
      }
    }
    box = PdfRect(
      0,
      0,
      constraints.maxWidth,
      _heights.fold<double>(0.0, (double a, double b) => a + b),
    );
  }

  @override
  void paint(pw.Context context) {
    super.paint(context);
    for (final entry in _cells) {
      final int c = entry.column;
      final int r = entry.row;
      final int lastRow = (r + entry.cell.rowSpan).clamp(r + 1, end);
      final int lastColumn = (c + entry.cell.colSpan).clamp(
        c + 1,
        table.columnCount,
      );
      final double left =
          box!.left +
          _widths.take(c).fold<double>(0.0, (double a, double b) => a + b);
      final double top = _heights
          .take(r - start)
          .fold<double>(0.0, (double a, double b) => a + b);
      final double width = _widths
          .sublist(c, lastColumn)
          .fold<double>(0.0, (double a, double b) => a + b);
      final double height = _heights
          .sublist(r - start, lastRow - start)
          .fold<double>(0.0, (double a, double b) => a + b);
      final double bottom = box!.bottom + box!.height - top - height;
      final int? background = entry.cell.backgroundColor;
      if (background != null || r < table.headerRows) {
        context.canvas
          ..setFillColor(
            background == null
                ? PdfColors.grey100
                : _RichPdfBuilder._color(background),
          )
          ..drawRect(left, bottom, width, height)
          ..fillPath();
      }
      context.canvas
        ..setStrokeColor(PdfColors.grey500)
        ..setLineWidth(.5)
        ..drawRect(left, bottom, width, height)
        ..strokePath();
      final PdfRect textBox = entry.text.box!;
      entry.text.box = PdfRect(
        left + 5,
        bottom + height - 4 - textBox.height,
        textBox.width,
        textBox.height,
      );
      entry.text.paint(context);
    }
  }
}
