/// 平台端口：core 只声明契约，具体实现由应用根注入。
library;

abstract interface class ClockPort {
  int nowMs();

  DateTime now();
}

abstract interface class IdGeneratorPort {
  String newId();
}

abstract interface class SecureStoragePort {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

/// 普通应用数据目录中的键值偏好存储（非密钥）。
///
/// 助手供应商的模型参数、系统提示词等非敏感配置落在设置库；密钥与
/// 供应商 baseUrl 仍由 [SecureStoragePort] 保存。
abstract interface class AssistantPreferencesPort {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

abstract interface class ExternalLinkPort {
  Future<void> open(Uri uri);
}

/// 单实例端口：保证同一数据根只有一个运行实例，并转发启动参数。
abstract interface class SingleInstancePort {
  Future<bool> acquire();

  Future<void> release();

  Stream<List<String>> get forwardedArguments;
}
