import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _MemoryPreferences implements AssistantPreferencesPort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

AiProviderConfig _config({
  String baseUrl = 'https://example.test/v1',
  String model = 'traebuddy-large',
  String apiKey = '',
  int contextBudget = 1000000,
}) => AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: baseUrl,
  model: model,
  apiKey: apiKey,
  contextBudget: contextBudget,
);

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_profiles_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  /// 每个服务一份独立的 Pi 全局目录：系统提示词以那里的规则文件为唯一来源，
  /// 不能落到运行测试的真实用户主目录上。
  String createPiAgentDir() {
    final Directory directory = Directory.systemTemp.createTempSync(
      'notemark_profiles_pi_',
    );
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    return directory.path;
  }

  test('saveConfig 合并当前供应商：偏好落设置库、密钥与地址落安全存储', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );

    await service.saveConfig(
      _config(apiKey: 'sk-secret', contextBudget: 64000),
    );
    final AiProviderConfig loaded = await service.loadConfig();
    expect(loaded.baseUrl, 'https://example.test/v1');
    expect(loaded.model, 'traebuddy-large');
    expect(loaded.apiKey, 'sk-secret');
    expect(loaded.contextBudget, 64000);

    final String stored = preferences.values['ai.providers']!;
    expect(stored, isNot(contains('sk-secret')));
    expect(stored, isNot(contains('https://example.test/v1')));
    expect(secure.values['ai.apiKey.custom'], 'sk-secret');
    expect(
      secure.values['ai.provider.baseUrl.custom'],
      'https://example.test/v1',
    );

    // 系统提示词以 Pi 全局规则文件为唯一来源：不落设置库，也不落安全存储。
    await service.saveInstructions('新提示词');
    expect(await service.loadInstructions(), '新提示词');
    expect(preferences.values.containsKey('ai.system.prompt'), isFalse);
    expect(secure.values.containsKey('ai.system.prompt'), isFalse);
    await service.resetInstructions();
    expect(
      await service.loadInstructions(),
      AssistantService.defaultSystemPrompt,
    );
    expect(preferences.values.containsKey('ai.system.prompt'), isFalse);
    expect(secure.values.containsKey('ai.system.prompt'), isFalse);
  });

  test('切换当前使用后 loadConfig 返回新供应商，saveConfig 只改当前供应商', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );

    final AiProviderProfile traebuddy = await service.createProviderProfile(
      name: 'traebuddy',
      config: _config(
        baseUrl: 'https://traebuddy.test/v1',
        model: 'traebuddy-large',
        apiKey: 'key-traebuddy',
      ),
    );
    final AiProviderProfile claude = await service.createProviderProfile(
      name: 'claude',
      config: _config(
        baseUrl: 'https://claude.test/v1',
        model: 'claude-sonnet-4',
        apiKey: 'key-claude',
      ),
    );
    expect(await service.activeProviderId(), 'custom', reason: '新建默认不切换');
    expect(secure.values['ai.apiKey.${traebuddy.id}'], 'key-traebuddy');

    await service.setActiveProvider(claude.id);
    final AiProviderConfig active = await service.loadConfig();
    expect(active.model, 'claude-sonnet-4');
    expect(active.baseUrl, 'https://claude.test/v1');
    expect(active.apiKey, 'key-claude');

    await service.setActiveProvider(traebuddy.id);
    expect((await service.loadConfig()).model, 'traebuddy-large');
    await service.saveConfig(
      (await service.loadConfig()).copyWith(model: 'traebuddy-2'),
    );

    final List<AiProviderProfile> profiles = await service
        .loadProviderProfiles();
    expect(
      profiles
          .firstWhere((AiProviderProfile p) => p.id == traebuddy.id)
          .config
          .model,
      'traebuddy-2',
    );
    expect(
      profiles
          .firstWhere((AiProviderProfile p) => p.id == claude.id)
          .config
          .model,
      'claude-sonnet-4',
      reason: '切换后 saveConfig 只更新当前供应商',
    );
    expect(
      profiles
          .firstWhere((AiProviderProfile p) => p.id == claude.id)
          .config
          .apiKey,
      'key-claude',
      reason: '档案读取时合并各自的密钥',
    );

    expect(
      () => service.setActiveProvider('missing'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('删除当前使用的供应商回落到第一个，删空后补回默认档案', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );

    final AiProviderProfile added = await service.createProviderProfile(
      name: 'gpt',
      config: _config(baseUrl: 'https://gpt.test/v1', model: 'gpt-5'),
      makeActive: true,
    );
    expect(await service.activeProviderId(), added.id);

    await service.deleteProviderProfile(added.id);
    expect(await service.activeProviderId(), 'custom');
    expect(secure.values.containsKey('ai.apiKey.${added.id}'), isFalse);
    expect(
      secure.values.containsKey('ai.provider.baseUrl.${added.id}'),
      isFalse,
    );
    expect((await service.loadConfig()).model, isEmpty);

    await service.deleteProviderProfile('custom');
    final List<AiProviderProfile> profiles = await service
        .loadProviderProfiles();
    expect(profiles, hasLength(1));
    expect(profiles.single.id, 'custom', reason: '删空后补回默认档案');
    expect(await service.activeProviderId(), 'custom');
  });

  test('导出默认省略密钥，导入按 id/名称合并并保留本机密钥', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );

    final AiProviderProfile gpt = await service.saveProviderProfile(
      AiProviderProfile(
        id: 'gpt',
        name: 'gpt',
        config: _config(
          baseUrl: 'https://gpt.test/v1',
          model: 'gpt-5',
          apiKey: 'sk-local-gpt',
        ),
      ),
    );
    await service.createProviderProfile(
      name: 'claude',
      config: _config(
        baseUrl: 'https://claude.test/v1',
        model: 'claude-sonnet-4',
      ),
    );

    final Map<String, dynamic> exported = await service.exportProfilesJson();
    expect(exported['apiKeysOmitted'], isTrue);
    final String exportedText = jsonEncode(exported);
    expect(exportedText, isNot(contains('sk-local-gpt')));
    expect(exportedText, contains('https://gpt.test/v1'));

    final Map<String, dynamic> imported = <String, dynamic>{
      'activeId': gpt.id,
      'profiles': <Map<String, dynamic>>[
        AiProviderProfile(
          id: gpt.id,
          name: 'gpt 订阅',
          config: _config(baseUrl: 'https://gpt.test/v2', model: 'gpt-5-codex'),
        ).toJson(),
        AiProviderProfile(
          id: 'deepseek',
          name: 'deepseek',
          config: _config(
            baseUrl: 'https://deepseek.test/v1',
            model: 'deepseek-chat',
          ),
        ).toJson(),
      ],
    };
    final AiProviderProfilesImportResult result = await service
        .importProfilesJson(imported, switchActive: true);
    expect(result.mergedIds, <String>['gpt']);
    expect(result.addedIds, <String>['deepseek']);
    expect(result.profiles.activeId, 'gpt');

    final AiProviderConfig active = await service.loadConfig();
    expect(active.model, 'gpt-5-codex');
    expect(active.baseUrl, 'https://gpt.test/v2');
    expect(active.apiKey, 'sk-local-gpt', reason: '导入不含密钥，本机密钥保留');
    expect(secure.values['ai.provider.baseUrl.gpt'], 'https://gpt.test/v2');
    expect(
      secure.values['ai.provider.baseUrl.deepseek'],
      'https://deepseek.test/v1',
    );
  });

  test('真实设置库跨实例持久化偏好，密钥仍在安全存储', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final String settingsFile = p.join(space.root.path, 'user-settings.db');
    final NotemarkDatabase database = NotemarkDatabase.openSettings(
      settingsFile,
    );
    addTearDown(database.close);
    final SqliteAssistantPreferencesRepository preferences =
        SqliteAssistantPreferencesRepository(database);
    // 两个实例必须共用同一个 Pi 全局目录，才能验证提示词跨实例保持。
    final String piAgentDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: piAgentDir,
    );
    await service.saveConfig(_config(apiKey: 'persisted-key'));
    await service.saveInstructions('持久化提示词');

    final AssistantService restarted = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: SqliteAssistantPreferencesRepository(database),
      piGlobalAgentDir: piAgentDir,
    );
    final AiProviderConfig config = await restarted.loadConfig();
    expect(config.model, 'traebuddy-large');
    expect(config.apiKey, 'persisted-key');
    expect(await restarted.loadInstructions(), '持久化提示词');
    final Map<String, dynamic> exported = await restarted.exportProfilesJson();
    expect(jsonEncode(exported), isNot(contains('persisted-key')));
  });

  test('ChatGPT 登录档案保存时不写 apiKey，清空密钥也不删除已登录令牌', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );
    const AiProviderConfig chatgpt = AiProviderConfig(
      providerId: 'chatgpt',
      protocol: AiProtocol.responses,
      baseUrl: 'https://chatgpt.com/backend-api/codex',
      model: 'gpt-5-codex',
      apiKey: 'login-token',
    );

    final AiProviderProfile profile = await service.createProviderProfile(
      name: 'ChatGPT 登录',
      config: chatgpt,
      makeActive: true,
    );
    expect(secure.values['ai.apiKey.${profile.id}'], 'login-token');
    expect(await service.loadProviderApiKey(profile.id), 'login-token');

    // 表单保存时把密钥留空：已登录的令牌不被删除，下次读取仍然拿到。
    await service.saveProviderProfile(
      profile.copyWith(config: chatgpt.copyWith(apiKey: '')),
    );
    expect(secure.values['ai.apiKey.${profile.id}'], 'login-token');
    expect(await service.loadProviderApiKey(profile.id), 'login-token');

    // 新的令牌仍可经登录流程写入。
    await service.saveProviderProfile(
      profile.copyWith(config: chatgpt.copyWith(apiKey: 'new-token')),
    );
    expect(await service.loadProviderApiKey(profile.id), 'new-token');
  });

  test('全局 AI 设置与供应商分开存储，切换供应商时保持不变', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: createPiAgentDir(),
    );

    final AiProviderProfile a = await service.createProviderProfile(
      name: 'A',
      config: _config(
        baseUrl: 'https://a.test/v1',
        model: 'model-a',
        apiKey: 'key-a',
      ),
      makeActive: true,
    );
    // 在 A 上同时改供应商字段（模型）与全局偏好（权限、扩展工具、记忆）。
    await service.saveConfig(
      (await service.loadConfig()).copyWith(
        model: 'model-a2',
        codemodeEnabled: true,
        toolSearchEnabled: true,
        runtimeMemoryEnabled: false,
        dataPermissions: const AssistantDataPermissions(remote: false),
      ),
    );

    // 全局设置单独一份；供应商 JSON 不含任何全局字段。
    final String storedProfiles = preferences.values['ai.providers']!;
    expect(storedProfiles, isNot(contains('codemodeEnabled')));
    expect(storedProfiles, isNot(contains('dataPermissions')));
    expect(storedProfiles, isNot(contains('runtimeMemoryEnabled')));
    expect(preferences.values.containsKey('ai.assistantSettings'), isTrue);
    expect(
      preferences.values['ai.assistantSettings'],
      contains('codemodeEnabled'),
    );

    // 新建并切到 B：连接与模型换成 B 的，全局设置仍是同一份。
    await service.createProviderProfile(
      name: 'B',
      config: _config(
        baseUrl: 'https://b.test/v1',
        model: 'model-b',
        apiKey: 'key-b',
      ),
      makeActive: true,
    );
    final AiProviderConfig b = await service.loadConfig();
    expect(b.model, 'model-b');
    expect(b.baseUrl, 'https://b.test/v1');
    expect(b.apiKey, 'key-b');
    expect(b.codemodeEnabled, isTrue, reason: '全局设置不随供应商变化');
    expect(b.toolSearchEnabled, isTrue);
    expect(b.runtimeMemoryEnabled, isFalse);
    expect(b.dataPermissions.remote, isFalse);

    // 切回 A：A 自己的模型还在，全局设置也还在。
    await service.setActiveProvider(a.id);
    final AiProviderConfig back = await service.loadConfig();
    expect(back.model, 'model-a2');
    expect(back.codemodeEnabled, isTrue);
    expect(back.dataPermissions.remote, isFalse);
  });
}
