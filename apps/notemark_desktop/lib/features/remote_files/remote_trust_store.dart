import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 一台远端主机已核验的指纹。
class RemoteHostTrust {
  const RemoteHostTrust({required this.type, required this.fingerprint});

  /// 主机密钥算法，例如 `ssh-ed25519`。
  final String type;

  /// OpenSSH 风格的 SHA256 指纹，例如 `SHA256:abc...`。
  final String fingerprint;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type,
    'fingerprint': fingerprint,
  };

  factory RemoteHostTrust.fromJson(Map<String, dynamic> json) =>
      RemoteHostTrust(
        type: '${json['type'] ?? ''}',
        fingerprint: '${json['fingerprint'] ?? ''}',
      );

  @override
  bool operator ==(Object other) =>
      other is RemoteHostTrust &&
      other.type == type &&
      other.fingerprint == fingerprint;

  @override
  int get hashCode => Object.hash(type, fingerprint);
}

/// 主机信任仓储：每台主机一份记录，与连接配置分开存放。
///
/// 首次连接把用户确认过的指纹写进来；之后连接只接受同一份指纹，
/// 变化即拒绝——这与 OpenSSH 的 known_hosts 语义一致。
abstract interface class RemoteTrustStore {
  Future<RemoteHostTrust?> read(String connectionId);

  Future<void> write(String connectionId, RemoteHostTrust trust);

  Future<void> clear(String connectionId);
}

/// 文件实现：`<数据根>/remote-files/trust/<连接 id>.json`。
class FileRemoteTrustStore implements RemoteTrustStore {
  FileRemoteTrustStore({required this.rootDirectory});

  final String rootDirectory;

  Directory get _directory =>
      Directory(p.join(rootDirectory, 'remote-files', 'trust'));

  File _fileOf(String id) => File(p.join(_directory.path, '$id.json'));

  @override
  Future<RemoteHostTrust?> read(String connectionId) async {
    final File file = _fileOf(connectionId);
    try {
      if (!await file.exists()) return null;
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return RemoteHostTrust.fromJson(Map<String, dynamic>.from(decoded));
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> write(String connectionId, RemoteHostTrust trust) async {
    await _directory.create(recursive: true);
    await _fileOf(
      connectionId,
    ).writeAsString(jsonEncode(trust.toJson()), flush: true);
  }

  @override
  Future<void> clear(String connectionId) async {
    final File file = _fileOf(connectionId);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
