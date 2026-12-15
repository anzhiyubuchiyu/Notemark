/// 宿主从系统剪贴板读取到的富内容。
class RichClipboardData {
  const RichClipboardData({
    this.text,
    this.html,
    this.imageSource,
    this.filePaths = const <String>[],
  });

  /// 纯文本表示；用于 Markdown 或普通文本粘贴。
  final String? text;

  /// HTML 片段；存在时优先按富文本解析。
  final String? html;

  /// 已落盘的图片路径（本地文件路径或 URL）。
  final String? imageSource;

  /// 剪贴板中的本地文件路径。
  final List<String> filePaths;
}
