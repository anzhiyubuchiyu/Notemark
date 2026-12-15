import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:notemark_desktop/infrastructure/rich_clipboard_reader.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

/// 剪贴板里既没有 CF_HDROP 也没有位图，但存在注册格式 PNG 的字节。
/// nativeapi 的合并读取（readAsync）会因为「所有可识别格式都为空」判定整单失败，
/// 这时必须按格式单独取回注册图片，否则用户粘贴的图片附件会丢失。
class _PngFormatOnlyClipboard implements native.Clipboard {
  final Uint8List pngBytes;
  int mergedReads = 0;

  _PngFormatOnlyClipboard(this.pngBytes);

  @override
  bool isSupported() => true;

  @override
  Future<native.ClipboardData> readAsync() async {
    mergedReads++;
    throw StateError('has no recognizable formats');
  }

  @override
  Future<List<String>> readFilePathsAsync() async => const <String>[];

  @override
  Future<native.Image?> readImageAsync() async => null;

  @override
  Future<String?> readTextAsync() async => null;

  @override
  void readFormatBase64(String format, void Function(bool, String?) callback) {
    if (format != 'PNG') {
      callback(true, null);
      return;
    }
    callback(true, 'data:application/octet-stream;base64,${_base64(pngBytes)}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoImageClipboard implements native.Clipboard {
  @override
  bool isSupported() => true;

  @override
  Future<native.ClipboardData> readAsync() =>
      Future.error(StateError('empty'));

  @override
  Future<List<String>> readFilePathsAsync() async => const <String>[];

  @override
  Future<native.Image?> readImageAsync() async => null;

  @override
  Future<String?> readTextAsync() async => null;

  @override
  void readFormatBase64(String format, void Function(bool, String?) callback) {
    callback(true, null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const List<int> _pngHeader = <int>[137, 80, 78, 71, 13, 10, 26, 10];
const String _alphabet =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';

String _base64(List<int> bytes) {
  final StringBuffer out = StringBuffer();
  for (int i = 0; i < bytes.length; i += 3) {
    final int a = bytes[i];
    final int b = i + 1 < bytes.length ? bytes[i + 1] : 0;
    final int c = i + 2 < bytes.length ? bytes[i + 2] : 0;
    final int n = (a << 16) | (b << 8) | c;
    out
      ..write(_alphabet[(n >> 18) & 63])
      ..write(_alphabet[(n >> 12) & 63])
      ..write(i + 1 < bytes.length ? _alphabet[(n >> 6) & 63] : '=')
      ..write(i + 2 < bytes.length ? _alphabet[n & 63] : '=');
  }
  return out.toString();
}

void main() {
  test('合并读取丢单时按 PNG 注册格式取回图片字节', () async {
    final Uint8List png = Uint8List.fromList(<int>[..._pngHeader, 1, 2, 3]);
    // 不依赖磁盘文件，图片字节来自剪贴板注册格式。
    final clipboard = _PngFormatOnlyClipboard(png);
    Uint8List? imported;
    final reader = RichClipboardReader(
      clipboard: clipboard,
      importImage: (Uint8List bytes) async {
        imported = bytes;
        return 'pasted.png';
      },
    );
    final RichClipboardData? data = await reader.read();
    expect(data?.imageSource, 'pasted.png');
    expect(imported, png);
    expect(clipboard.mergedReads, 2, reason: '合并读取仍应重试一次');
  });

  test('任何格式都取不到时 readImageBytes 返回 null', () async {
    final reader = RichClipboardReader(
      clipboard: _NoImageClipboard(),
      importImage: (_) async => null,
    );
    expect(await reader.readImageBytes(), isNull);
  });
}
