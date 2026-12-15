import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'remote_connection.dart';
import 'remote_file_client.dart';
import 'remote_trust_store.dart';

/// 连接 SFTP 需要的参数与回调。
class SftpConnectOptions {
  const SftpConnectOptions({
    required this.connection,
    required this.password,
    required this.trustStore,
    this.askTrust,
    this.askPassword,
  });

  final RemoteConnection connection;

  /// 已保存的口令；为空时由 [askPassword] 在服务器要求时询问。
  final String? password;

  final RemoteTrustStore trustStore;

  /// 首次连接或指纹变化时询问用户是否信任；返回 null 视为取消。
  final Future<RemoteHostTrust?> Function(
    String host,
    RemoteHostTrust offered, {
    required RemoteHostTrust? known,
  })?
  askTrust;

  /// 服务器要求口令但本地没有保存时调用；返回 null 视为放弃。
  final Future<String?> Function()? askPassword;
}

/// 基于 `dartssh2` 的 SFTP 客户端。
///
/// 主机密钥核验沿用应用自己的信任记录：首次连接把用户确认的指纹写进
/// `<数据根>/remote-files/trust`，之后只接受同一指纹，变化立即断开。
class SftpFileClient implements RemoteFileClient, RemoteTransferResume {
  SftpFileClient._(this._client, this._sftp, this._connection, this._home);

  final SSHClient _client;
  final SftpClient _sftp;
  final RemoteConnection _connection;
  final String _home;

  @override
  String get homePath => _home;

  /// 建立连接、核验指纹并进入 SFTP 子系统。
  static Future<SftpFileClient> connect(SftpConnectOptions options) async {
    final RemoteConnection connection = options.connection;
    final String host = connection.host.trim();
    if (host.isEmpty) {
      throw const RemoteFileException('主机地址为空，请先在连接设置里填写。');
    }

    final RemoteHostTrust? known = await options.trustStore.read(connection.id);
    RemoteHostTrust? offered;
    bool rejectReason = false;

    final SSHSocket socket;
    try {
      socket = await SSHSocket.connect(
        host,
        connection.port,
        timeout: const Duration(seconds: 15),
      );
    } catch (error) {
      throw describeFailure(error, action: '连接 ${connection.displayName}');
    }

    String? password = options.password;
    bool passwordDeclined = false;
    bool trustDeclined = false;

    final SSHClient client = SSHClient(
      socket,
      username: connection.loginName.isEmpty
          ? connection.userName.trim()
          : connection.loginName,
      onVerifyHostKey: (String type, Uint8List fingerprint) async {
        final RemoteHostTrust current = RemoteHostTrust(
          type: type,
          fingerprint: String.fromCharCodes(fingerprint),
        );
        offered = current;
        if (known != null) {
          // 已知主机只接受同一份指纹；变化说明可能被中间人替换。
          if (known == current) return true;
          rejectReason = true;
          return false;
        }
        final Future<RemoteHostTrust?> Function(
          String,
          RemoteHostTrust, {
          required RemoteHostTrust? known,
        })?
        ask = options.askTrust;
        if (ask == null) {
          // 没有交互入口（例如测试）时按拒绝处理，绝不静默信任。
          trustDeclined = true;
          return false;
        }
        final RemoteHostTrust? accepted = await ask(host, current, known: null);
        if (accepted == null) {
          trustDeclined = true;
          return false;
        }
        return true;
      },
      onPasswordRequest: () async {
        if (password != null && password!.isNotEmpty) {
          final String? used = password;
          password = null;
          return used;
        }
        final Future<String?> Function()? ask = options.askPassword;
        if (ask == null) {
          passwordDeclined = true;
          return null;
        }
        final String? typed = await ask();
        if (typed == null || typed.isEmpty) {
          passwordDeclined = true;
          return null;
        }
        return typed;
      },
    );

    try {
      await client.authenticated;
    } catch (error) {
      await client.close();
      if (trustDeclined) {
        throw RemoteFileException('已取消主机指纹确认，未连接 ${connection.displayName}。');
      }
      if (rejectReason) {
        throw RemoteFileException(
          '主机指纹与上次记录不一致，已阻止连接。'
          '若确属服务器换过密钥，请先在连接设置里清除主机信任。',
          detail: offered?.fingerprint,
        );
      }
      if (passwordDeclined) {
        throw RemoteFileException('未提供登录口令，连接 ${connection.displayName} 取消。');
      }
      throw describeFailure(error, action: '登录 ${connection.displayName}');
    }

    // 首次核验通过的指纹立即落盘，下次连接据此比对。
    final RemoteHostTrust? verified = offered;
    if (known == null && verified != null) {
      await options.trustStore.write(connection.id, verified);
    }

    final SftpClient sftp;
    try {
      sftp = await client.sftp();
    } catch (error) {
      await client.close();
      throw describeFailure(error, action: '开启 SFTP 子系统');
    }

    String home;
    try {
      home = await sftp.absolute(
        connection.startPath.isEmpty ? '.' : connection.startPath,
      );
    } catch (_) {
      // 远端可能不允许 realpath 到初始目录，退回用户家目录。
      home = await sftp.absolute('.');
    }
    if (!home.startsWith('/')) home = '/$home';
    return SftpFileClient._(client, sftp, connection, home);
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final String target = path.isEmpty ? _home : path;
    try {
      final List<SftpName> names = await _sftp.listdir(target);
      final List<RemoteEntry> entries = <RemoteEntry>[];
      for (final SftpName name in names) {
        if (name.filename == '.' || name.filename == '..') continue;
        final SftpFileAttrs attr = name.attr;
        entries.add(
          RemoteEntry(
            name: name.filename,
            isDirectory: attr.isDirectory,
            // 符号链接按普通文件处理：只在点击时才暴露它的真实类型。
            size: attr.isDirectory ? null : attr.size,
            modifiedMs: attr.modifyTime == null
                ? null
                : attr.modifyTime! * 1000,
          ),
        );
      }
      entries.sort(compareRemoteEntries);
      return entries;
    } catch (error) {
      throw describeFailure(
        error,
        action: '读取 ${RemotePath.ellipsis(target, max: 42)}',
      );
    }
  }

  @override
  Future<String> upload(
    String localPath,
    String remotePath, {
    void Function(int bytes)? onProgress,
  }) {
    return uploadResumable(
      localPath,
      remotePath,
      onProgress: onProgress,
    );
  }

  @override
  Future<int?> remoteSize(String path) async {
    try {
      final SftpFileAttrs attrs = await _sftp.stat(path);
      return attrs.size;
    } catch (_) {
      // 文件不存在或没有 stat 权限：按「不可续传」处理，由调用方从头写。
      return null;
    }
  }

  @override
  Future<String> uploadResumable(
    String localPath,
    String remotePath, {
    int startOffset = 0,
    void Function(int bytes)? onProgress,
  }) async {
    final String name = RemotePath.nameOf(_connection.protocol, remotePath);
    final int total = await File(localPath).length();
    final int offset = startOffset.clamp(0, total);
    SftpFile? file;
    try {
      // 续传时保留远端已写入的字节，只在 0 偏移时截断。
      file = await _sftp.open(
        remotePath,
        mode: offset == 0
            ? SftpFileOpenMode.create |
                  SftpFileOpenMode.write |
                  SftpFileOpenMode.truncate
            : SftpFileOpenMode.create | SftpFileOpenMode.write,
      );
      final SftpFileWriter writer = file.write(
        File(localPath).openRead(offset).map(Uint8List.fromList),
        offset: offset,
        onProgress: onProgress == null
            ? null
            : (int bytes) => onProgress(offset + bytes),
      );
      await writer.done;
      if (offset + writer.progress < total) {
        throw RemoteFileException(
          '上传未完成：只写入 ${RemoteFileFormat.bytes(offset + writer.progress)}'
          '，共 ${RemoteFileFormat.bytes(total)}。',
        );
      }
      return name;
    } catch (error) {
      throw describeFailure(error, action: '上传 $name');
    } finally {
      await file?.close();
    }
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int bytes)? onProgress,
  }) {
    return downloadResumable(
      remotePath,
      localPath,
      onProgress: onProgress,
    );
  }

  @override
  Future<void> downloadResumable(
    String remotePath,
    String localPath, {
    int startOffset = 0,
    void Function(int bytes)? onProgress,
  }) async {
    final String name = RemotePath.nameOf(_connection.protocol, remotePath);
    SftpFile? file;
    IOSink? sink;
    try {
      file = await _sftp.open(remotePath, mode: SftpFileOpenMode.read);
      final File local = File(localPath);
      await local.parent.create(recursive: true);
      // 续传：从已落盘的位置接着写，已有字节原样保留。
      final int offset = startOffset <= 0 ? 0 : startOffset;
      sink = local.openWrite(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
      int written = offset;
      onProgress?.call(written);
      await for (final Uint8List chunk in file.read(offset: offset)) {
        sink.add(chunk);
        written += chunk.length;
        onProgress?.call(written);
      }
      await sink.flush();
    } catch (error) {
      throw describeFailure(error, action: '下载 $name');
    } finally {
      await sink?.close();
      await file?.close();
    }
  }

  @override
  Future<String> createDirectory(String parent, String name) async {
    final String target = RemotePath.join(
      _connection.protocol,
      parent.isEmpty ? _home : parent,
      name,
    );
    try {
      await _sftp.mkdir(target);
      return target;
    } catch (error) {
      throw describeFailure(error, action: '新建目录 $name');
    }
  }

  @override
  Future<void> delete(String path, {required bool isDirectory}) async {
    final String label = RemotePath.nameOf(_connection.protocol, path);
    try {
      if (isDirectory) {
        await _sftp.rmdir(path);
      } else {
        await _sftp.remove(path);
      }
    } catch (error) {
      throw describeFailure(
        error,
        action: '删除 $label${isDirectory ? '（目录需为空）' : ''}',
      );
    }
  }

  @override
  Future<void> close() async {
    await _sftp.close();
    await _client.close();
  }
}
