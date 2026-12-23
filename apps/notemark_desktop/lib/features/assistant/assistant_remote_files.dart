import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../remote_files/remote_connection.dart';
import '../remote_files/remote_file_client.dart';
import '../remote_files/remote_files_providers.dart';
import '../remote_files/remote_transfer_service.dart';
import '../terminal/terminal_providers.dart';

/// 工具调用仅持有自己的文件客户端。不得切换用户页面中的当前连接或目录。
Future<Map<String, dynamic>> runAssistantRemoteFile(
  Ref ref,
  Map<String, dynamic> args, {
  required String workspace,
  required bool Function() allowed,
}) async {
  final id = '${args['hostId'] ?? ''}'.trim();
  final action = args['action'];
  final remotePath = '${args['remotePath'] ?? ''}';
  final localPath = '${args['localPath'] ?? ''}';
  final expectedHash = '${args['sha256'] ?? ''}'.trim().toLowerCase();
  Map<String, dynamic> failure(String message) => {
    'ok': false,
    'error': message,
    'retriable': false,
  };
  if (id.isEmpty || !const {'list', 'upload', 'download'}.contains(action)) {
    return failure('需要有效的 hostId 和 action。');
  }
  if (action != 'list' &&
      (remotePath.trim().isEmpty || remotePath.endsWith('/'))) {
    return failure('remotePath 必须包含远端文件名。');
  }
  if (expectedHash.isNotEmpty &&
      (action != 'download' ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedHash))) {
    return failure('sha256 仅用于下载校验，须为 64 位十六进制字符串。');
  }
  const denied = '远程操作已取消、主机配置已变更或未授权。';
  if (!allowed()) return failure(denied);
  final repository = ref.read(sshHostRepositoryProvider);
  final host = (await repository.loadHosts())
      .where((h) => h.id == id)
      .singleOrNull;
  if (host == null || !host.allowAiAccess || !allowed() || !ref.mounted) {
    return failure(denied);
  }
  var revoked = false;
  final subscription = ref.listen(sshHostsProvider, (_, next) {
    if (next.hasError ||
        (next.hasValue && !next.requireValue.any(host.sameConfiguration))) {
      revoked = true;
    }
  });
  bool active() => !revoked && ref.mounted && allowed();
  Future<void> checkHost() async {
    if (!active() ||
        !(await repository.loadHosts()).any(host.sameConfiguration) ||
        !active()) {
      throw const RemoteFileException(denied);
    }
  }

  RemoteFileClient? client;
  File? created;
  try {
    final local = action == 'list'
        ? null
        : await _workspaceFile(
            workspace,
            localPath,
            upload: action == 'upload',
          );
    if (!active()) return failure(denied);
    final request = await sshFileRequest(repository, host, allowed: active);
    await checkHost();
    client = await ref.read(remoteFileClientFactoryProvider)(request);
    await checkHost();
    final path = RemotePath.join(
      RemoteProtocol.sftp,
      client.homePath,
      remotePath,
    );
    final result = <String, dynamic>{
      'ok': true,
      'host_id': id,
      'remote_path': path,
    };
    if (action == 'list') {
      final entries = await client.list(path);
      await checkHost();
      final offset = ((args['offset'] as num?)?.toInt() ?? 0).clamp(
        0,
        entries.length,
      );
      final count = ((args['count'] as num?)?.toInt() ?? 100).clamp(1, 200);
      final end = (offset + count).clamp(0, entries.length);
      return {
        ...result,
        'entries': [
          for (final entry in entries.getRange(offset, end))
            {
              'name': entry.name,
              'is_directory': entry.isDirectory,
              'size': ?entry.size,
              'modified_ms': ?entry.modifiedMs,
            },
        ],
        if (end < entries.length) 'next_offset': end,
      };
    }

    final download = action == 'download';
    if (download) created = await local!.create(exclusive: true);
    final progress = <int>[];
    final bytes = await ref
        .read(remoteTransferServiceProvider)
        .transfer(
          client: client,
          localPath: local!.path,
          remotePath: path,
          direction: download
              ? RemoteTransferDirection.download
              : RemoteTransferDirection.upload,
          sourceLabel: 'AI · ${host.displayName}',
          exclusiveUpload: !download,
          allowed: active,
          onProgress: (bytes) {
            if (progress.length < 64) {
              progress.add(bytes);
            } else {
              progress.last = bytes;
            }
          },
          verifyDownload: () async {
            final hash = (await sha256.bind(local.openRead()).single)
                .toString();
            if (expectedHash.isNotEmpty && hash != expectedHash) {
              throw const RemoteFileException('文件 SHA-256 校验失败。');
            }
            result['sha256'] = hash;
            await checkHost();
          },
        );
    created = null;
    return {
      ...result,
      'local_path': localPath,
      'bytes': bytes,
      'progress_bytes': progress,
    };
  } on RemoteFileException catch (error) {
    return failure(error.message);
  } on FileSystemException {
    return failure('请检查工作目录、源文件和目标路径，已有文件不会覆盖。');
  } catch (_) {
    return failure('远程文件操作未完成，请核对主机信任、登录方式和文件路径。');
  } finally {
    subscription.close();
    try {
      if (created != null && await created.exists()) await created.delete();
    } finally {
      await client?.close();
    }
  }
}

Future<File> _workspaceFile(
  String workspace,
  String path, {
  required bool upload,
}) async {
  const invalid = RemoteFileException('本地路径必须指向工作目录内的文件。');
  if (workspace.trim().isEmpty ||
      path.trim().isEmpty ||
      p.isAbsolute(path) ||
      path.contains(':') ||
      p.split(path).contains('..') ||
      p.basename(path) == '.') {
    throw invalid;
  }
  final root = await Directory(workspace).resolveSymbolicLinks();
  final parent = await Directory(p.join(root, p.dirname(path)))
      .resolveSymbolicLinks();
  final file = File(p.join(parent, p.basename(path)));
  if (!p.isWithin(root, file.path)) throw invalid;
  if (!upload) return file;
  final real = await file.resolveSymbolicLinks();
  if (!p.isWithin(root, real) ||
      await FileSystemEntity.type(real) != FileSystemEntityType.file) {
    throw invalid;
  }
  return File(real);
}
