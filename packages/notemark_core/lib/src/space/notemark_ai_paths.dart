/// AI 数据目录契约。
///
/// 只有**配置**（助手偏好、供应商档案、技能与提示词）落在 AI 根；
/// 会话、消息、记忆、团队、目标、Pi 会话文件与原始报文都属于空间运行时数据，
/// 跟随内容数据根的空间目录，不占用 AI 根。
///
/// 这样 AI 根可以安全地做配置备份或迁移，而体积最大的会话数据始终与空间同址。
abstract interface class NotemarkAiPaths {
  /// AI 配置根目录（只放配置）。
  String get root;

  /// AI 设置库（助手偏好、供应商档案与 AI 密钥的旧安全存储键）。
  String get settingsDatabase;

  /// 跨空间共享的技能目录。
  String get skillsDirectory;

  /// 跨空间共享的提示词模板目录。
  String get promptsDirectory;

  /// 空间运行时数据目录（会话库、Pi 会话文件与原始报文）。
  ///
  /// 默认与内容数据的空间目录同址；只有调用方显式要求时才可能与 [root] 相同。
  String spaceRoot(String spaceId);

  /// 空间 AI 库（会话、消息、记忆、项目、团队与目标）。
  String databaseFile(String spaceId);

  /// Pi 会话根目录（会话文件、空间私有技能与提示词）。
  String agentDir(String spaceId);
}
