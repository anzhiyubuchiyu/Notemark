import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:notemark_richtext/notemark_richtext.dart';
import 'package:path/path.dart' as p;

/// 图片解析回调返回原始文件字节；可用于网络图片和应用附件 URI。
typedef DocumentExportImageResolver =
    Future<Uint8List?> Function(String source);

/// 读取 data URI、绝对文件路径或明确附件目录中的相对路径。
/// 相对路径不回退到进程工作目录，网络和应用 URI 由解析回调提供。
Future<Uint8List?> loadDocumentExportImage(
  String source, {
  String? attachmentsRoot,
  DocumentExportImageResolver? imageResolver,
}) async {
  if (imageResolver != null) {
    final Uint8List? resolved = await imageResolver(source);
    if (resolved != null) return resolved;
  }
  try {
    final Uri? uri = Uri.tryParse(source);
    if (uri?.scheme == 'data') return uri!.data?.contentAsBytes();
    String? path;
    if (uri?.scheme == 'file') {
      path = File.fromUri(uri!).path;
    } else if (p.isAbsolute(source)) {
      path = source;
    } else if ((uri?.hasScheme ?? false) == false && attachmentsRoot != null) {
      final String root = p.normalize(p.absolute(attachmentsRoot));
      final String candidate = p.normalize(
        p.join(root, Uri.decodeComponent(source)),
      );
      if (p.isWithin(root, candidate)) path = candidate;
    }
    if (path != null) return await File(path).readAsBytes();
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
  return null;
}

/// 使用原生 WordprocessingML 段落、编号、表格、关系和媒体部件导出。
/// 公式保留 LaTeX 源码，Mermaid 保留图表源码，折叠块导出全部正文。
class DocumentDocxExporter {
  const DocumentDocxExporter();

  Future<Uint8List> build({
    required String title,
    String body = '',
    RichTextDocument? richDocument,
    String? attachmentsRoot,
    DocumentExportImageResolver? imageResolver,
  }) => _DocxBuilder(
    attachmentsRoot,
    imageResolver,
  ).build(title, body, richDocument);

  Future<void> exportDocx({
    required String title,
    String body = '',
    required String targetPath,
    RichTextDocument? richDocument,
    String? attachmentsRoot,
    DocumentExportImageResolver? imageResolver,
  }) async {
    final Uint8List bytes = await build(
      title: title,
      body: body,
      richDocument: richDocument,
      attachmentsRoot: attachmentsRoot,
      imageResolver: imageResolver,
    );
    await File(targetPath).writeAsBytes(bytes, flush: true);
  }
}

class _DocxBuilder {
  _DocxBuilder(this.attachmentsRoot, this.imageResolver);
  final String? attachmentsRoot;
  final DocumentExportImageResolver? imageResolver;
  final Archive _archive = Archive();
  final List<String> _relationships = <String>[
    '<Relationship Id="rId1" Type="$_officeRel/styles" Target="styles.xml"/>',
    '<Relationship Id="rId2" Type="$_officeRel/numbering" Target="numbering.xml"/>',
    '<Relationship Id="rId3" Type="$_officeRel/settings" Target="settings.xml"/>',
  ];
  final Map<String, String> _hyperlinks = <String, String>{};
  final Map<String, String> _imageTypes = <String, String>{};
  final List<String> _numberingInstances = <String>[];
  int _nextRelationship = 4;
  int _imageCount = 0;
  int _nextNumber = 10;
  int? _bulletNumber;
  int? _decimalNumber;

  static const String _officeRel =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const double _contentWidth = 451.3;

  Future<Uint8List> build(
    String title,
    String body,
    RichTextDocument? document,
  ) async {
    final StringBuffer content = StringBuffer(
      _paragraph(<InlineNode>[
        InlineNode(text: title.trim().isEmpty ? '未命名文档' : title.trim()),
      ], style: 'Title'),
    );
    if (document == null) {
      for (final String line in body.split('\n')) {
        content.write(
          line.trim().isEmpty
              ? '<w:p/>'
              : _paragraph(<InlineNode>[InlineNode(text: line.trimRight())]),
        );
      }
    } else {
      for (final BlockNode block in document.blocks.items) {
        if (!block.type.isList) {
          _bulletNumber = null;
          _decimalNumber = null;
        }
        content.write(await _block(block));
      }
    }
    _addXml(
      'word/document.xml',
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" '
          'xmlns:r="$_officeRel" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" '
          'xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" '
          'xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml" '
          'xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" mc:Ignorable="w14">'
          '<w:body>$content<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
          '<w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/>'
          '</w:sectPr></w:body></w:document>',
    );
    _addXml('word/styles.xml', _styles);
    _addXml(
      'word/settings.xml',
      '<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:updateFields w:val="true"/></w:settings>',
    );
    _addXml('word/numbering.xml', _numbering());
    _addXml(
      'word/_rels/document.xml.rels',
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${_relationships.join()}</Relationships>',
    );
    _addXml(
      '_rels/.rels',
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="$_officeRel/officeDocument" Target="word/document.xml"/></Relationships>',
    );
    _addXml('[Content_Types].xml', _contentTypes());
    return ZipEncoder().encodeBytes(_archive);
  }

  void _addXml(String name, String xml) => _archive.addFile(
    ArchiveFile.bytes(
      name,
      utf8.encode(
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>${_orderedProperties(xml)}',
      ),
    ),
  );

  static const Map<String, List<String>> _propertyOrder =
      <String, List<String>>{
        'pPr': <String>[
          'pStyle',
          'keepNext',
          'keepLines',
          'pageBreakBefore',
          'framePr',
          'widowControl',
          'numPr',
          'suppressLineNumbers',
          'pBdr',
          'shd',
          'tabs',
          'suppressAutoHyphens',
          'kinsoku',
          'wordWrap',
          'overflowPunct',
          'topLinePunct',
          'autoSpaceDE',
          'autoSpaceDN',
          'bidi',
          'adjustRightInd',
          'snapToGrid',
          'spacing',
          'ind',
          'contextualSpacing',
          'mirrorIndents',
          'suppressOverlap',
          'jc',
          'textDirection',
          'textAlignment',
          'textboxTightWrap',
          'outlineLvl',
          'divId',
          'cnfStyle',
          'rPr',
          'sectPr',
          'pPrChange',
        ],
        'rPr': <String>[
          'rStyle',
          'rFonts',
          'b',
          'bCs',
          'i',
          'iCs',
          'caps',
          'smallCaps',
          'strike',
          'dstrike',
          'outline',
          'shadow',
          'emboss',
          'imprint',
          'noProof',
          'snapToGrid',
          'vanish',
          'webHidden',
          'color',
          'spacing',
          'w',
          'kern',
          'position',
          'sz',
          'szCs',
          'highlight',
          'u',
          'effect',
          'bdr',
          'shd',
          'fitText',
          'vertAlign',
          'rtl',
          'cs',
          'em',
          'lang',
          'eastAsianLayout',
          'specVanish',
          'oMath',
          'rPrChange',
        ],
        'tblPr': <String>[
          'tblStyle',
          'tblpPr',
          'tblOverlap',
          'bidiVisual',
          'tblStyleRowBandSize',
          'tblStyleColBandSize',
          'tblW',
          'jc',
          'tblCellSpacing',
          'tblInd',
          'tblBorders',
          'shd',
          'tblLayout',
          'tblCellMar',
          'tblLook',
          'tblCaption',
          'tblDescription',
          'tblPrChange',
        ],
      };

  /// Word 属性元素按 OOXML 顺序写出，避免依赖阅读器自动修复。
  static String _orderedProperties(String xml) => xml.replaceAllMapped(
    RegExp(r'<w:(pPr|rPr|tblPr)>(.*?)</w:\1>', dotAll: true),
    (Match match) {
      final List<String> order = _propertyOrder[match.group(1)!]!;
      final List<RegExpMatch> children = RegExp(
        r'<w:([A-Za-z0-9]+)\b[^>]*(?:/>|>.*?</w:\1>)',
        dotAll: true,
      ).allMatches(match.group(2)!).toList();
      children.sort(
        (RegExpMatch a, RegExpMatch b) =>
            order.indexOf(a.group(1)!).compareTo(order.indexOf(b.group(1)!)),
      );
      return '<w:${match.group(1)}>${children.map((RegExpMatch child) => child.group(0)!).join()}</w:${match.group(1)}>';
    },
  );

  Future<String> _block(BlockNode block) async {
    if (block is TableBlockNode) return _table(block.table);
    if (block is ImageBlockNode) return _image(block);
    if (block is DividerBlockNode) {
      return '<w:p><w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="${_rgb(block.color ?? 0xffb7b7b7)}"/></w:pBdr></w:pPr></w:p>';
    }
    if (block is FileBlockNode) {
      return _paragraph(<InlineNode>[
        InlineNode(text: block.name, link: block.path),
      ], attributes: block.attributes);
    }
    if (block is EmbedBlockNode) {
      return _paragraph(<InlineNode>[
        InlineNode(text: block.title ?? block.url, link: block.url),
      ], attributes: block.attributes);
    }
    if (block is CodeBlockNode) {
      final String? label = block.type == BlockType.formula
          ? '公式（LaTeX）'
          : block.type == BlockType.mermaid
          ? 'Mermaid'
          : block.language;
      return '${ifNotEmpty(label, (String value) => _paragraph(<InlineNode>[InlineNode(text: value)], style: 'Caption'))}'
          '${_paragraph(
            <InlineNode>[
              InlineNode(text: block.code, marks: const <InlineMark>{InlineMark.code}),
            ],
            style: 'Code',
            attributes: block.attributes,
          )}';
    }
    String? style;
    String extra = '';
    String prefix = '';
    final BlockAttributes attributes = block.attributes;
    if (block.type.isHeading) style = 'Heading${block.type.headingLevel}';
    if (block.type == BlockType.quote) style = 'Quote';
    if (block.type == BlockType.bulletedList ||
        block.type == BlockType.numberedList) {
      _bulletNumber ??= _newNumber(0);
      _decimalNumber ??= _newNumber(1);
      final int id = block.type == BlockType.numberedList
          ? _decimalNumber!
          : _bulletNumber!;
      extra =
          '<w:numPr><w:ilvl w:val="${attributes.indent.clamp(0, 8)}"/><w:numId w:val="$id"/></w:numPr>';
    } else if (block.type == BlockType.todoList) {
      final String checked = attributes.checked ? '1' : '0';
      prefix =
          '<w:sdt><w:sdtPr><w14:checkbox><w14:checked w14:val="$checked"/><w14:checkedState w14:val="2611" w14:font="MS Gothic"/><w14:uncheckedState w14:val="2610" w14:font="MS Gothic"/></w14:checkbox></w:sdtPr><w:sdtContent>${_run(InlineNode(text: attributes.checked ? '☑ ' : '☐ '))}</w:sdtContent></w:sdt>';
      extra =
          '<w:ind w:left="${(attributes.indent.clamp(0, 8) + 1) * 360}" w:hanging="360"/>';
    } else if (block.type == BlockType.callout) {
      final String accent = switch (attributes.calloutVariant) {
        'danger' || 'caution' => 'B91C1C',
        'warning' => 'B45309',
        'success' => '15803D',
        _ => '2563EB',
      };
      extra =
          '<w:pBdr><w:left w:val="single" w:sz="18" w:color="$accent"/></w:pBdr><w:shd w:fill="F3F4F6"/>';
      prefix = _run(
        InlineNode(
          text: '[${attributes.calloutVariant}] ',
          marks: const <InlineMark>{InlineMark.bold},
        ),
      );
    } else if (block.type == BlockType.toggle) {
      prefix = _run(const InlineNode(text: '▾ '));
    }
    return _paragraph(
      block.inlines,
      style: style,
      attributes: attributes,
      extraProperties: extra,
      prefix: prefix,
    );
  }

  String _paragraph(
    List<InlineNode> inlines, {
    String? style,
    BlockAttributes attributes = const BlockAttributes(),
    String extraProperties = '',
    String prefix = '',
  }) {
    final StringBuffer properties = StringBuffer();
    if (style != null) properties.write('<w:pStyle w:val="$style"/>');
    if (attributes.alignment != BlockAlignment.left) {
      properties.write(
        '<w:jc w:val="${attributes.alignment == BlockAlignment.justify ? 'both' : attributes.alignment.wireName}"/>',
      );
    }
    if (attributes.indent > 0 &&
        !extraProperties.contains('<w:ind') &&
        !extraProperties.contains('<w:numPr')) {
      properties.write(
        '<w:ind w:left="${attributes.indent.clamp(0, 8) * 360}"/>',
      );
    }
    if (attributes.backgroundColor != null &&
        !extraProperties.contains('<w:shd')) {
      properties.write(
        '<w:shd w:fill="${_rgb(attributes.backgroundColor!)}"/>',
      );
    }
    if (attributes.lineHeight != null) {
      properties.write(
        '<w:spacing w:line="${(attributes.lineHeight!.clamp(.5, 5) * 240).round()}" w:lineRule="auto"/>',
      );
    }
    properties.write(extraProperties);
    return '<w:p>${properties.isEmpty ? '' : '<w:pPr>$properties</w:pPr>'}$prefix${inlines.map((InlineNode node) => _run(node, attributes)).join()}</w:p>';
  }

  String _run(
    InlineNode node, [
    BlockAttributes attributes = const BlockAttributes(),
  ]) {
    final Set<InlineMark> marks = node.marks;
    final StringBuffer properties = StringBuffer();
    if (marks.contains(InlineMark.bold) ||
        (attributes.fontWeight ?? 0) >= 600) {
      properties.write('<w:b/>');
    }
    if (marks.contains(InlineMark.italic)) properties.write('<w:i/>');
    if (marks.contains(InlineMark.underline)) {
      properties.write('<w:u w:val="single"/>');
    }
    if (marks.contains(InlineMark.strikethrough)) {
      properties.write('<w:strike/>');
    }
    if (marks.contains(InlineMark.superscript)) {
      properties.write('<w:vertAlign w:val="superscript"/>');
    } else if (marks.contains(InlineMark.subscript)) {
      properties.write('<w:vertAlign w:val="subscript"/>');
    }
    if (node.formula) {
      properties.write(
        '<w:rFonts w:ascii="Cambria Math" w:hAnsi="Cambria Math"/>',
      );
    } else if (marks.contains(InlineMark.code)) {
      properties.write('<w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/>');
    }
    final int? color = node.textColor ?? attributes.textColor;
    final int? background =
        node.backgroundColor ??
        (marks.contains(InlineMark.highlight)
            ? 0xffffed99
            : marks.contains(InlineMark.code)
            ? 0xfff3f4f6
            : null);
    if (color != null) properties.write('<w:color w:val="${_rgb(color)}"/>');
    if (background != null) {
      properties.write('<w:shd w:fill="${_rgb(background)}"/>');
    }
    if (attributes.fontSize != null) {
      properties.write(
        '<w:sz w:val="${(attributes.fontSize!.clamp(4, 200) * 2).round()}"/>',
      );
    }
    final String text = node.formula ? '\$${node.text}\$' : node.text;
    final StringBuffer body = StringBuffer();
    final List<String> lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    for (int i = 0; i < lines.length; i++) {
      if (i > 0) body.write('<w:br/>');
      final List<String> tabs = lines[i].split('\t');
      for (int j = 0; j < tabs.length; j++) {
        if (j > 0) body.write('<w:tab/>');
        body.write('<w:t xml:space="preserve">${_escape(tabs[j])}</w:t>');
      }
    }
    final String run =
        '<w:r>${properties.isEmpty ? '' : '<w:rPr>$properties</w:rPr>'}$body</w:r>';
    if (node.link == null || node.link!.isEmpty) return run;
    final String id = _hyperlinks.putIfAbsent(node.link!, () {
      final String id = 'rId${_nextRelationship++}';
      _relationships.add(
        '<Relationship Id="$id" Type="$_officeRel/hyperlink" Target="${_escape(node.link!)}" TargetMode="External"/>',
      );
      return id;
    });
    return '<w:hyperlink r:id="$id">$run</w:hyperlink>';
  }

  String _table(TableModel table) {
    if (table.rowCount == 0 || table.columnCount == 0) return '<w:p/>';
    final List<double> weights = <double>[
      for (int c = 0; c < table.columnCount; c++)
        c < table.columnWidths.length
            ? math.max(1.0, table.columnWidths[c] ?? 100)
            : 100,
    ];
    final double total = weights.reduce((double a, double b) => a + b);
    final List<int> widths = weights
        .map((double width) => (9026 * width / total).round())
        .toList();
    widths[widths.length - 1] =
        9026 - widths.take(widths.length - 1).fold(0, (int a, int b) => a + b);
    final Map<int, ({int row, int column})> anchors =
        <int, ({int row, int column})>{};
    for (int r = 0; r < table.rowCount; r++) {
      for (int c = 0; c < table.columnCount; c++) {
        final TableCell cell = table.cellAt(r, c);
        if (cell.hidden) continue;
        final origin = (row: r, column: c);
        for (
          int rr = r;
          rr < (r + cell.rowSpan).clamp(r + 1, table.rowCount);
          rr++
        ) {
          for (
            int cc = c;
            cc < (c + cell.colSpan).clamp(c + 1, table.columnCount);
            cc++
          ) {
            anchors.putIfAbsent(rr * table.columnCount + cc, () => origin);
          }
        }
      }
    }
    final StringBuffer rows = StringBuffer();
    for (int r = 0; r < table.rowCount; r++) {
      rows.write(
        '<w:tr>${r < table.headerRows ? '<w:trPr><w:tblHeader/></w:trPr>' : ''}',
      );
      for (int c = 0; c < table.columnCount;) {
        final origin =
            anchors[r * table.columnCount + c] ?? (row: r, column: c);
        final int anchorR = origin.row;
        final int anchorC = origin.column;
        if (anchorC != c) {
          c++;
          continue;
        }
        final TableCell anchor = table.cellAt(anchorR, anchorC);
        final int span = anchor.colSpan.clamp(1, table.columnCount - c);
        final int width = widths
            .sublist(c, c + span)
            .fold(0, (int a, int b) => a + b);
        final String merge = anchor.rowSpan <= 1
            ? ''
            : anchorR == r
            ? '<w:vMerge w:val="restart"/>'
            : '<w:vMerge/>';
        final String shading = anchor.backgroundColor == null
            ? ''
            : '<w:shd w:fill="${_rgb(anchor.backgroundColor!)}"/>';
        final BlockAlignment alignment = c < table.columnAligns.length
            ? table.columnAligns[c]
            : BlockAlignment.left;
        rows.write(
          '<w:tc><w:tcPr><w:tcW w:w="$width" w:type="dxa"/>${span > 1 ? '<w:gridSpan w:val="$span"/>' : ''}$merge$shading</w:tcPr>',
        );
        final List<InlineNode> content = anchorR == r
            ? anchor.inlines
            : const <InlineNode>[];
        rows.write(
          _paragraph(
            content,
            attributes: BlockAttributes(
              alignment: alignment,
              fontWeight: r < table.headerRows ? 700 : null,
            ),
          ),
        );
        rows.write('</w:tc>');
        c += span;
      }
      rows.write('</w:tr>');
    }
    return '<w:tbl><w:tblPr><w:tblW w:w="9026" w:type="dxa"/><w:tblLayout w:type="fixed"/>'
        '<w:tblBorders><w:top w:val="single" w:sz="4" w:color="B7B7B7"/><w:left w:val="single" w:sz="4" w:color="B7B7B7"/><w:bottom w:val="single" w:sz="4" w:color="B7B7B7"/><w:right w:val="single" w:sz="4" w:color="B7B7B7"/><w:insideH w:val="single" w:sz="4" w:color="B7B7B7"/><w:insideV w:val="single" w:sz="4" w:color="B7B7B7"/></w:tblBorders>'
        '<w:tblCellMar><w:top w:w="80" w:type="dxa"/><w:left w:w="100" w:type="dxa"/><w:bottom w:w="80" w:type="dxa"/><w:right w:w="100" w:type="dxa"/></w:tblCellMar></w:tblPr>'
        '<w:tblGrid>${widths.map((int width) => '<w:gridCol w:w="$width"/>').join()}</w:tblGrid>$rows</w:tbl>';
  }

  Future<String> _image(ImageBlockNode block) async {
    Uint8List? bytes = await loadDocumentExportImage(
      block.source,
      attachmentsRoot: attachmentsRoot,
      imageResolver: imageResolver,
    );
    _RasterInfo? info = bytes == null ? null : _RasterInfo.read(bytes);
    if (bytes != null && info == null) {
      ui.Codec? codec;
      ui.Image? image;
      try {
        codec = await ui.instantiateImageCodec(bytes);
        image = (await codec.getNextFrame()).image;
        final ByteData? png = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (png != null) {
          bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
          info = _RasterInfo.read(bytes);
        }
      } catch (_) {
        // 当前图像解码器不支持的格式由替代文本表示。
      } finally {
        image?.dispose();
        codec?.dispose();
      }
    }
    if (bytes == null || info == null) {
      return _paragraph(<InlineNode>[
        InlineNode(text: '[图片不可用：${block.alt ?? block.source}]'),
      ]);
    }
    final int image = ++_imageCount;
    final String name = 'image$image.${info.extension}';
    _archive.addFile(ArchiveFile.bytes('word/media/$name', bytes));
    _imageTypes[info.extension] = info.contentType;
    final String id = 'rId${_nextRelationship++}';
    _relationships.add(
      '<Relationship Id="$id" Type="$_officeRel/image" Target="media/$name"/>',
    );
    double width = math.min(_contentWidth, (block.width ?? info.width) * .75);
    double height = width * info.height / info.width;
    if (height > 620) {
      width *= 620 / height;
      height = 620;
    }
    final int cx = (math.max(1, width) * 12700).round();
    final int cy = (math.max(1, height) * 12700).round();
    final String alignment = block.alignment == BlockAlignment.justify
        ? 'left'
        : block.alignment.wireName;
    return '<w:p><w:pPr><w:jc w:val="$alignment"/></w:pPr><w:r><w:drawing><wp:inline distT="0" distB="0" distL="0" distR="0">'
        '<wp:extent cx="$cx" cy="$cy"/><wp:docPr id="$image" name="图片$image" descr="${_escape(block.alt ?? '')}"/>'
        '<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>'
        '<a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic>'
        '<pic:nvPicPr><pic:cNvPr id="$image" name="$name"/><pic:cNvPicPr/></pic:nvPicPr>'
        '<pic:blipFill><a:blip r:embed="$id"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>'
        '<pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>'
        '</pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>';
  }

  int _newNumber(int abstractId) {
    final int id = _nextNumber++;
    _numberingInstances.add(
      '<w:num w:numId="$id"><w:abstractNumId w:val="$abstractId"/></w:num>',
    );
    return id;
  }

  String _numbering() {
    final StringBuffer xml = StringBuffer(
      '<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">',
    );
    for (int kind = 0; kind < 2; kind++) {
      xml.write(
        '<w:abstractNum w:abstractNumId="$kind"><w:multiLevelType w:val="multilevel"/>',
      );
      for (int level = 0; level < 9; level++) {
        xml.write(
          '<w:lvl w:ilvl="$level"><w:start w:val="1"/><w:numFmt w:val="${kind == 0 ? 'bullet' : 'decimal'}"/><w:lvlText w:val="${kind == 0 ? '•' : '%${level + 1}.'}"/><w:lvlJc w:val="left"/><w:pPr><w:tabs><w:tab w:val="num" w:pos="${(level + 1) * 360}"/></w:tabs><w:ind w:left="${(level + 1) * 360}" w:hanging="360"/></w:pPr></w:lvl>',
        );
      }
      xml.write('</w:abstractNum>');
    }
    xml.write('${_numberingInstances.join()}</w:numbering>');
    return xml.toString();
  }

  String _contentTypes() =>
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/>'
      '${_imageTypes.entries.map((MapEntry<String, String> e) => '<Default Extension="${e.key}" ContentType="${e.value}"/>').join()}'
      '${<String, String>{'document': 'document.main', 'styles': 'styles', 'numbering': 'numbering', 'settings': 'settings'}.entries.map((MapEntry<String, String> e) => '<Override PartName="/word/${e.key}.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.${e.value}+xml"/>').join()}</Types>';

  static String _escape(String value) => value
      .replaceAll(RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f]'), '')
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
  static String _rgb(int argb) {
    final double alpha = ((argb >> 24) & 255) / 255;
    final List<int> channels = <int>[
      for (final int shift in <int>[16, 8, 0])
        ((((argb >> shift) & 255) * alpha) + 255 * (1 - alpha)).round(),
    ];
    return channels
        .map((int channel) => channel.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  static String ifNotEmpty(String? value, String Function(String) format) =>
      value == null || value.isEmpty ? '' : format(value);

  static const String _styles =
      '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="宋体"/><w:sz w:val="22"/><w:szCs w:val="22"/></w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="120"/></w:pPr></w:pPrDefault></w:docDefaults>'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>'
      '<w:style w:type="paragraph" w:styleId="Title"><w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:spacing w:after="240"/></w:pPr><w:rPr><w:b/><w:sz w:val="40"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="0"/></w:pPr><w:rPr><w:b/><w:sz w:val="32"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="1"/></w:pPr><w:rPr><w:b/><w:sz w:val="28"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Heading3"><w:name w:val="heading 3"/><w:basedOn w:val="Normal"/><w:qFormat/><w:pPr><w:keepNext/><w:outlineLvl w:val="2"/></w:pPr><w:rPr><w:b/><w:sz w:val="24"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/><w:pPr><w:ind w:left="360"/><w:pBdr><w:left w:val="single" w:sz="12" w:color="B7B7B7"/></w:pBdr></w:pPr><w:rPr><w:i/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Code"><w:name w:val="Code"/><w:basedOn w:val="Normal"/><w:pPr><w:shd w:fill="F3F4F6"/></w:pPr><w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/><w:sz w:val="20"/></w:rPr></w:style>'
      '<w:style w:type="paragraph" w:styleId="Caption"><w:name w:val="Caption"/><w:basedOn w:val="Normal"/><w:rPr><w:color w:val="666666"/><w:sz w:val="18"/></w:rPr></w:style></w:styles>';
}

class _RasterInfo {
  const _RasterInfo(this.extension, this.contentType, this.width, this.height);
  final String extension;
  final String contentType;
  final double width;
  final double height;

  static _RasterInfo? read(Uint8List bytes) {
    final ByteData data = ByteData.sublistView(bytes);
    if (bytes.length >= 24 &&
        bytes[0] == 137 &&
        ascii.decode(bytes.sublist(1, 4), allowInvalid: true) == 'PNG') {
      return _valid('png', 'image/png', data.getUint32(16), data.getUint32(20));
    }
    if (bytes.length >= 10 &&
        ascii.decode(bytes.sublist(0, 3), allowInvalid: true) == 'GIF') {
      return _valid(
        'gif',
        'image/gif',
        data.getUint16(6, Endian.little),
        data.getUint16(8, Endian.little),
      );
    }
    if (bytes.length >= 26 && bytes[0] == 66 && bytes[1] == 77) {
      return _valid(
        'bmp',
        'image/bmp',
        data.getInt32(18, Endian.little).abs(),
        data.getInt32(22, Endian.little).abs(),
      );
    }
    if (bytes.length >= 4 && bytes[0] == 255 && bytes[1] == 216) {
      int offset = 2;
      while (offset + 3 < bytes.length) {
        if (bytes[offset] != 255) {
          offset++;
          continue;
        }
        final int marker = bytes[offset + 1];
        if (marker == 216 || marker == 217 || marker == 0 || marker == 255) {
          offset++;
          continue;
        }
        final int length = data.getUint16(offset + 2);
        if (length < 2 || offset + length + 2 > bytes.length) return null;
        if (<int>{
              192,
              193,
              194,
              195,
              197,
              198,
              199,
              201,
              202,
              203,
              205,
              206,
              207,
            }.contains(marker) &&
            length >= 7) {
          return _valid(
            'jpg',
            'image/jpeg',
            data.getUint16(offset + 7),
            data.getUint16(offset + 5),
          );
        }
        offset += length + 2;
      }
    }
    return null;
  }

  static _RasterInfo? _valid(
    String extension,
    String type,
    int width,
    int height,
  ) => width > 0 && height > 0
      ? _RasterInfo(extension, type, width.toDouble(), height.toDouble())
      : null;
}
