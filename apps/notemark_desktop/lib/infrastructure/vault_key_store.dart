import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 凭据保险箱主密钥：保存在系统安全存储，首次使用时随机生成 32 字节。
class VaultKeyStore {
  VaultKeyStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  static const String _storageKey = 'notemark.vault.master-key';

  final FlutterSecureStorage _storage;
  List<int>? _cached;

  Future<List<int>> load({bool createIfMissing = true}) async {
    final List<int>? cached = _cached;
    if (cached != null) {
      return cached;
    }
    final String? stored = await _storage.read(key: _storageKey);
    if (stored != null) {
      final List<int> bytes = base64Decode(stored);
      if (bytes.length != 32) {
        throw const FormatException('保险箱主密钥无效，原存储已保留。');
      }
      _cached = bytes;
      return bytes;
    }
    if (!createIfMissing) {
      throw StateError('保险箱已有密文但主密钥缺失。');
    }
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => random.nextInt(256));
    await _storage.write(key: _storageKey, value: base64Encode(bytes));
    _cached = bytes;
    return bytes;
  }
}
