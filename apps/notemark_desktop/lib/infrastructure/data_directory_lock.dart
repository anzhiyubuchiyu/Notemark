import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:notemark_core/notemark_core.dart';

/// 数据目录锁：防止两个进程同时写同一数据根。
class DataDirectoryLock {
  DataDirectoryLock._(this._file, this._handle);

  final File _file;
  final RandomAccessFile _handle;

  static Future<DataDirectoryLock> acquire(String root) async {
    final Directory directory = Directory(root);
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    final File file = File(p.join(root, 'app.lock'));
    final RandomAccessFile handle = await file.open(mode: FileMode.append);
    try {
      await handle.lock(FileLock.exclusive);
    } on FileSystemException catch (error) {
      await handle.close();
      throw SpaceFailure(
        'data_directory_locked',
        '数据目录已被其他实例占用：$root',
        cause: error,
      );
    }
    return DataDirectoryLock._(file, handle);
  }

  Future<void> release() async {
    try {
      await _handle.unlock();
    } on FileSystemException {
      // 进程退出时由操作系统释放。
    }
    await _handle.close();
    if (_file.existsSync()) {
      try {
        await _file.delete();
      } on FileSystemException {
        // 忽略。
      }
    }
  }
}
