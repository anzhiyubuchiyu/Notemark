import '../model/block_node.dart';
import '../model/document_position.dart';
import '../model/rich_text_document.dart';
import 'editor_command.dart';
import 'text_commands.dart';

/// 批量命令：顺序执行，任一子命令改变文档则整体算作变更。
class BatchCommand extends EditorCommand {
  const BatchCommand(this.commands, {this.label = 'batch'});

  final List<EditorCommand> commands;

  @override
  final String label;

  @override
  CommandResult execute(CommandContext context) {
    CommandContext current = context;
    bool anyChanged = false;
    bool anyDocumentChanged = false;
    for (final EditorCommand command in commands) {
      final CommandResult result = command.execute(current);
      if (result.changed) {
        anyChanged = true;
        anyDocumentChanged = anyDocumentChanged || result.documentChanged;
      }
      current = CommandContext(
        document: result.document,
        selection: result.selection,
      );
    }
    return CommandResult(
      document: current.document,
      selection: current.selection,
      changed: anyChanged,
      documentChanged: anyDocumentChanged,
    );
  }
}

/// 粘贴块：替换选区后在光标块之后插入。
class PasteBlocksCommand extends EditorCommand {
  const PasteBlocksCommand(this.blocks);

  final List<BlockNode> blocks;

  @override
  String get label => 'pasteBlocks';

  @override
  CommandResult execute(CommandContext context) {
    if (blocks.isEmpty) {
      return CommandResult.unchanged(context);
    }
    CommandContext current = context;
    if (!context.selection.isCollapsed) {
      final CommandResult deleted = const DeleteSelectionCommand().execute(
        context,
      );
      current = CommandContext(
        document: deleted.document,
        selection: deleted.selection,
      );
    }
    final int index = (current.selection.caret.blockIndex + 1).clamp(
      0,
      current.document.blocks.length,
    );
    final List<BlockNode> next = <BlockNode>[
      ...current.document.blocks.items.sublist(0, index),
      ...blocks,
      ...current.document.blocks.items.sublist(index),
    ];
    return CommandResult(
      document: current.document.copyWith(blocks: PersistentBlockList(next)),
      selection: DocumentSelection.collapsed(DocumentPosition(index, 0)),
    );
  }
}
