import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 团队持久化存储：团队、成员、任务、共享目标与收件箱均落在空间库中。
///
/// 所有写操作带 revision CAS，冲突时抛 [FormatException] 供上层转成可读提示。
class AssistantTeamStore {
  AssistantTeamStore(this._database);

  final NotemarkDatabase _database;

  /// 写事务必须是纯同步体：BEGIN 与 COMMIT 之间不能有 await，否则同 isolate
  /// 另一连接会 sync 阻塞在 busy_timeout，持锁事务反而无法提交。
  T _atomically<T>(T Function() action) => _database.transaction(action);

  int _lastChangeCount() =>
      (_database.select('SELECT changes() AS n').first['n'] as num).toInt();

  AssistantTeam? _teamSync(String id) {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_rows WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _teamOf(rows.first);
  }

  AssistantTeamMember? _memberSync(String id) {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_members WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _memberOf(rows.first);
  }

  AssistantTeamGoal? _goalSync(String id) {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_goals WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _goalOf(rows.first);
  }

  AssistantTeamTask? _taskSync(String id) {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_tasks WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _taskOf(rows.first);
  }

  // ── 团队 ──────────────────────────────────────────────────────────────
  Future<AssistantTeam?> team(String id) async => _teamSync(id);

  /// 删除某会话下已结束的团队及其成员/任务/目标/消息。
  ///
  /// 同一 lead 会话只保留一个团队：重建前清理已结束团队的记录，
  /// 避免固定的 lead 成员主键与新团队冲突。返回清理的团队数量。
  Future<int> deleteCompletedTeamsForConversation(
    String spaceId,
    String conversationId,
  ) async {
    return _atomically(() {
      final ResultSet rows = _database.select(
        'SELECT id FROM team_rows WHERE space_id=? AND lead_conversation_id=? '
        'AND status=?',
        <Object?>[
          spaceId,
          conversationId,
          AssistantTeamStatus.completed.wireName,
        ],
      );
      for (final Row row in rows) {
        final String teamId = row['id'] as String;
        for (final String table in <String>[
          'team_messages',
          'team_tasks',
          'team_goals',
          'team_members',
        ]) {
          _database.execute('DELETE FROM $table WHERE team_id=?', <Object?>[
            teamId,
          ]);
        }
        _database.execute('DELETE FROM team_rows WHERE id=?', <Object?>[
          teamId,
        ]);
      }
      return rows.length;
    });
  }

  /// 删除某 lead 会话绑定的全部团队（含已结束的）；删除会话时调用。
  Future<int> deleteTeamsForConversation(
    String spaceId,
    String conversationId,
  ) async {
    return _atomically(() {
      final ResultSet rows = _database.select(
        'SELECT id FROM team_rows WHERE space_id=? AND lead_conversation_id=?',
        <Object?>[spaceId, conversationId],
      );
      for (final Row row in rows) {
        _deleteTeamRows(row['id'] as String);
      }
      return rows.length;
    });
  }

  void _deleteTeamRows(String teamId) {
    for (final String table in <String>[
      'team_messages',
      'team_tasks',
      'team_goals',
      'team_members',
    ]) {
      _database.execute('DELETE FROM $table WHERE team_id=?', <Object?>[teamId]);
    }
    _database.execute('DELETE FROM team_rows WHERE id=?', <Object?>[teamId]);
  }

  /// 通过 lead 会话定位当前团队；一个 lead 会话至多一个活跃团队。
  Future<AssistantTeam?> teamForConversation(
    String spaceId,
    String conversationId,
  ) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_rows WHERE space_id=? AND lead_conversation_id=? '
      'ORDER BY created_ms DESC LIMIT 1',
      <Object?>[spaceId, conversationId],
    );
    return rows.isEmpty ? null : _teamOf(rows.first);
  }

  Future<AssistantTeam> createTeam({
    required String id,
    required String spaceId,
    required String projectId,
    required String leadConversationId,
    required String name,
    required String goalTitle,
    required int nowMs,
  }) async {
    return _atomically(() {
      final AssistantTeam team = AssistantTeam(
        id: id,
        spaceId: spaceId,
        projectId: projectId,
        leadConversationId: leadConversationId,
        name: name,
        status: AssistantTeamStatus.active,
        createdMs: nowMs,
        updatedMs: nowMs,
        revision: 1,
      );
      _database.execute(
        'INSERT INTO team_rows('
        'id,space_id,project_id,lead_conversation_id,name,status,created_ms,updated_ms,revision'
        ') VALUES (?,?,?,?,?,?,?,?,?)',
        <Object?>[
          team.id,
          team.spaceId,
          team.projectId,
          team.leadConversationId,
          team.name,
          team.status.wireName,
          team.createdMs,
          team.updatedMs,
          team.revision,
        ],
      );
      _insertGoal(
        AssistantTeamGoal(
          id: 'teamgoal-$id',
          teamId: id,
          title: goalTitle,
          description: '',
          status: AssistantGoalStatus.active,
          revision: 1,
          updatedMs: nowMs,
        ),
      );
      return team;
    });
  }

  Future<AssistantTeam> updateTeamStatus({
    required String id,
    required String spaceId,
    required int expectedRevision,
    required AssistantTeamStatus status,
    required int nowMs,
  }) async {
    return _atomically(() {
      final AssistantTeam? current = _teamSync(id);
      _requireTeam(current, id, spaceId);
      _checkRevision(current!.revision, expectedRevision, '团队');
      _database.execute(
        'UPDATE team_rows SET status=?,updated_ms=?,revision=? WHERE id=? AND revision=?',
        <Object?>[
          status.wireName,
          nowMs,
          current.revision + 1,
          id,
          expectedRevision,
        ],
      );
      if (_lastChangeCount() != 1) {
        throw FormatException('团队已被其他操作更新，请重试。');
      }
      return current.copyWith(
        status: status,
        updatedMs: nowMs,
        revision: current.revision + 1,
      );
    });
  }

  // ── 成员 ──────────────────────────────────────────────────────────────
  Future<List<AssistantTeamMember>> members(String teamId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_members WHERE team_id=? ORDER BY last_active_ms, id',
      <Object?>[teamId],
    );
    return <AssistantTeamMember>[for (final Row row in rows) _memberOf(row)];
  }

  Future<AssistantTeamMember?> member(String id) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_members WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _memberOf(rows.first);
  }

  Future<AssistantTeamMember> addMember({
    required AssistantTeamMember member,
    required int nowMs,
  }) async {
    _database.execute(
      'INSERT INTO team_members('
      'id,team_id,name,role,conversation_id,status,last_active_ms,revision,error'
      ') VALUES (?,?,?,?,?,?,?,?,?)',
      <Object?>[
        member.id,
        member.teamId,
        member.name,
        member.role.wireName,
        member.conversationId,
        member.status.wireName,
        nowMs,
        1,
        member.error,
      ],
    );
    return member.copyWith(lastActiveMs: nowMs, revision: 1);
  }

  /// 成员状态 CAS；失败态可带错误文案。
  Future<AssistantTeamMember> updateMember({
    required String id,
    required String teamId,
    required int expectedRevision,
    AssistantTeamMemberStatus? status,
    String? error,
    bool clearError = false,
    int? lastActiveMs,
  }) async {
    return _atomically(() {
      final AssistantTeamMember? current = _memberSync(id);
      if (current == null) throw FormatException('成员不存在：$id');
      if (current.teamId != teamId) throw FormatException('成员不属于该团队。');
      _checkRevision(current.revision, expectedRevision, '成员');
      final AssistantTeamMember next = current.copyWith(
        status: status,
        error: clearError ? null : error,
        clearError: clearError,
        lastActiveMs: lastActiveMs,
        revision: current.revision + 1,
      );
      _database.execute(
        'UPDATE team_members SET status=?,error=?,last_active_ms=?,revision=? '
        'WHERE id=? AND revision=?',
        <Object?>[
          next.status.wireName,
          next.error,
          next.lastActiveMs,
          next.revision,
          id,
          expectedRevision,
        ],
      );
      if (_lastChangeCount() != 1) {
        throw FormatException('成员状态已被其他操作更新，请重试。');
      }
      return next;
    });
  }

  // ── 共享目标 ──────────────────────────────────────────────────────────
  Future<List<AssistantTeamGoal>> goals(String teamId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_goals WHERE team_id=? ORDER BY updated_ms DESC, id',
      <Object?>[teamId],
    );
    return <AssistantTeamGoal>[for (final Row row in rows) _goalOf(row)];
  }

  Future<AssistantTeamGoal?> goal(String id) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_goals WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _goalOf(rows.first);
  }

  Future<AssistantTeamGoal> updateGoal({
    required String id,
    required String teamId,
    required int expectedRevision,
    String? title,
    String? description,
    AssistantGoalStatus? status,
    required int nowMs,
  }) async {
    return _atomically(() {
      final AssistantTeamGoal? current = _goalSync(id);
      if (current == null) throw FormatException('共享目标不存在：$id');
      if (current.teamId != teamId) throw FormatException('共享目标不属于该团队。');
      _checkRevision(current.revision, expectedRevision, '共享目标');
      final AssistantTeamGoal next = current.copyWith(
        title: title,
        description: description,
        status: status,
        revision: current.revision + 1,
        updatedMs: nowMs,
      );
      _database.execute(
        'UPDATE team_goals SET title=?,description=?,status=?,revision=?,updated_ms=? '
        'WHERE id=? AND revision=?',
        <Object?>[
          next.title,
          next.description,
          next.status.wireName,
          next.revision,
          next.updatedMs,
          id,
          expectedRevision,
        ],
      );
      if (_lastChangeCount() != 1) {
        throw FormatException('共享目标已被其他操作更新，请重试。');
      }
      return next;
    });
  }

  // ── 任务板 ────────────────────────────────────────────────────────────
  Future<List<AssistantTeamTask>> tasks(String teamId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_tasks WHERE team_id=? ORDER BY created_ms, id',
      <Object?>[teamId],
    );
    return <AssistantTeamTask>[for (final Row row in rows) _taskOf(row)];
  }

  Future<AssistantTeamTask?> task(String id) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_tasks WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _taskOf(rows.first);
  }

  Future<AssistantTeamTask> createTask({
    required AssistantTeamTask task,
    required int nowMs,
  }) async {
    _database.execute(
      'INSERT INTO team_tasks('
      'id,team_id,title,description,owner_member_id,created_by,depends_on,write_scopes,status,created_ms,updated_ms,revision'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        task.id,
        task.teamId,
        task.title,
        task.description,
        task.ownerMemberId,
        task.createdBy,
        jsonEncode(task.dependsOn),
        jsonEncode(task.writeScopes),
        task.status.wireName,
        nowMs,
        nowMs,
        1,
      ],
    );
    return AssistantTeamTask(
      id: task.id,
      teamId: task.teamId,
      title: task.title,
      description: task.description,
      ownerMemberId: task.ownerMemberId,
      createdBy: task.createdBy,
      dependsOn: task.dependsOn,
      writeScopes: task.writeScopes,
      status: task.status,
      createdMs: nowMs,
      updatedMs: nowMs,
      revision: 1,
    );
  }

  /// 任务的原子 CAS 更新；依赖校验由调用方在事务语义下完成。
  Future<AssistantTeamTask> updateTask({
    required String id,
    required String teamId,
    required int expectedRevision,
    String? title,
    String? description,
    String? ownerMemberId,
    AssistantTeamTaskStatus? status,
    List<String>? dependsOn,
    List<String>? writeScopes,
    required int nowMs,
  }) async {
    return _atomically(() {
      final AssistantTeamTask? current = _taskSync(id);
      if (current == null) throw FormatException('任务不存在：$id');
      if (current.teamId != teamId) throw FormatException('任务不属于该团队。');
      _checkRevision(current.revision, expectedRevision, '任务');
      final AssistantTeamTask next = current.copyWith(
        title: title,
        description: description,
        ownerMemberId: ownerMemberId,
        status: status,
        dependsOn: dependsOn,
        writeScopes: writeScopes,
        updatedMs: nowMs,
        revision: current.revision + 1,
      );
      _database.execute(
        'UPDATE team_tasks SET title=?,description=?,owner_member_id=?,status=?,'
        'depends_on=?,write_scopes=?,updated_ms=?,revision=? WHERE id=? AND revision=?',
        <Object?>[
          next.title,
          next.description,
          next.ownerMemberId,
          next.status.wireName,
          jsonEncode(next.dependsOn),
          jsonEncode(next.writeScopes),
          next.updatedMs,
          next.revision,
          id,
          expectedRevision,
        ],
      );
      if (_lastChangeCount() != 1) {
        throw FormatException('任务已被其他操作更新，请重试。');
      }
      return next;
    });
  }

  // ── 收件箱 ────────────────────────────────────────────────────────────
  Future<AssistantTeamMessage> sendMessage({
    required AssistantTeamMessage message,
    required int nowMs,
  }) async {
    _database.execute(
      'INSERT INTO team_messages('
      'id,team_id,from_member_id,to_member_id,body,attachment_ids,'
      'kind,created_ms,read_ack_ms'
      ') VALUES (?,?,?,?,?,?,?,?,0)',
      <Object?>[
        message.id,
        message.teamId,
        message.fromMemberId,
        message.toMemberId,
        message.body,
        jsonEncode(message.attachmentIds),
        message.kind.wireName,
        nowMs,
      ],
    );
    return AssistantTeamMessage(
      id: message.id,
      teamId: message.teamId,
      fromMemberId: message.fromMemberId,
      toMemberId: message.toMemberId,
      body: message.body,
      attachmentIds: message.attachmentIds,
      kind: message.kind,
      createdMs: nowMs,
    );
  }

  Future<List<AssistantTeamMessage>> messages(String teamId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_messages WHERE team_id=? ORDER BY created_ms, id',
      <Object?>[teamId],
    );
    return <AssistantTeamMessage>[for (final Row row in rows) _messageOf(row)];
  }

  /// 未读收件箱；不含发给自己与已确认收到的消息。
  Future<List<AssistantTeamMessage>> unread(
    String teamId,
    String memberId,
  ) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM team_messages WHERE team_id=? AND to_member_id=? '
      'AND from_member_id<>? AND read_ack_ms=0 ORDER BY created_ms, id',
      <Object?>[teamId, memberId, memberId],
    );
    return <AssistantTeamMessage>[for (final Row row in rows) _messageOf(row)];
  }

  /// 确认已收到：幂等，已有 ack 不覆盖。
  Future<AssistantTeamMessage> ack({
    required String id,
    required String teamId,
    required String memberId,
    required int nowMs,
  }) async {
    return _atomically(() {
      final ResultSet rows = _database.select(
        'SELECT * FROM team_messages WHERE id=? AND team_id=? AND to_member_id=?',
        <Object?>[id, teamId, memberId],
      );
      if (rows.isEmpty) throw FormatException('消息不存在或不属于当前成员。');
      final AssistantTeamMessage current = _messageOf(rows.first);
      if (current.readAckMs > 0) return current;
      _database.execute(
        'UPDATE team_messages SET read_ack_ms=? WHERE id=? AND read_ack_ms=0',
        <Object?>[nowMs, id],
      );
      return current.copyWith(readAckMs: nowMs);
    });
  }

  // ── 解码 ──────────────────────────────────────────────────────────────
  AssistantTeam _teamOf(Row row) => AssistantTeam(
    id: row['id'] as String,
    spaceId: row['space_id'] as String,
    projectId: row['project_id'] as String,
    leadConversationId: row['lead_conversation_id'] as String,
    name: row['name'] as String,
    status: AssistantTeamStatus.fromWire(row['status'] as String?),
    createdMs: (row['created_ms'] as num).toInt(),
    updatedMs: (row['updated_ms'] as num).toInt(),
    revision: (row['revision'] as num).toInt(),
  );

  AssistantTeamMember _memberOf(Row row) => AssistantTeamMember(
    id: row['id'] as String,
    teamId: row['team_id'] as String,
    name: row['name'] as String,
    role: AssistantTeamRole.fromWire(row['role'] as String?),
    conversationId: row['conversation_id'] as String,
    status: AssistantTeamMemberStatus.fromWire(row['status'] as String?),
    lastActiveMs: (row['last_active_ms'] as num).toInt(),
    revision: (row['revision'] as num).toInt(),
    error: row['error'] as String?,
  );

  AssistantTeamGoal _goalOf(Row row) => AssistantTeamGoal(
    id: row['id'] as String,
    teamId: row['team_id'] as String,
    title: row['title'] as String,
    description: row['description'] as String,
    status: AssistantGoalStatus.fromWire(row['status'] as String?),
    revision: (row['revision'] as num).toInt(),
    updatedMs: (row['updated_ms'] as num).toInt(),
  );

  AssistantTeamTask _taskOf(Row row) => AssistantTeamTask(
    id: row['id'] as String,
    teamId: row['team_id'] as String,
    title: row['title'] as String,
    description: row['description'] as String,
    ownerMemberId: row['owner_member_id'] as String,
    createdBy: row['created_by'] as String,
    dependsOn: <String>[
      for (final Object? item
          in (jsonDecode(row['depends_on'] as String) as List<dynamic>))
        if (item is String) item,
    ],
    writeScopes: <String>[
      for (final Object? item
          in (jsonDecode(
                    (row['write_scopes'] as String?) ?? '[]',
                  )
                  as List<dynamic>))
        if (item is String) item,
    ],
    status: AssistantTeamTaskStatus.fromWire(row['status'] as String?),
    createdMs: (row['created_ms'] as num).toInt(),
    updatedMs: (row['updated_ms'] as num).toInt(),
    revision: (row['revision'] as num).toInt(),
  );

  AssistantTeamMessage _messageOf(Row row) => AssistantTeamMessage(
    id: row['id'] as String,
    teamId: row['team_id'] as String,
    fromMemberId: row['from_member_id'] as String,
    toMemberId: row['to_member_id'] as String,
    body: row['body'] as String,
    attachmentIds: <String>[
      for (final Object? item
          in (jsonDecode((row['attachment_ids'] as String?) ?? '[]')
              as List<dynamic>))
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ],
    kind: AssistantTeamMessageKind.fromWire(row['kind'] as String?),
    createdMs: (row['created_ms'] as num).toInt(),
    readAckMs: (row['read_ack_ms'] as num).toInt(),
  );

  void _insertGoal(AssistantTeamGoal goal) {
    _database.execute(
      'INSERT INTO team_goals(id,team_id,title,description,status,revision,updated_ms) '
      'VALUES (?,?,?,?,?,?,?)',
      <Object?>[
        goal.id,
        goal.teamId,
        goal.title,
        goal.description,
        goal.status.wireName,
        goal.revision,
        goal.updatedMs,
      ],
    );
  }

  void _requireTeam(AssistantTeam? team, String id, String spaceId) {
    if (team == null || team.spaceId != spaceId) {
      throw FormatException('团队不存在：$id');
    }
  }

  void _checkRevision(int current, int expected, String label) {
    if (current != expected) {
      throw FormatException('$label版本冲突：当前 $current，预期 $expected。');
    }
  }
}
