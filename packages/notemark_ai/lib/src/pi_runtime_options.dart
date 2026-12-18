import 'mcp_models.dart';

/// 一个 MCP 服务器的连接配置。
///
/// 传输与鉴权由 Pi 的 MCP 扩展承担。配置包含连接目标与工具调用方式。
/// stdio 服务器给 `command`，HTTP 服务器给 `url`。
class AssistantMcpServerConfig {
  const AssistantMcpServerConfig({
    required this.name,
    this.command = '',
    this.args = const <String>[],
    this.url = '',
    this.env = const <String, String>{},
    this.headers = const <String, String>{},
    this.exposure = AssistantMcpExposure.direct,
    this.enabled = true,
    this.description = '',
    this.displayName = '',
  });

  final String name;
  final String command;
  final List<String> args;
  final String url;
  final Map<String, String> env;
  final Map<String, String> headers;
  final AssistantMcpExposure exposure;
  final bool enabled;
  final String description;

  /// 宿主显示名仅用于关联模型看到的服务标识，不覆盖 Pi 读取的服务说明。
  final String displayName;

  bool get isStdio => command.trim().isNotEmpty;

  /// 是否具备连接目标：两者都没有的条目不应下发给 Pi。
  bool get hasTarget => isStdio || url.trim().isNotEmpty;

  /// 会话提示词和 Worker 使用同一份可用服务清单。
  bool get isActive =>
      enabled && hasTarget && exposure != AssistantMcpExposure.hidden;

  /// 下发给 worker 的服务器条目。
  Map<String, dynamic>? toPayload() {
    if (!isActive) return null;
    final Map<String, dynamic> config = <String, dynamic>{
      'exposure': exposure.wireName,
      if (description.trim().isNotEmpty) 'description': description.trim(),
    };
    if (isStdio) {
      config['command'] = command.trim();
      if (args.isNotEmpty) config['args'] = args;
      if (env.isNotEmpty) config['env'] = env;
    } else {
      config['url'] = url.trim();
      if (headers.isNotEmpty) config['headers'] = headers;
    }
    return <String, dynamic>{'name': name, 'config': config};
  }

  @override
  bool operator ==(Object other) =>
      other is AssistantMcpServerConfig &&
      other.name == name &&
      other.command == command &&
      other.url == url &&
      other.exposure == exposure &&
      other.enabled == enabled &&
      other.description == description &&
      other.displayName == displayName &&
      _listEquals(other.args, args) &&
      _mapEquals(other.env, env) &&
      _mapEquals(other.headers, headers);

  @override
  int get hashCode => Object.hash(
    name,
    command,
    url,
    exposure,
    enabled,
    description,
    displayName,
    Object.hashAll(args),
  );
}

/// 缓存预热模式。
enum AssistantCacheWarming {
  off('off', '关闭'),
  streaming('streaming', '流式期间'),
  idle('idle', '空闲期间');

  const AssistantCacheWarming(this.wireName, this.label);

  final String wireName;
  final String label;

  static AssistantCacheWarming fromWire(String? value) => switch (value) {
    'streaming' => AssistantCacheWarming.streaming,
    'idle' => AssistantCacheWarming.idle,
    _ => AssistantCacheWarming.off,
  };
}

/// 会话级运行设置：随每次运行下发给 worker 的 Pi 扩展与缓存配置。
class AssistantPiRuntimeOptions {
  const AssistantPiRuntimeOptions({
    this.mcpServers = const <AssistantMcpServerConfig>[],
    this.codemodeEnabled = false,
    this.codemodeMode = '',
    this.codemodeInlineBudget,
    this.toolSearchEnabled = false,
    this.cacheWarming = AssistantCacheWarming.off,
    this.extensionFiles = const <String>[],
  });

  final List<AssistantMcpServerConfig> mcpServers;

  /// 是否加载 codemode 扩展（Pi 侧注册为未启用，需宿主显式启用）。
  final bool codemodeEnabled;

  /// codemode 模式：`on` 允许脚本与直接调用并存，`only` 只允许脚本调用。
  final String codemodeMode;
  final int? codemodeInlineBudget;
  final bool toolSearchEnabled;
  final AssistantCacheWarming cacheWarming;

  /// 已授权加载的 Pi 全局扩展文件绝对路径。
  ///
  /// 这些文件由 Pi 在会话创建时加载并执行，因此只包含用户逐项授权的路径；
  /// 空清单表示不加载任何全局扩展。
  final List<String> extensionFiles;

  /// 模型可使用的 MCP 服务。
  List<AssistantMcpServerConfig> get activeMcpServers =>
      <AssistantMcpServerConfig>[
        for (final server in mcpServers)
          if (server.isActive) server,
      ];

  /// 下发给 `start` / `compact` 帧的载荷片段。
  Map<String, dynamic> toPayload() {
    final List<Map<String, dynamic>> servers = <Map<String, dynamic>>[
      for (final AssistantMcpServerConfig server in activeMcpServers)
        if (server.toPayload() case final Map<String, dynamic> item) item,
    ];
    return <String, dynamic>{
      if (servers.isNotEmpty) 'mcp': <String, dynamic>{'servers': servers},
      if (codemodeEnabled)
        'codemode': <String, dynamic>{
          'enabled': true,
          if (codemodeMode.isNotEmpty) 'mode': codemodeMode,
          if (codemodeInlineBudget != null)
            'inlineBudget': codemodeInlineBudget,
        },
      if (toolSearchEnabled) 'toolSearch': true,
      'cacheWarming': cacheWarming.wireName,
      if (extensionFiles.isNotEmpty) 'extensionFiles': extensionFiles,
    };
  }

  AssistantPiRuntimeOptions copyWith({
    List<AssistantMcpServerConfig>? mcpServers,
    bool? codemodeEnabled,
    String? codemodeMode,
    int? codemodeInlineBudget,
    bool? toolSearchEnabled,
    AssistantCacheWarming? cacheWarming,
    List<String>? extensionFiles,
  }) => AssistantPiRuntimeOptions(
    mcpServers: mcpServers ?? this.mcpServers,
    codemodeEnabled: codemodeEnabled ?? this.codemodeEnabled,
    codemodeMode: codemodeMode ?? this.codemodeMode,
    codemodeInlineBudget: codemodeInlineBudget ?? this.codemodeInlineBudget,
    toolSearchEnabled: toolSearchEnabled ?? this.toolSearchEnabled,
    cacheWarming: cacheWarming ?? this.cacheWarming,
    extensionFiles: extensionFiles ?? this.extensionFiles,
  );

  @override
  bool operator ==(Object other) =>
      other is AssistantPiRuntimeOptions &&
      other.codemodeEnabled == codemodeEnabled &&
      other.codemodeMode == codemodeMode &&
      other.codemodeInlineBudget == codemodeInlineBudget &&
      other.toolSearchEnabled == toolSearchEnabled &&
      other.cacheWarming == cacheWarming &&
      _listEquals(other.extensionFiles, extensionFiles) &&
      _listEquals(other.mcpServers, mcpServers);

  @override
  int get hashCode => Object.hash(
    codemodeEnabled,
    codemodeMode,
    codemodeInlineBudget,
    toolSearchEnabled,
    cacheWarming,
    Object.hashAll(mcpServers),
    Object.hashAll(extensionFiles),
  );
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var index = 0; index < a.length; index++) {
    if (a[index] != b[index]) return false;
  }
  return true;
}

bool _mapEquals(Map<String, String> a, Map<String, String> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final MapEntry<String, String> entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}
