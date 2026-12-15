import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:notemark_core/notemark_core.dart';

import '../database/database.dart';

/// AES-256-GCM 加密的凭据保险箱；密文以单行记录存于 `vault` 表。
///
/// 密钥由宿主从系统安全存储取得，不落库。
class SqliteCredentialVault extends CredentialVault {
  SqliteCredentialVault(this._database, {required List<int> keyBytes})
    : _keyBytes = List<int>.unmodifiable(keyBytes) {
    if (keyBytes.length != 32) {
      throw ArgumentError.value(
        keyBytes.length,
        'keyBytes',
        'AES-GCM 密钥必须为 32 字节',
      );
    }
  }

  final NotemarkDatabase _database;
  final List<int> _keyBytes;
  final AesGcm _algorithm = AesGcm.with256bits();

  static const int _macLength = 16;
  static const int _nonceLength = 12;

  @override
  Future<Map<String, String>> read() async {
    final rows = _database.select(
      'SELECT nonce, sealed FROM vault WHERE id = 1',
    );
    if (rows.isEmpty) {
      return <String, String>{};
    }
    final Object? nonce = rows.first['nonce'];
    final Object? sealed = rows.first['sealed'];
    if (nonce is! Uint8List ||
        sealed is! Uint8List ||
        nonce.length != _nonceLength ||
        sealed.length <= _macLength) {
      throw const FormatException('凭据保险箱密文格式损坏。');
    }
    final SecretBox box = SecretBox(
      sealed.sublist(0, sealed.length - _macLength),
      nonce: nonce,
      mac: Mac(sealed.sublist(sealed.length - _macLength)),
    );
    final List<int> clear = await _algorithm.decrypt(
      box,
      secretKey: SecretKey(_keyBytes),
    );
    final Object? decoded = jsonDecode(utf8.decode(clear));
    if (decoded is! Map<String, dynamic> ||
        decoded.values.any((value) => value is! String)) {
      throw const FormatException('凭据保险箱内容格式损坏。');
    }
    return Map<String, String>.from(decoded);
  }

  @override
  Future<void> write(Map<String, String> secrets) async {
    final List<int> nonce = _algorithm.newNonce();
    final SecretBox box = await _algorithm.encrypt(
      utf8.encode(jsonEncode(secrets)),
      secretKey: SecretKey(_keyBytes),
      nonce: nonce,
    );
    final Uint8List sealed = Uint8List.fromList(<int>[
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
    _database.execute(
      'INSERT INTO vault(id, version, nonce, sealed) VALUES (1, 1, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET version = excluded.version, '
      'nonce = excluded.nonce, sealed = excluded.sealed',
      <Object?>[Uint8List.fromList(nonce), sealed],
    );
  }

  @override
  Future<void> clear() async {
    _database.execute('DELETE FROM vault WHERE id = 1');
  }
}
