import 'dart:math' as math;

import '../core/model/block_node.dart';
import '../core/model/block_type.dart';
import '../core/model/inline_node.dart';
import '../core/model/rich_text_document.dart';
import '../core/model/table_model.dart';
import 'html_table_codec.dart';
import 'inline_color_codec.dart';

/// Markdown 编解码。支持标题、列表、待办、引用、提示框、代码块、公式、Mermaid、表格、
/// 图片、分割线以及常用内联样式。
class MarkdownCodec {
  const MarkdownCodec();

  // ── 编码 ────────────────────────────────────────────────────────────────

  String encode(RichTextDocument document) {
    final List<String> parts = <String>[];
    final Map<int, int> listCounters = <int, int>{};
    BlockType? previousType;
    for (final BlockNode block in document.blocks.items) {
      final MarkdownBlockSource? kept = _reusableSource(document, block);
      if (kept != null) {
        // 块内容没变：吐回解码时读到的原文，保留 Markdown 里块模型表达不了
        // 的记法与空白。列表序号计数器仍然推进，后续改动过的列表项才能接着
        // 正确的序号往下排。
        _advanceListCounter(block, listCounters);
        if (parts.isNotEmpty) {
          parts.add('\n' * (kept.blankLinesBefore + 1));
        }
        parts.add(kept.raw);
        previousType = block.type;
        continue;
      }
      final String encoded = _encodeBlock(block, listCounters);
      if (parts.isNotEmpty) {
        // 列表项之间用单换行紧凑排列；其余情况（尤其是表格与代码块相邻时）
        // 始终以空行分隔，保证 Markdown 源中二者不会渲染粘连。
        final bool compact =
            previousType != null && previousType.isList && block.type.isList;
        final bool needsBlank =
            _isFenceLike(previousType) || _isFenceLike(block.type);
        parts.add(compact && !needsBlank ? '\n' : '\n\n');
      }
      parts.add(encoded);
      previousType = block.type;
    }
    final String body = parts.join();
    // 结尾换行跟随源文本：源文件没有以换行结束时不要替它补。
    final bool trailing = document.sourceTrailingNewline ?? true;
    final String withTrailingNewline = body.isEmpty
        ? ''
        : (trailing ? '$body\n' : body);
    final String? frontmatter = document.frontmatter;
    if (frontmatter == null || frontmatter.trim().isEmpty) {
      return withTrailingNewline;
    }
    return '---\n${frontmatter.trimRight()}\n---\n\n$withTrailingNewline';
  }

  /// 该块能否直接吐回解码时的原文。
  ///
  /// 判据是「按当前内容单独编码的结果」与解码时记下的那份一致：一致说明
  /// 用户没有改过这块，原文里的记法仍然忠实；不一致或没有记录说明块是新建
  /// 或改过的，必须按当前内容重新编码。
  MarkdownBlockSource? _reusableSource(
    RichTextDocument document,
    BlockNode block,
  ) {
    final MarkdownBlockSource? source = document.blockSources[block.id];
    if (source == null) return null;
    return _encodeStandalone(block) == source.encoded ? source : null;
  }

  /// 按「独立一块」的语境编码，不带列表序号状态，仅用于比对块是否被改过。
  String _encodeStandalone(BlockNode block) =>
      _encodeBlock(block, <int, int>{});

  /// 列表序号计数器推进，与 [_encodeBlock] 里序号块的处理保持同一口径。
  void _advanceListCounter(BlockNode block, Map<int, int> counters) {
    final int level = block.attributes.indent.clamp(0, 8);
    switch (block.type) {
      case BlockType.numberedList:
        counters[level] = (counters[level] ?? 0) + 1;
        counters.removeWhere((int key, int _) => key > level);
      case BlockType.bulletedList:
      case BlockType.todoList:
        counters.removeWhere((int key, int _) => key >= level);
      case BlockType.paragraph:
        if (block.attributes.indent == 0) counters.clear();
      default:
        counters.clear();
    }
  }

  /// 表格分隔行：`---`、`| --- |`、`|:--:|` 等形式。
  static final RegExp _tableSeparatorPattern = RegExp(
    r'^\|?\s*:?-{1,}:?\s*(\|\s*:?-{1,}:?\s*)*\|?\s*$',
  );

  /// 表格、代码块、公式、Mermaid 等需要空行包裹的块类型。
  static bool _isFenceLike(BlockType? type) =>
      type == BlockType.table ||
      type == BlockType.codeBlock ||
      type == BlockType.formula ||
      type == BlockType.mermaid;

  /// 判断文本是否具备足够的 Markdown 特征，用于粘贴时区分源码与普通文本。
  ///
  /// 至少三个非空行且命中至少两类不同特征；表格是例外：表头行紧接分隔行时
  /// 已明确是按表格排版，单独一种特征也足够，否则只复制一张表会被当纯文本。
  static bool looksLikeMarkdown(String source) {
    final String normalized = source
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final List<String> lines = <String>[
      for (final String line in normalized.split('\n'))
        if (line.trim().isNotEmpty) line,
    ];
    if (lines.isNotEmpty && _htmlTableEnd(lines, 0) != null) return true;
    if (lines.length < 3) {
      return false;
    }
    final String joined = lines.join('\n');
    for (int i = 0; i + 1 < lines.length; i++) {
      final String header = lines[i];
      final String separator = lines[i + 1].trim();
      if (!header.contains('|') ||
          !_tableSeparatorPattern.hasMatch(separator)) {
        continue;
      }
      // 表头带首尾竖线，或分隔行自己带竖线，才算表头与分隔行成对；
      // 只有「正文夹一条竖线 + 一条分割线」时不要误判成表格。
      if (header.trim().startsWith('|') || separator.contains('|')) {
        return true;
      }
    }
    final Set<String> features = <String>{};
    for (final String line in lines) {
      final String trimmed = line.trim();
      if (RegExp(r'^#{1,6}\s+\S').hasMatch(trimmed)) {
        features.add('heading');
      }
      if (RegExp(r'^\s*[-*+]\s+\[[ xX]\]\s+').hasMatch(line)) {
        features.add('todo');
      } else if (RegExp(r'^\s*[-*+]\s+\S').hasMatch(line)) {
        features.add('list');
      }
      if (RegExp(r'^\s*\d+[.)]\s+\S').hasMatch(line)) {
        features.add('numbered');
      }
      if (trimmed.startsWith('>')) {
        features.add('quote');
      }
      if (trimmed.startsWith('```') || trimmed == r'$$') {
        features.add('fence');
      }
      if (RegExp(r'^\|.*\|$').hasMatch(trimmed)) {
        features.add('table');
      }
      if (RegExp(r'^::(video|file|embed)\[').hasMatch(trimmed)) {
        features.add('media');
      }
      if (RegExp(r'^(-{3,}|\*{3,}|_{3,})$').hasMatch(trimmed)) {
        features.add('divider');
      }
    }
    if (RegExp(r'\*\*[^\n*]+\*\*').hasMatch(joined)) {
      features.add('bold');
    }
    if (RegExp(r'~~[^\n~]+~~').hasMatch(joined)) {
      features.add('strike');
    }
    if (RegExp(r'`[^`\n]+`').hasMatch(joined)) {
      features.add('code');
    }
    if (RegExp(r'==[^\n=]+==').hasMatch(joined)) {
      features.add('highlight');
    }
    if (RegExp(r'<u>[^\n<]+</u>').hasMatch(joined)) {
      features.add('underline');
    }
    if (RegExp(r'\[[^\]\n]+\]\([^\)\n]+\)').hasMatch(joined)) {
      features.add('link');
    }
    if (RegExp(r'\$[^$\n]+\$').hasMatch(joined)) {
      features.add('formula');
    }
    return features.length >= 2;
  }

  String _encodeBlock(BlockNode block, Map<int, int> counters) {
    if (block is CodeBlockNode) {
      if (block.type == BlockType.formula) {
        return '\$\$\n${block.code}\n\$\$';
      }
      final String language = block.type == BlockType.mermaid
          ? 'mermaid'
          : (block.language ?? '');
      final String fence = _backtickFence(block.code, minimum: 3);
      return '$fence$language\n${block.code}\n$fence';
    }
    if (block is TableBlockNode) {
      return _encodeTable(block.table);
    }
    if (block is ImageBlockNode) {
      final double? width = block.width;
      // 未设置宽度与对齐时保持纯 Markdown 图片语法，外部程序仍可直接读取。
      if (width == null && block.alignment == BlockAlignment.center) {
        return '![${_escapeLabel(block.alt ?? '')}](${_encodeDestination(block.source)})';
      }
      final String src = _escapeAttribute(block.source);
      final String alt = _escapeAttribute(block.alt ?? '');
      final String widthAttribute = width == null
          ? ''
          : ' width="${width.round()}"';
      return '<img src="$src" alt="$alt"$widthAttribute data-align="${block.alignment.wireName}">';
    }
    if (block is DividerBlockNode) {
      return '---';
    }
    if (block is FileBlockNode) {
      return '::file[${_escapeLabel(block.name)}](${_encodeDestination(block.path)})';
    }
    if (block is EmbedBlockNode) {
      return '::embed[${_escapeLabel(block.title ?? '')}](${_encodeDestination(block.url)})';
    }
    if (block is! TextBlockNode) {
      return block.plainText;
    }

    final String text = _encodeInlines(block.inlines);
    switch (block.type) {
      case BlockType.heading1:
        return '# $text';
      case BlockType.heading2:
        return '## $text';
      case BlockType.heading3:
        return '### $text';
      case BlockType.heading4:
        return '#### $text';
      case BlockType.heading5:
        return '##### $text';
      case BlockType.heading6:
        return '###### $text';
      case BlockType.bulletedList:
        // 同层出现无序项说明有序列表在此断开：该层及更深层的编号重新开始，
        // 与 ListNumbering 的显示规则保持一致，来回保存不会改动序号。
        final int level = block.attributes.indent.clamp(0, 8);
        counters.removeWhere((int key, int _) => key >= level);
        return '${'  ' * level}- $text';
      case BlockType.numberedList:
        final int level = block.attributes.indent.clamp(0, 8);
        final int? start = block.attributes.listStart;
        // 该层登记了起始号（且还没被上一条推进过）时从它起算，保住 `3.` 这类
        // 不从 1 开始的列表；否则接着上一条的序号。
        counters[level] = start != null && (counters[level] ?? 0) == 0
            ? start
            : (counters[level] ?? 0) + 1;
        counters.removeWhere((int key, int _) => key > level);
        final String delimiter = block.attributes.listDelimiter == ')'
            ? ')'
            : '.';
        return '${'  ' * level}${counters[level]}$delimiter $text';
      case BlockType.todoList:
        final int level = block.attributes.indent.clamp(0, 8);
        counters.removeWhere((int key, int _) => key >= level);
        return '${'  ' * level}- [${block.attributes.checked ? 'x' : ' '}] $text';
      case BlockType.quote:
        return text.split('\n').map((String line) => '> $line').join('\n');
      case BlockType.callout:
        final List<String> lines = text.isEmpty
            ? <String>['']
            : text.split('\n');
        return '> [!${block.attributes.calloutVariant}]\n${lines.map((String line) => '> $line').join('\n')}';
      case BlockType.toggle:
        return '> [!toggle]\n${text.split('\n').map((String line) => '> $line').join('\n')}';
      default:
        counters.clear();
        return text
            .split('\n')
            .map((String line) {
              final RegExpMatch? start = RegExp(
                r'^(\s*)(#{1,6}(?=\s)|[-+](?=\s)|\d+[.)](?=\s)|-{3,}\s*$)',
              ).firstMatch(line);
              if (start == null) return line;
              final String marker = start.group(2)!;
              final int offset =
                  start.group(1)!.length +
                  (RegExp(r'^\d').hasMatch(marker) ? marker.length - 1 : 0);
              return '${line.substring(0, offset)}\\${line.substring(offset)}';
            })
            .join('\n');
    }
  }

  String _backtickFence(String text, {required int minimum}) {
    int length = minimum;
    for (final RegExpMatch match in RegExp(r'`+').allMatches(text)) {
      length = math.max(length, match.group(0)!.length + 1);
    }
    return '`' * length;
  }

  String _escapeLabel(String value) => value.replaceAllMapped(
    RegExp(r'[\\\[\]]'),
    (match) => '\\${match.group(0)}',
  );

  String _unescapePunctuation(String value) => value.replaceAllMapped(
    RegExp(r'\\([\\()\[\]*_~`<>$!#=+.\-])'),
    (match) => match.group(1)!,
  );

  ({String label, String target, int end})? _linkAt(String text, int start) {
    if (start >= text.length || text[start] != '[') return null;
    var depth = 1;
    var labelEnd = start + 1;
    for (; labelEnd < text.length; labelEnd++) {
      if (text[labelEnd] == '\\' && labelEnd + 1 < text.length) {
        labelEnd++;
        continue;
      }
      if (text[labelEnd] == '[') depth++;
      if (text[labelEnd] == ']' && --depth == 0) break;
    }
    if (labelEnd + 1 >= text.length || text[labelEnd + 1] != '(') return null;
    depth = 1;
    var end = labelEnd + 2;
    for (; end < text.length; end++) {
      if (text[end] == '\\' && end + 1 < text.length) {
        end++;
        continue;
      }
      if (text[end] == '(') depth++;
      if (text[end] == ')' && --depth == 0) break;
    }
    if (depth != 0) return null;
    var target = text.substring(labelEnd + 2, end).trim();
    if (target.startsWith('<') && target.contains('>')) {
      target = target.substring(1, target.indexOf('>'));
    }
    return (
      label: text.substring(start + 1, labelEnd),
      target: _unescapePunctuation(target),
      end: end + 1,
    );
  }

  String _encodeDestination(String value) => value.replaceAllMapped(
    RegExp(r'[\\()]'),
    (Match match) => '\\${match.group(0)}',
  );

  String _escapeAttribute(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  String _unescapeAttribute(String value) => value
      .replaceAll('&quot;', '"')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');

  /// 解析 `<img src alt width data-align>` 形式的图片块。
  ///
  /// 只在整行就是一个 img 标签时成立，正文中夹带的 HTML 仍按段落处理。
  ImageBlockNode? _htmlImageAt(String line) {
    final RegExpMatch? match = RegExp(
      r'^<img\s+([^>]*?)\s*/?>$',
      caseSensitive: false,
    ).firstMatch(line);
    if (match == null) {
      return null;
    }
    final Map<String, String> attributes = <String, String>{};
    for (final RegExpMatch attribute in RegExp(
      r'([A-Za-z][A-Za-z0-9-]*)\s*=\s*"([^"]*)"',
    ).allMatches(match.group(1)!)) {
      attributes[attribute.group(1)!.toLowerCase()] = _unescapeAttribute(
        attribute.group(2)!,
      );
    }
    final String source = attributes['src'] ?? '';
    if (source.isEmpty) {
      return null;
    }
    final double? width = double.tryParse(attributes['width'] ?? '');
    return ImageBlockNode(
      id: BlockIds.next(),
      source: source,
      alt: attributes['alt'],
      width: width != null && width > 0 ? width : null,
      alignment: BlockAlignment.fromWire(attributes['data-align']),
    );
  }

  String _encodeInlines(List<InlineNode> inlines) {
    final StringBuffer buffer = StringBuffer();
    for (final InlineNode node in inlines) {
      if (node.formula) {
        buffer.write('\$${node.text}\$');
        continue;
      }
      String text;
      if (node.marks.contains(InlineMark.code)) {
        final String fence = _backtickFence(node.text, minimum: 1);
        final bool pad =
            node.text.startsWith('`') ||
            node.text.endsWith('`') ||
            node.text.startsWith(' ') &&
                node.text.endsWith(' ') &&
                node.text.trim().isNotEmpty;
        text = '$fence${pad ? ' ' : ''}${node.text}${pad ? ' ' : ''}$fence';
      } else {
        text = _escapeInline(node.text);
        if (node.marks.contains(InlineMark.underline)) {
          text = '<u>$text</u>';
        }
        if (node.marks.contains(InlineMark.subscript)) {
          text = '<sub>$text</sub>';
        }
        if (node.marks.contains(InlineMark.superscript)) {
          text = '<sup>$text</sup>';
        }
        if (node.marks.contains(InlineMark.strikethrough)) {
          text = '~~$text~~';
        }
        if (node.marks.contains(InlineMark.italic)) {
          text = '*$text*';
        }
        if (node.marks.contains(InlineMark.bold)) {
          text = '**$text**';
        }
        if (node.marks.contains(InlineMark.highlight)) {
          text = '==$text==';
        }
      }
      if (node.link != null && node.link!.isNotEmpty) {
        text = '[$text](${_encodeDestination(node.link!)})';
      }
      final List<String> colors = <String>[
        if (node.textColor != null)
          'color:${InlineColorCodec.encode(node.textColor!)}',
        if (node.backgroundColor != null)
          'background-color:${InlineColorCodec.encode(node.backgroundColor!)}',
      ];
      if (colors.isNotEmpty) {
        text = '<span style="${colors.join(';')}">$text</span>';
      }
      buffer.write(text);
    }
    return buffer.toString();
  }

  String _escapeInline(String text) {
    final StringBuffer buffer = StringBuffer();
    const Set<String> special = <String>{
      '\\',
      '*',
      '_',
      '~',
      '`',
      '[',
      ']',
      r'$',
      '<',
      '>',
    };
    for (final int rune in text.runes) {
      final String char = String.fromCharCode(rune);
      if (special.contains(char)) {
        buffer.write(r'\');
      }
      buffer.write(char);
    }
    return buffer.toString();
  }

  String _encodeTable(TableModel table) {
    if (table.rowCount == 0) {
      return '';
    }
    // 管道表格只有一行表头，不能无损表示跨格与格内换行。
    if (table.headerRows != 1 ||
        table.rows.any(
          (row) => row.any((cell) => cell.merged || cell.text.contains('\n')),
        )) {
      return HtmlTableCodec.encode(table);
    }
    final columns = table.columnCount;
    final separators = [
      for (int c = 0; c < columns; c++)
        switch (c < table.columnAligns.length
            ? table.columnAligns[c]
            : BlockAlignment.left) {
          BlockAlignment.center => ':---:',
          BlockAlignment.right => '---:',
          _ => '---',
        },
    ];
    return [
      _tableRow(table.rows.first, columns),
      '|${separators.join('|')}|',
      for (final row in table.rows.skip(1)) _tableRow(row, columns),
    ].join('\n');
  }

  String _tableRow(List<TableCell> row, int columns) {
    final List<String> cells = <String>[];
    for (int c = 0; c < columns; c++) {
      final String text = c < row.length
          ? _encodeInlines(row[c].inlines).replaceAll('|', r'\|')
          : '';
      cells.add(text);
    }
    return '|${cells.join('|')}|';
  }

  // ── 解码 ────────────────────────────────────────────────────────────────

  RichTextDocument decode(String markdown) {
    final String normalized = markdown
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    final _FrontmatterSplit split = _splitFrontmatter(normalized.split('\n'));
    final List<String> lines = split.lines;
    final List<BlockNode> blocks = <BlockNode>[];
    final Map<String, MarkdownBlockSource> sources =
        <String, MarkdownBlockSource>{};
    int index = 0;
    while (index < lines.length) {
      // 空行不属于任何一块：跳过并记下数量，重新编码时原样还原块间空白。
      int blanks = 0;
      while (index < lines.length && lines[index].trim().isEmpty) {
        index++;
        blanks++;
      }
      if (index >= lines.length) break;
      final int blockStart = index;
      final int addedBefore = blocks.length;
      final int blockEnd = _decodeBlockAt(lines, blockStart, blocks);
      // 单块解码：任何分支都只产出一块，否则无法把原文绑定到块上。
      if (blockEnd <= blockStart) {
        index = blockStart + 1;
        continue;
      }
      index = blockEnd;
      if (blocks.length == addedBefore + 1) {
        final BlockNode block = blocks.last;
        sources[block.id] = MarkdownBlockSource(
          raw: lines.sublist(blockStart, blockEnd).join('\n'),
          encoded: _encodeStandalone(block),
          blankLinesBefore: blanks,
        );
      }
    }

    if (blocks.isEmpty) {
      return RichTextDocument(
        frontmatter: split.frontmatter,
        sourceTrailingNewline: normalized.endsWith('\n'),
      );
    }
    return RichTextDocument(
      blocks: PersistentBlockList(blocks),
      frontmatter: split.frontmatter,
      blockSources: sources,
      sourceTrailingNewline: normalized.endsWith('\n'),
    );
  }

  /// 解码 [index] 处的一块，返回下一块的起始行号。
  int _decodeBlockAt(List<String> lines, int index, List<BlockNode> blocks) {
    final String line = lines[index];
    final String trimmed = line.trim();

    final openingFence = RegExp(r'^(`{3,}|~{3,})(.*)$').firstMatch(trimmed);
    if (openingFence != null) {
      final String fence = openingFence.group(1)!;
      final String language = openingFence.group(2)!.trim();
      final List<String> code = <String>[];
      index++;
      while (index < lines.length &&
          !RegExp(
            '^${RegExp.escape(fence[0])}{${fence.length},}'
            r'\s*$',
          ).hasMatch(lines[index].trim())) {
        code.add(lines[index]);
        index++;
      }
      if (index < lines.length) {
        index++;
      }
      blocks.add(
        CodeBlockNode(
          id: BlockIds.next(),
          type: language.toLowerCase() == 'mermaid'
              ? BlockType.mermaid
              : BlockType.codeBlock,
          code: code.join('\n'),
          language: language.isEmpty ? null : language,
        ),
      );
      return index;
    }

    if (trimmed == r'$$') {
      final List<String> code = <String>[];
      index++;
      while (index < lines.length && lines[index].trim() != r'$$') {
        code.add(lines[index]);
        index++;
      }
      if (index < lines.length) {
        index++;
      }
      blocks.add(
        CodeBlockNode(
          id: BlockIds.next(),
          type: BlockType.formula,
          code: code.join('\n'),
        ),
      );
      return index;
    }

    final RegExpMatch? heading = RegExp(
      r'^(#{1,6})\s+(.*)$',
    ).firstMatch(trimmed);
    if (heading != null) {
      final int level = heading.group(1)!.length.clamp(1, 6);
      blocks.add(
        TextBlockNode(
          id: BlockIds.next(),
          type: BlockType.forHeadingLevel(level),
          inlines: parseInline(_stripClosingHashes(heading.group(2) ?? '')),
        ),
      );
      return index + 1;
    }

    // setext 标题：段落行下面紧跟 === 或 ---。必须在分隔线判定之前。
    if (index + 1 < lines.length) {
      final String underline = lines[index + 1].trim();
      final bool isSetext =
          (RegExp(r'^={1,}\s*$').hasMatch(underline) ||
              RegExp(r'^-{1,}\s*$').hasMatch(underline)) &&
          underline.isNotEmpty &&
          !_startsSpecialBlock(line, lines, index);
      if (isSetext) {
        blocks.add(
          TextBlockNode(
            id: BlockIds.next(),
            type: underline.startsWith('=')
                ? BlockType.heading1
                : BlockType.heading2,
            inlines: parseInline(trimmed),
          ),
        );
        return index + 2;
      }
    }

    if (RegExp(r'^\s*(-{3,}|\*{3,}|_{3,})\s*$').hasMatch(line)) {
      blocks.add(DividerBlockNode(id: BlockIds.next()));
      return index + 1;
    }

    final image = trimmed.startsWith('!') ? _linkAt(trimmed, 1) : null;
    if (image != null && image.end == trimmed.length) {
      blocks.add(
        ImageBlockNode(
          id: BlockIds.next(),
          source: image.target,
          alt: _unescapePunctuation(image.label),
        ),
      );
      return index + 1;
    }

    final ImageBlockNode? htmlImage = _htmlImageAt(trimmed);
    if (htmlImage != null) {
      blocks.add(htmlImage);
      return index + 1;
    }
    final mediaPrefix = RegExp(
      r'^::(video|file|embed)\[',
    ).firstMatch(trimmed);
    final media = mediaPrefix == null
        ? null
        : _linkAt(trimmed, mediaPrefix.end - 1);
    if (media != null && media.end == trimmed.length) {
      final kind = mediaPrefix!.group(1)!;
      final label = _unescapePunctuation(media.label);
      final target = media.target;
      blocks.add(
        kind == 'embed'
            ? EmbedBlockNode(
                id: BlockIds.next(),
                url: target,
                title: label.isEmpty ? null : label,
              )
            : FileBlockNode(
                id: BlockIds.next(),
                name: label.isEmpty ? target : label,
                path: target,
                mimeType: kind == 'video' ? 'video/*' : null,
              ),
      );
      return index + 1;
    }

    final tableEnd = _htmlTableEnd(lines, index);
    if (tableEnd != null) {
      final source = lines.sublist(index, tableEnd).join('\n');
      final table = HtmlTableCodec.decode(source);
      blocks.add(
        table == null
            ? TextBlockNode(
                id: BlockIds.next(),
                inlines: [InlineNode(text: source)],
              )
            : TableBlockNode(id: BlockIds.next(), table: table),
      );
      return tableEnd;
    }

    if (_looksLikeTable(lines, index)) {
      return index + _decodeTable(lines, index, blocks);
    }

    if (trimmed.startsWith('>')) {
      final List<String> quoteLines = <String>[];
      while (index < lines.length && lines[index].trim().startsWith('>')) {
        quoteLines.add(
          lines[index].trim().replaceFirst(RegExp(r'^>\s?'), ''),
        );
        index++;
      }
      if (quoteLines.isEmpty) {
        return index;
      }
      final RegExpMatch? callout = RegExp(
        r'^\[!(info|note|tip|warning|caution|danger|success|toggle)\]\s?(.*)$',
        caseSensitive: false,
      ).firstMatch(quoteLines.first);
      if (callout != null) {
        final String variant = callout.group(1)!.toLowerCase();
        // 标记行与正文之间只差一个分隔换行；首尾空行属于标记格式，
        // 不能作为正文内容读入，否则每保存一次就会多出一个空行。
        final List<String> body = <String>[
          callout.group(2) ?? '',
          ...quoteLines.sublist(1),
        ];
        String text = body.join('\n');
        while (text.startsWith('\n')) {
          text = text.substring(1);
        }
        blocks.add(
          TextBlockNode(
            id: BlockIds.next(),
            type: variant == 'toggle' ? BlockType.toggle : BlockType.callout,
            attributes: BlockAttributes(calloutVariant: variant),
            inlines: parseInline(text.trimRight()),
          ),
        );
      } else {
        blocks.add(
          TextBlockNode(
            id: BlockIds.next(),
            type: BlockType.quote,
            inlines: parseInline(quoteLines.join('\n')),
          ),
        );
      }
      return index;
    }

    final RegExpMatch? listMatch = RegExp(
      r'^(\s*)([-*+]|\d+[.)])\s+(.*)$',
    ).firstMatch(line);
    if (listMatch != null) {
      final String indentText = listMatch.group(1) ?? '';
      final String marker = listMatch.group(2)!;
      String content = listMatch.group(3)!;
      final int indent = math.min(8, indentText.length ~/ 2);
      final bool ordered = RegExp(r'^\d+[.)]$').hasMatch(marker);
      BlockType type = ordered
          ? BlockType.numberedList
          : BlockType.bulletedList;
      // 有序列表的起始号与分隔符（. 还是 )）只有块模型里的 listStart /
      // listDelimiter 记得住；未改动的块会原样吐回原文，这里只为「改过之后
      // 重新编码」保留起始号。
      int? listStart;
      if (ordered) {
        listStart = int.tryParse(
          marker.replaceAll(RegExp(r'[.)]$'), ''),
        );
      }
      bool checked = false;
      if (content.startsWith('[ ] ')) {
        type = BlockType.todoList;
        content = content.substring(4);
      } else if (content.toLowerCase().startsWith('[x] ')) {
        type = BlockType.todoList;
        checked = true;
        content = content.substring(4);
      }
      blocks.add(
        TextBlockNode(
          id: BlockIds.next(),
          type: type,
          attributes: BlockAttributes(
            indent: indent,
            checked: checked,
            listStart: listStart,
            listDelimiter: ordered ? marker.substring(marker.length - 1) : null,
          ),
          inlines: parseInline(content),
        ),
      );
      return index + 1;
    }

    final List<String> paragraph = <String>[];
    while (index < lines.length) {
      final String current = lines[index];
      final String currentTrimmed = current.trim();
      if (currentTrimmed.isEmpty) {
        break;
      }
      if (_startsSpecialBlock(current, lines, index)) {
        break;
      }
      paragraph.add(current);
      index++;
    }
    if (paragraph.isEmpty) {
      return index + 1;
    }
    blocks.add(
      TextBlockNode(
        id: BlockIds.next(),
        inlines: parseInline(paragraph.join('\n')),
      ),
    );
    return index;
  }

  /// ATX 标题允许结尾用 `#` 收尾，这些符号不是标题正文。
  String _stripClosingHashes(String text) =>
      text.replaceFirst(RegExp(r'\s+#+\s*$'), '').trimRight();

  bool _startsSpecialBlock(String line, List<String> lines, int index) {
    final String trimmed = line.trim();
    return RegExp(r'^(`{3,}|~{3,})').hasMatch(trimmed) ||
        trimmed == r'$$' ||
        trimmed.startsWith('>') ||
        trimmed.startsWith('#') && RegExp(r'^#{1,6}\s').hasMatch(trimmed) ||
        RegExp(r'^(\s*)([-*+]|\d+[.)])\s+').hasMatch(line) ||
        RegExp(r'^\s*(-{3,}|\*{3,}|_{3,})\s*$').hasMatch(line) ||
        RegExp(r'^!\[.*?\]\(.*?\)\s*$').hasMatch(trimmed) ||
        RegExp(r'^::(video|file|embed)\[.*?\]\(.*\)\s*$').hasMatch(trimmed) ||
        _looksLikeTable(lines, index) ||
        _htmlTableEnd(lines, index) != null;
  }

  static final _tableOpen = RegExp(r'<table(?=[\s>])', caseSensitive: false);
  static final _tableClose = RegExp(r'</table\s*>', caseSensitive: false);

  /// 仅接受独占行的完整 HTML 表格。未闭合的起始标签不能跨过代码围栏或另一张表。
  static int? _htmlTableEnd(List<String> lines, int index) {
    if (_tableOpen.matchAsPrefix(lines[index].trimLeft()) == null) return null;
    for (int i = index; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('```') ||
          line.startsWith('~~~') ||
          line == r'$$' ||
          _tableOpen.hasMatch(i == index ? line.substring(1) : line)) {
        return null;
      }
      final close = _tableClose.firstMatch(line);
      if (close != null) return close.end == line.length ? i + 1 : null;
    }
    return null;
  }

  bool _looksLikeTable(List<String> lines, int index) {
    if (index + 1 >= lines.length) {
      return false;
    }
    final String header = lines[index].trim();
    final String separator = lines[index + 1].trim();
    if (!header.contains('|') || !separator.contains('-')) {
      return false;
    }
    return _tableSeparatorPattern.hasMatch(separator);
  }

  int _decodeTable(List<String> lines, int index, List<BlockNode> blocks) {
    final List<String> headerCells = _splitRow(lines[index]);
    final List<String> separators = _splitRow(lines[index + 1]);
    int cursor = index + 2;
    final List<List<String>> cellRows = <List<String>>[headerCells];
    while (cursor < lines.length &&
        lines[cursor].contains('|') &&
        lines[cursor].trim().isNotEmpty) {
      if (_looksLikeTable(lines, cursor) ||
          _htmlTableEnd(lines, cursor) != null) {
        break;
      }
      cellRows.add(_splitRow(lines[cursor]));
      cursor++;
    }
    // 外部来源的管道表格经常省略行尾空单元格，列数不齐会错位；统一补到最宽一列。
    int width = 0;
    for (final List<String> row in cellRows) {
      width = row.length > width ? row.length : width;
    }
    final List<List<TableCell>> rows = <List<TableCell>>[
      for (final List<String> row in cellRows)
        <TableCell>[
          for (int c = 0; c < width; c++)
            TableCell(inlines: parseInline(c < row.length ? row[c] : '')),
        ],
    ];
    final List<BlockAlignment> aligns = <BlockAlignment>[
      for (int c = 0; c < width; c++)
        if (c >= separators.length)
          BlockAlignment.left
        else
          switch (separators[c]) {
            final String separator
                when separator.startsWith(':') && separator.endsWith(':') =>
              BlockAlignment.center,
            final String separator when separator.endsWith(':') =>
              BlockAlignment.right,
            _ => BlockAlignment.left,
          },
    ];
    blocks.add(
      TableBlockNode(
        id: BlockIds.next(),
        table: TableModel(rows: rows, columnAligns: aligns, headerRows: 1),
      ),
    );
    return cursor - index;
  }

  List<String> _splitRow(String line) {
    String trimmed = line.trim();
    if (trimmed.startsWith('|')) {
      trimmed = trimmed.substring(1);
    }
    if (trimmed.endsWith('|')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final cells = <String>[];
    var cell = StringBuffer();
    for (var i = 0; i < trimmed.length; i++) {
      final char = trimmed[i];
      if (char == '\\' && i + 1 < trimmed.length) {
        final next = trimmed[++i];
        if (next != '|') cell.write('\\');
        cell.write(next);
      } else if (char == '|') {
        cells.add(cell.toString().trim());
        cell = StringBuffer();
      } else {
        cell.write(char);
      }
    }
    cells.add(cell.toString().trim());
    return cells;
  }

  _FrontmatterSplit _splitFrontmatter(List<String> lines) {
    if (lines.isEmpty || lines.first.trim() != '---') {
      return _FrontmatterSplit(lines: lines, frontmatter: null);
    }
    for (int i = 1; i < math.min(lines.length, 60); i++) {
      if (lines[i].trim() == '---') {
        final List<String> block = lines.sublist(1, i);
        final bool hasYamlField = block.any(
          (String line) => line.contains(':'),
        );
        if (hasYamlField) {
          return _FrontmatterSplit(
            lines: lines.sublist(i + 1),
            frontmatter: block.join('\n'),
          );
        }
        return _FrontmatterSplit(lines: lines, frontmatter: null);
      }
    }
    return _FrontmatterSplit(lines: lines, frontmatter: null);
  }

  // ── 内联 ────────────────────────────────────────────────────────────────

  List<InlineNode> parseInline(String text) {
    return InlineNodes.normalize(
      _parseInlineInternal(text, const <InlineMark>{}, null),
    );
  }

  List<InlineNode> _parseInlineInternal(
    String text,
    Set<InlineMark> marks,
    String? link,
  ) {
    if (text.isEmpty) {
      return const <InlineNode>[];
    }
    final Map<String, String> escapes = <String, String>{};
    final String protected = _protectEscapes(text, escapes);
    final RegExp token = RegExp(
      r'(\*\*\*|___)(.+?)\1|(\*\*|__)(.+?)\3|<span\b[^>]*>.*?</span>|<sub>.+?</sub>|<sup>.+?</sup>|~~(.+?)~~|`+[^`]+`+|==(.+?)==|<u>(.+?)</u>|\[([^\]]*)\]\(([^)]*)\)|\$([^$]+)\$|\*([^*]+)\*|_([^_]+)_',
      dotAll: true,
    );

    final List<InlineNode> nodes = <InlineNode>[];
    int cursor = 0;
    for (final RegExpMatch match in token.allMatches(protected)) {
      if (match.start < cursor) {
        continue;
      }
      if (match.start > cursor) {
        nodes.add(
          InlineNode(
            text: _restoreEscapes(
              protected.substring(cursor, match.start),
              escapes,
            ),
            marks: marks,
            link: link,
          ),
        );
      }
      final String raw = match.group(0)!;
      if (raw.startsWith('<span')) {
        final int openEnd = raw.indexOf('>');
        final String opening = raw.substring(0, openEnd + 1);
        final RegExpMatch? style = RegExp(
          r'''style\s*=\s*["']([^"']*)["']''',
          caseSensitive: false,
        ).firstMatch(opening);
        final int? color = InlineColorCodec.fromStyle(
          style?.group(1) ?? '',
          'color',
        );
        final int? background = InlineColorCodec.fromStyle(
          style?.group(1) ?? '',
          'background-color',
        );
        final Set<InlineMark> styled = <InlineMark>{
          ...marks,
          if (color != null) InlineMark.textColor,
          if (background != null) InlineMark.backgroundColor,
        };
        nodes.addAll(
          _parseInlineInternal(
            raw.substring(openEnd + 1, raw.length - 7),
            styled,
            link,
          ).map(
            (InlineNode node) =>
                node.copyWith(textColor: color, backgroundColor: background),
          ),
        );
      } else if (raw.startsWith('<sub>') || raw.startsWith('<sup>')) {
        final InlineMark mark = raw.startsWith('<sub>')
            ? InlineMark.subscript
            : InlineMark.superscript;
        nodes.addAll(
          _parseInlineInternal(raw.substring(5, raw.length - 6), <InlineMark>{
            ...marks,
            mark,
          }, link),
        );
      } else if (raw.startsWith('***') || raw.startsWith('___')) {
        nodes.addAll(
          _parseInlineInternal(raw.substring(3, raw.length - 3), {
            ...marks,
            InlineMark.bold,
            InlineMark.italic,
          }, link),
        );
      } else if (raw.startsWith('**') || raw.startsWith('__')) {
        final String inner = raw.substring(2, raw.length - 2);
        nodes.addAll(
          _parseInlineInternal(inner, <InlineMark>{
            ...marks,
            InlineMark.bold,
          }, link),
        );
      } else if (raw.startsWith('~~')) {
        final String inner = raw.substring(2, raw.length - 2);
        nodes.addAll(
          _parseInlineInternal(inner, <InlineMark>{
            ...marks,
            InlineMark.strikethrough,
          }, link),
        );
      } else if (raw.startsWith('`') && raw.endsWith('`') && raw.length >= 2) {
        final length = RegExp(r'^`+').firstMatch(raw)!.group(0)!.length;
        var code = _restoreEscapes(
          raw.substring(length, raw.length - length),
          escapes,
        );
        if (code.startsWith(' ') &&
            code.endsWith(' ') &&
            code.trim().isNotEmpty) {
          code = code.substring(1, code.length - 1);
        }
        nodes.add(
          InlineNode(
            text: code,
            marks: <InlineMark>{...marks, InlineMark.code},
            link: link,
          ),
        );
      } else if (raw.startsWith('==') &&
          raw.endsWith('==') &&
          raw.length >= 4) {
        final String inner = raw.substring(2, raw.length - 2);
        nodes.addAll(
          _parseInlineInternal(inner, <InlineMark>{
            ...marks,
            InlineMark.highlight,
          }, link),
        );
      } else if (raw.startsWith('<u>')) {
        final String inner = raw.substring(3, raw.length - 4);
        nodes.addAll(
          _parseInlineInternal(inner, <InlineMark>{
            ...marks,
            InlineMark.underline,
          }, link),
        );
      } else if (raw.startsWith('[')) {
        final RegExpMatch? linkMatch = RegExp(
          r'^\[(.*?)\]\((.*?)\)$',
          dotAll: true,
        ).firstMatch(raw);
        if (linkMatch != null) {
          final String label = linkMatch.group(1) ?? '';
          final String url = linkMatch.group(2) ?? '';
          nodes.addAll(
            _parseInlineInternal(label, <InlineMark>{
              ...marks,
              InlineMark.link,
            }, url.isEmpty ? null : url),
          );
        }
      } else if (raw.startsWith(r'$')) {
        nodes.add(
          InlineNode(
            text: _restoreEscapes(raw.substring(1, raw.length - 1), escapes),
            marks: marks,
            formula: true,
            link: link,
          ),
        );
      } else if (raw.startsWith('*')) {
        nodes.addAll(
          _parseInlineInternal(raw.substring(1, raw.length - 1), <InlineMark>{
            ...marks,
            InlineMark.italic,
          }, link),
        );
      } else if (raw.startsWith('_')) {
        nodes.addAll(
          _parseInlineInternal(raw.substring(1, raw.length - 1), <InlineMark>{
            ...marks,
            InlineMark.italic,
          }, link),
        );
      }
      cursor = match.end;
    }
    if (cursor < protected.length) {
      nodes.add(
        InlineNode(
          text: _restoreEscapes(protected.substring(cursor), escapes),
          marks: marks,
          link: link,
        ),
      );
    }
    return InlineNodes.normalize(<InlineNode>[
      for (final InlineNode node in nodes)
        node.copyWith(
          text: _restoreEscapes(node.text, escapes),
          link: node.link == null ? null : _restoreEscapes(node.link!, escapes),
        ),
    ]);
  }

  String _protectEscapes(String text, Map<String, String> escapes) {
    final StringBuffer buffer = StringBuffer();
    String protect(String value) {
      final String token =
          '${String.fromCharCode(0xe000)}${escapes.length}${String.fromCharCode(0xe001)}';
      escapes[token] = value;
      return token;
    }

    for (int i = 0; i < text.length; i++) {
      if (text[i] == '`') {
        var runEnd = i + 1;
        while (runEnd < text.length && text[runEnd] == '`') {
          runEnd++;
        }
        final fence = text.substring(i, runEnd);
        var close = text.indexOf(fence, runEnd);
        while (close >= 0 &&
            (close > 0 && text[close - 1] == '`' ||
                close + fence.length < text.length &&
                    text[close + fence.length] == '`')) {
          close = text.indexOf(fence, close + fence.length);
        }
        if (close > runEnd) {
          buffer.write('$fence${protect(text.substring(runEnd, close))}$fence');
          i = close + fence.length - 1;
          continue;
        }
      }
      if (text[i] == '[') {
        final match = _linkAt(text, i);
        if (match != null) {
          buffer.write(
            '[${_protectEscapes(match.label, escapes)}](${protect(match.target)})',
          );
          i = match.end - 1;
          continue;
        }
      }
      if (text[i] == r'$') {
        int end = i + 1;
        while (end < text.length) {
          if (text[end] == '\\' && end + 1 < text.length) {
            end += 2;
          } else if (text[end] == r'$') {
            break;
          } else {
            end++;
          }
        }
        if (end < text.length && end > i + 1) {
          buffer.write(r'$');
          for (int j = i + 1; j < end; j++) {
            if (text[j] == '\\' && j + 1 < end) {
              buffer.write(protect(text.substring(j, j + 2)));
              j++;
            } else {
              buffer.write(text[j]);
            }
          }
          buffer.write(r'$');
          i = end;
          continue;
        }
      }
      final int next = i + 1 < text.length ? text.codeUnitAt(i + 1) : 0;
      final bool punctuation =
          next >= 33 && next <= 47 ||
          next >= 58 && next <= 64 ||
          next >= 91 && next <= 96 ||
          next >= 123 && next <= 126;
      if (text[i] == '\\' && punctuation) {
        buffer.write(protect(text[i + 1]));
        i++;
      } else {
        buffer.write(text[i]);
      }
    }
    return buffer.toString();
  }

  String _restoreEscapes(String text, Map<String, String> escapes) {
    String result = text;
    for (final MapEntry<String, String> entry in escapes.entries) {
      result = result.replaceAll(entry.key, entry.value);
    }
    return result;
  }
}

class _FrontmatterSplit {
  const _FrontmatterSplit({required this.lines, required this.frontmatter});

  final List<String> lines;
  final String? frontmatter;
}
