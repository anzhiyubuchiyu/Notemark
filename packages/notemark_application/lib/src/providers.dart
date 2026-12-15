import 'package:riverpod/riverpod.dart';
import 'package:notemark_core/notemark_core.dart';

/// 应用层依赖集合：由应用根装配后注入。
class AppDependencies {
  const AppDependencies({
    required this.environment,
    required this.paths,
    required this.registry,
    required this.settings,
    required this.sessions,
    required this.clock,
    required this.ids,

    this.aiPaths,
    this.assistantPreferences,
    this.vault,
  });

  final AppEnvironment environment;
  final NotemarkV2Paths paths;

  /// AI 数据路径；未指定时 AI 数据与内容数据共用 [paths] 的布局。
  final NotemarkAiPaths? aiPaths;
  final SpaceRegistry registry;
  final AppSettingsRepository settings;
  final SpaceSessionFactory sessions;
  final ClockPort clock;
  final IdGeneratorPort ids;

  /// 助手非密钥偏好的键值存储（设置库）；未装配时为 null。
  final AssistantPreferencesPort? assistantPreferences;

  final CredentialVault? vault;
}

/// 空间会话句柄：一组绑定到同一空间的仓储。
abstract interface class SpaceSessionHandle {
  SpaceDescriptor get space;

  ContentRepository get content;

  TodoRepository get todos;

  SearchRepository get search;

  TagRepository get tags;

  LinkRepository get links;

  FileRepository get files;

  void close();
}

/// 打开空间会话的工厂（由基础设施实现）。
abstract interface class SpaceSessionFactory {
  Future<SpaceSessionHandle> open(SpaceDescriptor space);
}

/// 依赖装配根；未覆盖即启动报错。
final Provider<AppDependencies> appDependenciesProvider =
    Provider<AppDependencies>(
      (Ref ref) => throw UnimplementedError(
        'AppDependencies must be overridden at the application root.',
      ),
    );

/// 空间管理状态。
class SpaceState {
  const SpaceState({required this.registry, required this.active});

  final SpaceRegistryDocument registry;
  final SpaceDescriptor? active;

  List<SpaceDescriptor> get spaces => registry.spaces;

  factory SpaceState.fromDocument(SpaceRegistryDocument document) =>
      SpaceState(registry: document, active: document.activeSpace);
}

/// 空间管理：加载、创建、切换、删除空间。
class SpaceManager extends AsyncNotifier<SpaceState> {
  @override
  Future<SpaceState> build() async {
    final AppDependencies dependencies = ref.watch(appDependenciesProvider);
    SpaceRegistryDocument document = await dependencies.registry.load();
    if (document.spaces.isEmpty) {
      final String id = dependencies.ids.newId();
      final int now = dependencies.clock.nowMs();
      final SpaceDescriptor space = SpaceDescriptor(
        id: id,
        name: '我的空间',
        rootPath: dependencies.paths.spaceRoot(id),
        createdMs: now,
        lastOpenedMs: now,
      );
      document = await dependencies.registry.register(space);
    }
    return SpaceState.fromDocument(document);
  }

  Future<void> refresh() async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final SpaceRegistryDocument document = await dependencies.registry.load();
    state = AsyncData(SpaceState.fromDocument(document));
    ref.invalidate(activeSpaceSessionProvider);
  }

  Future<void> switchTo(String spaceId) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final SpaceRegistryDocument document = await dependencies.registry.touch(
      spaceId,
      openedAtMs: dependencies.clock.nowMs(),
    );
    state = AsyncData(SpaceState.fromDocument(document));
    ref.invalidate(activeSpaceSessionProvider);
  }

  Future<SpaceDescriptor> createSpace({
    required String name,
    String? rootPath,
  }) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final String id = dependencies.ids.newId();
    final int now = dependencies.clock.nowMs();
    final SpaceDescriptor space = SpaceDescriptor(
      id: id,
      name: name,
      rootPath: rootPath ?? dependencies.paths.spaceRoot(id),
      createdMs: now,
      lastOpenedMs: now,
    );
    final SpaceRegistryDocument document = await dependencies.registry.register(
      space,
    );
    state = AsyncData(SpaceState.fromDocument(document));
    ref.invalidate(activeSpaceSessionProvider);
    return space;
  }

  Future<void> removeSpace(String spaceId) async {
    final AppDependencies dependencies = ref.read(appDependenciesProvider);
    final SpaceRegistryDocument document = await dependencies.registry.remove(
      spaceId,
    );
    state = AsyncData(SpaceState.fromDocument(document));
    ref.invalidate(activeSpaceSessionProvider);
  }
}

final AsyncNotifierProvider<SpaceManager, SpaceState> spaceManagerProvider =
    AsyncNotifierProvider<SpaceManager, SpaceState>(SpaceManager.new);

/// 当前激活空间。
final Provider<SpaceDescriptor?> activeSpaceProvider =
    Provider<SpaceDescriptor?>((Ref ref) {
      final SpaceState? state = ref.watch(spaceManagerProvider).value;
      return state?.active;
    });

/// 当前空间会话：空间切换时旧会话关闭，新会话打开。
final FutureProvider<SpaceSessionHandle?> activeSpaceSessionProvider =
    FutureProvider<SpaceSessionHandle?>((Ref ref) async {
      ref.keepAlive();
      final SpaceDescriptor? active = ref.watch(activeSpaceProvider);
      if (active == null) {
        return null;
      }
      final AppDependencies dependencies = ref.watch(appDependenciesProvider);
      final SpaceSessionHandle session = await dependencies.sessions.open(
        active,
      );
      ref.onDispose(session.close);
      return session;
    });
