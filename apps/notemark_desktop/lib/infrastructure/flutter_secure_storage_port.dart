import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:notemark_core/notemark_core.dart';

/// Windows 凭据管理器/系统安全存储实现。
class FlutterSecureStoragePort implements SecureStoragePort {
  const FlutterSecureStoragePort();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
