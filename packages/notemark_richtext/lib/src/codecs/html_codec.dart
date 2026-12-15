import '../core/model/block_node.dart';
import '../core/model/block_type.dart';
import '../core/model/rich_text_document.dart';
import 'html_inline_codec.dart';
import 'html_table_codec.dart';
import 'markdown_codec.dart';

/// HTML 编解码。编码覆盖常用块与内联；解码通过 HTML → Markdown → 文档完成。
class HtmlCodec {
  const HtmlCodec();

  String encode(RichTextDocument document) {
    final StringBuffer buffer = StringBuffer();
    for (final BlockNode block in document.blocks.items) {
      buffer.writeln(_encodeBlock(block));
    }
    return buffer.toString();
  }

  String _encodeBlock(BlockNode block) {
    if (block is CodeBlockNode) {
      if (block.type == BlockType.formula) {
        return '<div class="formula">${escapeHtml(block.code)}</div>';
      }
      final String language = block.type == BlockType.mermaid
          ? 'mermaid'
          : (block.language ?? '');
      return '<pre><code${language.isEmpty ? '' : ' class="language-${escapeHtmlAttribute(language)}"'}>${escapeHtml(block.code)}</code></pre>';
    }
    if (block is TableBlockNode) {
      return HtmlTableCodec.encode(block.table);
    }
    if (block is ImageBlockNode) {
      final String width = block.width == null
          ? ''
          : ' width="${block.width!.round()}"';
      return '<img src="${escapeHtmlAttribute(block.source)}" alt="${escapeHtmlAttribute(block.alt ?? '')}"$width data-align="${block.alignment.wireName}" />';
    }
    if (block is DividerBlockNode) {
      return '<hr />';
    }
    if (block is FileBlockNode) {
      return '<a href="${escapeHtmlAttribute(block.path)}">${escapeHtml(block.name)}</a>';
    }
    if (block is EmbedBlockNode) {
      return '<iframe src="${escapeHtmlAttribute(block.url)}"></iframe>';
    }
    if (block is! TextBlockNode) {
      return '<p>${escapeHtml(block.plainText)}</p>';
    }
    final String body = encodeHtmlInlines(block.inlines);
    switch (block.type) {
      case BlockType.heading1:
        return '<h1>$body</h1>';
      case BlockType.heading2:
        return '<h2>$body</h2>';
      case BlockType.heading3:
        return '<h3>$body</h3>';
      case BlockType.bulletedList:
        return '<ul><li>$body</li></ul>';
      case BlockType.numberedList:
        return '<ol><li>$body</li></ol>';
      case BlockType.todoList:
        return '<ul><li><input type="checkbox" disabled${block.attributes.checked ? ' checked' : ''} /> $body</li></ul>';
      case BlockType.quote:
        return '<blockquote>$body</blockquote>';
      case BlockType.callout:
        return '<div class="callout callout-${block.attributes.calloutVariant}">$body</div>';
      case BlockType.toggle:
        return '<div class="toggle">$body</div>';
      default:
        return '<p>$body</p>';
    }
  }

  RichTextDocument decode(String html) {
    String content = html.replaceAll(
      RegExp(r'<script[\s\S]*?</script>', caseSensitive: false),
      '',
    );
    content = content.replaceAll(
      RegExp(r'<style[\s\S]*?</style>', caseSensitive: false),
      '',
    );
    // 表格交给 Markdown 的独立 HTML 块解析，避免普通标签转换先改写格内内容。
    final markdown = StringBuffer();
    int cursor = 0;
    for (final match in _tableBlockPattern.allMatches(content)) {
      markdown.write(_toMarkdown(content.substring(cursor, match.start)));
      markdown.write('\n\n${match.group(0)}\n\n');
      cursor = match.end;
    }
    markdown.write(_toMarkdown(content.substring(cursor)));
    return const MarkdownCodec().decode(markdown.toString());
  }

  String _toMarkdown(String content) {
    content = content.replaceAllMapped(
      RegExp(
        r'<pre>\s*<code([^>]*)>([\s\S]*?)</code>\s*</pre>',
        caseSensitive: false,
      ),
      (Match match) {
        final String language =
            RegExp(
              r'language-([^"\s]+)',
            ).firstMatch(match.group(1) ?? '')?.group(1) ??
            '';
        return '\n\n```$language\n${match.group(2)}\n```\n\n';
      },
    );
    content = content.replaceAllMapped(
      RegExp(r'<div class="formula">([\s\S]*?)</div>', caseSensitive: false),
      (Match match) => '\n\n\$\$\n${match.group(1)}\n\$\$\n\n',
    );
    // div 是外部编辑器（Obsidian、浏览器复制等）最常见的行容器；剥掉标签时
    // 必须同时换行，否则逐行文本会被拼成一行。
    content = content.replaceAll(
      RegExp(r'<div\b[^>]*>', caseSensitive: false),
      '',
    );
    content = content.replaceAll(
      RegExp(r'</div\s*>', caseSensitive: false),
      '\n',
    );
    content = content.replaceAllMapped(
      RegExp(r'<img[^>]*src="([^"]*)"[^>]*/?>', caseSensitive: false),
      (Match match) => '\n\n${escapeHtml(match.group(0)!)}\n\n',
    );
    content = content.replaceAllMapped(
      RegExp(
        r'<a[^>]*href="([^"]*)"[^>]*>([\s\S]*?)</a>',
        caseSensitive: false,
      ),
      (Match match) => '[${match.group(2) ?? ''}](${match.group(1)})',
    );
    content = content.replaceAllMapped(
      RegExp(r'<blockquote[^>]*>([\s\S]*?)</blockquote>', caseSensitive: false),
      (Match match) {
        final String inner = _stripTags(match.group(1) ?? '').trim();
        return '\n\n${inner.split('\n').map((String line) => '> $line').join('\n')}\n\n';
      },
    );
    content = content.replaceAll(
      RegExp(r'<h1[^>]*>', caseSensitive: false),
      '\n\n# ',
    );
    content = content.replaceAll(
      RegExp(r'<h2[^>]*>', caseSensitive: false),
      '\n\n## ',
    );
    content = content.replaceAll(
      RegExp(r'<h3[^>]*>', caseSensitive: false),
      '\n\n### ',
    );
    content = content.replaceAll(
      RegExp(r'</h[1-3]>', caseSensitive: false),
      '\n\n',
    );
    content = content.replaceAll(
      RegExp(r'<br\s*/?>', caseSensitive: false),
      '\n',
    );
    content = content.replaceAll(RegExp(r'</p>', caseSensitive: false), '\n\n');
    content = content.replaceAll(RegExp(r'<p[^>]*>', caseSensitive: false), '');
    content = content.replaceAll(
      RegExp(r'<hr\s*/?>', caseSensitive: false),
      '\n\n---\n\n',
    );
    content = content.replaceAll(
      RegExp(r'<strong[^>]*>', caseSensitive: false),
      '**',
    );
    content = content.replaceAll(
      RegExp(r'</strong>', caseSensitive: false),
      '**',
    );
    content = content.replaceAll(
      RegExp(r'<b\b[^>]*>', caseSensitive: false),
      '**',
    );
    content = content.replaceAll(RegExp(r'</b>', caseSensitive: false), '**');
    content = content.replaceAll(
      RegExp(r'<em[^>]*>', caseSensitive: false),
      '*',
    );
    content = content.replaceAll(RegExp(r'</em>', caseSensitive: false), '*');
    content = content.replaceAll(
      RegExp(r'<i\b[^>]*>', caseSensitive: false),
      '*',
    );
    content = content.replaceAll(RegExp(r'</i>', caseSensitive: false), '*');
    content = content.replaceAll(
      RegExp(r'<s\b[^>]*>', caseSensitive: false),
      '~~',
    );
    content = content.replaceAll(RegExp(r'</s>', caseSensitive: false), '~~');
    content = content.replaceAll(
      RegExp(r'<mark[^>]*>', caseSensitive: false),
      '==',
    );
    content = content.replaceAll(
      RegExp(r'</mark>', caseSensitive: false),
      '==',
    );
    content = content.replaceAll(
      RegExp(r'<code[^>]*>', caseSensitive: false),
      '`',
    );
    content = content.replaceAll(RegExp(r'</code>', caseSensitive: false), '`');
    content = content.replaceAll(
      RegExp(r'<li[^>]*>', caseSensitive: false),
      '\n- ',
    );
    content = content.replaceAll(
      RegExp(r'<ul[^>]*>|<ol[^>]*>|</ul>|</ol>', caseSensitive: false),
      '\n',
    );
    content = content.replaceAllMapped(
      RegExp(r'<span class="formula">([\s\S]*?)</span>', caseSensitive: false),
      (Match match) => '\$${match.group(1)}\$',
    );
    content = content.replaceAll(
      RegExp(r'<(?!/?(?:span|u|sub|sup)\b)[^>]+>'),
      '',
    );
    return _unescapeHtml(content);
  }

  static final RegExp _tableBlockPattern = RegExp(
    r'<table\b[\s\S]*?</table\s*>',
    caseSensitive: false,
  );

  String _stripTags(String html) => html.replaceAll(RegExp(r'<[^>]+>'), '');

  String _unescapeHtml(String text) => text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}
