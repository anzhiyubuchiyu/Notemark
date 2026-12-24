part of '../assistant_tools.dart';

final RegExp _relativeTimeBoundPattern = RegExp(
  r'^(\d+)\s*(h|d|w)$',
  caseSensitive: false,
);
const Map<String, int> _relativeUnitMs = <String, int>{
  'h': 3600 * 1000,
  'd': 86400 * 1000,
  'w': 7 * 86400 * 1000,
};
const int _snippetBeforeChars = 80;
const int _snippetAfterChars = 160;
const int _adaptiveNeighborWindow = 2;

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
        'array' =>
          value is List &&
              (field['maxItems'] == null ||
                  value.length <= (field['maxItems'] as int)) &&
              value.every((item) => item is String && item.trim().isNotEmpty),
        _ => false,
      };
      if (!valid) return toolFailure('invalid_arguments', '请按会话工具定义填写参数。');
    }
    final int defaultLimit = call.name == 'search_conversation_history' ? 5 : 30;
    final int limit = (args['limit'] as int?) ?? defaultLimit;
    final int offset = (args['offset'] as int?) ?? 0;
    try {
      if (call.name == 'search_conversation_history') {
        return await _searchHistory(conversations, args, limit, offset);
      }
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
    } on _InvalidTimeBound catch (error) {
      return toolFailure('invalid_arguments', error.message);
    } catch (_) {
      return toolFailure(
        'conversation_read_failed',
        '读取会话失败。',
        retriable: true,
      );
    }
  }

  Future<String> _searchHistory(
    SqliteAssistantRepository conversations,
    Map<String, dynamic> args,
    int limit,
    int offset,
  ) async {
    final query = (args['query'] as String?)?.trim() ?? '';
    if (query.isEmpty) {
      return toolFailure('invalid_arguments', '检索需要非空 query。');
    }
    final nowMs = _clock().millisecondsSinceEpoch;
    final afterMs = _parseTimeBound(args['after'] as String?, nowMs);
    final beforeMs = _parseTimeBound(args['before'] as String?, nowMs);
    final excludeIds = <String>{
      if (args['excludeCurrent'] != false &&
          conversationId != null &&
          conversationId!.isNotEmpty)
        conversationId!,
      for (final id in (args['excludeConversationIds'] as List?) ?? const [])
        (id as String).trim(),
    };
    final includeArgs = args['includeToolArguments'] == true;
    final includeResults = args['includeToolResults'] == true;
    final config = currentConfig?.call();
    final result = await conversations.searchConversationMessages(
      query: query,
      role: args['role'] as String?,
      toolName: args['toolName'] as String?,
      errorsOnly: args['errorsOnly'] == true,
      includeToolResults: includeResults,
      includeToolArguments: includeArgs,
      includeInternal: args['includeInternal'] == true,
      excludeConversationIds: excludeIds,
      afterMs: afterMs,
      beforeMs: beforeMs,
      sort: (args['sort'] as String?) ?? 'relevance',
      limit: limit + offset + 1,
      offset: 0,
    );
    // 先脱敏再核对命中词：若搜索词仅出现在已被脱敏隐藏的密钥文本中，不返回命中。
    final visibleHits = <({ConversationMessageHit hit, String snippet})>[];
    for (final hit in result.hits) {
      final snippet = _redactedSnippet(
        hit.message,
        hit.matchedTerms,
        config,
        includeToolArguments: includeArgs,
        includeToolResults: includeResults,
      );
      if (snippet == null) continue;
      visibleHits.add((hit: hit, snippet: snippet));
    }
    final paged = visibleHits.skip(offset).take(limit).toList();
    final bool hasMore = visibleHits.length > offset + paged.length;
    final bool full = args['detail'] == 'full';
    final int maxBytes = (args['maxBytes'] as int?) ?? 16384;
    final items = <Map<String, dynamic>>[];
    var usedBytes = utf8
        .encode(
          jsonEncode({
            'ok': true,
            'scope': 'conversation_search',
            'query': query,
            'route': result.route,
            'detail': full ? 'full' : 'adaptive',
            'count': limit,
            'limit': limit,
            'offset': offset,
            'hasMore': true,
            'nextOffset': offset + limit,
            if (result.relaxedFrom != null) 'relaxedFrom': result.relaxedFrom,
            'items': [],
            'hint': '如需展开上下文，调用 read_conversation_history 并传 conversationId 与 aroundPosition。',
          }),
        )
        .length;
    for (var i = 0; i < paged.length; i++) {
      final entry = paged[i];
      final hit = entry.hit;
      final bool hydrate = full || (offset == 0 && i == 0);
      final item = <String, dynamic>{
        'conversationId': hit.conversationId,
        'title': _historyText(hit.conversationTitle, config),
        'updatedMs': hit.conversationUpdatedMs,
        if (hit.isInternal) 'isInternal': true,
        'matchPosition': hit.position,
        'matchedRole': hit.message.role.wireName,
        'createdMs': hit.message.createdMs,
        'isError': hit.isError,
        'snippet': entry.snippet,
        'detail': hydrate ? 'full' : 'compact',
      };
      if (hydrate) {
        final anchorItem = _formatMessageItem(
          (position: hit.position, message: hit.message, isError: hit.isError),
          args,
          config,
        );
        final window = await conversations.readMessageWindow(
          hit.conversationId,
          aroundPosition: hit.position,
          window: _adaptiveNeighborWindow,
          includeToolResults: includeResults,
        );
        final bookends = await conversations.readBookendMessages(
          hit.conversationId,
          count: 2,
          includeToolResults: includeResults,
        );
        final candidate = <String, dynamic>{
          ...item,
          'anchor': anchorItem,
          if (window != null) ...{
            'messages': [
              for (final row in window.rows)
                _formatMessageItem(row, args, config, maxTextChars: 600),
            ],
            'messagesBefore': window.messagesBefore,
            'messagesAfter': window.messagesAfter,
          },
          'bookendStart': [
            for (final row in bookends.start)
              _formatMessageItem(row, args, config, maxTextChars: 300),
          ],
          'bookendEnd': [
            for (final row in bookends.end)
              _formatMessageItem(row, args, config, maxTextChars: 300),
          ],
        };
        final candidateSize = utf8.encode(jsonEncode(candidate)).length + 1;
        if (usedBytes + candidateSize <= maxBytes) {
          usedBytes += candidateSize;
          items.add(candidate);
          continue;
        }
        // 完整水合超出预算时退回紧凑条目，确保不超字节上限且不丢命中。
        item['detail'] = 'compact';
      }
      final compactSize = utf8.encode(jsonEncode(item)).length + 1;
      if (usedBytes + compactSize > maxBytes) {
        if (items.isEmpty) {
          return toolFailure(
            'budget_too_small',
            '检索结果元数据超出预算，请提高 maxBytes。',
          );
        }
        break;
      }
      usedBytes += compactSize;
      items.add(item);
    }
    final bool moreAfterBudget = hasMore || items.length < paged.length;
    return jsonEncode({
      'ok': true,
      'scope': 'conversation_search',
      'query': query,
      'route': result.route,
      'detail': full ? 'full' : 'adaptive',
      'count': items.length,
      'limit': limit,
      'offset': offset,
      'hasMore': moreAfterBudget,
      if (moreAfterBudget) 'nextOffset': offset + items.length,
      if (result.relaxedFrom != null) 'relaxedFrom': result.relaxedFrom,
      'items': items,
      'hint':
          '如需展开上下文，调用 read_conversation_history 并传 conversationId 与 aroundPosition。',
    });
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
    final config = currentConfig?.call();
    final maxBytes = (args['maxBytes'] as int?) ?? 16384;
    final start = (args['contentOffset'] as int?) ?? 0;

    // P1: aroundPosition 锚点窗口读取（优先于 query 与常规分页）。
    if (args['aroundPosition'] case final int aroundPos) {
      final windowSize = (args['window'] as int?) ?? 5;
      final includeResults = args['includeToolResults'] == true;
      final window = await conversations.readMessageWindow(
        id,
        aroundPosition: aroundPos,
        window: windowSize,
        includeToolResults: includeResults,
      );
      if (window == null) {
        return jsonEncode({
          'ok': true,
          'scope': 'conversation_history',
          'mode': 'window',
          'conversationId': id,
          'count': 0,
          'messagesBefore': 0,
          'messagesAfter': 0,
          'items': const [],
        });
      }
      final page = _HistoryPage(
        id,
        window.rows.length,
        0,
        maxBytes,
        extraFields: {
          'mode': 'window',
          'aroundPosition': window.resolvedPosition,
          'window': windowSize,
          'messagesBefore': window.messagesBefore,
          'messagesAfter': window.messagesAfter,
          if (window.snappedFrom != null) 'snappedFrom': window.snappedFrom,
          'hint': '向前传首条 position、向后传末条 position 作为 aroundPosition 续读；'
              'messagesBefore/messagesAfter 为 0 表示已到边界。',
        },
      );
      for (final row in window.rows) {
        final item = _formatMessageItem(row, args, config);
        if (row.position == window.resolvedPosition) item['anchor'] = true;
        if (!page.add(item, page.items.isEmpty ? start : 0)) break;
      }
      if (page.items.isEmpty && window.rows.isNotEmpty) {
        return toolFailure(
          'budget_too_small',
          '消息元数据超出预算，请提高 maxBytes 或缩小 window。',
        );
      }
      return jsonEncode(page.result(window.rows.length > page.items.length));
    }

    // P1: 单会话内 query 检索。
    if (args['query'] case final String rawQuery) {
      final query = rawQuery.trim();
      final includeArgs = args['includeToolArguments'] == true;
      final includeResults = args['includeToolResults'] == true;
      final searchResult = await conversations.searchConversationMessages(
        query: query,
        conversationId: id,
        role: args['role'] as String?,
        toolName: args['toolName'] as String?,
        errorsOnly: args['errorsOnly'] == true,
        includeToolResults: includeResults,
        includeToolArguments: includeArgs,
        sort: (args['sort'] as String?) ?? 'relevance',
        limit: limit + offset + 1,
        offset: 0,
      );
      final visible = <({ConversationMessageHit hit, String snippet})>[];
      for (final hit in searchResult.hits) {
        if (args['toolCallId'] case final String callId) {
          final matchesCall =
              hit.message.toolCallId == callId ||
              hit.message.toolCalls.any((c) => c.id == callId);
          if (!matchesCall) continue;
        }
        final snippet = _redactedSnippet(
          hit.message,
          hit.matchedTerms,
          config,
          includeToolArguments: includeArgs,
          includeToolResults: includeResults,
        );
        if (snippet == null) continue;
        visible.add((hit: hit, snippet: snippet));
      }
      final paged = visible.skip(offset).take(limit + 1).toList();
      if (start > 0 && paged.isEmpty) throw _InvalidHistoryOffset();
      final page = _HistoryPage(
        id,
        limit,
        offset,
        maxBytes,
        extraFields: {
          'mode': 'search',
          'query': query,
          'route': searchResult.route,
          if (searchResult.relaxedFrom != null)
            'relaxedFrom': searchResult.relaxedFrom,
        },
      );
      for (final entry in paged.take(limit)) {
        final item = _formatMessageItem(
          (
            position: entry.hit.position,
            message: entry.hit.message,
            isError: entry.hit.isError,
          ),
          args,
          config,
        )..['snippet'] = entry.snippet;
        if (!page.add(item, page.items.isEmpty ? start : 0)) break;
      }
      if (page.items.isEmpty && paged.isNotEmpty) {
        return toolFailure(
          'budget_too_small',
          '消息元数据超出预算，请提高 maxBytes 或按 toolCallId 筛选。',
        );
      }
      return jsonEncode(page.result(paged.length > page.items.length));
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
    if (start > 0 && rows.isEmpty) throw _InvalidHistoryOffset();
    final page = _HistoryPage(id, limit, offset, maxBytes);
    for (final row in rows.take(limit)) {
      final item = _formatMessageItem(row, args, config);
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

  Map<String, dynamic> _formatMessageItem(
    ConversationMessageRecord row,
    Map<String, dynamic> args,
    AiProviderConfig? config, {
    int? maxTextChars,
  }) {
    final message = row.message;
    String clip(String text) {
      if (maxTextChars == null || text.length <= maxTextChars) return text;
      var end = maxTextChars;
      if (end > 0 &&
          text.codeUnitAt(end - 1) >= 0xd800 &&
          text.codeUnitAt(end - 1) <= 0xdbff) {
        end -= 1;
      }
      return '${text.substring(0, end)}…';
    }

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
                  'arguments': clip(_historyText(call.argumentsText, config)),
              },
        ],
    };
    if (message.role != AssistantRole.tool ||
        args['includeToolResults'] == true &&
            _canReadToolDetails(message.toolName, config)) {
      item['content'] = clip(_historyText(message.content, config));
    }
    return item;
  }

  /// 先对可见字段执行脱敏，再定位匹配词并生成带 `>>>...<<<` 高亮的摘要。
  /// 若脱敏后所有匹配词均消失（说明仅命中密钥/思考块），返回 null 以阻断泄露。
  String? _redactedSnippet(
    AssistantMessage message,
    List<String> terms,
    AiProviderConfig? config, {
    required bool includeToolArguments,
    required bool includeToolResults,
  }) {
    final sources = <String>[];
    if (message.role != AssistantRole.tool ||
        (includeToolResults && _canReadToolDetails(message.toolName, config))) {
      sources.add(_historyText(message.content, config));
    }
    if (message.toolName.isNotEmpty) {
      sources.add(_historyText(message.toolName, config));
    }
    for (final call in message.toolCalls) {
      sources.add(_historyText(call.name, config));
      if (includeToolArguments && _canReadToolDetails(call.name, config)) {
        sources.add(_historyText(call.argumentsText, config));
      }
    }
    final nonEmpty = sources.where((s) => s.trim().isNotEmpty).toList();
    if (nonEmpty.isEmpty) return null;

    final cleanedTerms = terms
        .map((t) => t.replaceAll('*', '').trim())
        .where((t) => t.isNotEmpty)
        .toList();
    String? chosen;
    var matchIndex = -1;
    var matchLength = 0;
    for (final candidate in nonEmpty) {
      final lowered = candidate.toLowerCase();
      for (final term in cleanedTerms) {
        final idx = lowered.indexOf(term.toLowerCase());
        if (idx >= 0 && (matchIndex < 0 || idx < matchIndex)) {
          chosen = candidate;
          matchIndex = idx;
          matchLength = term.length;
        }
      }
      if (chosen != null) break;
    }
    if (chosen == null) {
      // 未能在脱敏后文本里定位字面词：若是拉丁变音折叠命中且不含隐藏标记仍可保留摘要，
      // 否则（仅命中被脱敏为 [已隐藏] 的敏感值）拒绝返回。
      final first = nonEmpty.first;
      if (first.contains('[已隐藏]')) return null;
      final end = min(first.length, _snippetBeforeChars + _snippetAfterChars);
      return end < first.length ? '${first.substring(0, end)}…' : first;
    }
    final start = max(0, matchIndex - _snippetBeforeChars);
    final end = min(chosen.length, matchIndex + matchLength + _snippetAfterChars);
    var safeStart = start;
    if (safeStart > 0 && chosen.codeUnitAt(safeStart) >> 10 == 0x37) {
      safeStart -= 1;
    }
    var safeEnd = end;
    if (safeEnd < chosen.length && chosen.codeUnitAt(safeEnd) >> 10 == 0x37) {
      safeEnd -= 1;
    }
    var window = chosen.substring(safeStart, safeEnd);
    final orderedTerms = [...cleanedTerms]
      ..sort((a, b) => b.length.compareTo(a.length));
    final pattern = RegExp(
      orderedTerms.map(RegExp.escape).join('|'),
      caseSensitive: false,
    );
    window = window.replaceAllMapped(pattern, (m) => '>>>${m.group(0)}<<<');
    return '${safeStart > 0 ? '…' : ''}$window${safeEnd < chosen.length ? '…' : ''}';
  }

  bool _canReadToolDetails(String name, AiProviderConfig? live) {
    final spec = desktopToolSpec(name);
    final disabled = {...disabledToolNames, ...?live?.disabledToolNames};
    if (name.isEmpty ||
        name == 'read_conversation_history' ||
        name == 'search_conversation_history' ||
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

class _InvalidTimeBound implements Exception {
  _InvalidTimeBound(this.message);
  final String message;
}

int? _parseTimeBound(String? raw, int nowMs) {
  if (raw == null) return null;
  final text = raw.trim();
  if (text.isEmpty) return null;
  final relative = _relativeTimeBoundPattern.firstMatch(text);
  if (relative != null) {
    final count = int.tryParse(relative.group(1)!);
    final unit = _relativeUnitMs[relative.group(2)!.toLowerCase()];
    if (count == null || unit == null) {
      throw _InvalidTimeBound('时间边界无效：$raw（示例：2026-07-01 或 7d / 24h / 2w）。');
    }
    return nowMs - count * unit;
  }
  final parsed = DateTime.tryParse(text);
  if (parsed == null) {
    throw _InvalidTimeBound('时间边界无效：$raw（示例：2026-07-01 或 7d / 24h / 2w）。');
  }
  return (parsed.isUtc ? parsed : parsed.toUtc()).millisecondsSinceEpoch;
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
  _HistoryPage(
    this.id,
    this.limit,
    this.offset,
    this.maxBytes, {
    this.extraFields = const <String, dynamic>{},
  });

  final String id;
  final int limit;
  final int offset;
  final int maxBytes;
  final Map<String, dynamic> extraFields;
  final items = <Map<String, dynamic>>[];
  int _nextContent = 0;

  Map<String, dynamic> result(bool more) => {
    'ok': true,
    'scope': 'conversation_history',
    'conversationId': id,
    ...extraFields,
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
