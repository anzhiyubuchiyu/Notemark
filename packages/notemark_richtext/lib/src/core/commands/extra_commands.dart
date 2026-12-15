import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';
import '../model/table_model.dart';
import 'editor_command.dart';

/// 在光标所在块之后插入一个文本块。
class InsertTextBlockAtSelectionCommand extends EditorCommand {
  const InsertTextBlockAtSelectionCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'insertTextBlockAtSelection';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    blocks.insert(index + 1, TextBlockNode(id: BlockIds.next()));
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(index + 1, 0)),
    );
  }
}

/// 把连续多个块移动到目标位置。
class MoveBlockRangeCommand extends EditorCommand {
  const MoveBlockRangeCommand({
    required this.from,
    required this.count,
    required this.to,
  });

  final int from;
  final int count;
  final int to;

  @override
  String get label => 'moveBlockRange';

  @override
  CommandResult execute(CommandContext context) {
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    if (blocks.isEmpty || from < 0 || from >= blocks.length || count <= 0) {
      return CommandResult.unchanged(context);
    }
    final int safeCount = count.clamp(1, blocks.length - from);
    final List<BlockNode> moved = blocks.sublist(from, from + safeCount);
    blocks.removeRange(from, from + safeCount);
    final int target = to.clamp(0, blocks.length);
    blocks.insertAll(target, moved);
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(target, 0)),
    );
  }
}

/// 把选区文本替换为行内公式。
class UpdateInlineFormulaCommand extends EditorCommand {
  const UpdateInlineFormulaCommand({required this.formula, this.blockIndex});

  final String formula;
  final int? blockIndex;

  @override
  String get label => 'updateInlineFormula';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentSelection selection = context.selection.normalized();
    final int targetIndex = blockIndex ?? selection.start.blockIndex;
    if (targetIndex != selection.end.blockIndex) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(targetIndex);
    if (block is! TextBlockNode) {
      return CommandResult.unchanged(context);
    }
    final InlineSplit left = InlineNodes.splitAt(
      block.inlines,
      selection.start.offset,
    );
    final InlineSplit right = InlineNodes.splitAt(
      left.after,
      selection.end.offset - selection.start.offset,
    );
    final List<InlineNode> inlines = InlineNodes.normalize(<InlineNode>[
      ...left.before,
      InlineNode(text: formula, formula: true),
      ...right.after,
    ]);
    return CommandResult(
      document: context.document.replaceBlock(
        targetIndex,
        block.copyWith(inlines: inlines),
      ),
      selection: DocumentSelection.collapsed(
        DocumentPosition(targetIndex, selection.start.offset + formula.length),
      ),
    );
  }
}

/// 把 `$公式$` 形式的选区文本转换为行内公式。
class ApplyInlineFormulaShortcutCommand extends EditorCommand {
  const ApplyInlineFormulaShortcutCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'applyInlineFormulaShortcut';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentSelection selection = context.selection.normalized();
    final int index = blockIndex ?? selection.start.blockIndex;
    if (index != selection.end.blockIndex) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! TextBlockNode) {
      return CommandResult.unchanged(context);
    }
    final String selected = InlineNodes.plainText(
      InlineNodes.slice(
        block.inlines,
        selection.start.offset,
        selection.end.offset,
      ),
    );
    final String trimmed = selected.trim();
    if (trimmed.length < 3 ||
        !trimmed.startsWith(r'$') ||
        !trimmed.endsWith(r'$')) {
      return CommandResult.unchanged(context);
    }
    final String formula = trimmed.substring(1, trimmed.length - 1);
    final InlineSplit left = InlineNodes.splitAt(
      block.inlines,
      selection.start.offset,
    );
    final InlineSplit right = InlineNodes.splitAt(
      left.after,
      selection.end.offset - selection.start.offset,
    );
    final List<InlineNode> inlines = InlineNodes.normalize(<InlineNode>[
      ...left.before,
      InlineNode(text: formula, formula: true),
      ...right.after,
    ]);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(inlines: inlines),
      ),
      selection: DocumentSelection.collapsed(
        DocumentPosition(index, selection.start.offset + formula.length),
      ),
    );
  }
}

/// 更新公式块内容。
class UpdateBlockFormulaCommand extends EditorCommand {
  const UpdateBlockFormulaCommand({
    required this.blockId,
    required this.formula,
  });

  final String blockId;
  final String formula;

  @override
  String get label => 'updateBlockFormula';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! CodeBlockNode) {
      return CommandResult.unchanged(context);
    }
    if (block.code == formula && block.type == BlockType.formula) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(
          type: BlockType.formula,
          code: formula,
          clearLanguage: true,
        ),
      ),
      selection: context.selection,
    );
  }
}

/// 清除选区文字颜色。
class ClearTextColorCommand extends EditorCommand {
  const ClearTextColorCommand();

  @override
  String get label => 'clearTextColor';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentSelection selection = context.selection.normalized();
    if (selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = blocks[index];
      if (block is! TextBlockNode) {
        continue;
      }
      final int start = index == selection.start.blockIndex
          ? selection.start.offset
          : 0;
      final int end = index == selection.end.blockIndex
          ? selection.end.offset
          : InlineNodes.length(block.inlines);
      blocks[index] = block.copyWith(
        inlines: InlineNodes.normalize(<InlineNode>[
          ...InlineNodes.slice(block.inlines, 0, start),
          for (final InlineNode node in InlineNodes.slice(
            block.inlines,
            start,
            end,
          ))
            node.copyWith(
              marks: node.marks.difference(<InlineMark>{InlineMark.textColor}),
              clearTextColor: true,
            ),
          ...InlineNodes.slice(
            block.inlines,
            end,
            InlineNodes.length(block.inlines),
          ),
        ]),
      );
    }
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: context.selection,
    );
  }
}

/// 清除选区文字背景色。
class ClearTextBackgroundCommand extends EditorCommand {
  const ClearTextBackgroundCommand();

  @override
  String get label => 'clearTextBackground';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentSelection selection = context.selection.normalized();
    if (selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = blocks[index];
      if (block is! TextBlockNode) {
        continue;
      }
      final int start = index == selection.start.blockIndex
          ? selection.start.offset
          : 0;
      final int end = index == selection.end.blockIndex
          ? selection.end.offset
          : InlineNodes.length(block.inlines);
      blocks[index] = block.copyWith(
        inlines: InlineNodes.normalize(<InlineNode>[
          ...InlineNodes.slice(block.inlines, 0, start),
          for (final InlineNode node in InlineNodes.slice(
            block.inlines,
            start,
            end,
          ))
            node.copyWith(
              marks: node.marks.difference(<InlineMark>{
                InlineMark.backgroundColor,
              }),
              clearBackgroundColor: true,
            ),
          ...InlineNodes.slice(
            block.inlines,
            end,
            InlineNodes.length(block.inlines),
          ),
        ]),
      );
    }
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: context.selection,
    );
  }
}

/// 交换同一表格内的两个单元格（仅限未合并单元格）。
class MoveTableCellCommand extends EditorCommand {
  const MoveTableCellCommand({
    required this.blockId,
    required this.fromRow,
    required this.fromColumn,
    required this.toRow,
    required this.toColumn,
  });

  final String blockId;
  final int fromRow;
  final int fromColumn;
  final int toRow;
  final int toColumn;

  @override
  String get label => 'moveTableCell';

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
    final TableModel table = block.table;
    if ((fromRow == toRow && fromColumn == toColumn) ||
        !table.isVisibleCell(fromRow, fromColumn) ||
        !table.isVisibleCell(toRow, toColumn)) {
      return CommandResult.unchanged(context);
    }
    final TableCell from = table.cellAt(fromRow, fromColumn);
    final TableCell to = table.cellAt(toRow, toColumn);
    if (from.merged || to.merged) {
      return CommandResult.unchanged(context);
    }
    final TableModel next = table
        .setCell(fromRow, fromColumn, to)
        .setCell(toRow, toColumn, from);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: next),
      ),
      selection: context.selection,
    );
  }
}

/// 把单元格内容与相邻行同列单元格交换。
class MoveTableCellVerticalCommand extends EditorCommand {
  const MoveTableCellVerticalCommand({
    required this.blockId,
    required this.row,
    required this.column,
    required this.delta,
  });

  final String blockId;
  final int row;
  final int column;
  final int delta;

  @override
  String get label => 'moveTableCellVertical';

  @override
  CommandResult execute(CommandContext context) => MoveTableCellCommand(
    blockId: blockId,
    fromRow: row,
    fromColumn: column,
    toRow: row + delta.sign,
    toColumn: column,
  ).execute(context);
}

/// 设置单元格范围内各列的对齐方式。
class SetTableCellRangeAlignmentCommand extends EditorCommand {
  const SetTableCellRangeAlignmentCommand({
    required this.blockId,
    required this.startColumn,
    required this.endColumn,
    required this.alignment,
  });

  final String blockId;
  final int startColumn;
  final int endColumn;
  final BlockAlignment alignment;

  @override
  String get label => 'setTableCellRangeAlignment';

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
    final int left = startColumn < endColumn ? startColumn : endColumn;
    final int right = startColumn < endColumn ? endColumn : startColumn;
    if (left < 0 || right >= block.table.columnCount) {
      return CommandResult.unchanged(context);
    }
    final List<BlockAlignment> aligns = <BlockAlignment>[
      ...block.table.columnAligns,
    ];
    for (int column = left; column <= right; column++) {
      aligns[column] = alignment;
    }
    final TableModel next = TableModel(
      rows: block.table.rows,
      columnWidths: block.table.columnWidths,
      columnAligns: aligns,
      headerRows: block.table.headerRows,
    );
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: next),
      ),
      selection: context.selection,
    );
  }
}

/// 设置表格列宽。
class SetTableColumnWidthCommand extends EditorCommand {
  const SetTableColumnWidthCommand({
    required this.blockId,
    required this.column,
    this.width,
  });

  final String blockId;
  final int column;
  final double? width;

  @override
  String get label => 'setTableColumnWidth';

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
    if (column < 0 || column >= block.table.columnCount) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(table: block.table.setColumnWidth(column, width)),
      ),
      selection: context.selection,
    );
  }
}

/// 更新 YAML 头部原文，清空时移除 frontmatter。
class SetFrontmatterCommand extends EditorCommand {
  const SetFrontmatterCommand(this.source);
  final String source;
  @override
  String get label => 'setFrontmatter';
  @override
  CommandResult execute(CommandContext context) {
    final String? value = source.trim().isEmpty ? null : source;
    if (context.document.frontmatter == value) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.copyWith(
        frontmatter: value,
        clearFrontmatter: value == null,
      ),
      selection: context.selection,
    );
  }
}
