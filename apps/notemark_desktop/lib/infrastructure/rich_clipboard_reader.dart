import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:nativeapi/nativeapi.dart' show Clipboard, ClipboardData, Image;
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
    final ClipboardData? data = await _readClipboard();
    // 文件优先。已有可用路径时，不等待无关的图片格式回调。
    final List<String> files = <String>[
      for (final String path in data?.filePaths ?? const <String>[])
        if (File(path).existsSync()) path,
    ];
    if (files.isNotEmpty) {
      return RichClipboardData(
        filePaths: files,
        text: data?.text,
        html: data?.html,
      );
    }

    final Uint8List? bytes = await _readBitmap(data?.image);
    if (bytes != null) {
      final String? path = await importImage(bytes);
      if (path == null) return null;
      return RichClipboardData(
        imageSource: path,
        text: data?.text,
        html: data?.html,
      );
    }

    if (data == null) return null;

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
    final ClipboardData? data = await _readClipboard();
    final Uint8List? bitmap = await _readBitmap(data?.image);
    if (bitmap != null) return bitmap;
    if (data == null) return null;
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

  /// 先用剪贴板返回的位图或注册格式 PNG，再从原生位图恢复缺失的 PNG。
  Future<Uint8List?> _readBitmap(Image? image) async {
    final Uint8List? existing = decodeBase64Image(image?.toBase64());
    if (existing != null && existing.isNotEmpty) return existing;
    for (final String format in _bitmapFormats) {
      if (!_mayHave(() => clipboard.hasFormat(format))) continue;
      final String? encoded = await _tryRead(() => _readFormatBase64(format));
      final Uint8List? bytes = decodeBase64Image(encoded);
      if (bytes != null && _looksLikeImage(bytes)) return bytes;
    }
    if (image == null || !Platform.isWindows) return null;
    return _tryRead(() => _exportWindowsPng(image));
  }

  /// nativeapi 0.6.3 的 Windows Image.toBase64() 会截掉最后一个字符，
  /// 丢失的可能是数据而非填充。仅有 DIB 时从同一位图直接导出 PNG。
  static Future<Uint8List?> _exportWindowsPng(Image image) async {
    final directory = await Directory.systemTemp.createTemp('notemark-clip-');
    try {
      final file = File('${directory.path}/bitmap.png');
      if (!image.saveToFile(file.path)) return null;
      final bytes = await file.readAsBytes();
      return _looksLikeImage(bytes) ? bytes : null;
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // 临时文件清理失败不丢弃已读取的图片。
      }
    }
  }

  /// nativeapi 只提供回调式读取，这里包装成 Future。
  Future<String?> _readFormatBase64(String format) async {
    final Completer<String?> completer = Completer<String?>();
    clipboard.readFormatBase64(format, (bool ok, String? value) {
      if (!completer.isCompleted) {
        completer.complete(ok ? value : null);
      }
    });
    // 个别格式可能没有回调，不能让输入框一直处于粘贴中。
    return completer.future.timeout(const Duration(seconds: 1));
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

  /// 合并与分格式读取共用超时，原生库不可用时直接返回。
  Future<ClipboardData?> _readClipboard() async {
    try {
      if (!clipboard.isSupported()) return null;
      return await _readAvailable().timeout(const Duration(seconds: 5));
    } on Object {
      return null;
    }
  }

  Future<ClipboardData?> _readAvailable() async {
    ClipboardData? textData;
    for (int attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
      final ClipboardData? data = await _tryRead(clipboard.readAsync);
      if (data == null) continue;
      if (data.filePaths.isNotEmpty || data.image != null) return data;
      if ((data.text?.isNotEmpty ?? false) ||
          (data.html?.isNotEmpty ?? false)) {
        // 合并读取可能只拿到文本表示，不能据此判定剪贴板没有附件。
        if (!_mayHave(() => clipboard.hasFilePaths() || clipboard.hasImage())) {
          return data;
        }
        textData = data;
        break;
      }
    }

    final List<String> paths =
        await _tryRead(clipboard.readFilePathsAsync, retryBusy: true) ??
        const <String>[];
    final Image? image = paths.isEmpty
        ? await _tryRead(clipboard.readImageAsync, retryBusy: true)
        : null;
    if (paths.isNotEmpty || image != null) {
      return ClipboardData(
        filePaths: paths,
        image: image,
        text: textData?.text,
        html: textData?.html,
        rtf: textData?.rtf,
      );
    }
    if (textData != null) return textData;
    final String? text = await _tryRead(clipboard.readTextAsync);
    return text == null || text.isEmpty ? null : ClipboardData(text: text);
  }

  static bool _mayHave(bool Function() probe) {
    try {
      return probe();
    } on Object {
      // 后端无法探测格式时，仍允许按格式读取。
      return true;
    }
  }

  static Future<T?> _tryRead<T>(
    Future<T?> Function() read, {
    bool retryBusy = false,
  }) async {
    // nativeapi 在 Windows 打不开剪贴板时抛 StateError。只重试失败的格式，
    // 成功返回的空列表或 null 表示没有该格式，不必等待。
    const List<int> delays = <int>[80, 160];
    for (int attempt = 0; ; attempt++) {
      try {
        return await read();
      } on StateError {
        if (!retryBusy || attempt >= delays.length) return null;
        await Future<void>.delayed(Duration(milliseconds: delays[attempt]));
      } on Object {
        return null;
      }
    }
  }
}
