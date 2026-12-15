import 'dart:io';

import 'package:flutter/painting.dart';

/// 图片块来源的统一解析。
///
/// 编辑器、只读视图与尺寸探测共用同一套判定，避免三处各自实现导致
/// “编辑器能显示、预览显示占位”这类不一致。
abstract final class ImageSources {
  /// 单个本地文件允许直接解码的上限；超出后降级为媒体卡片，避免卡死界面。
  static const int maxLocalBytes = 48 * 1024 * 1024;

  static bool isRemote(String source) {
    final String value = source.trim().toLowerCase();
    return value.startsWith('http://') || value.startsWith('https://');
  }

  static bool isSvg(String source) =>
      _withoutQuery(source).trim().toLowerCase().endsWith('.svg');

  static bool isLocalPath(String source) {
    final String value = source.trim();
    return value.startsWith('file:') ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value) ||
        value.startsWith('/') ||
        value.startsWith(r'\\');
  }

  static String filePath(String source) {
    final String value = source.trim();
    if (!value.startsWith('file:')) {
      return value;
    }
    return Uri.tryParse(value)?.toFilePath() ?? value;
  }

  /// 可被 `Image.file` 直接使用的本地文件；不可用或过大时返回 null。
  static File? localFile(String source) {
    final String value = source.trim();
    if (value.isEmpty || isRemote(value) || !isLocalPath(value)) {
      return null;
    }
    final File file = File(filePath(value));
    if (!file.existsSync() || file.lengthSync() > maxLocalBytes) {
      return null;
    }
    return file;
  }

  /// 用于解码与尺寸探测的图片提供者；SVG 与不可读来源返回 null。
  static ImageProvider<Object>? provider(String source) {
    final String value = source.trim();
    if (value.isEmpty || isSvg(value)) {
      return null;
    }
    if (isRemote(value)) {
      return NetworkImage(value);
    }
    final File? file = localFile(value);
    return file == null ? null : FileImage(file);
  }

  static String _withoutQuery(String source) =>
      source.split('?').first.split('#').first;
}
