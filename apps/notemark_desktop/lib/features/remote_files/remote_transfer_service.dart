import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import 'remote_connection.dart';
import 'remote_file_client.dart';
import 'remote_files_providers.dart';

final remoteTransferServiceProvider = Provider(
  (ref) => RemoteTransferService(ref.watch(remoteTransfersProvider.notifier)),
);

/// 用户选择目标路径，后台操作由调用方限制工作目录并独占新文件。
/// 两种入口共用任务队列、客户端、进度和失败处理。
class RemoteTransferService {
  RemoteTransferService(this._tasks);
  final RemoteTransfersController _tasks;

  Future<int> transfer({
    required RemoteFileClient client,
    required RemoteTransferDirection direction,
    required String localPath,
    required String remotePath,
    int? size,
    String? sourceLabel,
    bool exclusiveUpload = false,
    bool Function()? allowed,
    void Function(int bytes)? onProgress,
    Future<void> Function()? verifyDownload,
  }) async {
    final upload = direction == RemoteTransferDirection.upload;
    final file = File(localPath);
    final total = upload
        ? await file.length()
        : size ??
              (client is RemoteTransferResume
                  ? await (client as RemoteTransferResume).remoteSize(
                      remotePath,
                    )
                  : null);
    final id = _tasks.begin(
      direction: direction,
      name: sourceLabel == null
          ? p.basename(localPath)
          : '$sourceLabel · ${p.basename(localPath)}',
      totalBytes: total ?? 0,
    );
    void check() {
      if (allowed?.call() == false) {
        throw const RemoteFileException('操作已取消或主机权限已变化。');
      }
    }

    var transferred = 0;
    final timer = Stopwatch()..start();
    void report(int value) {
      check();
      if (value == transferred) return;
      transferred = value;
      if (timer.elapsedMilliseconds >= 80 || value == total) {
        _tasks.update(id, transferred: value);
        timer.reset();
      }
      onProgress?.call(value);
    }

    try {
      check();
      if (upload && exclusiveUpload) {
        if (client is! RemoteExclusiveUpload) {
          throw const RemoteFileException('此连接不支持排他创建文件。');
        }
        await (client as RemoteExclusiveUpload).uploadNew(
          localPath,
          remotePath,
          onProgress: report,
        );
      } else if (client is RemoteTransferResume) {
        final resumable = client as RemoteTransferResume;
        var offset = 0;
        for (var attempt = 0; attempt < 3; attempt++) {
          check();
          try {
            if (upload) {
              await resumable.uploadResumable(
                localPath,
                remotePath,
                startOffset: offset,
                onProgress: report,
              );
            } else {
              await resumable.downloadResumable(
                remotePath,
                localPath,
                startOffset: offset,
                onProgress: report,
              );
            }
            break;
          } catch (_) {
            check();
            if (attempt == 2) rethrow;
            // 只对本次传输实际写过的内容续传，已有同名文件不代表传输完成。
            final length = upload
                ? await resumable.remoteSize(remotePath)
                : await file.exists()
                ? await file.length()
                : null;
            offset =
                length != null &&
                    length > 0 &&
                    length <= transferred &&
                    (total == null || length < total)
                ? length
                : 0;
            await Future<void>.delayed(
              Duration(milliseconds: 400 * (attempt + 1)),
            );
          }
        }
      } else if (upload) {
        await client.upload(localPath, remotePath, onProgress: report);
      } else {
        await client.download(remotePath, localPath, onProgress: report);
      }
      check();
      final bytes = upload ? total! : await file.length();
      if (total != null && bytes != total) {
        throw const RemoteFileException('传输未完成，文件长度不符。');
      }
      if (!upload) await verifyDownload?.call();
      check();
      _tasks.update(id, transferred: bytes, totalBytes: bytes, completed: true);
      return bytes;
    } catch (error) {
      final failure = describeFailure(error, action: direction.label);
      _tasks.fail(id, failure.message);
      throw failure;
    }
  }
}
