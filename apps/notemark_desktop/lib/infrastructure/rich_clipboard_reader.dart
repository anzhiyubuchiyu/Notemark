import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:nativeapi/nativeapi.dart'
    show Clipboard, ClipboardData, Image;
import 'package:notemark_richtext/notemark_richtext.dart';

/// 读取系统剪贴板的富内容：本地文件、图片、纯文本与 HTML。
///
/// 图片通过宿主的附件导入回调登记，返回可直接嵌入文档的本地路径。
class RichClipboardReader {
  const RichClipboardReader({
    required this.importImage,
    this.clipboard = Clipboard.instance,
  });

  final Future<String?> Function(Uint8List bytes) importImage;
  final Clipboard clipboard;

  Future<RichClipboardData?> read() async {
    ClipboardData? data = await _readClipboard();
    // 合并读取丢单时，图片可能只存在于注册格式里。先按格式单独取回位图，
    // 再合并原本能读到的文本，避免只复制了一张图时什么都读不到。
    data = await _recoverRegisteredImage(data);
    if (data == null) return null;

    final List<String> files = <String>[
      for (final String path in data.filePaths)
        if (File(path).existsSync()) path,
    ];
    if (files.isNotEmpty) {
      return RichClipboardData(
        filePaths: files,
        text: data.text,
        html: data.html,
      );
    }

    final Image? image = data.image;
    if (image != null) {
      final Uint8List? bytes = _decodeBase64(image.toBase64());
      if (bytes != null && bytes.isNotEmpty) {
        final String? path = await importImage(bytes);
        if (path == null) return null;
        return RichClipboardData(
          imageSource: path,
          text: data.text,
          html: data.html,
        );
      }
    }

    if ((data.text == null || data.text!.isEmpty) &&
        (data.html == null || data.html!.isEmpty)) {
      return null;
    }
    return RichClipboardData(text: data.text, html: data.html);
  }

  /// 只读取剪贴板里的图片字节；没有图片时返回 null。
  ///
  /// 供只需要图片数据的入口使用，例如 AI 提问面板的自定义填写粘贴图片。
  ///
  /// 位图由平台解码（Windows 上 PNG、DIBV5 与 DIB 都认），统一转成 PNG 字节。
  /// 从资源管理器复制图片文件时剪贴板只有路径，没有位图，这里按扩展名读文件。
  Future<Uint8List?> readImageBytes() async {
    ClipboardData? data = await _readClipboard();
    data = await _recoverRegisteredImage(data);
    if (data == null) return null;
    final Uint8List? bitmap = _decodeBase64(data.image?.toBase64());
    if (bitmap != null && bitmap.isNotEmpty) return bitmap;
    for (final String path in data.filePaths) {
      if (!_imageExtensions.contains(_extensionOf(path))) continue;
      final File file = File(path);
      if (!file.existsSync()) continue;
      try {
        final Uint8List bytes = await file.readAsBytes();
        if (bytes.isNotEmpty) return bytes;
      } on FileSystemException {
        continue;
      }
    }
    return null;
  }

  /// 附件路径是否为可当作图片读取的类型。
  ///
  /// 复制图片文件时剪贴板只有路径，这里按扩展名判断是否能读成图片字节。
  static bool isImagePath(String path) =>
      _imageExtensions.contains(_extensionOf(path));

  static String _extensionOf(String path) {
    final int dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return '';
    return path.substring(dot + 1).toLowerCase();
  }

  /// 文件引用粘贴时认的图片扩展名。
  static const Set<String> _imageExtensions = <String>{
    'png',
    'jpg',
    'jpeg',
    'webp',
    'gif',
  };

  /// 解码图片 base64；兼容带 `data:image/...;base64,` 前缀的 data URI。
  ///
  /// nativeapi 的 `Image.toBase64()` 在所有平台都返回 data URI（例如
  /// `data:image/png;base64,iVBOR...`），而 `base64Decode` 只接受纯 base64，
  /// 直接解码会因前缀里的 `:` 与 `;` 抛 [FormatException]；这里先剥掉
  /// 第一个逗号之前的头部再解码。
  static Uint8List? decodeBase64Image(String? encoded) {
    if (encoded == null || encoded.isEmpty) return null;
    final int comma = encoded.indexOf(',');
    final String payload = comma < 0 ? encoded : encoded.substring(comma + 1);
    if (payload.isEmpty) return null;
    try {
      return base64Decode(payload);
    } on FormatException {
      return null;
    }
  }

  static Uint8List? _decodeBase64(String? encoded) =>
      decodeBase64Image(encoded);

  /// 合并读取失败、但剪贴板里确实有注册格式位图时，把位图补回读取结果。
  ///
  /// 很多程序复制图片时只提供注册格式（Windows 上常见 `PNG`），不提供
  /// nativeapi 合并读取认识的 `CF_HDROP` / `CF_DIB`；合并读取因此整单失败，
  /// 但按格式单独读取仍能拿到图片字节。这里只补图片，文本单独读取的回落
  /// 仍由调用方处理。
  Future<ClipboardData?> _recoverRegisteredImage(
    ClipboardData? data,
  ) async {
    final Uint8List? existing = _decodeBase64(data?.image?.toBase64());
    if (existing != null && existing.isNotEmpty) return data;
    for (final String format in _bitmapFormats) {
      final String? encoded = await _tryRead(
        () => _readFormatBase64(format),
      );
      final Uint8List? bytes = decodeBase64Image(encoded);
      if (bytes == null || bytes.isEmpty) continue;
      if (!_looksLikeImage(bytes)) continue;
      final Image image = _BytesImage(bytes);
      return ClipboardData(
        text: data?.text,
        html: data?.html,
        rtf: data?.rtf,
        filePaths: data?.filePaths ?? const <String>[],
        image: image,
      );
    }
    return data;
  }

  /// nativeapi 只提供回调式读取，这里包装成 Future。
  Future<String?> _readFormatBase64(String format) async {
    final Completer<String?> completer = Completer<String?>();
    clipboard.readFormatBase64(format, (bool ok, String? value) {
      if (!completer.isCompleted) {
        completer.complete(ok ? value : null);
      }
    });
    return completer.future;
  }

  /// 按优先级尝试的位图剪贴板格式。
  ///
  /// `PNG` 是多数聊天/浏览器程序复制图片时提供的注册格式，字节即完整 PNG；
  /// `image/png` 是部分跨平台程序使用的别名。
  static const List<String> _bitmapFormats = <String>['PNG', 'image/png'];

  /// PNG 文件的魔数，用于确认取回的字节确实是图片而不是别的剪贴板载荷。
  static bool _looksLikeImage(Uint8List bytes) {
    if (bytes.length < _pngHeader.length) return false;
    for (int i = 0; i < _pngHeader.length; i++) {
      if (bytes[i] != _pngHeader[i]) return false;
    }
    return true;
  }

  static const List<int> _pngHeader = <int>[
    0x89,
    0x50,
    0x4e,
    0x47,
    0x0d,
    0x0a,
    0x1a,
    0x0a,
  ];

  /// 剪贴板被占用或正在延迟生成内容时，给系统一次短暂的重试机会。
  /// 所有读取共用超时，原生库不可用时直接返回。
  Future<ClipboardData?> _readClipboard() async {
    try {
      if (!clipboard.isSupported()) return null;
      return await _readAvailable().timeout(const Duration(seconds: 5));
    } on Object {
      return null;
    }
  }

  Future<ClipboardData?> _readAvailable() async {
    for (int attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
      final ClipboardData? data = await _tryRead(clipboard.readAsync);
      if (data != null &&
          (data.filePaths.isNotEmpty ||
              data.image != null ||
              (data.text?.isNotEmpty ?? false) ||
              (data.html?.isNotEmpty ?? false))) {
        return data;
      }
    }

    // Windows 合并读取会因单个格式解码失败丢弃整个结果，按粘贴优先级单独取回。
    final List<String>? paths = await _tryRead(clipboard.readFilePathsAsync);
    if (paths != null && paths.isNotEmpty) {
      return ClipboardData(filePaths: paths);
    }
    final Image? image = await _tryRead(clipboard.readImageAsync);
    if (image != null) return ClipboardData(image: image);
    final String? text = await _tryRead(clipboard.readTextAsync);
    return text == null || text.isEmpty ? null : ClipboardData(text: text);
  }

  static Future<T?> _tryRead<T>(Future<T?> Function() read) async {
    try {
      return await read();
    } on Object {
      return null;
    }
  }
}

/// 把已经解码的字节包装成 nativeapi 的 [Image]，供 [RichClipboardReader]
/// 内部复用同一套 `toBase64()` 解码路径。
class _BytesImage implements Image {
  const _BytesImage(this.bytes);

  final Uint8List bytes;

  @override
  String toBase64() => 'data:image/png;base64,${base64Encode(bytes)}';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
