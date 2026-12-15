import '../model/block_node.dart';
import '../model/block_type.dart';
import '../model/document_position.dart';
import '../model/inline_node.dart';
import '../model/table_model.dart';
import 'command_utils.dart';
import 'editor_command.dart';

/// Markdown 快捷输入：`# `、`- `、`1. `、`> `、``` ``` ``` 等前缀转换为块类型。
class ApplyMarkdownShortcutCommand extends EditorCommand {
  const ApplyMarkdownShortcutCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'applyMarkdownShortcut';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    if (block is! TextBlockNode ||
        (block.type != BlockType.paragraph && !block.type.isList)) {
      return CommandResult.unchanged(context);
    }
    final String text = CommandUtils.inlineText(block.inlines);
    final int caret = context.selection.caret.offset.clamp(0, text.length);
    final _Shortcut? shortcut = _match(text, caret);
    if (shortcut == null) {
      return CommandResult.unchanged(context);
    }

    if (shortcut.divider) {
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          DividerBlockNode(id: block.id, attributes: block.attributes),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition(index, 0)),
      );
    }

    if (shortcut.table) {
      return CommandResult(
        document: context.document.replaceBlock(
          index,
          TableBlockNode(
            id: block.id,
            attributes: block.attributes,
            table: TableModel.empty(rowCount: 2, columnCount: 2),
          ),
        ),
        selection: DocumentSelection.collapsed(DocumentPosition(index, 0)),
      );
    }

    if (shortcut.type.isCodeLike) {
      final String remaining = text.substring(shortcut.prefixLength);
      final BlockNode code = CodeBlockNode(
        id: block.id,
        type: shortcut.type,
        code: remaining,
        language: shortcut.language,
        attributes: block.attributes,
      );
      return CommandResult(
        document: context.document.replaceBlock(index, code),
        selection: DocumentSelection.collapsed(
          DocumentPosition(index, remaining.length),
        ),
      );
    }

    final List<InlineNode> remaining = InlineNodes.slice(
      block.inlines,
      shortcut.prefixLength,
      text.length,
    );
    final BlockAttributes attributes = block.attributes.copyWith(
      checked: shortcut.checked,
      calloutVariant: shortcut.variant ?? block.attributes.calloutVariant,
    );
    final TextBlockNode next = block.copyWith(
      type: shortcut.type,
      inlines: remaining,
      attributes: attributes,
    );
    return CommandResult(
      document: context.document.replaceBlock(index, next),
      selection: DocumentSelection.collapsed(
        DocumentPosition(
          index,
          (caret - shortcut.prefixLength).clamp(0, remainingLength(remaining)),
        ),
      ),
    );
  }

  int remainingLength(List<InlineNode> inlines) => InlineNodes.length(inlines);

  _Shortcut? _match(String text, int caret) {
    if (caret < 1) {
      return null;
    }
    final RegExp callout = RegExp(
      r'^>\s*\[!(info|note|tip|warning|caution|danger|success)\]\s?',
      caseSensitive: false,
    );
    final RegExpMatch? calloutMatch = callout.firstMatch(text);
    if (calloutMatch != null && caret >= calloutMatch.end) {
      return _Shortcut(
        prefixLength: calloutMatch.end,
        type: BlockType.callout,
        variant: calloutMatch.group(1)!.toLowerCase(),
      );
    }
    for (final (String prefix, BlockType type) in <(String, BlockType)>[
      ('### ', BlockType.heading3),
      ('## ', BlockType.heading2),
      ('# ', BlockType.heading1),
    ]) {
      if (text.startsWith(prefix) && caret >= prefix.length) {
        return _Shortcut(prefixLength: prefix.length, type: type);
      }
    }
    for (final (String prefix, bool checked) in <(String, bool)>[
      ('- [x] ', true),
      ('- [X] ', true),
      ('- [ ] ', false),
      ('[x] ', true),
      ('[X] ', true),
      ('[ ] ', false),
    ]) {
      if (text.startsWith(prefix) && caret >= prefix.length) {
        return _Shortcut(
          prefixLength: prefix.length,
          type: BlockType.todoList,
          checked: checked,
        );
      }
    }
    final RegExp numbered = RegExp(r'^\d+[.)]\s');
    final RegExpMatch? numberedMatch = numbered.firstMatch(text);
    if (numberedMatch != null && caret >= numberedMatch.end) {
      return _Shortcut(
        prefixLength: numberedMatch.end,
        type: BlockType.numberedList,
      );
    }
    for (final String prefix in <String>['- ', '* ', '+ ']) {
      if (text.startsWith(prefix) && caret >= prefix.length) {
        return _Shortcut(
          prefixLength: prefix.length,
          type: BlockType.bulletedList,
        );
      }
    }
    if (text.startsWith('> ') && caret >= 2) {
      return const _Shortcut(prefixLength: 2, type: BlockType.quote);
    }
    if (text.startsWith('---') && text.length == 3) {
      return const _Shortcut(
        prefixLength: 3,
        type: BlockType.divider,
        divider: true,
      );
    }
    if (text.trim() == '|' && caret >= 2) {
      return const _Shortcut(
        prefixLength: 2,
        type: BlockType.table,
        table: true,
      );
    }
    if (text.startsWith(r'$$') && caret >= 2) {
      return _Shortcut(
        prefixLength: 2,
        type: BlockType.formula,
        language: null,
      );
    }
    if (text.startsWith('```') && caret >= 3) {
      final String rest = text.substring(3).trim();
      final String? language = rest.isEmpty
          ? null
          : rest.split(RegExp(r'\s')).first;
      return _Shortcut(
        prefixLength: 3,
        type: language == 'mermaid' ? BlockType.mermaid : BlockType.codeBlock,
        language: language,
      );
    }
    return null;
  }
}

class _Shortcut {
  const _Shortcut({
    required this.prefixLength,
    required this.type,
    this.variant,
    this.checked = false,
    this.language,
    this.divider = false,
    this.table = false,
  });

  final int prefixLength;
  final BlockType type;
  final String? variant;
  final bool checked;
  final String? language;
  final bool divider;
  final bool table;
}

/// 内联 Markdown 快捷输入：闭合定界符出现时，删除定界符并应用对应样式。
///
/// 只处理文本块；光标必须位于闭合定界符之后。转义定界符（`\*`）不触发。
class ApplyInlineMarkdownShortcutCommand extends EditorCommand {
  const ApplyInlineMarkdownShortcutCommand({this.blockIndex});

  final int? blockIndex;

  @override
  String get label => 'applyInlineMarkdownShortcut';

  @override
  CommandResult execute(CommandContext context) {
    final int index = (blockIndex ?? context.selection.caret.blockIndex).clamp(
      0,
      context.document.blocks.length - 1,
    );
    final BlockNode block = context.document.blockAt(index);
    if (block is! TextBlockNode || !block.type.isTextual) {
      return CommandResult.unchanged(context);
    }
    final String text = CommandUtils.inlineText(block.inlines);
    final int caret = context.selection.caret.offset.clamp(0, text.length);
    final _InlineShortcut? shortcut = _match(text, caret, block.inlines);
    if (shortcut == null) {
      return CommandResult.unchanged(context);
    }

    List<InlineNode> inlines = block.inlines;
    if (shortcut.mark != null) {
      inlines = InlineNodes.applyMark(
        inlines,
        shortcut.innerStart,
        shortcut.innerEnd,
        shortcut.mark!,
        add: true,
      );
    } else if (shortcut.link != null) {
      inlines = InlineNodes.applyLink(
        inlines,
        shortcut.innerStart,
        shortcut.innerEnd,
        shortcut.link,
      );
    } else if (shortcut.formula) {
      inlines = InlineNodes.applyFormula(
        inlines,
        shortcut.innerStart,
        shortcut.innerEnd,
        value: true,
      );
    }
    // 先删闭合定界符，再删开始定界符，内容区间不受影响。
    inlines = InlineNodes.deleteRange(inlines, shortcut.innerEnd, shortcut.end);
    inlines = InlineNodes.deleteRange(
      inlines,
      shortcut.start,
      shortcut.innerStart,
    );

    return CommandResult(
      document: context.document.replaceBlock(
        index,
        block.copyWith(inlines: inlines),
      ),
      selection: DocumentSelection.collapsed(
        DocumentPosition(index, shortcut.caret),
      ),
    );
  }

  _InlineShortcut? _match(String text, int caret, List<InlineNode> inlines) {
    if (caret < 1) {
      return null;
    }
    final String prefix = text.substring(0, caret);

    // 链接：[文字](url)
    if (prefix.endsWith(')')) {
      final int closeBracket = prefix.lastIndexOf('](');
      if (closeBracket > 0) {
        final int openBracket = prefix.lastIndexOf('[', closeBracket - 1);
        if (openBracket >= 0 && !_isEscaped(prefix, openBracket)) {
          final String label = prefix.substring(openBracket + 1, closeBracket);
          final String url = prefix.substring(
            closeBracket + 2,
            prefix.length - 1,
          );
          if (label.trim().isNotEmpty && url.trim().isNotEmpty) {
            return _InlineShortcut(
              start: openBracket,
              innerStart: openBracket + 1,
              innerEnd: closeBracket,
              end: prefix.length,
              link: url,
              // 光标落在被标记的标签文字之后：用户刚敲完闭合 }, 继续输入要接在标签后面。
              caret: openBracket + (closeBracket - openBracket - 1),
            );
          }
        }
      }
    }

    // 行内代码：`code`
    if (prefix.endsWith('`') &&
        (prefix.length < 2 || prefix[prefix.length - 2] != '`')) {
      final int open = _findOpening(prefix, '`', prefix.length - 1);
      if (open >= 0) {
        return _paired(prefix, open, 1, 1, InlineMark.code);
      }
    }

    // 粗体：**text**
    if (prefix.endsWith('**')) {
      final int open = _findOpening(prefix, '**', prefix.length - 2);
      if (open >= 0) {
        return _paired(prefix, open, 2, 2, InlineMark.bold);
      }
    }

    // 删除线：~~text~~
    if (prefix.endsWith('~~')) {
      final int open = _findOpening(prefix, '~~', prefix.length - 2);
      if (open >= 0) {
        return _paired(prefix, open, 2, 2, InlineMark.strikethrough);
      }
    }

    // 高亮：==text==
    if (prefix.endsWith('==')) {
      final int open = _findOpening(prefix, '==', prefix.length - 2);
      if (open >= 0) {
        return _paired(prefix, open, 2, 2, InlineMark.highlight);
      }
    }

    // 下划线：<u>text</u>
    if (prefix.endsWith('</u>')) {
      final int innerEnd = prefix.length - 4;
      final int open = _findOpening(prefix, '<u>', innerEnd);
      if (open >= 0) {
        return _paired(prefix, open, 3, 4, InlineMark.underline);
      }
    }

    // 行内公式：$text$
    if (prefix.endsWith(r'$') &&
        (prefix.length < 2 || prefix[prefix.length - 2] != r'$')) {
      final int open = _findOpening(prefix, r'$', prefix.length - 1);
      if (open >= 0 && prefix.length - 1 > open + 1) {
        return _InlineShortcut(
          start: open,
          innerStart: open + 1,
          innerEnd: prefix.length - 1,
          end: prefix.length,
          formula: true,
          // 光标落在公式内容之后。
          caret: prefix.length - 2,
        );
      }
    }

    // 斜体：*text*（必须晚于 ** 判定）
    if (prefix.endsWith('*') &&
        (prefix.length < 2 || prefix[prefix.length - 2] != '*')) {
      final int open = _findSingleOpening(prefix, '*', prefix.length - 1);
      if (open >= 0) {
        return _paired(prefix, open, 1, 1, InlineMark.italic);
      }
    }

    // 斜体：_text_（不在词内触发）
    if (prefix.endsWith('_') &&
        (prefix.length < 2 || prefix[prefix.length - 2] != '_')) {
      final int open = _findSingleOpening(prefix, '_', prefix.length - 1);
      if (open >= 0 && (open == 0 || !_isWordChar(prefix[open - 1]))) {
        return _paired(prefix, open, 1, 1, InlineMark.italic);
      }
    }

    return _autoLink(prefix, caret, inlines);
  }

  _InlineShortcut? _paired(
    String text,
    int open,
    int openLength,
    int closeLength,
    InlineMark mark,
  ) {
    final int innerStart = open + openLength;
    final int innerEnd = text.length - closeLength;
    if (innerEnd <= innerStart ||
        text.substring(innerStart, innerEnd).trim().isEmpty) {
      return null;
    }
    return _InlineShortcut(
      start: open,
      innerStart: innerStart,
      innerEnd: innerEnd,
      end: text.length,
      mark: mark,
      // 光标落在被标记的内容之后，而不是定界符所在的起点，
      // 否则转换完成后继续输入会把字插到内容前面。
      caret: open + (innerEnd - innerStart),
    );
  }

  _InlineShortcut? _autoLink(
    String prefix,
    int caret,
    List<InlineNode> inlines,
  ) {
    int end = prefix.length;
    while (end > 0 && _isWhitespace(prefix[end - 1])) {
      end--;
    }
    if (end == 0) {
      return null;
    }
    final String head = prefix.substring(0, end);
    final RegExpMatch? match = RegExp(r'https?://\S+$').firstMatch(head);
    if (match == null) {
      return null;
    }
    final int start = match.start;
    if (start > 0 && !_isWhitespace(head[start - 1])) {
      return null;
    }
    final String url = head.substring(start);
    final List<InlineNode> slice = InlineNodes.slice(inlines, start, end);
    if (slice.isNotEmpty &&
        slice.every((InlineNode node) => node.link == url)) {
      return null;
    }
    return _InlineShortcut(
      start: start,
      innerStart: start,
      innerEnd: end,
      end: end,
      link: url,
      caret: caret,
    );
  }

  int _findOpening(String text, String delimiter, int closingStart) {
    for (int i = closingStart - delimiter.length; i >= 0; i--) {
      if (text.startsWith(delimiter, i) && !_isEscaped(text, i)) {
        return i;
      }
    }
    return -1;
  }

  int _findSingleOpening(String text, String delimiter, int closingStart) {
    for (int i = closingStart - 1; i >= 0; i--) {
      if (text[i] != delimiter || _isEscaped(text, i)) {
        continue;
      }
      final bool previousSame = i > 0 && text[i - 1] == delimiter;
      final bool nextSame = i + 1 < text.length && text[i + 1] == delimiter;
      if (!previousSame && !nextSame) {
        return i;
      }
    }
    return -1;
  }

  bool _isEscaped(String text, int index) {
    int backslashes = 0;
    for (int i = index - 1; i >= 0 && text[i] == '\\'; i--) {
      backslashes++;
    }
    return backslashes.isOdd;
  }

  bool _isWhitespace(String char) => ' \t\n\r'.contains(char);

  bool _isWordChar(String char) => RegExp(r'[A-Za-z0-9]').hasMatch(char);
}

class _InlineShortcut {
  const _InlineShortcut({
    required this.start,
    required this.innerStart,
    required this.innerEnd,
    required this.end,
    required this.caret,
    this.mark,
    this.link,
    this.formula = false,
  });

  /// 开始定界符起点。
  final int start;

  /// 内容起点（转换后光标位置）。
  final int innerStart;

  /// 内容终点，即闭合定界符起点。
  final int innerEnd;

  /// 闭合定界符终点。
  final int end;

  /// 转换后的光标位置。
  final int caret;

  final InlineMark? mark;
  final String? link;
  final bool formula;
}
