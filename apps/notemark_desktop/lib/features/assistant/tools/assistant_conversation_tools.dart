part of '../assistant_tools.dart';

extension _AssistantConversationTools on DesktopToolExecutor {
  Future<String> _readConversations(
    SqliteAssistantRepository conversations,
    AssistantToolCall call,
  ) async {
    final Object? args;
    try {
      args = jsonDecode(call.argumentsText);
    } on FormatException {
      return toolFailure('invalid_arguments', '参数必须是有效的 JSON 对象。');
    }
    if (args is! Map<String, dynamic>) {
      return toolFailure('invalid_arguments', '参数必须是 JSON 对象。');
    }
    final schema =
        desktopToolSpec(call.name)!.tool.parameters['properties'] as Map;
    for (final entry in args.entries) {
      final field = schema[entry.key];
      final value = entry.value;
      final valid = switch (field?['type']) {
        'integer' =>
          value is int &&
              value >= (field['minimum'] as int) &&
              (field['maximum'] == null || value <= (field['maximum'] as int)),
        'boolean' => value is bool,
        'string' =>
          value is String &&
              value.trim().isNotEmpty &&
              (field['enum'] == null ||
                  (field['enum'] as List).contains(value)),
        _ => false,
      };
      if (!valid) return toolFailure('invalid_arguments', '请按会话工具定义填写参数。');
    }
    final limit = (args['limit'] as int?) ?? 30;
    final offset = (args['offset'] as int?) ?? 0;
    try {
      if (call.name == 'read_conversation_history') {
        return await _historyPage(conversations, args, limit, offset);
      }
      final query = call.name == 'search_conversations'
          ? args['query'] as String?
          : '';
      if (query == null) return toolFailure('invalid_arguments', '搜索需要 query。');
      final config = currentConfig?.call();
      final rows = await conversations.listConversations(
        query: query.trim(),
        limit: limit + 1,
        offset: offset,
      );
      return jsonEncode({
        'ok': true,
        'scope': 'conversation',
        'count': min(rows.length, limit),
        'limit': limit,
        'offset': offset,
        'hasMore': rows.length > limit,
        if (rows.length > limit) 'nextOffset': offset + limit,
        'items': [
          for (final row in rows.take(limit))
            {
              'id': row.id,
              'title': _historyText(row.title, config),
              'updatedMs': row.updatedMs,
            },
        ],
      });
    } on _InvalidHistoryOffset {
      return toolFailure('invalid_arguments', 'contentOffset 无效，请使用返回的续读位置。');
    } catch (_) {
      return toolFailure(
        'conversation_read_failed',
        '读取会话失败。',
        retriable: true,
      );
    }
  }

  Future<String> _historyPage(
    SqliteAssistantRepository conversations,
    Map<String, dynamic> args,
    int limit,
    int offset,
  ) async {
    final id =
        _nullable(args['conversationId'] as String?) ?? conversationId ?? '';
    if (id.isEmpty) return toolFailure('missing_conversation', '当前没有可读取的会话。');
    if (await conversations.findConversation(id) == null) {
      return toolFailure('not_found', '未找到指定会话。');
    }
    final rows = await conversations.listHistoryMessages(
      id,
      limit: limit + 1,
      offset: offset,
      role: args['role'] as String?,
      toolName: args['toolName'] as String?,
      toolCallId: args['toolCallId'] as String?,
      errorsOnly: args['errorsOnly'] == true,
      includeToolResults: args['includeToolResults'] == true,
    );
    final config = currentConfig?.call();
    final maxBytes = (args['maxBytes'] as int?) ?? 16384;
    final start = (args['contentOffset'] as int?) ?? 0;
    if (start > 0 && rows.isEmpty) throw _InvalidHistoryOffset();
    final page = _HistoryPage(id, limit, offset, maxBytes);
    for (final row in rows.take(limit)) {
      final message = row.message;
      final item = <String, dynamic>{
        'position': row.position,
        'role': message.role.wireName,
        'createdMs': message.createdMs,
        'isError': row.isError,
        if (message.isErrorNotice) 'isErrorNotice': true,
        if (message.providerMetadata['exitCode'] case final int code)
          'exitCode': code,
        if (message.toolName.isNotEmpty) 'toolName': message.toolName,
        if (message.toolCallId.isNotEmpty) 'toolCallId': message.toolCallId,
        if (message.toolCalls.isNotEmpty)
          'toolCalls': [
            for (final call in message.toolCalls)
              if ((args['toolName'] == null || args['toolName'] == call.name) &&
                  (args['toolCallId'] == null || args['toolCallId'] == call.id))
                {
                  'id': call.id,
                  'name': call.name,
                  if (args['includeToolArguments'] == true &&
                      _canReadToolDetails(call.name, config))
                    'arguments': _historyText(call.argumentsText, config),
                },
          ],
      };
      if (message.role != AssistantRole.tool ||
          args['includeToolResults'] == true &&
              _canReadToolDetails(message.toolName, config)) {
        item['content'] = _historyText(message.content, config);
      }
      if (!page.add(item, page.items.isEmpty ? start : 0)) break;
    }
    if (page.items.isEmpty && rows.isNotEmpty) {
      return toolFailure(
        'budget_too_small',
        '消息元数据超出预算，请提高 maxBytes 或按 toolCallId 筛选。',
      );
    }
    return jsonEncode(page.result(rows.length > page.items.length));
  }

  bool _canReadToolDetails(String name, AiProviderConfig? live) {
    final spec = desktopToolSpec(name);
    final disabled = {...disabledToolNames, ...?live?.disabledToolNames};
    if (name.isEmpty ||
        name == 'read_conversation_history' ||
        disabled.contains(name) ||
        spec?.disabledBy(disabled) == true) {
      return false;
    }
    if ((terminalAssistantToolNames.contains(name) ||
            name == 'remote_file' ||
            name == 'terminal_download') &&
        (!dataPermissions.remote || live?.dataPermissions.remote == false)) {
      return false;
    }
    final access = spec?.dataAccess;
    if (access == null) return true;
    return dataPermissions.canAccess(access) &&
        live?.dataPermissions.isClosed(access) != true &&
        _canReadDomain(access.domain.wireName);
  }
}

final _privateField = RegExp(
  r'authorization|cookie|password|passwd|secret|token|api[-_]?key|private[-_]?key|'
  r'credential|reasoning|thinking|providerMetadata|密钥|密码|令牌',
  caseSensitive: false,
);
final _historyPrivateBlock = RegExp(
  r'<(think|thinking|reasoning)\s*>.*?(?:</\1\s*>|$)|'
  r'-----BEGIN ((?:[A-Z0-9-]+ )*PRIVATE KEY)-----.*?(?:-----END \2-----|$)',
  caseSensitive: false,
  dotAll: true,
);
final _historyCredential = RegExp(
  r'''(?:bearer|basic)\s+[^\s"'<>，,;]+|\b(?:sk-|gh[pousr]_|github_pat_)[\w-]{6,}|'''
  r'''(?:authorization|cookie)\s*[:=]\s*[^\r\n]+|'''
  r'''(?:authorization|cookie|password|passwd|secret|token|api[-_]?key|密钥|密码|令牌)["']?\s*[:=]\s*(?:"[^"\n]*"|'[^'\n]*'|[^\s,;]+)''',
  caseSensitive: false,
);

/// 消息及工具载荷都可能含凭据。按字段清理 JSON，文本再处理常见鉴权格式。
String _historyText(String text, AiProviderConfig? config) {
  const masked = '[已隐藏]';
  final key = config?.apiKey ?? '';
  String clean(String value) {
    value = value.replaceAll(_historyPrivateBlock, masked);
    if (key.isNotEmpty) value = value.replaceAll(key, masked);
    return value.replaceAll(_historyCredential, masked);
  }

  Object? scrub(Object? value) => switch (value) {
    Map<String, dynamic> map => {
      for (final entry in map.entries)
        clean(entry.key): _privateField.hasMatch(entry.key)
            ? masked
            : scrub(entry.value),
    },
    List list => [for (final item in list) scrub(item)],
    String s => clean(s),
    _ => value,
  };
  final trimmed = text.trimLeft();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
    try {
      final value = jsonDecode(text);
      final safe = scrub(value);
      if (jsonEncode(value) != jsonEncode(safe)) return jsonEncode(safe);
    } on FormatException {
      return clean(text);
    }
    return text;
  }
  return clean(text);
}

class _InvalidHistoryOffset implements Exception {}

/// 在脱敏后的消息上分片。整页预算包含 UTF-8 编码、JSON 转义与续读字段。
class _HistoryPage {
  _HistoryPage(this.id, this.limit, this.offset, this.maxBytes);

  final String id;
  final int limit;
  final int offset;
  final int maxBytes;
  final items = <Map<String, dynamic>>[];
  int _nextContent = 0;

  Map<String, dynamic> result(bool more) => {
    'ok': true,
    'scope': 'conversation_history',
    'conversationId': id,
    'count': items.length,
    'limit': limit,
    'offset': offset,
    'hasMore': more || _nextContent > 0,
    if (more || _nextContent > 0)
      'nextOffset': offset + items.length - (_nextContent > 0 ? 1 : 0),
    if (_nextContent > 0) 'nextContentOffset': _nextContent,
    'items': items,
  };

  // 在信封中预留完整续读字段和三位计数。每个元素另计一个逗号。
  late int _remaining =
      maxBytes -
      utf8
          .encode(
            jsonEncode({
              ...result(true),
              'count': limit,
              'nextOffset': offset + limit,
              'nextContentOffset': 9223372036854775807,
            }),
          )
          .length;

  bool add(Map<String, dynamic> item, int start) {
    // contentOffset 从正文起算，再按工具调用顺序续读各 arguments。
    final fields = <(Map<String, dynamic>, String, String)>[];
    void take(Map<String, dynamic> map, String key) {
      if (map[key] case final String text) {
        fields.add((map, key, text));
        map[key] = '';
      }
    }

    take(item, 'content');
    for (final call in item['toolCalls'] as List? ?? const []) {
      take(call, 'arguments');
    }
    final base = utf8.encode(jsonEncode(item)).length + 1;
    if (_remaining < base + 32) return false;
    _remaining -= base;
    var position = 0;
    for (final (map, key, text) in fields) {
      final from = (start - position).clamp(0, text.length);
      if (from > 0 &&
          from < text.length &&
          text.codeUnitAt(from) >> 10 == 0x37) {
        throw _InvalidHistoryOffset();
      }
      final end = _sliceEnd(text, from, _remaining - 24);
      if (end < text.length && items.isNotEmpty) return false;
      final part = text.substring(from, end);
      map[key] = part;
      _remaining -= utf8.encode(jsonEncode(part)).length - 2;
      position += end;
      if (end < text.length) {
        item['truncated'] = true;
        _nextContent = position;
        break;
      }
    }
    if (start > 0 && start >= position) throw _InvalidHistoryOffset();
    items.add(item);
    return _nextContent == 0;
  }

  static int _sliceEnd(String text, int start, int bytes) {
    var end = start;
    while (end < text.length) {
      final c = text.codeUnitAt(end);
      final pair =
          c >= 0xd800 &&
          c <= 0xdbff &&
          end + 1 < text.length &&
          text.codeUnitAt(end + 1) >> 10 == 0x37;
      final size = switch (c) {
        8 || 9 || 10 || 12 || 13 || 34 || 92 => 2,
        < 32 => 6,
        < 128 => 1,
        < 2048 => 2,
        >= 0xd800 && <= 0xdfff => pair ? 4 : 6,
        _ => 3,
      };
      if (size > bytes) break;
      bytes -= size;
      end += pair ? 2 : 1;
    }
    return end;
  }
}
