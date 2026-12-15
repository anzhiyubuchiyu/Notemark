import 'block_node.dart';
import 'block_type.dart';
import 'rich_text_document.dart';
import 'table_model.dart';

class DocumentSchemaException implements Exception {
  const DocumentSchemaException(this.message);

  final String message;

  @override
  String toString() => 'DocumentSchemaException: $message';
}

/// 文档 schema：校验块合法性与最小结构。
class DocumentSchema {
  const DocumentSchema();

  RichTextDocument normalize(RichTextDocument document) {
    if (document.blocks.isEmpty) {
      return RichTextDocument.empty();
    }
    final List<BlockNode> normalized = <BlockNode>[];
    for (final BlockNode block in document.blocks.items) {
      if (block.type == BlockType.table && block is TableBlockNode) {
        if (block.table.rowCount == 0 || block.table.columnCount == 0) {
          normalized.add(block.copyWith(table: TableModelFactory.emptyTable()));
        } else {
          normalized.add(block);
        }
        continue;
      }
      if (block.type.isTextual && block is TextBlockNode) {
        normalized.add(block);
        continue;
      }
      normalized.add(block);
    }
    return document.copyWith(blocks: PersistentBlockList(normalized));
  }

  void validate(RichTextDocument document) {
    if (document.blocks.isEmpty) {
      throw const DocumentSchemaException('文档至少需要包含一个块。');
    }
    for (final BlockNode block in document.blocks.items) {
      if (block.id.trim().isEmpty) {
        throw const DocumentSchemaException('块 ID 不能为空。');
      }
      if (block.type == BlockType.table) {
        if (block is! TableBlockNode) {
          throw const DocumentSchemaException('table 类型必须由 TableBlockNode 承载。');
        }
        if (block.table.rowCount == 0 || block.table.columnCount == 0) {
          throw const DocumentSchemaException('表格必须至少包含一行一列。');
        }
        for (final List<TableCell> row in block.table.rows) {
          for (final TableCell cell in row) {
            if (cell.colSpan < 1 || cell.rowSpan < 1) {
              throw const DocumentSchemaException('单元格跨行列必须大于 0。');
            }
          }
        }
      }
      if (block.type.isCodeLike && block is! CodeBlockNode) {
        throw const DocumentSchemaException('代码类块必须由 CodeBlockNode 承载。');
      }
    }
  }

  RichTextDocument assertValid(RichTextDocument document) {
    final RichTextDocument normalized = normalize(document);
    validate(normalized);
    return normalized;
  }
}

/// 表格构造辅助（避免模型层依赖 UI）。
abstract final class TableModelFactory {
  static TableModel emptyTable({int rows = 2, int columns = 3}) {
    return TableModel.empty(rowCount: rows, columnCount: columns);
  }
}
