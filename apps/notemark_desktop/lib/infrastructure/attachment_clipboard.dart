import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:html/parser.dart' as html;
import 'package:win32/win32.dart';

import 'rich_clipboard_reader.dart';

typedef AttachmentClipboardData = ({
  List<String> files,
  Uint8List? image,
  String? text,
});

Future<Uint8List?> readQuestionImage() async {
  final data = await readAttachmentClipboard();
  if (data.image != null) return data.image;
  for (final path in data.files.where(RichClipboardReader.isImagePath)) {
    final file = File(path);
    if (await file.exists()) return clipboardImagePng(await file.readAsBytes());
  }
  return null;
}

/// 文件优先，其次是图片，纯文本保留光标处粘贴的语义。
Future<AttachmentClipboardData> readAttachmentClipboard() async {
  if (!Platform.isWindows) {
    Uint8List? image;
    final data = await RichClipboardReader(
      importImage: (bytes) async {
        image = bytes;
        return 'pasted.png';
      },
    ).read();
    return (
      files: data?.filePaths ?? const <String>[],
      image: image,
      text: data?.text,
    );
  }
  // 部分应用在 GetClipboardData 时才生成位图。整个读取过程在同一后台线程
  // 同步完成，关掉剪贴板后再处理格式，不依赖宿主窗口的异步消息回调。
  final snapshot = await Isolate.run(_readWindowsClipboard);
  final bytes = snapshot.image;
  if (bytes == null) return snapshot;
  return (
    files: snapshot.files,
    image: await clipboardImagePng(bytes),
    text: snapshot.text,
  );
}

int _format(String name) =>
    using((arena) => RegisterClipboardFormat(arena.pcwstr(name)).value);

Uint8List? _bytes(int format) {
  if (format == 0 || !IsClipboardFormatAvailable(format).value) return null;
  final memory = HGLOBAL(GetClipboardData(format).value);
  if (memory == nullptr) return null;
  final size = GlobalSize(memory).value;
  if (size == 0) return null;
  final pointer = GlobalLock(memory).value;
  if (pointer == nullptr) return null;
  try {
    return Uint8List.fromList(pointer.cast<Uint8>().asTypedList(size));
  } finally {
    GlobalUnlock(memory);
  }
}

List<String> _filePaths() {
  if (!IsClipboardFormatAvailable(CF_HDROP).value) return const [];
  final drop = HDROP(GetClipboardData(CF_HDROP).value);
  if (drop == nullptr) return const [];
  final count = DragQueryFile(drop, 0xffffffff, null, 0);
  return using((arena) {
    final paths = <String>[];
    for (int i = 0; i < count; i++) {
      final size = DragQueryFile(drop, i, null, 0);
      if (size == 0) continue;
      final buffer = arena.pwstrBuffer(size + 1);
      if (DragQueryFile(drop, i, buffer, size + 1) > 0) {
        paths.add(buffer.toDartString());
      }
    }
    return paths;
  });
}

AttachmentClipboardData _readWindowsClipboard() {
  for (final delay in [0, 20, 50, 100, 160]) {
    if (delay != 0) sleep(Duration(milliseconds: delay));
    if (!OpenClipboard(null).value) continue;
    List<String> files;
    Uint8List? image;
    Uint8List? dib;
    Uint8List? plain;
    Uint8List? markup;
    try {
      files = _filePaths();
      if (files.isEmpty) {
        for (final name in [
          'PNG',
          'image/png',
          'JFIF',
          'image/jpeg',
          'image/webp',
        ]) {
          image = _bytes(_format(name));
          if (image != null) break;
        }
        if (image == null) {
          dib = _bytes(CF_DIBV5) ?? _bytes(CF_DIB);
        }
        if (image == null && dib == null) {
          plain = _bytes(CF_UNICODETEXT);
          if (plain == null || plain.length <= 2) {
            markup =
                _bytes(_format('HTML Format')) ?? _bytes(_format('text/html'));
          }
        }
      }
    } finally {
      CloseClipboard();
    }
    String? text;
    if (plain != null) {
      final units = Uint16List.view(
        plain.buffer,
        plain.offsetInBytes,
        plain.length ~/ 2,
      );
      final end = units.indexOf(0);
      text = String.fromCharCodes(units, 0, end < 0 ? units.length : end);
    }
    if (dib != null) image = clipboardDibToBmp(dib);
    if (markup != null) {
      final fragment = html.parseFragment(
        utf8.decode(markup, allowMalformed: true),
      );
      final src = fragment.querySelector('img')?.attributes['src'];
      if (src != null &&
          src.startsWith('data:image/') &&
          src.contains(';base64,')) {
        image = RichClipboardReader.decodeBase64Image(src);
      }
    }
    return (files: files, image: image, text: text);
  }
  throw const FileSystemException('剪贴板正被占用，请稍后重试。');
}

/// Windows DIB 不带 14 字节文件头。保留位图的方向、色表及通道掩码，
/// 将像素解析交给 Flutter 图像解码器。
Uint8List? clipboardDibToBmp(Uint8List dib) {
  if (dib.length < 40) return null;
  final info = ByteData.sublistView(dib);
  final header = info.getUint32(0, Endian.little);
  final bits = info.getUint16(14, Endian.little);
  final compression = info.getUint32(16, Endian.little);
  if (header < 40 || header > dib.length || bits > 32 || bits == 0) return null;
  final colors = info.getUint32(32, Endian.little);
  final palette = colors == 0 && bits <= 8 ? 1 << bits : colors;
  final masks = header == 40
      ? switch (compression) {
          3 => 12,
          6 => 16,
          _ => 0,
        }
      : 0;
  final offset = header + masks + palette * 4;
  if (offset >= dib.length) return null;
  final bmp = Uint8List(dib.length + 14);
  ByteData.sublistView(bmp)
    ..setUint16(0, 0x4d42, Endian.little)
    ..setUint32(2, bmp.length, Endian.little)
    ..setUint32(10, offset + 14, Endian.little);
  bmp.setRange(14, bmp.length, dib);
  return bmp;
}

Future<Uint8List> clipboardImagePng(Uint8List bytes) async {
  if (bytes.length >= 20 &&
      ByteData.sublistView(bytes).getUint64(0) == 0x89504e470d0a1a0a &&
      ByteData.sublistView(bytes).getUint32(bytes.length - 8) == 0x49454e44) {
    return bytes;
  }
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('无法读取剪贴板图片');
      return Uint8List.sublistView(data);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}
