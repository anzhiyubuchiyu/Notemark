import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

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
  int fileReads = 0;
  int imageReads = 0;
  int formatReads = 0;
  bool busy = false;
  bool imageBusy = false;
  native.ClipboardData? merged;
  native.ClipboardData? retry;
  List<String> paths = const <String>[];
  native.Image? image;

  @override
  bool isSupported() => true;

  @override
  bool hasFilePaths() => paths.isNotEmpty;

  @override
  bool hasImage() => image != null;

  @override
  bool hasFormat(String format) => image != null && format == 'PNG';

  @override
  Future<native.ClipboardData> readAsync() async {
    reads++;
    if (busy) throw StateError('剪贴板被占用');
    if (merged != null) return merged!;
    if (reads > 1 && retry != null) return retry!;
    throw StateError('当前无法读取全部格式');
  }

  @override
  Future<List<String>> readFilePathsAsync() async {
    fileReads++;
    if (busy) throw StateError('剪贴板被占用');
    return paths;
  }

  @override
  Future<native.Image?> readImageAsync() async {
    imageReads++;
    if (busy || imageBusy) throw StateError('剪贴板被占用');
    return image;
  }

  @override
  Future<String?> readTextAsync() async {
    if (busy) throw StateError('剪贴板被占用');
    return '单独读取的文本';
  }

  @override
  void readFormatBase64(String format, void Function(bool, String?) callback) {
    formatReads++;
    callback(!busy, null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PngAliasClipboard extends _Clipboard {
  @override
  bool hasFormat(String format) => format == 'PNG' || format == 'image/png';

  @override
  void readFormatBase64(String format, void Function(bool, String?) callback) {
    // 主格式未回调，别名仍能提供 PNG 字节。
    if (format == 'image/png') callback(true, 'iVBORw0KGgo=');
  }
}

void main() {
  test('Windows 仅有原生位图时，Agent 附件与提问面板均能取到完整 PNG', () async {
    // 只替换剪贴板数据源，图片编码使用应用实际加载的 nativeapi。
    final image = native.Image.fromBase64(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIA'
      'AAUAAen63NgAAAAASUVORK5CYII=',
    )!;
    addTearDown(image.dispose);
    final clipboard = _Clipboard()..merged = native.ClipboardData(image: image);
    int imports = 0;
    final reader = RichClipboardReader(
      clipboard: clipboard,
      importImage: (bytes) async {
        imports++;
        final codec = await ui.instantiateImageCodec(bytes);
        addTearDown(codec.dispose);
        final frame = await codec.getNextFrame();
        addTearDown(frame.image.dispose);
        expect(frame.image.width, 1);
        expect(frame.image.height, 1);
        return '截图.png';
      },
    );
    expect((await reader.read())?.imageSource, '截图.png');
    expect(imports, 1);
    final bytes = await reader.readImageBytes();
    expect(bytes, isNotNull);
    expect(bytes!.sublist(bytes.length - 8), <int>[
      0x49,
      0x45,
      0x4e,
      0x44,
      0xae,
      0x42,
      0x60,
      0x82,
    ]);
  }, skip: !Platform.isWindows);

  test('合并读取只有文本时，优先取回已提供的文件，不等待图片格式', () async {
    final String path = File('pubspec.yaml').absolute.path;
    final clipboard = _Clipboard()
      ..merged = native.ClipboardData(text: '文件说明', html: '<b>文件说明</b>')
      ..paths = <String>[path]
      ..image = _Bitmap();
    final data = await RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => fail('文件存在时不应再导入位图'),
    ).read();
    expect(data?.filePaths, <String>[path]);
    expect(data?.text, '文件说明');
    expect(data?.html, '<b>文件说明</b>');
    expect(clipboard.imageReads, 0);
    expect(clipboard.formatReads, 0);
  });

  test('合并读取只有 HTML 时，仍能取回位图并且只导入一次', () async {
    final clipboard = _Clipboard()
      ..merged = native.ClipboardData(html: '<img>')
      ..image = _Bitmap();
    int imports = 0;
    final data = await RichClipboardReader(
      clipboard: clipboard,
      importImage: (bytes) async {
        imports++;
        expect(bytes, <int>[1, 2, 3]);
        return 'pasted.png';
      },
    ).read();
    expect(data?.imageSource, 'pasted.png');
    expect(data?.html, '<img>');
    expect(imports, 1);
  });

  test('普通文本不额外读取文件或位图', () async {
    final clipboard = _Clipboard()..merged = native.ClipboardData(text: '正文');
    final data = await RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => null,
    ).read();
    expect(data?.text, '正文');
    expect(clipboard.reads, 1);
    expect(clipboard.fileReads, 0);
    expect(clipboard.imageReads, 0);
    expect(clipboard.formatReads, 0);
  });

  testWidgets('PNG 回调缺失时仍能从 image/png 取回截图', (tester) async {
    final clipboard = _PngAliasClipboard()
      ..merged = native.ClipboardData(text: '说明');
    final pending = RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => '截图.png',
    ).read();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect((await pending)?.imageSource, '截图.png');
  });

  testWidgets('剪贴板占用 100 毫秒后释放，单次粘贴仍能拿到文件', (tester) async {
    final String path = File('pubspec.yaml').absolute.path;
    final clipboard = _Clipboard()
      ..busy = true
      ..paths = <String>[path];
    final pending = RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => null,
    ).read();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    clipboard.busy = false;
    await tester.pump(const Duration(milliseconds: 400));
    expect((await pending)?.filePaths, <String>[path]);
  });

  testWidgets('文件列表为空、仅位图读取暂时失败时，重试取回截图', (tester) async {
    final clipboard = _Clipboard()
      ..image = _Bitmap()
      ..imageBusy = true;
    final pending = RichClipboardReader(
      clipboard: clipboard,
      importImage: (_) async => '截图.png',
    ).read();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    clipboard.imageBusy = false;
    await tester.pump(const Duration(milliseconds: 400));
    expect((await pending)?.imageSource, '截图.png');
    expect(clipboard.fileReads, 1);
  });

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
    expect(clipboard.formatReads, 0, reason: '已有文件，不应再等待 PNG 回调');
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
    expect(
      RichClipboardReader.decodeBase64Image('data:image/png;base64,'),
      isNull,
    );
    expect(RichClipboardReader.decodeBase64Image('***'), isNull);
  });
}
