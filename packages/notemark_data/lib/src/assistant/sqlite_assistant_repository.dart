import 'dart:convert';
import 'dart:math' as math;

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show Row, ResultSet;

import '../database/database.dart';
import 'sqlite_assistant_memory_store.dart';

part 'sqlite_assistant_search.dart';

/// 会话与消息存储。会话/消息主体以 JSON payload 落库。
class SqliteAssistantRepository {
  SqliteAssistantRepository(this._database);

  final NotemarkDatabase _database;

  Future<List<AssistantConversation>> listConversations({
    int limit = 100,
    int offset = 0,
    String query = '',
  }) async {
    final filter = query.isEmpty
        ? ''
        : r"WHERE instr(lower(json_extract(payload, '$.title')), lower(?)) > 0";
    final ResultSet rows = _database.select(
      'SELECT id, payload FROM conversations $filter '
      'ORDER BY position DESC, id LIMIT ? OFFSET ?',
      <Object?>[if (query.isNotEmpty) query, limit, offset],
    );
    return <AssistantConversation>[
      for (final Row row in rows)
        AssistantConversation.fromJson(
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
        ),
    ];
  }

  Future<AssistantConversation> createConversation({
    required String id,
    required String title,
    required int nowMs,
    String workspaceDirectory = '',
    String projectId = '',
    String initialDraft = '',
    String providerProfileId = '',
    String reasoningEffort = '',
  }) async {
    final AssistantConversation conversation = AssistantConversation(
      id: id,
      title: title,
      createdMs: nowMs,
      updatedMs: nowMs,
      workspaceDirectory: workspaceDirectory,
      projectId: projectId,
      initialDraft: initialDraft,
      providerProfileId: providerProfileId,
      reasoningEffort: reasoningEffort,
    );
    _database.transaction(() {
      final ResultSet maxRows = _database.select(
        'SELECT COALESCE(MAX(position), 0) AS p FROM conversations',
      );
      final int position = (maxRows.first['p'] as int) + 1;
      _database.execute(
        'INSERT INTO conversations(id, position, payload) VALUES (?,?,?)',
        <Object?>[id, position, jsonEncode(conversation.toJson())],
      );
    });
    return conversation;
  }

  Future<AssistantConversation?> findConversation(String id) async {
    final ResultSet rows = _database.select(
      'SELECT payload FROM conversations WHERE id=?',
      <Object?>[id],
    );
    if (rows.isEmpty) {
      return null;
    }
    return AssistantConversation.fromJson(
      jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>,
    );
  }

  Future<List<AssistantMessage>> listMessages(String conversationId) async {
    final ResultSet rows = _database.select(
      'SELECT payload FROM messages WHERE conversation_id=? ORDER BY position ASC',
      <Object?>[conversationId],
    );
    return <AssistantMessage>[
      for (final Row row in rows)
        AssistantMessage.fromJson(
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
        ),
    ];
  }

  /// 按原始消息位置分页，仅读取历史工具需要的字段。过滤后的偏移不等于位置。
  Future<List<({int position, AssistantMessage message, bool isError})>>
  listHistoryMessages(
    String conversationId, {
    required int limit,
    required int offset,
    String? role,
    String? toolName,
    String? toolCallId,
    bool errorsOnly = false,
    bool includeToolResults = false,
  }) async {
    final filters = <String>['conversation_id = ?'];
    final args = <Object?>[conversationId];
    if (role != null) {
      filters.add(r"json_extract(payload, '$.role') = ?");
      args.add(role);
    }
    if (toolName != null || toolCallId != null) {
      // 多个约束必须命中同一次调用，不能分别匹配并行调用的不同成员。
      final result = <String>[];
      final call = <String>[];
      if (toolName != null) {
        result.add(r"json_extract(payload, '$.toolName') = ?");
        call.add(r"json_extract(c.value, '$.name') = ?");
      }
      if (toolCallId != null) {
        result.add(r"json_extract(payload, '$.toolCallId') = ?");
        call.add(r"json_extract(c.value, '$.id') = ?");
      }
      filters.add(
        "((${result.join(' AND ')}) OR EXISTS ("
        r"SELECT 1 FROM json_each(payload, '$.toolCalls') c "
        "WHERE ${call.join(' AND ')}))",
      );
      for (var i = 0; i < 2; i++) {
        if (toolName != null) args.add(toolName);
        if (toolCallId != null) args.add(toolCallId);
      }
    }
    const error = r'''
      (json_extract(payload, '$.isErrorNotice') = 1 OR
        (json_extract(payload, '$.role') = 'tool' AND
          (json_extract(payload, '$.providerMetadata.isError') = 1 OR
            CASE WHEN json_valid(json_extract(payload, '$.content')) THEN
              json_type(json_extract(payload, '$.content'), '$.ok') = 'false'
              OR json_type(json_extract(payload, '$.content'), '$.isError') = 'true'
            END)))''';
    if (errorsOnly) filters.add(error);
    final rows = _database.select(
      r'''SELECT position, json_extract(payload, '$.role') AS role,
        CASE WHEN ? OR json_extract(payload, '$.role') != 'tool'
          THEN json_extract(payload, '$.content') END AS content,
        json_extract(payload, '$.createdMs') AS createdMs,
        json_extract(payload, '$.toolName') AS toolName,
        json_extract(payload, '$.toolCallId') AS toolCallId,
        json_extract(payload, '$.toolCalls') AS calls,
        json_extract(payload, '$.isErrorNotice') AS notice,
        json_extract(payload, '$.providerMetadata.exitCode') AS exitCode,
      '''
      " $error AS failed FROM messages WHERE ${filters.join(' AND ')} "
      'ORDER BY position LIMIT ? OFFSET ?',
      [includeToolResults ? 1 : 0, ...args, limit, offset],
    );
    return [
      for (final row in rows)
        (
          position: row['position'] as int,
          message: AssistantMessage.fromJson({
            'role': row['role'],
            'content': row['content'],
            'createdMs': row['createdMs'],
            'toolName': row['toolName'],
            'toolCallId': row['toolCallId'],
            if (row['calls'] != null)
              'toolCalls': jsonDecode(row['calls'] as String),
            'isErrorNotice': row['notice'] == 1,
            'providerMetadata': {'exitCode': row['exitCode']},
          }),
          isError: row['failed'] == 1,
        ),
    ];
  }

  /// 逐条消息的用量样本：只取会话标识、模型名与四个 token 字段。
  ///
  /// 会话正文可能很大，因此 token 字段由 SQLite 的 `json_extract` 直接取出，
  /// 不解码 payload；JOIN 会话表保证统计范围与 [listConversations] 一致。
  Future<List<AssistantUsageSample>> listUsageSamples() async {
    final ResultSet rows = _database.select(
      'SELECT m.conversation_id AS conversation_id, '
      "json_extract(m.payload, '\$.model') AS model, "
      "json_extract(m.payload, '\$.promptTokens') AS prompt_tokens, "
      "json_extract(m.payload, '\$.completionTokens') AS completion_tokens, "
      "json_extract(m.payload, '\$.cachedTokens') AS cached_tokens, "
      "json_extract(m.payload, '\$.cacheWriteTokens') AS cache_write_tokens "
      'FROM messages m JOIN conversations c ON c.id = m.conversation_id',
    );
    return <AssistantUsageSample>[
      for (final Row row in rows)
        AssistantUsageSample(
          conversationId: row['conversation_id'] as String? ?? '',
          model: row['model'] as String? ?? '',
          promptTokens: _tokenCount(row['prompt_tokens']),
          completionTokens: _tokenCount(row['completion_tokens']),
          cachedTokens: _tokenCount(row['cached_tokens']),
          cacheWriteTokens: _tokenCount(row['cache_write_tokens']),
        ),
    ];
  }

  /// `json_extract` 取到的 token 值：缺失或不是数字时按 0 计。
  static int _tokenCount(Object? value) => value is num ? value.toInt() : 0;

  Future<void> appendMessage(
    String conversationId,
    AssistantMessage message, {
    required int nowMs,
  }) async {
    _database.transaction(() {
      final ResultSet maxRows = _database.select(
        'SELECT COALESCE(MAX(position), 0) AS p FROM messages WHERE conversation_id=?',
        <Object?>[conversationId],
      );
      final int position = (maxRows.first['p'] as int) + 1;
      _database.execute(
        'INSERT INTO messages(conversation_id, position, payload) VALUES (?,?,?)',
        <Object?>[conversationId, position, jsonEncode(message.toJson())],
      );
      final AssistantConversation? conversation =
          _readConversationInTransaction(conversationId);
      if (conversation != null) {
        _database.execute(
          'UPDATE conversations SET payload=? WHERE id=?',
          <Object?>[
            jsonEncode(
              conversation
                  .copyWith(
                    updatedMs: nowMs,
                    initialDraft: message.role == AssistantRole.user
                        ? ''
                        : null,
                  )
                  .toJson(),
            ),
            conversationId,
          ],
        );
      }
    });
  }

  AssistantConversation? _readConversationInTransaction(String id) {
    final ResultSet rows = _database.select(
      'SELECT payload FROM conversations WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty
        ? null
        : AssistantConversation.fromJson(
            jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>,
          );
  }

  /// 删除指定会话里 `createdMs` 命中集合的消息；返回删除数量。
  ///
  /// 用于失败的回合重试时清掉残留的不完整回复与提示条，避免历史里留下垃圾。
  /// 仅按消息自身的时间戳匹配，不动其它消息。
  Future<int> deleteMessages(String conversationId, Set<int> createdMs) async {
    if (createdMs.isEmpty) return 0;
    final ResultSet rows = _database.select(
      'SELECT position, payload FROM messages WHERE conversation_id=? ORDER BY position ASC',
      <Object?>[conversationId],
    );
    final List<int> positions = <int>[];
    for (final Row row in rows) {
      final AssistantMessage message = AssistantMessage.fromJson(
        jsonDecode(row['payload'] as String) as Map<String, dynamic>,
      );
      if (createdMs.contains(message.createdMs)) {
        positions.add(row['position'] as int);
      }
    }
    if (positions.isEmpty) return 0;
    _database.transaction(() {
      for (final int position in positions) {
        _database.execute(
          'DELETE FROM messages WHERE conversation_id=? AND position=?',
          <Object?>[conversationId, position],
        );
      }
    });
    return positions.length;
  }

  Future<void> saveAgentRun(
    String id,
    String conversationId,
    Map<String, dynamic> payload,
  ) async {
    _database.execute(
      'INSERT INTO assistant_agent_runs(id,conversation_id,payload) VALUES (?,?,?) '
      'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
      <Object?>[id, conversationId, jsonEncode(payload)],
    );
  }

  Future<List<Map<String, dynamic>>> agentRuns(String conversationId) async =>
      <Map<String, dynamic>>[
        for (final Row row in _database.select(
          'SELECT payload FROM assistant_agent_runs WHERE conversation_id=? ORDER BY rowid',
          <Object?>[conversationId],
        ))
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
      ];

  Future<void> renameConversation(
    String id,
    String title, {
    required int nowMs,
  }) async {
    final AssistantConversation? conversation = await findConversation(id);
    if (conversation == null) {
      return;
    }
    _database.execute(
      'UPDATE conversations SET payload=? WHERE id=?',
      <Object?>[
        jsonEncode(
          conversation.copyWith(title: title, updatedMs: nowMs).toJson(),
        ),
        id,
      ],
    );
  }

  Future<void> updateConversation(AssistantConversation conversation) async {
    _database.execute(
      'UPDATE conversations SET payload=? WHERE id=?',
      <Object?>[jsonEncode(conversation.toJson()), conversation.id],
    );
  }

  /// 删除会话，并级联删除它的全部记忆与外围数据。
  ///
  /// 记忆级联范围由 [SqliteAssistantMemoryStore.deleteConversationsMemory] 处理：
  /// 主会话、它的子代理子会话（`<主会话>--sub--<子代理>`）以及挂在该会话上的
  /// 团队成员独立会话（`team:<团队 id>:<成员 id>`）。团队成员会话从团队表反查，
  /// 因此团队仍在时会话删除同样清掉成员记忆。
  ///
  /// 消息与会话行按同一范围删除：用量统计从现存会话的消息聚合，会话删掉时它的
  /// 用量也随之消失，不会留下只能被统计看到的孤儿消息。
  Future<void> deleteConversation(String id) async {
    // 安全删除：本条及后续会话删除会在提交时覆写空闲页，避免消息内容
    // 只做逻辑删除后仍可从数据库文件里恢复。
    _database.execute('PRAGMA secure_delete = ON');
    final Set<String> sessionIds = <String>{
      id,
      for (final Row row in _database.select(
        'SELECT m.conversation_id AS conversation_id FROM team_members m '
        'JOIN team_rows t ON t.id = m.team_id WHERE t.lead_conversation_id=?',
        <Object?>[id],
      ))
        if ((row['conversation_id'] as String?)?.trim().isNotEmpty ?? false)
          (row['conversation_id'] as String).trim(),
      for (final Row row in _database.select(
        "SELECT id FROM conversations WHERE id LIKE ? ESCAPE '\\'",
        <Object?>[
          '${id.replaceAllMapped(RegExp(r'([\\%_])'), (Match match) => '\\${match[1]}')}'
              '$assistantSubAgentSessionSeparator%',
        ],
      ))
        row['id'] as String,
    };
    await SqliteAssistantMemoryStore(_database)
        .deleteConversationsMemory(sessionIds);
    _database.transaction(() {
      for (final String sessionId in sessionIds) {
        _database.execute(
          'DELETE FROM turn_previews WHERE conversation_id=?',
          <Object?>[sessionId],
        );
        _database.execute(
          'DELETE FROM assistant_agent_runs WHERE conversation_id=?',
          <Object?>[sessionId],
        );
        _database.execute(
          'DELETE FROM messages WHERE conversation_id=?',
          <Object?>[sessionId],
        );
        _database.execute('DELETE FROM conversations WHERE id=?', <Object?>[
          sessionId,
        ]);
      }
    });
  }
}
