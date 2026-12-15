import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/vault_key_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();
  const key = 'notemark.vault.master-key';

  test('首次加载生成并持久化主密钥，后续实例使用同一密钥', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final bytes = await VaultKeyStore(storage: storage).load();
    expect(bytes, hasLength(32));
    expect(base64Decode((await storage.read(key: key))!), bytes);
    expect(await VaultKeyStore(storage: storage).load(), bytes);
  });

  test('已有密文时主密钥丢失不会生成新密钥', () async {
    FlutterSecureStorage.setMockInitialValues({});
    await expectLater(
      VaultKeyStore(storage: storage).load(createIfMissing: false),
      throwsStateError,
    );
    expect(await storage.read(key: key), isNull);
  });

  for (final stored in [
    '',
    'invalid base64!',
    base64Encode([1, 2, 3]),
  ]) {
    test('无效主密钥保留原值并停止加载：$stored', () async {
      FlutterSecureStorage.setMockInitialValues({key: stored});
      final store = VaultKeyStore(storage: storage);
      await expectLater(store.load(), throwsFormatException);
      expect(await storage.read(key: key), stored);
      await expectLater(store.load(), throwsFormatException);
      expect(await storage.read(key: key), stored);
    });
  }
}
