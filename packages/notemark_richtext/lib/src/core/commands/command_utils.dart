import 'package:characters/characters.dart';

import '../model/block_node.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';

/// 命令通用工具。
abstract final class CommandUtils {
  static int blockTextLength(BlockNode block) {
    if (block is CodeBlockNode) {
      return block.code.length;
    }
    return block.plainText.length;
  }

  static DocumentSelection clampSelection(
    RichTextDocument document,
    DocumentSelection selection,
  ) {
    final int blockCount = document.blocks.length;
    final int anchorBlock = selection.anchor.blockIndex.clamp(
      0,
      blockCount - 1,
    );
    final int extentBlock = selection.extent.blockIndex.clamp(
      0,
      blockCount - 1,
    );
    final DocumentPosition anchor = DocumentPosition(
      anchorBlock,
      selection.anchor.offset.clamp(
        0,
        blockTextLength(document.blockAt(anchorBlock)),
      ),
    );
    final DocumentPosition extent = DocumentPosition(
      extentBlock,
      selection.extent.offset.clamp(
        0,
        blockTextLength(document.blockAt(extentBlock)),
      ),
    );
    return DocumentSelection(anchor, extent);
  }

  /// 删除光标前一个字形（避免拆开代理对与组合字符）。
  static int previousGraphemeLength(String text, int offset) {
    if (offset <= 0 || text.isEmpty) {
      return 0;
    }
    final String before = text.substring(0, offset.clamp(0, text.length));
    if (before.isEmpty) {
      return 0;
    }
    return before.characters.last.length;
  }

  static int nextGraphemeLength(String text, int offset) {
    if (offset >= text.length) {
      return 0;
    }
    final String after = text.substring(offset.clamp(0, text.length));
    if (after.isEmpty) {
      return 0;
    }
    return after.characters.first.length;
  }

  static String inlineText(List<InlineNode> inlines) {
    final StringBuffer buffer = StringBuffer();
    for (final InlineNode node in inlines) {
      buffer.write(node.text);
    }
    return buffer.toString();
  }
}
