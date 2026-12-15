import 'package:path/path.dart' as p;
import 'package:notemark_core/notemark_core.dart';

/// 数据目录路径实现。所有路径都在这里推导，禁止调用方拼接。
class NotemarkV2PathsImpl implements NotemarkV2Paths {
  NotemarkV2PathsImpl(this._root, {this.spaceRootResolver});

  final String _root;
  final String? Function(String spaceId)? spaceRootResolver;

  NotemarkV2PathsImpl forSpace(SpaceDescriptor space) => NotemarkV2PathsImpl(
    _root,
    spaceRootResolver: (id) =>
        id == space.id ? space.rootPath : spaceRootResolver?.call(id),
  );

  @override
  String get root => _root;

  @override
  String get registryDatabase => p.join(_root, 'registry.db');

  @override
  String get settingsDatabase => p.join(_root, 'user-settings.db');

  @override
  String get logsDirectory => p.join(_root, 'logs');

  @override
  String spaceRoot(String spaceId) =>
      spaceRootResolver?.call(spaceId) ?? p.join(_root, 'spaces', spaceId);

  @override
  String databaseFile(String spaceId) => p.join(spaceRoot(spaceId), 'space.db');

  @override
  String attachmentsDir(String spaceId) =>
      p.join(spaceRoot(spaceId), 'attachments');

  @override
  String cacheDir(String spaceId) => p.join(_root, 'cache', 'spaces', spaceId);

  /// 项目目录：项目本地数据目录，不存放运行时记忆。
  @override
  String projectDir(String spaceId, String projectId) => p.join(
    spaceRoot(spaceId),
    'projects',
    projectId.trim().isEmpty ? ProjectDescriptor.defaultId : projectId,
  );

  @override
  String projectTeamDir(String spaceId, String projectId) =>
      p.join(projectDir(spaceId, projectId), 'team');
}
