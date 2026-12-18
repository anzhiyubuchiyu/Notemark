import 'dart:async';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

/// 团队协作服务：封装 SQLite 持久化与变更通知；调度由 AssistantService 注入回调完成。
///
/// 身份（spaceId / teamId / memberId / role）始终由宿主传入，模型工具 args 不能冒充。
class AssistantTeamService {
  AssistantTeamService({
    required this.paths,
    this.aiPaths,
    this.openAiDatabase,
  });

  final NotemarkV2Paths paths;

  /// 宿主提供的共享 AI 库连接；为空时本服务自己缓存一条。
  final NotemarkDatabase Function(String spaceId)? openAiDatabase;
  final Map<String, NotemarkDatabase> _databases = <String, NotemarkDatabase>{};

  /// AI 数据路径；未指定时沿用内容数据根的布局。
  final NotemarkAiPaths? aiPaths;

  NotemarkAiPaths get _aiPaths => aiPaths ?? NotemarkAiPathsImpl(paths.root);
  final StreamController<AssistantTeamChange> _changes =
      StreamController<AssistantTeamChange>.broadcast();

  Stream<AssistantTeamChange> get changes => _changes.stream;

  /// team.* 工具执行后触发的调度回调：消息扇出、派工、唤醒等。
  /// 由 AssistantService 注入，避免本类直接持有 gateway / config。
  void Function(AssistantTeamDispatchEvent event)? onDispatch;

  bool _disposed = false;
  int _sequence = 0;

  int _seq() => ++_sequence;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _changes.close();
    for (final NotemarkDatabase database in _databases.values) {
      database.close();
    }
    _databases.clear();
  }

  void notify(
    String spaceId,
    String teamId,
    String leadConversationId,
    AssistantTeamChangeKind kind,
  ) {
    if (_disposed || _changes.isClosed) return;
    _changes.add(
      AssistantTeamChange(
        spaceId: spaceId,
        teamId: teamId,
        conversationId: leadConversationId,
        kind: kind,
      ),
    );
  }

  NotemarkDatabase _openAiDatabase(String spaceId) {
    final String aiFile = _aiPaths.databaseFile(spaceId);
    final String contentFile = paths.databaseFile(spaceId);
    return p.equals(aiFile, contentFile)
        ? NotemarkDatabase.openSpace(aiFile)
        : NotemarkDatabase.openAiSpace(aiFile);
  }

  Future<T> _withStore<T>(
    String spaceId,
    Future<T> Function(AssistantTeamStore store) action,
  ) async {
    final NotemarkDatabase database =
        openAiDatabase?.call(spaceId) ??
        _databases.putIfAbsent(spaceId, () => _openAiDatabase(spaceId));
    return action(
      AssistantTeamStore(
        database,
        onQueued: (messages) {
          final AssistantTeamMessage first = messages.first;
          onDispatch?.call(
            AssistantTeamDispatchEvent(
              spaceId: spaceId,
              teamId: first.teamId,
              recipientMemberIds: messages
                  .map((m) => m.toMemberId)
                  .toSet()
                  .toList(),
              kind: first.kind,
            ),
          );
        },
      ),
    );
  }

  Future<AssistantTeamSnapshot> snapshot(
    String spaceId,
    String conversationId,
  ) async {
    final AssistantTeam? team = await teamForConversation(
      spaceId,
      conversationId,
    );
    if (team == null) return const AssistantTeamSnapshot();
    return _snapshotOf(spaceId, team);
  }

  Future<AssistantTeamSnapshot> snapshotByTeamId(
    String spaceId,
    String teamId,
  ) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) return const AssistantTeamSnapshot();
    return _snapshotOf(spaceId, team);
  }

  Future<AssistantTeamSnapshot> _snapshotOf(
    String spaceId,
    AssistantTeam team,
  ) async => _withStore(spaceId, (AssistantTeamStore store) async {
    final List<AssistantTeamMember> members = await store.members(team.id);
    final List<AssistantTeamTask> tasks = await store.tasks(team.id);
    final List<AssistantTeamGoal> goals = await store.goals(team.id);
    final List<AssistantTeamMessage> messages = await store.messages(team.id);
    return AssistantTeamSnapshot(
      team: team,
      members: members,
      tasks: tasks,
      goals: goals,
      messages: messages,
    );
  });

  Future<AssistantTeam?> getTeam(String spaceId, String teamId) async {
    final AssistantTeam? team = await _withStore(
      spaceId,
      (store) => store.team(teamId),
    );
    return team?.spaceId == spaceId ? team : null;
  }

  /// 取该会话最新的团队记录（含已结束的）；删除会话时用于清理成员运行上下文。
  Future<AssistantTeam?> latestTeamForConversation(
    String spaceId,
    String conversationId,
  ) => _withStore(
    spaceId,
    (AssistantTeamStore store) =>
        store.teamForConversation(spaceId, conversationId),
  );

  /// 删除该会话绑定的全部团队（含已结束的）及成员/任务/目标/消息。
  Future<int> deleteTeamsForConversation(
    String spaceId,
    String conversationId,
    String teamId,
  ) async {
    final int removed = await _withStore(
      spaceId,
      (AssistantTeamStore store) =>
          store.deleteTeamsForConversation(spaceId, conversationId),
    );
    notify(spaceId, teamId, conversationId, AssistantTeamChangeKind.status);
    return removed;
  }

  /// 通过 lead 会话定位当前团队。
  ///
  /// 已结束的团队不再占用该会话：结束后允许在同一会话重新建团，
  /// 否则用户的会话会永久停留在已结束状态而无法协作。
  Future<AssistantTeam?> teamForConversation(
    String spaceId,
    String conversationId,
  ) async {
    final AssistantTeam? team = await _withStore(
      spaceId,
      (AssistantTeamStore store) =>
          store.teamForConversation(spaceId, conversationId),
    );
    if (team == null || team.status == AssistantTeamStatus.completed) {
      return null;
    }
    return team;
  }

  Future<AssistantTeamMember?> member(String spaceId, String id) =>
      _withStore(spaceId, (AssistantTeamStore store) => store.member(id));

  Future<AssistantTeamMember?> currentMemberFor(
    String spaceId,
    String conversationId,
  ) async {
    final AssistantTeam? team = await teamForConversation(
      spaceId,
      conversationId,
    );
    if (team == null) return null;
    final List<AssistantTeamMember> members = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.members(team.id),
    );
    for (final AssistantTeamMember member in members) {
      if (member.conversationId == conversationId) return member;
    }
    return null;
  }

  Future<AssistantTeam> createTeam({
    required String spaceId,
    required String leadConversationId,
    required String projectId,
    required String name,
    required String goalTitle,
    required String leadMemberId,
    required int nowMs,
  }) async {
    final String teamId = 'team-$nowMs-$leadConversationId';
    // 同一 lead 会话只保留一个团队：先清理已结束的旧团队，避免固定 lead 成员主键冲突。
    await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.deleteCompletedTeamsForConversation(
        spaceId,
        leadConversationId,
      ),
    );
    final AssistantTeam team = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.createTeam(
        id: teamId,
        spaceId: spaceId,
        projectId: projectId,
        leadConversationId: leadConversationId,
        name: name,
        goalTitle: goalTitle,
        nowMs: nowMs,
      ),
    );
    await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.addMember(
        member: AssistantTeamMember(
          id: leadMemberId,
          teamId: teamId,
          name: name,
          role: AssistantTeamRole.lead,
          conversationId: leadConversationId,
          status: AssistantTeamMemberStatus.idle,
          lastActiveMs: nowMs,
          revision: 0,
        ),
        nowMs: nowMs,
      ),
    );
    notify(spaceId, teamId, leadConversationId, AssistantTeamChangeKind.team);
    return team;
  }

  Future<AssistantTeamMember> addMember({
    required String spaceId,
    required String teamId,
    required String name,
    String duties = '',
    List<String> writeScopes = const <String>[],
    required int nowMs,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final String memberId = 'member-$teamId-$nowMs-$name';
    final String sessionId = 'team:$teamId:$memberId';
    final AssistantTeamMember member = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.addMember(
        member: AssistantTeamMember(
          id: memberId,
          teamId: teamId,
          name: name,
          role: AssistantTeamRole.member,
          duties: duties,
          writeScopes: writeScopes,
          conversationId: sessionId,
          status: AssistantTeamMemberStatus.idle,
          lastActiveMs: nowMs,
          revision: 0,
        ),
        nowMs: nowMs,
      ),
    );
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.member,
    );
    return member;
  }

  Future<AssistantTeamMember> setMemberEnabled({
    required String spaceId,
    required String teamId,
    required String memberId,
    required String actorMemberId,
    required bool enabled,
    required int nowMs,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeamMember member = await _withStore(
      spaceId,
      (store) => store.setMemberEnabled(
        spaceId: spaceId,
        teamId: teamId,
        memberId: memberId,
        actorMemberId: actorMemberId,
        enabled: enabled,
        nowMs: nowMs,
      ),
    );
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.member,
    );
    return member;
  }

  /// 广播向每位启用的其他成员投递独立消息，附件在成员运行时按 id 解析。
  Future<List<AssistantTeamMessage>> sendMessage({
    required String spaceId,
    required String teamId,
    required String fromMemberId,
    required String toMemberId,
    required String body,
    required AssistantTeamMessageKind kind,
    required int nowMs,
    List<String> attachmentIds = const <String>[],
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final List<AssistantTeamMember> members = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.members(teamId),
    );
    final Set<String> enabled = {
      for (final m in members)
        if (m.isEnabled) m.id,
    };
    if (!enabled.contains(fromMemberId)) {
      throw FormatException('发件人不属于该团队或已停用。');
    }
    if (toMemberId.trim().isEmpty) throw FormatException('收件人不能为空。');
    if (toMemberId != 'all' && !enabled.contains(toMemberId)) {
      throw FormatException('收件人不属于该团队或已停用：$toMemberId');
    }
    final List<String> recipients = toMemberId == 'all'
        ? enabled.where((id) => id != fromMemberId).toList()
        : <String>[toMemberId];
    if (recipients.isEmpty) throw FormatException('没有可发送的团队成员。');
    final List<AssistantTeamMessage> sent = <AssistantTeamMessage>[];
    for (final String recipient in recipients) {
      final String id =
          'msg-$teamId-$nowMs-${DateTime.now().microsecondsSinceEpoch}-${_seq()}';
      final AssistantTeamMessage message = await _withStore(
        spaceId,
        (AssistantTeamStore store) => store.sendMessage(
          message: AssistantTeamMessage(
            id: id,
            teamId: teamId,
            fromMemberId: fromMemberId,
            toMemberId: recipient,
            body: body,
            attachmentIds: attachmentIds,
            kind: kind,
            createdMs: nowMs,
          ),
          nowMs: nowMs + sent.length,
        ),
      );
      sent.add(message);
    }
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.message,
    );
    onDispatch?.call(
      AssistantTeamDispatchEvent(
        spaceId: spaceId,
        teamId: teamId,
        recipientMemberIds: recipients,
        kind: kind,
      ),
    );
    return sent;
  }

  Future<List<AssistantTeamMessage>> unread(
    String spaceId,
    String teamId,
    String memberId,
  ) => _withStore(
    spaceId,
    (AssistantTeamStore store) => store.unread(teamId, memberId),
  );

  Future<AssistantTeamMessage> ack({
    required String spaceId,
    required String teamId,
    required String memberId,
    required String messageId,
    required int nowMs,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeamMessage message = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.ack(
        id: messageId,
        teamId: teamId,
        memberId: memberId,
        nowMs: nowMs,
      ),
    );
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.message,
    );
    return message;
  }

  Future<AssistantTeamTask> createTask({
    required String spaceId,
    required String teamId,
    required String title,
    required String description,
    required List<String> dependsOn,
    required String assignedTo,
    required String createdBy,
    required int nowMs,
    bool notify = false,
    List<String> writeScopes = const <String>[],
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final int unique = _seq();
    final String taskId =
        'task-$teamId-$nowMs-${DateTime.now().microsecondsSinceEpoch}-$unique';
    final AssistantTeamTask task = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.createTask(
        notify: notify,
        task: AssistantTeamTask(
          id: taskId,
          teamId: teamId,
          title: title,
          description: description,
          ownerMemberId: assignedTo,
          createdBy: createdBy,
          dependsOn: dependsOn,
          writeScopes: writeScopes,
          status: AssistantTeamTaskStatus.pending,
          createdMs: nowMs,
          updatedMs: nowMs,
          revision: 0,
        ),
        nowMs: nowMs,
      ),
    );
    this.notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.task,
    );
    return task;
  }

  Future<AssistantTeamTask> updateTask({
    required String spaceId,
    required String teamId,
    required String taskId,
    required int expectedRevision,
    required String actorMemberId,
    AssistantTeamTaskStatus? status,
    String? ownerMemberId,
    bool? notify,
    List<String>? dependsOn,
    List<String>? writeScopes,
    String? title,
    String? description,
    required int nowMs,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeamTask task = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.updateTask(
        id: taskId,
        teamId: teamId,
        actorMemberId: actorMemberId,
        notify: notify,
        dependsOn: dependsOn,
        writeScopes: writeScopes,
        expectedRevision: expectedRevision,
        ownerMemberId: ownerMemberId,
        status: status,
        title: title,
        description: description,
        nowMs: nowMs,
      ),
    );
    this.notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.task,
    );
    return task;
  }

  Future<AssistantTeamGoal> updateGoal({
    required String spaceId,
    required String teamId,
    required String goalId,
    required int expectedRevision,
    required int nowMs,
    String? title,
    String? description,
    AssistantGoalStatus? status,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeamGoal goal = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.updateGoal(
        id: goalId,
        teamId: teamId,
        expectedRevision: expectedRevision,
        title: title,
        description: description,
        status: status,
        nowMs: nowMs,
      ),
    );
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.goal,
    );
    return goal;
  }

  Future<AssistantTeam> updateStatus({
    required String spaceId,
    required String teamId,
    required AssistantTeamStatus status,
    required int nowMs,
  }) async {
    final AssistantTeam? current = await getTeam(spaceId, teamId);
    if (current == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeam team = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.updateTeamStatus(
        id: teamId,
        spaceId: spaceId,
        expectedRevision: current.revision,
        status: status,
        nowMs: nowMs,
      ),
    );
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.status,
    );
    return team;
  }
}

/// team.* 工具触发的调度事件。
class AssistantTeamDispatchEvent {
  const AssistantTeamDispatchEvent({
    required this.spaceId,
    required this.teamId,
    required this.recipientMemberIds,
    required this.kind,
  });

  final String spaceId;
  final String teamId;
  final List<String> recipientMemberIds;
  final AssistantTeamMessageKind kind;
}
