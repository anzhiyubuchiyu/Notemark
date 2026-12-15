import 'dart:io';

import 'package:path/path.dart' as p;

/// 在系统文件管理器中定位并选中一个本地路径。
///
/// 文件：打开所在文件夹并选中该项；目录：直接打开该目录。
/// 与"用默认程序打开文件"不同：这里只负责在文件管理器里定位，不会运行文件本身。
Future<void> revealInFileManager(String path) async {
  final String target = path.trim();
  if (target.isEmpty) return;
  final bool isDirectory = Directory(target).existsSync();
  if (Platform.isWindows) {
    await Process.start('explorer.exe', <String>[
      if (!isDirectory) '/select,',
      target,
    ], mode: ProcessStartMode.detached);
    return;
  }
  if (Platform.isMacOS) {
    await Process.start('open', <String>[
      if (!isDirectory) '-R',
      target,
    ], mode: ProcessStartMode.detached);
    return;
  }
  await Process.start('xdg-open', <String>[
    isDirectory ? target : p.dirname(target),
  ], mode: ProcessStartMode.detached);
}
