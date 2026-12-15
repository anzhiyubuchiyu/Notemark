import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 记忆图谱存储：接入 `learning_records` 与 `turn_previews.memory_payload`。
class SqliteAssistantMemoryStore {
  SqliteAssistantMemoryStore(this._database);

  final NotemarkDatabase _database;

  static const String _userId = 'local';

  Future<void> write(AssistantMemoryRecord record) async {
    _database.execute(
      'INSERT OR REPLACE INTO learning_records('
      'id, content_id, user_id, parent_id, shared, deleted, created_ms, payload'
      ') VALUES (?,?,?,?,?,?,?,?)',
      <Object?>[
        record.id,
        record.conversationId,
        _userId,
        null,
        0,
        0,
        record.createdMs,
        jsonEncode(record.toJson()),
      ],
    );
  }

  /// 运行时记忆的幂等写入：同 id 已存在时不覆盖，保留首次写入及人工归属。
  Future<AssistantMemoryRecord> writeOnce(AssistantMemoryRecord record) async {
    _database.execute(
      'INSERT OR IGNORE INTO learning_records('
      'id, content_id, user_id, parent_id, shared, deleted, created_ms, payload'
      ') VALUES (?,?,?,?,?,?,?,?)',
      <Object?>[
        record.id,
        record.conversationId,
        _userId,
        null,
        0,
        0,
        record.createdMs,
        jsonEncode(record.toJson()),
      ],
    );
    return (await read(record.id)) ?? record;
  }

  Future<AssistantMemoryRecord?> read(String id) async {
    final ResultSet rows = _database.select(
      'SELECT payload FROM learning_records WHERE id=? AND deleted=0',
      <Object?>[id],
    );
    return rows.isEmpty
        ? null
        : AssistantMemoryRecord.fromJson(
            jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>,
          );
  }

  /// 按关键词、会话与模块范围检索；当前轮的新增消息始终排除在证据之外。
  ///
  /// 会话范围按归属会话展开：查询主会话时，绑定在它子代理子会话上的记忆一起返回。
  Future<List<AssistantMemoryRecord>> search({
    required String query,
    Set<AssistantMemoryKind>? kinds,
    int limit = 20,
    int offset = 0,
    String order = 'score',
    String? conversationId,
    String? projectId,
    String? module,
    String? excludeTurnId,
    Set<String> excludeRecordIds = const <String>{},
  }) async => (await searchMatches(
    query: query,
    kinds: kinds,
    limit: limit,
    offset: offset,
    order: order,
    conversationId: conversationId,
    projectId: projectId,
    module: module,
    excludeTurnId: excludeTurnId,
    excludeRecordIds: excludeRecordIds,
  )).map((AssistantMemorySearchMatch match) => match.record).toList();

  Future<List<AssistantMemorySearchMatch>> searchMatches({
    required String query,
    Set<AssistantMemoryKind>? kinds,
    int limit = 20,
    int offset = 0,
    String order = 'score',
    String? conversationId,
    String? projectId,
    String? module,
    String? excludeTurnId,
    Set<String> excludeRecordIds = const <String>{},
  }) async {
    if (limit == 0) return <AssistantMemorySearchMatch>[];
    final List<String> terms = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((String term) => term.isNotEmpty)
        .toSet()
        .toList();
    final List<String> softTerms = _softTerms(terms);
    final List<AssistantMemoryRecord> records = <AssistantMemoryRecord>[
      for (final Row row in _database.select(
        'SELECT payload FROM learning_records WHERE deleted=0',
      ))
        AssistantMemoryRecord.fromJson(
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
        ),
    ];
    if (conversationId == null &&
        (kinds == null || kinds.contains(AssistantMemoryKind.module))) {
      final Set<String> projectModules = <String>{
        for (final AssistantMemoryRecord record in records)
          if (record.projectId == projectId) record.module,
      };
      for (final Row row in _database.select(
        "SELECT id,title,payload,updated_ms FROM learning_objects WHERE kind='collection' AND deleted=0",
      )) {
        final Map<String, dynamic> payload =
            jsonDecode(row['payload'] as String) as Map<String, dynamic>;
        final String name =
            payload['name'] as String? ?? row['title'] as String? ?? '';
        if (projectId != null &&
            !projectModules.any((String path) => _inModule(path, name))) {
          continue;
        }
        records.add(
          AssistantMemoryRecord(
            id: row['id'] as String,
            conversationId: '',
            kind: AssistantMemoryKind.module,
            module: name,
            text: name,
            createdMs: (row['updated_ms'] as num?)?.toInt() ?? 0,
            projectId: projectId ?? '',
          ),
        );
      }
    }
    final List<AssistantMemorySearchMatch> exactMatches =
        <AssistantMemorySearchMatch>[];
    final List<AssistantMemorySearchMatch> softMatches =
        <AssistantMemorySearchMatch>[];
    for (final AssistantMemoryRecord record in records) {
      if (excludeRecordIds.contains(record.id) ||
          (excludeTurnId != null &&
              excludeTurnId.isNotEmpty &&
              record.turnId == excludeTurnId)) {
        continue;
      }
      if (kinds != null && !kinds.contains(record.kind)) continue;
      if (conversationId != null &&
          (record.kind == AssistantMemoryKind.module ||
              memoryConversationOwnerId(record.conversationId) !=
                  conversationId)) {
        continue;
      }
      if (projectId != null && record.projectId != projectId) continue;
      if (module != null &&
          module.isNotEmpty &&
          !_inModule(record.module, module)) {
        continue;
      }
      final Map<String, String> fields = <String, String>{
        'text': record.text,
        'module': record.module,
        'conversationId': record.conversationId,
        'objectRefs': record.objectRefs.join(' '),
      };
      final bool exactHit =
          terms.isEmpty ||
          terms.every(
            (String term) => fields.values.any(
              (String value) => value.toLowerCase().contains(term),
            ),
          );
      var softHitCount = 0;
      if (!exactHit) {
        softHitCount = softTerms
            .where(
              (String term) => fields.values.any(
                (String value) => value.toLowerCase().contains(term),
              ),
            )
            .length;
        if (softTerms.isEmpty ||
            softHitCount < 2 ||
            softHitCount / softTerms.length < 0.3) {
          continue;
        }
      }
      final List<String> matchTerms = exactHit ? terms : softTerms;
      final List<String> matchedFields = <String>[
        for (final MapEntry<String, String> field in fields.entries)
          if (matchTerms.any(
            (String term) => field.value.toLowerCase().contains(term),
          ))
            field.key,
      ];
      final String snippetField =
          matchedFields.contains('text') || matchedFields.isEmpty
          ? 'text'
          : matchedFields.first;
      final String source = fields[snippetField]!;
      final int first = matchTerms.isEmpty
          ? 0
          : matchTerms
                .map((String term) => source.toLowerCase().indexOf(term))
                .where((int index) => index >= 0)
                .fold<int>(source.length, (int a, int b) => a < b ? a : b);
      final List<int> characters = source.runes.toList();
      final int firstRune = source.substring(0, first).runes.length;
      final int start = firstRune > 60 ? firstRune - 60 : 0;
      final int end = start + 240 < characters.length
          ? start + 240
          : characters.length;
      final int score = terms.isEmpty
          ? 0
          : exactHit
          ? matchedFields.length * 10 + terms.length
          : matchedFields.length * 10 + softHitCount;
      final AssistantMemorySearchMatch match = AssistantMemorySearchMatch(
        record: record,
        score: score,
        matchedFields: matchedFields,
        matchedTerms: matchTerms,
        snippetField: snippetField,
        snippet:
            '${start > 0 ? '…' : ''}${String.fromCharCodes(characters.sublist(start, end))}${end < characters.length ? '…' : ''}',
      );
      if (exactHit) {
        exactMatches.add(match);
      } else {
        softMatches.add(match);
      }
    }
    final List<AssistantMemorySearchMatch> matches = exactMatches.isNotEmpty
        ? exactMatches
        : softMatches;
    matches.sort((AssistantMemorySearchMatch a, AssistantMemorySearchMatch b) {
      final int score = order == 'recent' ? 0 : b.score.compareTo(a.score);
      if (score != 0) return score;
      final int time = b.record.createdMs.compareTo(a.record.createdMs);
      return time == 0 ? a.record.id.compareTo(b.record.id) : time;
    });
    final Iterable<AssistantMemorySearchMatch> page = matches.skip(
      offset < 0 ? 0 : offset,
    );
    return (limit < 0 ? page : page.take(limit)).toList();
  }

  /// 中文查询拆成双字滑窗，用于整句未命中时的相关性回退；英文保持整词。
  static List<String> _softTerms(List<String> terms) {
    final Set<String> result = <String>{};
    for (final String term in terms) {
      final List<int> runes = term.runes.toList();
      final bool hasCjk = runes.any(_isCjk);
      if (!hasCjk) {
        result.add(term);
        continue;
      }
      final List<int> cleaned = <int>[
        for (final int rune in runes)
          if (_isCjk(rune) || _isAsciiWordRune(rune)) rune,
      ];
      if (cleaned.length <= 2) {
        if (cleaned.isNotEmpty) {
          result.add(String.fromCharCodes(cleaned));
        }
        continue;
      }
      for (var index = 0; index + 1 < cleaned.length; index++) {
        result.add(String.fromCharCodes(cleaned.sublist(index, index + 2)));
      }
    }
    return result.toList();
  }

  static bool _isCjk(int rune) =>
      (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0xF900 && rune <= 0xFAFF);

  static bool _isAsciiWordRune(int rune) =>
      (rune >= 0x30 && rune <= 0x39) ||
      (rune >= 0x41 && rune <= 0x5A) ||
      (rune >= 0x61 && rune <= 0x7A);

  static bool _inModule(String path, String module) {
    final String normalized = path.replaceAll('\\', '/').toLowerCase();
    final String prefix = module
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    return normalized == prefix || normalized.startsWith('$prefix/');
  }

  /// 批量删除多个会话（各自展开子代理子会话）绑定的记忆与轮次记忆。
  ///
  /// 记忆行按物理删除处理：读路径的 `deleted=0` 过滤与记忆检索都不会再看到，
  /// 同时清掉这些会话的 `turn_previews.memory_payload` 记忆行。返回删除的记忆条数。
  Future<int> deleteConversationsMemory(
    Iterable<String> conversationIds,
  ) async {
    final List<String> sessions = <String>{
      for (final String id in conversationIds)
        if (id.trim().isNotEmpty) id,
    }.toList();
    if (sessions.isEmpty) return 0;
    return _database.transaction(() {
      var deleted = 0;
      for (final String session in sessions) {
        final (String recordWhere, List<Object?> recordParams) = _recordWhere(
          session,
        );
        final ResultSet count = _database.select(
          'SELECT COUNT(*) AS c FROM learning_records WHERE $recordWhere',
          recordParams,
        );
        deleted += (count.first['c'] as num).toInt();
        _database.execute(
          'DELETE FROM learning_records WHERE $recordWhere',
          recordParams,
        );
        final (String turnWhere, List<Object?> turnParams) = _turnWhere(
          session,
        );
        _database.execute(
          "DELETE FROM turn_previews WHERE module='memory' AND ($turnWhere)",
          turnParams,
        );
      }
      return deleted;
    });
  }

  /// 会话记忆的匹配条件：写入时的 `content_id` 与 payload 里的会话 id 都算，
  /// 并覆盖子代理子会话前缀；历史记忆两个字段不一致时也不会漏删。
  static (String, List<Object?>) _recordWhere(String conversationId) {
    final String pattern =
        '${_escapeLike(conversationId)}$assistantSubAgentSessionSeparator%';
    return (
      r"content_id = ? OR content_id LIKE ? ESCAPE '\' "
          r"OR json_extract(payload,'$.conversationId') = ? "
          r"OR json_extract(payload,'$.conversationId') LIKE ? ESCAPE '\'",
      <Object?>[conversationId, pattern, conversationId, pattern],
    );
  }

  /// 轮次预览里属于记忆的行的匹配条件：会话本身与子代理子会话前缀。
  static (String, List<Object?>) _turnWhere(String conversationId) {
    final String pattern =
        '${_escapeLike(conversationId)}$assistantSubAgentSessionSeparator%';
    return (
      r"conversation_id = ? OR conversation_id LIKE ? ESCAPE '\'",
      <Object?>[conversationId, pattern],
    );
  }

  /// LIKE 模式里的字面值转义，避免会话 id 里的 `%`、`_` 被当成通配符。
  static String _escapeLike(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  /// 把本轮记忆挂到 `turn_previews.memory_payload`。
  Future<void> attachTurnMemory({
    required String conversationId,
    required String turnId,
    required String module,
    required Map<String, dynamic> payload,
  }) async {
    _database.execute(
      'INSERT OR REPLACE INTO turn_previews('
      'id, conversation_id, message_id, source_position, created_at, module, '
      'accepted, failed, top_level, search_text, payload, memory_payload, recent_payload'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        turnId,
        conversationId,
        turnId,
        0,
        DateTime.now().millisecondsSinceEpoch,
        'memory',
        0,
        0,
        1,
        module,
        '{}',
        jsonEncode(payload),
        '{}',
      ],
    );
  }
}
