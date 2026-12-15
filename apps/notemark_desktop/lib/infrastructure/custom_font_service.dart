import 'dart:io';

import 'package:flutter/services.dart';

/// 自定义正文字体：从本地 ttf/otf 文件注册为运行时字体族。
class CustomFontService {
  CustomFontService._();

  static final CustomFontService instance = CustomFontService._();

  String? _family;
  String? _path;
  int _generation = 0;

  /// 已注册的字体族；未加载时为 null。
  String? get family => _family;

  String? get loadedPath => _path;

  Future<bool> loadFromFile(String path) async {
    final File file = File(path);
    if (!file.existsSync()) {
      return false;
    }
    try {
      final Uint8List bytes = await file.readAsBytes();
      final String family = 'NotemarkCustom${_generation++}';
      final FontLoader loader = FontLoader(family)
        ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      await loader.load();
      _family = family;
      _path = path;
      return true;
    } catch (_) {
      return false;
    }
  }

  void clear() {
    _family = null;
    _path = null;
  }

  Future<void> restore(String? path) async {
    if (path == null || path.isEmpty) {
      clear();
      return;
    }
    await loadFromFile(path);
  }
}
