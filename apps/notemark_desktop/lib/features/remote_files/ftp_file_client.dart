import 'dart:io';

import 'package:ftpconnect/ftpconnect.dart';

import 'remote_connection.dart';
import 'remote_file_client.dart';

/// 连接 FTP 需要的参数。
class FtpConnectOptions {
  const FtpConnectOptions({
    required this.connection,
    required this.password,
    this.askPassword,
  });

  final RemoteConnection connection;
  final String? password;

  /// 口令为空时向用户询问；返回 null 视为放弃连接。
  final Future<String?> Function()? askPassword;
}

/// 基于 `ftpconnect` 的 FTP 客户端。
///
/// FTP 没有主机密钥概念，也没有目录树接口：每次都要先 `CWD` 再列目录，
/// 因此所有操作都按「切到父目录 → 用相对名操作」的方式实现，
/// 避免服务端对绝对路径的处理差异。
class FtpFileClient implements RemoteFileClient {
  FtpFileClient._(this._ftp, this._connection, this._home);

  final FTPConnect _ftp;
  final RemoteConnection _connection;
  final String _home;

  @override
  String get homePath => _home;

  static Future<FtpFileClient> connect(FtpConnectOptions options) async {
    final RemoteConnection connection = options.connection;
    final String host = connection.host.trim();
    if (host.isEmpty) {
      throw const RemoteFileException('主机地址为空，请先在连接设置里填写。');
    }
    String? password = options.password;
    if ((password == null || password.isEmpty) &&
        (options.askPassword) != null) {
      password = await options.askPassword!();
      if (password == null || password.isEmpty) {
        throw RemoteFileException('未提供登录口令，连接 ${connection.displayName} 取消。');
      }
    }
    final FTPConnect ftp = FTPConnect(
      host,
      port: connection.port,
      user: connection.userName.trim().isEmpty
          ? 'anonymous'
          : connection.userName.trim(),
      pass: password ?? '',
      timeout: 20,
    );
    // 目录列表优先用 MLSD：它给出结构化属性，比 LIST 的中文/日期解析更可靠。
    ftp.listCommand = ListCommand.mlsd;
    ftp.transferMode = TransferMode.passive;
    try {
      final bool connected = await ftp.connect();
      if (!connected) {
        throw RemoteFileException('连接 ${connection.displayName} 被拒绝，请检查账号与端口。');
      }
    } catch (error) {
      throw describeFailure(error, action: '连接 ${connection.displayName}');
    }

    String home;
    try {
      home = connection.startPath.isEmpty
          ? await ftp.currentDirectory()
          : connection.startPath;
      if (!await ftp.changeDirectory(home)) {
        // 指定的初始目录不存在时退回登录目录，不让整条连接失败。
        home = await ftp.currentDirectory();
      }
      home = _normalize(home);
    } catch (error) {
      await ftp.disconnect();
      throw describeFailure(error, action: '进入初始目录');
    }
    return FtpFileClient._(ftp, connection, home);
  }

  /// FTP 服务器可能把根报成 `/`，也可能报成 `/sub/dir`；统一成绝对路径。
  static String _normalize(String path) {
    if (path.isEmpty) return '/';
    return path.startsWith('/') ? path : '/$path';
  }

  /// 切到 [directory]；失败抛出可直接展示的错误。
  Future<void> _enter(String directory) async {
    final bool ok = await _ftp.changeDirectory(
      directory.isEmpty ? '/' : directory,
    );
    if (!ok) {
      throw RemoteFileException(
        '无法进入 ${RemotePath.ellipsis(directory, max: 42)}，目录可能已被删除或没有权限。',
      );
    }
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final String target = path.isEmpty ? _home : path;
    try {
      await _enter(target);
      final List<FTPEntry> content = await _ftp.listDirectoryContent();
      final List<RemoteEntry> entries = <RemoteEntry>[];
      for (final FTPEntry item in content) {
        final String name = item.name.trim();
        if (name.isEmpty || name == '.' || name == '..') continue;
        final bool isDirectory = item.type == FTPEntryType.dir;
        entries.add(
          RemoteEntry(
            name: name,
            isDirectory: isDirectory,
            size: isDirectory ? null : item.size,
            modifiedMs: item.modifyTime?.millisecondsSinceEpoch,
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
  }) async {
    final String name = RemotePath.nameOf(_connection.protocol, remotePath);
    final String parent = RemotePath.parent(_connection.protocol, remotePath);
    try {
      await _enter(parent);
      final bool ok = await _ftp.uploadFile(
        File(localPath),
        sRemoteName: name,
        onProgress: onProgress == null
            ? null
            : (double percent, int sent, int total) => onProgress(sent),
      );
      if (!ok) {
        throw RemoteFileException('上传 $name 失败，服务端未确认写入。');
      }
      return name;
    } catch (error) {
      throw describeFailure(error, action: '上传 $name');
    }
  }

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int bytes)? onProgress,
  }) async {
    final String name = RemotePath.nameOf(_connection.protocol, remotePath);
    final String parent = RemotePath.parent(_connection.protocol, remotePath);
    try {
      await _enter(parent);
      final File local = File(localPath);
      await local.parent.create(recursive: true);
      final bool ok = await _ftp.downloadFile(
        name,
        local,
        onProgress: onProgress == null
            ? null
            : (double percent, int received, int total) => onProgress(received),
      );
      if (!ok) {
        throw RemoteFileException('下载 $name 失败，服务端未返回完整内容。');
      }
    } catch (error) {
      throw describeFailure(error, action: '下载 $name');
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
      await _enter(parent.isEmpty ? _home : parent);
      final bool ok = await _ftp.makeDirectory(name);
      if (!ok) {
        throw RemoteFileException('新建目录 $name 失败，同名目录可能已存在。');
      }
      return target;
    } catch (error) {
      throw describeFailure(error, action: '新建目录 $name');
    }
  }

  @override
  Future<void> delete(String path, {required bool isDirectory}) async {
    final String name = RemotePath.nameOf(_connection.protocol, path);
    final String parent = RemotePath.parent(_connection.protocol, path);
    try {
      await _enter(parent);
      final bool ok = isDirectory
          ? await _ftp.deleteEmptyDirectory(name)
          : await _ftp.deleteFile(name);
      if (!ok) {
        throw RemoteFileException(
          isDirectory ? '删除目录 $name 失败，目录必须为空。' : '删除 $name 失败。',
        );
      }
    } catch (error) {
      throw describeFailure(error, action: '删除 $name');
    }
  }

  @override
  Future<void> close() async {
    try {
      await _ftp.disconnect();
    } catch (_) {
      // 断开失败不影响界面收尾，连接对象随作用域释放。
    }
  }
}
