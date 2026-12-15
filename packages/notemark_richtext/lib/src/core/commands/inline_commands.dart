import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/rich_text_document.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// 切换 mark（未指定 add 时按“全部已存在则移除”处理）。
class ToggleMarkCommand extends EditorCommand {
  const ToggleMarkCommand(this.mark, {this.add, this.blockIndex});

  final InlineMark mark;
  final bool? add;
  final int? blockIndex;

  @override
  String get label => 'toggleMark';

  @override
  CommandResult execute(CommandContext context) {
    final DocumentSelection selection = context.selection;
    if (selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final DocumentSelection normalized = selection.normalized();
    final bool shouldAdd =
        add ?? !_allMarked(context.document, normalized, mark);
    final RichTextDocument document = _applyAcrossBlocks(
      context.document,
      normalized,
      (BlockNode block, int start, int end) {
        if (block is! TextBlockNode) {
          return block;
        }
        return block.copyWith(
          inlines: InlineNodes.applyMark(
            block.inlines,
            start,
            end,
            mark,
            add: shouldAdd,
          ),
        );
      },
    );
    return CommandResult(document: document, selection: selection);
  }

  bool _allMarked(
    RichTextDocument document,
    DocumentSelection selection,
    InlineMark mark,
  ) {
    for (
      int index = selection.start.blockIndex;
      index <= selection.end.blockIndex;
      index++
    ) {
      final BlockNode block = document.blockAt(index);
      if (block is! TextBlockNode) {
        continue;
      }
      final int from = index == selection.start.blockIndex
          ? selection.start.offset
          : 0;
      final int to = index == selection.end.blockIndex
          ? selection.end.offset
          : InlineNodes.length(block.inlines);
      for (final InlineNode node in InlineNodes.slice(
        block.inlines,
        from,
        to,
      )) {
        if (!node.marks.contains(mark)) {
          return false;
        }
      }
    }
    return true;
  }
}

/// 清除选区内的全部样式。
class ClearStyleCommand extends EditorCommand {
  const ClearStyleCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'clearStyle';

  @override
  CommandResult execute(CommandContext context) {
    if (context.selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final DocumentSelection selection = context.selection.normalized();
    final RichTextDocument document = _applyAcrossBlocks(
      context.document,
      selection,
      (BlockNode block, int start, int end) {
        if (block is! TextBlockNode) {
          return block;
        }
        final List<InlineNode> inlines = InlineNodes.normalize(<InlineNode>[
          for (final InlineNode node in InlineNodes.slice(
            block.inlines,
            0,
            start,
          ))
            node,
          for (final InlineNode node in InlineNodes.slice(
            block.inlines,
            start,
            end,
          ))
            InlineNode(text: node.text, formula: node.formula),
          for (final InlineNode node in InlineNodes.slice(
            block.inlines,
            end,
            CommandUtils.blockTextLength(block),
          ))
            node,
        ]);
        return block.copyWith(inlines: inlines);
      },
    );
    return CommandResult(document: document, selection: context.selection);
  }
}

/// 设置链接（url 为空表示移除链接）。
class SetLinkCommand extends EditorCommand {
  const SetLinkCommand(this.url, {this.blockIndex});

  final String? url;
  final int? blockIndex;

  @override
  String get label => 'setLink';

  @override
  CommandResult execute(CommandContext context) {
    if (context.selection.isCollapsed) {
      return CommandResult.unchanged(context);
    }
    final DocumentSelection selection = context.selection.normalized();
    final String? url = this.url?.trim();
    final RichTextDocument document = _applyAcrossBlocks(
      context.document,
      selection,
      (BlockNode block, int start, int end) {
        if (block is! TextBlockNode) {
          return block;
        }
        return block.copyWith(
          inlines: InlineNodes.applyLink(
            block.inlines,
            start,
            end,
            url == null || url.isEmpty ? null : url,
          ),
        );
      },
    );
    return CommandResult(document: document, selection: context.selection);
  }
}

/// 自动把文本中的 URL 标记为链接。
class AutoLinkUrlsCommand extends EditorCommand {
  const AutoLinkUrlsCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'autoLinkUrls';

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
    final String text = CommandUtils.inlineText(block.inlines);
    final RegExp urlPattern = RegExp(r'https?://[^\s]+');
    final List<InlineNode> original = block.inlines;
    List<InlineNode> inlines = block.inlines;
    for (final RegExpMatch match in urlPattern.allMatches(text)) {
      inlines = InlineNodes.applyLink(
        inlines,
        match.start,
        match.end,
        match.group(0),
      );
    }
    if (_sameInlines(original, inlines)) {
      return CommandResult.unchanged(context);
    }
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(inlines: inlines),
      ),
      selection: context.selection,
    );
  }

  bool _sameInlines(List<InlineNode> a, List<InlineNode> b) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }
}

/// 选区内联颜色；折叠光标时设置当前块的默认文字色 / 背景色。
class SetTextColorCommand extends EditorCommand {
  const SetTextColorCommand({
    this.color,
    this.background = false,
    this.blockIndex,
  });

  final int? color;
  final bool background;
  final int? blockIndex;

  @override
  String get label => 'setTextColor';

  @override
  CommandResult execute(CommandContext context) {
    if (!context.selection.isCollapsed) {
      final RichTextDocument document = _applyAcrossBlocks(
        context.document,
        context.selection.normalized(),
        (BlockNode block, int start, int end) {
          if (block is! TextBlockNode) return block;
          final InlineMark mark = background
              ? InlineMark.backgroundColor
              : InlineMark.textColor;
          final List<InlineNode> middle = <InlineNode>[
            for (final InlineNode node in InlineNodes.slice(
              block.inlines,
              start,
              end,
            ))
              node.copyWith(
                marks: <InlineMark>{
                  ...node.marks.where((InlineMark item) => item != mark),
                  if (color != null) mark,
                },
                textColor: background ? null : color,
                clearTextColor: !background && color == null,
                backgroundColor: background ? color : null,
                clearBackgroundColor: background && color == null,
              ),
          ];
          return block.copyWith(
            inlines: InlineNodes.normalize(<InlineNode>[
              ...InlineNodes.slice(block.inlines, 0, start),
              ...middle,
              ...InlineNodes.slice(
                block.inlines,
                end,
                InlineNodes.length(block.inlines),
              ),
            ]),
          );
        },
      );
      return CommandResult(document: document, selection: context.selection);
    }
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    final BlockAttributes attributes = background
        ? block.attributes.copyWith(
            backgroundColor: color,
            clearBackgroundColor: color == null,
          )
        : block.attributes.copyWith(
            textColor: color,
            clearTextColor: color == null,
          );
    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.withAttributes(attributes),
      ),
      selection: context.selection,
    );
  }
}

RichTextDocument _applyAcrossBlocks(
  RichTextDocument document,
  DocumentSelection selection,
  BlockNode Function(BlockNode block, int start, int end) transform,
) {
  final List<BlockNode> blocks = document.blocks.items.toList();
  for (
    int index = selection.start.blockIndex;
    index <= selection.end.blockIndex;
    index++
  ) {
    final BlockNode block = blocks[index];
    final int length = CommandUtils.blockTextLength(block);
    final int from = index == selection.start.blockIndex
        ? selection.start.offset
        : 0;
    final int to = index == selection.end.blockIndex
        ? selection.end.offset
        : length;
    blocks[index] = transform(
      block,
      from.clamp(0, length),
      to.clamp(0, length),
    );
  }
  return document.copyWith(blocks: PersistentBlockList(blocks));
}
