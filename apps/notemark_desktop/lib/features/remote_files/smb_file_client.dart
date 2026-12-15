import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'remote_connection.dart';
import 'remote_file_client.dart';

/// `WNetAddConnection2W` 的 NETRESOURCEW 结构体。
///
/// 前 4 个 DWORD 是作用域、资源类型、显示类型与用途；后 4 个指针依次是
/// 本地名、远程名、网络提供者与备注。x64 下总长 16 + 32 = 48 字节，
/// 这里按字段真实类型声明，避免手工算偏移。
final class _NetResource extends Struct {
  @Uint32()
  external int scope;

  @Uint32()
  external int type;

  @Uint32()
  external int displayType;

  @Uint32()
  external int usage;

  external Pointer<Utf16> localName;
  external Pointer<Utf16> remoteName;
  external Pointer<Utf16> comment;
  external Pointer<Utf16> provider;
}

/// Windows 网络共享认证：`mpr.dll` 的 `WNetAddConnection2W`。
///
/// 用系统 API 而不是 `net use` 子进程：口令只经内存传给系统，不会出现在
/// 进程命令行里（命令行对同机其他程序可见）。连接建立后，共享就是一个
/// UNC 路径，后续读写全部走 `dart:io`。
abstract final class _Mpr {
  static final DynamicLibrary _library = DynamicLibrary.open('mpr.dll');

  /// `RESOURCETYPE_DISK`：要连接的是一台磁盘共享。
  static const int _resourceTypeDisk = 1;

  static final int Function(
    Pointer<_NetResource>,
    Pointer<Utf16>,
    Pointer<Utf16>,
    int,
  )
  _addConnection = _library
      .lookupFunction<
        Int32 Function(
          Pointer<_NetResource>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
        ),
        int Function(Pointer<_NetResource>, Pointer<Utf16>, Pointer<Utf16>, int)
      >('WNetAddConnection2W');

  static final int Function(Pointer<Utf16>, int, int) _cancelConnection =
      _library.lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Uint32),
        int Function(Pointer<Utf16>, int, int)
      >('WNetCancelConnection2W');

  static int addConnection({
    required String remoteName,
    required String userName,
    required String password,
  }) {
    final Pointer<_NetResource> resource = calloc<_NetResource>();
    final Pointer<Utf16> remote = remoteName.toNativeUtf16();
    final Pointer<Utf16> user = userName.toNativeUtf16();
    final Pointer<Utf16> secret = password.toNativeUtf16();
    try {
      resource.ref
        ..scope =
            0 // RESOURCE_GLOBALNET 之外的默认作用域
        ..type = _resourceTypeDisk
        ..displayType = 0
        ..usage = 0
        ..localName =
            nullptr // 不映射盘符，只在进程内访问 UNC
        ..remoteName = remote
        ..comment = nullptr
        ..provider = nullptr;
      return _addConnection(resource, secret, user, 0);
    } finally {
      calloc.free(resource);
      calloc.free(remote);
      calloc.free(user);
      calloc.free(secret);
    }
  }

  static int cancelConnection(String remoteName) {
    final Pointer<Utf16> remote = remoteName.toNativeUtf16();
    try {
      return _cancelConnection(remote, 0, 0);
    } finally {
      calloc.free(remote);
    }
  }
}

/// Windows 错误码到中文说明。
///
/// 只覆盖共享访问里最常见的几种；其余保留错误码，便于按线索排查。
String explainWindowsNetworkError(int code) => switch (code) {
  0 => '成功',
  5 => '系统拒绝访问：账号没有该共享的权限，或需要以管理员身份运行应用。',
  53 => '找不到网络路径：主机不可达，或共享名称不存在。',
  67 => '找不到网络名：共享名称拼写有误。',
  86 => '登录口令不正确。',
  1219 =>
    '同一主机已用另一个账号连接过，Windows 不允许并行使用两组凭据。'
        '请先断开现有连接，或改用相同账号。',
  1326 => '登录失败：用户名或口令不正确。',
  1385 => '该账号没有通过网络登录的权限。',
  1909 => '账号已被锁定，请稍后再试。',
  _ => 'Windows 返回错误码 $code。',
};

/// 基于 Windows 网络共享的 SMB 客户端。
///
/// SMB 的读写直接落在 UNC 路径上，由系统重定向器完成；本类只负责
/// 建立与撤销凭据，以及把系统错误折成可读文案。
class SmbFileClient implements RemoteFileClient {
  SmbFileClient._(this._connection, this._home, this._authenticated);

  final RemoteConnection _connection;
  final String _home;

  /// 本次连接是否由我们用凭据建立；断开时只撤销自己建的那一份。
  final bool _authenticated;

  @override
  String get homePath => _home;

  static Future<SmbFileClient> connect({
    required RemoteConnection connection,
    required String? password,
  }) async {
    final String root = connection.smbRoot;
    if (connection.host.trim().isEmpty) {
      throw const RemoteFileException('主机地址为空，请先在连接设置里填写。');
    }
    if (connection.shareName.trim().isEmpty) {
      throw const RemoteFileException('SMB 需要填写共享名称，例如 shared。');
    }

    bool authenticated = false;
    if (password != null && password.isNotEmpty) {
      final int code = _Mpr.addConnection(
        remoteName: root,
        userName: connection.loginName.isEmpty
            ? connection.userName.trim()
            : connection.loginName,
        password: password,
      );
      // 1219 表示系统里已有另一组凭据；此时共享可能仍然可读，
      // 所以继续尝试访问，只在真正打不开时再把原因报出来。
      if (code != 0 && code != 1219) {
        throw RemoteFileException(
          explainWindowsNetworkError(code),
          detail: '共享 $root',
        );
      }
      authenticated = code == 0;
    }

    final String start = connection.startPath.isEmpty
        ? root
        : connection.startPath;
    if (!Directory(start).existsSync()) {
      if (authenticated) _Mpr.cancelConnection(root);
      throw RemoteFileException(
        '无法打开共享目录 ${RemotePath.ellipsis(start, max: 42)}：'
        '路径不存在、没有权限，或凭据不正确。',
      );
    }
    return SmbFileClient._(connection, start, authenticated);
  }

  @override
  Future<List<RemoteEntry>> list(String path) async {
    final String target = path.isEmpty ? _home : path;
    try {
      final List<RemoteEntry> entries = <RemoteEntry>[];
      await for (final FileSystemEntity entity in Directory(target).list()) {
        final String name = RemotePath.nameOf(
          _connection.protocol,
          entity.path,
        );
        final FileStat stat = await entity.stat();
        final bool isDirectory = stat.type == FileSystemEntityType.directory;
        entries.add(
          RemoteEntry(
            name: name,
            isDirectory: isDirectory,
            size: isDirectory ? null : stat.size,
            modifiedMs: stat.modified.millisecondsSinceEpoch,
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
    try {
      final File source = File(localPath);
      final int total = await source.length();
      final IOSink sink = File(remotePath).openWrite();
      int written = 0;
      try {
        await for (final List<int> chunk in source.openRead()) {
          sink.add(chunk);
          written += chunk.length;
          onProgress?.call(written);
        }
      } finally {
        await sink.flush();
        await sink.close();
      }
      if (written < total) {
        throw RemoteFileException(
          '上传未完成：只写入 ${RemoteFileFormat.bytes(written)}'
          '，共 ${RemoteFileFormat.bytes(total)}。',
        );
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
    try {
      final File target = File(localPath);
      await target.parent.create(recursive: true);
      int written = 0;
      final IOSink sink = target.openWrite();
      try {
        await for (final List<int> chunk in File(remotePath).openRead()) {
          sink.add(chunk);
          written += chunk.length;
          onProgress?.call(written);
        }
      } finally {
        await sink.flush();
        await sink.close();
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
      await Directory(target).create();
      return target;
    } catch (error) {
      throw describeFailure(error, action: '新建目录 $name');
    }
  }

  @override
  Future<void> delete(String path, {required bool isDirectory}) async {
    final String name = RemotePath.nameOf(_connection.protocol, path);
    try {
      if (isDirectory) {
        await Directory(path).delete();
      } else {
        await File(path).delete();
      }
    } catch (error) {
      throw describeFailure(
        error,
        action: '删除 $name${isDirectory ? '（目录需为空）' : ''}',
      );
    }
  }

  @override
  Future<void> close() async {
    if (!_authenticated) return;
    _Mpr.cancelConnection(_connection.smbRoot);
  }
}
