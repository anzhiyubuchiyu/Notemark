import '../model/block_node.dart';
import '../model/document_position.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// 水平移动光标。
class MoveCaretCommand extends EditorCommand {
  const MoveCaretCommand(this.delta);

  final int delta;

  @override
  String get label => 'moveCaret';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final int length = CommandUtils.blockTextLength(block);
    int offset = context.selection.caret.offset + delta;

    int nextIndex = index;
    if (offset < 0) {
      if (index == 0) {
        offset = 0;
      } else {
        nextIndex = index - 1;
        offset = CommandUtils.blockTextLength(
          context.document.blockAt(nextIndex),
        );
      }
    } else if (offset > length) {
      if (index == context.document.blocks.length - 1) {
        offset = length;
      } else {
        nextIndex = index + 1;
        offset = 0;
      }
    }
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(DocumentPosition(nextIndex, offset)),
    );
  }
}

/// 垂直移动光标（保持列偏移）。
class MoveCaretVerticalCommand extends EditorCommand {
  const MoveCaretVerticalCommand(this.delta);

  final int delta;

  @override
  String get label => 'moveCaretVertical';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (context.selection.caret.blockIndex + delta).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = context.selection.caret.offset.clamp(
      0,
      CommandUtils.blockTextLength(context.document.blockAt(index)),
    );
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(DocumentPosition(index, offset)),
    );
  }
}

/// 移动到块首/块尾。
class MoveCaretToBlockBoundaryCommand extends EditorCommand {
  const MoveCaretToBlockBoundaryCommand({required this.toStart});

  final bool toStart;

  @override
  String get label => 'moveCaretToBlockBoundary';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final int offset = toStart
        ? 0
        : CommandUtils.blockTextLength(context.document.blockAt(index));
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(DocumentPosition(index, offset)),
    );
  }
}

/// 移动到文档首/尾。
class MoveCaretToDocumentBoundaryCommand extends EditorCommand {
  const MoveCaretToDocumentBoundaryCommand({required this.toStart});

  final bool toStart;

  @override
  String get label => 'moveCaretToDocumentBoundary';

  @override
  CommandResult execute(CommandContext context) {
    if (toStart) {
      return CommandResult.selectionOnly(
        context,
        DocumentSelection.collapsed(const DocumentPosition(0, 0)),
      );
    }
    final int last = context.document.blocks.length - 1;
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(
        DocumentPosition(
          last,
          CommandUtils.blockTextLength(context.document.blockAt(last)),
        ),
      ),
    );
  }
}

/// 按词移动。
class MoveCaretByWordCommand extends EditorCommand {
  const MoveCaretByWordCommand({required this.forward});

  final bool forward;

  @override
  String get label => 'moveCaretByWord';

  @override
  CommandResult execute(CommandContext context) {
    final int index = context.selection.caret.blockIndex.clamp(
      0,
      context.document.blocks.length - 1,
    );
    final String text = CommandUtils.inlineText(
      context.document.blockAt(index).inlines,
    );
    final int offset = context.selection.caret.offset.clamp(0, text.length);
    final RegExp word = RegExp(r'[\w\u4e00-\u9fff]');
    int target = offset;
    if (forward) {
      while (target < text.length && word.hasMatch(text[target])) {
        target++;
      }
      while (target < text.length && !word.hasMatch(text[target])) {
        target++;
      }
    } else {
      target = target > 0 ? target - 1 : 0;
      while (target > 0 && !word.hasMatch(text[target])) {
        target--;
      }
      while (target > 0 && word.hasMatch(text[target - 1])) {
        target--;
      }
    }
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(DocumentPosition(index, target)),
    );
  }
}

/// 全选。
class SelectAllCommand extends EditorCommand {
  const SelectAllCommand();

  @override
  String get label => 'selectAll';

  @override
  CommandResult execute(CommandContext context) {
    final int last = context.document.blocks.length - 1;
    return CommandResult.selectionOnly(
      context,
      DocumentSelection(
        const DocumentPosition(0, 0),
        DocumentPosition(
          last,
          CommandUtils.blockTextLength(context.document.blockAt(last)),
        ),
      ),
    );
  }
}

/// 扩展选区到指定位置。
class ExtendSelectionCommand extends EditorCommand {
  const ExtendSelectionCommand(this.extent);

  final DocumentPosition extent;

  @override
  String get label => 'extendSelection';

  @override
  CommandResult execute(CommandContext context) {
    return CommandResult.selectionOnly(
      context,
      DocumentSelection(context.selection.anchor, extent),
    );
  }
}

/// 折叠选区到起点或终点。
class CollapseSelectionCommand extends EditorCommand {
  const CollapseSelectionCommand({required this.toStart});

  final bool toStart;

  @override
  String get label => 'collapseSelection';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentPosition position = toStart
        ? context.selection.start
        : context.selection.end;
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(position),
    );
  }
}

/// 跳转到指定位置。
class MoveCaretToPositionCommand extends EditorCommand {
  const MoveCaretToPositionCommand(this.position);

  final DocumentPosition position;

  @override
  String get label => 'moveCaretToPosition';

  @override
  CommandResult execute(CommandContext context) {
    return CommandResult.selectionOnly(
      context,
      DocumentSelection.collapsed(position),
    );
  }
}
