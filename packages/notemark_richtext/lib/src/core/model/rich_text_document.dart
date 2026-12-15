import 'block_node.dart';
import 'comment_model.dart';

/// 解码时记下的一块 Markdown 原文。
///
/// 用来在重新编码时原样吐回没有被改动过的块：Markdown 里有很多记法
/// （HTML 块、四级以上标题、引用式链接、脚注、autolink、嵌套引用、有序列表
/// 起始号、表格列宽）用块模型表示不了，整篇重新编码会把这些原文改写成另一种
/// 同样合法但不同的写法。
class MarkdownBlockSource {
  const MarkdownBlockSource({
    required this.raw,
    required this.encoded,
    this.blankLinesBefore = 1,
  });

  /// 该块在源文本中的原文，不含首尾分隔空行。
  final String raw;

  /// 解码时该块经编码器产出的文本。
  ///
  /// 重新编码时再算一次并与之比较：相同说明块内容没被改过，可以安全地用
  /// [raw] 代替；不同说明用户改过这块，必须按当前内容重新编码。
  final String encoded;

  /// 该块与上一块之间的空行数；文档首块为 0。
  final int blankLinesBefore;
}

/// 持久化块列表：不可变包装；替换时仅复制列表，未修改的块节点共享。
class PersistentBlockList {
  PersistentBlockList(List<BlockNode> blocks)
    : _blocks = List<BlockNode>.unmodifiable(blocks);

  factory PersistentBlockList.empty() {
    return PersistentBlockList(<BlockNode>[TextBlockNode(id: BlockIds.next())]);
  }

  final List<BlockNode> _blocks;

  List<BlockNode> get items => _blocks;

  int get length => _blocks.length;

  bool get isEmpty => _blocks.isEmpty;

  BlockNode operator [](int index) => _blocks[index];

  BlockNode? blockById(String id) {
    for (final BlockNode block in _blocks) {
      if (block.id == id) {
        return block;
      }
    }
    return null;
  }

  int indexOf(String id) {
    for (int i = 0; i < _blocks.length; i++) {
      if (_blocks[i].id == id) {
        return i;
      }
    }
    return -1;
  }

  PersistentBlockList replace(int index, BlockNode block) {
    if (index < 0 || index >= _blocks.length) {
      return this;
    }
    final List<BlockNode> next = List<BlockNode>.of(_blocks);
    next[index] = block;
    return PersistentBlockList(next);
  }

  PersistentBlockList replaceAll(Iterable<BlockNode> blocks) =>
      PersistentBlockList(blocks.toList());

  PersistentBlockList insert(int index, BlockNode block) {
    final List<BlockNode> next = List<BlockNode>.of(_blocks);
    next.insert(index.clamp(0, _blocks.length), block);
    return PersistentBlockList(next);
  }

  PersistentBlockList insertAll(int index, Iterable<BlockNode> blocks) {
    final List<BlockNode> next = List<BlockNode>.of(_blocks);
    next.insertAll(index.clamp(0, _blocks.length), blocks);
    return PersistentBlockList(next);
  }

  PersistentBlockList removeAt(int index) {
    if (_blocks.length <= 1 || index < 0 || index >= _blocks.length) {
      return this;
    }
    final List<BlockNode> next = List<BlockNode>.of(_blocks)..removeAt(index);
    return PersistentBlockList(next);
  }

  PersistentBlockList removeRange(int start, int end) {
    if (_blocks.length <= 1) {
      return this;
    }
    final int safeStart = start.clamp(0, _blocks.length);
    final int safeEnd = end.clamp(safeStart, _blocks.length);
    if (safeStart == safeEnd) {
      return this;
    }
    final List<BlockNode> next = List<BlockNode>.of(_blocks)
      ..removeRange(safeStart, safeEnd);
    return next.isEmpty
        ? PersistentBlockList.empty()
        : PersistentBlockList(next);
  }
}

/// 文档根。
class RichTextDocument {
  RichTextDocument({
    PersistentBlockList? blocks,
    this.version = 1,
    List<CommentModel> comments = const <CommentModel>[],
    this.frontmatter,
    Map<String, MarkdownBlockSource> blockSources =
        const <String, MarkdownBlockSource>{},
    this.sourceTrailingNewline,
  }) : blocks = blocks ?? PersistentBlockList.empty(),
       comments = List<CommentModel>.unmodifiable(comments),
       blockSources = Map<String, MarkdownBlockSource>.unmodifiable(
         blockSources,
       );

  factory RichTextDocument.empty() =>
      RichTextDocument(blocks: PersistentBlockList.empty());

  factory RichTextDocument.of(List<BlockNode> blocks) =>
      RichTextDocument(blocks: PersistentBlockList(blocks));

  final PersistentBlockList blocks;
  final int version;

  /// Markdown 文件开头的 YAML frontmatter 原文（不含 `---` 定界行）。
  final String? frontmatter;

  /// 本文档的批注；锚点为块内 UTF-16 偏移。
  final List<CommentModel> comments;

  /// 按块 id 索引的 Markdown 原文，只由解码产生，不参与序列化。
  final Map<String, MarkdownBlockSource> blockSources;

  /// 源文本是否以换行结尾；null 表示不是从文本解码来的。
  final bool? sourceTrailingNewline;

  int get length => blocks.length;

  List<CommentModel> commentsForBlock(String blockId) => <CommentModel>[
    for (final CommentModel comment in comments)
      if (comment.blockId == blockId) comment,
  ];

  BlockNode blockAt(int index) {
    if (index < 0 || index >= blocks.length) {
      return blocks[0];
    }
    return blocks[index];
  }

  BlockNode? blockById(String id) => blocks.blockById(id);

  int indexOfBlockId(String id) => blocks.indexOf(id);

  String get plainText =>
      blocks.items.map((BlockNode block) => block.plainText).join('\n');

  RichTextDocument copyWith({
    PersistentBlockList? blocks,
    int? version,
    List<CommentModel>? comments,
    String? frontmatter,
    bool clearFrontmatter = false,
    Map<String, MarkdownBlockSource>? blockSources,
    bool? sourceTrailingNewline,
  }) {
    return RichTextDocument(
      blocks: blocks ?? this.blocks,
      version: version ?? this.version,
      comments: comments ?? this.comments,
      frontmatter: clearFrontmatter ? null : (frontmatter ?? this.frontmatter),
      blockSources: blockSources ?? this.blockSources,
      sourceTrailingNewline:
          sourceTrailingNewline ?? this.sourceTrailingNewline,
    );
  }

  RichTextDocument replaceBlock(int index, BlockNode block) =>
      copyWith(blocks: blocks.replace(index, block));

  Iterable<String> get blockIds =>
      blocks.items.map((BlockNode block) => block.id);
}
