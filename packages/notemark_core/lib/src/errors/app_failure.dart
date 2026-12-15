/// 全局错误模型：全项目唯一的顶层失败类型，域内以子类细分。
class AppFailure implements Exception {
  const AppFailure(this.code, this.message, {this.cause});

  final String code;
  final String message;
  final Object? cause;

  @override
  String toString() => 'AppFailure($code): $message';
}

/// 内容不存在。
class ContentNotFoundFailure extends AppFailure {
  const ContentNotFoundFailure(this.contentId)
      : super('content_not_found', '内容不存在：$contentId');

  final String contentId;
}

/// 数据空间注册表并发冲突（基于 revision 的乐观并发）。
class SpaceRegistryConflict extends AppFailure {
  SpaceRegistryConflict({required this.expectedRevision, required this.actualRevision})
      : super(
          'space_registry_conflict',
          '空间注册表已被其他操作修改（期望 revision=$expectedRevision，实际 revision=$actualRevision）',
        );

  final int expectedRevision;
  final int actualRevision;
}

/// 数据空间状态非法。
class SpaceFailure extends AppFailure {
  const SpaceFailure(super.code, super.message, {super.cause});
}
