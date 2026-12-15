import 'package:path/path.dart' as p;
import 'package:notemark_core/notemark_core.dart';

/// AI 数据目录实现。所有 AI 路径都在这里推导，禁止调用方拼接。
///
/// 职责边界：
/// - 配置（`user-settings.db`、`skills`、`prompts`）落在 [root]，默认
///   `%APPDATA%\com.notemark`；
/// - 空间运行时数据（`space.db`、`assistant/pi`、`assistant/wire`）跟随
///   [spaceRootResolver] 指向的内容空间目录，默认 `%APPDATA%\Notemark\spaces\<id>`。
///
/// 分开的依据是体积与生命周期：配置很小且需要单独备份，会话数据会持续增长，
/// 应当和它所描述的内容同址，随空间一起迁移或清理。
class NotemarkAiPathsImpl implements NotemarkAiPaths {
  const NotemarkAiPathsImpl(this._root, {this.spaceRootResolver});

  final String _root;

  /// 空间运行时目录的兜底解析；未提供时退回到 AI 根下的 `spaces`。
  final String? Function(String spaceId)? spaceRootResolver;

  @override
  String get root => _root;

  @override
  String get settingsDatabase => p.join(_root, 'user-settings.db');

  @override
  String get skillsDirectory => p.join(_root, 'skills');

  @override
  String get promptsDirectory => p.join(_root, 'prompts');

  @override
  String spaceRoot(String spaceId) =>
      spaceRootResolver?.call(spaceId) ?? p.join(_root, 'spaces', spaceId);

  @override
  String databaseFile(String spaceId) => p.join(spaceRoot(spaceId), 'space.db');

  @override
  String agentDir(String spaceId) =>
      p.join(spaceRoot(spaceId), 'assistant', 'pi');
}
