import 'dart:io';

import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_diagnostics/notemark_diagnostics.dart';
import 'package:path/path.dart' as p;

import '../infrastructure/space_session_factory_impl.dart';
import '../infrastructure/system_clock.dart';
import '../infrastructure/uuid_id_generator.dart';
import '../infrastructure/vault_key_store.dart';

/// 启动装配：打开全局库、确保存在默认空间，并组装依赖。
///
/// [aiConfigRoot] 指定 AI **配置**根（助手偏好、技能与提示词）。会话库、Pi 会话
/// 与原始报文属于空间运行时数据，始终落在内容空间目录，参数不改变它们的落点。
Future<AppDependencies> createDependencies(
  AppEnvironment environment,
  AppDiagnostics diagnostics, {
  String? aiConfigRoot,
}) async {
  diagnostics.info(
    '[startup] resolve data root',
    context: <String, Object?>{'root': environment.dataRoot},
  );
  final String configRoot = aiConfigRoot ?? environment.dataRoot;
  late final SqliteSpaceRegistry registry;
  final NotemarkV2PathsImpl paths = NotemarkV2PathsImpl(
    environment.dataRoot,
    spaceRootResolver: (id) => registry.rootPathFor(id),
  );
  // AI 配置走独立根，空间运行数据复用内容空间的登记路径。
  final NotemarkAiPaths ai = NotemarkAiPathsImpl(
    configRoot,
    spaceRootResolver: (id) => paths.spaceRoot(id),
  );
  diagnostics.info(
    '[startup] resolve ai config root',
    context: <String, Object?>{'root': ai.root},
  );
  Directory(paths.logsDirectory).createSync(recursive: true);

  final NotemarkDatabase settingsDatabase = NotemarkDatabase.openSettings(
    paths.settingsDatabase,
  );
  final SqliteAppSettingsRepository settings = SqliteAppSettingsRepository(
    settingsDatabase,
  );
  // 未指定独立 AI 根时与内容设置库同库，复用连接；独立根时打开 AI 设置库。
  final NotemarkDatabase aiSettingsDatabase =
      p.equals(ai.settingsDatabase, paths.settingsDatabase)
      ? settingsDatabase
      : NotemarkDatabase.openAiSettings(ai.settingsDatabase);
  final SqliteAssistantPreferencesRepository assistantPreferences =
      SqliteAssistantPreferencesRepository(aiSettingsDatabase);
  registry = SqliteSpaceRegistry.open(paths);
  final SystemClock clock = const SystemClock();
  final UuidIdGenerator ids = const UuidIdGenerator();

  SpaceRegistryDocument document = await registry.load();
  if (document.spaces.isEmpty) {
    final String id = ids.newId();
    final int now = clock.nowMs();
    document = await registry.register(
      SpaceDescriptor(
        id: id,
        name: '我的空间',
        rootPath: paths.spaceRoot(id),
        createdMs: now,
        lastOpenedMs: now,
      ),
    );
    diagnostics.info(
      '[startup] created default space',
      context: <String, Object?>{'space': id},
    );
  } else if (document.activeId == null) {
    document = await registry.setActive(document.spaces.first.id);
  }

  diagnostics.info(
    '[startup] dependencies ready',
    context: <String, Object?>{
      'spaces': document.spaces.length,
      'active': document.activeId,
    },
  );

  CredentialVault? vault;
  try {
    final List<int> keyBytes = await VaultKeyStore()
        .load(
          createIfMissing: settingsDatabase
              .select('SELECT 1 FROM vault WHERE id = 1')
              .isEmpty,
        )
        .timeout(const Duration(seconds: 3));
    vault = SqliteCredentialVault(settingsDatabase, keyBytes: keyBytes);
  } catch (error) {
    diagnostics.debug(
      '[startup] credential vault unavailable',
      context: <String, Object?>{'error': '$error'},
    );
  }

  return AppDependencies(
    environment: environment,
    paths: paths,
    aiPaths: ai,
    registry: registry,
    settings: settings,
    sessions: SpaceSessionFactoryImpl(paths),
    clock: clock,
    ids: ids,

    assistantPreferences: assistantPreferences,
    vault: vault,
  );
}
