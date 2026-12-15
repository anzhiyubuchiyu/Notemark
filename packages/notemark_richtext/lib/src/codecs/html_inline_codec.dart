import 'package:html/dom.dart' as dom;

import '../core/model/block_type.dart';
import '../core/model/inline_node.dart';
import 'inline_color_codec.dart';

String encodeHtmlInlines(List<InlineNode> inlines) {
  final StringBuffer buffer = StringBuffer();
  for (final InlineNode node in inlines) {
    String text = escapeHtml(node.text).replaceAll('\n', '<br />');
    if (node.formula) text = '<span class="formula">$text</span>';
    if (node.marks.contains(InlineMark.code)) {
      text = '<code>$text</code>';
    }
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
      text = '<s>$text</s>';
    }
    if (node.marks.contains(InlineMark.italic)) {
      text = '<em>$text</em>';
    }
    if (node.marks.contains(InlineMark.bold)) {
      text = '<strong>$text</strong>';
    }
    if (node.marks.contains(InlineMark.highlight)) {
      text = '<mark>$text</mark>';
    }
    if (node.link != null && node.link!.isNotEmpty) {
      text = '<a href="${escapeHtmlAttribute(node.link!)}">$text</a>';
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

String escapeHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String escapeHtmlAttribute(String text) =>
    escapeHtml(text).replaceAll('"', '&quot;');

/// 表格里的文本不再作为 Markdown 源码解释，避免星号、竖线和实体被二次解码。
List<InlineNode> decodeHtmlCellInlines(dom.Element cell) {
  final nodes = <InlineNode>[];
  bool paragraphBreak = false;
  void visit(dom.Node node, InlineNode style, int depth) {
    if (node is dom.Text || node is dom.Element && node.localName == 'br') {
      final text = node is dom.Text
          ? node.data
                .replaceAll(String.fromCharCode(160), ' ')
                .replaceAll(RegExp(r'[ \t]*[\r\n]+[ \t]*'), ' ')
          : '\n';
      if (text.isEmpty) return;
      if (paragraphBreak && nodes.isNotEmpty && text != '\n') {
        nodes.add(const InlineNode(text: ' '));
      }
      paragraphBreak = false;
      nodes.add(style.copyWith(text: text));
      return;
    }
    if (node is! dom.Element || depth > 100) return;
    final tag = node.localName;
    if (tag == 'script' || tag == 'style' || tag == 'table') return;
    final block = tag == 'p' || tag == 'div';
    if (block) paragraphBreak = true;
    final mark = switch (tag) {
      'b' || 'strong' => InlineMark.bold,
      'em' || 'i' => InlineMark.italic,
      'u' => InlineMark.underline,
      's' || 'strike' || 'del' => InlineMark.strikethrough,
      'code' => InlineMark.code,
      'mark' => InlineMark.highlight,
      'sub' => InlineMark.subscript,
      'sup' => InlineMark.superscript,
      'a' when node.attributes.containsKey('href') => InlineMark.link,
      _ => null,
    };
    final css = node.attributes['style'] ?? '';
    final color = InlineColorCodec.fromStyle(css, 'color');
    final background = InlineColorCodec.fromStyle(css, 'background-color');
    final nested = style.copyWith(
      marks: {
        ...style.marks,
        ?mark,
        if (color != null) InlineMark.textColor,
        if (background != null) InlineMark.backgroundColor,
      },
      link: tag == 'a' ? node.attributes['href'] : null,
      formula:
          style.formula || tag == 'span' && node.classes.contains('formula'),
      textColor: color,
      backgroundColor: background,
    );
    for (final child in node.nodes) {
      visit(child, nested, depth + 1);
    }
    if (block) paragraphBreak = true;
  }

  for (final child in cell.nodes) {
    visit(child, const InlineNode(text: ''), 0);
  }
  return InlineNodes.normalize(nodes);
}
