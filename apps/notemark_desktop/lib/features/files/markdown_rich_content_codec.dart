import 'package:notemark_richtext/notemark_richtext.dart';

/// 本地文件富文本编辑与 Markdown 文本之间的两向边界。
///
/// 本地文件的富文本编辑只经这里取内容与回写，不直接依赖具体编解码实现：
/// 之后要换成语义级转换时只替换这里的实现，编辑器与状态层不用改。
abstract class MarkdownRichContentCodec {
  const MarkdownRichContentCodec();

  /// Markdown 文本 → 可编辑的富文本文档。
  RichTextDocument decodeMarkdown(String markdown);

  /// 富文本文档 → Markdown 文本。
  String encodeMarkdown(RichTextDocument document);
}

/// 默认边界：解码与编码都直接委托 [MarkdownCodec]。
///
/// 现有编解码已能完成块级往返，因此默认实现不做额外转换，
/// 保证本地文件保存下来的 Markdown 与用户输入的口径一致。
class DirectMarkdownRichContentCodec extends MarkdownRichContentCodec {
  const DirectMarkdownRichContentCodec();

  @override
  RichTextDocument decodeMarkdown(String markdown) =>
      const MarkdownCodec().decode(markdown);

  @override
  String encodeMarkdown(RichTextDocument document) =>
      const MarkdownCodec().encode(document);
}