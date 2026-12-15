import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AiProviderConfig _config(
  String model, {
  String baseUrl = 'https://example.test/v1',
  String apiKey = '',
  int maxTokens = 131072,
  int contextBudget = 1000000,
  int maxTurns = 128,
  AiProtocol protocol = AiProtocol.chatCompletions,
}) => AiProviderConfig(
  providerId: protocol == AiProtocol.responses && apiKey.isEmpty
      ? 'chatgpt'
      : 'custom',
  protocol: protocol,
  baseUrl: baseUrl,
  model: model,
  apiKey: apiKey,
  maxTokens: maxTokens,
  contextBudget: contextBudget,
  maxTurns: maxTurns,
  reasoningEffort: 'high',
  reasoningLevels: const <AiReasoningLevel>[
    AiReasoningLevel(level: 'off', apiValue: ''),
    AiReasoningLevel(level: 'high', apiValue: 'max'),
  ],
  inputTypes: const <String>{aiInputTypeText},
  sendWhileRunning: AssistantSendWhileRunning.steer,
  runtimeMemoryEnabled: false,
  disabledToolNames: const <String>{'write_note'},
  disabledSkillPaths: const <String>{'C:/skills/demo'},
);

AiProviderProfiles _sampleProfiles() => AiProviderProfiles(
  profiles: <AiProviderProfile>[
    AiProviderProfile(
      id: 'traebuddy',
      name: 'traebuddy',
      config: _config('traebuddy-large'),
    ),
    AiProviderProfile(
      id: 'gpt',
      name: 'gpt',
      config: _config('gpt-5-codex', protocol: AiProtocol.responses),
    ),
    AiProviderProfile(
      id: 'claude',
      name: 'claude',
      config: _config('claude-sonnet-4', protocol: AiProtocol.messages),
    ),
  ],
  activeId: 'gpt',
);

void main() {
  test('多供应商档案保留模型参数，全局偏好和工具授权独立往返', () {
    final AiProviderProfiles profiles = _sampleProfiles();
    final AiProviderProfiles restored = AiProviderProfiles.fromPreferencesJson(
      profiles.toPreferencesJson(),
    );

    expect(restored.profiles.map((AiProviderProfile p) => p.id), <String>[
      'traebuddy',
      'gpt',
      'claude',
    ]);
    expect(restored.profiles.map((AiProviderProfile p) => p.name), <String>[
      'traebuddy',
      'gpt',
      'claude',
    ]);
    expect(restored.activeId, 'gpt');

    final original = profiles.profileById('claude')!;
    final saved = original.toPreferencesJson()['config'] as Map<String, dynamic>;
    expect(saved.keys.toSet().intersection(AiAssistantSettings.wireKeys), isEmpty);
    final settings = AiAssistantSettings.fromJson(
      original.config.toAssistantSettings().toJson(),
    );
    final config = restored.profileById('claude')!.config.applyAssistantSettings(settings);
    expect(config.protocol, AiProtocol.messages);
    expect(config.model, 'claude-sonnet-4');
    expect(config.maxTokens, 131072);
    expect(config.contextBudget, 1000000);
    expect(config.maxTurns, 128);
    expect(config.reasoningEffort, 'high');
    expect(config.reasoningLevels, hasLength(2));
    expect(config.reasoningLevels.last.apiValue, 'max');
    expect(config.inputTypes, <String>{aiInputTypeText});
    expect(config.sendWhileRunning, AssistantSendWhileRunning.steer);
    expect(config.runtimeMemoryEnabled, isFalse);
    expect(config.disabledToolNames, <String>{'write_note'});
    expect(config.disabledSkillPaths, <String>{'C:/skills/demo'});
    expect(config.toJson().containsKey('temperature'), isFalse);
  });

  test('偏好 JSON 不保存密钥与 baseUrl，导出默认省略密钥', () {
    final AiProviderProfile profile = _sampleProfiles().profiles.first;
    final Map<String, dynamic> preferencesJson = profile.toPreferencesJson();
    final Map<String, dynamic> configJson =
        preferencesJson['config'] as Map<String, dynamic>;
    expect(configJson.containsKey('apiKey'), isFalse);
    expect(configJson.containsKey('baseUrl'), isFalse);
    expect(preferencesJson.containsKey('baseUrl'), isFalse);

    final Map<String, dynamic> exported = _sampleProfiles()
        .exportProfilesJson();
    expect(exported['apiKeysOmitted'], isTrue);
    final List<dynamic> exportedProfiles =
        exported['profiles'] as List<dynamic>;
    final Map<String, dynamic> first =
        exportedProfiles.first as Map<String, dynamic>;
    expect(first['apiKeyOmitted'], isTrue);
    final Map<String, dynamic> firstConfig =
        first['config'] as Map<String, dynamic>;
    expect(firstConfig.containsKey('apiKey'), isFalse);
    expect(firstConfig['baseUrl'], 'https://example.test/v1');

    final Map<String, dynamic> withKeys = AiProviderProfiles(
      profiles: <AiProviderProfile>[
        AiProviderProfile(
          id: 'traebuddy',
          name: 'traebuddy',
          config: _config('traebuddy-large', apiKey: 'secret-key'),
        ),
      ],
      activeId: 'traebuddy',
    ).exportProfilesJson(includeApiKeys: true);
    expect(withKeys['apiKeysOmitted'], isFalse);
    final Map<String, dynamic> keyedConfig =
        ((withKeys['profiles'] as List<dynamic>).first
                as Map<String, dynamic>)['config']
            as Map<String, dynamic>;
    expect(keyedConfig['apiKey'], 'secret-key');
  });

  test('当前使用可切换，删除当前使用时回落到第一个档案', () {
    final AiProviderProfiles profiles = _sampleProfiles();
    expect(profiles.activeProfile!.id, 'gpt');

    final AiProviderProfiles switched = profiles.withActive('claude');
    expect(switched.activeProfile!.id, 'claude');
    expect(switched.withActive('missing').activeId, 'claude');

    final AiProviderProfiles deleted = switched.withoutProfile('claude');
    expect(deleted.profiles, hasLength(2));
    expect(deleted.activeProfile!.id, 'traebuddy');

    final AiProviderProfiles empty = deleted
        .withoutProfile('traebuddy')
        .withoutProfile('gpt');
    expect(empty.isEmpty, isTrue);
    expect(empty.activeProfile, isNull);
    expect(empty.resolvedActiveId, isEmpty);
  });

  test('新增档案默认不切换当前使用，显式切换后生效', () {
    final AiProviderProfiles profiles = _sampleProfiles();
    final AiProviderProfile added = AiProviderProfile(
      id: 'local',
      name: '本地模型',
      config: _config('qwen3'),
    );
    final AiProviderProfiles next = profiles.withProfile(added);
    expect(next.profiles, hasLength(4));
    expect(next.activeProfile!.id, 'gpt');

    final AiProviderProfiles active = profiles.withProfile(
      added,
      makeActive: true,
    );
    expect(active.activeProfile!.id, 'local');
  });

  test('导入按 id 合并，再次导入按名称合并并保留本机密钥', () {
    final AiProviderProfiles local = AiProviderProfiles(
      profiles: <AiProviderProfile>[
        AiProviderProfile(
          id: 'gpt',
          name: 'gpt',
          config: _config('gpt-5', apiKey: 'local-key'),
        ),
      ],
      activeId: 'gpt',
    );
    final AiProviderProfiles incoming = AiProviderProfiles(
      profiles: <AiProviderProfile>[
        AiProviderProfile(
          id: 'gpt',
          name: 'gpt 订阅',
          config: _config('gpt-5-codex'),
        ),
        AiProviderProfile(
          id: 'claude',
          name: 'claude',
          config: _config('claude-sonnet-4', protocol: AiProtocol.messages),
        ),
      ],
      activeId: 'claude',
    );

    final AiProviderProfilesImportResult result = local.importProfilesJson(
      incoming.exportProfilesJson(),
    );
    expect(result.mergedIds, <String>['gpt']);
    expect(result.addedIds, <String>['claude']);
    expect(result.profiles.profiles, hasLength(2));
    final AiProviderProfile merged = result.profiles.profileById('gpt')!;
    expect(merged.name, 'gpt 订阅');
    expect(merged.config.model, 'gpt-5-codex');
    expect(merged.config.apiKey, 'local-key', reason: '导入不带密钥，保留本机密钥');
    expect(result.profiles.activeId, 'gpt', reason: '未要求切换时保持原当前使用');

    // 第二次导入：id 不同但名称相同，按名称合并。
    final AiProviderProfilesImportResult byName = result.profiles
        .importProfilesJson(<String, dynamic>{
          'activeId': 'claude-2',
          'profiles': <Map<String, dynamic>>[
            AiProviderProfile(
              id: 'claude-2',
              name: 'claude',
              config: _config('claude-opus-4'),
            ).toJson(),
          ],
        }, switchActive: true);
    expect(byName.mergedCount, 1);
    expect(byName.addedCount, 0);
    expect(
      byName.profiles.profileById('claude')!.config.model,
      'claude-opus-4',
    );
    expect(byName.profiles.activeId, 'claude', reason: '导入的当前使用映射到合并后的 id');
  });

  test('默认档案为单个自定义供应商', () {
    final AiProviderProfiles profiles = defaultAiProviderProfiles();
    expect(profiles.profiles, hasLength(1));
    expect(profiles.activeProfile!.id, 'custom');
    expect(profiles.activeProfile!.config.providerId, 'custom');
    expect(profiles.activeProfile!.config.baseUrl, isEmpty);
    expect(profiles.activeProfile!.config.model, isEmpty);
    expect(defaultAiProviderConfig().providerId, 'custom');
  });
}
