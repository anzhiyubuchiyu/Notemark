/// 附件卡片按 MIME 与文件扩展名选择图标，内容仅由图片组件展示。
String attachmentIconName(String name, {String? mimeType}) {
  final mime = mimeType?.toLowerCase() ?? '';
  final extension = name
      .split(RegExp(r'[/\\]'))
      .last
      .split('.')
      .last
      .toLowerCase();
  if (mime.startsWith('image/') ||
      const {
        'png',
        'jpg',
        'jpeg',
        'gif',
        'webp',
        'bmp',
        'svg',
        'ico',
        'tif',
        'tiff',
        'avif',
        'heic',
      }.contains(extension)) {
    return 'image';
  }
  if (mime.startsWith('video/') ||
      const {'mp4', 'mov', 'webm', 'mkv', 'avi', 'm4v'}.contains(extension)) {
    return 'file-video';
  }
  if (mime.startsWith('audio/') ||
      const {
        'mp3',
        'wav',
        'flac',
        'ogg',
        'm4a',
        'aac',
        'opus',
      }.contains(extension)) {
    return 'file-audio';
  }
  if (const {
    'zip',
    'rar',
    '7z',
    'gz',
    'tar',
    'bz2',
    'xz',
  }.contains(extension)) {
    return 'file-archive';
  }
  if (const {'xls', 'xlsx', 'csv', 'tsv', 'ods'}.contains(extension)) {
    return 'table';
  }
  if (const {'ppt', 'pptx', 'odp'}.contains(extension)) return 'file-text';
  if (mime.startsWith('text/') ||
      const {
        'pdf',
        'doc',
        'docx',
        'odt',
        'rtf',
        'txt',
        'md',
      }.contains(extension)) {
    return 'file-text';
  }
  if (const {
    'json',
    'yaml',
    'yml',
    'xml',
    'js',
    'ts',
    'dart',
    'py',
    'rs',
    'go',
    'java',
    'c',
    'cpp',
    'html',
    'css',
  }.contains(extension)) {
    return 'code';
  }
  return 'file';
}
