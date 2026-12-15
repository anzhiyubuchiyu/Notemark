import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' as native;
import 'package:notemark_desktop/infrastructure/rich_clipboard_reader.dart';

class _Bitmap implements native.Image {
  @override
  String toBase64() => 'data:image/png;base64,AQID';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Clipboard implements native.Clipboard {
  int reads = 0;
  native.ClipboardData? retry;
  List<String> paths = const <String>[];
  native.Image? image;

  @override
  bool isSupported() => true;

  @override
  Future<native.ClipboardData> readAsync() async {
    reads++;
    if (reads > 1 && retry != null) return retry!;
    throw StateError('当前无法读取全部格式');
  }

  @override
  Future<List<String>> readFilePathsAsync() async => paths;

  @override
  Future<native.Image?> readImageAsync() async => image;

  @override
  Future<String?> readTextAsync() async => '单独读取的文本';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('混合读取失败时可单独取回截图，且只导入一次', () async {
    final clipboard = _Clipboard()..image = _Bitmap();
    int imports = 0;
    final reader = RichClipboardReader(
      clipboard: clipboard,
      importImage: (bytes) async {
        imports++;
        expect(bytes, <int>[1, 2, 3]);
        return 'pasted.png';
      },
    );
    expect((await reader.read())?.imageSource, 'pasted.png');
    expect(imports, 1);
    expect(await reader.readImageBytes(), <int>[1, 2, 3]);
  });

  test('剪贴板首次被占用时重试并保留文件优先级', () async {
    final String path = File('pubspec.yaml').absolute.path;
    final clipboard = _Clipboard()
      ..retry = native.ClipboardData(
        filePaths: <String>[path],
        text: '同时存在的文本',
      );
    final reader = RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => null,
    );
    final data = await reader.read();
    expect(data?.filePaths, <String>[path]);
    expect(clipboard.reads, 2);
  });

  test('混合格式读取失败仍能分别粘贴文件、提问图片和纯文本', () async {
    final Directory temp = await Directory.systemTemp.createTemp(
      'clipboard_test_',
    );
    addTearDown(() => temp.delete(recursive: true));
    final File image = await File('${temp.path}/图像.png')
        .writeAsBytes(<int>[1, 2, 3]);
    final clipboard = _Clipboard()..paths = <String>[image.path];
    final reader = RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => null,
    );
    expect((await reader.read())?.filePaths, <String>[image.path]);
    expect(await reader.readImageBytes(), <int>[1, 2, 3]);
    clipboard.paths = <String>[];
    expect((await reader.read())?.text, '单独读取的文本');
  });

  test('图片路径识别覆盖常见格式且大小写不敏感', () {
    for (final String path in <String>[
      'C:/tmp/shot.png',
      'C:/tmp/photo.JPG',
      'C:/tmp/photo.jpeg',
      'C:/tmp/anim.webp',
      'C:/tmp/anim.GIF',
    ]) {
      expect(
        RichClipboardReader.isImagePath(path),
        isTrue,
        reason: '$path 应被当作图片',
      );
    }
  });

  test('非图片路径与无扩展名不当作图片', () {
    for (final String path in <String>[
      'C:/tmp/report.pdf',
      'C:/tmp/notes.md',
      'C:/tmp/archive.zip',
      'C:/tmp/no-extension',
      'C:/tmp/trailing.',
    ]) {
      expect(
        RichClipboardReader.isImagePath(path),
        isFalse,
        reason: '$path 不应被当作图片',
      );
    }
  });

  test('位图 base64 兼容 data URI 前缀', () {
    final List<int> png = <int>[137, 80, 78, 71, 13, 10, 26, 10];
    final String raw = base64Encode(png);
    expect(
      RichClipboardReader.decodeBase64Image('data:image/png;base64,$raw'),
      png,
      reason: 'nativeapi Image.toBase64() 返回带 data:image/png;base64, 前缀的 URI',
    );
    expect(
      RichClipboardReader.decodeBase64Image(raw),
      png,
      reason: '纯 base64 仍然可以解码',
    );
  });

  test('空值与非法 base64 返回 null 而不抛异常', () {
    expect(RichClipboardReader.decodeBase64Image(null), isNull);
    expect(RichClipboardReader.decodeBase64Image(''), isNull);
    expect(RichClipboardReader.decodeBase64Image('data:image/png;base64,'), isNull);
    expect(RichClipboardReader.decodeBase64Image('***'), isNull);
  });
}
