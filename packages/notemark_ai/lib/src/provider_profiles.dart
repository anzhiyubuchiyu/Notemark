import 'providers.dart';

/// 供应商档案：稳定 id、显示名与完整模型参数。
///
/// [id] 是档案的存储主键：密钥键为 `ai.apiKey.<id>`，供应商地址键为
/// `ai.provider.baseUrl.<id>`；[config] 里的 `apiKey` 与 `baseUrl` 属于连接与
/// 密钥信息，由仓储从安全存储合并，偏好库只保存其余字段。
class AiProviderProfile {
  const AiProviderProfile({
    required this.id,
    required this.name,
    required this.config,
  });

  /// 稳定 id：同一供应商在存储中的主键，创建后不再变化。
  final String id;

  /// 显示名（如 traebuddy / gpt / claude）；为空时回落到协议预设名。
  final String name;

  final AiProviderConfig config;

  /// 有效显示名：档案名为空时使用 [AiProviderConfig.displayName]。
  String get effectiveName =>
      name.trim().isEmpty ? config.displayName : name.trim();

  AiProviderProfile copyWith({
    String? id,
    String? name,
    AiProviderConfig? config,
  }) => AiProviderProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    config: config ?? this.config,
  );

  /// 偏好库用的 JSON：不含密钥，也不含 baseUrl（两者都存安全存储），
  /// 也不含全局 AI 行为设置（那部分单独一份与供应商无关）。
  Map<String, dynamic> toPreferencesJson() {
    final Map<String, dynamic> configJson = config.toProviderJson()
      ..remove('baseUrl');
    return <String, dynamic>{'id': id, 'name': name, 'config': configJson};
  }

  /// 解析偏好库 JSON；`baseUrl` 与 `apiKey` 由仓储从安全存储另行合并。
  factory AiProviderProfile.fromPreferencesJson(Map<String, dynamic> json) {
    final AiProviderConfig config = AiProviderConfig.fromJson(
      _configJsonOf(json),
    );
    return AiProviderProfile(
      id: _idOf(json, config),
      name: _nameOf(json, config),
      config: config.copyWith(apiKey: ''),
    );
  }

  /// 导出 JSON：包含 baseUrl，默认省略 apiKey 并标记 `apiKeyOmitted`。
  /// 只导出供应商范围内字段，全局 AI 行为设置不随供应商导出。
  Map<String, dynamic> toJson({bool includeApiKey = false}) {
    final Map<String, dynamic> configJson = config.toProviderJson();
    if (includeApiKey) {
      configJson['apiKey'] = config.apiKey;
    }
    return <String, dynamic>{
      'id': id,
      'name': name,
      if (!includeApiKey) 'apiKeyOmitted': true,
      'config': configJson,
    };
  }

  /// 解析导出 JSON（或偏好 JSON）：`config` 里的 apiKey 可缺省。
  factory AiProviderProfile.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> configJson = _configJsonOf(json);
    final Object? rawApiKey = configJson['apiKey'];
    final AiProviderConfig config = AiProviderConfig.fromJson(configJson);
    return AiProviderProfile(
      id: _idOf(json, config),
      name: _nameOf(json, config),
      config: config.copyWith(apiKey: rawApiKey is String ? rawApiKey : ''),
    );
  }

  /// 档案 JSON 里可能内嵌 `config`，也可能直接把配置字段平铺在顶层。
  static Map<String, dynamic> _configJsonOf(Map<String, dynamic> json) {
    final Object? raw = json['config'];
    if (raw is Map<String, dynamic>) {
      return raw;
    }
    if (raw is Map) {
      return <String, dynamic>{
        for (final MapEntry<Object?, Object?> entry in raw.entries)
          '${entry.key}': entry.value,
      };
    }
    return json;
  }

  static String _idOf(Map<String, dynamic> json, AiProviderConfig config) {
    final Object? raw = json['id'];
    final String id = raw is String ? raw.trim() : '';
    return id.isEmpty ? config.providerId : id;
  }

  static String _nameOf(Map<String, dynamic> json, AiProviderConfig config) {
    final Object? raw = json['name'];
    final String name = raw is String ? raw.trim() : '';
    return name.isEmpty ? config.displayName : name;
  }
}

/// 多供应商集合：全部档案与「当前使用」的档案 id。
class AiProviderProfiles {
  const AiProviderProfiles({required this.profiles, required this.activeId});

  final List<AiProviderProfile> profiles;

  /// 当前使用的档案 id；非法或为空时由 [activeProfile] 回落到第一个档案。
  final String activeId;

  bool get isEmpty => profiles.isEmpty;

  AiProviderProfile? profileById(String id) {
    for (final AiProviderProfile profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  /// 当前使用档案；[activeId] 无效时回落到第一个档案，空集合为 null。
  AiProviderProfile? get activeProfile {
    final AiProviderProfile? matched = profileById(activeId);
    if (matched != null) return matched;
    return profiles.isEmpty ? null : profiles.first;
  }

  /// 解析后的当前使用 id（空集合为空字符串）。
  String get resolvedActiveId => activeProfile?.id ?? '';

  /// 新增或替换档案；[makeActive] 为 true 时同时切换当前使用。
  AiProviderProfiles withProfile(
    AiProviderProfile profile, {
    bool makeActive = false,
  }) {
    final List<AiProviderProfile> next = <AiProviderProfile>[];
    bool replaced = false;
    for (final AiProviderProfile existing in profiles) {
      if (existing.id == profile.id) {
        next.add(profile);
        replaced = true;
      } else {
        next.add(existing);
      }
    }
    if (!replaced) {
      next.add(profile);
    }
    final String nextActive = makeActive || profiles.isEmpty
        ? profile.id
        : resolvedActiveId;
    return AiProviderProfiles(profiles: next, activeId: nextActive);
  }

  /// 删除档案；被删除的是当前使用时回落到第一个档案。
  AiProviderProfiles withoutProfile(String id) {
    final List<AiProviderProfile> next = <AiProviderProfile>[
      for (final AiProviderProfile profile in profiles)
        if (profile.id != id) profile,
    ];
    if (next.length == profiles.length) {
      return this;
    }
    if (next.isEmpty) {
      return const AiProviderProfiles(
        profiles: <AiProviderProfile>[],
        activeId: '',
      );
    }
    String nextActive = resolvedActiveId;
    if (nextActive == id || profileById(nextActive) == null) {
      nextActive = next.first.id;
    }
    return AiProviderProfiles(profiles: next, activeId: nextActive);
  }

  /// 切换当前使用；id 不在集合里时原样返回。
  AiProviderProfiles withActive(String id) {
    if (profileById(id) == null) {
      return this;
    }
    return AiProviderProfiles(profiles: profiles, activeId: id);
  }

  /// 偏好库 JSON：档案不含密钥与 baseUrl，只记录当前使用 id。
  Map<String, dynamic> toPreferencesJson() => <String, dynamic>{
    'activeId': resolvedActiveId,
    'profiles': <Map<String, dynamic>>[
      for (final AiProviderProfile profile in profiles)
        profile.toPreferencesJson(),
    ],
  };

  /// 解析偏好库 JSON；空集合与非法当前使用 id 由读取方按需回退。
  factory AiProviderProfiles.fromPreferencesJson(Map<String, dynamic> json) {
    final Object? rawActive = json['activeId'];
    return AiProviderProfiles(
      profiles: _profilesOf(json['profiles']),
      activeId: rawActive is String ? rawActive.trim() : '',
    );
  }

  /// 导出 JSON：包含 baseUrl，默认省略全部密钥并标记 `apiKeysOmitted`。
  Map<String, dynamic> exportProfilesJson({bool includeApiKeys = false}) =>
      <String, dynamic>{
        'activeId': resolvedActiveId,
        'apiKeysOmitted': !includeApiKeys,
        'profiles': <Map<String, dynamic>>[
          for (final AiProviderProfile profile in profiles)
            profile.toJson(includeApiKey: includeApiKeys),
        ],
      };

  /// 合并导入：按 id 合并，其次按显示名（忽略大小写与首尾空白）合并，
  /// 其余作为新档案加入。[switchActive] 为 true 时采用导入数据里的当前使用。
  AiProviderProfilesImportResult importProfilesJson(
    Map<String, dynamic> json, {
    bool switchActive = false,
  }) {
    final List<AiProviderProfile> next = List<AiProviderProfile>.of(profiles);
    final List<String> addedIds = <String>[];
    final List<String> mergedIds = <String>[];
    // 导入档案 id → 合并后的档案 id，用于把导入的当前使用映射到现有档案。
    final Map<String, String> idMap = <String, String>{};
    for (final AiProviderProfile incoming in _profilesOf(json['profiles'])) {
      int index = next.indexWhere(
        (AiProviderProfile profile) => profile.id == incoming.id,
      );
      if (index < 0) {
        final String incomingName = incoming.effectiveName.toLowerCase();
        index = next.indexWhere(
          (AiProviderProfile profile) =>
              profile.effectiveName.toLowerCase() == incomingName,
        );
      }
      if (index >= 0) {
        final AiProviderProfile existing = next[index];
        final AiProviderConfig config = incoming.config.copyWith(
          apiKey: existing.config.apiKey,
          baseUrl: incoming.config.baseUrl.trim().isEmpty
              ? existing.config.baseUrl
              : incoming.config.baseUrl,
        );
        next[index] = AiProviderProfile(
          id: existing.id,
          name: incoming.effectiveName,
          config: config,
        );
        mergedIds.add(existing.id);
        if (incoming.id.isNotEmpty) {
          idMap[incoming.id] = existing.id;
        }
        continue;
      }
      final String id = incoming.id.isNotEmpty
          ? incoming.id
          : _fallbackImportId(next);
      next.add(
        AiProviderProfile(
          id: id,
          name: incoming.effectiveName,
          config: incoming.config.copyWith(apiKey: ''),
        ),
      );
      addedIds.add(id);
      if (incoming.id.isNotEmpty) {
        idMap[incoming.id] = id;
      }
    }
    String activeId = resolvedActiveId;
    if (switchActive) {
      final Object? rawActive = json['activeId'];
      final String requested = rawActive is String ? rawActive.trim() : '';
      final String mapped = idMap[requested] ?? requested;
      if (mapped.isNotEmpty && profileByIdIn(next, mapped) != null) {
        activeId = mapped;
      }
    }
    if (activeId.isEmpty && next.isNotEmpty) {
      activeId = next.first.id;
    }
    return AiProviderProfilesImportResult(
      profiles: AiProviderProfiles(profiles: next, activeId: activeId),
      addedIds: addedIds,
      mergedIds: mergedIds,
    );
  }

  static AiProviderProfile? profileByIdIn(
    List<AiProviderProfile> profiles,
    String id,
  ) {
    for (final AiProviderProfile profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  static List<AiProviderProfile> _profilesOf(Object? raw) {
    if (raw is! List) {
      return <AiProviderProfile>[];
    }
    final List<AiProviderProfile> parsed = <AiProviderProfile>[];
    for (final Object? item in raw) {
      if (item is Map<String, dynamic>) {
        parsed.add(AiProviderProfile.fromJson(item));
      } else if (item is Map) {
        parsed.add(
          AiProviderProfile.fromJson(<String, dynamic>{
            for (final MapEntry<Object?, Object?> entry in item.entries)
              '${entry.key}': entry.value,
          }),
        );
      }
    }
    return parsed;
  }

  static String _fallbackImportId(List<AiProviderProfile> profiles) {
    int index = 1;
    while (profileByIdIn(profiles, 'provider-$index') != null) {
      index += 1;
    }
    return 'provider-$index';
  }
}

/// 导入结果：合并后的集合与新增/合并的档案 id。
class AiProviderProfilesImportResult {
  const AiProviderProfilesImportResult({
    required this.profiles,
    required this.addedIds,
    required this.mergedIds,
  });

  final AiProviderProfiles profiles;

  /// 新增档案的 id。
  final List<String> addedIds;

  /// 合并进已有档案后的档案 id。
  final List<String> mergedIds;

  int get addedCount => addedIds.length;

  int get mergedCount => mergedIds.length;
}

/// 默认供应商配置：使用自定义预设，地址与模型为空。
AiProviderConfig defaultAiProviderConfig() {
  final AiProviderPreset preset = aiProviderPresets.first;
  return AiProviderConfig(
    providerId: preset.id,
    protocol: preset.protocol,
    baseUrl: preset.baseUrl,
    model: preset.defaultModel,
  );
}

/// 默认供应商集合：仅一个自定义档案，当前使用即该档案。
AiProviderProfiles defaultAiProviderProfiles() {
  final AiProviderPreset preset = aiProviderPresets.first;
  return AiProviderProfiles(
    profiles: <AiProviderProfile>[
      AiProviderProfile(
        id: preset.id,
        name: preset.name,
        config: defaultAiProviderConfig(),
      ),
    ],
    activeId: preset.id,
  );
}
