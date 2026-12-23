import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

import 'remote_connection.dart';

/// 已保存连接的仓储：配置落盘，口令进系统安全存储。
///
/// 口令与配置分开存放的两个理由：导出配置时不该带走凭据；配置文件被
/// 误读到也不会直接泄漏口令。
abstract interface class RemoteConnectionRepository {
  Future<List<RemoteConnection>> loadConnections();

  /// 保存连接；[password] 非空时同时写入安全存储，[clearPassword] 为真时删除。
  Future<void> saveConnection(
    RemoteConnection connection, {
    String? password,
    bool clearPassword = false,
  });

  Future<void> deleteConnection(String id);

  Future<String?> readPassword(String id);

  Future<void> clearPassword(String id);

  Future<String> exportConnections();

  /// 导入并合并连接配置，返回合并的条数。
  Future<int> importConnections(String raw);
}

/// 文件实现：`<数据根>/remote-files/connections.json`。
class FileRemoteConnectionRepository implements RemoteConnectionRepository {
  FileRemoteConnectionRepository({
    required this.rootDirectory,
    required this.secureStorage,
  });

  /// 应用数据根目录（`AppEnvironment.dataRoot`）。
  final String rootDirectory;
  final SecureStoragePort secureStorage;

  Directory get _directory => Directory(p.join(rootDirectory, 'remote-files'));

  File get _file => File(p.join(_directory.path, 'connections.json'));

  static const String _passwordPrefix = 'notemark.remoteFiles.password.';

  String _passwordKey(String id) => '$_passwordPrefix$id';

  @override
  Future<List<RemoteConnection>> loadConnections() async {
    try {
      if (!await _file.exists()) return const <RemoteConnection>[];
      final Object? decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) return const <RemoteConnection>[];
      final Object? list = decoded['connections'];
      if (list is! List) return const <RemoteConnection>[];
      return <RemoteConnection>[
        for (final Object? item in list)
          if (item is Map)
            RemoteConnection.fromJson(Map<String, dynamic>.from(item)),
      ]..sort(
        (RemoteConnection a, RemoteConnection b) =>
            b.updatedMs.compareTo(a.updatedMs),
      );
    } on FormatException {
      return const <RemoteConnection>[];
    } on FileSystemException {
      return const <RemoteConnection>[];
    }
  }

  Future<void> _write(List<RemoteConnection> connections) async {
    await _directory.create(recursive: true);
    final String payload = const JsonEncoder.withIndent(
      '  ',
    ).convert(<String, dynamic>{'version': 1, 'connections': connections});
    final File temporary = File('${_file.path}.tmp');
    await temporary.writeAsString(payload, flush: true);
    await temporary.rename(_file.path);
  }

  @override
  Future<void> saveConnection(
    RemoteConnection connection, {
    String? password,
    bool clearPassword = false,
  }) async {
    if (connection.fromSsh) {
      throw ArgumentError('请在 SSH 连接管理中保存主机。');
    }
    final List<RemoteConnection> connections = (await loadConnections())
        .toList();
    final int index = connections.indexWhere(
      (RemoteConnection item) => item.id == connection.id,
    );
    if (index >= 0) {
      connections[index] = connection;
    } else {
      connections.add(connection);
    }
    await _write(connections);
    if (clearPassword) {
      await secureStorage.delete(_passwordKey(connection.id));
    } else if (password != null && password.isNotEmpty) {
      await secureStorage.write(_passwordKey(connection.id), password);
    }
  }

  @override
  Future<void> deleteConnection(String id) async {
    final List<RemoteConnection> connections = (await loadConnections())
        .where((RemoteConnection item) => item.id != id)
        .toList();
    await _write(connections);
    await clearPassword(id);
  }

  @override
  Future<String?> readPassword(String id) =>
      secureStorage.read(_passwordKey(id));

  @override
  Future<void> clearPassword(String id) =>
      secureStorage.delete(_passwordKey(id));

  @override
  Future<String> exportConnections() async {
    final List<RemoteConnection> connections = await loadConnections();
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'version': 1,
      'passwordsOmitted': true,
      'connections': <Map<String, dynamic>>[
        for (final RemoteConnection connection in connections)
          connection.toJson(),
      ],
    });
  }

  @override
  Future<int> importConnections(String raw) async {
    final Object? decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['connections'] is! List) {
      throw const FormatException('连接配置文件必须包含 connections 数组。');
    }
    final List<Map<String, dynamic>> incoming =
        <Map<String, dynamic>>[
          for (final Object? item in decoded['connections'] as List)
            if (item is Map) Map<String, dynamic>.from(item),
        ].where((Map<String, dynamic> item) {
          return '${item['host'] ?? ''}'.trim().isNotEmpty;
        }).toList();
    final List<RemoteConnection> connections = (await loadConnections())
        .toList();
    int merged = 0;
    for (final Map<String, dynamic> item in incoming) {
      final RemoteConnection candidate = RemoteConnection.fromJson(item);
      final String id = candidate.id.trim();
      int index = id.isEmpty
          ? -1
          : connections.indexWhere(
              (RemoteConnection connection) => connection.id == id,
            );
      if (index < 0) {
        // 没有 id 时按「协议 + 主机 + 共享 + 用户」认出同一条连接。
        index = connections.indexWhere(
          (RemoteConnection connection) =>
              connection.host == candidate.host &&
              connection.protocol == candidate.protocol &&
              connection.shareName == candidate.shareName &&
              connection.userName == candidate.userName,
        );
      }
      final RemoteConnection resolved = candidate.copyWith(
        id: index >= 0 ? connections[index].id : candidate.id,
      );
      if (index >= 0) {
        connections[index] = resolved;
      } else {
        connections.add(resolved);
      }
      merged += 1;
    }
    await _write(connections);
    return merged;
  }
}
