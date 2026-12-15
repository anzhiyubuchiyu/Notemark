/// v2 数据目录契约：所有路径都由该接口推导，避免散落的字符串拼接。
abstract interface class NotemarkV2Paths {
  String get root;

  String get registryDatabase;

  String get settingsDatabase;

  String get logsDirectory;

  String spaceRoot(String spaceId);

  String databaseFile(String spaceId);

  String attachmentsDir(String spaceId);

  String cacheDir(String spaceId);

  /// 项目目录：项目本地数据目录，不存放运行时记忆。
  String projectDir(String spaceId, String projectId);

  /// 项目内的团队目录。
  String projectTeamDir(String spaceId, String projectId);
}