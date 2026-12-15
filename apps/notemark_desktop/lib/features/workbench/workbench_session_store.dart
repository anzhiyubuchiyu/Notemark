import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

/// 工作台会话快照文件。
///
/// 会话文件只保存标签与分栏；恢复时直接读回上次落盘的内容。
class WorkbenchSessionStore {
  WorkbenchSessionStore(this.sessionFile);

  final File sessionFile;

  Future<WorkbenchSession?> loadSession() async {
    try {
      if (!await sessionFile.exists()) {
        return null;
      }
      final String raw = await sessionFile.readAsString();
      return WorkbenchTabsSessionCodec.decodeOrNull(raw);
    } on FileSystemException {
      return null;
    }
  }

  Future<void> save(WorkbenchSession session) async {
    try {
      await sessionFile.parent.create(recursive: true);
      await sessionFile.writeAsString(
        WorkbenchTabsSessionCodec.encode(session),
      );
    } on FileSystemException {
      // 会话写入失败不阻塞编辑；下次变更会重试。
    }
  }

  Future<void> clear() async {
    try {
      if (await sessionFile.exists()) {
        await sessionFile.delete();
      }
    } on FileSystemException {
      // 清理失败不影响启动。
    }
  }
}
