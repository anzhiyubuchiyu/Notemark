import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 目标与工作清单存储。
///
/// 复用已建的 `turn_previews` 表：`module='goal'` 存目标，`module='worklist'`
/// 存工作清单。不新增表、不改动 schema。
class SqliteAssistantGoalStore {
  SqliteAssistantGoalStore(this._database);

  final NotemarkDatabase _database;

  static const String _goalModule = 'goal';
  static const String _worklistModule = 'worklist';

  Future<void> saveGoal(String conversationId, AssistantGoal goal) async =>
      _writeGoal(conversationId, goal);

  /// 同步写入一条目标；[saveGoal] 与销毁收尾共用同一份 SQL。
  void _writeGoal(String conversationId, AssistantGoal goal) {
    _database.execute(
      'INSERT OR REPLACE INTO turn_previews('
      'id, conversation_id, message_id, source_position, created_at, module, '
      'accepted, failed, top_level, search_text, payload, memory_payload, recent_payload'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        goal.id,
        conversationId,
        'goal',
        0,
        goal.createdMs,
        _goalModule,
        0,
        0,
        1,
        goal.title,
        jsonEncode(goal.toJson()),
        '{}',
        '{}',
      ],
    );
  }

  /// 当前进行中的目标。
  Future<AssistantGoal?> activeGoal(String conversationId) async {
    for (final AssistantGoal goal in await listGoals(conversationId)) {
      if (goal.isActive) {
        return goal;
      }
    }
    return null;
  }

  /// 带 CAS 的目标更新：读、比对 revision、写入在同一事务内完成。
  ///
  /// 返回更新后的目标；目标不存在或 revision 不匹配时返回 null，调用方据此
  /// 区分「冲突」与「未找到」。事务用 `BEGIN IMMEDIATE`，并发写不会都通过。
  Future<AssistantGoal?> updateGoalCas({
    required String conversationId,
    required String goalId,
    required int expectedRevision,
    required AssistantGoal Function(AssistantGoal current) transform,
  }) async {
    return _database.transaction(() {
      final ResultSet rows = _database.select(
        'SELECT payload FROM turn_previews '
        'WHERE conversation_id=? AND module=? AND id=?',
        <Object?>[conversationId, _goalModule, goalId],
      );
      if (rows.isEmpty) return null;
      final AssistantGoal current = AssistantGoal.fromJson(
        jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>,
      );
      if (current.revision != expectedRevision) return null;
      final AssistantGoal next = transform(current);
      _database.execute(
        'INSERT OR REPLACE INTO turn_previews('
        'id, conversation_id, message_id, source_position, created_at, module, '
        'accepted, failed, top_level, search_text, payload, memory_payload, recent_payload'
        ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
        <Object?>[
          next.id,
          conversationId,
          'goal',
          0,
          next.createdMs,
          _goalModule,
          0,
          0,
          1,
          next.title,
          jsonEncode(next.toJson()),
          '{}',
          '{}',
        ],
      );
      return next;
    });
  }

  /// 把所有仍在进行且允许自动续轮的目标标记为 disarmed。
  ///
  /// 同步执行：服务销毁时数据库连接随后就会关闭，不能留下未完成的异步写入。
  /// 只改 activation，不改变目标状态与已投入轮次。
  void disarmAllActive({int? nowMs}) {
    final int now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final ResultSet rows = _database.select(
      'SELECT conversation_id, payload FROM turn_previews WHERE module=?',
      <Object?>[_goalModule],
    );
    for (final Row row in rows) {
      final Object? decoded = jsonDecode(row['payload'] as String);
      if (decoded is! Map<String, dynamic>) continue;
      final AssistantGoal goal = AssistantGoal.fromJson(decoded);
      if (!goal.isActive || !goal.isArmed) continue;
      _writeGoal(
        row['conversation_id'] as String,
        goal.copyWith(
          activation: AssistantGoalActivation.disarmed,
          revision: goal.revision + 1,
          updatedMs: now,
        ),
      );
    }
  }

  Future<List<AssistantGoal>> listGoals(String conversationId) async {
    final ResultSet rows = _database.select(
      'SELECT payload FROM turn_previews '
      'WHERE conversation_id=? AND module=? ORDER BY created_at DESC',
      <Object?>[conversationId, _goalModule],
    );
    return <AssistantGoal>[
      for (final Row row in rows)
        AssistantGoal.fromJson(
          jsonDecode(row['payload'] as String) as Map<String, dynamic>,
        ),
    ];
  }

  Future<int> activeGoalCount(String conversationId) async {
    var count = 0;
    for (final AssistantGoal goal in await listGoals(conversationId)) {
      if (goal.isActive) {
        count++;
      }
    }
    return count;
  }

  Future<void> saveWorklist(
    String conversationId,
    AssistantWorklist worklist,
  ) async {
    _database.execute(
      'INSERT OR REPLACE INTO turn_previews('
      'id, conversation_id, message_id, source_position, created_at, module, '
      'accepted, failed, top_level, search_text, payload, memory_payload, recent_payload'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        'worklist:$conversationId',
        conversationId,
        'worklist',
        0,
        worklist.updatedMs,
        _worklistModule,
        0,
        0,
        1,
        worklist.items.map((AssistantWorkItem item) => item.title).join(' / '),
        jsonEncode(worklist.toJson()),
        '{}',
        '{}',
      ],
    );
  }

  /// 当前工作清单。
  Future<AssistantWorklist?> worklist(String conversationId) async {
    final ResultSet rows = _database.select(
      'SELECT payload FROM turn_previews '
      'WHERE conversation_id=? AND module=? ORDER BY created_at DESC LIMIT 1',
      <Object?>[conversationId, _worklistModule],
    );
    if (rows.isEmpty) return null;
    return AssistantWorklist.fromJson(
      jsonDecode(rows.first['payload'] as String) as Map<String, dynamic>,
    );
  }
}
