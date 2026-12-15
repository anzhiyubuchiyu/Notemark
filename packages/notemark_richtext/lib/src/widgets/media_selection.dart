/// 宿主选择并导入媒体后返回的引用。
class MediaSelection {
  const MediaSelection({required this.source, this.name, this.mimeType});

  /// 可直接写入图片/视频块或文件块的来源（通常是本地附件路径）。
  final String source;

  /// 原始文件名，用于替代文字或标题。
  final String? name;

  /// MIME 类型；未知时为 null。
  final String? mimeType;
}
