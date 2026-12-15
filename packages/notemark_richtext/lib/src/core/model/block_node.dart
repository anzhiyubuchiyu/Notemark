import 'block_type.dart';
import 'inline_node.dart';
import 'table_model.dart';

/// 块 ID 生成器。
abstract final class BlockIds {
  static int _counter = 0;

  static String next() {
    final String stamp = DateTime.now().microsecondsSinceEpoch.toRadixString(
      36,
    );
    final String suffix = (_counter++).toRadixString(36);
    return 'blk-$stamp-$suffix';
  }
}

/// 块节点基类。
abstract class BlockNode {
  const BlockNode({
    required this.id,
    required this.type,
    this.attributes = const BlockAttributes(),
  });

  final String id;
  final BlockType type;
  final BlockAttributes attributes;

  List<InlineNode> get inlines => const <InlineNode>[];

  String get plainText => InlineNodes.plainText(inlines);

  bool get isEmptyText => plainText.trim().isEmpty;

  BlockNode withAttributes(BlockAttributes attributes);

  Map<String, dynamic> toJson();

  static BlockNode fromJson(Map<String, dynamic> json) {
    final BlockType type = BlockType.fromWire(json['type'] as String?);
    final String id = (json['id'] as String?) ?? BlockIds.next();
    final BlockAttributes attributes =
        json['attributes'] is Map<String, dynamic>
        ? BlockAttributes.fromJson(json['attributes'] as Map<String, dynamic>)
        : const BlockAttributes();
    if ((json['type'] as String?)?.toLowerCase() == 'video') {
      final String? title = json['title'] as String?;
      return FileBlockNode(
        id: id,
        attributes: attributes,
        name: title?.isNotEmpty == true ? title! : '视频',
        path: (json['source'] as String?) ?? '',
        mimeType: 'video/*',
      );
    }
    switch (type) {
      case BlockType.table:
        return TableBlockNode(
          id: id,
          attributes: attributes,
          table: json['table'] is Map<String, dynamic>
              ? TableModel.fromJson(json['table'] as Map<String, dynamic>)
              : TableModel.empty(),
        );
      case BlockType.image:
        return ImageBlockNode(
          id: id,
          attributes: attributes,
          source: (json['source'] as String?) ?? '',
          alt: json['alt'] as String?,
          width: json['width'] is num
              ? (json['width'] as num).toDouble()
              : null,
          alignment: BlockAlignment.fromWire(json['alignment'] as String?),
        );
      case BlockType.file:
        return FileBlockNode(
          id: id,
          attributes: attributes,
          name: (json['name'] as String?) ?? '',
          path: (json['path'] as String?) ?? '',
          byteSize: json['byteSize'] is int ? json['byteSize'] as int : null,
          mimeType: json['mimeType'] as String?,
        );
      case BlockType.divider:
        return DividerBlockNode(
          id: id,
          attributes: attributes,
          color: json['color'] is int ? json['color'] as int : null,
        );
      case BlockType.embed:
        return EmbedBlockNode(
          id: id,
          attributes: attributes,
          url: (json['url'] as String?) ?? '',
          title: json['title'] as String?,
        );
      case BlockType.codeBlock:
      case BlockType.formula:
      case BlockType.mermaid:
        return CodeBlockNode(
          id: id,
          type: type,
          attributes: attributes,
          code: (json['code'] as String?) ?? '',
          language: json['language'] as String?,
        );
      default:
        final Object? rawInlines = json['inlines'];
        return TextBlockNode(
          id: id,
          type: type,
          attributes: attributes,
          inlines: rawInlines is List
              ? <InlineNode>[
                  for (final Object? item in rawInlines)
                    if (item is Map<String, dynamic>) InlineNode.fromJson(item),
                ]
              : const <InlineNode>[],
        );
    }
  }
}

/// 文本块：段落、标题、列表、引用、提示框、折叠块的统一载体。
class TextBlockNode extends BlockNode {
  const TextBlockNode({
    required super.id,
    super.type = BlockType.paragraph,
    super.attributes,
    this.inlines = const <InlineNode>[],
  });

  @override
  final List<InlineNode> inlines;

  TextBlockNode copyWith({
    String? id,
    BlockType? type,
    List<InlineNode>? inlines,
    BlockAttributes? attributes,
  }) {
    return TextBlockNode(
      id: id ?? this.id,
      type: type ?? this.type,
      inlines: inlines ?? this.inlines,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  TextBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': type.wireName,
    'attributes': attributes.toJson(),
    'inlines': <Map<String, dynamic>>[
      for (final InlineNode node in inlines) node.toJson(),
    ],
  };
}

/// 代码块 / 公式块 / Mermaid 块。
class CodeBlockNode extends BlockNode {
  const CodeBlockNode({
    required super.id,
    super.type = BlockType.codeBlock,
    super.attributes,
    this.code = '',
    this.language,
  });

  final String code;
  final String? language;

  @override
  String get plainText => code;

  @override
  List<InlineNode> get inlines => code.isEmpty
      ? const <InlineNode>[]
      : <InlineNode>[
          InlineNode(text: code, marks: const <InlineMark>{InlineMark.code}),
        ];

  CodeBlockNode copyWith({
    String? id,
    BlockType? type,
    String? code,
    String? language,
    bool clearLanguage = false,
    BlockAttributes? attributes,
  }) {
    return CodeBlockNode(
      id: id ?? this.id,
      type: type ?? this.type,
      code: code ?? this.code,
      language: clearLanguage ? null : (language ?? this.language),
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  CodeBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': type.wireName,
    'attributes': attributes.toJson(),
    'code': code,
    if (language != null) 'language': language,
  };
}

/// 表格块。
class TableBlockNode extends BlockNode {
  TableBlockNode({required super.id, super.attributes, TableModel? table})
    : table = table ?? TableModel.empty(),
      super(type: BlockType.table);

  final TableModel table;

  @override
  String get plainText {
    final StringBuffer buffer = StringBuffer();
    for (final List<TableCell> row in table.rows) {
      buffer.writeln(row.map((TableCell cell) => cell.text).join(' | '));
    }
    return buffer.toString().trimRight();
  }

  /// 单元格在 [plainText] 中的偏移区间，只有可见单元格计入。
  ///
  /// 表格拖动选中时，选区是落在 [plainText] 上的字符区间；靠这张表把偏移
  /// 映射回具体单元格，才能只高亮落在选区内的格子。
  /// 键为 `(row, column)`，值为该单元格文本在 [plainText] 中的 `[start, end)`。
  Map<(int, int), (int, int)> get cellRanges {
    final Map<(int, int), (int, int)> ranges = <(int, int), (int, int)>{};
    int cursor = 0;
    for (int r = 0; r < table.rowCount; r++) {
      final List<TableCell> row = table.rows[r];
      for (int c = 0; c < row.length; c++) {
        final TableCell cell = row[c];
        if (c > 0) {
          // 与 plainText 的 ' | ' 分隔一致。
          cursor += 3;
        }
        if (cell.hidden) {
          continue;
        }
        final int length = cell.text.length;
        ranges[(r, c)] = (cursor, cursor + length);
        cursor += length;
      }
      // 每行末尾换行。
      cursor += 1;
    }
    return ranges;
  }

  TableBlockNode copyWith({
    String? id,
    TableModel? table,
    BlockAttributes? attributes,
  }) {
    return TableBlockNode(
      id: id ?? this.id,
      table: table ?? this.table,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  TableBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': BlockType.table.wireName,
    'attributes': attributes.toJson(),
    'table': table.toJson(),
  };
}

/// 图片块。
class ImageBlockNode extends BlockNode {
  const ImageBlockNode({
    required super.id,
    super.attributes,
    required this.source,
    this.alt,
    this.width,
    this.alignment = BlockAlignment.center,
  }) : super(type: BlockType.image);

  final String source;
  final String? alt;
  final double? width;
  final BlockAlignment alignment;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': BlockType.image.wireName,
    'attributes': attributes.toJson(),
    'source': source,
    if (alt != null) 'alt': alt,
    if (width != null) 'width': width,
    'alignment': alignment.wireName,
  };

  ImageBlockNode copyWith({
    String? id,
    String? source,
    String? alt,
    double? width,
    BlockAlignment? alignment,
    BlockAttributes? attributes,
  }) {
    return ImageBlockNode(
      id: id ?? this.id,
      source: source ?? this.source,
      alt: alt ?? this.alt,
      width: width ?? this.width,
      alignment: alignment ?? this.alignment,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  ImageBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);
}

/// 文件附件块。
class FileBlockNode extends BlockNode {
  const FileBlockNode({
    required super.id,
    super.attributes,
    required this.name,
    required this.path,
    this.byteSize,
    this.mimeType,
  }) : super(type: BlockType.file);

  final String name;
  final String path;
  final int? byteSize;
  final String? mimeType;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': BlockType.file.wireName,
    'attributes': attributes.toJson(),
    'name': name,
    'path': path,
    if (byteSize != null) 'byteSize': byteSize,
    if (mimeType != null) 'mimeType': mimeType,
  };

  FileBlockNode copyWith({
    String? id,
    String? name,
    String? path,
    int? byteSize,
    String? mimeType,
    BlockAttributes? attributes,
  }) {
    return FileBlockNode(
      id: id ?? this.id,
      name: name ?? this.name,
      path: path ?? this.path,
      byteSize: byteSize ?? this.byteSize,
      mimeType: mimeType ?? this.mimeType,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  FileBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);
}

/// 分割线块。
class DividerBlockNode extends BlockNode {
  const DividerBlockNode({required super.id, super.attributes, this.color})
    : super(type: BlockType.divider);

  final int? color;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': BlockType.divider.wireName,
    'attributes': attributes.toJson(),
    if (color != null) 'color': color,
  };

  DividerBlockNode copyWith({
    String? id,
    int? color,
    BlockAttributes? attributes,
  }) {
    return DividerBlockNode(
      id: id ?? this.id,
      color: color ?? this.color,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  DividerBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);
}

/// 嵌入块（网页/外部内容）。
class EmbedBlockNode extends BlockNode {
  const EmbedBlockNode({
    required super.id,
    super.attributes,
    required this.url,
    this.title,
  }) : super(type: BlockType.embed);

  final String url;
  final String? title;

  @override
  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'type': BlockType.embed.wireName,
    'attributes': attributes.toJson(),
    'url': url,
    if (title != null) 'title': title,
  };

  EmbedBlockNode copyWith({
    String? id,
    String? url,
    String? title,
    BlockAttributes? attributes,
  }) {
    return EmbedBlockNode(
      id: id ?? this.id,
      url: url ?? this.url,
      title: title ?? this.title,
      attributes: attributes ?? this.attributes,
    );
  }

  @override
  EmbedBlockNode withAttributes(BlockAttributes attributes) =>
      copyWith(attributes: attributes);
}
