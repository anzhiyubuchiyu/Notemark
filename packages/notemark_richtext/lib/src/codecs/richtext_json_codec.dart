import 'dart:convert';

import '../core/model/block_node.dart';
import '../core/model/comment_model.dart';
import '../core/model/rich_text_document.dart';

/// 自有 JSON 编解码（主存储格式）。
class RichTextJsonCodec {
  const RichTextJsonCodec();

  String encode(RichTextDocument document) => jsonEncode(toJson(document));

  Map<String, dynamic> toJson(RichTextDocument document) => <String, dynamic>{
    'version': document.version,
    if (document.frontmatter != null && document.frontmatter!.isNotEmpty)
      'frontmatter': document.frontmatter,
    'blocks': <Map<String, dynamic>>[
      for (final BlockNode block in document.blocks.items) block.toJson(),
    ],
    if (document.comments.isNotEmpty)
      'comments': <Map<String, dynamic>>[
        for (final CommentModel comment in document.comments) comment.toJson(),
      ],
  };

  RichTextDocument decode(String source) {
    final Object? decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('图文 JSON 根节点必须是对象。');
    }
    return fromJson(decoded);
  }

  RichTextDocument fromJson(Map<String, dynamic> json) {
    final Object? rawBlocks = json['blocks'];
    final List<BlockNode> blocks = <BlockNode>[];
    if (rawBlocks is List) {
      for (final Object? item in rawBlocks) {
        if (item is Map<String, dynamic>) {
          blocks.add(BlockNode.fromJson(item));
        }
      }
    }
    final List<CommentModel> comments = <CommentModel>[];
    final Object? rawComments = json['comments'];
    if (rawComments is List) {
      for (final Object? item in rawComments) {
        if (item is Map<String, dynamic>) {
          final CommentModel comment = CommentModel.fromJson(item);
          if (comment.id.isNotEmpty && comment.blockId.isNotEmpty) {
            comments.add(comment);
          }
        }
      }
    }
    final String? frontmatter = json['frontmatter'] is String
        ? json['frontmatter'] as String
        : null;
    final int version = json['version'] is int ? json['version'] as int : 1;
    if (blocks.isEmpty) {
      return RichTextDocument(
        version: version,
        comments: comments,
        frontmatter: frontmatter,
      );
    }
    return RichTextDocument.of(
      blocks,
    ).copyWith(version: version, comments: comments, frontmatter: frontmatter);
  }
}
