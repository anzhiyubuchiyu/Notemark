import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'gateway.dart';
import 'mcp_models.dart';

class _McpRpcException extends AssistantChatException {
  const _McpRpcException(this.code) : super('MCP 连接失败，请检查程序、地址与凭据');
  final int code;
}

Map<String, dynamic> _rpcResult(Map<String, dynamic> response) {
  final Object? error = response['error'];
  if (error != null) {
    throw _McpRpcException(
      error is Map && error['code'] is int ? error['code'] as int : -32603,
    );
  }
  final Object? result = response['result'];
  return result is Map<String, dynamic> ? result : <String, dynamic>{};
}

/// stdio 按行发送 JSON，并能接收按行或 Content-Length 编码的数据。
class AssistantMcpFrameCodec {
  AssistantMcpFrameCodec();
  final List<int> _buffer = <int>[];

  void add(List<int> chunk) => _buffer.addAll(chunk);

  List<String> drain() {
    final List<String> frames = <String>[];
    while (_buffer.isNotEmpty) {
      if (_buffer.first == 67 || _buffer.first == 99) {
        final int headerEnd = _indexOf(_buffer, const <int>[13, 10, 13, 10]);
        if (headerEnd < 0) break;
        final String header = latin1.decode(_buffer.sublist(0, headerEnd));
        final RegExpMatch? match = RegExp(
          r'Content-Length:\s*(\d+)',
          caseSensitive: false,
        ).firstMatch(header);
        if (match == null) throw const FormatException('MCP 帧头无效');
        final int length = int.parse(match.group(1)!);
        final int start = headerEnd + 4;
        if (_buffer.length < start + length) break;
        frames.add(utf8.decode(_buffer.sublist(start, start + length)));
        _buffer.removeRange(0, start + length);
      } else {
        final int end = _buffer.indexOf(10);
        if (end < 0) break;
        final String line = utf8.decode(_buffer.sublist(0, end)).trim();
        _buffer.removeRange(0, end + 1);
        if (line.isNotEmpty) frames.add(line);
      }
    }
    return frames;
  }

  static List<int> encode(String json, {bool contentLength = false}) {
    final List<int> body = utf8.encode(json);
    return contentLength
        ? <int>[
            ...latin1.encode('Content-Length: ${body.length}\r\n\r\n'),
            ...body,
          ]
        : <int>[...body, 10];
  }

  static int _indexOf(List<int> data, List<int> pattern) {
    for (int i = 0; i <= data.length - pattern.length; i++) {
      bool matched = true;
      for (int j = 0; j < pattern.length; j++) {
        if (data[i + j] != pattern[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    return -1;
  }
}

abstract interface class AssistantMcpTransport {
  Future<void> connect();
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  );
  Future<void> notify(String method, Map<String, dynamic> params);
  Future<void> close();
}

/// 处理服务器的表单参数，并返回 MCP 的 `action` 与可选 `content`。
typedef AssistantMcpElicitationHandler =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> params);

/// 在 Windows 上把命令名解析成可执行文件的绝对路径；解析不到时返回原命令。
///
/// [environment] 覆盖父进程的同名变量，`PATH` 与 `PATHEXT` 从合并结果里取。
/// 搜索顺序与 Windows 一致（每个目录里先按 `PATHEXT` 逐个扩展名找），
/// 但**无扩展名候选排在所有扩展名之后**：Node 的安装目录同时提供 `npx`
/// （sh 脚本）与 `npx.cmd`，先命中无扩展名的脚本会让 Process.start 直接报
/// 「不是有效的 Win32 应用程序」。
String resolveWindowsExecutable(
  String command,
  Map<String, String> environment,
) {
  final List<String> directories = <String>[
    '',
    ...((environment['PATH'] ?? environment['Path'] ?? '').split(';')),
  ];
  final List<String> extensions = <String>[
    ...(environment['PATHEXT'] ?? '.COM;.EXE;.BAT;.CMD').split(';'),
    '',
  ];
  for (final String directory in directories) {
    final String prefix = directory.isEmpty
        ? ''
        : '${directory.replaceAll('"', '')}${Platform.pathSeparator}';
    for (final String extension in extensions) {
      final File file = File('$prefix$command$extension');
      if (file.existsSync()) return file.absolute.path;
    }
  }
  return command;
}

/// stdio 传输与 Windows PATH 可执行文件解析。
class AssistantMcpStdioTransport implements AssistantMcpTransport {
  AssistantMcpStdioTransport({
    required this.command,
    this.workingDirectory,
    this.arguments = const <String>[],
    this.environment,
    this.timeout = const Duration(seconds: 30),
    this.onElicitation,
  });

  final String command;
  final String? workingDirectory;
  final List<String> arguments;
  final Map<String, String>? environment;
  final Duration timeout;

  /// 表单由宿主呈现。回调需要在发起工具调用的超时期限内完成。
  final AssistantMcpElicitationHandler? onElicitation;
  Process? _process;
  bool _closed = false;
  StreamSubscription<List<int>>? _stdoutSubscription;
  StreamSubscription<List<int>>? _stderrSubscription;
  final AssistantMcpFrameCodec _codec = AssistantMcpFrameCodec();
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  final Set<int> _pendingToolCalls = <int>{};
  int _nextId = 1;

  String _executable() {
    if (!Platform.isWindows) return command;
    return resolveWindowsExecutable(command, <String, String>{
      ...Platform.environment,
      ...?environment,
    });
  }

  @override
  Future<void> connect() async {
    if (_process != null || _closed) {
      throw const AssistantChatException('MCP 连接已启动或关闭');
    }
    final String executable = _executable();
    final Process process;
    try {
      process = await Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell:
            Platform.isWindows &&
            (executable.toLowerCase().endsWith('.cmd') ||
                executable.toLowerCase().endsWith('.bat')),
      );
    } on ProcessException {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    }
    _process = process;
    _stdoutSubscription = process.stdout.listen(
      (List<int> chunk) {
        try {
          _codec.add(chunk);
          for (final String frame in _codec.drain()) {
            _dispatch(frame);
          }
        } on FormatException {
          _failAll(const AssistantChatException('MCP 预览结果格式无效'));
        }
      },
      onError: (Object error) {
        _failAll(const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据'));
      },
    );
    _stderrSubscription = process.stderr.listen((List<int> chunk) {});
    unawaited(
      process.exitCode.then((int code) {
        _failAll(const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据'));
      }),
    );
  }

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    final Process? process = _process;
    if (process == null || _closed) {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    }
    final int id = _nextId++;
    final Completer<Map<String, dynamic>> completer =
        Completer<Map<String, dynamic>>();
    process.stdin.add(
      AssistantMcpFrameCodec.encode(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        }),
      ),
    );
    _pending[id] = completer;
    if (onElicitation != null && method == 'tools/call') {
      _pendingToolCalls.add(id);
    }
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        _pendingToolCalls.remove(id);
        throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
      },
    );
  }

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {
    final Process? process = _process;
    if (process == null || _closed) {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    }
    process.stdin.add(
      AssistantMcpFrameCodec.encode(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'method': method,
          'params': params,
        }),
      ),
    );
  }

  void _dispatch(String frame) {
    final Object? decoded = jsonDecode(frame);
    if (decoded is! Map<String, dynamic>) return;
    final Object? id = decoded['id'];
    if (decoded.containsKey('method')) {
      if (decoded['jsonrpc'] == '2.0' &&
          decoded['method'] == 'elicitation/create' &&
          (id is int || id is String)) {
        unawaited(_handleElicitation(id!, decoded['params']));
      }
      return;
    }
    if (id is! int) return;
    _pendingToolCalls.remove(id);
    final Completer<Map<String, dynamic>>? completer = _pending.remove(id);
    if (completer == null) return;
    try {
      completer.complete(_rpcResult(decoded));
    } on AssistantChatException catch (error) {
      completer.completeError(error);
    }
  }

  Future<void> _handleElicitation(Object id, Object? params) async {
    final Process? process = _process;
    if (process == null || _closed) return;
    void reply(Map<String, dynamic> body) {
      process.stdin.add(
        AssistantMcpFrameCodec.encode(
          jsonEncode(<String, dynamic>{'jsonrpc': '2.0', 'id': id, ...body}),
        ),
      );
    }

    void error(int code, String message) => reply(<String, dynamic>{
      'error': <String, dynamic>{'code': code, 'message': message},
    });

    // 在同一会话中，服务器使用独立的 JSON-RPC 请求 ID。表单没有父请求 ID，
    // 只有唯一待完成的工具调用可作为关联上下文。
    final int? toolCallId = _pendingToolCalls.singleOrNull;
    final AssistantMcpElicitationHandler? handler = onElicitation;
    try {
      if (handler == null || toolCallId == null) {
        error(-32601, 'Elicitation is not available');
        return;
      }
      if (params is! Map<String, dynamic> ||
          (params.containsKey('mode') && params['mode'] != 'form') ||
          params['message'] is! String ||
          params['requestedSchema'] is! Map<String, dynamic>) {
        error(-32602, 'Invalid or unsupported elicitation form');
        return;
      }
      final Map<String, dynamic> schema =
          params['requestedSchema'] as Map<String, dynamic>;
      if (schema['type'] != 'object' || schema['properties'] is! Map) {
        error(-32602, 'Invalid or unsupported elicitation form');
        return;
      }
      final Map<String, dynamic> result = await handler(params);
      if (_closed || !_pendingToolCalls.contains(toolCallId)) return;
      final Object? action = result['action'];
      final Object? content = result['content'];
      if ((action != 'accept' && action != 'decline' && action != 'cancel') ||
          (action == 'accept' &&
              content != null &&
              content is! Map<String, dynamic>)) {
        error(-32603, 'Invalid elicitation response');
        return;
      }
      reply(<String, dynamic>{
        'result': <String, dynamic>{
          'action': action,
          if (action == 'accept' && content != null) 'content': content,
        },
      });
    } catch (_) {
      if (!_closed && _pendingToolCalls.contains(toolCallId)) {
        try {
          error(-32603, 'Elicitation failed');
        } on StateError {
          // stdin 已关闭，无法回复。
        }
      }
    }
  }

  void _failAll(Object error) {
    for (final Completer<Map<String, dynamic>> completer in _pending.values) {
      if (!completer.isCompleted) completer.completeError(error);
    }
    _pending.clear();
    _pendingToolCalls.clear();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _stdoutSubscription?.cancel();
    await _stderrSubscription?.cancel();
    _failAll(const AssistantChatException('MCP 连接已启动或关闭'));
    final Process? process = _process;
    _process = null;
    if (process != null) {
      if (Platform.isWindows) {
        await Process.run('taskkill', <String>[
          '/PID',
          '${process.pid}',
          '/T',
          '/F',
        ]);
      } else {
        process.kill();
      }
    }
  }
}

/// Streamable HTTP：会话标识、协商版本、JSON 或 SSE 响应。
class AssistantMcpHttpTransport implements AssistantMcpTransport {
  AssistantMcpHttpTransport({
    required this.baseUrl,
    this.headers = const <String, String>{},
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  final String baseUrl;
  final Map<String, String> headers;
  final Duration timeout;
  final http.Client _client;
  int _nextId = 1;
  String? _sessionId;
  String? _protocolVersion;

  @override
  Future<void> connect() async {}

  @override
  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) async {
    final Map<String, dynamic> response = await _post(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': _nextId++,
      'method': method,
      'params': params,
    });
    final Map<String, dynamic> result = _rpcResult(response);
    if (method == 'initialize' && result['protocolVersion'] is String) {
      _protocolVersion = result['protocolVersion'] as String;
    }
    return result;
  }

  @override
  Future<void> notify(String method, Map<String, dynamic> params) async {
    await _post(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
  }

  Future<Map<String, dynamic>> _post(Map<String, dynamic> payload) async {
    final Uri? uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasScheme) {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    }
    try {
      final http.Request request = http.Request('POST', uri)
        ..headers.addAll(<String, String>{
          ...headers,
          'Content-Type': 'application/json',
          'Accept': 'application/json, text/event-stream',
          'Mcp-Session-Id': ?_sessionId,
          'MCP-Protocol-Version': ?_protocolVersion,
        })
        ..body = jsonEncode(payload);
      final http.StreamedResponse response = await _client
          .send(request)
          .timeout(timeout);
      final String? session = response.headers['mcp-session-id'];
      if (session != null && session.isNotEmpty) _sessionId = session;
      final bool notification = !payload.containsKey('id');
      if (notification &&
          (response.statusCode == 202 || response.statusCode == 204)) {
        await response.stream.drain<void>().timeout(timeout);
        return <String, dynamic>{};
      }
      if (response.statusCode != 200) {
        throw AssistantChatException(
          _httpFailure(response.statusCode, await _errorDetail(response.stream)),
        );
      }
      if ((response.headers['content-type'] ?? '').contains(
        'text/event-stream',
      )) {
        return await _readSse(response.stream, payload['id']);
      }
      final String body = await response.stream.bytesToString().timeout(
        timeout,
      );
      if (notification && body.trim().isEmpty) return <String, dynamic>{};
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map<String, dynamic>) {
        throw const AssistantChatException('MCP 预览结果格式无效');
      }
      return decoded;
    } on TimeoutException {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    } on http.ClientException {
      throw const AssistantChatException('MCP 连接失败，请检查程序、地址与凭据');
    } on FormatException {
      throw const AssistantChatException('MCP 预览结果格式无效');
    }
  }

  /// 失败响应的可读摘要：只取前若干字符，空白折成单个空格。
  ///
  /// 服务器回的是诊断文本（如「missing required Authorization header」），
  /// 不是业务数据；超长或二进制内容直接读不到也不再追求完整。
  Future<String> _errorDetail(Stream<List<int>> stream) async {
    final StringBuffer buffer = StringBuffer();
    try {
      await for (final List<int> chunk in stream.timeout(timeout)) {
        buffer.write(utf8.decode(chunk, allowMalformed: true));
        if (buffer.length >= 600) break;
      }
    } on TimeoutException {
      // 读不到正文不影响给出状态码结论。
    } on http.ClientException {
      // 同上。
    }
    final String text = buffer.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }

  /// 把 HTTP 状态映射成可直接处置的中文提示，并附服务器原文。
  static String _httpFailure(int status, String detail) {
    final String hint = detail.isEmpty ? '' : '（$detail）';
    return switch (status) {
      401 =>
        'MCP 服务要求鉴权（401）$hint：请在 HTTP 请求头里填写 '
            'Authorization: Bearer <令牌>',
      403 => 'MCP 服务拒绝访问（403）$hint：请确认令牌是否具备该服务需要的权限范围',
      404 =>
        'MCP 服务地址不存在（404）$hint：请检查地址是否完整，'
            '部分服务要求以 /mcp/ 结尾',
      405 => 'MCP 服务不接受该方法（405）$hint：请检查地址指向的是否为 MCP 端点',
      _ => 'MCP 连接失败（HTTP $status）$hint',
    };
  }

  Future<Map<String, dynamic>> _readSse(
    Stream<List<int>> bytes,
    Object? id,
  ) async {
    final List<String> data = <String>[];
    Map<String, dynamic>? decodeEvent() {
      if (data.isEmpty) return null;
      final String text = data.join('\n');
      data.clear();
      final Object? value = jsonDecode(text);
      return value is Map<String, dynamic> && value['id'] == id ? value : null;
    }

    await for (final String line
        in bytes
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .timeout(timeout)) {
      if (line.isEmpty) {
        final Map<String, dynamic>? event = decodeEvent();
        if (event != null) return event;
      } else if (line.startsWith('data:')) {
        data.add(line.substring(5).trimLeft());
      }
    }
    final Map<String, dynamic>? event = decodeEvent();
    if (event != null) return event;
    throw const AssistantChatException('MCP 预览结果格式无效');
  }

  @override
  Future<void> close() async => _client.close();
}

/// MCP 客户端：能力协商、分页目录、资源与提示词预览及工具授权。
class AssistantMcpClient {
  AssistantMcpClient({
    required this.transport,
    this._fullAccess = false,
    this.supportedProtocolVersions = const <String>[
      '2025-06-18',
      '2025-03-26',
      '2024-11-05',
    ],
  });

  static const String fullAccessAcknowledgement = 'ACK MCP 完整访问';
  final AssistantMcpTransport transport;
  final List<String> supportedProtocolVersions;
  final Set<String> authorizedTools = <String>{};
  bool _fullAccess;
  bool get fullAccess => _fullAccess;
  AssistantMcpServerInfo? serverInfo;
  Map<String, dynamic> capabilities = <String, dynamic>{};

  Future<AssistantMcpServerInfo> initialize() async {
    await transport.connect();
    final AssistantMcpTransport connection = transport;
    final Map<String, dynamic> clientCapabilities = <String, dynamic>{
      if (connection is AssistantMcpStdioTransport &&
          connection.onElicitation != null)
        'elicitation': <String, dynamic>{'form': <String, dynamic>{}},
    };
    final Map<String, dynamic> result = await transport.request(
      'initialize',
      <String, dynamic>{
        'protocolVersion': supportedProtocolVersions.first,
        'capabilities': clientCapabilities,
        'clientInfo': <String, dynamic>{'name': 'Notemark', 'version': '1.0.0'},
      },
    );
    final String version = (result['protocolVersion'] as String?) ?? '';
    if (!supportedProtocolVersions.contains(version)) {
      throw const AssistantChatException('服务器协商了不支持的 MCP 协议版本');
    }
    final Object? rawCapabilities = result['capabilities'];
    if (rawCapabilities != null && rawCapabilities is! Map<String, dynamic>) {
      throw const AssistantChatException('MCP 能力声明格式无效');
    }
    capabilities = rawCapabilities is Map<String, dynamic>
        ? Map<String, dynamic>.from(rawCapabilities)
        : <String, dynamic>{};
    for (final String key in <String>['tools', 'resources', 'prompts']) {
      if (capabilities.containsKey(key) && capabilities[key] is! Map) {
        throw const AssistantChatException('MCP 能力声明格式无效');
      }
    }
    final Map<String, dynamic> info =
        (result['serverInfo'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final Object? rawInstructions = result['instructions'];
    if (rawInstructions != null && rawInstructions is! String) {
      throw const AssistantChatException('MCP 服务说明格式无效');
    }
    serverInfo = AssistantMcpServerInfo(
      name: (info['name'] as String?) ?? '',
      version: (info['version'] as String?) ?? '',
      protocolVersion: version,
      instructions: (rawInstructions as String?)?.trim() ?? '',
    );
    await transport.notify('notifications/initialized', <String, dynamic>{});
    return serverInfo!;
  }

  Future<List<Map<String, dynamic>>> _list(
    String method,
    String key, {
    bool optional = false,
  }) async {
    final List<Map<String, dynamic>> entries = <Map<String, dynamic>>[];
    final Set<String> cursors = <String>{};
    String? cursor;
    do {
      final Map<String, dynamic> result;
      try {
        result = await transport.request(method, <String, dynamic>{
          'cursor': ?cursor,
        });
      } on _McpRpcException catch (error) {
        if (optional && error.code == -32601) return entries;
        rethrow;
      }
      final Object? values = result[key];
      if (values is! List<dynamic>) {
        throw AssistantChatException(
          key == 'tools' ? 'MCP 工具清单格式无效' : 'MCP 清单条目格式无效',
        );
      }
      for (final Object? item in values) {
        if (item is! Map<String, dynamic>) {
          throw AssistantChatException(
            key == 'tools' ? 'MCP 工具定义格式无效' : 'MCP 清单条目格式无效',
          );
        }
        entries.add(item);
      }
      final Object? next = result['nextCursor'];
      if (next != null && next is! String) {
        throw const AssistantChatException('MCP 清单条目格式无效');
      }
      cursor = next is String && next.isNotEmpty ? next : null;
      if (cursor != null && !cursors.add(cursor)) {
        throw const AssistantChatException('MCP 清单条目格式无效');
      }
    } while (cursor != null);
    return entries;
  }

  Future<List<AssistantMcpTool>> listTools() async {
    final List<AssistantMcpTool> tools = <AssistantMcpTool>[];
    for (final Map<String, dynamic> item in await _list(
      'tools/list',
      'tools',
    )) {
      final Object? name = item['name'];
      if (name is! String || name.isEmpty) {
        throw const AssistantChatException('MCP 工具定义格式无效');
      }
      tools.add(
        AssistantMcpTool(
          name: name,
          description: (item['description'] as String?) ?? '',
          inputSchema: item['inputSchema'] is Map<String, dynamic>
              ? item['inputSchema'] as Map<String, dynamic>
              : <String, dynamic>{},
        ),
      );
    }
    return tools;
  }

  Future<List<AssistantMcpCatalogEntry>> listResources() => _catalogList(
    'resources/list',
    'resources',
    AssistantMcpEntryKind.resource,
  );

  Future<List<AssistantMcpCatalogEntry>> listResourceTemplates() =>
      _catalogList(
        'resources/templates/list',
        'resourceTemplates',
        AssistantMcpEntryKind.resourceTemplate,
        optional: true,
      );

  Future<List<AssistantMcpCatalogEntry>> listPrompts() =>
      _catalogList('prompts/list', 'prompts', AssistantMcpEntryKind.prompt);

  Future<List<AssistantMcpCatalogEntry>> _catalogList(
    String method,
    String key,
    AssistantMcpEntryKind kind, {
    bool optional = false,
  }) async {
    final List<AssistantMcpCatalogEntry> entries = <AssistantMcpCatalogEntry>[];
    for (final Map<String, dynamic> item in await _list(
      method,
      key,
      optional: optional,
    )) {
      final Object? name = item['name'];
      final bool template = kind == AssistantMcpEntryKind.resourceTemplate;
      final Object? uri = item[template ? 'uriTemplate' : 'uri'];
      if (name is! String ||
          name.isEmpty ||
          (kind != AssistantMcpEntryKind.prompt &&
              (uri is! String || uri.isEmpty))) {
        throw const AssistantChatException('MCP 清单条目格式无效');
      }
      final List<AssistantMcpPromptArgument> arguments =
          <AssistantMcpPromptArgument>[];
      if (item['arguments'] != null && item['arguments'] is! List) {
        throw const AssistantChatException('MCP 清单条目格式无效');
      }
      for (final Object? raw in (item['arguments'] as List?) ?? <Object?>[]) {
        if (raw is! Map<String, dynamic> ||
            raw['name'] is! String ||
            (raw['name'] as String).isEmpty) {
          throw const AssistantChatException('MCP 清单条目格式无效');
        }
        arguments.add(
          AssistantMcpPromptArgument(
            name: raw['name'] as String,
            description: (raw['description'] as String?) ?? '',
            required: raw['required'] == true,
          ),
        );
      }
      entries.add(
        AssistantMcpCatalogEntry(
          kind: kind,
          name: name,
          title: (item['title'] as String?) ?? '',
          description: (item['description'] as String?) ?? '',
          uri: uri is String ? uri : '',
          mimeType: (item['mimeType'] as String?) ?? '',
          arguments: arguments,
        ),
      );
    }
    return entries;
  }

  Future<AssistantMcpCatalog> loadCatalog() async {
    final List<AssistantMcpCatalogEntry> entries = <AssistantMcpCatalogEntry>[];
    if (capabilities.containsKey('tools') || capabilities.isEmpty) {
      entries.addAll(
        (await listTools()).map(
          (tool) => AssistantMcpCatalogEntry(
            kind: AssistantMcpEntryKind.tool,
            name: tool.name,
            description: tool.description,
            inputSchema: tool.inputSchema,
          ),
        ),
      );
    }
    if (capabilities.containsKey('resources')) {
      entries.addAll(await listResources());
      entries.addAll(await listResourceTemplates());
    }
    if (capabilities.containsKey('prompts')) {
      entries.addAll(await listPrompts());
    }
    return AssistantMcpCatalog(entries: entries);
  }

  Map<String, dynamic> _resourceContent(Object? raw) {
    if (raw is! Map<String, dynamic> ||
        raw['uri'] is! String ||
        (raw['text'] is! String && raw['blob'] is! String)) {
      throw const AssistantChatException('MCP 预览内容格式无效');
    }
    final String mimeType = (raw['mimeType'] as String?) ?? '';
    return <String, dynamic>{
      ...raw,
      'type': raw['text'] is String
          ? 'text'
          : mimeType.startsWith('image/')
          ? 'image'
          : 'blob',
      if (raw['blob'] is String) 'data': raw['blob'],
    };
  }

  Future<AssistantMcpPreview> readResource(String uri) async {
    final Map<String, dynamic> result = await transport.request(
      'resources/read',
      <String, dynamic>{'uri': uri},
    );
    final Object? contents = result['contents'];
    if (contents is! List<dynamic>) {
      throw const AssistantChatException('MCP 预览结果格式无效');
    }
    return AssistantMcpPreview(
      contents: contents.map(_resourceContent).toList(growable: false),
    );
  }

  Future<AssistantMcpPreview> getPrompt(
    String name, {
    Map<String, String> arguments = const <String, String>{},
  }) async {
    final Map<String, dynamic> result = await transport.request(
      'prompts/get',
      <String, dynamic>{'name': name, 'arguments': arguments},
    );
    final Object? messages = result['messages'];
    if (messages is! List<dynamic>) {
      throw const AssistantChatException('MCP 预览结果格式无效');
    }
    final List<Map<String, dynamic>> contents = <Map<String, dynamic>>[];
    for (final Object? message in messages) {
      if (message is! Map<String, dynamic> ||
          message['content'] is! Map<String, dynamic> ||
          (message['role'] != 'user' && message['role'] != 'assistant')) {
        throw const AssistantChatException('MCP 预览内容格式无效');
      }
      final Map<String, dynamic> content =
          message['content'] as Map<String, dynamic>;
      final Object? type = content['type'];
      if (type is! String ||
          (type == 'text' && content['text'] is! String) ||
          ((type == 'image' || type == 'audio') &&
              content['data'] is! String)) {
        throw const AssistantChatException('MCP 预览内容格式无效');
      }
      contents.add(<String, dynamic>{
        ...(type == 'resource'
            ? _resourceContent(content['resource'])
            : content),
        'role': message['role'],
      });
    }
    return AssistantMcpPreview(
      description: (result['description'] as String?) ?? '',
      contents: contents,
    );
  }

  void authorize(String toolName) => authorizedTools.add(toolName);

  void authorizeFullAccess(String acknowledgement) {
    if (acknowledgement != fullAccessAcknowledgement) {
      throw const AssistantChatException('请输入 ACK MCP 完整访问');
    }
    _fullAccess = true;
  }

  void revokeFullAccess() => _fullAccess = false;

  Future<Map<String, dynamic>> callTool(
    String toolName,
    Map<String, dynamic> arguments,
  ) async {
    if (!_fullAccess && !authorizedTools.contains(toolName)) {
      throw const AssistantChatException('MCP 工具尚未获得授权');
    }
    return transport.request('tools/call', <String, dynamic>{
      'name': toolName,
      'arguments': arguments,
    });
  }

  Future<void> close() => transport.close();
}
