/// MCP 连接方式。
enum AssistantMcpTransportKind {
  stdio('stdio'),
  http('http');

  const AssistantMcpTransportKind(this.wireName);

  final String wireName;

  static AssistantMcpTransportKind fromWire(String? value) {
    for (final AssistantMcpTransportKind kind in values) {
      if (kind.wireName == value) {
        return kind;
      }
    }
    return AssistantMcpTransportKind.stdio;
  }
}

/// Pi 的 `exposure` 指定工具调用方式，也可将工具隐藏。
/// 连接方式由 [AssistantMcpTransportKind] 决定。
enum AssistantMcpExposure {
  /// 连接后直接在模型请求中声明工具。
  direct('direct', '直接调用'),

  /// 模型用 `tool_search` 检索，命中的工具进入下一次请求。
  deferred('deferred', '检索后调用'),

  /// 模型在 `codemode` 脚本中查找和调用工具。
  codemode('codemode', '脚本调用'),

  /// Pi 全局配置可隐藏服务工具，设置页只展示此状态。
  hidden('hidden', '已隐藏');

  const AssistantMcpExposure(this.wireName, this.label);

  static const callModes = [direct, deferred, codemode];

  final String wireName;
  final String label;

  static AssistantMcpExposure fromWire(String? value) {
    for (final AssistantMcpExposure exposure in values) {
      if (exposure.wireName == value) {
        return exposure;
      }
    }
    return AssistantMcpExposure.direct;
  }
}

/// MCP 服务配置的来源。
///
/// 决定设置页里能否编辑，以及同名冲突时的胜负：应用内自建优先，
/// Pi 全局条目被覆盖时在设置页明确标出。
enum AssistantMcpServerOrigin {
  /// 在本应用的 MCP 设置里添加，存在应用自己的存储里。
  app('app', '本应用'),

  /// 从 Pi 全局 `~/.pi/agent/mcp.json` 读出，只读展示。
  piGlobal('pi-global', 'Pi 全局');

  const AssistantMcpServerOrigin(this.wireName, this.label);

  final String wireName;
  final String label;

  static AssistantMcpServerOrigin fromWire(String? value) =>
      value == piGlobal.wireName ? piGlobal : app;
}

/// MCP 服务配置。
class AssistantMcpServer {
  const AssistantMcpServer({
    required this.id,
    required this.name,
    required this.transport,
    this.command = '',
    this.arguments = const <String>[],
    this.baseUrl = '',
    this.headers = const <String, String>{},
    this.environment = const <String, String>{},
    this.fullAccess = false,
    this.exposure = AssistantMcpExposure.direct,
    this.origin = AssistantMcpServerOrigin.app,
  });

  final String id;
  final String name;
  final AssistantMcpTransportKind transport;
  final String command;
  final List<String> arguments;
  final String baseUrl;
  final Map<String, String> headers;

  /// stdio 服务进程的环境变量；与父进程环境合并后传给子进程。
  ///
  /// 只有 stdio 传输使用该字段：HTTP 服务不启动进程。
  final Map<String, String> environment;

  /// 经过明确确认的服务完整访问授权。
  ///
  /// 服务级开关是唯一的授权口径：未授权的服务不下发，也不由宿主直连。
  final bool fullAccess;

  /// 该服务的工具调用方式，默认为直接调用。
  final AssistantMcpExposure exposure;

  /// 服务已启用且允许向模型提供工具。连接成功后工具才可调用。
  bool get enabledForModel =>
      fullAccess && exposure != AssistantMcpExposure.hidden;

  /// 这条配置来自哪里。
  ///
  /// `piGlobal` 条目只从 Pi 全局 `mcp.json` 读出，不能在本应用内编辑或删除：
  /// 它的真实来源是那个文件，改了也会被下一次读取覆盖。
  final AssistantMcpServerOrigin origin;

  /// 是否可以在本应用内编辑；Pi 全局条目与来源文件共写，不在应用内改。
  bool get editable => origin == AssistantMcpServerOrigin.app;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'transport': transport.wireName,
    'command': command,
    'arguments': arguments,
    'baseUrl': baseUrl,
    'headers': headers,
    'env': environment,
    'fullAccess': fullAccess,
    'exposure': exposure.wireName,
    'origin': origin.wireName,
  };

  factory AssistantMcpServer.fromJson(
    Map<String, dynamic> json,
  ) => AssistantMcpServer(
    id: (json['id'] as String?) ?? '',
    name: (json['name'] as String?) ?? '',
    transport: AssistantMcpTransportKind.fromWire(json['transport'] as String?),
    command: (json['command'] as String?) ?? '',
    arguments: <String>[
      for (final Object? item
          in (json['arguments'] as List<dynamic>?) ?? <dynamic>[])
        if (item is String) item,
    ],
    baseUrl: (json['baseUrl'] as String?) ?? '',
    headers: <String, String>{
      for (final MapEntry<String, dynamic> entry
          in ((json['headers'] as Map<String, dynamic>?) ?? <String, dynamic>{})
              .entries)
        if (entry.value is String) entry.key: entry.value as String,
    },
    environment: <String, String>{
      for (final MapEntry<String, dynamic> entry
          in ((json['env'] as Map<String, dynamic>?) ?? <String, dynamic>{})
              .entries)
        if (entry.value is String) entry.key: entry.value as String,
    },
    fullAccess: json['fullAccess'] == true,
    exposure: AssistantMcpExposure.fromWire(json['exposure'] as String?),
    origin: AssistantMcpServerOrigin.fromWire(json['origin'] as String?),
  );

  AssistantMcpServer copyWith({
    String? name,
    String? command,
    List<String>? arguments,
    String? baseUrl,
    Map<String, String>? headers,
    Map<String, String>? environment,
    bool? fullAccess,
    AssistantMcpExposure? exposure,
    AssistantMcpServerOrigin? origin,
  }) => AssistantMcpServer(
    id: id,
    name: name ?? this.name,
    transport: transport,
    command: command ?? this.command,
    arguments: arguments ?? this.arguments,
    baseUrl: baseUrl ?? this.baseUrl,
    headers: headers ?? this.headers,
    environment: environment ?? this.environment,
    fullAccess: fullAccess ?? this.fullAccess,
    exposure: exposure ?? this.exposure,
    origin: origin ?? this.origin,
  );
}

/// MCP 工具定义。
class AssistantMcpTool {
  const AssistantMcpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
}

/// MCP 服务信息与协商后的协议版本。
class AssistantMcpServerInfo {
  const AssistantMcpServerInfo({
    required this.name,
    required this.version,
    required this.protocolVersion,
    this.instructions = '',
  });

  final String name;
  final String version;
  final String protocolVersion;

  /// 服务在 initialize 时给出的使用说明；为空表示服务没有提供。
  final String instructions;
}

/// MCP 目录条目类别。
enum AssistantMcpEntryKind { tool, resource, resourceTemplate, prompt }

/// 提示词模板的具名参数。
class AssistantMcpPromptArgument {
  const AssistantMcpPromptArgument({
    required this.name,
    this.description = '',
    this.required = false,
  });

  final String name;
  final String description;
  final bool required;
}

/// MCP 工具、资源或提示词的目录描述。
class AssistantMcpCatalogEntry {
  const AssistantMcpCatalogEntry({
    required this.kind,
    required this.name,
    this.title = '',
    this.description = '',
    this.uri = '',
    this.mimeType = '',
    this.inputSchema = const <String, dynamic>{},
    this.arguments = const <AssistantMcpPromptArgument>[],
  });

  final AssistantMcpEntryKind kind;
  final String name;
  final String title;
  final String description;

  /// 资源的 URI，或资源模板的 URI 模板。
  final String uri;
  final String mimeType;
  final Map<String, dynamic> inputSchema;
  final List<AssistantMcpPromptArgument> arguments;

  String get label => title.isEmpty ? name : title;
}

/// 服务能力对应的完整目录。
class AssistantMcpCatalog {
  const AssistantMcpCatalog({required this.entries});

  final List<AssistantMcpCatalogEntry> entries;

  List<AssistantMcpCatalogEntry> ofKind(AssistantMcpEntryKind kind) =>
      entries.where((entry) => entry.kind == kind).toList(growable: false);
}

/// 资源或提示词的预览内容；保留协议内容类型与消息角色。
class AssistantMcpPreview {
  const AssistantMcpPreview({this.description = '', required this.contents});

  final String description;
  final List<Map<String, dynamic>> contents;
}
