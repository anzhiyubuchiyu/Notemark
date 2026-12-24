part of 'sqlite_assistant_repository.dart';

/// 单条会话消息记录（与 `listHistoryMessages` 返回形状一致）。
typedef ConversationMessageRecord = ({
  int position,
  AssistantMessage message,
  bool isError,
});

/// 跨会话或单会话正文检索命中。
class ConversationMessageHit {
  const ConversationMessageHit({
    required this.conversationId,
    required this.conversationTitle,
    required this.conversationUpdatedMs,
    required this.position,
    required this.message,
    required this.isError,
    required this.isInternal,
    required this.rank,
    required this.matchedTerms,
  });

  final String conversationId;
  final String conversationTitle;
  final int conversationUpdatedMs;
  final int position;
  final AssistantMessage message;
  final bool isError;
  final bool isInternal;
  final double rank;
  final List<String> matchedTerms;
}

/// 会话消息检索结果。
class ConversationSearchResult {
  const ConversationSearchResult({
    required this.hits,
    required this.route,
    this.relaxedFrom,
  });

  final List<ConversationMessageHit> hits;

  /// 实际命中的检索通道：`fts`、`trigram` 或 `like`。
  final String route;

  /// 当默认隐式 AND 无命中而放宽为 OR 重试时，记录原始查询。
  final String? relaxedFrom;
}

/// 围绕指定消息位置的上下文窗口。
class ConversationMessageWindow {
  const ConversationMessageWindow({
    required this.rows,
    required this.resolvedPosition,
    required this.messagesBefore,
    required this.messagesAfter,
    this.snappedFrom,
  });

  final List<ConversationMessageRecord> rows;
  final int resolvedPosition;
  final int messagesBefore;
  final int messagesAfter;
  final int? snappedFrom;
}

/// 内部代理会话判定：子代理（`--sub--`）或团队成员独立会话（`team:`）。
bool isInternalConversationId(String conversationId) =>
    conversationId.contains(assistantSubAgentSessionSeparator) ||
    conversationId.startsWith('team:');

const Set<String> _conversationRecallToolNames = <String>{
  'list_conversations',
  'read_conversation_history',
  'search_conversation_history',
  'tool_search',
};

/// 仅执行历史/工具检索且没有正文的助手消息视为回声，避免污染后续召回。
bool isConversationSearchEcho(AssistantMessage message) =>
    message.role == AssistantRole.assistant &&
    message.content.trim().isEmpty &&
    message.toolCalls.isNotEmpty &&
    message.toolCalls.every(
      (call) => _conversationRecallToolNames.contains(call.name),
    );

const String _historyErrorSql = r'''
  (json_extract(m.payload, '$.isErrorNotice') = 1 OR
    (json_extract(m.payload, '$.role') = 'tool' AND
      (json_extract(m.payload, '$.providerMetadata.isError') = 1 OR
        CASE WHEN json_valid(json_extract(m.payload, '$.content')) THEN
          json_type(json_extract(m.payload, '$.content'), '$.ok') = 'false'
          OR json_type(json_extract(m.payload, '$.content'), '$.isError') = 'true'
        END)))''';

const int _maxSearchQueryChars = 2048;
const int _discoveryScanLimit = 240;

final RegExp _ftsSpecialChars = RegExp(r'''[+{}():"^@/#&|~[\]<>,;!?$=\\']''');
final RegExp _quotedPhrasePattern = RegExp(r'"[^"]*"');
final RegExp _cjkPattern = RegExp(
  r'[\u3400-\u4DBF\u4E00-\u9FFF\u{20000}-\u{2A6DF}\u3000-\u303F\u3040-\u309F\u30A0-\u30FF\uAC00-\uD7AF]',
  unicode: true,
);
final RegExp _ftsOperators = RegExp(r'^(AND|OR|NOT)$', caseSensitive: false);
final RegExp _joinedWordPattern = RegExp(r'[._-]');

extension SqliteAssistantSearch on SqliteAssistantRepository {
  /// 跨会话或单会话消息检索（支持 FTS5、trigram 中文子串、LIKE 回退及 OR 放宽重试）。
  ///
  /// - [conversationId] 非空时限定单会话且不按会话去重；为空时按会话保留最高分命中。
  /// - 未开启 [includeToolResults] 时不会匹配 `tool` 角色正文；未开启 [includeToolArguments]
  ///   时不会仅凭隐藏的工具参数命中，避免通过检索试探未授权字段。
  Future<ConversationSearchResult> searchConversationMessages({
    required String query,
    String? conversationId,
    String? role,
    String? toolName,
    bool errorsOnly = false,
    bool includeToolResults = false,
    bool includeToolArguments = false,
    bool includeInternal = false,
    Set<String> excludeConversationIds = const <String>{},
    int? afterMs,
    int? beforeMs,
    String sort = 'relevance',
    int limit = 20,
    int offset = 0,
  }) async {
    final String trimmed = query.trim();
    if (trimmed.isEmpty || limit <= 0) {
      return const ConversationSearchResult(hits: [], route: 'fts');
    }
    final _SanitizedQuery sanitized = _sanitizeQuery(trimmed);
    if (sanitized.terms.isEmpty) {
      return const ConversationSearchResult(hits: [], route: 'fts');
    }
    final bool hasCjk = _cjkPattern.hasMatch(sanitized.ftsQuery);
    final bool canUseTrigram =
        role != 'tool' &&
        (conversationId != null
            ? !isInternalConversationId(conversationId)
            : !includeInternal) &&
        sanitized.terms.every((t) => t.replaceAll('*', '').length >= 3);
    final int scanLimit = conversationId == null
        ? _discoveryScanLimit
        : math.max(limit + offset + 32, 80);

    ConversationSearchResult execute(_SanitizedQuery q, {String? relaxedFrom}) {
      List<ConversationMessageHit> raw;
      String route;
      if (role == 'tool') {
        route = 'like';
        raw = _runLikeSearch(
          q,
          conversationId: conversationId,
          role: role,
          toolName: toolName,
          errorsOnly: errorsOnly,
          includeToolResults: includeToolResults,
          includeToolArguments: includeToolArguments,
          includeInternal: includeInternal,
          excludeConversationIds: excludeConversationIds,
          afterMs: afterMs,
          beforeMs: beforeMs,
          sort: sort,
          scanLimit: scanLimit,
        );
      } else if (hasCjk) {
        if (canUseTrigram && _hasFtsTable('messages_fts_trigram')) {
          route = 'trigram';
          raw = _runFtsSearch(
            'messages_fts_trigram',
            q,
            useQuotedTokens: true,
            conversationId: conversationId,
            role: role,
            toolName: toolName,
            errorsOnly: errorsOnly,
            includeToolResults: includeToolResults,
            includeToolArguments: includeToolArguments,
            includeInternal: includeInternal,
            excludeConversationIds: excludeConversationIds,
            afterMs: afterMs,
            beforeMs: beforeMs,
            sort: sort,
            scanLimit: scanLimit,
          );
          if (raw.isEmpty) {
            route = 'like';
            raw = _runLikeSearch(
              q,
              conversationId: conversationId,
              role: role,
              toolName: toolName,
              errorsOnly: errorsOnly,
              includeToolResults: includeToolResults,
              includeToolArguments: includeToolArguments,
              includeInternal: includeInternal,
              excludeConversationIds: excludeConversationIds,
              afterMs: afterMs,
              beforeMs: beforeMs,
              sort: sort,
              scanLimit: scanLimit,
            );
          }
        } else {
          route = 'like';
          raw = _runLikeSearch(
            q,
            conversationId: conversationId,
            role: role,
            toolName: toolName,
            errorsOnly: errorsOnly,
            includeToolResults: includeToolResults,
            includeToolArguments: includeToolArguments,
            includeInternal: includeInternal,
            excludeConversationIds: excludeConversationIds,
            afterMs: afterMs,
            beforeMs: beforeMs,
            sort: sort,
            scanLimit: scanLimit,
          );
        }
      } else {
        if (_hasFtsTable('messages_fts')) {
          route = 'fts';
          raw = _runFtsSearch(
            'messages_fts',
            q,
            useQuotedTokens: false,
            conversationId: conversationId,
            role: role,
            toolName: toolName,
            errorsOnly: errorsOnly,
            includeToolResults: includeToolResults,
            includeToolArguments: includeToolArguments,
            includeInternal: includeInternal,
            excludeConversationIds: excludeConversationIds,
            afterMs: afterMs,
            beforeMs: beforeMs,
            sort: sort,
            scanLimit: scanLimit,
          );
        } else {
          route = 'like';
          raw = const [];
        }
        if (raw.isEmpty &&
            canUseTrigram &&
            _hasFtsTable('messages_fts_trigram')) {
          route = 'trigram';
          raw = _runFtsSearch(
            'messages_fts_trigram',
            q,
            useQuotedTokens: true,
            conversationId: conversationId,
            role: role,
            toolName: toolName,
            errorsOnly: errorsOnly,
            includeToolResults: includeToolResults,
            includeToolArguments: includeToolArguments,
            includeInternal: includeInternal,
            excludeConversationIds: excludeConversationIds,
            afterMs: afterMs,
            beforeMs: beforeMs,
            sort: sort,
            scanLimit: scanLimit,
          );
        }
        if (raw.isEmpty && !_hasFtsTable('messages_fts')) {
          route = 'like';
          raw = _runLikeSearch(
            q,
            conversationId: conversationId,
            role: role,
            toolName: toolName,
            errorsOnly: errorsOnly,
            includeToolResults: includeToolResults,
            includeToolArguments: includeToolArguments,
            includeInternal: includeInternal,
            excludeConversationIds: excludeConversationIds,
            afterMs: afterMs,
            beforeMs: beforeMs,
            sort: sort,
            scanLimit: scanLimit,
          );
        }
      }

      final filtered = <ConversationMessageHit>[];
      final seenConversations = <String>{};
      for (final hit in raw) {
        if (isConversationSearchEcho(hit.message)) continue;
        if (!includeToolResults && hit.message.role == AssistantRole.tool) {
          continue;
        }
        if (!_passesVisibilityGuard(
          hit.message,
          q.terms,
          includeToolResults: includeToolResults,
          includeToolArguments: includeToolArguments,
        )) {
          continue;
        }
        if (conversationId == null &&
            !seenConversations.add(hit.conversationId)) {
          continue;
        }
        filtered.add(hit);
      }
      return ConversationSearchResult(
        hits: filtered,
        route: route,
        relaxedFrom: relaxedFrom,
      );
    }

    var result = execute(sanitized);
    if (result.hits.isEmpty && sanitized.canRelaxToOr) {
      final relaxed = _SanitizedQuery(
        ftsQuery: sanitized.relaxedOrQuery!,
        terms: sanitized.terms,
        canRelaxToOr: false,
        relaxedOrQuery: null,
      );
      final retried = execute(relaxed, relaxedFrom: trimmed);
      if (retried.hits.isNotEmpty) result = retried;
    }
    return result;
  }

  /// 读取围绕指定消息位置的上下文窗口；目标位置不存在时吸附到最近消息。
  Future<ConversationMessageWindow?> readMessageWindow(
    String conversationId, {
    required int aroundPosition,
    int window = 5,
    bool includeToolResults = false,
  }) async {
    final int clamped = window.clamp(1, 20);
    int resolved = aroundPosition;
    int? snappedFrom;
    final exact = _database.select(
      'SELECT position FROM messages WHERE conversation_id=? AND position=? LIMIT 1',
      <Object?>[conversationId, aroundPosition],
    );
    if (exact.isEmpty) {
      final next = _database.select(
        'SELECT position FROM messages WHERE conversation_id=? AND position>=? '
        'ORDER BY position ASC LIMIT 1',
        <Object?>[conversationId, aroundPosition],
      );
      final fallback = next.isNotEmpty
          ? next
          : _database.select(
              'SELECT position FROM messages WHERE conversation_id=? '
              'ORDER BY position DESC LIMIT 1',
              <Object?>[conversationId],
            );
      if (fallback.isEmpty) return null;
      resolved = fallback.first['position'] as int;
      snappedFrom = aroundPosition;
    }
    final before = _database
        .select(
          '${_historyRowSelect(includeToolResults)}'
          ' WHERE m.conversation_id=? AND m.position<? '
          'ORDER BY m.position DESC LIMIT ?',
          <Object?>[includeToolResults ? 1 : 0, conversationId, resolved, clamped],
        )
        .reversed
        .toList();
    final center = _database.select(
      '${_historyRowSelect(includeToolResults)}'
      ' WHERE m.conversation_id=? AND m.position=? LIMIT 1',
      <Object?>[includeToolResults ? 1 : 0, conversationId, resolved],
    );
    final after = _database.select(
      '${_historyRowSelect(includeToolResults)}'
      ' WHERE m.conversation_id=? AND m.position>? '
      'ORDER BY m.position ASC LIMIT ?',
      <Object?>[includeToolResults ? 1 : 0, conversationId, resolved, clamped],
    );
    final allRows = <Row>[...before, ...center, ...after];
    final firstPos = allRows.first['position'] as int;
    final lastPos = allRows.last['position'] as int;
    final int beforeCount =
        _database
            .select(
              'SELECT COUNT(*) AS c FROM messages WHERE conversation_id=? AND position<?',
              <Object?>[conversationId, firstPos],
            )
            .first['c']
            as int;
    final int afterCount =
        _database
            .select(
              'SELECT COUNT(*) AS c FROM messages WHERE conversation_id=? AND position>?',
              <Object?>[conversationId, lastPos],
            )
            .first['c']
            as int;
    return ConversationMessageWindow(
      rows: [for (final row in allRows) _decodeHistoryRow(row)],
      resolvedPosition: resolved,
      messagesBefore: beforeCount,
      messagesAfter: afterCount,
      snappedFrom: snappedFrom,
    );
  }

  /// 读取会话首尾各若干条消息，用于发现结果的自适应展开。
  Future<({List<ConversationMessageRecord> start, List<ConversationMessageRecord> end})>
  readBookendMessages(
    String conversationId, {
    int count = 2,
    bool includeToolResults = false,
  }) async {
    final start = _database.select(
      '${_historyRowSelect(includeToolResults)}'
      ' WHERE m.conversation_id=? ORDER BY m.position ASC LIMIT ?',
      <Object?>[includeToolResults ? 1 : 0, conversationId, count],
    );
    final end = _database
        .select(
          '${_historyRowSelect(includeToolResults)}'
          ' WHERE m.conversation_id=? ORDER BY m.position DESC LIMIT ?',
          <Object?>[includeToolResults ? 1 : 0, conversationId, count],
        )
        .reversed
        .toList();
    return (
      start: [for (final row in start) _decodeHistoryRow(row)],
      end: [for (final row in end) _decodeHistoryRow(row)],
    );
  }

  bool _hasFtsTable(String name) => _database
      .select(
        "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1",
        <Object?>[name],
      )
      .isNotEmpty;

  String _historyRowSelect(bool includeToolResults) =>
      r'''SELECT m.position, json_extract(m.payload, '$.role') AS role,
        CASE WHEN ? OR json_extract(m.payload, '$.role') != 'tool'
          THEN json_extract(m.payload, '$.content') END AS content,
        json_extract(m.payload, '$.createdMs') AS createdMs,
        json_extract(m.payload, '$.toolName') AS toolName,
        json_extract(m.payload, '$.toolCallId') AS toolCallId,
        json_extract(m.payload, '$.toolCalls') AS calls,
        json_extract(m.payload, '$.isErrorNotice') AS notice,
        json_extract(m.payload, '$.providerMetadata.exitCode') AS exitCode,
      '''
      ' $_historyErrorSql AS failed FROM messages m';

  ConversationMessageRecord _decodeHistoryRow(Row row) => (
    position: row['position'] as int,
    message: AssistantMessage.fromJson({
      'role': row['role'],
      'content': row['content'],
      'createdMs': row['createdMs'],
      'toolName': row['toolName'],
      'toolCallId': row['toolCallId'],
      if (row['calls'] != null) 'toolCalls': jsonDecode(row['calls'] as String),
      'isErrorNotice': row['notice'] == 1,
      'providerMetadata': {'exitCode': row['exitCode']},
    }),
    isError: row['failed'] == 1,
  );

  List<ConversationMessageHit> _runFtsSearch(
    String table,
    _SanitizedQuery query, {
    required bool useQuotedTokens,
    required String? conversationId,
    required String? role,
    required String? toolName,
    required bool errorsOnly,
    required bool includeToolResults,
    required bool includeToolArguments,
    required bool includeInternal,
    required Set<String> excludeConversationIds,
    required int? afterMs,
    required int? beforeMs,
    required String sort,
    required int scanLimit,
  }) {
    final String matchExpr = useQuotedTokens
        ? _quoteFtsTokens(query.terms, query.ftsQuery)
        : query.ftsQuery;
    final where = <String>['$table MATCH ?'];
    final args = <Object?>[includeToolResults ? 1 : 0, matchExpr];
    _appendCommonSearchFilters(
      where,
      args,
      conversationId: conversationId,
      role: role,
      toolName: toolName,
      errorsOnly: errorsOnly,
      includeToolResults: includeToolResults,
      includeInternal: includeInternal,
      excludeConversationIds: excludeConversationIds,
      afterMs: afterMs,
      beforeMs: beforeMs,
    );
    final String orderSql = switch (sort) {
      'newest' =>
        'ORDER BY COALESCE(NULLIF(json_extract(m.payload, \'\$.createdMs\'), 0), json_extract(c.payload, \'\$.updatedMs\'), 0) DESC, rank',
      'oldest' =>
        'ORDER BY COALESCE(NULLIF(json_extract(m.payload, \'\$.createdMs\'), 0), json_extract(c.payload, \'\$.createdMs\'), 0) ASC, rank',
      _ => 'ORDER BY rank, m.position DESC',
    };
    try {
      final rows = _database.select(
        r'''SELECT m.conversation_id,
          COALESCE(json_extract(c.payload, '$.title'), '') AS title,
          COALESCE(json_extract(c.payload, '$.updatedMs'), 0) AS updatedMs,
          m.position,
          json_extract(m.payload, '$.role') AS role,
          CASE WHEN ? OR json_extract(m.payload, '$.role') != 'tool'
            THEN json_extract(m.payload, '$.content') END AS content,
          json_extract(m.payload, '$.createdMs') AS createdMs,
          json_extract(m.payload, '$.toolName') AS toolName,
          json_extract(m.payload, '$.toolCallId') AS toolCallId,
          json_extract(m.payload, '$.toolCalls') AS calls,
          json_extract(m.payload, '$.isErrorNotice') AS notice,
          json_extract(m.payload, '$.providerMetadata.exitCode') AS exitCode,
        '''
        ' $_historyErrorSql AS failed, rank '
        'FROM $table '
        'JOIN messages m ON m.rowid = $table.rowid '
        'JOIN conversations c ON c.id = m.conversation_id '
        'WHERE ${where.join(' AND ')} '
        '$orderSql LIMIT ?',
        <Object?>[...args, scanLimit],
      );
      return [
        for (final row in rows)
          _decodeHitRow(row, query.terms, rank: (row['rank'] as num?)?.toDouble() ?? 0),
      ];
    } catch (_) {
      return const [];
    }
  }

  List<ConversationMessageHit> _runLikeSearch(
    _SanitizedQuery query, {
    required String? conversationId,
    required String? role,
    required String? toolName,
    required bool errorsOnly,
    required bool includeToolResults,
    required bool includeToolArguments,
    required bool includeInternal,
    required Set<String> excludeConversationIds,
    required int? afterMs,
    required int? beforeMs,
    required String sort,
    required int scanLimit,
  }) {
    final where = <String>[];
    final args = <Object?>[includeToolResults ? 1 : 0];
    final termClauses = <String>[];
    for (final rawTerm in query.terms) {
      final term = rawTerm.replaceAll('*', '');
      if (term.isEmpty) continue;
      final pattern = '%${_escapeLike(term)}%';
      final fields = <String>[
        if (includeToolResults)
          r"COALESCE(json_extract(m.payload, '$.content'), '') LIKE ? ESCAPE '\'"
        else
          r"(COALESCE(json_extract(m.payload, '$.role'), '') != 'tool' AND COALESCE(json_extract(m.payload, '$.content'), '') LIKE ? ESCAPE '\')",
        r"COALESCE(json_extract(m.payload, '$.toolName'), '') LIKE ? ESCAPE '\'",
        if (includeToolArguments)
          r"COALESCE(json_extract(m.payload, '$.toolCalls'), '') LIKE ? ESCAPE '\'",
      ];
      termClauses.add('(${fields.join(' OR ')})');
      for (var i = 0; i < fields.length; i++) {
        args.add(pattern);
      }
    }
    if (termClauses.isEmpty) return const [];
    final bool hasOr = RegExp(r'\bOR\b', caseSensitive: false).hasMatch(query.ftsQuery);
    where.add('(${termClauses.join(hasOr ? ' OR ' : ' AND ')})');
    _appendCommonSearchFilters(
      where,
      args,
      conversationId: conversationId,
      role: role,
      toolName: toolName,
      errorsOnly: errorsOnly,
      includeToolResults: includeToolResults,
      includeInternal: includeInternal,
      excludeConversationIds: excludeConversationIds,
      afterMs: afterMs,
      beforeMs: beforeMs,
    );
    final String orderSql = switch (sort) {
      'oldest' =>
        'ORDER BY COALESCE(NULLIF(json_extract(m.payload, \'\$.createdMs\'), 0), json_extract(c.payload, \'\$.createdMs\'), 0) ASC, m.position ASC',
      _ =>
        'ORDER BY COALESCE(NULLIF(json_extract(m.payload, \'\$.createdMs\'), 0), json_extract(c.payload, \'\$.updatedMs\'), 0) DESC, m.position DESC',
    };
    final rows = _database.select(
      r'''SELECT m.conversation_id,
        COALESCE(json_extract(c.payload, '$.title'), '') AS title,
        COALESCE(json_extract(c.payload, '$.updatedMs'), 0) AS updatedMs,
        m.position,
        json_extract(m.payload, '$.role') AS role,
        CASE WHEN ? OR json_extract(m.payload, '$.role') != 'tool'
          THEN json_extract(m.payload, '$.content') END AS content,
        json_extract(m.payload, '$.createdMs') AS createdMs,
        json_extract(m.payload, '$.toolName') AS toolName,
        json_extract(m.payload, '$.toolCallId') AS toolCallId,
        json_extract(m.payload, '$.toolCalls') AS calls,
        json_extract(m.payload, '$.isErrorNotice') AS notice,
        json_extract(m.payload, '$.providerMetadata.exitCode') AS exitCode,
      '''
      ' $_historyErrorSql AS failed '
      'FROM messages m '
      'JOIN conversations c ON c.id = m.conversation_id '
      'WHERE ${where.join(' AND ')} '
      '$orderSql LIMIT ?',
      <Object?>[...args, scanLimit],
    );
    return [for (final row in rows) _decodeHitRow(row, query.terms, rank: 0)];
  }

  void _appendCommonSearchFilters(
    List<String> where,
    List<Object?> args, {
    required String? conversationId,
    required String? role,
    required String? toolName,
    required bool errorsOnly,
    required bool includeToolResults,
    required bool includeInternal,
    required Set<String> excludeConversationIds,
    required int? afterMs,
    required int? beforeMs,
  }) {
    if (conversationId != null) {
      where.add('m.conversation_id = ?');
      args.add(conversationId);
    } else if (!includeInternal) {
      where.add("instr(m.conversation_id, '--sub--') = 0");
      where.add("m.conversation_id NOT LIKE 'team:%'");
    }
    if (excludeConversationIds.isNotEmpty) {
      final placeholders = List.filled(excludeConversationIds.length, '?').join(',');
      where.add('m.conversation_id NOT IN ($placeholders)');
      args.addAll(excludeConversationIds);
    }
    if (role != null) {
      where.add(r"json_extract(m.payload, '$.role') = ?");
      args.add(role);
    } else if (!includeToolResults) {
      where.add(r"COALESCE(json_extract(m.payload, '$.role'), '') != 'tool'");
    }
    if (toolName != null) {
      where.add(
        r"(json_extract(m.payload, '$.toolName') = ? OR EXISTS ("
        r"SELECT 1 FROM json_each(m.payload, '$.toolCalls') c "
        r"WHERE json_extract(c.value, '$.name') = ?))",
      );
      args
        ..add(toolName)
        ..add(toolName);
    }
    if (errorsOnly) where.add(_historyErrorSql);
    if (afterMs != null) {
      where.add(
        r"COALESCE(NULLIF(json_extract(m.payload, '$.createdMs'), 0), json_extract(c.payload, '$.createdMs'), 0) >= ?",
      );
      args.add(afterMs);
    }
    if (beforeMs != null) {
      where.add(
        r"COALESCE(NULLIF(json_extract(m.payload, '$.createdMs'), 0), json_extract(c.payload, '$.createdMs'), 0) < ?",
      );
      args.add(beforeMs);
    }
  }

  ConversationMessageHit _decodeHitRow(
    Row row,
    List<String> terms, {
    required double rank,
  }) {
    final record = _decodeHistoryRow(row);
    final id = row['conversation_id'] as String;
    return ConversationMessageHit(
      conversationId: id,
      conversationTitle: row['title'] as String? ?? '',
      conversationUpdatedMs: (row['updatedMs'] as num?)?.toInt() ?? 0,
      position: record.position,
      message: record.message,
      isError: record.isError,
      isInternal: isInternalConversationId(id),
      rank: rank,
      matchedTerms: [for (final t in terms) t.replaceAll('*', '')]
          .where((t) => t.isNotEmpty)
          .toList(growable: false),
    );
  }

  /// 仅当命中词落在未授权的工具参数/正文且可见字段无匹配时拦截，避免借搜索试探隐藏字段，
  /// 同时保留 FTS5 的拉丁变音符号折叠命中（如 `cafe` 匹配 `Café`）。
  static bool _passesVisibilityGuard(
    AssistantMessage message,
    List<String> terms, {
    required bool includeToolResults,
    required bool includeToolArguments,
  }) {
    if (terms.isEmpty) return true;
    final bool hasHiddenArgs = !includeToolArguments && message.toolCalls.isNotEmpty;
    final bool hasHiddenToolBody =
        !includeToolResults && message.role == AssistantRole.tool;
    if (!hasHiddenArgs && !hasHiddenToolBody) return true;
    final visible = StringBuffer();
    if (!hasHiddenToolBody) visible.writeln(message.content);
    if (message.toolName.isNotEmpty) visible.writeln(message.toolName);
    for (final call in message.toolCalls) {
      visible.writeln(call.name);
    }
    final hidden = StringBuffer();
    if (hasHiddenToolBody) hidden.writeln(message.content);
    if (hasHiddenArgs) {
      for (final call in message.toolCalls) {
        hidden.writeln(call.argumentsText);
      }
    }
    final visText = visible.toString().toLowerCase();
    final hidText = hidden.toString().toLowerCase();
    final bool matchesVisible = terms.any((raw) {
      final t = raw.replaceAll('*', '').toLowerCase();
      return t.isNotEmpty && visText.contains(t);
    });
    if (matchesVisible) return true;
    final bool matchesHidden = terms.any((raw) {
      final t = raw.replaceAll('*', '').toLowerCase();
      return t.isNotEmpty && hidText.contains(t);
    });
    return !matchesHidden;
  }
}

class _SanitizedQuery {
  const _SanitizedQuery({
    required this.ftsQuery,
    required this.terms,
    required this.canRelaxToOr,
    required this.relaxedOrQuery,
  });

  final String ftsQuery;
  final List<String> terms;
  final bool canRelaxToOr;
  final String? relaxedOrQuery;
}

_SanitizedQuery _sanitizeQuery(String raw) {
  String text = raw.length > _maxSearchQueryChars
      ? raw.substring(0, _maxSearchQueryChars)
      : raw;
  final phrases = <String>[];
  text = text.replaceAllMapped(_quotedPhrasePattern, (match) {
    final inner = match.group(0)!.substring(1, match.group(0)!.length - 1).trim();
    if (inner.isEmpty) return ' ';
    phrases.add(inner);
    return ' __PHRASE_${phrases.length - 1}__ ';
  });
  text = text.replaceAll(_ftsSpecialChars, ' ');
  final rawTokens = text.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
  final tokens = <String>[];
  final terms = <String>[];
  var hasExplicitOrOrNot = false;

  for (final rawToken in rawTokens) {
    final placeholder = RegExp(r'^__PHRASE_(\d+)__$').firstMatch(rawToken);
    if (placeholder != null) {
      final phrase = phrases[int.parse(placeholder.group(1)!)];
      tokens.add('"${phrase.replaceAll('"', '""')}"');
      terms.add(phrase);
      continue;
    }
    if (_ftsOperators.hasMatch(rawToken)) {
      final op = rawToken.toUpperCase();
      if (op == 'OR' || op == 'NOT') hasExplicitOrOrNot = true;
      tokens.add(op);
      continue;
    }
    var cleaned = rawToken.replaceAll(RegExp(r'\*+'), '*').replaceFirst(RegExp(r'^\*+'), '');
    if (_cjkPattern.hasMatch(cleaned)) {
      cleaned = cleaned.replaceFirst(RegExp(r'\*+$'), '');
    }
    if (cleaned.isEmpty) continue;
    final unstarred = cleaned.replaceAll('*', '');
    if (unstarred.isEmpty) continue;
    if (_joinedWordPattern.hasMatch(unstarred)) {
      tokens.add('"${unstarred.replaceAll('"', '""')}"');
    } else {
      tokens.add(cleaned);
    }
    terms.add(unstarred);
  }

  while (tokens.isNotEmpty && _ftsOperators.hasMatch(tokens.first)) {
    tokens.removeAt(0);
  }
  while (tokens.isNotEmpty && _ftsOperators.hasMatch(tokens.last)) {
    tokens.removeLast();
  }
  final ftsQuery = tokens.join(' ');
  final units = [
    for (final t in tokens)
      if (!_ftsOperators.hasMatch(t)) t,
  ];
  final canRelax = units.length >= 2 && !hasExplicitOrOrNot;
  return _SanitizedQuery(
    ftsQuery: ftsQuery,
    terms: terms.toSet().toList(growable: false),
    canRelaxToOr: canRelax,
    relaxedOrQuery: canRelax ? units.join(' OR ') : null,
  );
}

String _quoteFtsTokens(List<String> terms, String sanitizedFtsQuery) {
  final parts = <String>[];
  final tokenPattern = RegExp(r'"[^"]*"|\S+');
  for (final match in tokenPattern.allMatches(sanitizedFtsQuery)) {
    final tok = match.group(0)!;
    if (_ftsOperators.hasMatch(tok)) {
      parts.add(tok.toUpperCase());
      continue;
    }
    final stripped = tok.startsWith('"') && tok.endsWith('"')
        ? tok.substring(1, tok.length - 1).replaceAll('""', '"')
        : tok.replaceAll('*', '');
    if (stripped.isEmpty) continue;
    parts.add('"${stripped.replaceAll('"', '""')}"');
  }
  if (parts.isEmpty) {
    return terms.map((t) => '"${t.replaceAll('"', '""')}"').join(' ');
  }
  return parts.join(' ');
}

String _escapeLike(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll('%', r'\%')
    .replaceAll('_', r'\_');
