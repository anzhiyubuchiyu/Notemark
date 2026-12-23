import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'remote_connection.dart';
import 'remote_file_client.dart';
import 'remote_trust_store.dart';

typedef RemoteTrustPrompt = Future<RemoteHostTrust?> Function(
  String host,
  RemoteHostTrust offered, {
  required RemoteHostTrust? known,
});

/// 从 SSH 主机派生的连接沿用该主机独立的 OpenSSH 信任文件。
class SshFileAccess {
  const SshFileAccess({
    required this.knownHostsPath,
    required this.privateKeyPath,
    this.allowed,
  });

  final String knownHostsPath;
  final String privateKeyPath;
  final bool Function()? allowed;

  Future<SSHKnownHosts> readTrust() async {
    final file = File(knownHostsPath);
    return SSHKnownHosts.parse(
      await file.exists() ? await file.readAsString(encoding: utf8) : '',
    );
  }

  Future<void> remember(RemoteConnection connection, Uint8List key) async {
    final trust = await readTrust();
    final status = trust.verify(connection.host, key, port: connection.port);
    if (status == SSHKnownHostStatus.known) return;
    if (status != SSHKnownHostStatus.unknown || allowed?.call() == false) {
      throw const RemoteFileException('主机信任或授权已变化，连接已停止。');
    }
    final file = File(knownHostsPath);
    await file.parent.create(recursive: true);
    final line = SSHKnownHosts.line(
      connection.host,
      key,
      port: connection.port,
    );
    await file.writeAsString(
      '\n$line\n',
      mode: FileMode.append,
      encoding: utf8,
      flush: true,
    );
  }
}

/// 连接 SFTP 需要的参数与回调。
class SftpConnectOptions {
  const SftpConnectOptions({
    required this.connection,
    required this.password,
    required this.trustStore,
    this.sshAccess,
    this.askTrust,
    this.askPassword,
  });

  final RemoteConnection connection;

  /// 已保存的口令；为空时由 [askPassword] 在服务器要求时询问。
  final String? password;

  final RemoteTrustStore? trustStore;
  final SshFileAccess? sshAccess;
  final RemoteTrustPrompt? askTrust;

  /// 服务器要求口令但本地没有保存时调用；返回 null 视为放弃。
  final Future<String?> Function()? askPassword;
}

/// 基于 `dartssh2` 的 SFTP 客户端。
///
/// SSH 主机使用 OpenSSH 的信任文件，独立连接使用远程文件的指纹库。
class SftpFileClient
    implements RemoteFileClient, RemoteTransferResume, RemoteExclusiveUpload {
  static const _timeout = Duration(seconds: 15);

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

    final access = options.sshAccess;
    if (connection.fromSsh != (access != null) ||
        (access == null && options.trustStore == null)) {
      throw const RemoteFileException('缺少连接对应的主机信任来源。');
    }
    bool allowed() => access?.allowed?.call() ?? true;
    final trust = await access?.readTrust();
    final known = access == null
        ? await options.trustStore!.read(connection.id)
        : null;
    if (trust != null &&
        options.askTrust == null &&
        !trust.entries.any((e) => e.matches(host, port: connection.port))) {
      throw const RemoteFileException('请先在终端或远程文件中核验并保存主机指纹。');
    }
    final identities = <SSHKeyPair>[];
    if (!allowed()) throw const RemoteFileException('远程访问已取消。');
    if (access != null && access.privateKeyPath.isNotEmpty) {
      try {
        identities.addAll(
          SSHKeyPair.fromPem(
            await File(access.privateKeyPath).readAsString(encoding: utf8),
          ),
        );
      } catch (_) {
        throw const RemoteFileException('无法读取指定的 SSH 私钥，请检查路径及密钥格式。');
      }
    }
    if (access != null &&
        (options.password ?? '').isEmpty &&
        identities.isEmpty &&
        options.askPassword == null) {
      throw const RemoteFileException('SFTP 需要已保存的密码或显式配置的可用私钥。');
    }
    if (!allowed()) throw const RemoteFileException('远程访问已取消。');
    RemoteHostTrust? accepted;
    Uint8List? acceptedKey;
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
      identities: identities,
      algorithms: trust == null
          ? const SSHAlgorithms()
          : SSHAlgorithms(
              hostkey: trust.hostKeyAlgorithms(host, port: connection.port),
            ),
      onVerifyHostKeyBlob: (type, fingerprint, key) async {
        if (!allowed()) return false;
        final current = RemoteHostTrust(
          type: type,
          fingerprint: utf8.decode(fingerprint),
        );
        if (trust != null) {
          final status = trust.verify(host, key, port: connection.port);
          if (status == SSHKnownHostStatus.known) return true;
          if (status != SSHKnownHostStatus.unknown) {
            rejectReason = true;
            return false;
          }
        } else if (known != null) {
          rejectReason = known != current;
          return !rejectReason;
        }
        final answer = await options.askTrust?.call(host, current, known: null);
        if (answer != current || !allowed()) {
          trustDeclined = true;
          return false;
        }
        accepted = current;
        acceptedKey = key;
        return true;
      },
      onPasswordRequest: () async {
        if (!allowed()) return null;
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
      if (options.askTrust == null && options.askPassword == null) {
        await client.authenticated.timeout(_timeout);
      } else {
        await client.authenticated;
      }
    } catch (error) {
      await client.close();
      if (trustDeclined) {
        throw RemoteFileException('已取消主机指纹确认，未连接 ${connection.displayName}。');
      }
      if (rejectReason) {
        throw RemoteFileException(
          '主机指纹与上次记录不一致，已阻止连接。'
          '若确属服务器换过密钥，请先在连接设置里清除主机信任。',
        );
      }
      if (passwordDeclined) {
        throw RemoteFileException('未提供登录口令，连接 ${connection.displayName} 取消。');
      }
      throw describeFailure(error, action: '登录 ${connection.displayName}');
    }

    try {
      if (!allowed()) throw const RemoteFileException('远程访问已取消。');
      if (accepted != null) {
        if (access != null) {
          await access.remember(connection, acceptedKey!);
        } else {
          await options.trustStore!.write(connection.id, accepted!);
        }
      }
      final sftp = await client.sftp().timeout(_timeout);
      String home;
      try {
        home = await sftp
            .absolute(connection.startPath.isEmpty ? '.' : connection.startPath)
            .timeout(_timeout);
      } catch (_) {
        if (connection.startPath.isEmpty) rethrow;
        home = await sftp.absolute('.').timeout(_timeout);
      }
      if (!home.startsWith('/')) home = '/$home';
      return SftpFileClient._(client, sftp, connection, home);
    } catch (error) {
      await client.close();
      throw describeFailure(error, action: '开启 SFTP 子系统');
    }
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final String target = path.isEmpty ? _home : path;
    try {
      final List<SftpName> names = await _sftp
          .listdir(target)
          .timeout(_timeout);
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
    return uploadResumable(localPath, remotePath, onProgress: onProgress);
  }

  @override
  Future<int?> remoteSize(String path) async {
    try {
      final SftpFileAttrs attrs = await _sftp.stat(path).timeout(_timeout);
      return attrs.size;
    } catch (_) {
      // 文件不存在或没有 stat 权限：按「不可续传」处理，由调用方从头写。
      return null;
    }
  }

  @override
  Future<void> uploadNew(
    String localPath,
    String remotePath, {
    required void Function(int bytes) onProgress,
  }) async {
    await uploadResumable(
      localPath,
      remotePath,
      exclusive: true,
      onProgress: onProgress,
    );
  }

  @override
  Future<String> uploadResumable(
    String localPath,
    String remotePath, {
    int startOffset = 0,
    void Function(int bytes)? onProgress,
    bool exclusive = false,
  }) async {
    final String name = RemotePath.nameOf(_connection.protocol, remotePath);
    final int total = await File(localPath).length();
    final int offset = startOffset.clamp(0, total);
    SftpFile? file;
    bool complete = false;
    try {
      final create = SftpFileOpenMode.create | SftpFileOpenMode.write;
      onProgress?.call(offset);
      file = await _sftp
          .open(
            remotePath,
            mode: exclusive
                ? create | SftpFileOpenMode.exclusive
                : offset == 0
                ? create | SftpFileOpenMode.truncate
                : create,
          )
          .timeout(_timeout);
      // 排他上传和可续传上传共用同一写入流，按远端确认的字节数上报。
      final writer = file.write(
        File(localPath).openRead(offset).map(Uint8List.fromList),
        offset: offset,
        onProgress: (bytes) => onProgress?.call(offset + bytes),
      );
      await writer.done;
      if (offset + writer.progress != total) {
        throw const RemoteFileException('上传未完成，文件长度不符。');
      }
      onProgress?.call(total);
      complete = true;
      return name;
    } catch (error) {
      throw describeFailure(error, action: '上传 $name');
    } finally {
      try {
        await file?.close().timeout(_timeout);
      } finally {
        if (exclusive && file != null && !complete) {
          try {
            await _sftp.remove(remotePath).timeout(_timeout);
          } catch (_) {
            throw const RemoteFileException('上传中断，未能清理远端未完成文件。');
          }
        }
      }
    }
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int bytes)? onProgress,
  }) {
    return downloadResumable(remotePath, localPath, onProgress: onProgress);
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
      file = await _sftp
          .open(remotePath, mode: SftpFileOpenMode.read)
          .timeout(_timeout);
      final size = (await file.stat().timeout(_timeout)).size;
      final File local = File(localPath);
      await local.parent.create(recursive: true);
      // 续传：从已落盘的位置接着写，已有字节原样保留。
      final int offset = startOffset <= 0 ? 0 : startOffset;
      sink = local.openWrite(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
      int written = offset;
      onProgress?.call(written);
      await for (final chunk in file.read(offset: offset).timeout(_timeout)) {
        written += chunk.length;
        onProgress?.call(written);
        sink.add(chunk);
      }
      await sink.flush();
      if (size != null && written != size) {
        throw const RemoteFileException('下载未完成，文件长度不符。');
      }
    } catch (error) {
      throw describeFailure(error, action: '下载 $name');
    } finally {
      try {
        await sink?.close();
      } finally {
        await file?.close().timeout(_timeout);
      }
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
    try {
      await _sftp.close().timeout(_timeout);
    } finally {
      await _client.close();
    }
  }
}
