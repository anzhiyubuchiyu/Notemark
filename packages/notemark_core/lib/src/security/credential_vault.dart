/// 凭据保险箱：以加密方式保存键值凭据（供应商密钥、令牌等）。
abstract class CredentialVault {
  /// 读取全部凭据；无记录时返回空表，损坏或解密失败时抛出异常。
  Future<Map<String, String>> read();

  /// 覆盖写入全部凭据。
  Future<void> write(Map<String, String> secrets);

  /// 清空保险箱。
  Future<void> clear();

  Future<void> put(String key, String value) async {
    final Map<String, String> secrets = await read();
    await write(<String, String>{...secrets, key: value});
  }

  Future<void> remove(String key) async {
    final Map<String, String> secrets = await read();
    if (!secrets.containsKey(key)) {
      return;
    }
    final Map<String, String> next = Map<String, String>.of(secrets)..remove(key);
    await write(next);
  }
}