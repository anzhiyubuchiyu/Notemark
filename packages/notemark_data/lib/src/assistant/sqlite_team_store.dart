import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 团队持久化存储：团队、成员、任务、共享目标与收件箱均落在空间库中。
///
/// 任务、通知状态和收件箱在同一次写事务中提交。修订冲突抛出 [FormatException]。
class AssistantTeamStore {
  AssistantTeamStore(this._database, {this.onQueued});

  final NotemarkDatabase _database;

  /// 事务提交后通知宿主唤醒收件人。重启时仍可通过 [unread] 继续处理。
  final void Function(List<AssistantTeamMessage> messages)? onQueued;

  T _withNotifications<T>(T Function(List<AssistantTeamMessage>) action) {
    final List<AssistantTeamMessage> queued = <AssistantTeamMessage>[];
    final T value = _atomically(() => action(queued));
    if (queued.isNotEmpty) onQueued?.call(queued);
    return value;
  }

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
      _database.execute('DELETE FROM $table WHERE team_id=?', <Object?>[
        teamId,
      ]);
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

  Future<AssistantTeamMember?> member(String id) async => _memberSync(id);

  AssistantTeamMember _requireMember(
    String teamId,
    String id, {
    bool enabled = true,
  }) {
    final AssistantTeamMember? member = _memberSync(id);
    if (member == null || member.teamId != teamId) {
      throw FormatException('成员不属于该团队：$id');
    }
    if (enabled && !member.isEnabled) throw FormatException('成员已停用：$id');
    return member;
  }

  Future<AssistantTeamMember> addMember({
    required AssistantTeamMember member,
    required int nowMs,
  }) async {
    return _atomically(() {
      final AssistantTeam? team = _teamSync(member.teamId);
      if (team == null) throw FormatException('团队不存在：${member.teamId}');
      if (member.isLead &&
          (!member.isEnabled ||
              member.conversationId != team.leadConversationId ||
              _lead(member.teamId) != null)) {
        throw FormatException('团队负责人必须唯一、启用且绑定主会话。');
      }
      _database.execute(
        'INSERT INTO team_members('
        'id,team_id,name,role,duties,write_scopes,conversation_id,status,last_active_ms,revision,error'
        ') VALUES (?,?,?,?,?,?,?,?,?,?,?)',
        <Object?>[
          member.id,
          member.teamId,
          member.name,
          member.role.wireName,
          member.duties,
          jsonEncode(member.writeScopes),
          member.conversationId,
          member.status.wireName,
          nowMs,
          1,
          member.error,
        ],
      );
      return member.copyWith(lastActiveMs: nowMs, revision: 1);
    });
  }

  AssistantTeamMember? _lead(String teamId) {
    final ResultSet rows = _database.select(
      "SELECT * FROM team_members WHERE team_id=? AND role='lead'",
      <Object?>[teamId],
    );
    return rows.isEmpty ? null : _memberOf(rows.first);
  }

  Future<AssistantTeamMember> setMemberEnabled({
    required String spaceId,
    required String teamId,
    required String memberId,
    required String actorMemberId,
    required bool enabled,
    required int nowMs,
  }) async {
    return _withNotifications((queued) {
      _requireTeam(_teamSync(teamId), teamId, spaceId);
      if (!_requireMember(teamId, actorMemberId).isLead) {
        throw FormatException('只有团队负责人可以管理成员。');
      }
      final AssistantTeamMember member = _requireMember(
        teamId,
        memberId,
        enabled: false,
      );
      if (member.isLead && !enabled) throw FormatException('不能停用团队负责人。');
      if (member.isEnabled == enabled) return member;
      final AssistantTeamMember next = member.copyWith(
        status: enabled
            ? AssistantTeamMemberStatus.idle
            : AssistantTeamMemberStatus.disabled,
        lastActiveMs: nowMs,
        revision: member.revision + 1,
        clearError: true,
      );
      _database.execute(
        'UPDATE team_members SET status=?,error=NULL,last_active_ms=?,revision=? '
        'WHERE team_id=? AND id=? AND revision=?',
        <Object?>[
          next.status.wireName,
          nowMs,
          next.revision,
          teamId,
          memberId,
          member.revision,
        ],
      );
      if (_lastChangeCount() != 1) throw FormatException('成员状态已被其他操作更新，请重试。');
      if (enabled) _deliverReady(teamId, nowMs, queued);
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

  Future<AssistantTeamTask?> task(String id) async => _taskSync(id);

  Future<AssistantTeamTask> createTask({
    required AssistantTeamTask task,
    required int nowMs,
    bool notify = false,
  }) async {
    return _withNotifications((queued) {
      final AssistantTeamMember creator = _requireMember(
        task.teamId,
        task.createdBy,
      );
      if (task.title.trim().isEmpty) throw FormatException('任务标题不能为空。');
      if (task.status != AssistantTeamTaskStatus.pending) {
        throw FormatException('新建任务必须是待处理状态。');
      }
      if (task.ownerMemberId.isNotEmpty) {
        _requireMember(task.teamId, task.ownerMemberId);
        if (!creator.isLead && task.ownerMemberId != creator.id) {
          throw FormatException('成员不能给别人派工。');
        }
      }
      _checkDependencies(task);
      if (notify && task.ownerMemberId.isEmpty) {
        throw FormatException('派工通知需要指定成员。');
      }
      final String notification = notify && task.ownerMemberId != creator.id
          ? 'waiting'
          : 'none';
      _database.execute(
        'INSERT INTO team_tasks('
        'id,team_id,title,description,owner_member_id,created_by,depends_on,write_scopes,'
        'status,notification,created_ms,updated_ms,revision) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,1)',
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
          notification,
          nowMs,
          nowMs,
        ],
      );
      if (notification == 'waiting') _deliverReady(task.teamId, nowMs, queued);
      return _taskSync(task.id)!;
    });
  }

  Future<AssistantTeamTask> updateTask({
    required String id,
    required String teamId,
    required int expectedRevision,
    required String actorMemberId,
    String? title,
    String? description,
    String? ownerMemberId,
    AssistantTeamTaskStatus? status,
    List<String>? dependsOn,
    List<String>? writeScopes,
    bool? notify,
    required int nowMs,
  }) async {
    return _withNotifications((queued) {
      final AssistantTeamTask? current = _taskSync(id);
      if (current == null || current.teamId != teamId) {
        throw FormatException('任务不存在或不属于该团队。');
      }
      _checkRevision(current.revision, expectedRevision, '任务');
      final AssistantTeamMember actor = _requireMember(teamId, actorMemberId);
      final AssistantTeamTask next = current.revise(
        actor: actor,
        ownerMemberId: ownerMemberId,
        title: title,
        description: description,
        status: status,
        dependsOn: dependsOn,
        writeScopes: writeScopes,
        notify: notify,
        nowMs: nowMs,
      );
      if (next.ownerMemberId.isNotEmpty &&
          (next.ownerMemberId != current.ownerMemberId || notify == true)) {
        _requireMember(teamId, next.ownerMemberId);
      }
      _checkDependencies(next);
      _database.execute(
        'UPDATE team_tasks SET title=?,description=?,owner_member_id=?,status=?,notification=?,'
        'depends_on=?,write_scopes=?,updated_ms=?,revision=? WHERE id=? AND team_id=? AND revision=?',
        <Object?>[
          next.title,
          next.description,
          next.ownerMemberId,
          next.status.wireName,
          next.notification,
          jsonEncode(next.dependsOn),
          jsonEncode(next.writeScopes),
          nowMs,
          next.revision,
          id,
          teamId,
          expectedRevision,
        ],
      );
      if (_lastChangeCount() != 1) throw FormatException('任务已被其他操作更新，请重试。');
      if (current.ownerMemberId != next.ownerMemberId ||
          current.status == AssistantTeamTaskStatus.submitted ||
          next.status == AssistantTeamTaskStatus.submitted ||
          next.status == AssistantTeamTaskStatus.completed) {
        _withdrawUnread(teamId, id);
      }
      if (next.status == AssistantTeamTaskStatus.submitted) {
        final AssistantTeamMember? lead = _lead(teamId);
        if (lead == null) throw FormatException('任务提交失败，找不到团队负责人。');
        queued.add(
          _queueTaskMessage(
            next,
            from: actor.id,
            to: lead.id,
            nowMs: nowMs,
            review: true,
          ),
        );
      }
      if (next.notification == 'waiting' ||
          next.status == AssistantTeamTaskStatus.completed ||
          current.status == AssistantTeamTaskStatus.completed ||
          dependsOn != null ||
          next.status == AssistantTeamTaskStatus.blocked) {
        _deliverReady(teamId, nowMs, queued);
      }
      return _taskSync(id)!;
    });
  }

  bool _checkDependencies(AssistantTeamTask task) {
    if (task.dependsOn.isEmpty) return true;
    if (task.dependsOn.toSet().length != task.dependsOn.length) {
      throw FormatException('依赖任务重复。');
    }
    final bool mustBeReady = switch (task.status) {
      AssistantTeamTaskStatus.inProgress ||
      AssistantTeamTaskStatus.submitted ||
      AssistantTeamTaskStatus.completed => true,
      _ => false,
    };
    bool ready = true;
    final List<String> remaining = [...task.dependsOn];
    final Set<String> visited = <String>{};
    while (remaining.isNotEmpty) {
      final String id = remaining.removeLast();
      if (id == task.id) throw FormatException('任务不能依赖自身或形成循环依赖。');
      if (!visited.add(id)) continue;
      final AssistantTeamTask? dep = _taskSync(id);
      if (dep == null || dep.teamId != task.teamId) {
        throw FormatException('依赖任务不存在或不属于该团队：$id');
      }
      if (dep.status != AssistantTeamTaskStatus.completed) {
        if (mustBeReady) throw FormatException('依赖任务尚未完成：$id');
        ready = false;
      }
      remaining.addAll(dep.dependsOn);
    }
    return ready;
  }

  /// 待发与未读任务通知跟随依赖状态变化，已确认的消息永不重发。
  void _deliverReady(
    String teamId,
    int nowMs,
    List<AssistantTeamMessage> queued,
  ) {
    final ResultSet rows = _database.select(
      '''
      SELECT t.*, m.status AS member_status FROM team_tasks t
      JOIN team_members m ON m.team_id=t.team_id AND m.id=t.owner_member_id
      WHERE t.team_id=? AND t.status IN ('pending','claimed','blocked')
        AND (t.notification='waiting' OR (t.notification='queued' AND EXISTS (
          SELECT 1 FROM team_messages msg WHERE msg.team_id=t.team_id
            AND msg.task_id=t.id AND msg.read_ack_ms=0 AND msg.withdrawn=0
        )))
      ORDER BY t.created_ms,t.id
    ''',
      <Object?>[teamId],
    );
    if (rows.isEmpty) return;
    final AssistantTeamMember? lead = _lead(teamId);
    if (lead == null) throw FormatException('派工失败，找不到团队负责人。');
    for (final Row row in rows) {
      final AssistantTeamTask task = _taskOf(row);
      if (task.status == AssistantTeamTaskStatus.blocked ||
          !_checkDependencies(task)) {
        if (task.notification == 'queued') {
          _withdrawUnread(teamId, task.id);
          _database.execute(
            "UPDATE team_tasks SET notification='waiting',revision=revision+1,updated_ms=? WHERE id=?",
            <Object?>[nowMs, task.id],
          );
        }
        continue;
      }
      if (task.notification == 'queued' || row['member_status'] == 'disabled') {
        continue;
      }
      _database.execute(
        "UPDATE team_tasks SET notification='queued' WHERE id=? AND notification='waiting'",
        <Object?>[task.id],
      );
      queued.add(
        _queueTaskMessage(
          task,
          from: lead.id,
          to: task.ownerMemberId,
          nowMs: nowMs,
        ),
      );
    }
  }

  void _withdrawUnread(String teamId, String taskId) {
    _database.execute(
      'UPDATE team_messages SET withdrawn=1 WHERE team_id=? AND task_id=? AND read_ack_ms=0',
      <Object?>[teamId, taskId],
    );
  }

  AssistantTeamMessage _queueTaskMessage(
    AssistantTeamTask task, {
    required String from,
    required String to,
    required int nowMs,
    bool review = false,
  }) {
    final AssistantTeamMessageKind kind = review
        ? AssistantTeamMessageKind.completion
        : AssistantTeamMessageKind.taskAssignment;
    final String label = review ? '任务已提交，请验收' : '新任务';
    return _insertMessage(
      AssistantTeamMessage(
        id: '${kind.wireName}-${task.id}-${task.revision}',
        teamId: task.teamId,
        fromMemberId: from,
        toMemberId: to,
        body:
            '$label：${task.title}（任务 ID：${task.id}，修订：${task.revision}）\n${task.description}',
        kind: kind,
        createdMs: nowMs,
      ),
      nowMs,
      taskId: task.id,
    );
  }

  // ── 收件箱 ────────────────────────────────────────────────────────────
  Future<AssistantTeamMessage> sendMessage({
    required AssistantTeamMessage message,
    required int nowMs,
  }) async {
    return _atomically(() {
      _requireMember(message.teamId, message.fromMemberId);
      _requireMember(message.teamId, message.toMemberId);
      return _insertMessage(message, nowMs);
    });
  }

  AssistantTeamMessage _insertMessage(
    AssistantTeamMessage message,
    int nowMs, {
    String? taskId,
  }) {
    _database.execute(
      'INSERT INTO team_messages('
      'id,team_id,from_member_id,to_member_id,body,attachment_ids,'
      'kind,created_ms,task_id'
      ') VALUES (?,?,?,?,?,?,?,?,?)',
      <Object?>[
        message.id,
        message.teamId,
        message.fromMemberId,
        message.toMemberId,
        message.body,
        jsonEncode(message.attachmentIds),
        message.kind.wireName,
        nowMs,
        taskId,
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
      'SELECT * FROM team_messages WHERE team_id=? AND withdrawn=0 ORDER BY created_ms, id',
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
      'SELECT msg.* FROM team_messages msg JOIN team_members m '
      'ON m.id=msg.to_member_id AND m.team_id=msg.team_id '
      "WHERE msg.team_id=? AND msg.to_member_id=? AND m.status<>'disabled' "
      'AND msg.withdrawn=0 AND msg.from_member_id<>? AND msg.read_ack_ms=0 '
      'ORDER BY msg.created_ms, msg.id',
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
    duties: row['duties'] as String,
    writeScopes: List<String>.from(
      jsonDecode(row['write_scopes'] as String) as List,
    ),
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
      for (final Object? item in (jsonDecode(
        (row['write_scopes'] as String?) ?? '[]',
      ) as List<dynamic>))
        if (item is String) item,
    ],
    status: AssistantTeamTaskStatus.fromWire(row['status'] as String?),
    notification: row['notification'] as String,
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
      for (final Object? item in (jsonDecode(
        (row['attachment_ids'] as String?) ?? '[]',
      ) as List<dynamic>))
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
