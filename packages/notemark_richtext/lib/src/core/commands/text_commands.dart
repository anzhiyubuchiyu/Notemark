import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';
import 'block_commands.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// 在光标处插入文本；若存在选区则先删除选区。
class InsertTextCommand extends EditorCommand {
  const InsertTextCommand(
    this.text, {
    this.marks = const <InlineMark>{},
    this.link,
  });

  final String text;
  final Set<InlineMark> marks;
  final String? link;

  @override
  String get label => 'insertText';

  @override
  CommandResult execute(CommandContext context) {
    if (text.isEmpty) {
      return CommandResult.unchanged(context);
    }
    if (!context.selection.isCollapsed) {
      final CommandResult deleted = DeleteSelectionCommand().execute(context);
      return InsertTextCommand(text, marks: marks, link: link).execute(
        CommandContext(
          document: deleted.document,
          selection: deleted.selection,
        ),
      );
    }
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final int offset = context.selection.caret.offset.clamp(
      0,
      CommandUtils.blockTextLength(block),
    );

    if (block is TextBlockNode) {
      final List<InlineNode> inlines = InlineNodes.insert(
        block.inlines,
        offset,
        text,
        marks: marks,
        link: link,
      );
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          block.copyWith(inlines: inlines),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index, offset + text.length),
        ),
      );
    }
    if (block is CodeBlockNode) {
      final String code = block.code;
      final String next = code.replaceRange(offset, offset, text);
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          block.copyWith(code: next),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index, offset + text.length),
        ),
      );
    }
    final TextBlockNode inserted = TextBlockNode(
      id: BlockIds.next(),
      inlines: <InlineNode>[InlineNode(text: text, marks: marks, link: link)],
    );
    return CommandResult(
      document: context.document.copyWith(
        blocks: context.document.blocks.insert(index + 1, inserted),
      ),
      selection: DocumentSelection.collapsed(
        DocumentPosition(index + 1, text.length),
      ),
    );
  }
}

/// 替换块内指定区间（UI 输入差异的核心命令）。
class ReplaceRangeCommand extends EditorCommand {
  const ReplaceRangeCommand({
    required this.blockId,
    required this.start,
    required this.end,
    required this.text,
    this.marks = const <InlineMark>{},
    this.link,
  });

  final String blockId;
  final int start;
  final int end;
  final String text;
  final Set<InlineMark> marks;
  final String? link;

  @override
  String get label => 'replaceRange';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.document.indexOfBlockId(blockId);
    if (index < 0) {
      return CommandResult.unchanged(context);
    }
    final BlockNode block = context.document.blockAt(index);
    final int length = CommandUtils.blockTextLength(block);
    final int safeStart = start.clamp(0, length);
    final int safeEnd = end.clamp(safeStart, length);

    if (block is TextBlockNode) {
      final String removed = CommandUtils.inlineText(
        block.inlines,
      ).substring(safeStart, safeEnd);
      if (removed == text && marks.isEmpty && link == null) {
        return CommandResult.unchanged(context);
      }
      final List<InlineNode> inlines = InlineNodes.replaceRange(
        block.inlines,
        safeStart,
        safeEnd,
        text,
        marks: marks,
        link: link,
      );
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          block.copyWith(inlines: inlines),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index, safeStart + text.length),
        ),
      );
    }
    if (block is CodeBlockNode) {
      final String code = block.code;
      if (safeStart == safeEnd && text.isEmpty) {
        return CommandResult.unchanged(context);
      }
      final String next = code.replaceRange(safeStart, safeEnd, text);
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          block.copyWith(code: next),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index, safeStart + text.length),
        ),
      );
    }
    return CommandResult.unchanged(context);
  }
}

/// 删除选区。
class DeleteSelectionCommand extends EditorCommand {
  const DeleteSelectionCommand();

  @override
  String get label => 'deleteSelection';

  @override
  CommandResult execute(CommandContext context) {
    if (context.selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final DocumentPosition start = context.selection.start;
    final DocumentPosition end = context.selection.end;

    if (start.blockIndex == end.blockIndex) {
      final int index = start.blockIndex.clamp(
        0,
        context.document.blocks.length - 1,
      );
      final BlockNode block = context.document.blockAt(index);
      if (block is TextBlockNode) {
        final List<InlineNode> inlines = InlineNodes.deleteRange(
          block.inlines,
          start.offset,
          end.offset,
        );
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(inlines: inlines),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, start.offset),
          ),
        );
      }
      if (block is CodeBlockNode) {
        final String code = block.code;
        final String next = code.replaceRange(
          start.offset.clamp(0, code.length),
          end.offset.clamp(0, code.length),
          '',
        );
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(code: next),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, start.offset),
          ),
        );
      }
      return CommandResult.unchanged(context);
    }

    final BlockNode first = context.document.blockAt(start.blockIndex);
    final BlockNode last = context.document.blockAt(end.blockIndex);
    final List<BlockNode> blocks = context.document.blocks.items.toList();

    if (first is TextBlockNode && last is TextBlockNode) {
      final List<InlineNode> before = InlineNodes.splitAt(
        first.inlines,
        start.offset,
      ).before;
      final List<InlineNode> after = InlineNodes.splitAt(
        last.inlines,
        end.offset,
      ).after;
      final List<InlineNode> merged = InlineNodes.normalize(<InlineNode>[
        ...before,
        ...after,
      ]);
      final TextBlockNode replacement = first.copyWith(inlines: merged);
      final List<BlockNode> next = <BlockNode>[
        ...blocks.sublist(0, start.blockIndex),
        replacement,
        ...blocks.sublist(end.blockIndex + 1),
      ];
      return CommandResult(
        document: context.document.copyWith(blocks: PersistentBlockList(next)),
        selection: DocumentSelection.collapsed(
          DocumentPosition(start.blockIndex, start.offset),
        ),
      );
    }

    // 非文本块参与跨块删除：保留首块光标前的文本（若可），并移除整个区间。
    final List<InlineNode> before = first is TextBlockNode
        ? InlineNodes.splitAt(first.inlines, start.offset).before
        : const <InlineNode>[];
    final TextBlockNode replacement = TextBlockNode(
      id: first.id,
      inlines: before,
      attributes: first.attributes,
    );
    final List<BlockNode> next = <BlockNode>[
      ...blocks.sublist(0, start.blockIndex),
      replacement,
      ...blocks.sublist(end.blockIndex + 1),
    ];
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(next)),
      selection: DocumentSelection.collapsed(
        DocumentPosition(start.blockIndex, start.offset),
      ),
    );
  }
}

/// 退格删除。
class DeleteBackwardCommand extends EditorCommand {
  const DeleteBackwardCommand();

  @override
  String get label => 'deleteBackward';

  @override
  CommandResult execute(CommandContext context) {
    if (!context.selection.isCollapsed) {
      return DeleteSelectionCommand().execute(context);
    }
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = context.selection.caret.offset;
    final BlockNode block = context.document.blockAt(index);

    if (offset > 0) {
      final String text = block is CodeBlockNode
          ? block.code
          : CommandUtils.inlineText(block.inlines);
      final int remove = CommandUtils.previousGraphemeLength(text, offset);
      if (remove <= 0) {
        return CommandResult.unchanged(context);
      }
      if (block is TextBlockNode) {
        final List<InlineNode> inlines = InlineNodes.deleteRange(
          block.inlines,
          offset - remove,
          offset,
        );
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(inlines: inlines),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, offset - remove),
          ),
        );
      }
      if (block is CodeBlockNode) {
        final String code = block.code;
        final String next = code.replaceRange(
          (offset - remove).clamp(0, code.length),
          offset.clamp(0, code.length),
          '',
        );
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(code: next),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, offset - remove),
          ),
        );
      }
    }

    if (offset == 0) {
      // 行首退格先吃掉缩进，再考虑合并或降级：
      // 「Tab 等同于增加缩进」「Shift+Tab 等同于减少缩进」，退格在行首自然
      // 应该先抵消一次缩进。直接合并会把整行并到上一行，用户想收一级缩进时
      // 反而丢掉一个换行，这是最反直觉的一种结果。
      if (block.attributes.indent > 0) {
        return IndentCommand(-1, blockIndex: index).execute(context);
      }
      if (block is TextBlockNode && block.type != BlockType.paragraph) {
        // 行首退格把列表、待办、引用、标题等文本块还原为正文段落。
        return SetBlockTypeCommand(
          BlockType.paragraph,
          blockIndex: index,
        ).execute(context);
      }
    }

    if (index == 0) {
      return CommandResult.unchanged(context);
    }
    return _mergeWithPrevious(context, index);
  }

  CommandResult _mergeWithPrevious(CommandContext context, int index) {
    final BlockNode previous = context.document.blockAt(index - 1);
    final BlockNode current = context.document.blockAt(index);
    if (previous is TextBlockNode && current is TextBlockNode) {
      final int previousLength = CommandUtils.inlineText(
        previous.inlines,
      ).length;
      final TextBlockNode merged = previous.copyWith(
        inlines: InlineNodes.normalize(<InlineNode>[
          ...previous.inlines,
          ...current.inlines,
        ]),
      );
      final List<BlockNode> blocks = context.document.blocks.items.toList();
      blocks[index - 1] = merged;
      blocks.removeAt(index);
      return CommandResult(
        document: context.document.copyWith(
          blocks: PersistentBlockList(blocks),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index - 1, previousLength),
        ),
      );
    }
    if (previous is CodeBlockNode && current is CodeBlockNode) {
      final int previousLength = previous.code.length;
      final CodeBlockNode merged = previous.copyWith(
        code: previous.code + current.code,
      );
      final List<BlockNode> blocks = context.document.blocks.items.toList();
      blocks[index - 1] = merged;
      blocks.removeAt(index);
      return CommandResult(
        document: context.document.copyWith(
          blocks: PersistentBlockList(blocks),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index - 1, previousLength),
        ),
      );
    }
    if (current is TextBlockNode &&
        current.plainText.isEmpty &&
        (previous is TableBlockNode ||
            previous is ImageBlockNode ||
            previous is FileBlockNode ||
            previous is DividerBlockNode ||
            previous is CodeBlockNode)) {
      // 非文本块之间的空段落直接删除；焦点落在前一块的末尾或行首。
      final List<BlockNode> blocks = context.document.blocks.items.toList();
      blocks.removeAt(index);
      return CommandResult(
        document: context.document.copyWith(
          blocks: PersistentBlockList(blocks),
        ),
        selection: DocumentSelection.collapsed(
          DocumentPosition(
            index - 1,
            previous is CodeBlockNode ? previous.code.length : 0,
          ),
        ),
      );
    }
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(
        DocumentPosition(index - 1, CommandUtils.blockTextLength(previous)),
      ),
    );
  }
}

/// 向前删除。
class DeleteForwardCommand extends EditorCommand {
  const DeleteForwardCommand();

  @override
  String get label => 'deleteForward';

  @override
  CommandResult execute(CommandContext context) {
    if (!context.selection.isCollapsed) {
      return DeleteSelectionCommand().execute(context);
    }
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = context.selection.caret.offset;
    final BlockNode block = context.document.blockAt(index);
    final int length = CommandUtils.blockTextLength(block);

    if (offset < length) {
      final String text = block is CodeBlockNode
          ? block.code
          : CommandUtils.inlineText(block.inlines);
      final int remove = CommandUtils.nextGraphemeLength(text, offset);
      if (remove <= 0) {
        return CommandResult.unchanged(context);
      }
      if (block is TextBlockNode) {
        final List<InlineNode> inlines = InlineNodes.deleteRange(
          block.inlines,
          offset,
          offset + remove,
        );
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(inlines: inlines),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, offset),
          ),
        );
      }
      if (block is CodeBlockNode) {
        final String code = block.code;
        return CommandResult(
          document: context.document.replaceBlock(
            index,
            block.copyWith(
              code: code.replaceRange(
                offset,
                (offset + remove).clamp(0, code.length),
                '',
              ),
            ),
          ),
          selection: DocumentSelection.collapsed(
            DocumentPosition(index, offset),
          ),
        );
      }
    }

    if (index >= context.document.blocks.length - 1) {
      return CommandResult.unchanged(context);
    }
    final BlockNode next = context.document.blockAt(index + 1);
    if (block is TextBlockNode && next is TextBlockNode) {
      final TextBlockNode merged = block.copyWith(
        inlines: InlineNodes.normalize(<InlineNode>[
          ...block.inlines,
          ...next.inlines,
        ]),
      );
      final List<BlockNode> blocks = context.document.blocks.items.toList();
      blocks[index] = merged;
      blocks.removeAt(index + 1);
      return CommandResult(
        document: context.document.copyWith(
          blocks: PersistentBlockList(blocks),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition(index, offset)),
      );
    }
    if (block is CodeBlockNode && next is CodeBlockNode) {
      final CodeBlockNode merged = block.copyWith(code: block.code + next.code);
      final List<BlockNode> blocks = context.document.blocks.items.toList();
      blocks[index] = merged;
      blocks.removeAt(index + 1);
      return CommandResult(
        document: context.document.copyWith(
          blocks: PersistentBlockList(blocks),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition(index, offset)),
      );
    }
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(DocumentPosition(index + 1, 0)),
    );
  }
}

/// 回车：分割块或插入换行。
class EnterCommand extends EditorCommand {
  const EnterCommand();

  @override
  String get label => 'enter';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final int offset = context.selection.caret.offset.clamp(
      0,
      CommandUtils.blockTextLength(block),
    );

    if (block is CodeBlockNode) {
      return InsertTextCommand('\n').execute(context);
    }
    if (block is! TextBlockNode) {
      final TextBlockNode paragraph = TextBlockNode(id: BlockIds.next());
      return CommandResult(
        document: context.document.copyWith(
          blocks: context.document.blocks.insert(index + 1, paragraph),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition(index + 1, 0)),
      );
    }

    // 空列表项上回车退出列表：本块转为同层正文，光标留在本块。
    if (block.type.isList &&
        block.plainText.isEmpty &&
        block.attributes.indent == 0) {
      return SetBlockTypeCommand(
        BlockType.paragraph,
        blockIndex: index,
      ).execute(context);
    }

    final InlineSplit split = InlineNodes.splitAt(block.inlines, offset);
    final BlockType nextType = switch (block.type) {
      BlockType.heading1 ||
      BlockType.heading2 ||
      BlockType.heading3 => BlockType.paragraph,
      BlockType.bulletedList => BlockType.bulletedList,
      BlockType.numberedList => BlockType.numberedList,
      BlockType.todoList => BlockType.todoList,
      _ => BlockType.paragraph,
    };
    final BlockAttributes nextAttributes = nextType.isList
        ? block.attributes.copyWith(
            indent: block.attributes.indent,
            checked: false,
          )
        : const BlockAttributes();
    final TextBlockNode current = block.copyWith(inlines: split.before);
    final TextBlockNode inserted = TextBlockNode(
      id: BlockIds.next(),
      type: nextType,
      inlines: split.after,
      attributes: nextAttributes,
    );
    final List<BlockNode> blocks = context.document.blocks.items.toList();
    blocks[index] = current;
    blocks.insert(index + 1, inserted);
    return CommandResult(
      document: context.document.copyWith(blocks: PersistentBlockList(blocks)),
      selection: DocumentSelection.collapsed(DocumentPosition(index + 1, 0)),
    );
  }
}

/// 按词向左删除（Ctrl+Backspace）。
class DeleteWordBackwardCommand extends EditorCommand {
  const DeleteWordBackwardCommand();

  @override
  String get label => 'deleteWordBackward';

  @override
  CommandResult execute(CommandContext context) {
    if (!context.selection.isCollapsed) {
      return const DeleteSelectionCommand().execute(context);
    }
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = context.selection.caret.offset;
    final BlockNode block = context.document.blockAt(index);
    final String text = block is CodeBlockNode
        ? block.code
        : CommandUtils.inlineText(block.inlines);
    if (offset <= 0 || text.isEmpty) {
      return CommandResult.unchanged(context);
    }
    final int start = _previousWordStart(text, offset.clamp(0, text.length));
    if (start == offset) {
      return CommandResult.unchanged(context);
    }
    return _deleteRange(context, index, block, start, offset);
  }
}

/// 按词向右删除（Ctrl+Delete）。
class DeleteWordForwardCommand extends EditorCommand {
  const DeleteWordForwardCommand();

  @override
  String get label => 'deleteWordForward';

  @override
  CommandResult execute(CommandContext context) {
    if (!context.selection.isCollapsed) {
      return const DeleteSelectionCommand().execute(context);
    }
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = context.selection.caret.offset;
    final BlockNode block = context.document.blockAt(index);
    final String text = block is CodeBlockNode
        ? block.code
        : CommandUtils.inlineText(block.inlines);
    final int safeOffset = offset.clamp(0, text.length);
    if (safeOffset >= text.length || text.isEmpty) {
      return CommandResult.unchanged(context);
    }
    final int end = _nextWordEnd(text, safeOffset);
    if (end == safeOffset) {
      return CommandResult.unchanged(context);
    }
    return _deleteRange(context, index, block, safeOffset, end);
  }
}

CommandResult _deleteRange(
  CommandContext context,
  int index,
  BlockNode block,
  int start,
  int end,
) {
  if (block is TextBlockNode) {
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(
          inlines: InlineNodes.deleteRange(block.inlines, start, end),
        ),
      ),
      selection: DocumentSelection.collapsed(DocumentPosition(index, start)),
    );
  }
  if (block is CodeBlockNode) {
    final String code = block.code;
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(
          code: code.replaceRange(start, end.clamp(start, code.length), ''),
        ),
      ),
      selection: DocumentSelection.collapsed(DocumentPosition(index, start)),
    );
  }
  return CommandResult.unchanged(context);
}

int _previousWordStart(String text, int offset) {
  int cursor = offset;
  while (cursor > 0 && _isWordBoundary(text[cursor - 1])) {
    cursor--;
  }
  while (cursor > 0 && !_isWordBoundary(text[cursor - 1])) {
    cursor--;
  }
  return cursor;
}

int _nextWordEnd(String text, int offset) {
  int cursor = offset;
  while (cursor < text.length && _isWordBoundary(text[cursor])) {
    cursor++;
  }
  while (cursor < text.length && !_isWordBoundary(text[cursor])) {
    cursor++;
  }
  return cursor;
}

bool _isWordBoundary(String char) =>
    RegExp(r'\s').hasMatch(char) || '，。！？；：、,.!?;:()[]{}<>"\'`'.contains(char);
