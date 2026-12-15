import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';
import '../model/table_model.dart';
import 'editor_command.dart';

bool _splitsUnicodeSurrogatePair(String value, int offset) {
  if (offset <= 0 || offset >= value.length) {
    return false;
  }
  final int before = value.codeUnitAt(offset - 1);
  final int after = value.codeUnitAt(offset);
  return before >= 0xD800 &&
      before <= 0xDBFF &&
      after >= 0xDC00 &&
      after <= 0xDFFF;
}

/// 插入表格。
class InsertTableCommand extends EditorCommand {
  const InsertTableCommand({this.rows = 2, this.columns = 3, this.blockIndex});

  final int rows;
  final int columns;
  final int? blockIndex;

  @override
  String get label => 'insertTable';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode current = context.document.blockAt(index);
    final bool replaceEmptyParagraph =
        current.type == BlockType.paragraph && current.isEmptyText;
    // 新表格另起 ID：沿用当前段落的 ID 会与仍在文档里的该段落重号，
    // 后续按 ID 定位块（样式、批注、焦点）会命中错误的那一个。
    final BlockNode table = TableBlockNode(
      id: BlockIds.next(),
      table: TableModel.empty(
        rowCount: rows.clamp(1, 32),
        columnCount: columns.clamp(1, 16),
      ),
    );
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    if (replaceEmptyParagraph) {
      blocks[index] = table;
    } else {
      blocks.insert(index + 1, table);
    }
    final int tableIndex = replaceEmptyParagraph ? index : index + 1;
    blocks.insert(tableIndex + 1, TextBlockNode(id: BlockIds.next()));
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(
        DocumentPosition(tableIndex + 1, 0),
      ),
    );
  }
}

/// 在表格中插入行。
class InsertTableRowCommand extends EditorCommand {
  const InsertTableRowCommand({required this.blockId, required this.rowIndex});

  final String blockId;
  final int rowIndex;

  @override
  String get label => 'insertTableRow';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.insertRow(rowIndex)),
      ),
      selection: context.selection,
    );
  }
}

/// 删除表格行。
class DeleteTableRowCommand extends EditorCommand {
  const DeleteTableRowCommand({required this.blockId, required this.rowIndex});

  final String blockId;
  final int rowIndex;

  @override
  String get label => 'deleteTableRow';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    final next = block.table.deleteRow(rowIndex);
    if (identical(next, block.table)) return CommandResult.unchanged(context);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: next),
      ),
      selection: context.selection,
    );
  }
}

/// 插入表格列。
class InsertTableColumnCommand extends EditorCommand {
  const InsertTableColumnCommand({
    required this.blockId,
    required this.columnIndex,
  });

  final String blockId;
  final int columnIndex;

  @override
  String get label => 'insertTableColumn';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.insertColumn(columnIndex)),
      ),
      selection: context.selection,
    );
  }
}

/// 删除表格列。
class DeleteTableColumnCommand extends EditorCommand {
  const DeleteTableColumnCommand({
    required this.blockId,
    required this.columnIndex,
  });

  final String blockId;
  final int columnIndex;

  @override
  String get label => 'deleteTableColumn';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    final next = block.table.deleteColumn(columnIndex);
    if (identical(next, block.table)) return CommandResult.unchanged(context);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: next),
      ),
      selection: context.selection,
    );
  }
}

/// 设置单元格文本。
class SetTableCellTextCommand extends EditorCommand {
  const SetTableCellTextCommand({
    required this.blockId,
    required this.row,
    required this.column,
    required this.text,
  });

  final String blockId;
  final int row;
  final int column;
  final String text;

  @override
  String get label => 'setTableCellText';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    if (!block.table.isVisibleCell(row, column)) {
      return CommandResult.unchanged(context);
    }
    final TableCell cell = block.table.cellAt(row, column);
    if (cell.text == text) {
      return CommandResult.unchanged(context);
    }
    final String oldText = cell.text;
    int prefix = 0;
    while (prefix < oldText.length &&
        prefix < text.length &&
        oldText[prefix] == text[prefix]) {
      prefix++;
    }
    while (prefix > 0 &&
        (_splitsUnicodeSurrogatePair(oldText, prefix) ||
            _splitsUnicodeSurrogatePair(text, prefix))) {
      prefix--;
    }
    int suffix = 0;
    while (suffix < oldText.length - prefix &&
        suffix < text.length - prefix &&
        oldText[oldText.length - 1 - suffix] ==
            text[text.length - 1 - suffix]) {
      suffix++;
    }
    while (suffix > 0 &&
        (_splitsUnicodeSurrogatePair(oldText, oldText.length - suffix) ||
            _splitsUnicodeSurrogatePair(text, text.length - suffix))) {
      suffix--;
    }
    final List<InlineNode> inlines = InlineNodes.replaceRange(
      cell.inlines,
      prefix,
      oldText.length - suffix,
      text.substring(prefix, text.length - suffix),
    );
    final TableCell next = cell.copyWith(inlines: inlines);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.setCell(row, column, next)),
      ),
      selection: context.selection,
    );
  }
}

/// 设置表头行数。
class SetTableHeaderCommand extends EditorCommand {
  const SetTableHeaderCommand({
    required this.blockId,
    required this.headerRows,
  });

  final String blockId;
  final int headerRows;

  @override
  String get label => 'setTableHeader';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.setHeaderRows(headerRows)),
      ),
      selection: context.selection,
    );
  }
}

/// 设置单元格背景色。
class SetTableCellBackgroundCommand extends EditorCommand {
  const SetTableCellBackgroundCommand({
    required this.blockId,
    required this.row,
    required this.column,
    this.color,
  });

  final String blockId;
  final int row;
  final int column;
  final int? color;

  @override
  String get label => 'setTableCellBackground';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    if (!block.table.isVisibleCell(row, column)) {
      return CommandResult.unchanged(context);
    }
    final TableCell cell = block.table.cellAt(row, column);
    if (cell.backgroundColor == color) return CommandResult.unchanged(context);
    final TableCell next = cell.copyWith(
      backgroundColor: color,
      clearBackground: color == null,
    );
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.setCell(row, column, next)),
      ),
      selection: context.selection,
    );
  }
}

/// 拆分表格单元格。
class SplitTableCellCommand extends EditorCommand {
  const SplitTableCellCommand({
    required this.blockId,
    required this.row,
    required this.column,
  });

  final String blockId;
  final int row;
  final int column;

  @override
  String get label => 'splitTableCell';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    final TableEditResult result = block.table.splitCell(
      row: row,
      column: column,
    );
    if (!result.ok) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: result.table!),
      ),
      selection: context.selection,
    );
  }
}

/// 用给定模型整体替换表格内容。
class ReplaceTableModelCommand extends EditorCommand {
  const ReplaceTableModelCommand({required this.blockId, required this.table});

  final String blockId;
  final TableModel table;

  @override
  String get label => 'replaceTableModel';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TableBlockNode) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: table),
      ),
      selection: context.selection,
    );
  }
}
