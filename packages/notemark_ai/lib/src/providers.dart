import 'package:meta/meta.dart';

import 'data_permission.dart';
import 'models.dart';
import 'permission.dart';
import 'pi_runtime_options.dart';

/// 供应商预设：自定义供应商使用三种标准协议，ChatGPT 登录使用 Responses。
class AiProviderPreset {
  const AiProviderPreset({
    required this.id,
    required this.name,
    required this.protocol,
    required this.baseUrl,
    required this.defaultModel,
    this.requiresKey = true,
    this.isLogin = false,
  });

  final String id;
  final String name;
  final AiProtocol protocol;
  final String baseUrl;
  final String defaultModel;
  final bool requiresKey;
  final bool isLogin;
}

const List<AiProviderPreset> aiProviderPresets = <AiProviderPreset>[
  AiProviderPreset(
    id: 'custom',
    name: '自定义',
    protocol: AiProtocol.chatCompletions,
    baseUrl: '',
    defaultModel: '',
  ),
  AiProviderPreset(
    id: 'chatgpt',
    name: 'ChatGPT 登录',
    protocol: AiProtocol.responses,
    baseUrl: 'https://chatgpt.com/backend-api/codex',
    defaultModel: 'gpt-5-codex',
    isLogin: true,
  ),
];

/// 模型接受的输入类型：文本。
const String aiInputTypeText = 'text';

/// 模型接受的输入类型：图片。
const String aiInputTypeImage = 'image';

/// 默认同时支持文本与图片输入。
const Set<String> aiDefaultInputTypes = <String>{
  aiInputTypeText,
  aiInputTypeImage,
};

/// 推理档位可选项。
const List<String> aiReasoningLevelOptions = <String>[
  'off',
  'minimal',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

/// 默认思考档位：供应商档案未单独选择时下发的档位。
const String aiDefaultReasoningEffort = 'high';

/// 一个推理档位与它对应的 API 参数值。
class AiReasoningLevel {
  const AiReasoningLevel({required this.level, required this.apiValue});

  /// 档位名：off/minimal/low/medium/high/xhigh/max。
  final String level;

  /// 传给供应商的参数值；空字符串表示关闭思考。
  final String apiValue;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'level': level,
    'apiValue': apiValue,
  };

  factory AiReasoningLevel.fromJson(Map<String, dynamic> json) {
    final Object? rawLevel = json['level'];
    final String level = rawLevel is String ? rawLevel.trim() : '';
    final Object? rawApiValue = json['apiValue'];
    return AiReasoningLevel(
      level: aiReasoningLevelOptions.contains(level) ? level : 'low',
      apiValue: rawApiValue is String ? rawApiValue : '',
    );
  }
}

/// 默认推理档位表：关闭思考，其余档位的 API 参数值与档位同名。
const List<AiReasoningLevel> aiDefaultReasoningLevels = <AiReasoningLevel>[
  AiReasoningLevel(level: 'off', apiValue: ''),
  AiReasoningLevel(level: 'low', apiValue: 'low'),
  AiReasoningLevel(level: 'medium', apiValue: 'medium'),
  AiReasoningLevel(level: 'high', apiValue: 'high'),
  AiReasoningLevel(level: 'xhigh', apiValue: 'xhigh'),
  AiReasoningLevel(level: 'max', apiValue: 'max'),
];

/// 对话进行中按下发送按钮的行为。
enum AssistantSendWhileRunning {
  /// 本轮结束后自动作为新的用户轮次发送。
  queue('queue'),

  /// 立即插入下一次模型请求，不写入聊天记录。
  steer('steer');

  const AssistantSendWhileRunning(this.wireName);

  /// 配置里持久化的取值。
  ///
  /// 必须显式声明而不能取 [Enum.name]：启用 `--obfuscate` 后枚举名会被改写，
  /// 已保存的用户配置将无法再被 [fromWire] 识别。
  final String wireName;

  String get label => switch (this) {
    AssistantSendWhileRunning.queue => '排队发送',
    AssistantSendWhileRunning.steer => '插话发送',
  };

  static AssistantSendWhileRunning fromWire(String? raw) =>
      raw == AssistantSendWhileRunning.steer.wireName
      ? AssistantSendWhileRunning.steer
      : AssistantSendWhileRunning.queue;
}

/// 用户配置。
class AiProviderConfig {
  const AiProviderConfig({
    required this.providerId,
    required this.protocol,
    required this.baseUrl,
    required this.model,
    this.apiKey = '',
    this.maxTokens = 131072,
    this.allowWrites = false,
    this.mode = AssistantPermissionMode.readonly,
    this.reasoningEffort = aiDefaultReasoningEffort,
    this.reasoningEnabled = true,
    this.reasoningLevels = aiDefaultReasoningLevels,
    this.inputTypes = aiDefaultInputTypes,
    this.maxTurns = 128,
    this.sendWhileRunning = AssistantSendWhileRunning.queue,
    this.contextBudget = 1000000,
    this.disabledToolNames = const <String>{},
    this.disabledSkillPaths = const <String>{},
    this.runtimeMemoryEnabled = true,
    this.workspaceDirectory = '',
    this.skillRoots = const <String>[],
    this.dataPermissions = AssistantDataPermissions.all,
    this.cacheWarming = AssistantCacheWarming.off,
    this.codemodeEnabled = false,
    this.toolSearchEnabled = false,
    this.piGlobalCompatEnabled = false,
    this.enabledPiGlobalExtensionPaths = const <String>{},
  });

  final String providerId;
  final AiProtocol protocol;
  final String baseUrl;
  final String model;
  final String apiKey;

  /// 单次响应的最大输出 token 数；默认 128K（131,072）。
  final int maxTokens;

  /// 是否允许 AI 创建或追加内容。默认关闭，需用户显式开启。
  final bool allowWrites;

  /// 工具执行模式；决定写操作与命令类工具的授权裁决。
  final AssistantPermissionMode mode;

  /// 当前选择的推理档位（在对话输入区的模型弹层里选择）。
  ///
  /// 默认 [aiDefaultReasoningEffort]；空值表示不指定推理。
  final String reasoningEffort;

  /// 是否启用推理档位表；关闭后档位表隐藏，配置保留，输入区也不再提供选择。
  final bool reasoningEnabled;

  /// 推理档位与 API 参数值的映射；off 档的值为空字符串。
  final List<AiReasoningLevel> reasoningLevels;

  /// 模型接受的输入类型，取值 [aiInputTypeText] 或 [aiInputTypeImage]；
  /// 默认两者都支持。
  final Set<String> inputTypes;

  /// Agent 循环的最大轮次（1–1024）。
  final int maxTurns;

  /// 对话进行中按下发送按钮的行为：排队或引导。
  final AssistantSendWhileRunning sendWhileRunning;

  /// 模型上下文预算；输出预算最多占四分之一。
  final int contextBudget;
  final Set<String> disabledToolNames;
  final Set<String> disabledSkillPaths;

  /// 是否启用模型自主的运行时记忆：开启时主模型可用 remember_memory 保存长期记忆，
  /// 并在后续轮次检索历史证据。关闭时不注入历史记忆，也不暴露写入工具。
  final bool runtimeMemoryEnabled;

  /// Agent 工作目录；空值表示使用当前空间附件目录（工作空间）。
  final String workspaceDirectory;

  /// 用户添加的 Skill 根目录；默认目录由运行时固定提供。
  final List<String> skillRoots;

  /// 应用数据权限：笔记、知识库、待办任务与记忆库的读取/写入授权。
  ///
  /// 缺省与历史配置都是全部授权；与执行模式、`allowWrites` 是叠加关系，
  /// 数据域未授权时工具调用直接拒绝。
  final AssistantDataPermissions dataPermissions;

  /// 提示缓存预热：会话空闲期间重发一次请求，让供应商侧的 prompt cache 不过期。
  final AssistantCacheWarming cacheWarming;

  /// 是否启用 codemode：模型写脚本批量调用工具，减少来回轮次。
  final bool codemodeEnabled;

  /// 是否启用 tool_search：工具较多时由模型按需检索，而不是全量声明。
  final bool toolSearchEnabled;

  /// 是否读取 Pi 全局目录（`~/.pi/agent`）里的技能、MCP 与规则。
  ///
  /// 关闭时行为与只使用应用自有目录一致：Pi 全局目录不参与资源发现。
  final bool piGlobalCompatEnabled;

  /// 已获授权加载的 Pi 全局扩展文件绝对路径。
  ///
  /// Pi 扩展在加载时执行其中的代码，因此逐个文件授权，不提供「全部加载」；
  /// 只在该路径仍属于 Pi 全局 `extensions` 目录时才生效。
  final Set<String> enabledPiGlobalExtensionPaths;

  int get effectiveContextBudget => contextBudget < 1 ? 1 : contextBudget;
  int get effectiveMaxTokens => effectiveContextBudget < 4
      ? 0
      : maxTokens.clamp(1, effectiveContextBudget ~/ 4);
  int get effectiveMaxTurns => maxTurns.clamp(1, 1024);

  /// 模型是否接受文本输入。
  bool get supportsTextInput => inputTypes.contains(aiInputTypeText);

  /// 模型是否接受图片输入。
  bool get supportsImageInput => inputTypes.contains(aiInputTypeImage);

  /// 本轮实际下发给供应商的推理参数值。
  ///
  /// 推理等级关闭或档位为 `off` 时为空（不指定推理）；否则取档位表里
  /// 该档位对应的 API 参数值，档位不在表里时沿用档位名。
  String get effectiveReasoningEffort {
    if (!reasoningEnabled) return '';
    final String level = reasoningEffort.trim();
    if (level.isEmpty || level == 'off') return '';
    for (final AiReasoningLevel item in reasoningLevels) {
      if (item.level == level) return item.apiValue.trim();
    }
    return level;
  }

  String get displayName {
    for (final AiProviderPreset preset in aiProviderPresets) {
      if (preset.id == providerId) {
        return preset.name;
      }
    }
    return '自定义';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'providerId': providerId,
    'protocol': protocol.wireName,
    'baseUrl': baseUrl,
    'model': model,
    'maxTokens': maxTokens,
    'allowWrites': allowWrites,
    'mode': mode.wireName,
    'reasoningEffort': reasoningEffort,
    'reasoningEnabled': reasoningEnabled,
    'reasoningLevels': <Map<String, dynamic>>[
      for (final AiReasoningLevel level in reasoningLevels) level.toJson(),
    ],
    'inputTypes': inputTypes.toList(),
    'maxTurns': maxTurns,
    'sendWhileRunning': sendWhileRunning.wireName,
    'contextBudget': contextBudget,
    'disabledToolNames': disabledToolNames.toList(),
    'disabledSkillPaths': disabledSkillPaths.toList(),
    'runtimeMemoryEnabled': runtimeMemoryEnabled,
    'workspaceDirectory': workspaceDirectory,
    'skillRoots': skillRoots,
    'dataPermissions': dataPermissions.toJson(),
    'cacheWarming': cacheWarming.wireName,
    'codemodeEnabled': codemodeEnabled,
    'toolSearchEnabled': toolSearchEnabled,
    'piGlobalCompatEnabled': piGlobalCompatEnabled,
    'enabledPiGlobalExtensionPaths': enabledPiGlobalExtensionPaths.toList(),
  };

  factory AiProviderConfig.fromJson(Map<String, dynamic> json) {
    final String rawProvider = (json['providerId'] as String?) ?? 'custom';
    final String providerId =
        aiProviderPresets.any(
          (AiProviderPreset preset) => preset.id == rawProvider,
        )
        ? rawProvider
        : 'custom';
    final bool allowWrites = json['allowWrites'] == true;
    final String? rawMode = json['mode'] as String?;
    final Object? rawLevels = json['reasoningLevels'];
    final List<AiReasoningLevel> reasoningLevels = rawLevels is List
        ? <AiReasoningLevel>[
            for (final Object? item in rawLevels)
              if (item is Map<dynamic, dynamic>) _reasoningLevelOf(item),
          ]
        : aiDefaultReasoningLevels;
    final Object? rawInputTypes = json['inputTypes'];
    final Set<String> inputTypes = rawInputTypes is List
        ? <String>{
            for (final Object? item in rawInputTypes)
              if (item is String && aiDefaultInputTypes.contains(item)) item,
          }
        : aiDefaultInputTypes;
    return AiProviderConfig(
      providerId: providerId,
      protocol: AiProtocol.fromWire(json['protocol'] as String?),
      baseUrl: (json['baseUrl'] as String?) ?? '',
      model: (json['model'] as String?) ?? '',
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 131072,
      allowWrites: allowWrites,
      mode: rawMode == null
          ? (allowWrites
                ? AssistantPermissionMode.acceptEdits
                : AssistantPermissionMode.readonly)
          : AssistantPermissionMode.fromWire(rawMode),
      reasoningEffort: _reasoningEffortOf(json['reasoningEffort']),
      reasoningEnabled: json['reasoningEnabled'] != false,
      reasoningLevels: reasoningLevels,
      inputTypes: inputTypes,
      maxTurns: (json['maxTurns'] as num?)?.toInt() ?? 128,
      sendWhileRunning: AssistantSendWhileRunning.fromWire(
        json['sendWhileRunning'] as String?,
      ),
      contextBudget: (json['contextBudget'] as num?)?.toInt() ?? 1000000,
      runtimeMemoryEnabled: json['runtimeMemoryEnabled'] != false,
      workspaceDirectory: (json['workspaceDirectory'] as String?) ?? '',
      skillRoots: <String>[
        for (final Object? item
            in (json['skillRoots'] as List?) ?? const <Object?>[])
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ],
      disabledToolNames: <String>{
        for (final Object? item
            in (json['disabledToolNames'] as List?) ?? const <Object?>[])
          if (item is String) item,
      },
      disabledSkillPaths: <String>{
        for (final Object? item
            in (json['disabledSkillPaths'] as List?) ?? const <Object?>[])
          if (item is String) item,
      },
      dataPermissions: AssistantDataPermissions.fromJson(
        json['dataPermissions'],
      ),
      cacheWarming: AssistantCacheWarming.fromWire(
        json['cacheWarming'] as String? ?? '',
      ),
      codemodeEnabled: json['codemodeEnabled'] == true,
      toolSearchEnabled: json['toolSearchEnabled'] == true,
      piGlobalCompatEnabled: json['piGlobalCompatEnabled'] == true,
      enabledPiGlobalExtensionPaths: <String>{
        for (final Object? item
            in (json['enabledPiGlobalExtensionPaths'] as List?) ??
                const <Object?>[])
          if (item is String && item.trim().isNotEmpty) item.trim(),
      },
    );
  }

  AiProviderConfig copyWith({
    String? providerId,
    AiProtocol? protocol,
    String? baseUrl,
    String? model,
    String? apiKey,
    int? maxTokens,
    bool? allowWrites,
    AssistantPermissionMode? mode,
    String? reasoningEffort,
    bool? reasoningEnabled,
    List<AiReasoningLevel>? reasoningLevels,
    Set<String>? inputTypes,
    int? maxTurns,
    AssistantSendWhileRunning? sendWhileRunning,
    int? contextBudget,
    Set<String>? disabledToolNames,
    Set<String>? disabledSkillPaths,
    bool? runtimeMemoryEnabled,
    String? workspaceDirectory,
    List<String>? skillRoots,
    AssistantDataPermissions? dataPermissions,
    AssistantCacheWarming? cacheWarming,
    bool? codemodeEnabled,
    bool? toolSearchEnabled,
    bool? piGlobalCompatEnabled,
    Set<String>? enabledPiGlobalExtensionPaths,
  }) => AiProviderConfig(
    providerId: providerId ?? this.providerId,
    protocol: protocol ?? this.protocol,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    apiKey: apiKey ?? this.apiKey,
    maxTokens: maxTokens ?? this.maxTokens,
    allowWrites: allowWrites ?? this.allowWrites,
    mode: mode ?? this.mode,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    reasoningEnabled: reasoningEnabled ?? this.reasoningEnabled,
    reasoningLevels: reasoningLevels ?? this.reasoningLevels,
    inputTypes: inputTypes ?? this.inputTypes,
    maxTurns: maxTurns ?? this.maxTurns,
    sendWhileRunning: sendWhileRunning ?? this.sendWhileRunning,
    contextBudget: contextBudget ?? this.contextBudget,
    disabledToolNames: disabledToolNames ?? this.disabledToolNames,
    disabledSkillPaths: disabledSkillPaths ?? this.disabledSkillPaths,
    runtimeMemoryEnabled: runtimeMemoryEnabled ?? this.runtimeMemoryEnabled,
    workspaceDirectory: workspaceDirectory ?? this.workspaceDirectory,
    skillRoots: skillRoots ?? this.skillRoots,
    dataPermissions: dataPermissions ?? this.dataPermissions,
    cacheWarming: cacheWarming ?? this.cacheWarming,
    codemodeEnabled: codemodeEnabled ?? this.codemodeEnabled,
    toolSearchEnabled: toolSearchEnabled ?? this.toolSearchEnabled,
    piGlobalCompatEnabled: piGlobalCompatEnabled ?? this.piGlobalCompatEnabled,
    enabledPiGlobalExtensionPaths:
        enabledPiGlobalExtensionPaths ?? this.enabledPiGlobalExtensionPaths,
  );

  /// 抽出全局 AI 行为设置（不随供应商变化的那部分）。
  AiAssistantSettings toAssistantSettings() => AiAssistantSettings(
    reasoningEffort: reasoningEffort,
    allowWrites: allowWrites,
    mode: mode,
    sendWhileRunning: sendWhileRunning,
    disabledToolNames: disabledToolNames,
    disabledSkillPaths: disabledSkillPaths,
    runtimeMemoryEnabled: runtimeMemoryEnabled,
    workspaceDirectory: workspaceDirectory,
    skillRoots: skillRoots,
    dataPermissions: dataPermissions,
    cacheWarming: cacheWarming,
    codemodeEnabled: codemodeEnabled,
    toolSearchEnabled: toolSearchEnabled,
    piGlobalCompatEnabled: piGlobalCompatEnabled,
    enabledPiGlobalExtensionPaths: enabledPiGlobalExtensionPaths,
  );

  /// 把全局 AI 行为设置合入本配置，得到一份完整可用的运行时配置。
  AiProviderConfig applyAssistantSettings(AiAssistantSettings settings) =>
      copyWith(
        reasoningEffort: settings.reasoningEffort,
        allowWrites: settings.allowWrites,
        mode: settings.mode,
        sendWhileRunning: settings.sendWhileRunning,
        disabledToolNames: settings.disabledToolNames,
        disabledSkillPaths: settings.disabledSkillPaths,
        runtimeMemoryEnabled: settings.runtimeMemoryEnabled,
        workspaceDirectory: settings.workspaceDirectory,
        skillRoots: settings.skillRoots,
        dataPermissions: settings.dataPermissions,
        cacheWarming: settings.cacheWarming,
        codemodeEnabled: settings.codemodeEnabled,
        toolSearchEnabled: settings.toolSearchEnabled,
        piGlobalCompatEnabled: settings.piGlobalCompatEnabled,
        enabledPiGlobalExtensionPaths: settings.enabledPiGlobalExtensionPaths,
      );

  /// 供应商范围内可持久化的 JSON：剔除全部全局设置字段，只留连接与模型参数。
  Map<String, dynamic> toProviderJson() {
    final Map<String, dynamic> json = toJson();
    for (final String key in AiAssistantSettings.wireKeys) {
      json.remove(key);
    }
    return json;
  }
}

/// 全局 AI 行为设置：所有供应商共用一份，与供应商档案分开存储。
///
/// 只有供应商页面上的连接与模型参数（供应商、地址、模型、密钥、上下文窗口、
/// 输入类型、推理档位、运行轮次等）随供应商保存；这里的偏好与授权对所有供应商
/// 与全部会话统一生效。
@immutable
class AiAssistantSettings {
  const AiAssistantSettings({
    this.reasoningEffort = aiDefaultReasoningEffort,
    this.allowWrites = false,
    this.mode = AssistantPermissionMode.readonly,
    this.sendWhileRunning = AssistantSendWhileRunning.queue,
    this.disabledToolNames = const <String>{},
    this.disabledSkillPaths = const <String>{},
    this.runtimeMemoryEnabled = true,
    this.workspaceDirectory = '',
    this.skillRoots = const <String>[],
    this.dataPermissions = AssistantDataPermissions.all,
    this.cacheWarming = AssistantCacheWarming.off,
    this.codemodeEnabled = false,
    this.toolSearchEnabled = false,
    this.piGlobalCompatEnabled = false,
    this.enabledPiGlobalExtensionPaths = const <String>{},
  });

  /// 偏好库 JSON 里属于全局设置的字段名；供应商 JSON 序列化时据此剔除。
  static const Set<String> wireKeys = <String>{
    'reasoningEffort',
    'allowWrites',
    'mode',
    'sendWhileRunning',
    'disabledToolNames',
    'disabledSkillPaths',
    'runtimeMemoryEnabled',
    'workspaceDirectory',
    'skillRoots',
    'dataPermissions',
    'cacheWarming',
    'codemodeEnabled',
    'toolSearchEnabled',
    'piGlobalCompatEnabled',
    'enabledPiGlobalExtensionPaths',
  };

  final String reasoningEffort;
  final bool allowWrites;
  final AssistantPermissionMode mode;
  final AssistantSendWhileRunning sendWhileRunning;
  final Set<String> disabledToolNames;
  final Set<String> disabledSkillPaths;
  final bool runtimeMemoryEnabled;
  final String workspaceDirectory;
  final List<String> skillRoots;
  final AssistantDataPermissions dataPermissions;
  final AssistantCacheWarming cacheWarming;
  final bool codemodeEnabled;
  final bool toolSearchEnabled;
  final bool piGlobalCompatEnabled;
  final Set<String> enabledPiGlobalExtensionPaths;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'reasoningEffort': reasoningEffort,
    'allowWrites': allowWrites,
    'mode': mode.wireName,
    'sendWhileRunning': sendWhileRunning.wireName,
    'disabledToolNames': disabledToolNames.toList(),
    'disabledSkillPaths': disabledSkillPaths.toList(),
    'runtimeMemoryEnabled': runtimeMemoryEnabled,
    'workspaceDirectory': workspaceDirectory,
    'skillRoots': skillRoots,
    'dataPermissions': dataPermissions.toJson(),
    'cacheWarming': cacheWarming.wireName,
    'codemodeEnabled': codemodeEnabled,
    'toolSearchEnabled': toolSearchEnabled,
    'piGlobalCompatEnabled': piGlobalCompatEnabled,
    'enabledPiGlobalExtensionPaths': enabledPiGlobalExtensionPaths.toList(),
  };

  /// 解析缺字段时按默认值处理；JSON 可只含全局字段，也可夹带供应商字段。
  factory AiAssistantSettings.fromJson(Map<String, dynamic> json) =>
      AiProviderConfig.fromJson(json).toAssistantSettings();
}

final RegExp _tokenCountPattern = RegExp(
  r'^([0-9]+(?:\.[0-9]+)?)\s*([kKmM])?$',
);

/// 解析带单位的 token 数量文本。
///
/// 支持纯数字、`K`（×1024）与 `M`（×1,000,000）后缀，可带小数；
/// 允许千分位逗号与首尾空白。非法或非正数返回 null。
int? parseTokenCount(String raw) {
  final String text = raw.replaceAll(',', '').trim();
  if (text.isEmpty) return null;
  final RegExpMatch? match = _tokenCountPattern.firstMatch(text);
  if (match == null) return null;
  final String numberText = match.group(1)!;
  final String? unit = match.group(2)?.toLowerCase();
  final int multiplier = switch (unit) {
    'k' => 1024,
    'm' => 1000000,
    _ => 1,
  };
  if (multiplier == 1) {
    final int? value = int.tryParse(numberText);
    return value != null && value > 0 ? value : null;
  }
  final double? number = double.tryParse(numberText);
  if (number == null) return null;
  final double scaled = number * multiplier;
  if (!scaled.isFinite || scaled <= 0 || scaled > 9000000000000000) return null;
  final int value = scaled.round();
  return value > 0 ? value : null;
}

/// 把 token 数量格式化为紧凑文本：整百万用 `M`，整千用 `K`，其余保留数字。
///
/// 千位按 1024 进位，百万位按 1,000,000 进位，与 [parseTokenCount] 往返一致。
String formatTokenCount(int value) {
  if (value >= 1000000 && value % 1000000 == 0) {
    return '${value ~/ 1000000}M';
  }
  if (value >= 1024 && value % 1024 == 0) {
    return '${value ~/ 1024}K';
  }
  return '$value';
}

AiReasoningLevel _reasoningLevelOf(Map<dynamic, dynamic> raw) {
  final Map<String, dynamic> json = <String, dynamic>{};
  raw.forEach((dynamic key, dynamic value) {
    if (key is String) json[key] = value;
  });
  return AiReasoningLevel.fromJson(json);
}

/// 读取已保存的思考档位：缺字段或空串均视为未选择，用默认档位。
///
/// 输入区只会写入档位表里的具体档位，历史上的空串即为「从未选择」，
/// 与缺字段同义；要关闭推理由档位表里的 off 与推理等级开关表达。
String _reasoningEffortOf(Object? raw) {
  if (raw is! String || raw.trim().isEmpty) return aiDefaultReasoningEffort;
  return raw;
}
