import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// 在指定位置插入一组块。
class InsertBlocksCommand extends EditorCommand {
  const InsertBlocksCommand({required this.index, required this.blocks});

  final int index;
  final List<BlockNode> blocks;

  @override
  String get label => 'insertBlocks';

  @override
  CommandResult execute(CommandContext context) {
    if (blocks.isEmpty) {
      return CommandResult.unchanged(context);
    }
    final int safeIndex = index.clamp(0, context.document.blocks.length);
    final RichTextDocument document = context.document.copyWith(
      blocks: context.document.blocks.insertAll(safeIndex, blocks),
    );
    return CommandResult(
      document: document,
      selection: DocumentSelection.collapsed(DocumentPosition(safeIndex, 0)),
    );
  }
}

/// 移动单个块。
class MoveBlockCommand extends EditorCommand {
  const MoveBlockCommand({required this.from, required this.to});

  final int from;
  final int to;

  @override
  String get label => 'moveBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int count = context.document.blocks.length;
    if (from < 0 || from >= count || to < 0 || to >= count || from == to) {
      return CommandResult.unchanged(context);
    }
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    final BlockNode block = blocks.removeAt(from);
    blocks.insert(to, block);
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(to, 0)),
    );
  }
}

/// 设置块类型。
class SetBlockTypeCommand extends EditorCommand {
  const SetBlockTypeCommand(this.type, {this.blockIndex, this.language});

  final BlockType type;
  final int? blockIndex;
  final String? language;

  @override
  String get label => 'setBlockType';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final int caretOffset = context.selection.caret.offset;

    BlockNode replacement;
    if (type.isCodeLike) {
      replacement = CodeBlockNode(
        id: block.id,
        type: type,
        code: block is CodeBlockNode ? block.code : block.plainText,
        language: language ?? (block is CodeBlockNode ? block.language : null),
        attributes: block.attributes,
      );
    } else if (type == BlockType.divider) {
      replacement = DividerBlockNode(
        id: block.id,
        attributes: block.attributes,
      );
    } else if (type == BlockType.table) {
      replacement = TableBlockNode(id: block.id, attributes: block.attributes);
    } else if (type.isTextual) {
      final List<InlineNode> inlines = block is CodeBlockNode
          ? (block.code.isEmpty
                ? const <InlineNode>[]
                : <InlineNode>[InlineNode(text: block.code)])
          : block.inlines;
      replacement = TextBlockNode(
        id: block.id,
        type: type,
        inlines: inlines,
        attributes: block.attributes.copyWith(checked: false),
      );
    } else {
      return CommandResult.unchanged(context);
    }

    final DividerBlockNode? _ = replacement is DividerBlockNode
        ? replacement
        : null;
    final RichTextDocument document = context.document.replaceBlock(
      index,
      replacement,
    );
    return CommandResult(
      document: document,
      selection: DocumentSelection.collapsed(
        DocumentPosition(
          index,
          caretOffset.clamp(0, CommandUtils.blockTextLength(replacement)),
        ),
      ),
    );
  }
}

/// 设置对齐。
class SetAlignmentCommand extends EditorCommand {
  const SetAlignmentCommand(this.alignment, {this.blockIndex});

  final BlockAlignment alignment;
  final int? blockIndex;

  @override
  String get label => 'setAlignment';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final BlockNode replacement = block.withAttributes(
      block.attributes.copyWith(alignment: alignment),
    );
    return CommandResult(
      document: context.document.replaceBlock(index, replacement),
      selection: context.selection,
    );
  }
}

/// 调整缩进。
class IndentCommand extends EditorCommand {
  const IndentCommand(this.delta, {this.blockIndex});

  final int delta;
  final int? blockIndex;

  @override
  String get label => 'indent';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final int nextIndent = (block.attributes.indent + delta).clamp(0, 8);
    if (nextIndent == block.attributes.indent) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.withAttributes(block.attributes.copyWith(indent: nextIndent)),
      ),
      selection: context.selection,
    );
  }
}

/// 列表切换（再次执行同类型则回到段落）。
class ListCommand extends EditorCommand {
  const ListCommand(this.type, {this.blockIndex});

  final BlockType type;
  final int? blockIndex;

  @override
  String get label => 'list';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final BlockType target = block.type == type ? BlockType.paragraph : type;
    return SetBlockTypeCommand(target, blockIndex: index).execute(context);
  }
}

/// 引用切换。
class ToggleQuoteCommand extends EditorCommand {
  const ToggleQuoteCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'toggleQuote';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockType target =
        context.document.blockAt(index).type == BlockType.quote
        ? BlockType.paragraph
        : BlockType.quote;
    return SetBlockTypeCommand(target, blockIndex: index).execute(context);
  }
}

/// 待办切换。
class ToggleTodoCommand extends EditorCommand {
  const ToggleTodoCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'toggleTodo';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    if (block.type == BlockType.todoList) {
      return SetBlockTypeCommand(
        BlockType.paragraph,
        blockIndex: index,
      ).execute(context);
    }
    final CommandResult result = SetBlockTypeCommand(
      BlockType.todoList,
      blockIndex: index,
    ).execute(context);
    return result;
  }
}

/// 设置待办勾选状态。
class SetTodoCheckedCommand extends EditorCommand {
  const SetTodoCheckedCommand({required this.checked, this.blockIndex});

  final bool checked;
  final int? blockIndex;

  @override
  String get label => 'setTodoChecked';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    if (block.type != BlockType.todoList) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.withAttributes(block.attributes.copyWith(checked: checked)),
      ),
      selection: context.selection,
    );
  }
}

/// 删除块（文档至少保留一个块）。
class DeleteBlockCommand extends EditorCommand {
  const DeleteBlockCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'deleteBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    if (context.document.blocks.length <= 1) {
      // 文档至少要留一个块：删掉唯一块时换成空段落，否则「删除图片」这类
      // 只有一个块的文档点击后静默无反应。
      final BlockNode only = context.document.blockAt(0);
      if (only is TextBlockNode &&
          only.type == BlockType.paragraph &&
          only.inlines.isEmpty) {
        return CommandResult.unchanged(context);
      }
      return CommandResult(
        document: context.document.replaceBlock(
          0,
          TextBlockNode(id: BlockIds.next()),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition.zero),
      );
    }
    final int nextIndex = index == 0 ? 0 : index - 1;
    return CommandResult(
      document: context.document.copyWith(
        blocks: context.document.blocks.removeAt(index),
      ),
      selection: DocumentSelection.collapsed(DocumentPosition(nextIndex, 0)),
    );
  }
}

/// 设置或切换提示框变体；目标块不是提示框时先转为提示框。
class SetCalloutVariantCommand extends EditorCommand {
  const SetCalloutVariantCommand(this.variant, {this.blockIndex});

  final String variant;
  final int? blockIndex;

  @override
  String get label => 'setCalloutVariant';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    if (block is! TextBlockNode) {
      return CommandResult.unchanged(context);
    }
    final String normalized = variant.trim().toLowerCase();
    if (normalized.isEmpty) {
      return CommandResult.unchanged(context);
    }
    final BlockAttributes attributes = block.attributes.copyWith(
      calloutVariant: normalized,
    );
    final TextBlockNode next = block.type == BlockType.callout
        ? block.copyWith(attributes: attributes)
        : block.copyWith(type: BlockType.callout, attributes: attributes);
    return CommandResult(
      document: context.document.replaceBlock(index, next),
      selection: context.selection,
    );
  }
}

/// 设置代码块语言；空字符串表示清除语言。
class SetCodeLanguageCommand extends EditorCommand {
  const SetCodeLanguageCommand(this.language, {this.blockId});

  final String? language;
  final String? blockId;

  @override
  String get label => 'setCodeLanguage';

  @override
  CommandResult execute(CommandContext context) {
    final int index = blockId == null
        ? context.selection.caret.blockIndex.clamp(
            0,
            context.document.blocks.length - 1,
          )
        : context.document.indexOfBlockId(blockId!);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! CodeBlockNode) {
      return CommandResult.unchanged(context);
    }
    final String? normalized = language?.trim();
    final String? next = normalized == null || normalized.isEmpty
        ? null
        : normalized;
    if (block.language == next) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(language: next, clearLanguage: next == null),
      ),
      selection: context.selection,
    );
  }
}

/// 代码块整体缩进：正数增加两个空格，负数移除两个空格。
class IndentCodeBlockCommand extends EditorCommand {
  const IndentCodeBlockCommand(this.delta, {this.blockId});

  final int delta;
  final String? blockId;

  @override
  String get label => 'indentCodeBlock';

  @override
  CommandResult execute(CommandContext context) {
    final int index = blockId == null
        ? context.selection.caret.blockIndex.clamp(
            0,
            context.document.blocks.length - 1,
          )
        : context.document.indexOfBlockId(blockId!);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block is! CodeBlockNode || delta == 0) {
      return CommandResult.unchanged(context);
    }
    final List<String> lines = block.code.split('\n');
    final List<String> next = <String>[
      for (final String line in lines)
        if (delta > 0)
          line.isEmpty ? line : '  $line'
        else if (line.startsWith('  '))
          line.substring(2)
        else if (line.startsWith(' '))
          line.substring(1)
        else
          line,
    ];
    final String code = next.join('\n');
    if (code == block.code) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(code: code),
      ),
      selection: context.selection,
    );
  }
}

/// 原位更新块的排版或交互状态，纳入同一撤销历史。
class SetBlockAttributesCommand extends EditorCommand {
  const SetBlockAttributesCommand(this.attributes, {this.blockId});
  final BlockAttributes attributes;
  final String? blockId;
  @override
  String get label => 'setBlockAttributes';
  @override
  CommandResult execute(CommandContext context) {
    final int index = blockId == null
        ? context.selection.caret.blockIndex
        : context.document.indexOfBlockId(blockId!);
    if (index < 0 || index >= context.document.blocks.length) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    if (block.attributes == attributes) return CommandResult.unchanged(context);
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.withAttributes(attributes),
      ),
      selection: context.selection,
    );
  }
}
