import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';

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

AiProviderConfig _config({String model = 'model-a'}) => AiProviderConfig(
  providerId: 'custom',
  protocol: AiProtocol.chatCompletions,
  baseUrl: 'https://example.test/v1',
  model: model,
);

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_conv_model_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  test('保存会话的其他偏好不把会话档位写回全局', () async {
    final space = createSpace();
    final service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);
    await service.saveConfig(_config().copyWith(reasoningEffort: 'low'));
    await service.createConversation('s1', id: 'c1', nowMs: 1);
    await service.setConversationModelSelection(
      's1',
      'c1',
      reasoningEffort: 'high',
    );
    final current = await service.configForConversation('s1', 'c1');
    await service.saveConfigForConversation(
      's1',
      'c1',
      current.copyWith(maxTurns: 12),
    );
    expect((await service.loadConfig()).reasoningEffort, 'low');
    expect((await service.loadConfig()).maxTurns, 12);
    expect(
      (await service.configForConversation('s1', 'c1')).reasoningEffort,
      'high',
    );
    await service.setConversationModelSelection(
      's1',
      'c1',
      reasoningEffort: 'off',
    );
    expect(
      (await service.configForConversation(
        's1',
        'c1',
      )).effectiveReasoningEffort,
      isEmpty,
    );
    await service.setConversationModelSelection(
      's1',
      'c1',
      reasoningEffort: '',
    );
    expect(
      (await service.configForConversation('s1', 'c1')).reasoningEffort,
      'low',
    );
  });

  test('模型与推理档位随会话：在一个会话切换不影响另一个会话', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);

    // 两个供应商档案：A 是当前使用，B 是另一个会话要选的。
    final AiProviderProfile profileA = await service.createProviderProfile(
      name: 'A',
      config: _config(model: 'model-a'),
      makeActive: true,
    );
    final AiProviderProfile profileB = await service.createProviderProfile(
      name: 'B',
      config: _config(model: 'model-b'),
    );

    await service.createConversation('s1', id: 'c1', nowMs: 1);
    await service.createConversation('s1', id: 'c2', nowMs: 2);

    // c1 选 B 与 max 档；c2 不选，跟随当前使用 A（档位取档案默认 high）。
    await service.setConversationModelSelection(
      's1',
      'c1',
      providerProfileId: profileB.id,
      reasoningEffort: 'max',
      nowMs: 3,
    );

    final AiProviderConfig c1 = await service.configForConversation('s1', 'c1');
    final AiProviderConfig c2 = await service.configForConversation('s1', 'c2');
    expect(c1.model, 'model-b');
    expect(c1.reasoningEffort, 'max');
    expect(c2.model, 'model-a');
    expect(c2.reasoningEffort, 'high', reason: '按当前使用档案的默认档位，不继承 c1 的选择');

    // 全局当前使用仍是 A：切会话不切换全局档案。
    expect(await service.activeProviderId(), profileA.id);

    // 会话记录持久化：重读会话仍带自己的选择。
    final AssistantConversation? stored = await service.findConversation(
      's1',
      'c1',
    );
    expect(stored?.providerProfileId, profileB.id);
    expect(stored?.reasoningEffort, 'max');
  });

  test('会话选定的供应商被删除后回退当前使用档案，不报错', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);

    final AiProviderProfile profileA = await service.createProviderProfile(
      name: 'A',
      config: _config(model: 'model-a'),
      makeActive: true,
    );
    final AiProviderProfile profileB = await service.createProviderProfile(
      name: 'B',
      config: _config(model: 'model-b'),
    );
    await service.createConversation('s1', id: 'c1', nowMs: 1);
    await service.setConversationModelSelection(
      's1',
      'c1',
      providerProfileId: profileB.id,
      nowMs: 2,
    );
    await service.deleteProviderProfile(profileB.id);

    final AiProviderConfig resolved = await service.configForConversation(
      's1',
      'c1',
    );
    expect(resolved.model, 'model-a');
    expect(await service.activeProviderId(), profileA.id);
  });

  test('setConversationModelSelection 只更新会话，不改动全局档案配置', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);

    final AiProviderProfile profileA = await service.createProviderProfile(
      name: 'A',
      config: _config(model: 'model-a'),
      makeActive: true,
    );
    await service.createConversation('s1', id: 'c1', nowMs: 1);

    await service.setConversationModelSelection(
      's1',
      'c1',
      reasoningEffort: 'low',
      nowMs: 2,
    );

    final AiProviderConfig global = await service.loadConfig();
    expect(global.model, 'model-a');
    expect(global.reasoningEffort, isNot('low'), reason: '全局档案本身未被会话档位改动');
    final List<AiProviderProfile> profiles = await service
        .loadProviderProfiles();
    final AiProviderProfile reloaded = profiles.firstWhere(
      (AiProviderProfile item) => item.id == profileA.id,
    );
    expect(
      reloaded.config.reasoningEffort,
      isNot('low'),
      reason: '会话档位不写回全局档案',
    );
  });

  test('聊天取密钥用会话绑定的档案，而非全局当前使用档案', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: _MemoryPreferences(),
    );
    addTearDown(service.dispose);

    // 全局当前使用是 A；B 是另一个会话要绑定的档案，两者各有独立密钥。
    final AiProviderProfile profileA = await service.createProviderProfile(
      name: 'A',
      config: _config(model: 'model-a').copyWith(
        providerId: 'custom',
        protocol: AiProtocol.responses,
        baseUrl: 'https://a.test/v1',
        apiKey: 'key-a',
      ),
      makeActive: true,
    );
    final AiProviderProfile profileB = await service.createProviderProfile(
      name: 'B',
      config: _config(model: 'model-b').copyWith(
        providerId: 'custom',
        protocol: AiProtocol.responses,
        baseUrl: 'https://b.test/v1',
        apiKey: 'key-b',
      ),
    );
    await service.createConversation('s1', id: 'c1', nowMs: 1);
    await service.setConversationModelSelection(
      's1',
      'c1',
      providerProfileId: profileB.id,
      nowMs: 2,
    );

    // 全局当前使用仍是 A（只作为新会话默认），会话 c1 绑定 B。
    expect(await service.activeProviderId(), profileA.id);
    final AiProviderConfig bound = await service.configForConversation(
      's1',
      'c1',
    );
    expect(bound.apiKey, 'key-b', reason: '会话配置已带绑定档案 B 的密钥');
    expect(
      await service.resolveRunApiKey(bound),
      'key-b',
      reason: '聊天必须用绑定档案 B 的密钥；误用全局当前使用 A 的 key 会 401',
    );

    // 本轮配置没有密钥时，才回退到当前使用档案的密钥兜底。
    expect(
      await service.resolveRunApiKey(_config(model: 'model-x')),
      'key-a',
      reason: '无自带密钥时回退全局当前使用档案的密钥',
    );

    // 密钥首尾空白被清理，与模型列表请求的 trim 行为一致。
    expect(
      await service.resolveRunApiKey(
        _config(model: 'model-y').copyWith(apiKey: '  key-trim \n'),
      ),
      'key-trim',
    );
  });
}
