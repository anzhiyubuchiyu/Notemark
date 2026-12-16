import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/attachment_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final header in [40, 124]) {
    test('Windows 位图头 $header 字节，导入后像素颜色和方向正确', () async {
      // 上红下蓝。DIB 采用自底向上排列，DIBV5 采用自顶向下排列。
      final v5 = header == 124;
      final dib = ByteData(header + 8)
        ..setUint32(0, header, Endian.little)
        ..setInt32(4, 1, Endian.little)
        ..setInt32(8, v5 ? -2 : 2, Endian.little)
        ..setUint16(12, 1, Endian.little)
        ..setUint16(14, v5 ? 32 : 24, Endian.little)
        ..setUint32(20, 8, Endian.little)
        ..setUint32(header, v5 ? 0xffff0000 : 0x000000ff, Endian.little)
        ..setUint32(header + 4, v5 ? 0xff0000ff : 0x00ff0000, Endian.little);
      if (v5) {
        dib
          ..setUint32(16, 3, Endian.little)
          ..setUint32(40, 0x00ff0000, Endian.little)
          ..setUint32(44, 0x0000ff00, Endian.little)
          ..setUint32(48, 0x000000ff, Endian.little)
          ..setUint32(52, 0xff000000, Endian.little)
          ..setUint32(56, 0x73524742, Endian.little);
      }
      final bmp = clipboardDibToBmp(dib.buffer.asUint8List());
      final png = await clipboardImagePng(bmp!);
      expect(await clipboardImagePng(png), same(png));
      final codec = await ui.instantiateImageCodec(png);
      addTearDown(codec.dispose);
      final image = (await codec.getNextFrame()).image;
      addTearDown(image.dispose);
      expect(image.width, 1);
      expect(image.height, 2);
      final pixels = await image.toByteData();
      expect(Uint8List.sublistView(pixels!), [255, 0, 0, 255, 0, 0, 255, 255]);
    });
  }

  test('不完整的位图头、掩码和色表不能被当作像素', () {
    expect(clipboardDibToBmp(Uint8List(39)), isNull);
    final dib = ByteData(48)
      ..setUint32(0, 40, Endian.little)
      ..setUint16(14, 8, Endian.little);
    expect(clipboardDibToBmp(dib.buffer.asUint8List()), isNull);
    dib
      ..setUint16(14, 32, Endian.little)
      ..setUint32(16, 3, Endian.little);
    expect(clipboardDibToBmp(dib.buffer.asUint8List()), isNull);
  });
}
