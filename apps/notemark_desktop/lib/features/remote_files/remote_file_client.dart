import 'dart:async';
import 'dart:io';

import 'remote_connection.dart';

/// 一个已建立的远端文件连接。
///
/// 界面只依赖这层抽象：浏览、上传、下载、建目录、删除都按远端路径操作，
/// 具体协议在实现里各自处理路径形式与错误信息。
abstract interface class RemoteFileClient {
  /// 列出 [path] 下的条目；目录在前、文件在后，按名称排序。
  Future<List<RemoteEntry>> list(String path);

  /// 把本地文件 [localPath] 上传到远端目录 [remotePath]（含文件名部分）。
  ///
  /// [onProgress] 回传已写入字节数；返回远端最终文件名。
  Future<String> upload(
    String localPath,
    String remotePath, {
    void Function(int bytes)? onProgress,
  });

  /// 把远端文件 [remotePath] 下载到本地 [localPath]。
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int bytes)? onProgress,
  });

  /// 在 [parent] 下新建目录 [name]；返回新目录的远端路径。
  Future<String> createDirectory(String parent, String name);

  /// 删除远端条目；目录要求为空，避免误删整棵树。
  Future<void> delete(String path, {required bool isDirectory});

  /// 连接成功后实际进入的目录。
  String get homePath;

  /// 关闭连接并释放底层资源。
  Future<void> close();
}

/// 支持断点续传的客户端能力。
///
/// 网络抖动会中断一次长传输：能续传的协议从这里接着已写入的偏移量继续，
/// 不必把几 GB 的文件重传一遍。不具备这个能力的实现（SMB 的 UNC 写入、
/// FTP 的老式实现）不实现本接口，上传层会退回整段重试。
abstract interface class RemoteTransferResume {
  /// 远端文件当前大小；读取失败返回 null（视为不可续传）。
  Future<int?> remoteSize(String path);

  /// 从 [startOffset] 起把本地文件追加写入远端 [remotePath]。
  ///
  /// [startOffset] 为 0 时等同一次普通上传（会截断远端同名文件）；
  /// 非 0 时保留远端已存在的字节，只写后面的部分。
  /// [onProgress] 回传本次传输累计写入的字节数（含 [startOffset]）。
  Future<String> uploadResumable(
    String localPath,
    String remotePath, {
    int startOffset = 0,
    void Function(int bytes)? onProgress,
  });

  /// 从远端 [remotePath] 的 [startOffset] 处继续下载并追加写入本地文件。
  ///
  /// [onProgress] 回传本次传输累计写入的字节数（含 [startOffset]）。
  Future<void> downloadResumable(
    String remotePath,
    String localPath, {
    int startOffset = 0,
    void Function(int bytes)? onProgress,
  });
}

/// 远端交互失败：带上可直接展示给用户的中文说明。
class RemoteFileException implements Exception {
  const RemoteFileException(this.message, {this.detail});

  final String message;

  /// 原始错误文本，展开「详情」时展示。
  final String? detail;

  @override
  String toString() => detail == null ? message : '$message（$detail）';
}

/// 本地临时目录：上传下载都在这里落地，避免占用空间附件目录。
Directory remoteScratchDirectory() {
  final Directory directory = Directory(
    '${Directory.systemTemp.path}${Platform.pathSeparator}notemark-remote-files',
  );
  if (!directory.existsSync()) {
    directory.createSync(recursive: true);
  }
  return directory;
}

/// 把异常统一折算成 [RemoteFileException]，避免界面里出现英文堆栈。
RemoteFileException describeFailure(Object error, {required String action}) {
  if (error is RemoteFileException) return error;
  if (error is SocketException) {
    return RemoteFileException(
      '$action失败：无法连接远端主机，请检查地址、端口与网络。',
      detail: error.message,
    );
  }
  if (error is TimeoutException) {
    return RemoteFileException('$action失败：连接超时，请稍后重试。');
  }
  if (error is FileSystemException) {
    return RemoteFileException('$action失败：本地文件读写失败。', detail: error.message);
  }
  return RemoteFileException('$action失败。', detail: '$error');
}

/// 目录在前、文件在后，同类按名称不区分大小写排序。
int compareRemoteEntries(RemoteEntry a, RemoteEntry b) {
  if (a.isDirectory != b.isDirectory) return a.isDirectory ? -1 : 1;
  return a.name.toLowerCase().compareTo(b.name.toLowerCase());
}
