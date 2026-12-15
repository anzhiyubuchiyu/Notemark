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
    return action(AssistantTeamStore(database));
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
    final AssistantTeam? team = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.team(teamId),
    );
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

  Future<AssistantTeam?> getTeam(String spaceId, String teamId) =>
      _withStore(spaceId, (AssistantTeamStore store) => store.team(teamId));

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

  /// 发消息；toMemberId='all' 时向每个其他成员扇出独立消息与 ack。
  ///
  /// [attachmentIds] 是消息附带的图片附件 id；消息只存 id，成员运行注入时才解析。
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
    if (toMemberId.trim().isEmpty) {
      throw FormatException('收件人不能为空。');
    }
    final List<String> recipients = <String>[];
    if (toMemberId == 'all') {
      recipients.addAll(
        members
            .where((AssistantTeamMember m) => m.id != fromMemberId)
            .map((AssistantTeamMember m) => m.id),
      );
    } else {
      if (!members.any((AssistantTeamMember m) => m.id == toMemberId)) {
        throw FormatException('收件人不属于该团队：$toMemberId');
      }
      recipients.add(toMemberId);
    }
    if (recipients.isEmpty) throw FormatException('没有可发送的团队成员。');
    final List<AssistantTeamMessage> sent = <AssistantTeamMessage>[];
    for (final String recipient in recipients) {
      final String id =
          'msg-$teamId-$nowMs-${sent.length}-$fromMemberId-$recipient';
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
    List<String> writeScopes = const <String>[],
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    if (title.trim().isEmpty) throw FormatException('任务标题不能为空。');
    // 写前校验参与者属于团队，避免先插 task 再 send 失败形成悬空 owner。
    final List<AssistantTeamMember> members = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.members(teamId),
    );
    final Set<String> memberIds = members
        .map((AssistantTeamMember m) => m.id)
        .toSet();
    if (!memberIds.contains(createdBy)) {
      throw FormatException('创建者不属于该团队。');
    }
    if (assignedTo.isNotEmpty && !memberIds.contains(assignedTo)) {
      throw FormatException('被派工成员不属于该团队。');
    }
    // 非 lead 成员不能给别人派工。
    final AssistantTeamMember? creator = await member(spaceId, createdBy);
    if (creator != null &&
        !creator.isLead &&
        assignedTo.isNotEmpty &&
        assignedTo != createdBy) {
      throw FormatException('成员不能给别人派工。');
    }
    // 创建只校验依赖存在/重复/自环；进入执行态才要求前置完成。
    await _validateDependencies(spaceId, teamId, dependsOn);
    final int unique = _seq();
    final String taskId =
        'task-$teamId-$nowMs-${DateTime.now().microsecondsSinceEpoch}-$unique';
    final AssistantTeamTask task = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.createTask(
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
    notify(
      spaceId,
      teamId,
      team.leadConversationId,
      AssistantTeamChangeKind.task,
    );
    if (assignedTo.isNotEmpty) {
      await sendMessage(
        spaceId: spaceId,
        teamId: teamId,
        fromMemberId: createdBy,
        toMemberId: assignedTo,
        body: '新任务：$title\n$description',
        kind: AssistantTeamMessageKind.taskAssignment,
        nowMs: nowMs + 1,
      );
    }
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
    String? title,
    String? description,
    required int nowMs,
  }) async {
    final AssistantTeam? team = await getTeam(spaceId, teamId);
    if (team == null) throw FormatException('团队不存在：$teamId');
    final AssistantTeamTask? current = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.task(taskId),
    );
    if (current == null) throw FormatException('任务不存在：$taskId');
    final AssistantTeamMember? actor = await member(spaceId, actorMemberId);
    if (actor == null || actor.teamId != teamId) {
      throw FormatException('成员不属于该团队。');
    }
    // owner 变更：仅两种情况合法——lead 任意改派；成员认领无主任务给自己。
    if (ownerMemberId != null && ownerMemberId != current.ownerMemberId) {
      // 改派目标必须是团队现存成员，否则会写入悬空 owner（界面显示成 id）。
      if (ownerMemberId.isNotEmpty) {
        final List<AssistantTeamMember> teamMembers = await _withStore(
          spaceId,
          (AssistantTeamStore store) => store.members(teamId),
        );
        if (!teamMembers.any(
          (AssistantTeamMember m) => m.id == ownerMemberId,
        )) {
          throw FormatException('改派目标不属于该团队：$ownerMemberId');
        }
      }
      final bool claimUnowned =
          current.ownerMemberId.isEmpty && ownerMemberId == actorMemberId;
      if (!actor.isLead && !claimUnowned) {
        throw FormatException('只有团队负责人可以改派 owner。');
      }
    } else if (!actor.isLead &&
        current.ownerMemberId.isNotEmpty &&
        current.ownerMemberId != actorMemberId) {
      throw FormatException('不能修改其他成员的任务。');
    }
    final String resolvedOwner = ownerMemberId ?? current.ownerMemberId;
    if (status != null &&
        (status == AssistantTeamTaskStatus.inProgress ||
            status == AssistantTeamTaskStatus.completed)) {
      final String owner = resolvedOwner.isEmpty
          ? actorMemberId
          : resolvedOwner;
      if (!actor.isLead && owner != actorMemberId) {
        throw FormatException('只能开始或完成自己的任务。');
      }
      // 进入执行/完成态才要求依赖已完成，并校验自环/循环。
      await _validateDependencies(
        spaceId,
        teamId,
        current.dependsOn,
        requireCompleted: true,
        taskBeingCompleted: taskId,
      );
    }
    final AssistantTeamTask task = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.updateTask(
        id: taskId,
        teamId: teamId,
        expectedRevision: expectedRevision,
        ownerMemberId: ownerMemberId,
        status: status,
        title: title,
        description: description,
        nowMs: nowMs,
      ),
    );
    notify(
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

  Future<void> _validateDependencies(
    String spaceId,
    String teamId,
    List<String> dependsOn, {
    bool requireCompleted = false,
    String? taskBeingCompleted,
  }) async {
    final List<AssistantTeamTask> all = await _withStore(
      spaceId,
      (AssistantTeamStore store) => store.tasks(teamId),
    );
    final Set<String> ids = all
        .map((AssistantTeamTask task) => task.id)
        .toSet();
    final Set<String> seen = <String>{};
    for (final String dep in dependsOn) {
      if (!ids.contains(dep)) throw FormatException('依赖任务不存在：$dep');
      if (!seen.add(dep)) throw FormatException('依赖任务重复：$dep');
    }
    if (taskBeingCompleted != null && dependsOn.contains(taskBeingCompleted)) {
      throw FormatException('任务不能依赖自身。');
    }
    // 环形依赖：若任一依赖任务（传递）依赖本任务，则拒绝。
    if (taskBeingCompleted != null) {
      final Map<String, List<String>> graph = <String, List<String>>{
        for (final AssistantTeamTask task in all) task.id: task.dependsOn,
      };
      final Set<String> visited = <String>{};
      bool reaches(String from, String target) {
        if (!visited.add(from)) return false;
        for (final String next in graph[from] ?? const <String>[]) {
          if (next == target) return true;
          if (reaches(next, target)) return true;
        }
        return false;
      }

      for (final String dep in dependsOn) {
        if (reaches(dep, taskBeingCompleted)) {
          throw FormatException('存在循环依赖：$dep 依赖了本任务。');
        }
      }
    }
    if (!requireCompleted) return;
    final Set<String> completed = <String>{
      for (final AssistantTeamTask task in all)
        if (task.status == AssistantTeamTaskStatus.completed) task.id,
    };
    for (final String dep in dependsOn) {
      if (!completed.contains(dep)) {
        throw FormatException('依赖任务尚未完成：$dep');
      }
    }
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
